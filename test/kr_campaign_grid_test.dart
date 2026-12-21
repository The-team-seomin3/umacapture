import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:umacapture/src/gui/chara_detail/column_spec_dialog.dart';
import 'support/riverpod.dart' show pumpWithContainer;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/chara_detail/campaign_projection.dart';
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/spec/builder.dart';
import 'support/localization.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/campaign_column.dart';
import 'package:umacapture/src/chara_detail/spec/datetime.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/spec/parser.dart';
import 'package:umacapture/src/chara_detail/spec/race_grade.dart';
import 'package:umacapture/src/chara_detail/spec/ranged_integer.dart';
import 'package:umacapture/src/chara_detail/spec/simple_label.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/campaign_queue.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/providers.dart';

import 'package:umacapture/src/gui/statistics.dart';
import 'package:umacapture/src/gui/theme_extensions.dart';

import 'support/kr_campaign_grid.dart';
import 'support/records.dart';

const labels = ['Native', 'Island'];
Map<String, dynamic> _row(String? grade, [int? sid]) => {
  'grade': grade,
  'position': 1,
  'title_sid': sid,
  'title_gid': sid == null ? null : 100 + sid,
  'candidate_sids': [?sid],
  'status': sid == null ? 'unresolved' : 'resolved',
};
Map<String, dynamic> _field(Object? value) => {'status': value == null ? 'unresolved' : 'resolved', 'value': value};
Map<String, dynamic> _report(List<Map<String, dynamic>> races, {String? date = '2026/06/01', bool coverage = true}) {
  final wins = races.where((r) => r['grade'] == 'G1').length;
  final unknown = races.where((r) => r['grade'] == null).length;
  return {
    'schema_version': 1,
    'fields': {
      'fans': _field(0),
      'scenario': _field(1),
      'trained_date': _field(date),
      'race_summary': _field({'races': races.length + (coverage ? 0 : 1), 'wins': races.length}),
    },
    'races': races,
    'complete': coverage && races.every((r) => r['status'] == 'resolved') && date != null,
    'race_summary_matches': coverage,
    'known_g1_wins': wins,
    'unclassified_wins': unknown,
    'g1_wins': coverage && unknown == 0 ? wins : null,
  };
}

CampaignProjection _decode(Map<String, dynamic> report) => CampaignProjection.fromReport(
  report,
  nativePlacings: [for (final _ in report['races'] as List) 1],
  titleGids: {1: 101, 2: 102},
  g1Sids: {1, 2},
  scenarioLabels: labels,
  scenarioAliases: {
    'Island': ['무인도'],
  },
);

Grid _grid(CampaignProjection projection, List<ColumnSpec> specs) {
  final container = ProviderContainer.test(
    overrides: [
      displayedRecordsProvider.overrideWithValue([
        makeRecord(id: 'a', card: 1, fans: 99, trainedDate: '2025/01/02', races: [race(2), race(2)]),
      ]),
      currentColumnSpecsProvider.overrideWithValue(specs),
      labelMapProvider.overrideWithValue({
        LabelKeys.campaignScenario: labels,
        LabelKeys.raceStrategy: ['Run', 'Lead', 'Late', 'End'],
      }),
      raceGradeSidProvider('grade_g1').overrideWithValue({1, 2}),
      campaignProjectionsProvider.overrideWithValue({'a': projection}),
    ],
  );
  container.read(pinnedRecordIdsProvider.notifier).set({});
  return container.read(currentGridProvider);
}

void main() {
  setUpAll(initializeMappers);
  test('scenario picker follows the checked-in first aliases in arbitrary module order', () {
    final aliases = jsonDecode(File('tool/kr_campaign_ocr/scenario_aliases.v1.json').readAsStringSync()) as Map;
    final titles = ['Unmapped', ...aliases.keys.cast<String>().toList().reversed];
    expect(campaignScenarioOptions(campaignTestSpecs()[1] as SimpleLabelColumnSpec, titles), [
      for (final title in titles) isKoreanFactorApp && aliases.containsKey(title) ? aliases[title].first : title,
    ]);
  });

  testWidgets('scenario chips need no projections and preserve the Island SID through a saved filter', (tester) async {
    loadAppTranslations();
    const island = '無人島へようこそ\n-DESIGN YOUR ISLAND-';
    const titles = ['Unmapped', island];
    final spec = campaignTestSpecs()[1] as SimpleLabelColumnSpec;
    final clone = specCloneProvider(spec.id);
    final container = ProviderContainer(
      overrides: [
        clone.overrideWithBuild((ref, notifier) => spec),
        labelMapProvider.overrideWithValue({LabelKeys.campaignScenario: titles}),
        campaignProjectionsProvider.overrideWithValue({}),
      ],
    );
    final notify = ChangeNotifier();
    addTearDown(notify.dispose);
    await pumpWithContainer(
      tester,
      container,
      MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: spec.selector(notify))),
      ),
    );
    final name = isKoreanFactorApp ? '무인도에 어서 오세요 -DESIGN YOUR ISLAND-' : island.replaceAll('\n', ' ');
    expect(find.widgetWithText(FilterChip, name), findsOneWidget);
    await tester.tap(find.widgetWithText(FilterChip, 'Unmapped'));
    await tester.pumpAndSettle();
    final saved = ColumnSpecMapper.fromMap(container.read(clone).toMap()) as SimpleLabelColumnSpec;
    expect(saved.predicate.rejects, {0});
    expect(saved.tooltip(container.read(containerRefProvider)), contains(name));
  });

  test('registration column follows its own label, shelf filters and saved predicate', () {
    loadAppTranslations();
    CampaignProjection inheritance(int? sid, String? date) => CampaignProjection.fromReport(
      {
        'schema_version': 1,
        'record_type': 'InheritanceOnly',
        'complete': sid != null && date != null,
        'fields': {'scenario': _field(sid), 'registration_date': _field(date)},
      },
      inheritanceOnly: true,
      nativePlacings: [],
      titleGids: {},
      g1Sids: {},
      scenarioLabels: labels,
      scenarioAliases: {
        'Native': ['뉴 트랙'],
        'Island': ['무인도'],
      },
    );
    expect(() => inheritance(0, '2026/02/29'), throwsFormatException);
    final standard = _report([]);
    standard['fields']['registration_date'] = _field('2026/07/01');
    final projections = {
      'standard': _decode(standard),
      'zero': inheritance(0, '2026/02/28'),
      'missing': inheritance(1, null),
      'unknown': inheritance(null, '2026/03/02'),
      'legacy': _decode(_report([])),
    };
    final records = [
      for (final id in [...projections.keys, 'unconfirmed'])
        makeRecord(
          id: id,
          card: 1,
          recordType: ['standard', 'legacy'].contains(id) ? RecordType.standard : RecordType.inheritanceOnly,
        ),
    ];
    List<ColumnSpec> selected = [];
    final container = ProviderContainer.test(
      overrides: [
        displayedRecordsProvider.overrideWithValue(records),
        currentColumnSpecsProvider.overrideWith((ref) => selected),
        labelMapProvider.overrideWithValue({LabelKeys.campaignScenario: labels, LabelKeys.raceStrategy: <String>[]}),
        campaignProjectionsProvider.overrideWithValue(projections),
        factorInfoProvider.overrideWithValue([]),
        charaDetailRecordRatingStorageDataProvider.overrideWithBuild((ref, notifier) => []),
        charaDetailRecordMemoStorageDataProvider.overrideWithBuild((ref, notifier) => []),
      ],
    );
    container.read(pinnedRecordIdsProvider.notifier).set({});
    final options = container.read(columnBuilderProvider).where((item) => item.title == '등록일');
    expect(options.length, isKoreanFactorApp ? 1 : 0);
    if (!isKoreanFactorApp) return;
    final ref = container.read(containerRefProvider);
    final date = options.single.build(ref) as DateTimeColumnSpec;
    final scenario = campaignTestSpecs()[1] as SimpleLabelColumnSpec;
    Grid grid(List<ColumnSpec> columns) {
      selected = columns;
      container.invalidate(currentColumnSpecsProvider);
      return container.read(currentGridProvider);
    }

    final rows = {
      for (final row in grid([scenario, date]).rows) row.getUserData<CharaDetailRecord>()!.id: row.cells,
    };
    expect(rows.length, 6);
    expect(rows['zero']!['scenario']!.value, '뉴 트랙');
    expect(rows['missing']!['scenario']!.value, '무인도');
    for (final id in ['unconfirmed', 'unknown']) {
      expect(rows[id]!['scenario']!.getUserData<CampaignGridCellData>()!.display, '미확인');
    }
    for (final id in ['legacy', 'unconfirmed', 'missing']) {
      final cell = rows[id]![date.id]!;
      expect(cell.value, '');
      expect(cell.getUserData<CampaignGridCellData>()!.csv, '');
    }
    expect(rows['standard']![date.id]!.value, '2026-07-01');
    expect(rows['zero']![date.id]!.value, '2026-02-28');
    expect(rows['unknown']![date.id]!.value, '2026-03-02');
    expect(campaignFilterValues(ref, date)..sort(), [
      DateTime(2026, 2, 28),
      DateTime(2026, 3, 2),
      DateTime(2026, 7, 1),
    ]);
    final filter = date.copyWith(predicate: IsInRangeDateTimePredicate(max: DateTime(2026, 3, 2)));
    final saved = ColumnSpecMapper.fromMap(filter.toMap());
    expect(grid([saved]).rows.map((r) => r.getUserData<CharaDetailRecord>()!.id), unorderedEquals(['zero', 'unknown']));
    final onlyIsland = scenario.copyWith(predicate: SimpleLabelPredicate(rejects: {0}));
    expect(
      grid([onlyIsland]).rows.map((row) => row.getUserData<CharaDetailRecord>()!.id),
      unorderedEquals(['missing', 'standard', 'legacy']),
    );
    final onlyZero = scenario.copyWith(predicate: SimpleLabelPredicate(rejects: {1}));
    expect(grid([onlyZero]).rows.single.getUserData<CharaDetailRecord>()!.id, 'zero');
  });

  test('only a covered first strategy counts, independently of title resolution', () {
    final later = _row('G3')..['strategy'] = 3;
    final first = _row('G1', 1)..['strategy'] = 0;
    expect(_decode(_report([first, later])).strategy, 0);
    expect(_decode(_report([first, later], coverage: false)).strategy, isNull);
    expect(_decode(_report([_row('G1', 1), later])).strategy, isNull);
    expect(_decode(_report([])).strategy, isNull);
    for (final bad in [-1, 4, true, 1.0, '1']) {
      expect(() => _decode(_report([first, _row('G3')..['strategy'] = bad])), throwsFormatException);
    }
  });
  test('strategy display, filter and chart agree without changing native CSV', () {
    SimpleLabelColumnSpec spec(Set<int> rejects) => SimpleLabelColumnSpec(
      id: 'style',
      title: 'style',
      parser: RaceStrategyParser(),
      labelKey: LabelKeys.raceStrategy,
      predicate: SimpleLabelPredicate(rejects: rejects),
    );
    final projection = _decode(_report([_row('G1', 1)..['strategy'] = 2, _row('G3')..['strategy'] = 0]));
    final cell = _grid(projection, [spec({})]).rows.single.cells['style']!;
    if (!isKoreanFactorApp) {
      expect(cell.value, 'Run');
      expect(
        _grid(projection, [
          spec({0}),
        ]).rows,
        isEmpty,
      );
      return;
    }
    expect(cell.value, '선입');
    expect(cell.getUserData<CampaignGridCellData>()!.csv, 'Run');
    expect(
      _grid(projection, [
        spec({0}),
      ]).rows,
      hasLength(1),
    );
    expect(
      _grid(projection, [
        spec({2}),
      ]).rows,
      isEmpty,
    );
    CountStrategyChartData chart(CampaignProjection p) => CountStrategyChartData(
      [
        makeRecord(id: 'a', card: 1, races: [race(2), race(2)]),
      ],
      const [],
      AppChartColors.standard().categories,
      projections: {'a': p},
    );
    expect(chart(projection).counts, [0, 0, 1, 0]);
    for (final p in [
      const CampaignProjection.pending(),
      _decode(_report([_row('G1', 1)..['strategy'] = null, _row('G3')..['strategy'] = 3])),
    ]) {
      expect(_grid(p, [spec({})]).rows.single.cells['style']!.getUserData<CampaignGridCellData>()!.display, '미확인');
      expect(
        _grid(p, [
          spec({2}),
        ]).rows,
        isEmpty,
      );
      expect(chart(p).unknownCount, 1);
    }
  });
  test('partial report counts known G1 independently from unresolved non-G1 identities', () {
    final partial = _decode(_report([_row('G1', 1), _row('G3')]));
    expect(partial.complete, isFalse);
    expect(partial.g1Wins, 1);
    expect(partial.countG1({2}), 0);
    expect(partial.countG1({1}), 1);
    final unresolvedWin = _decode(_report([_row('G1')]));
    expect(unresolvedWin.g1Wins, 1);
    expect(unresolvedWin.countG1({1}), null);
    expect(unresolvedWin.countG1({1, 2}), 1);
    expect(unresolvedWin.countG1({77}), 0);
    expect(_decode(_report([_row(null)])).g1Wins, null);
    expect(_decode(_report([_row('G1', 1)], coverage: false)).g1Wins, null);
    expect(_decode(_report([])).g1Wins, 0);
    expect(_decode(_report([_row('PRE-OP')])).g1Wins, 0);
  });

  test('rejects inconsistent grade or reported totals and invalid calendar dates', () {
    expect(() => _decode(_report([_row('G3', 1)])), throwsFormatException);
    expect(() => _decode(_report([_row('G1', 1)])..['g1_wins'] = 0), throwsFormatException);
    expect(() => _decode(_report([], date: '2026/02/30')), throwsFormatException);
  });
  test('grid uses effective sort keys and bound labels with original CSV', () {
    final projection = _decode(_report([_row('G1', 1), _row('G3')]));
    final specs = campaignTestSpecs(selected: {1});
    final grid = _grid(projection, specs);
    final cells = grid.rows.single.cells;
    if (!isKoreanFactorApp) {
      expect(cells['fans']!.value, 99);
      expect(cells['scenario']!.value, 'Native');
      expect(cells['g1']!.value, 2);
      return;
    }
    expect(cells['fans']!.value, 0);
    expect(cells['fans']!.getUserData<CampaignGridCellData>()!.csv, '99');
    expect(cells['scenario']!.value, '무인도');
    expect(cells['scenario']!.getUserData<CampaignGridCellData>()!.csv, 'Native');
    expect(cells['date']!.value, '2026-06-01');
    expect(cells['date']!.getUserData<CampaignGridCellData>()!.csv, '2025-01-02');
    expect(cells['g1']!.value, 1);
    expect(cells['g1']!.getUserData<CampaignGridCellData>()!.csv, '2');
    expect(cells['selection']!.value, 1);
    expect(cells['selection']!.getUserData<CampaignGridCellData>()!.csv, '0');
    final hiddenFilters = <ColumnSpec>[
      (specs[0] as RangedIntegerColumnSpec).copyWith(predicate: IsInRangeIntegerPredicate(max: 0), hidden: true),
      (specs[1] as SimpleLabelColumnSpec).copyWith(predicate: SimpleLabelPredicate(rejects: {0}), hidden: true),
      (specs[2] as DateTimeColumnSpec).copyWith(predicate: IsInRangeDateTimePredicate(min: DateTime(2026))),
      (specs[4] as RaceGradeWinningCountColumnSpec).copyWith(predicate: IsInRangeIntegerPredicate(min: 1)),
    ];
    expect(_grid(projection, hiddenFilters).rows, hasLength(1));
    for (final filter in hiddenFilters) {
      expect(_grid(const CampaignProjection.pending(), [filter]).rows, isEmpty);
    }
    final unresolved = _grid(const CampaignProjection.pending(), specs).rows.single.cells;
    expect(unresolved['fans']!.value, -1);
    expect(unresolved['date']!.getUserData<CampaignGridCellData>()!.display, '미확인');
  });
  test(
    'selector bounds and scenario options include only available values from the displayed shelf',
    () {
      final records = [
        makeRecord(id: 'corrected', card: 1, fans: 91),
        makeRecord(id: 'pending', card: 2, fans: 92),
        makeRecord(id: 'legacy', card: 3, fans: 15, trainedDate: ''),
      ];
      final specs = campaignTestSpecs();
      final container = ProviderContainer.test(
        overrides: [
          displayedRecordsProvider.overrideWithValue(records),
          currentColumnSpecsProvider.overrideWithValue(specs),
          labelMapProvider.overrideWithValue({LabelKeys.campaignScenario: labels}),
          raceGradeSidProvider('grade_g1').overrideWithValue({1, 2}),
          campaignProjectionsProvider.overrideWithValue({
            'corrected': _decode(_report([_row('G1', 1)])),
            'pending': const CampaignProjection.pending(),
          }),
        ],
      );
      final ref = container.read(containerRefProvider).readOnly;
      expect(campaignFilterValues(ref, specs[0] as RangedIntegerColumnSpec), [0, 15]);
      expect(campaignFilterValues(ref, specs[2] as DateTimeColumnSpec), [DateTime(2026, 6, 1)]);
      expect(campaignScenarioOptions(specs[1] as SimpleLabelColumnSpec, labels), labels);
      final grid = container.read(currentGridProvider);
      final legacyCells = grid.rows.singleWhere((r) => r.cells['fans']!.value == 15).cells;
      final missing = legacyCells['date']!.getUserData<CampaignGridCellData>()!;
      expect(missing.display, '미확인');
      expect(missing.source, '원본 기록');
      expect(missing.csv, '1999-12-31');
      expect(legacyCells['date']!.value, '');
      expect(legacyCells['scenario']!.value, 'Native');
    },
    skip: !isKoreanFactorApp,
  );
}
