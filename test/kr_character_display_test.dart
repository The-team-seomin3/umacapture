import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/character.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/spec/parser.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/path_entity.dart';
import 'package:umacapture/src/core/providers.dart';
import 'package:umacapture/src/gui/chara_detail/column_spec_dialog.dart';

import 'support/localization.dart';

const _mapped = '[의상] 캐릭터';
final _cards = [
  CharaCardInfo(0, 41, ['上流', 'Source Alias']),
  CharaCardInfo(1, 12, ['未確認']),
];

CharacterCardColumnSpec _spec(Set<int> rejects) => CharacterCardColumnSpec(
  id: 'c',
  title: 'Card',
  parser: CharaCardParser(),
  predicate: CharacterCardPredicate(rejects: rejects),
);

void main() {
  setUpAll(() {
    initializeMappers();
    loadAppTranslations();
  });

  test('card names feed CSV while card IDs, sort and module fallback are preserved', () {
    for (final displayNames in [
      <int, String>{0: _mapped},
      <int, String>{},
    ]) {
      final container = ProviderContainer.test(
        overrides: [
          charaCardInfoProvider.overrideWithValue(_cards),
          cardDisplayNamesProvider.overrideWithValue(displayNames),
        ],
      );
      final ref = container.read(containerRefProvider);
      final spec = _spec({1});
      final cell = spec.cellBuilder(ref);
      final label = displayNames[0] ?? '上流';
      expect(cell(0).getUserData<CharacterCardCellData>()!.csv, label);
      expect(cell(0).value, 41);
      expect(cell(1).getUserData<CharacterCardCellData>()!.csv, '未確認');
      expect(cell(99).getUserData<CharacterCardCellData>()!.csv, '99');
      expect(spec.evaluate(ref, [0, 1]), [true, false]);
      expect(spec.tooltip(ref), endsWith(label));
    }
  });

  testWidgets('card selector finds displayed Korean and original aliases and toggles the same SID', (tester) async {
    final container = ProviderContainer.test(
      overrides: [
        specCloneProvider('c').overrideWithBuild((ref, notifier) => _spec({})),
        cardDisplayNamesProvider.overrideWithValue({0: _mapped}),
        availableCharaCardsProvider.overrideWithValue([
          for (final card in _cards) AvailableCharaCardInfo(card, FilePath('assets/image/app_icon.png')),
        ]),
      ],
    );
    final changes = ChangeNotifier();
    addTearDown(changes.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CharacterCardColumnSelector(specId: 'c', onDecided: changes),
            ),
          ),
        ),
      ),
    );
    expect(find.widgetWithText(FilterChip, '未確認'), findsOneWidget);
    final chip = find.widgetWithText(FilterChip, _mapped);
    for (final term in ['의상', '캐릭터', '上流', 'source alias']) {
      await tester.enterText(find.byType(TextField).first, term);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(chip, findsOneWidget);
      expect(find.widgetWithText(FilterChip, '未確認'), findsNothing);
    }
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect((container.read(specCloneProvider('c')) as CharacterCardColumnSpec).predicate.rejects, {0});
  });
}
