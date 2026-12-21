import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:umacapture/src/gui/chara_detail/column_spec_dialog.dart';
import 'package:umacapture/src/gui/common.dart' show IntStepperField;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/builder.dart';
import 'package:umacapture/src/chara_detail/spec/factor.dart';
import 'package:umacapture/src/chara_detail/spec/green_factor.dart';
import 'package:umacapture/src/chara_detail/spec/green_factor_catalog_io.dart';
import 'package:umacapture/src/chara_detail/spec/item_cell.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/spec/reviewed_factors.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/campaign_queue.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/providers.dart';

import 'support/localization.dart';
import 'support/records.dart';

void main() {
  setUpAll(initializeMappers);
  test('KR skill icon classification joins by GID, with absent and duplicate links unknown', () {
    const skills = '[{"sid":0,"gid":50},{"sid":1,"gid":80},{"sid":2,"gid":3},{"sid":3,"gid":50},{"sid":3,"gid":80}]';
    final report = jsonEncode({
      'version': 1,
      'master_sha256': 'pin',
      'known': [50, 80],
      'green': [50],
    });
    expect(linkSkillIcons(skills, report, 'pin'), {0: true, 1: false});
    expect(() => linkSkillIcons(skills, report, 'another'), throwsFormatException);
  });
  test('reviewed green white factors and the learned skill filter remain independent', () async {
    loadAppTranslations();
    const green = Factor(0, 2), plain = Factor(1, 3), unique = Factor(2, 1), missing = Factor(3, 1);
    const learned = Skill(id: 1);
    final records = [
      makeRecord(id: 'only', card: 0, recordType: RecordType.inheritanceOnly),
      makeRecord(id: 'both', card: 0, skills: [learned]),
      makeRecord(id: 'learned', card: 0, skills: [learned]),
      makeRecord(id: 'neither', card: 0),
      makeRecord(id: 'unknown', card: 0),
      makeRecord(id: 'native', card: 0, self: [green]),
    ];
    const reviewed = <String, FactorSet>{
      'only': FactorSet([plain], [green], [green]),
      'both': FactorSet([green, missing], [], []),
      'learned': FactorSet([plain], [], []),
      'neither': FactorSet([unique], [], []),
      'unknown': FactorSet([missing], [], []),
    };
    const labels = ['green', 'plain', 'unique', 'missing'];
    List<ColumnSpec> selected = [];
    final c = ProviderContainer.test(
      overrides: [
        displayedRecordsProvider.overrideWithValue(records),
        currentColumnSpecsProvider.overrideWith((ref) => selected),
        labelMapProvider.overrideWithValue({
          LabelKeys.factor: labels,
          LabelKeys.skill: ['plain', 'learned'],
          LabelKeys.raceStrategy: <String>[],
        }),
        factorDisplayLabelsProvider.overrideWithValue(labels),
        skillDisplayLabelsProvider.overrideWithValue(['plain', 'learned']),
        skillInfoProvider.overrideWithValue([
          SkillInfo(0, 0, ['plain'], [], {}),
          SkillInfo(1, 1, ['learned'], [], {'skill_status_up'}),
        ]),
        factorInfoProvider.overrideWithValue([
          for (final (i, name) in labels.indexed)
            FactorInfo(
              sid: i,
              sortKey: i,
              names: [name],
              descriptions: [],
              skillSid: i == 2 ? 0 : i,
              tags: {i == 2 ? 'factor_unique_skill' : 'factor_normal_skill'},
            ),
        ]),
        greenSkillProjectionsProvider.overrideWithValue({}),
        greenSkillIconsProvider.overrideWith((ref) async => {0: true, 1: false}),
        managementFactorsProvider.overrideWithValue(
          ManagementFactors({
            for (final e in reviewed.entries) e.key: (source: FactorSource.reviewed, factors: e.value),
          }),
        ),
        charaDetailRecordRatingStorageDataProvider.overrideWithBuild((ref, notifier) => []),
        charaDetailRecordMemoStorageDataProvider.overrideWithBuild((ref, notifier) => []),
      ],
    );
    addTearDown(c.dispose);
    c.read(pinnedRecordIdsProvider.notifier).set({});
    final builders = c.read(columnBuilderProvider);
    expect(builders.any((b) => b.builderId == greenFactorBuilderId), isKoreanFactorApp);
    if (!isKoreanFactorApp) return;
    final ref = c.read(containerRefProvider);
    await c.read(greenSkillIconsProvider.future);
    final original = builders.singleWhere((b) => b.builderId == greenFactorBuilderId).build(ref);
    final spec = ColumnSpecMapper.fromMap(original.toMap()) as FactorColumnSpec;
    final skills = builders.singleWhere((b) => b.builderId == 'skill_status_up').build(ref);
    Map<String, String> grid(FactorColumnSpec factor, {bool withSkills = false}) {
      selected = [factor, if (withSkills) skills.withHidden(true)];
      c.invalidate(currentColumnSpecsProvider);
      return {
        for (final row in c.read(currentGridProvider).rows)
          row.getUserData<CharaDetailRecord>()!.id: row.cells[spec.id]!.getUserData<ItemCellData>()!.csv,
      };
    }

    final all = grid(spec);
    expect(all.keys, unorderedEquals(records.map((e) => e.id)));
    expect(all['only'], contains('green (4)'));
    expect(all['both'], contains('green (2)'));
    expect(all['both'], contains('미확인'));
    expect(all['unknown'], '미확인');
    expect(all['native'], '미확인');
    expect(all['neither'], isEmpty);
    expect(grid(spec, withSkills: true).keys, unorderedEquals(['both', 'learned']));
    FactorColumnSpec minStars(int n) => spec.copyWith(
      predicate: spec.predicate.copyWith(element: spec.predicate.element.copyWith(star: n)),
    );
    expect(grid(minStars(1)).keys, unorderedEquals(['only', 'both']));
    expect(grid(minStars(1), withSkills: true).keys, ['both']);
    expect(grid(minStars(3)).keys, ['only']);
    expect(grid(minStars(1).withSubject(FactorSearchSubjectMode.trainee)).keys, ['both']);
  });

  testWidgets('green selector saves aggregate thresholds across multiple distinct factors', (tester) async {
    if (!isKoreanFactorApp) return;
    loadAppTranslations();
    await tester.binding.setSurfaceSize(const Size(1500, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final save = ChangeNotifier();
    addTearDown(save.dispose);
    final seed = ProviderContainer.test(
      overrides: [
        labelMapProvider.overrideWithValue({LabelKeys.raceStrategy: <String>[]}),
        factorInfoProvider.overrideWithValue([]),
        charaDetailRecordRatingStorageDataProvider.overrideWithBuild((ref, notifier) => []),
        charaDetailRecordMemoStorageDataProvider.overrideWithBuild((ref, notifier) => []),
      ],
    );
    final source =
        seed
                .read(columnBuilderProvider)
                .singleWhere((b) => b.builderId == greenFactorBuilderId)
                .build(seed.read(containerRefProvider))
            as FactorColumnSpec;
    final clone = specCloneProvider(source.id);
    final c = ProviderContainer.test(
      overrides: [
        clone.overrideWithBuild((ref, notifier) => source),
        factorInfoProvider.overrideWithValue([
          for (final sid in [0, 1])
            FactorInfo(
              sid: sid,
              sortKey: sid,
              names: ['f$sid'],
              descriptions: [],
              tags: {'factor_normal_skill'},
              skillSid: sid,
            ),
        ]),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FactorColumnSelector(specId: source.id, onDecided: save),
            ),
          ),
        ),
      ),
    );
    const pair = [Factor(0, 2), Factor(1, 2)];
    for (final subject in FactorSearchSubjectMode.values) {
      final trainee = subject == FactorSearchSubjectMode.trainee;
      final rows = [
        FactorSet(pair, trainee ? [] : pair, trainee ? [] : pair),
        const FactorSet([Factor(0, 2)], [], []),
      ];
      for (final mode in FactorSearchElementMode.values) {
        final stars = mode == FactorSearchElementMode.starOnly;
        final limit = (stars ? 4 : 2) * (trainee ? 1 : 3);
        c
            .read(clone.notifier)
            .update(
              (s) => source.copyWith(
                predicate: source.predicate.copyWith(
                  subject: subject,
                  element: FactorSearchElement(mode: mode, star: 2, count: 1),
                ),
              ),
            );
        await tester.pumpAndSettle();
        final field = find.descendant(
          of: find.byType(IntStepperField).at(stars ? 0 : 1),
          matching: find.byType(TextField),
        );
        await tester.enterText(field, '$limit');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        save.notifyListeners();
        final saved = ColumnSpecMapper.fromMap(c.read(clone).toMap()) as FactorColumnSpec;
        expect(stars ? saved.predicate.element.star : saved.predicate.element.count, limit);
        expect(saved.predicate.query, isEmpty);
        expect(saved.evaluate(c.read(containerRefProvider), rows), [true, false]);
      }
    }

    // Reproduce the installed preset transition without a second stepper click.
    c
        .read(clone.notifier)
        .update(
          (_) => source.copyWith(
            predicate: source.predicate.copyWith(
              element: FactorSearchElement(mode: FactorSearchElementMode.starOnly, star: 14, count: 1),
            ),
          ),
        );
    await tester.pumpAndSettle();
    expect(tester.widget<IntStepperField>(find.byType(IntStepperField).first).value, 14);
    await tester.tap(find.byType(PopupMenuButton<FactorSearchElementMode>));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuItem<FactorSearchElementMode>).last);
    await tester.pumpAndSettle();
    final edited = c.read(clone) as FactorColumnSpec;
    expect(edited.predicate.element.mode, FactorSearchElementMode.starAndCount);
    expect(edited.predicate.element.star, 3);
    expect(tester.widget<IntStepperField>(find.byType(IntStepperField).first).value, 3);
    save.notifyListeners();
    final restored = ColumnSpecMapper.fromMap(c.read(clone).toMap()) as FactorColumnSpec;
    expect(restored.predicate.element.star, 3);
    expect(
      restored.evaluate(c.read(containerRefProvider), const [
        FactorSet([Factor(0, 3)], [], []),
        FactorSet([Factor(0, 2)], [], []),
      ]),
      [true, false],
    );
  });
}
