import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/green_skill_projection.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/builder.dart';
import 'package:umacapture/src/chara_detail/spec/item_cell.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/spec/logic.dart';
import 'package:umacapture/src/chara_detail/spec/skill.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/campaign_queue.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/providers.dart';

import 'support/localization.dart';
import 'support/records.dart';

void main() {
  setUpAll(initializeMappers);
  test('the default green skill builder filters the grid using source categories and shows verified names', () {
    loadAppTranslations();
    const green = GreenSkillPosition(category: GreenSkillCategory.green, skillId: 1, name: '진짜 초록');
    const unnamed = GreenSkillPosition(category: GreenSkillCategory.green);
    const plain = GreenSkillPosition(category: GreenSkillCategory.nonGreen);
    const unknown = GreenSkillPosition(category: GreenSkillCategory.unknown);
    final cases = {
      'green': ([0, 1], const GreenSkillProjection(positions: [green, plain], coverageComplete: true)),
      'replaced': (
        [1, 0],
        const GreenSkillProjection(positions: [green, plain], coverageComplete: true, nativeSkillIds: [0, 1]),
      ),
      'missed': ([0], const GreenSkillProjection(positions: [green], coverageComplete: true)),
      'plain': ([1], const GreenSkillProjection(positions: [plain], coverageComplete: true)),
      'unknown': ([1], const GreenSkillProjection(positions: [unknown], coverageComplete: true)),
      'partial': ([0, 0], const GreenSkillProjection(positions: [unnamed, unknown], coverageComplete: false)),
      'pending': ([1], const GreenSkillProjection.pending()),
    };
    CharaDetailRecord record(String key, List<int> skills) => makeRecord(
      id: key,
      card: 0,
      skills: [for (final id in skills) Skill(id: id)],
    );
    final records = [
      for (final e in cases.entries) record(e.key, e.value.$1),
      record('legacy', [1]),
    ];
    List<ColumnSpec> selected = [];
    final container = ProviderContainer.test(
      overrides: [
        displayedRecordsProvider.overrideWithValue(records),
        currentColumnSpecsProvider.overrideWith((ref) => selected),
        labelMapProvider.overrideWithValue({
          LabelKeys.skill: ['JP plain', 'JP tagged'],
          'race_strategy.name': <String>[],
        }),
        skillDisplayLabelsProvider.overrideWithValue(['기본', '기존 초록']),
        skillInfoProvider.overrideWithValue([
          SkillInfo(0, 0, ['plain'], [], {}),
          SkillInfo(1, 1, ['tagged'], [], {'skill_status_up'}),
        ]),
        factorInfoProvider.overrideWithValue([]),
        charaDetailRecordRatingStorageDataProvider.overrideWithBuild((ref, notifier) => []),
        charaDetailRecordMemoStorageDataProvider.overrideWithBuild((ref, notifier) => []),
        greenSkillProjectionsProvider.overrideWithValue({for (final e in cases.entries) e.key: e.value.$2}),
      ],
    );
    addTearDown(container.dispose);
    container.read(pinnedRecordIdsProvider.notifier).set({});
    final builders = container.read(columnBuilderProvider);
    final ref = container.read(containerRefProvider);
    final defaultGreen = builders.singleWhere((b) => b.builderId == 'skill_status_up').build(ref) as SkillColumnSpec;
    final all = builders.whereType<SkillColumnBuilder>().single.build(ref) as SkillColumnSpec;
    Map<String, ItemCellData> grid(SkillColumnSpec spec, {ColumnSpec? root}) {
      selected = [root ?? spec];
      container.invalidate(currentColumnSpecsProvider);
      return {
        for (final r in container.read(currentGridProvider).rows)
          r.getUserData<CharaDetailRecord>()!.id: r.cells[spec.id]!.getUserData<ItemCellData>()!,
      };
    }

    final greenCells = grid(defaultGreen);
    List<String> names(ItemCellData cell) => [for (final item in cell.items) item.text.whole];
    final nativePlainFilter = all.copyWith(predicate: all.predicate.copyWith(query: {0}));
    Map<String, ItemCellData> combined(LogicMode logic) => grid(
      defaultGreen,
      root: LogicColumnSpec(id: 'logic', title: 'logic', logic: logic, children: [defaultGreen, nativePlainFilter]),
    );
    expect(
      combined(LogicMode.and).keys.toSet(),
      isKoreanFactorApp ? {'green', 'partial', 'missed'} : {'green', 'replaced'},
    );
    expect(
      combined(LogicMode.or).keys.toSet(),
      isKoreanFactorApp
          ? {'green', 'partial', 'missed', 'legacy', 'replaced'}
          : cases.keys.followedBy(['legacy']).toSet(),
    );
    if (!isKoreanFactorApp) {
      expect(greenCells.keys.toSet(), {'green', 'plain', 'unknown', 'pending', 'legacy', 'replaced'});
      expect(names(greenCells['green']!), ['기존 초록']);
      return;
    }
    expect(greenCells.keys.toSet(), {'green', 'missed', 'partial', 'legacy'});
    expect(names(greenCells['green']!), ['진짜 초록']);
    expect(names(greenCells['partial']!), ['미확인', '미확인']);
    expect(names(greenCells['legacy']!), ['기존 초록']);
    expect(greenCells['green']!.csv, 'JP tagged');
    expect(names(greenCells['missed']!), ['진짜 초록']);
    expect(greenCells['missed']!.csv, isEmpty);
    final allCells = grid(all);
    expect(names(allCells['green']!), ['진짜 초록', '미확인']);
    expect(names(allCells['plain']!), ['미확인']);
    expect(names(allCells['pending']!), ['미확인']);
    expect(names(allCells['replaced']!), ['미확인']);
    expect(allCells['green']!.csv, 'JP plain,JP tagged');
    final counts = grid(
      defaultGreen.copyWith(
        predicate: defaultGreen.predicate.copyWith(notation: SkillNotation(mode: SkillNotationMode.count)),
      ),
    );
    expect(counts['green']!.summary, '1');
    expect(counts['partial']!.summary, '미확인');
    expect(records.first.skills.map((s) => s.id), [0, 1]);
  });
}
