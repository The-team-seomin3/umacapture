import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/builder.dart';
import 'package:umacapture/src/chara_detail/spec/factor.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/providers.dart';

import 'support/localization.dart';
import 'support/records.dart';

void main() {
  setUpAll(initializeMappers);

  test('color shortcuts preserve KR rows and respect saved star filters', () {
    loadAppTranslations();
    const inheritance = RecordType.inheritanceOnly;
    final records = [
      makeRecord(id: 'both', card: 0, self: [Factor(0, 1), Factor(1, 1)]),
      makeRecord(id: 'blue', card: 0, recordType: inheritance, parent1: [Factor(0, 2)]),
      makeRecord(id: 'red', card: 0, recordType: inheritance, self: [Factor(1, 2)]),
      makeRecord(id: 'empty', card: 0, recordType: inheritance),
    ];
    List<ColumnSpec> selected = [];
    final container = ProviderContainer.test(
      overrides: [
        displayedRecordsProvider.overrideWithValue(records),
        currentColumnSpecsProvider.overrideWith((ref) => selected),
        labelMapProvider.overrideWithValue({
          LabelKeys.factor: ['blue', 'red'],
          LabelKeys.raceStrategy: <String>[],
        }),
        factorDisplayLabelsProvider.overrideWithValue(['blue', 'red']),
        factorInfoProvider.overrideWithValue([
          FactorInfo(sid: 0, sortKey: 0, names: ['blue'], descriptions: [], tags: {'factor_status'}),
          FactorInfo(sid: 1, sortKey: 1, names: ['red'], descriptions: [], tags: {'factor_aptitude'}),
        ]),
        charaDetailRecordRatingStorageDataProvider.overrideWithBuild((ref, notifier) => []),
        charaDetailRecordMemoStorageDataProvider.overrideWithBuild((ref, notifier) => []),
      ],
    );
    addTearDown(container.dispose);
    container.read(pinnedRecordIdsProvider.notifier).set({});
    final builders = container.read(columnBuilderProvider);
    final ref = container.read(containerRefProvider);
    FactorColumnSpec build(String id) => builders.singleWhere((b) => b.builderId == id).build(ref) as FactorColumnSpec;
    Set<String> visible(List<ColumnSpec> columns) {
      selected = columns;
      container.invalidate(currentColumnSpecsProvider);
      return {for (final row in container.read(currentGridProvider).rows) row.getUserData<CharaDetailRecord>()!.id};
    }

    final blue = build('factor_status');
    final red = build('factor_aptitude');
    final all = records.map((record) => record.id).toSet();
    expect(visible([blue]), isKoreanFactorApp ? all : {'both', 'blue'});
    expect(visible([red]), isKoreanFactorApp ? all : {'both', 'red'});
    expect(visible([blue, red]), isKoreanFactorApp ? all : {'both'});
    expect(
      visible([
        for (final spec in [blue, red]) ColumnSpecMapper.fromMap(spec.toMap()),
      ]),
      isKoreanFactorApp ? all : {'both'},
    );
    expect(visible([blue]), isKoreanFactorApp ? all : {'both', 'blue'});
    final filter = red.copyWith(predicate: red.predicate.copyWith(element: red.predicate.element.copyWith(star: 2)));
    expect(visible([ColumnSpecMapper.fromMap(filter.toMap())]), {'red'});
    expect(build('factor_scenario').predicate.element.star, 1);
  });
}
