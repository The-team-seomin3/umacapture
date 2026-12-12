import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:umacapture/src/chara_detail/campaign_projection.dart';
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/numeric_projection.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/campaign_column.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/campaign_queue_io.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/path_entity.dart';
import 'package:umacapture/src/gui/chara_detail/data_table_widget.dart';
import 'package:umacapture/src/gui/dashboard.dart';
import 'package:umacapture/src/gui/statistics.dart';
import 'package:umacapture/src/gui/theme_extensions.dart';

import 'support/localization.dart';
import 'support/kr_campaign_grid.dart';
import 'support/kr_numeric_grid.dart';
import 'support/records.dart';
import 'support/riverpod.dart';

const _shortDistanceNote = '한국판 단거리 S·A는 실제 캡처에서 미확인';

class _ActiveStore extends CharaDetailRecordStorage {
  _ActiveStore(this._records);
  final List<CharaDetailRecord> _records;

  @override
  Future<List<CharaDetailRecord>> build() async => _records;

  @override
  FilePath traineeIconPathOf(CharaDetailRecord record) => FilePath('test/fixtures/synthetic-missing-icon.png');
}

class _Queue extends CampaignQueue {
  _Queue(this.snapshot);
  final CampaignQueueState snapshot;

  @override
  CampaignQueueState build() => snapshot;

  void restore(CampaignQueueEntry entry) {
    state = CampaignQueueState(entries: {...state.entries, 'active/${entry.id}': entry});
  }

  @override
  Future<void> enqueue(Iterable<String> keys, {required bool confirmKorean}) {
    throw StateError('Statistics must not enqueue correction work');
  }
}

CampaignProjection _campaign(String? date, int races, int wins) {
  Map<String, Object?> field(Object? value) => {'status': value == null ? 'unresolved' : 'resolved', 'value': value};
  return CampaignProjection.fromReport(
    {
      'schema_version': 1,
      'complete': false,
      'fields': {
        'fans': field(null),
        'scenario': field(null),
        'trained_date': field(date),
        'race_summary': field({'races': races, 'wins': races}),
      },
      'races': [
        for (var n = 0; n < races; n++)
          {'position': 1, 'grade': n < wins ? 'G1' : 'G2', 'status': 'unresolved', 'strategy': n == 0 ? 2 : 3},
      ],
      'race_summary_matches': true,
      'known_g1_wins': wins,
      'unclassified_wins': 0,
      'g1_wins': wins,
    },
    nativePlacings: List.filled(races, 1),
    titleGids: const {},
    g1Sids: const {},
    scenarioLabels: const [],
    scenarioAliases: const {},
  );
}

CampaignQueueEntry _entry(String id, {int? score, CampaignProjection? campaign, String shelf = 'active'}) {
  return CampaignQueueEntry(
    id: id,
    shelf: shelf,
    status: campaign == null ? 'checking' : 'partial',
    knownKr: true,
    numeric: NumericQueueResult(
      score == null ? 'checking' : 'partial',
      projection: score == null ? null : NumericProjection(score: score),
    ),
    projection: campaign,
  );
}

Future<void> _pump(
  WidgetTester tester,
  ProviderContainer container, {
  Widget child = const StatisticsPage(),
  Size size = const Size(900, 800),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final theme = ThemeData();
  await pumpWithContainer(
    tester,
    container,
    MaterialApp(
      theme: theme.copyWith(extensions: [AppChartColors.standard(), AppSemanticColors.light(theme.colorScheme)]),
      home: Scaffold(body: child),
    ),
  );
}

List<Override> _displayOverrides() => [
  statisticsInitialLoader.overrideWith((ref) async => []),
  labelMapProvider.overrideWithValue({
    LabelKeys.raceStrategy: ['逃げ', '先行', '差し', '追込'],
    LabelKeys.charaRank: ['C', 'B', 'A'],
  }),
  krDisplayEnabledProvider.overrideWithValue(isKoreanFactorApp),
  charaRankBorderProvider.overrideWithValue([250, 500]),
  raceGradeSidProvider('grade_g1').overrideWithValue({1}),
];

Finder _inside(String title, Finder item) {
  final tile = find.ancestor(of: find.text(title), matching: find.byType(Column)).first;
  return find.descendant(of: tile, matching: item);
}

void main() {
  setUpAll(initializeMappers);
  setUp(() => loadAppTranslations(locale: Locale(isKoreanFactorApp ? 'ko' : 'ja')));

  testWidgets('KR statistics use active grid values, excluding pending and unresolved values', (tester) async {
    final records = [
      makeRecord(
        id: 'corrected',
        card: 1,
        trainedDate: '2020/01/01',
        evaluationValue: 100,
        races: [race(1), race(1), race(1)],
      ),
      makeRecord(id: 'native', card: 1, trainedDate: '2026/01/01', evaluationValue: 400, races: [race(1), race(1)]),
      makeRecord(id: 'pending', card: 1, trainedDate: '2025/03/01', evaluationValue: 990),
      makeRecord(id: 'zero', card: 1, trainedDate: '2026/03/07', evaluationValue: 110),
      makeRecord(id: 'unknown-date', card: 1, trainedDate: '2026/01/11', evaluationValue: 300),
      makeRecord(id: 'inheritance', card: 1, recordType: RecordType.inheritanceOnly),
      makeRecord(id: 'friend', card: 1, recordType: RecordType.friendStandard, evaluationValue: 125),
    ];
    final corrected = _entry('corrected', score: 900, campaign: _campaign('2026/02/20', 3, 1));
    final queue = _Queue(
      CampaignQueueState(
        entries: {
          'active/corrected': corrected,
          'active/pending': _entry('pending'),
          'active/zero': _entry('zero', score: 0, campaign: _campaign('2026/03/07', 0, 0)),
          'active/unknown-date': _entry('unknown-date', score: 300, campaign: _campaign(null, 0, 0)),
          'archive/corrected': _entry('corrected', score: 999, shelf: 'archive'),
        },
      ),
    );
    final container = ProviderContainer(
      overrides: [
        ..._displayOverrides(),
        charaDetailInitialDataLoader.overrideWith((ref) async => []),
        charaDetailRecordStorageLoaderProvider.overrideWith(() => _ActiveStore(records)),
        campaignQueueProvider.overrideWith(() => queue),
        currentColumnSpecsProvider.overrideWithValue([
          numericTestSpecs().first,
          ...campaignTestSpecs().where((spec) => spec.id == 'date' || spec.id == 'g1'),
        ]),
      ],
    );
    await _pump(tester, container);
    await tester.pumpAndSettle();
    final ref = container.read(containerRefProvider);
    container.read(pinnedRecordIdsProvider.notifier).set({});
    final rows = {
      for (final row in container.read(currentGridProvider).rows) row.getUserData<CharaDetailRecord>()!.id: row.cells,
    };
    CampaignGridCellData gridCell(String record, String column) =>
        rows[record]![column]!.getUserData<CampaignGridCellData>()!;
    expect(gridCell('corrected', 'score').display, '900');
    expect(gridCell('corrected', 'date').display, '2026-02-20');
    expect(gridCell('corrected', 'g1').display, '1');
    expect(gridCell('pending', 'score').display, '미확인');
    expect(gridCell('zero', 'score').display, '0');
    expect(gridCell('unknown-date', 'date').display, '미확인');
    ref.read(recordSourceProvider.notifier).set(RecordSource.archive);
    await tester.pumpAndSettle();
    expect(container.read(numericProjectionsProvider)['corrected']?.score, 999);
    // The active shelf has one native runner and one corrected late surger.
    final strategyChart = find.descendant(
      of: find.byType(CountStrategyStatisticWidget),
      matching: find.byType(PieChart),
    );
    List<double> votes() {
      final sections = tester.widget<PieChart>(strategyChart).data.sections;
      return [
        for (final color in AppChartColors.standard().categories.take(4))
          sections.singleWhere((section) => section.color == color).value,
      ];
    }

    expect(votes(), [1, 0, 1, 0]);
    queue.restore(_entry('corrected', score: 900));
    await tester.pumpAndSettle();
    expect(votes(), [1, 0, 0, 0]);
    queue.restore(corrected);
    await tester.pumpAndSettle();
    expect(votes(), [1, 0, 1, 0]);
    final ranking = '평가점 상위';
    expect(_inside(ranking, find.text('900')), findsOneWidget);
    expect(_inside(ranking, find.text('999')), findsNothing);
    expect(_inside(ranking, find.text('990')), findsNothing);
    expect(_inside(ranking, find.text('A')), findsOneWidget);
    expect(_inside(ranking, find.text('0')), findsOneWidget);
    expect(_inside(ranking, find.text('집계 기준 5건 · 미확인 제외 2건')), findsOneWidget);
    final winsTitle = 'G1 승리 수 상위';
    expect(_inside(winsTitle, find.text('집계 기준 6건 · 미확인 제외 1건')), findsOneWidget);
    Iterable<String?> rankedValues(String title) =>
        tester.widget<Table>(_inside(title, find.byType(Table))).children.map((row) => (row.children[2] as Text).data);
    expect(rankedValues(ranking), ['900', '400', '300', '125', '0']);
    expect(rankedValues(winsTitle), ['2', '1', '0', '0', '0']);
    final chart = find.byType(ScatterChart);
    final plotted = tester.widget<ScatterChart>(chart).data.scatterSpots;
    expect(plotted.map((point) => point.y), [900, 400, 0]);
    expect(plotted.first.x, closeTo(1 + 19 / 28, 0.0001));
    expect(find.text('집계 기준 3건 · 미확인 제외 2건'), findsOneWidget);
    expect(find.byType(StaggeredGridTile), findsNWidgets(6));
    expect(find.byType(CountSRankStatisticWidget), findsOneWidget);
    expect(find.text(_shortDistanceNote), findsOneWidget);

    queue.restore(_entry('pending', score: 520, campaign: _campaign('2026/01/05', 0, 0)));
    await tester.pumpAndSettle();
    expect(tester.widget<ScatterChart>(chart).data.scatterSpots.map((point) => point.y), [900, 400, 520, 0]);
    expect(_inside(ranking, find.text('520')), findsOneWidget);

    final count = '명예의 전당 등록 수';
    expect(_inside(count, find.text('7')), findsOneWidget);
    await tester.tap(_inside(count, find.byIcon(Symbols.keyboard_arrow_right_rounded)));
    await tester.pumpAndSettle();
    expect(_inside(count, find.text('육성')), findsOneWidget);
    expect(_inside(count, find.text('5')), findsOneWidget);

    await tester.binding.setSurfaceSize(const Size(340, 860));
    await tester.pumpAndSettle();
    expect(find.byType(EvaluationTrendStatisticWidget), findsOneWidget);
  }, skip: !isKoreanFactorApp);

  testWidgets('KR statistics wait for startup and distinguish an empty active store', (tester) async {
    final ready = Completer<void>();
    var scans = 0;
    final container = ProviderContainer(
      overrides: [
        ..._displayOverrides(),
        charaDetailInitialDataLoader.overrideWith((ref) async {
          await ready.future;
          return [];
        }),
        charaDetailRecordStorageLoaderProvider.overrideWith(() {
          scans++;
          return _ActiveStore([]);
        }),
      ],
    );
    await _pump(tester, container);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(scans, 0);
    ready.complete();
    await tester.pumpAndSettle();
    expect(find.text('우마무스메를 등록하면 여기에 통계 정보가 표시됩니다.'), findsOneWidget);
    expect(scans, 1);
  }, skip: !isKoreanFactorApp);

  testWidgets('KR statistics report a startup failure without opening the record store', (tester) async {
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        charaDetailInitialDataLoader.overrideWith((ref) async => throw StateError('fixture not available')),
        charaDetailRecordStorageLoaderProvider.overrideWith(() => throw StateError('unexpected second loader')),
      ],
    );
    await _pump(tester, container);
    await tester.pumpAndSettle();
    expect(find.textContaining('fixture not available'), findsOneWidget);
    expect(find.textContaining('unexpected second loader'), findsNothing);
  }, skip: !isKoreanFactorApp);

  testWidgets('distance S chart counts all four slots at the S/A boundary for active categories', (tester) async {
    CharaDetailRecord record(String id, DistanceAptitude distance, {RecordType type = RecordType.standard}) {
      final data = makeRecord(id: id, card: 1, recordType: type).toMap();
      (data['aptitudes'] as Map<String, dynamic>)['distance'] = distance.toMap();
      return CharaDetailRecordMapper.fromMap(data);
    }

    final records = [
      record('all-s', const DistanceAptitude(7, 7, 7, 7)),
      record('three-s', const DistanceAptitude(6, 7, 7, 7)),
      record('two-s', const DistanceAptitude(6, 6, 7, 7)),
      record('inheritance-a', const DistanceAptitude(6, 6, 6, 6), type: RecordType.inheritanceOnly),
      record('friend-long-s', const DistanceAptitude(6, 6, 6, 7), type: RecordType.friendStandard),
    ];
    var archiveRead = false;
    final container = ProviderContainer(
      overrides: [
        statisticsInitialLoader.overrideWith((ref) async {
          await ref.watch(charaDetailRecordStorageLoaderProvider.future);
          return [];
        }),
        charaDetailRecordStorageLoaderProvider.overrideWith(() => _ActiveStore(records)),
        charaDetailArchiveStorageLoaderProvider.overrideWithBuild((ref, notifier) {
          archiveRead = true;
          return [record('archived-s', const DistanceAptitude(7, 7, 7, 7))];
        }),
      ],
    );
    container.read(recordSourceProvider.notifier).set(RecordSource.archive);
    await _pump(
      tester,
      container,
      child: const Center(child: SizedBox(width: 220, height: 220, child: CountSRankStatisticWidget())),
    );
    await tester.pumpAndSettle();

    final chart = find.byType(BarChart);
    Iterable<double> barHeights() => tester.widget<BarChart>(chart).data.barGroups.map((bar) => bar.barRods.single.toY);
    final labels = isKoreanFactorApp ? ['단거리', '마일', '중거리', '장거리'] : ['短距離', 'マイル', '中距離', '長距離'];
    expect(CountSRankChartData(records).labels, labels);
    for (final label in labels) {
      expect(find.text(label), findsOneWidget);
    }
    expect(barHeights(), [1, 2, 3, 4]);
    expect(archiveRead, isFalse);
    expect(find.text(_shortDistanceNote), isKoreanFactorApp ? findsOneWidget : findsNothing);
    expect(find.text('韓国版の短距離S・Aは実際のキャプチャーで未確認'), findsNothing);

    final next = find.byIcon(Symbols.keyboard_arrow_right_rounded);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(barHeights(), [1, 2, 3, 3]);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(chart, findsNothing);
    expect(find.text('-'), findsOneWidget);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(barHeights(), [0, 0, 0, 1]);
    expect(archiveRead, isFalse);
  });

  testWidgets('JP statistics keep all fourteen dashboard tiles', (tester) async {
    final loading = Completer<void>();
    final container = ProviderContainer(
      overrides: [
        statisticsInitialLoader.overrideWith((ref) async {
          await loading.future;
          return [];
        }),
        charaDetailRecordStorageLoaderProvider.overrideWith(() => _ActiveStore([makeRecord(id: 'jp-record', card: 1)])),
      ],
    );
    await _pump(tester, container, child: const SingleChildScrollView(child: StatisticGroup()));
    await tester.pump();
    expect(find.byType(StaggeredGridTile), findsNWidgets(14));
    expect(find.byType(CountSRankStatisticWidget), findsOneWidget);
  }, skip: isKoreanFactorApp);
}
