import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/chara_detail/kr_raw_evidence.dart';
import 'package:umacapture/src/core/kr_raw_preview_feed.dart';
import 'package:umacapture/src/gui/chara_detail/kr_raw_preview.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/core/kr_factor_preview_io.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'support/records.dart';

void main() {
  setUpAll(initializeMappers);
  late Directory temp;
  late String root, capture, work, diag;
  late CharaDetailRecord record;
  late Map response;
  late File report;
  String write(String path, Object content) {
    final file = File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(content));
    return sha256.convert(file.readAsBytesSync()).toString();
  }

  void pinReview() {
    response['review_sha256'] = write(p.join(work, 'review.json'), response['review']);
  }

  Future<bool> link() => bindFactorPreview(root, capture, work, response);
  Future<KrRawEvidence?> read() async => (await readFactorPreview(root, capture, 'active', record)).evidence;
  setUp(() {
    temp = Directory.systemTemp.createTempSync();
    root = p.join(temp.path, 'original');
    capture = p.join(root, 'storage', 'chara_detail', 'active', 'a');
    work = p.join(root, 'kr-runs', '10000000-0000-4000-8000-000000000000');
    diag = p.join(work, 'diagnostics');
    record = makeRecord(
      id: 'a',
      card: 1,
      self: [const Factor(0, 1)],
      parent1: [const Factor(0, 1)],
      parent2: [const Factor(0, 1)],
    );
    final data = record.toMap();
    final hashes = {
      for (final name in ['record.json', 'prediction.json', 'factor.json', 'factor.png'])
        name: write(p.join(capture, name), name == 'record.json' ? data : name),
    };
    final rows = <Map>[];
    final ids = <Map>[];
    for (final (i, group) in ['self', 'parent1', 'parent2'].indexed) {
      final id = {
        'group': group,
        'index': 1,
        'name_rect': [1, 1 + i * 5, 4, 3 + i * 5],
        'star_rect': [1, 3 + i * 5, 4, 4 + i * 5],
      };
      final row = <String, dynamic>{
        ...id,
        'baseline_sid': 0,
        'star': 1,
        'raw_text': '$group 원문',
        'score': 0.0,
        'retry': {'status': 'empty', 'method': 'bicubic_2x', 'raw_text': '재판독', 'score': 0.95},
      };
      final binding = <String, dynamic>{...id};
      for (final kind in ['name', 'star']) {
        final file = 'crops/$group-001-$kind.png';
        row[kind == 'name' ? 'crop' : 'star_crop'] = file;
        binding['${kind}_crop_sha256'] = write(p.join(diag, file), file);
      }
      rows.add(row);
      ids.add(binding);
    }
    report = File(p.join(diag, 'diagnostic.json'));
    final hash = write(report.path, {
      'diagnostic_version': 2,
      'completed': false,
      'source_metadata': data['metadata'],
      'inputs_sha256': hashes,
      'groups': {'self': 1, 'parent1': 1, 'parent2': 1},
      'rows': rows,
    });
    response = {
      'command': 'run',
      'status': 'needs_review',
      'completed': false,
      'working_dir': work,
      'source_image': p.join(capture, 'factor.png'),
      'review': {
        'bindings': {'diagnostic_sha256': hash, 'inputs_sha256': hashes, 'rows': ids},
        'rows': [
          {'observed_name': '검수값'},
        ],
      },
    };
    pinReview();
  });
  tearDown(() => temp.deleteSync(recursive: true));
  test('a successful unconfirmed run links raw and retry only and survives root relocation', () async {
    expect((await readFactorPreview(root, capture, 'active', record)).status, 'unlinked');
    expect(await link(), isTrue);
    write(p.join(work, 'review.json'), {'edited': true});
    final value = (await read())!;
    expect(value.fields.length, 3);
    expect(value.fields.first.readings.first.text, 'self 원문');
    expect(value.fields.first.readings.first.score, 0);
    expect(value.fields.last.readings.last.text, '재판독');
    expect(value.fields.last.readings.last.score, 0.95);
    expect((await readFactorPreview(root, capture, 'archive', record)).evidence, isNull);
    expect((await readFactorPreview(root, capture, 'active', makeRecord(id: 'a', card: 2))).evidence, isNull);
    final other = p.join(root, 'storage', 'chara_detail', 'archive', 'a');
    for (final f in Directory(capture).listSync().whereType<File>()) {
      final dest = p.join(other, p.basename(f.path));
      File(dest).createSync(recursive: true);
      f.copySync(dest);
    }
    expect((await readFactorPreview(root, other, 'archive', record)).evidence, isNull);
    root = Directory(root).renameSync(p.join(temp.path, 'relocated')).path;
    capture = p.join(root, 'storage', 'chara_detail', 'active', 'a');
    expect((await read())!.fields[1].key, 'parent1');
  });
  testWidgets('the list displays bound originals and retries without review answers', (tester) async {
    final evidence = await tester.runAsync(() async {
      expect(await link(), isTrue);
      return (await read())!;
    });
    expect(evidence, isNotNull);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              const width = 320, height = 40;
              final pixels = ByteData(width * height * 4);
              for (var offset = 3; offset < pixels.lengthInBytes; offset += 4) {
                pixels.setUint8(offset, 255);
              }
              expect(krRawMarkers(context, evidence, 'other', width, height, pixels), isEmpty);
              final markers = krRawMarkers(context, evidence, evidence!.imageSha256, width, height, pixels);
              // Only the last row has room. The earlier rows' captions would
              // cover neighboring source crops; all readings remain listed.
              expect(markers, hasLength(2));
              final caption = (((markers.last as Positioned).child as IgnorePointer).child as ClipRect).child as Text;
              expect(caption.data, contains(evidence.fields.last.readings.first.text));
              expect(caption.data, isNot(contains('재판독')));
              return KrRawPreviewList(
                inheritanceOnly: false,
                capture: KrRawPreviewCapture(
                  numeric: const KrRawEvidence(KrRawImage.skill, 'digest', []),
                  green: const KrRawEvidence(KrRawImage.skill, 'digest', []),
                  campaign: const KrRawEvidence(KrRawImage.campaign, 'digest', []),
                  factor: evidence,
                  numericStatus: 'current',
                  campaignStatus: 'current',
                  greenStatus: 'current',
                  greenVerified: true,
                ),
              );
            },
          ),
        ),
      ),
    );
    expect(find.text('1행 본인 인자'), findsOneWidget);
    expect(find.text('self 원문'), findsOneWidget);
    expect(find.text('재판독'), findsWidgets);
    expect(find.text('검수값'), findsNothing);
  });
  test('rejects stale rows, load sessions and external directories', () async {
    response['command'] = 'load';
    expect(await link(), isFalse);
    response['command'] = 'run';
    response['review']['bindings']['rows'][1]['index'] = 2;
    pinReview();
    expect(await link(), isFalse);
    response['review']['bindings']['rows'][1]['index'] = 1;
    response['review']['bindings']['rows'][1]['name_rect'] = [2, 2, 3, 4];
    pinReview();
    expect(await link(), isFalse);
    expect(await bindFactorPreview(root, capture, temp.path, response), isFalse);
    expect(await read(), isNull);
  });
  test('a mismatched initial review cannot replace the verified pointer', () async {
    expect(await link(), isTrue);
    write(p.join(work, 'review.json'), {'different': true});
    expect(await link(), isFalse);
    expect(await read(), isNotNull);
    final pointer = Directory(p.dirname(work)).listSync().whereType<File>().single;
    final copy = jsonDecode(pointer.readAsStringSync());
    copy['run'] = '../other';
    write(pointer.path, copy);
    expect(await read(), isNull);
  });
  for (final filename in [
    'record.json',
    'factor.png',
    'factor.json',
    'prediction.json',
    'diagnostic.json',
    'self-001-name.png',
    'parent2-001-star.png',
  ]) {
    test('withholds evidence when $filename changes', () async {
      expect(await link(), isTrue);
      final file = filename == 'diagnostic.json'
          ? report
          : filename.contains('-001-')
          ? File(p.join(diag, 'crops', filename))
          : File(p.join(capture, filename));
      file.writeAsStringSync('changed');
      expect((await readFactorPreview(root, capture, 'active', record)).status, 'incompatible');
      expect(await read(), isNull);
    });
  }
}
