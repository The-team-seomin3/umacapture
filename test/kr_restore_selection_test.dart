import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trina_grid/trina_grid.dart';
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/numeric_projection.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/campaign_column.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/spec/ranged_integer.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/campaign_queue_io.dart';
import 'package:umacapture/src/core/mapper_init.dart';

import 'support/kr_numeric_grid.dart';
import 'support/records.dart';

class _Queue extends CampaignQueue {
  CampaignQueueState _withNumeric(NumericQueueResult numeric) => CampaignQueueState(
    entries: {
      'active/checking': CampaignQueueEntry(
        id: 'checking',
        shelf: 'active',
        knownKr: true,
        status: 'current',
        numeric: numeric,
      ),
      'active/verified': const CampaignQueueEntry(
        id: 'verified',
        shelf: 'active',
        knownKr: true,
        status: 'current',
        numeric: NumericQueueResult('current', projection: NumericProjection(score: 0)),
      ),
    },
  );

  @override
  CampaignQueueState build() => _withNumeric(const NumericQueueResult('checking'));

  void restore() {
    state = _withNumeric(const NumericQueueResult('current', projection: NumericProjection(score: 12)));
  }
}

void main() {
  setUpAll(initializeMappers);
  testWidgets('checking scores supply no verified sort value or filtered bulk selection', (tester) async {
    final queue = _Queue();
    final score = numericTestSpecs().first as RangedIntegerColumnSpec;
    var column = score;
    final container = ProviderContainer.test(
      overrides: [
        displayedRecordsProvider.overrideWithValue([
          // Both native values pass the filter. Only one corrected value is ready.
          for (final id in ['checking', 'verified']) makeRecord(id: id, card: 1, evaluationValue: 999),
        ]),
        currentColumnSpecsProvider.overrideWith((ref) => [column]),
        campaignQueueProvider.overrideWith(() => queue),
      ],
    );
    final grid = container.read(currentGridProvider);
    final cells = {for (final row in grid.rows) row.getUserData<CharaDetailRecord>()!.id: row.cells[score.id]!};
    expect(cells['checking']!.getUserData<CampaignGridCellData>()!.display, '미확인');
    expect(grid.columns.single.type.compare(cells['checking']!.value, cells['verified']!.value), lessThan(0));
    expect(cells['verified']!.value, 0);

    column = score.copyWith(predicate: IsInRangeIntegerPredicate(min: 0));
    container.invalidate(currentColumnSpecsProvider);
    Future<Set<String>> selectAllVisible() async {
      container.read(selectionModeProvider.notifier).set(SelectionPurpose.export);
      final filtered = container.read(currentGridProvider);
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final manager = TrinaGridStateManager(
        columns: filtered.columns,
        rows: filtered.rows,
        gridFocusNode: focus,
        scroll: TrinaGridScrollController(),
      );
      final header = filtered.columns.singleWhere((c) => c.field == checkColumnField);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: header.titleRenderer!(
              TrinaColumnTitleRendererContext(
                column: header,
                stateManager: manager,
                height: 40,
                showContextIcon: false,
                contextMenuIcon: const SizedBox.shrink(),
                isFiltered: false,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(Checkbox));
      await tester.pump(const Duration(milliseconds: 1));
      return manager.checkedRows.map((row) => row.getUserData<CharaDetailRecord>()!.id).toSet();
    }

    expect(container.read(currentGridProvider).filteredCounts[score.id], 1);
    expect(await selectAllVisible(), {'verified'});
    // A bulk selection is a snapshot; leave selection mode before observing a restored receipt.
    container.read(selectionModeProvider.notifier).set(null);
    expect(container.read(currentGridProvider).rows, hasLength(1));

    queue.restore();
    final restored = container.read(currentGridProvider);
    expect(restored.filteredCounts[score.id], 2);
    final restoredCells = {
      for (final row in restored.rows) row.getUserData<CharaDetailRecord>()!.id: row.cells[score.id]!,
    };
    expect(restoredCells['checking']!.value, 12);
    expect(
      restored.columns.single.type.compare(restoredCells['checking']!.value, restoredCells['verified']!.value),
      greaterThan(0),
    );
    expect(await selectAllVisible(), {'checking', 'verified'});
  }, skip: !isKoreanFactorApp);
}
