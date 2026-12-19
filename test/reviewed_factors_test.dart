import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/exporter.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/builder.dart';
import 'package:umacapture/src/chara_detail/spec/factor.dart';
import 'package:umacapture/src/chara_detail/spec/factor_difference.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/spec/reviewed_factors.dart';
import 'package:umacapture/src/chara_detail/spec/reviewed_factors_io.dart';
import 'package:umacapture/src/chara_detail/spec/script.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/path_entity.dart';
import 'package:umacapture/src/core/providers.dart';
import 'package:umacapture/src/core/version_check.dart';

import 'support/localization.dart';
import 'support/records.dart';

String digest(List<int> bytes) => sha256.convert(bytes).toString();

class _Archive extends CharaDetailArchiveStorage {
  _Archive(this.record);
  final CharaDetailRecord record;
  @override
  Future<List<CharaDetailRecord>> build() async => [record];
}

void main() {
  setUpAll(() {
    initializeMappers();
    loadAppTranslations();
  });
  late PathInfo paths;
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('management-factors-');
    final dir = DirectoryPath(root.resolveSymbolicLinksSync());
    paths = PathInfo(documentDir: dir, supportDir: dir, executableDir: dir, downloadDir: dir, dataRoot: dir);
  });
  tearDown(() => root.deleteSync(recursive: true));

  const reviewed = FactorSet([Factor(0, 2), Factor(0, 1)], [Factor(2, 3)], [Factor(0, 1)]);
  final standard = makeRecord(id: 'standard', card: 0, self: [const Factor(1, 3)]);
  final inheritance = makeRecord(
    id: 'inheritance',
    card: 0,
    recordType: RecordType.inheritanceOnly,
    self: [const Factor(1, 1)],
  );

  File register(CharaDetailRecord record, RecordSource shelf, {bool pixels = false}) {
    final capture = recordDirOf(paths, shelf, record);
    String write(String name, List<int> bytes) {
      final file = File(name);
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes);
      return digest(bytes);
    }

    final hash = digest([1]);
    final data = {
      'version': 1,
      'record_id': record.id,
      'recognizer_version': record.metadata.recognizerVersion,
      'record_type': record.isInheritanceOnly ? 'InheritanceOnly' : 'Standard',
      'source_sha256': {
        'record.json': write(capture.filePath('record.json').path, record.toRecordJsonBytes()),
        'prediction.json': write(capture.filePath('prediction.json').path, [1]),
        'factor.json': write(
          capture.filePath('factor.json').path,
          pixels
              ? utf8.encode(
                  jsonEncode({
                    'intersection': {
                      'top_left': {
                        'x': 0,
                        'y': 0,
                        'anchor': {'h': 'ScreenStart', 'v': 'ScreenStart'},
                      },
                      'bottom_right': {
                        'x': 800,
                        'y': 100,
                        'anchor': {'h': 'ScreenStart', 'v': 'ScreenStart'},
                      },
                    },
                  }),
                )
              : [1],
        ),
        'factor.png': write(
          capture.filePath('factor.png').path,
          pixels ? img.encodePng(img.Image(width: 800, height: 100)) : [1],
        ),
      },
      'module_sha256': {
        for (final name in ['factor_info.json', 'version_info.json'])
          name: write(paths.modulesDir.filePath(name).path, [1]),
      },
      'review_sha256': hash,
      'output_sha256': hash,
      'supplier_kind': 'validated_export_receipt',
      'supplier_sha256': hash,
      'factors': reviewed.toMap(),
    };
    final path = p.join(root.path, 'kr-results', 'reviewed-factors', '${digest(utf8.encode(record.id))}.json');
    write(path, utf8.encode(jsonEncode(data)));
    return File(path);
  }

  testWidgets('source is visible even for empty or conflicting cells', (tester) async {
    for (final source in FactorSource.values) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 60,
              child: FactorSourceLabel(source: source, child: const SizedBox.shrink()),
            ),
          ),
        ),
      );
      expect(find.text(source == FactorSource.reviewed ? '검수' : '원본'), findsOneWidget);
      expect(find.byTooltip('인자 · ${source.reason}'), findsOneWidget);
    }
  });

  test('both shelves bind all groups together, reject foreign, stale or unreadable evidence', () async {
    for (final shelf in RecordSource.values) {
      final file = register(inheritance, shelf);
      final original = file.readAsStringSync();
      Future<ManagementFactors> load() => loadReviewedFactors(paths, shelf, [inheritance], () => true);
      expect((await load()).forRecord(inheritance).toList(), reviewed.toList());
      for (final change in [
        {'version': 2},
        {'record_id': 'other'},
        {'record_type': 'Standard'},
        {'review_sha256': null},
        {
          'factors': {'self': [], 'parent1': []},
        },
        {
          'factors': {
            'self': [
              {'id': 0, 'star': 4},
            ],
            'parent1': [],
            'parent2': [],
          },
        },
      ]) {
        file.writeAsStringSync(jsonEncode((jsonDecode(original) as Map)..addAll(change)));
        final result = await load();
        expect(result.source(inheritance), FactorSource.incompatible);
        expect(result.forRecord(inheritance), same(inheritance.factors));
      }
      file.writeAsStringSync(original);
      for (final input in [
        paths.modulesDir.filePath('factor_info.json'),
        paths.modulesDir.filePath('version_info.json'),
        recordDirOf(paths, shelf, inheritance).filePath('factor.png'),
      ]) {
        File(input.path).writeAsBytesSync([2]);
        expect((await load()).source(inheritance), FactorSource.incompatible);
        File(input.path).writeAsBytesSync([1]);
      }
      var reads = 0;
      final conflict = await loadReviewedFactors(paths, shelf, [inheritance], () {
        if (++reads == 2) file.writeAsStringSync('$original ');
        return true;
      });
      expect(conflict.source(inheritance), FactorSource.conflict);
      expect(conflict.forRecord(inheritance), same(inheritance.factors));
      file.deleteSync();
      expect((await load()).source(inheritance), FactorSource.absent);
    }
  });

  ProviderContainer gridFor(
    List<CharaDetailRecord> records,
    CharaDetailRecord archived,
    List<ColumnSpec> Function() specs,
  ) {
    final container = ProviderContainer.test(
      overrides: [
        pathInfoLoader.overrideWith((ref) async => paths),
        moduleVersionLoader.overrideWith((ref) async => null),
        charaDetailRecordStorageProvider.overrideWithValue(records),
        charaDetailArchiveStorageLoaderProvider.overrideWith(() => _Archive(archived)),
        currentColumnSpecsProvider.overrideWith((ref) => specs()),
        labelMapProvider.overrideWithValue({
          LabelKeys.factor: ['blue', 'red', 'white'],
          LabelKeys.raceStrategy: <String>[],
        }),
        skillInfoProvider.overrideWithValue([]),
        charaRankBorderProvider.overrideWithValue([0]),
        charaCardInfoProvider.overrideWithValue([]),
        factorDisplayLabelsProvider.overrideWithValue(['blue', 'red', 'white']),
        factorInfoProvider.overrideWithValue([
          for (final (id, name) in ['blue', 'red', 'white'].indexed)
            FactorInfo(
              sid: id,
              sortKey: id,
              names: [name],
              descriptions: [],
              tags: [
                {'factor_status'},
                {'factor_aptitude'},
                {'factor_normal_skill'},
              ][id],
            ),
        ]),
        charaDetailRecordRatingStorageDataProvider.overrideWithBuild((ref, notifier) => []),
        charaDetailRecordMemoStorageDataProvider.overrideWithBuild((ref, notifier) => []),
      ],
    );
    addTearDown(container.dispose);
    container.read(pinnedRecordIdsProvider.notifier).set({});
    return container;
  }

  if (useReviewedFactors) {
    for (final record in [standard, inheritance]) {
      for (final option in ArchiveImageOption.values) {
        test('native archive ${record.id} ${option.name} retains the reviewed grid after reopen', () async {
          final registration = register(record, RecordSource.active, pixels: true);
          final src = recordDirOf(paths, RecordSource.active, record);
          final dst = recordDirOf(paths, RecordSource.archive, record);
          Directory(dst.parent.path).createSync(recursive: true);
          List<ColumnSpec> selected = [];
          Future<ProviderContainer> open() async {
            final c = gridFor([record], record, () => selected);
            await c.read(pathInfoLoader.future);
            await c.read(moduleVersionLoader.future);
            await c.read(charaDetailArchiveStorageLoaderProvider.future);
            return c;
          }

          final first = await open();
          await first.read(reviewedFactorsLoader.future);
          expect(first.read(managementFactorsProvider).source(record), FactorSource.reviewed);
          final blue =
              first
                      .read(columnBuilderProvider)
                      .singleWhere((b) => b.builderId == 'factor_status')
                      .build(first.read(containerRefProvider))
                  as FactorColumnSpec;
          final script = ScriptColumnSpec(
            id: 'stars',
            title: 'stars',
            source:
                'bool filter(CharaRecord r) => true;\ndynamic display(CharaRecord r) => r.factorGroups.where((g) => g.name == "blue").map((g) => g.totalStar).sum.toInt();',
          );
          selected = [
            blue.copyWith(predicate: blue.predicate.copyWith(element: blue.predicate.element.copyWith(star: 1))),
            script,
          ];
          first.invalidate(currentColumnSpecsProvider);
          expect(await archiveRecordOnNative(ArchiveRecordArgs(src.path, dst.path, option)), isTrue);
          expect(File(dst.filePath('prediction.json').path).existsSync(), isFalse);
          expect(File(dst.filePath('factor.png').path).existsSync(), isFalse);
          expect(File(dst.filePath('factor.jpg').path).existsSync(), option == ArchiveImageOption.resizedJpeg);
          for (final c in [first, await open()]) {
            c.read(recordSourceProvider.notifier).set(RecordSource.archive);
            c.invalidate(reviewedFactorsLoader);
            await c.read(reviewedFactorsLoader.future);
            expect(c.read(managementFactorsProvider).source(record), FactorSource.reviewed);
            expect(c.read(availableFactorInfoProvider).map((e) => e.sid), [0, 2]);
            final grid = c.read(currentGridProvider);
            expect(grid.rows.single.cells[script.id]!.getUserData<ScriptCellData>()!.csv, '4');
            final csv = CsvExporter(
              'test',
              'test',
              c.read(containerRefProvider),
              {record.id},
              RecordSource.archive,
              CharCodec.utf8Bom,
              grid,
            );
            expect(utf8.decode(csv.buildBytes()), contains('blue'));
          }
          Future<void> expectFallback() async {
            final result = await loadReviewedFactors(paths, RecordSource.archive, [record], () => true);
            expect(result.source(record), FactorSource.incompatible);
          }

          final proof = File(p.join(registration.parent.path, 'archive-${p.basename(registration.path)}'));
          final bytes = proof.readAsBytesSync();
          proof.deleteSync();
          await expectFallback();
          proof.writeAsBytesSync(bytes);
          File(dst.filePath('factor.jpg').path).writeAsBytesSync([7]);
          await expectFallback();
        });
      }
    }
  }

  test('real grid, picker, script cache and CSV refresh from the same registration', () async {
    final records = [standard, inheritance];
    final file = register(standard, RecordSource.active);
    final original = File(recordDirOf(paths, RecordSource.active, standard).filePath('record.json').path);
    final before = original.readAsBytesSync();
    List<ColumnSpec> selected = [];
    ProviderContainer open() => gridFor(records, inheritance, () => selected);
    final container = open();
    await container.read(pathInfoLoader.future);
    await container.read(moduleVersionLoader.future);
    await container.read(reviewedFactorsLoader.future);
    final ref = container.read(containerRefProvider);
    final builders = container.read(columnBuilderProvider);
    final blue = builders.singleWhere((b) => b.builderId == 'factor_status').build(ref) as FactorColumnSpec;
    final filter = blue.copyWith(predicate: blue.predicate.copyWith(element: blue.predicate.element.copyWith(star: 1)));
    final difference = builders.whereType<FactorDifferenceColumnBuilder>().first.build(ref);
    final script = ScriptColumnSpec(
      id: 'review-script',
      title: 'factor stars',
      source:
          'bool filter(CharaRecord r) => true;\ndynamic display(CharaRecord r) => r.factorGroups.where((g) => g.name == "blue").map((g) => g.totalStar).sum.toInt();',
    );
    selected = [filter, difference, script];
    container.invalidate(currentColumnSpecsProvider);
    final grid = container.read(currentGridProvider);
    expect(grid.rows.length, useReviewedFactors ? 1 : 0);
    expect(container.read(availableFactorInfoProvider).map((e) => e.sid), useReviewedFactors ? [0, 1, 2] : [1]);
    List ids() => (container.read(enrichedRecordProvider(standard.id))['factors'] as List).map((e) => e['id']).toList();
    expect(ids(), useReviewedFactors ? [0, 0, 2, 0] : [1]);
    if (!useReviewedFactors) return;
    expect(grid.rows.single.getUserData<CharaDetailRecord>(), same(standard));
    expect(grid.filteredCounts[filter.id], 1);
    expect(grid.rows.single.cells[filter.id]!.value.toString(), contains('blue'));
    expect(grid.rows.single.cells[difference.id]!.value.toString(), contains('white'));
    final csv = CsvExporter('test', 'test', ref, {standard.id}, RecordSource.active, CharCodec.utf8Bom, grid);
    expect(utf8.decode(csv.buildBytes()), contains('blue'));
    expect(grid.rows.single.cells[script.id]!.getUserData<ScriptCellData>()!.csv, '4');
    expect(container.read(managementFactorsProvider).forColumn(standard).self.single.star, 3);
    selected = [blue, script];
    container.invalidate(currentColumnSpecsProvider);
    List<int> sortedKeys() =>
        container
            .read(currentGridProvider)
            .rows
            .map((row) => (row.cells[script.id]!.value as ScriptCellResult).sortValue as int)
            .toList()
          ..sort();
    expect(sortedKeys(), [0, 4]);
    final data = jsonDecode(file.readAsStringSync()) as Map;
    data['factors'] = inheritance.factors.toMap();
    file.writeAsStringSync(jsonEncode(data));
    container.invalidate(reviewedFactorsLoader);
    await container.read(reviewedFactorsLoader.future);
    expect(ids(), [1]);
    expect(sortedKeys(), [0, 0]);
    selected = [filter, difference, script];
    container.invalidate(currentColumnSpecsProvider);
    expect(container.read(currentGridProvider).rows, isEmpty);
    final reopened = open();
    await reopened.read(pathInfoLoader.future);
    await reopened.read(moduleVersionLoader.future);
    await reopened.read(reviewedFactorsLoader.future);
    expect(reopened.read(managementFactorsProvider).source(standard), FactorSource.reviewed);
    expect(reopened.read(currentGridProvider).rows, isEmpty);
    register(inheritance, RecordSource.archive);
    await reopened.read(charaDetailArchiveStorageLoaderProvider.future);
    reopened.read(recordSourceProvider.notifier).set(RecordSource.archive);
    await reopened.read(reviewedFactorsLoader.future);
    expect(reopened.read(currentGridProvider).rows.single.getUserData<CharaDetailRecord>(), same(inheritance));
    expect(reopened.read(availableFactorInfoProvider).map((e) => e.sid), [0, 2]);
    expect(reopened.read(currentGridProvider).rows.single.cells[script.id]!.getUserData<ScriptCellData>()!.csv, '4');
    reopened.read(recordSourceProvider.notifier).set(RecordSource.active);
    await reopened.read(reviewedFactorsLoader.future);
    expect(reopened.read(currentGridProvider).rows, isEmpty);
    expect(original.readAsBytesSync(), before);
  });
}
