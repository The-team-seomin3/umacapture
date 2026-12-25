import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_symbols_icons/symbols.dart';
import 'package:umacapture/src/chara_detail/campaign_projection.dart';
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/kr_raw_evidence.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/kr_raw_preview_feed.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/path_entity.dart';
import 'package:umacapture/src/gui/chara_detail/kr_raw_preview.dart';
import 'package:umacapture/src/gui/chara_detail/preview_dialog.dart' as preview;
import 'package:umacapture/src/gui/common.dart';

import 'support/localization.dart';
import 'support/records.dart';
import 'support/riverpod.dart';

preview.Rect _rect(int x, int y, int w, int h) {
  final anchor = preview.Anchor('left', 'top');
  return preview.Rect(preview.Point(x, y, anchor), preview.Point(x + w, y + h, anchor));
}

Future<void> _settle(WidgetTester tester) async {
  // Local image reads complete on the real event loop.
  for (var i = 0; i < 25; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(initializeMappers);
  setUp(() => loadAppTranslations(locale: Locale(isKoreanFactorApp ? 'ko' : 'ja')));

  test('numeric scores require exact text and role order, and race scores stay on their row', () {
    final views = [
      for (final (i, role) in ['original', 'padded', 'digit', 'digit_shifted'].indexed)
        {'role': role, 'text': i < 2 ? '0l' : '0', 'score': i / 4},
    ];
    List<KrRawReading> numeric() => krNumericEvidence(
      {
        for (final key in krNumericKeys)
          key: {
            'status': 'resolved',
            'readings': ['0l', '0l', '0', '0'],
            'reading_evidence': views,
          },
      },
      'digest',
      null,
    ).fields.first.readings;
    expect(numeric().map((r) => r.score), [0, 0.25, 0.5, 0.75]);
    expect(numeric().last.role, 'digit_shifted');
    views.last['text'] = '1';
    expect(numeric().every((r) => r.score == null), isTrue);
    views.last['text'] = '0';
    views.last['role'] = 'digit';
    expect(numeric().every((r) => r.score == null), isTrue);
    expect(numeric().last.text, '0');
    final report = krCampaignEvidence({
      'fields': {
        for (final k in krCampaignKeys) k: {'status': 'unresolved'},
      },
      'races': [
        {
          'ocr_title': '동일',
          'ocr_badge': '',
          'ocr_title_retry': '재시도',
          'ocr_scores': {'ocr_title': 0.5, 'ocr_badge': null, 'ocr_title_retry': 0.9},
        },
        {
          'ocr_title': '동일',
          'ocr_badge': 'G1',
          'ocr_course': '서울',
          'ocr_scores': {'ocr_title': 0.2, 'ocr_badge': 2, 'ocr_course': 0},
        },
      ],
    }, 'campaign');
    expect(report.fields.where((f) => f.row != null).expand((f) => f.readings).map((r) => r.score), [
      0.5,
      0.9,
      null,
      0.2,
      null,
      0,
    ]);
  });

  test('saved evidence keeps raw order and exact scores; missing and malformed readings do not supply values', () {
    final original = {
      'fields': {
        for (final key in krCampaignKeys)
          key: {
            'status': key == 'trained_date' ? 'unresolved' : 'resolved',
            'value': 777,
            'evidence': [
              {'role': 'label', 'text': 'LAT!'},
              {
                'role': 'value',
                'text': ' 0,잡! ',
                'score': 0.625,
                'rect': [2, 4, 12, 18],
              },
              {
                'role': 'value',
                'text': '',
                'score': 0.0,
                'rect': [3, 20, 13, 26],
              },
              {
                'role': 'value',
                'text': {'bad': 'text'},
                'score': 1,
              },
            ],
          },
      },
      'races': [
        {
          'status': 'unresolved',
          'ocr_title': '벗꽃상?',
          'ocr_title_retry': '버꽃상',
          'ocr_badge': 'Gl',
          'name_ko': 'canonical',
        },
      ],
    };
    final report = krCampaignEvidence(original, 'campaign-digest');
    final fans = report.fields.first;
    expect(fans.readings.map((r) => r.text), ['LAT!', ' 0,잡! ', '']);
    expect(fans.readings.map((r) => r.score), [null, 0.625, null]);
    expect(fans.readings[1].rect, (left: 2, top: 4, right: 12, bottom: 18));
    expect(fans.reason, 'invalid_text');
    expect(report.fields.singleWhere((f) => f.key == 'trained_date').state, KrRawState.failed);
    final race = report.fields.singleWhere((f) => f.key == 'race_title');
    expect(race.state, KrRawState.failed);
    expect(race.readings.map((r) => r.text), ['벗꽃상?', '버꽃상']);
    expect(race.readings.last.role, 'retry');
    expect(race.readings.every((r) => r.rect == null && r.score == null), isTrue);

    final ordered = {
      'status_header': [
        for (final (i, _) in krNumericKeys.indexed)
          {
            'model': i == 0 ? 'evaluation_value' : 'status_value',
            'rect': {
              'top_left': {'x': i, 'y': 2},
              'bottom_right': {'x': i + 4, 'y': 9},
            },
          },
      ],
    };
    final numeric = krNumericEvidence(
      {
        for (final key in krNumericKeys)
          key: {
            'status': 'unresolved',
            'value': null,
            'native': 42,
            'readings': ['0', ' O,? '],
          },
      },
      'skill-digest',
      krNumericGeometry(ordered),
    );
    expect(numeric.fields.first.readings.map((r) => r.text), ['0', ' O,? ']);
    expect(numeric.fields.first.readings.first.rect, (left: 0, top: 2, right: 4, bottom: 9));
    expect(numeric.fields.first.readings.last.rect, isNull);
    expect(numeric.fields.first.readings.every((r) => r.score == null), isTrue);
  });

  testWidgets('six compact numeric captions fit across a decorative transition and protect header neighbors', (
    tester,
  ) async {
    const width = 720, height = 60;
    final pixels = ByteData(width * height * 4);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        pixels.setUint32((y * width + x) * 4, x % 120 < 2 ? 0x303030ff : 0x909090ff);
      }
    }
    final source = Uint8List.fromList(pixels.buffer.asUint8List());
    Map<String, Object> box(String model, int x, int y) => {
      'model': model,
      'rect': {
        'top_left': {'x': x, 'y': y},
        'bottom_right': {'x': x + 34, 'y': y + 12},
      },
    };
    final header = [
      for (final (i, _) in krNumericKeys.indexed) box(i == 0 ? 'evaluation_value' : 'status_value', i * 120, 6),
    ];
    KrRawEvidence evidence({String first = '0l', List<Map<String, Object>> neighbors = const []}) {
      final geometry = krNumericGeometry({
        'status_header': [...header, ...neighbors],
      });
      return krNumericEvidence(
        {
          for (final (i, key) in krNumericKeys.indexed)
            key: {
              'status': 'resolved',
              'value': 9999,
              'readings': [i == 0 ? first : '1234', '9999'],
              'reading_evidence': [
                {'role': 'original', 'text': i == 0 ? first : '1234', 'score': i == 0 ? 0 : 0.87654},
                {'role': 'padded', 'text': '9999', 'score': 1},
              ],
            },
        },
        'bound',
        geometry,
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            List<Widget> markers(KrRawEvidence raw, {int w = width, int h = height}) =>
                krRawMarkers(context, raw, 'bound', w, h, ByteData.view(pixels.buffer, 0, w * h * 4));
            final all = markers(evidence());
            expect(all, hasLength(12));
            for (var i = 0; i < 6; i++) {
              final crop = all[i * 2] as Positioned;
              final caption = all[i * 2 + 1] as Positioned;
              expect(caption.top, crop.top! + crop.height!);
              expect(caption.left! + caption.width!, lessThanOrEqualTo((i + 1) * 120));
            }
            expect(markers(evidence(neighbors: [box('aptitude', 10, 19)])), hasLength(10));
            expect(markers(evidence(first: '1' * 90)), hasLength(10));
            expect(markers(evidence(first: 'two\nlines')), hasLength(10));
            expect(markers(evidence(), h: 18), isEmpty);
            expect(markers(evidence(), w: 640), hasLength(10));
            final crowded = markers(evidence(first: '123456789012'));
            expect(crowded, hasLength(10));
            expect((crowded[1] as Positioned).width, greaterThan(120));
            expect((crowded[2] as Positioned).left, 240);
            expect(markers(evidence(neighbors: [box('aptitude', 10, 58)])), isEmpty);
            expect(evidence().fields[1].readings.first.score, 0.87654);
            expect(krRawMarkers(context, evidence(), 'stale', width, height, pixels), isEmpty);
            return SizedBox(width: 720, height: 60, child: Stack(children: all));
          },
        ),
      ),
    );
    expect(find.text('0l (0.00)'), findsOneWidget);
    expect(find.text('1234 (0.88)'), findsNWidgets(5));
    expect(find.textContaining('9999'), findsNothing);
    final style = tester.widget<Text>(find.text('0l (0.00)')).style!;
    expect(style.backgroundColor!.a, 0.5);
    expect(pixels.buffer.asUint8List(), orderedEquals(source));
    expect(tester.takeException(), isNull);
  });

  testWidgets('raw captions use clear strips only and retain exact zero scores', (tester) async {
    const width = 240, height = 100;
    final pixels = ByteData(width * height * 4);
    for (var offset = 3; offset < pixels.lengthInBytes; offset += 4) {
      pixels.setUint8(offset, 255);
    }
    // This source mark has no OCR rectangle. It must still block a caption.
    pixels.setUint32((43 * width + 12) * 4, 0xFFFFFFFF);
    final variation = ByteData.sublistView(Uint8List.fromList(pixels.buffer.asUint8List()));
    final thinStroke = ByteData.sublistView(Uint8List.fromList(pixels.buffer.asUint8List()));
    for (var y = 14; y < 30; y++) {
      for (var x = 10; x < 140; x++) {
        final offset = (y * width + x) * 4;
        // Every step is at most 2 and the total range is 6 in this strip.
        variation.setUint8(offset, (x % 6 <= 3 ? x % 6 : 6 - x % 6) * 2);
        if (x == 20) thinStroke.setUint8(offset, 4);
      }
    }
    final tooWideRange = ByteData.sublistView(Uint8List.fromList(pixels.buffer.asUint8List()));
    for (var y = 14; y < 30; y++) {
      for (var x = 10; x < 140; x++) {
        tooWideRange.setUint8((y * width + x) * 4, (x - 10).clamp(0, 5) * 2);
      }
    }
    const evidence = KrRawEvidence(KrRawImage.factor, 'source', [
      KrRawField(
        'evaluation_value',
        KrRawState.failed,
        readings: [
          KrRawReading(' 0,오류! ', score: 0, rect: (left: 10, top: 2, right: 43, bottom: 12)),
          KrRawReading('retry', score: 0.8, role: 'retry', rect: (left: 10, top: 66, right: 43, bottom: 72)),
        ],
      ),
      KrRawField(
        'speed',
        KrRawState.reading,
        readings: [KrRawReading('busy pixels', score: 1, rect: (left: 10, top: 30, right: 43, bottom: 40))],
      ),
      KrRawField(
        'stamina',
        KrRawState.reading,
        readings: [KrRawReading('crowded', score: 1, rect: (left: 145, top: 2, right: 175, bottom: 12))],
      ),
      KrRawField(
        'power',
        KrRawState.reading,
        readings: [KrRawReading('score absent', rect: (left: 145, top: 15, right: 180, bottom: 25))],
      ),
      KrRawField(
        'guts',
        KrRawState.reading,
        readings: [KrRawReading('near edge', score: 1, rect: (left: 224, top: 50, right: 239, bottom: 60))],
      ),
      KrRawField(
        'intelligence',
        KrRawState.reading,
        readings: [KrRawReading('bottom edge', score: 1, rect: (left: 12, top: 88, right: 44, bottom: 98))],
      ),
    ]);
    late List<Widget> markers;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            expect(krRawMarkers(context, evidence, 'stale', width, height, pixels), isEmpty);
            expect(krRawMarkers(context, evidence, 'source', 8, 8, pixels), isEmpty);
            expect(krRawMarkers(context, evidence, 'source', width, height, pixels), hasLength(2));
            expect(krRawMarkers(context, evidence, 'source', width, height, thinStroke), isEmpty);
            expect(krRawMarkers(context, evidence, 'source', width, height, tooWideRange), isEmpty);
            markers = krRawMarkers(context, evidence, 'source', width, height, variation);
            return Center(
              child: SizedBox(
                width: width.toDouble(),
                height: height.toDouble(),
                child: Stack(children: markers),
              ),
            );
          },
        ),
      ),
    );
    expect(markers, hasLength(2));
    final outline = markers.first as Positioned;
    final caption = markers.last as Positioned;
    final decoration = ((outline.child as IgnorePointer).child as DecoratedBox).decoration as BoxDecoration;
    expect(decoration.color, isNull);
    expect(decoration.border, isNotNull);
    expect(caption.top, greaterThan(outline.top! + outline.height!));
    final firstPixel = (caption.top!.toInt() * width + caption.left!.toInt()) * 4;
    expect(
      variation.getUint32(firstPixel),
      isNot(variation.getUint32(firstPixel + 4)),
      reason: 'the previous exact-color check rejects this same caption strip',
    );
    expect(find.text(' 0,오류!  · 점수 0'), findsOneWidget);
    for (final rejected in ['retry', 'busy pixels', 'crowded', 'score absent', 'near edge', 'bottom edge']) {
      expect(find.textContaining(rejected), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('preview changes source, shows pending evidence when it arrives, and never carries it to another row', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(Size(isKoreanFactorApp ? 545 : 900, 710));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final dir = Directory.systemTemp.createTempSync('raw-preview-fixture');
    addTearDown(() => dir.deleteSync(recursive: true));
    final sourceImage = img.Image(width: 720, height: 360);
    img.drawString(sourceImage, '123', font: img.arial14, x: 16, y: 1, color: img.ColorRgb8(255, 255, 255));
    final bytes = img.encodePng(sourceImage);
    final path = File('${dir.path}/sample.png')..writeAsBytesSync(bytes);
    final a = makeRecord(id: 'reused-id', card: 1, evaluationValue: 99999);
    final b = makeRecord(id: 'reused-id', card: 2, recordType: RecordType.inheritanceOnly);
    final aDir = DirectoryPath('${dir.path}/active/a');
    final bDir = DirectoryPath('${dir.path}/archive/b');
    final size = preview.ImageSizeInfo(_rect(0, 0, 720, 360));
    final pendingFactor = Completer<KrFactorLookup>();
    final container = ProviderContainer(
      overrides: [
        preview.krFactorPreviewProvider.overrideWith((ref, key) async {
          if (key.$2 == aDir.path) return pendingFactor.future;
          return (evidence: null, status: 'unlinked');
        }),
        preview.imageSizeContainerProvider.overrideWith(
          (ref, key) async => preview.ImageSizeContainer(skill: size, factor: size, campaign: size),
        ),
        preview.previewImagePathsProvider.overrideWith(
          (ref, key) async => preview.PreviewImagePaths(
            skill: FilePath(path.path),
            factor: FilePath(path.path),
            campaign: FilePath(path.path),
          ),
        ),
        preview.predictionAvailableProvider.overrideWith((ref, key) async => key == aDir.path),
        preview.predictionContainerProvider.overrideWith(
          (ref, key) async => preview.PredictionContainer(
            [preview.PredictionData('evaluation_value', _rect(1, 2, 20, 8), preview.Prediction(0.75, 'JP original'))],
            [],
            [],
            [],
          ),
        ),
        labelMapProvider.overrideWithValue({}),
      ],
    );
    await pumpWithContainer(
      tester,
      container,
      MaterialApp(
        home: Scaffold(
          body: preview.CharaDetailPreviewDialog(
            recordDirs: [aDir, bDir],
            initialIdx: 0,
            gridSource: RecordSource.active,
            gridRecords: [a, b],
            gridRoot: dir.path,
          ),
        ),
      ),
    );
    await _settle(tester);
    final kr = find.text('KR 인식 결과');
    final jpTitle = isKoreanFactorApp
        ? 'JP 인식 결과'
        : appSentenceAt('pages.chara_detail.preview.dialog.visualize_prediction.false.label');
    final jp = find.text(jpTitle);
    expect(jp, findsOneWidget);
    double legacyCeiling() => tester.widget<WheelZoomViewer>(find.byType(WheelZoomViewer)).initialScale * 3;
    InteractiveViewer viewer() => tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(viewer().maxScale, legacyCeiling());
    expect(find.byType(KrRawPreviewList), findsNothing);
    await tester.tap(jp);
    await _settle(tester);
    expect(find.text('JP original (0.75)'), findsOneWidget);
    expect(viewer().maxScale, legacyCeiling());
    if (!isKoreanFactorApp) {
      expect(kr, findsNothing);
      return;
    }

    final zoom = tester.state(find.byType(WheelZoomViewer));
    await tester.tap(kr);
    await _settle(tester);
    expect(find.text('JP original (0.75)'), findsNothing);
    expect(find.byType(KrRawPreviewList), findsOneWidget);
    expect(find.textContaining('KR 결과 없음'), findsWidgets);
    final check = container.read(krRawPreviewFeedProvider.notifier);
    final digest = sha256.convert(bytes).toString();
    check.publish(
      (_, _, _) => KrRawPreviewCapture(
        numeric: KrRawEvidence(KrRawImage.skill, digest, const []),
        campaign: KrRawEvidence(KrRawImage.campaign, digest, const []),
        green: KrRawEvidence(KrRawImage.skill, digest, const []),
        numericStatus: 'current',
        campaignStatus: 'current',
        greenStatus: 'current',
        greenVerified: true,
      ),
    );
    await _settle(tester);
    expect(find.text('저장 결과 확인 대기'), findsOneWidget);
    expect(find.text('현재 캡처와 연결된 원문이 없습니다'), findsNothing);
    pendingFactor.complete((
      status: 'current',
      evidence: const KrRawEvidence(KrRawImage.factor, 'wrong', [
        KrRawField('self', KrRawState.reading, readings: [KrRawReading('오래된 인자')]),
      ]),
    ));
    await _settle(tester);
    expect(find.text('현재 이미지가 저장 결과의 원본과 다릅니다'), findsOneWidget);
    expect(find.text('오래된 인자'), findsNothing);
    expect(find.text('현재 캡처와 연결된 원문이 없습니다'), findsNothing);
    check.publish((source, record, directory) {
      if (source != RecordSource.active || !identical(record, a) || directory != aDir.path) return null;
      return KrRawPreviewCapture(
        numeric: KrRawEvidence(KrRawImage.skill, sha256.convert(bytes).toString(), [
          const KrRawField(
            'evaluation_value',
            KrRawState.failed,
            readings: [
              KrRawReading('0,오류!', score: 0, rect: (left: 16, top: 1, right: 50, bottom: 17)),
              KrRawReading('retry?'),
            ],
          ),
        ]),
        numericStatus: 'partial',
        campaignStatus: 'current',
        campaign: const KrRawEvidence(KrRawImage.campaign, 'digest', []),
        green: krGreenEvidence([
          {
            'category': 'green',
            'name_evidence': {
              'reason': 'disagreement',
              'suffix': '○',
              'readings': [
                {'role': 'original', 'text': '오르막', 'score': 0.91},
                {'role': 'padded', 'text': '오르멱', 'score': 0.99},
              ],
            },
          },
        ], sha256.convert(bytes).toString()),
        greenStatus: 'partial',
        greenVerified: true,
      );
    });
    await _settle(tester);
    expect(find.text('평가점 · KR 판독 실패'), findsOneWidget);
    expect(find.text('0,오류!'), findsWidgets);
    expect(find.text('retry?'), findsOneWidget);
    expect(find.text('99999'), findsNothing);
    expect(tester.state(find.byType(WheelZoomViewer)), same(zoom));
    expect(find.text('0,오류! (0.00)'), findsOneWidget);
    expect(path.readAsBytesSync(), orderedEquals(bytes));
    await tester.binding.setSurfaceSize(const Size(485, 710));
    await _settle(tester);
    const captionText = '0,오류! (0.00)';
    final caption = find.text(captionText);
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: caption, matching: find.byType(RichText)),
    );
    final zoomControl = viewer().transformationController!;
    expect(tester.widget<WheelZoomViewer>(find.byType(WheelZoomViewer)).contentSize.width, 3 * 720);
    expect(tester.getSize(find.byType(InteractiveViewer)).width, lessThanOrEqualTo(485));
    final anchor = tester.getTopLeft(find.byType(InteractiveViewer)) + const Offset(1, 1);
    for (var i = 0; i < 20; i++) {
      tester.binding.handlePointerEvent(PointerScrollEvent(position: anchor, scrollDelta: const Offset(0, -120)));
      await tester.pump();
    }
    final reachedScale = zoomControl.value.getMaxScaleOnAxis();
    expect(reachedScale, closeTo(viewer().maxScale, 0.0001));
    expect(tester.widget<Text>(caption).style!.fontSize! * reachedScale, greaterThanOrEqualTo(16));
    expect(paragraph.text.toPlainText(), captionText);
    for (var i = 0; i < captionText.length; i++) {
      final glyphs = paragraph.getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1));
      expect(glyphs, isNotEmpty);
      for (final glyph in glyphs) {
        expect(glyph.left, greaterThanOrEqualTo(0));
        expect(glyph.right, lessThanOrEqualTo(paragraph.size.width));
        expect(glyph.bottom, lessThanOrEqualTo(paragraph.size.height));
      }
    }
    final visible = tester.getRect(find.byType(InteractiveViewer)).inflate(0.1);
    final paintedCaption = tester.getRect(caption);
    expect(
      visible.contains(paintedCaption.topLeft) && visible.contains(paintedCaption.bottomRight),
      isTrue,
      reason: 'painted caption $paintedCaption within viewport $visible at ${zoomControl.value}',
    );
    expect(tester.takeException(), isNull);

    await tester.tap(jp);
    await _settle(tester);
    expect(find.text('JP original (0.75)'), findsOneWidget);
    expect(caption, findsNothing);
    expect(viewer().maxScale, legacyCeiling());
    expect(zoomControl.value.getMaxScaleOnAxis(), closeTo(legacyCeiling(), 0.0001));
    await tester.tap(jp);
    await _settle(tester);
    expect(find.text('JP original (0.75)'), findsNothing);
    expect(viewer().maxScale, legacyCeiling());
    await tester.tap(kr);
    await _settle(tester);
    expect(caption, findsOneWidget);
    expect(viewer().maxScale, greaterThan(legacyCeiling()));
    expect(tester.state(find.byType(WheelZoomViewer)), same(zoom));
    await tester.tap(find.byIcon(Symbols.arrow_downward_rounded));
    await _settle(tester);
    expect(find.text('0,오류!'), findsNothing);
    expect(find.text('0,오류! (0.00)'), findsNothing);
    expect(find.text('오르막'), findsNothing);
    expect(find.textContaining('KR 결과 없음'), findsWidgets);
    expect(
      tester.widget<OutlinedButton>(find.ancestor(of: jp, matching: find.byType(OutlinedButton))).onPressed,
      isNull,
    );
    expect(find.text('육성 시나리오 · KR 결과 없음'), findsOneWidget);
    expect(find.text('등록일 · KR 결과 없음'), findsOneWidget);
    expect(find.text('계승 전용 기록의 기타 항목 · KR 미지원'), findsOneWidget);
    CampaignProjection inheritanceReport(String imageDigest, {required bool complete}) => CampaignProjection.fromReport(
      {
        'schema_version': 1,
        'record_type': 'InheritanceOnly',
        'complete': complete,
        'fields': {
          'scenario': {
            'status': 'resolved',
            'value': 0,
            'evidence': [
              {
                'role': 'value',
                'text': '시나리오 오독',
                'score': 0,
                'rect': [16, 1, 50, 17],
              },
            ],
          },
          'registration_date': {
            'status': complete ? 'resolved' : 'unresolved',
            'value': complete ? '2026/12/01' : null,
            'evidence': [
              {'role': 'value', 'text': '2026.12.O1', 'score': 0.7},
            ],
          },
        },
      },
      inheritanceOnly: true,
      nativePlacings: [],
      titleGids: {},
      g1Sids: {},
      scenarioLabels: ['확정 시나리오'],
      scenarioAliases: {},
      rawImageDigest: imageDigest,
    );
    final standardLookup = container.read(krRawPreviewFeedProvider);
    void publishInheritance(String imageDigest, {required bool complete}) {
      final inherited = inheritanceReport(imageDigest, complete: complete);
      check.publish((source, record, directory) {
        if (source != RecordSource.active || !identical(record, b) || directory != bDir.path) {
          return standardLookup(source, record, directory);
        }
        return KrRawPreviewCapture(
          campaign: inherited.raw,
          campaignStatus: complete ? 'current' : 'partial',
          numeric: const KrRawEvidence(KrRawImage.skill, 'irrelevant', [
            KrRawField('speed', KrRawState.reading, readings: [KrRawReading('다른 판독')]),
          ]),
          numericStatus: 'current',
          greenStatus: 'missing',
          greenVerified: false,
        );
      });
    }

    publishInheritance(digest, complete: false);
    await _settle(tester);
    expect(find.text('시나리오 오독'), findsOneWidget);
    expect(find.text('시나리오 오독 · 점수 0'), findsOneWidget);
    expect(find.text('등록일 · KR 판독 실패'), findsOneWidget);
    expect(find.text('2026.12.O1'), findsOneWidget);
    expect(find.text('2026.12.O1 · 점수 0.7'), findsNothing); // No verified rectangle.
    expect(find.text('확정 시나리오'), findsNothing);
    expect(find.text('다른 판독'), findsNothing);
    publishInheritance(digest, complete: true);
    await _settle(tester);
    expect(find.text('등록일'), findsOneWidget);
    expect(find.text('2026.12.O1'), findsOneWidget);
    expect(find.text('2026/12/01'), findsNothing);
    publishInheritance('stale', complete: true);
    await _settle(tester);
    expect(find.text('등록일 · KR 결과 없음'), findsOneWidget);
    expect(find.text('현재 이미지가 저장 결과의 원본과 다릅니다'), findsNWidgets(2));
    expect(find.text('시나리오 오독 · 점수 0'), findsNothing);
    expect(find.text('2026.12.O1'), findsNothing);
    expect(path.readAsBytesSync(), orderedEquals(bytes));

    await tester.tap(find.byIcon(Symbols.arrow_upward_rounded));
    await _settle(tester);
    expect(find.text('0,오류!'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('오르막'),
      80,
      scrollable: find.descendant(of: find.byType(KrRawPreviewList), matching: find.byType(Scrollable)).first,
      maxScrolls: 12,
    );
    expect(find.text('오르막'), findsOneWidget);
    path.writeAsBytesSync([...bytes, 0]);
    for (final reader in preview.recordPreviewReaders) {
      container.invalidate(reader.at(aDir.path));
    }
    await _settle(tester);
    expect(find.text('0,오류!'), findsNothing);
    expect(find.text('0,오류! (0.00)'), findsNothing);
    expect(find.text('오르막'), findsNothing);
    expect(find.text('현재 이미지가 저장 결과의 원본과 다릅니다'), findsWidgets);
    await tester.tap(kr);
    await _settle(tester);
    expect(find.byType(KrRawPreviewList), findsNothing);
  });

  testWidgets('only a mismatched race summary warns while preserving raw text and score', (tester) async {
    for (final matches in [false, true]) {
      final races = matches ? 1 : 2;
      final text = '$races전 1승';
      final projection = CampaignProjection.fromReport(
        {
          'schema_version': 1,
          'complete': false,
          'fields': {
            'fans': {'status': 'resolved', 'value': 0},
            'scenario': {'status': 'resolved', 'value': 0},
            'trained_date': matches
                ? {'status': 'unresolved', 'value': null}
                : {'status': 'resolved', 'value': '2026/12/01'},
            'race_summary': {
              'status': 'resolved',
              'value': {'races': races, 'wins': 1},
              'evidence': [
                {'role': 'value', 'text': text, 'score': 0.923},
              ],
            },
          },
          'races': [
            {
              'position': 1,
              'status': 'resolved',
              'grade': 'G1',
              'title_sid': 1,
              'title_gid': 101,
              'candidate_sids': [1],
            },
          ],
          'race_summary_matches': matches,
          'known_g1_wins': 1,
          'unclassified_wins': 0,
          'g1_wins': matches ? 1 : null,
        },
        nativePlacings: [1],
        titleGids: {1: 101},
        g1Sids: {1},
        scenarioLabels: ['example'],
        scenarioAliases: {},
        rawImageDigest: 'digest',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: KrRawPreviewList(
              inheritanceOnly: false,
              capture: KrRawPreviewCapture(
                campaign: projection.raw,
                numeric: const KrRawEvidence(KrRawImage.skill, 'digest', []),
                campaignStatus: 'partial',
                numericStatus: 'current',
                greenStatus: 'current',
                greenVerified: true,
              ),
            ),
          ),
        ),
      );
      expect(find.text(text), findsOneWidget);
      expect(find.textContaining('점수 0.923'), findsOneWidget);
      expect(find.text('레이스 전적 · KR 판독 실패'), matches ? findsNothing : findsOneWidget);
      expect(find.textContaining('전적과 개별 레이스'), matches ? findsNothing : findsOneWidget);
      expect(find.text('레이스 전적'), matches ? findsOneWidget : findsNothing);
    }
  });

  Future<void> showGreen(WidgetTester tester, KrRawEvidence? green) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: KrRawPreviewList(
            inheritanceOnly: false,
            capture: KrRawPreviewCapture(
              green: green,
              numeric: const KrRawEvidence(KrRawImage.skill, 'digest', []),
              campaign: const KrRawEvidence(KrRawImage.campaign, 'digest', []),
              numericStatus: 'current',
              campaignStatus: 'current',
              greenStatus: 'partial',
              greenVerified: true,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('one blank view never conceals or contradicts the other name reading', (tester) async {
    for (final blankFirst in [true, false]) {
      await showGreen(
        tester,
        krGreenEvidence([
          {
            'category': 'green',
            'name_evidence': {
              'reason': 'empty',
              'suffix': null,
              'readings': [
                {'role': 'original', 'text': blankFirst ? '  ' : '하나', 'score': blankFirst ? 0 : 0.9},
                {'role': 'padded', 'text': blankFirst ? '하나' : '  ', 'score': blankFirst ? 0.9 : 0},
              ],
            },
          },
        ], 'digest'),
      );
      expect(find.textContaining('하나 이상이 비어 있습니다'), findsOneWidget);
      expect(find.text('하나'), findsOneWidget);
      expect(find.textContaining('점수 0.9'), findsOneWidget);
    }
  });

  testWidgets('green skill names keep both OCR views and separate tier and category evidence', (tester) async {
    final green = krGreenEvidence([
      {
        'category': 'green',
        'name_evidence': {
          'reason': 'disagreement',
          'suffix': '○',
          'readings': [
            {'role': 'original', 'text': '오르막', 'score': 0.91},
            {'role': 'padded', 'text': '오르멱', 'score': 0.99},
          ],
        },
      },
      {
        'category': 'non_green',
        'name_evidence': {'reason': 'not_green', 'suffix': null, 'readings': []},
      },
      {
        'category': 'unknown',
        'name_evidence': {'reason': 'unknown_category', 'suffix': null, 'readings': []},
      },
    ], 'digest');
    await showGreen(tester, green);
    expect(find.text('스킬 1번 · KR 판독 실패'), findsOneWidget);
    expect(find.text('오르막'), findsOneWidget);
    expect(find.text('오르멱'), findsOneWidget);
    expect(find.textContaining('점수 0.91'), findsOneWidget);
    expect(find.textContaining('점수 0.99'), findsOneWidget);
    expect(find.text('기호 판독 · ○'), findsOneWidget);
    expect(find.textContaining('녹색 아이콘이 아니어서'), findsOneWidget);
    expect(find.textContaining('아이콘 분류 미확정'), findsOneWidget);
  });

  testWidgets('lists unsupported fields and distinguishes retained scores from empty and missing readings', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: KrRawPreviewList(
            capture: KrRawPreviewCapture(
              numeric: KrRawEvidence(KrRawImage.skill, 'digest', [
                KrRawField(
                  'evaluation_value',
                  KrRawState.reading,
                  readings: [KrRawReading('0', score: 0.0), KrRawReading('')],
                ),
              ]),
              campaign: KrRawEvidence(KrRawImage.campaign, 'digest', []),
              numericStatus: 'current',
              campaignStatus: 'current',
              greenStatus: 'current',
              greenVerified: true,
            ),
            inheritanceOnly: false,
          ),
        ),
      ),
    );
    expect(find.text('0'), findsOneWidget);
    expect(find.textContaining('점수 0.0'), findsOneWidget);
    expect(find.text('빈 판독'), findsOneWidget);
    expect(find.text('이 보고서는 OCR 원문을 보존하지 않습니다'), findsOneWidget);
    expect(find.text('레이스 작전 · KR 결과 없음'), findsOneWidget);
    expect(find.text('적성·기타 스킬 · KR 미지원'), findsOneWidget);
  });
}
