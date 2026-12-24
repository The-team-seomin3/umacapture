import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/core/campaign_queue.dart';
import 'package:umacapture/src/chara_detail/numeric_projection.dart';
import 'package:umacapture/src/gui/kr_factor_workflow.dart';

class _Queue extends CampaignQueue {
  void showPhase(String phase) {
    state = CampaignQueueState(
      busy: true,
      entries: {
        'archive/partial': const CampaignQueueEntry(
          id: 'partial',
          shelf: 'archive',
          status: 'missing',
          numeric: NumericQueueResult('partial', projection: NumericProjection(score: 120)),
        ),
        'active/working': CampaignQueueEntry(
          id: 'working',
          shelf: 'active',
          knownKr: true,
          status: phase,
          numeric: NumericQueueResult(phase == 'current' ? 'notApplicable' : phase),
          greenSkill: GreenSkillQueueResult(phase == 'current' ? 'notApplicable' : phase),
        ),
      },
    );
  }

  void progress({required int remaining, bool paused = false, bool active = true}) {
    state = CampaignQueueState(
      entries: state.entries,
      inspecting: active,
      inspectionPaused: paused,
      inspectionTotal: 6,
      remaining: remaining,
      summary: active ? null : '검사 취소 · 미검사 $remaining건',
    );
  }

  @override
  void cancelInspection() => progress(remaining: state.remaining, active: false);

  final inspections = <Set<String>?>[];
  @override
  Future<void> inspect([Set<String>? selection]) async {
    inspections.add(selection);
  }

  void completed() {
    state = const CampaignQueueState(
      entries: {
        'active/12345678-1234-4234-8234-123456789abc': CampaignQueueEntry(
          id: '12345678-1234-4234-8234-123456789abc',
          shelf: 'active',
          knownKr: true,
          status: 'current',
          numeric: NumericQueueResult('current'),
          greenSkill: GreenSkillQueueResult('current'),
        ),
        'archive/12345678-1234-4234-8234-123456789def': CampaignQueueEntry(
          id: '12345678-1234-4234-8234-123456789def',
          shelf: 'archive',
          status: 'incompatible',
        ),
      },
    );
  }

  int scans = 0;
  int cancels = 0;
  final batches = <(List<String>, bool)>[];
  Map<String, String>? saved;

  @override
  CampaignQueueState build() => CampaignQueueState(
    entries: {
      for (final (shelf, id, known, status) in [
        ('active', 'known', true, 'eligible'),
        ('archive', 'legacy', false, 'incompatible'),
        ('active', 'absent', true, 'missing'),
        ('active', 'working', true, 'queued'),
      ])
        '$shelf/$id': CampaignQueueEntry(
          id: id,
          shelf: shelf,
          knownKr: known,
          eligible: status == 'eligible',
          status: status,
          numeric: NumericQueueResult(id == 'legacy' ? 'eligible' : status, eligible: id == 'legacy'),
          greenSkill: GreenSkillQueueResult(id == 'legacy' ? 'partial' : status, eligible: id == 'legacy'),
          detail: status == 'missing' ? 'campaign.png' : '',
        ),
    },
  );

  @override
  Future<void> inventory() async {
    scans++;
  }

  @override
  Future<void> enqueue(Iterable<String> keys, {required bool confirmKorean}) async {
    batches.add((keys.toList(), confirmKorean));
  }

  @override
  Future<void> cancelPending() async {
    cancels++;
  }

  @override
  Future<void> configure(Map<String, String> config) async {
    saved = config;
  }
}

Future<void> _open(WidgetTester tester, _Queue queue) async {
  tester.view.physicalSize = const Size(1100, 850);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [campaignQueueProvider.overrideWith(() => queue)],
      child: const MaterialApp(
        home: Scaffold(body: KrFactorWorkflowPanel(dataRoot: '/kr-root', loadSettings: false)),
      ),
    ),
  );
  await tester.tap(find.text('전당 기록 보정'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('app status survives closing the correction dialog and cancels paused work', (tester) async {
    final queue = _Queue();
    tester.view.physicalSize = const Size(1100, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [campaignQueueProvider.overrideWith(() => queue)],
        child: const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                KrInspectionStatus(),
                Expanded(child: KrFactorWorkflowPanel(dataRoot: '/kr-root', loadSettings: false)),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('전당 기록 보정'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('전체 검사'));
    queue.progress(remaining: 5);
    await tester.pumpAndSettle();
    expect(find.text('검사 중 · 1/6건'), findsWidgets);
    await tester.tap(find.byTooltip('닫기'));
    await tester.pumpAndSettle();
    queue.progress(remaining: 4, paused: true);
    await tester.pumpAndSettle();
    expect(find.text('검사 일시 중지 · 2/6건'), findsOneWidget);
    await tester.tap(find.text('전당 기록 보정'));
    await tester.pumpAndSettle();
    expect(find.text('검사 일시 중지 · 2/6건'), findsWidgets);
    await tester.tap(find.byTooltip('닫기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('검사 취소'));
    await tester.pumpAndSettle();
    expect(find.text('검사 취소 · 미검사 4건'), findsOneWidget);
    expect(queue.inspections, [null]);
  });

  testWidgets('completed rows can be inspected and UUID copy is independent even on disabled archives', (tester) async {
    final queue = _Queue();
    await _open(tester, queue);
    queue.completed();
    await tester.pumpAndSettle();
    const a = '12345678-1234-4234-8234-123456789abc';
    const b = '12345678-1234-4234-8234-123456789def';
    final copied = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments);
        if (copied.length == 3) throw PlatformException(code: 'denied');
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.byKey(const ValueKey('active/$a')));
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('archive/$b'))).onChanged, isNull);
    for (final index in [0, 1, 1]) {
      await tester.tap(find.byTooltip('캡처 UUID 복사').at(index));
      await tester.pumpAndSettle();
      expect(find.text(copied.length == 3 ? '캡처 UUID를 복사하지 못했습니다.' : '캡처 UUID를 복사했습니다.'), findsOneWidget);
    }
    expect(copied, [
      {'text': a},
      {'text': b},
      {'text': b},
    ]);
    expect(queue.inspections, isEmpty);
    await tester.tap(find.text('선택 검사 (1)'));
    await tester.tap(find.text('전체 검사'));
    expect(queue.inspections, [
      {'active/$a'},
      null,
    ]);
    expect(queue.batches, isEmpty);
  });

  testWidgets('all reader labels distinguish receipt checking, OCR and result validation', (tester) async {
    final queue = _Queue();
    await _open(tester, queue);
    for (final (status, label) in [
      ('checking', '저장 결과 확인 중'),
      ('preparing', '재시도 준비 중'),
      ('running', '보정 중'),
      ('validating', '판독 결과 확인 중'),
    ]) {
      queue.showPhase(status);
      await tester.pump();
      expect(find.text('확인된 결과 1개'), findsOneWidget);
      expect(find.text('캠페인 $label · 평가점·스탯 $label · 녹색 스킬 $label'), findsOneWidget);
    }
    queue.showPhase('current');
    await tester.pump();
    expect(find.textContaining('평가점·스탯 해당 없음 · 녹색 스킬 해당 없음'), findsOneWidget);
  });
  testWidgets('inventory limits bulk processing to known KR and confirms individually selected legacy records', (
    tester,
  ) async {
    final queue = _Queue();
    await _open(tester, queue);
    expect(queue.scans, 1);
    expect(find.textContaining('캠페인 호환되지 않음 · 평가점·스탯 처리 가능'), findsOneWidget);
    expect(find.textContaining('녹색 스킬'), findsWidgets);
    expect(find.textContaining('campaign.png'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('active/absent'))).onChanged, isNull);
    await tester.tap(find.text('확인된 KR 기록 모두 처리 (1)'));
    await tester.pumpAndSettle();
    expect(queue.batches.single.$1, ['active/known']);
    expect(queue.batches.single.$2, isFalse);

    await tester.tap(find.byKey(const ValueKey('archive/legacy')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('선택한 기록 처리 (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('돌아가기'));
    await tester.pumpAndSettle();
    expect(queue.batches.length, 1);

    await tester.tap(find.text('선택한 기록 처리 (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('한국어 캡처로 확인'));
    await tester.pumpAndSettle();
    expect(queue.batches.last.$1, ['archive/legacy']);
    expect(queue.batches.last.$2, isTrue);
    await tester.tap(find.text('대기 작업 취소'));
    await tester.pumpAndSettle();
    expect(queue.cancels, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('campaign settings store their own raw master and SHA and refresh the inventory', (tester) async {
    final queue = _Queue();
    await _open(tester, queue);
    await tester.tap(find.text('보정 설정'));
    await tester.pumpAndSettle();
    final values = {
      'python': '/bin/python',
      'master': '/private/master.mdb',
      'master_sha256': '0' * 64,
      'model': '/model.onnx',
      'config': '/reference/recognizer.json',
      'module': '/capture/module',
    };
    for (final entry in values.entries) {
      final field = find.byKey(ValueKey('campaign-${entry.key}'));
      await tester.ensureVisible(field);
      await tester.enterText(field, entry.value);
    }
    final save = find.text('보정 설정 저장');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(queue.saved, values);
    expect(queue.scans, 2);
    expect(tester.takeException(), isNull);
  });
}
