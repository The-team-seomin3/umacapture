import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/numeric_projection.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/campaign_column.dart';
import 'package:umacapture/src/chara_detail/spec/chara_rank.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/spec/parser.dart';
import 'package:umacapture/src/chara_detail/spec/ranged_integer.dart';
import 'package:umacapture/src/chara_detail/spec/ranged_label.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/campaign_queue.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/providers.dart';

import 'support/kr_numeric_grid.dart';
import 'support/records.dart';

void main() {
  setUpAll(initializeMappers);

  final records = [
    makeRecord(id: 'verified', card: 1, evaluationValue: 19),
    makeRecord(id: 'partial', card: 2, evaluationValue: 21),
    makeRecord(id: 'legacy', card: 3, evaluationValue: 10),
    makeRecord(id: 'inheritance', card: 4, recordType: RecordType.friendInheritance),
  ];
  final specs = numericTestSpecs();
  final score = specs.first as RangedIntegerColumnSpec;
  final rank = specs.last as CharaRankColumnSpec;
  const verified = NumericProjection(score: 20, speed: 100, stamina: 101, power: 102, guts: 103, intelligence: 104);
  ProviderContainer setup(List<ColumnSpec> columns) {
    final container = ProviderContainer.test(
      overrides: [
        displayedRecordsProvider.overrideWithValue(records),
        currentColumnSpecsProvider.overrideWithValue(columns),
        charaRankBorderProvider.overrideWithValue([10, 20]),
        labelMapProvider.overrideWithValue({
          LabelKeys.charaRank: ['C', 'B', 'A'],
          LabelKeys.aptitude: ['G'],
        }),
        numericProjectionsProvider.overrideWithValue({
          'verified': verified,
          'partial': const NumericProjection(speed: 0),
          'inheritance': verified,
        }),
      ],
    );
    container.read(pinnedRecordIdsProvider.notifier).set({});
    return container;
  }

  test(
    'score, derived rank and each stat reach the management grid; native export, aptitude and inheritance survive',
    () {
      final aptitudes = [
        TurfGroundAptitudeParser(),
        DirtGroundAptitudeParser(),
        ShortRangeAptitudeParser(),
        MileRangeAptitudeParser(),
        MiddleRangeAptitudeParser(),
        LongRangeAptitudeParser(),
        LeadPaceAptitudeParser(),
        WithPaceAptitudeParser(),
        OffPaceAptitudeParser(),
        LateChargeAptitudeParser(),
      ];
      final grid = setup([
        ...specs,
        for (final parser in aptitudes)
          RangedLabelColumnSpec(
            id: parser.type,
            title: parser.type,
            parser: parser,
            labelKey: LabelKeys.aptitude,
            predicate: IsInRangeIntegerPredicate(),
          ),
      ]).read(currentGridProvider);
      final rows = {for (final r in grid.rows) r.getUserData<CharaDetailRecord>()!.id: r.cells};
      final cells = rows['verified']!;
      expect([
        for (final s in specs) cells[s.id]!.value,
      ], isKoreanFactorApp ? [20, 100, 101, 102, 103, 104, 2] : [19, 0, 0, 0, 0, 0, 1]);
      expect([for (final s in specs) cells[s.id]!.getUserData<CellData>()!.csv], ['19', '0', '0', '0', '0', '0', 'B']);
      for (final parser in aptitudes) {
        final cell = cells[parser.type]!;
        expect(cell.value, 0);
        expect(cell.getUserData<RangedLabelCellData>()!.label, 'G');
      }
      expect(records.first.evaluationValue, 19);
      expect(records.first.trainee.rank, 0);
      expect(records.first.status.speed, 0);
      expect(rows['legacy']!['rank']!.value, 1);
      expect(rows['inheritance']!['rank']!.value, evaluationValueAbsent);
      expect(rows['inheritance']!['speed']!.value, 0);
      if (!isKoreanFactorApp) {
        expect(rows['partial']!['score']!.value, 21);
        return;
      }
      final scoreType = grid.columns.singleWhere((c) => c.field == 'score').type;
      expect(scoreType.compare(cells['score']!.value, rows['partial']!['score']!.value), greaterThan(0));
      expect(cells['rank']!.getUserData<CampaignGridCellData>()!.display, 'A');
      expect(rows['partial']!['score']!.value, -1);
      expect(rows['partial']!['rank']!.getUserData<CampaignGridCellData>()!.display, '미확인');
      expect(rows['partial']!['speed']!.value, 0);
      expect(rows['partial']!['stamina']!.getUserData<CampaignGridCellData>()!.display, '미확인');
      expect(rows['inheritance']!['rank']!.getUserData<CampaignGridCellData>()!.display, absentValueLabel);
    },
  );

  test(
    'corrected range predicates and selector bounds exclude unknown values and include verified zero',
    () {
      final speed = specs[1] as RangedIntegerColumnSpec;
      List<String> selected(ColumnSpec spec) => [
        for (final row in setup([spec]).read(currentGridProvider).rows) row.getUserData<CharaDetailRecord>()!.id,
      ];
      expect(selected(rank.copyWith(predicate: IsInRangeIntegerPredicate(min: 2))), ['verified']);
      expect(selected(score.copyWith(predicate: IsInRangeIntegerPredicate(max: 19))), ['legacy', 'inheritance']);
      expect(selected(speed.copyWith(predicate: IsInRangeIntegerPredicate(max: 0))), [
        'partial',
        'legacy',
        'inheritance',
      ]);
      final ref = setup(specs).read(containerRefProvider).readOnly;
      expect(campaignFilterValues(ref, rank), [2, 1, -1]);
      expect(campaignFilterValues(ref, score), [20, 10, -1]);
      expect(campaignFilterValues(ref, speed), [100, 0, 0, 0]);
    },
    skip: !isKoreanFactorApp,
  );
}
