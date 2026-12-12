import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/builder.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/spec/simple_label.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/utils.dart';
import 'package:umacapture/src/gui/chara_detail/column_builder_dialog.dart';
import 'package:umacapture/src/gui/chara_detail/column_spec_dialog.dart';
import 'package:umacapture/src/gui/common.dart';

import 'support/localization.dart';
import 'support/records.dart';
import 'support/riverpod.dart';

const _moduleLabels = ['逃げ', '先行', '差し', '追込'];
const _krLabels = ['도주', '선행', '선입', '추입'];
const _open = ValueKey('open-strategy-columns');

class _Selection extends ColumnSpecSelection {
  @override
  List<ColumnSpec> build() => [];

  @override
  void replaceById(ColumnSpec spec) => state = AsyncData([spec]);

  @override
  void clear() => state = const AsyncData([]);
}

ProviderContainer _container() => ProviderContainer(
  overrides: [
    labelMapProvider.overrideWithValue({LabelKeys.raceStrategy: _moduleLabels}),
    factorInfoProvider.overrideWithValue([]),
    charaDetailRecordRatingStorageDataProvider.overrideWithBuild((ref, notifier) => []),
    charaDetailRecordMemoStorageDataProvider.overrideWithBuild((ref, notifier) => []),
    currentColumnSpecsLoaderProvider.overrideWith(_Selection.new),
  ],
);

void main() {
  setUpAll(() {
    initializeMappers();
    loadAppTranslations(locale: Locale(isKoreanFactorApp ? 'ko' : 'ja'));
  });

  testWidgets('add-column presets and reopened strategy editor use the variant labels', (tester) async {
    final container = _container();
    final ref = container.read(containerRefProvider);
    final names = isKoreanFactorApp ? _krLabels : _moduleLabels;
    final notifier = ChangeNotifier();
    addTearDown(notifier.dispose);
    await pumpWithContainer(
      tester,
      container,
      MaterialApp(
        home: Scaffold(
          body: DialogLayer(
            child: Consumer(
              builder: (context, widgetRef, _) {
                final specs = widgetRef.watch(currentColumnSpecsLoaderProvider).asData?.value ?? [];
                return Column(
                  children: [
                    TextButton(
                      key: _open,
                      onPressed: () => ColumnBuilderDialog.show(widgetRef.base),
                      child: const Text('Open'),
                    ),
                    if (specs.isNotEmpty) specs.single.selector(notifier),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(_open));
    await tester.pumpAndSettle();
    final dialog = find.byType(ColumnBuilderDialog);
    Finder strategyChip(String name) => find.descendant(
      of: dialog,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is ActionChip &&
            widget.label is Text &&
            (widget.label as Text).data == name &&
            widget.tooltip == "$tr_columns.descriptions.strategy".tr(args: [name]),
      ),
    );
    for (final name in names) {
      expect(strategyChip(name), findsOneWidget);
    }
    final first = strategyChip(names.first);
    final tooltip = tester.widget<ActionChip>(first).tooltip;
    expect(tooltip, contains(names.first));
    if (isKoreanFactorApp) expect(tooltip, isNot(contains(_moduleLabels.first)));
    await tester.ensureVisible(first);
    await tester.tap(first);
    await tester.pumpAndSettle();
    final saved = container.read(currentColumnSpecsProvider).single as SimpleLabelColumnSpec;
    expect(saved.builderId, 'race_strategy_0');
    expect(saved.title, _moduleLabels.first);
    expect(saved.predicate.rejects, {1, 2, 3});

    final renamed = saved.copyWith(title: 'My saved title');
    final reloaded = ColumnSpecMapper.fromMap(renamed.toMap()) as SimpleLabelColumnSpec;
    final selection = container.read(currentColumnSpecsLoaderProvider.notifier) as _Selection;
    selection.clear();
    await tester.pumpAndSettle();
    selection.replaceById(reloaded);
    await tester.pumpAndSettle();
    expect(reloaded.title, 'My saved title');
    expect(reloaded.plutoColumn(ref).title, 'My saved title');
    expect(columnDescriptionOf(ref, reloaded).text, contains(names.first));
    expect(reloaded.tooltip(ref), contains(names.first));

    final zero = find.widgetWithText(FilterChip, names[0]);
    final one = find.widgetWithText(FilterChip, names[1]);
    expect(tester.widget<FilterChip>(zero).selected, isTrue);
    expect(tester.widget<FilterChip>(one).selected, isFalse);
    await tester.tap(one);
    await tester.pumpAndSettle();
    final edited = container.read(specCloneProvider(reloaded.id)) as SimpleLabelColumnSpec;
    expect(edited.predicate.rejects, {2, 3});
    expect(edited.evaluate(ref, [0, 1, 2, 3, 19]), [true, true, false, false, true]);
  });

  test('grid cells retain native sorting and CSV values including an unknown index', () {
    final container = _container();
    addTearDown(container.dispose);
    final ref = container.read(containerRefProvider);
    final preset = container
        .read(columnBuilderProvider)
        .singleWhere((builder) => builder.builderId == 'race_strategy_0');
    final spec = preset.build(ref) as SimpleLabelColumnSpec;
    final records = [
      for (final index in [0, 1, 2, 3, 19])
        CharaDetailRecordMapper.fromMap(
          makeRecord(id: 'column-$index', card: 1).toMap()
            ..update('metadata', (value) => <String, dynamic>{...value as Map<String, dynamic>, 'strategy': index}),
        ),
    ];
    final values = spec.parse(ref, records);
    expect(values, [0, 1, 2, 3, 19]);
    final cell = spec.cellBuilder(ref);
    final names = isKoreanFactorApp ? _krLabels : _moduleLabels;
    for (final index in values) {
      final shown = cell(index);
      final data = shown.getUserData<SimpleLabelCellData>()!;
      final raw = index < _moduleLabels.length ? _moduleLabels[index] : '19';
      expect(shown.value, raw);
      expect(data.csv, raw);
      expect(data.display, index < names.length ? names[index] : '19');
    }
    expect(spec.plutoColumn(ref).title, _moduleLabels.first);
  });
}
