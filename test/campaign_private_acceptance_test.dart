// Opt-in Linux acceptance against the two retained Korean captures. The manifest,
// expected values and files live with their custodian, outside the repository.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/spec/parser.dart';
import 'package:umacapture/src/chara_detail/spec/simple_label.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/campaign_queue.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/path_entity.dart';
import 'package:umacapture/src/core/platform_controller.dart';
import 'package:umacapture/src/core/platform_channel.dart';
import 'package:umacapture/src/core/providers.dart';
import 'package:umacapture/src/core/version_check.dart';

import 'support/hive.dart';
import 'support/kr_campaign_grid.dart';
import 'support/localization.dart';

const _manifest = String.fromEnvironment('CAMPAIGN_FIXTURE_MANIFEST');
final _refProvider = Provider<Ref>((ref) => ref);
final _selection = settableNotifierProvider<Set<int>>({});

final _rejectStrategies = settableNotifierProvider<Set<int>>({});
final _exactG1 = settableNotifierProvider<int?>(null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useHiveForTest(['settings']);
  test(
    'retained full and partial receipts reach the production grid after capture admission',
    () async {
      expect(isKoreanFactorApp, isTrue);
      initializeMappers();
      loadAppTranslations();
      final manifest = jsonDecode(await File(_manifest).readAsString()) as Map;
      final cases = (manifest['cases'] as List).cast<Map>();
      expect(cases.length, 2);
      final checkStrategy = cases.any((item) => (item['expected'] as Map).containsKey('strategy'));
      final temp = await Directory.systemTemp.createTemp('campaign-grid-acceptance-');
      addTearDown(() => temp.delete(recursive: true));
      final root = DirectoryPath(temp.path);
      final paths = PathInfo(
        documentDir: root,
        supportDir: root,
        downloadDir: root,
        executableDir: DirectoryPath(Directory.current.path),
        dataRoot: root,
      );
      final mod = Directory(paths.modulesDir.path)..createSync();
      for (final name in ['version_info.json', 'labels.json', 'race_title_info.json']) {
        await File(p.join(manifest['module'] as String, name)).copy(p.join(mod.path, name));
      }
      final rawLabels = jsonDecode(await File(p.join(mod.path, 'labels.json')).readAsString()) as Map;
      final labels = <String, List<String>>{
        for (final e in rawLabels.entries) e.key as String: (e.value as List).cast<String>(),
      };
      final titles = jsonDecode(await File(p.join(mod.path, 'race_title_info.json')).readAsString()) as List;
      final grade = <int>{
        for (final r in titles)
          if ((r['tags'] as List).contains('grade_g1')) r['sid'] as int,
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformChannel.channel,
        (call) async => null,
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformChannel.channel,
          null,
        ),
      );
      late ProviderContainer container;
      late PlatformController controller;
      late CampaignQueue service;
      var opened = false;
      void close() {
        if (!opened) return;
        controller.dispose();
        container.dispose();
        opened = false;
      }

      Future<void> open(PathInfo layout) async {
        capturedRecordRetention.clear();
        container = ProviderContainer(
          overrides: [
            pathInfoLoader.overrideWith((ref) async => layout),
            moduleVersionLoader.overrideWith((ref) async => null),
            labelMapProvider.overrideWithValue(labels),
            raceGradeSidProvider('grade_g1').overrideWithValue(grade),
            currentColumnSpecsProvider.overrideWith(
              (ref) => [
                ...campaignTestSpecs(selected: ref.watch(_selection), exactG1: ref.watch(_exactG1)),
                if (checkStrategy)
                  SimpleLabelColumnSpec(
                    id: 'style',
                    title: 'style',
                    parser: RaceStrategyParser(),
                    labelKey: LabelKeys.raceStrategy,
                    predicate: SimpleLabelPredicate(rejects: ref.watch(_rejectStrategies)),
                  ),
              ],
            ),
          ],
        );
        controller = PlatformController(container.read(_refProvider), const {});
        opened = true;
        container.listen(charaDetailRecordStorageLoaderProvider, (_, _) {});
        container.listen(campaignQueueProvider, (_, _) {});
        await container.read(charaDetailRecordStorageLoaderProvider.future);
        await container.read(charaDetailArchiveStorageLoaderProvider.future);
        service = container.read(campaignQueueProvider.notifier);
      }

      addTearDown(close);
      Map<String, String> config(PathInfo layout) => {
        for (final key in ['python', 'master', 'master_sha256', 'config', 'model']) key: manifest[key] as String,
        'module': layout.modulesDir.path,
      };
      Future<void> waitForResult(String id) async {
        final done = Completer<void>();
        final sub = container.listen(campaignQueueProvider, (_, s) {
          final e = s.entries['active/$id'];
          if (e == null || done.isCompleted) return;
          if (['current', 'partial'].contains(e.status)) done.complete();
          if (['error', 'missing', 'incompatible'].contains(e.status)) done.completeError(StateError(e.detail));
        }, fireImmediately: true);
        try {
          await done.future.timeout(const Duration(minutes: 12));
        } finally {
          sub.close();
        }
      }

      await open(paths);
      await service.configure(config(paths));
      final rowsById = <String, Map>{};
      Future<String> hash(File file) async => (await sha256.bind(file.openRead()).first).toString();
      for (final item in cases) {
        final id = item['capture_id'] as String;
        rowsById[id] = item;
        final dest = Directory(p.join(paths.charaDetailActiveDir.path, id))..createSync(recursive: true);
        for (final name in ['record.json', 'campaign.png', 'campaign.json', 'prediction.json']) {
          final source = File(p.join(item['capture'] as String, name));
          expect(await hash(source) == item['source_hashes'][name], isTrue, reason: 'custodian input digest');
          await source.copy(p.join(dest.path, name));
        }
        controller.handleNativeMessage(jsonEncode({'type': 'onCharaDetailFinished', 'id': id, 'success': true}));
        await waitForResult(id);
        final completed = container.read(campaignQueueProvider).entries['active/$id']!;
        expect(completed.projection!.complete, item['expect_derived_record']);
        expect(completed.projection!.scenarioSid == item['expected']['scenario'], isTrue, reason: 'scenario SID');
        final expected = item['expected'] as Map;
        final grid = container.read(currentGridProvider);
        final row = grid.rows.singleWhere((r) => r.getUserData<CharaDetailRecord>()?.id == id);
        expect(row.cells['fans']!.value == expected['fans'], isTrue, reason: 'grid fans');
        expect(row.cells['scenario']!.value == completed.projection!.scenarioLabel, isTrue, reason: 'grid scenario');
        expect(
          row.cells['date']!.value == (expected['trained_date'] as String).replaceAll('/', '-'),
          isTrue,
          reason: 'grid date',
        );
        expect(row.cells['g1']!.value == expected['g1_wins'], isTrue, reason: 'unrestricted G1');
        final result = Directory(p.join(paths.storageDir.path, 'kr_campaign', 'results'));
        final receipt =
            jsonDecode(await File(p.join(result.path, '${sha256.convert(utf8.encode(id))}.json')).readAsString())
                as Map;
        expect(receipt['exit'], item['expected_exit']);
        expect(
          await File(p.join(result.path, receipt['attempt'] as String, 'output', 'record-kr-campaign.json')).exists(),
          item['expect_derived_record'],
        );
      }
      void checkGrid() {
        final reopened = container.read(currentGridProvider);
        expect(reopened.rows.length, cases.length);
        for (final item in cases) {
          final id = item['capture_id'] as String;
          final row = reopened.rows.singleWhere((r) => r.getUserData<CharaDetailRecord>()!.id == id);
          final expected = item['expected'] as Map;
          final projection = container.read(campaignQueueProvider).entries['active/$id']!.projection!;
          expect(row.cells['fans']!.value == expected['fans'], isTrue, reason: 'persisted fan count');
          expect(
            projection.scenarioSid == expected['scenario'] && row.cells['scenario']!.value == projection.scenarioLabel,
            isTrue,
            reason: 'persisted scenario',
          );
          expect(
            row.cells['date']!.value == (expected['trained_date'] as String).replaceAll('/', '-'),
            isTrue,
            reason: 'persisted date',
          );
          expect(row.cells['g1']!.value == expected['g1_wins'], isTrue, reason: 'persisted G1');
          expect(projection.complete, item['expect_derived_record']);
          if (checkStrategy) {
            final slot = expected['strategy'] as int;
            expect(projection.strategy, slot);
            expect(row.cells['style']!.value, ['도주', '선행', '선입', '추입'][slot]);
          }
        }
        if (checkStrategy) {
          for (var slot = 0; slot < 4; slot++) {
            container.read(_rejectStrategies.notifier).set({0, 1, 2, 3}..remove(slot));
            final visible = container
                .read(currentGridProvider)
                .rows
                .map((row) => row.getUserData<CharaDetailRecord>()!.id);
            final expected = cases.where((c) => c['expected']['strategy'] == slot).map((c) => c['capture_id']);
            expect(
              (visible.length == expected.length && visible.toSet().containsAll(expected)),
              isTrue,
              reason: 'strategy membership',
            );
          }
          container.read(_rejectStrategies.notifier).set({});
        }
        for (final item in cases) {
          final count = item['expected']['g1_wins'] as int;
          container.read(_exactG1.notifier).set(count);
          final visible = container
              .read(currentGridProvider)
              .rows
              .map((r) => r.getUserData<CharaDetailRecord>()!.id)
              .toSet();
          final expected = cases.where((c) => c['expected']['g1_wins'] == count).map((c) => c['capture_id']).toSet();
          expect(expected.length, 1, reason: 'independent counts must distinguish the two records');
          expect(
            visible.length == 1 && visible.containsAll(expected),
            isTrue,
            reason: 'G1 filter includes and excludes actual rows',
          );
        }
        container.read(_exactG1.notifier).set(null);
        for (final selection in manifest['selected_title_tests'] as List) {
          container.read(_selection.notifier).set(Set<int>.from(selection['selected_sids'] as List));
          final grid = container.read(currentGridProvider);
          for (final (i, item) in cases.indexed) {
            final row = grid.rows.singleWhere((r) => r.getUserData<CharaDetailRecord>()?.id == item['capture_id']);
            expect(row.cells['selection']!.value == (selection['counts'][i] ?? -1), isTrue, reason: 'selected G1');
          }
        }
        final grid = container.read(currentGridProvider);
        const aliases = {'g1_wins': 'g1', 'trained_date': 'date', 'scenario_sid': 'scenario'};
        for (final entry in (manifest['ascending_order'] as Map).entries) {
          final key = aliases[entry.key] ?? entry.key as String;
          final column = grid.columns.singleWhere((c) => c.field == key);
          final sorted = grid.rows.toList()
            ..sort((a, b) => column.type.compare(a.cells[key]!.value, b.cells[key]!.value));
          final order = [for (final row in sorted) rowsById[row.getUserData<CharaDetailRecord>()!.id]!['key']];
          expect(order, orderedEquals(entry.value as List), reason: 'grid ascending order');
        }
      }

      checkGrid();
      final resultsDir = Directory(p.join(paths.storageDir.path, 'kr_campaign', 'results'));
      Future<int> attempts() => resultsDir.list().where((e) => e is Directory).length;
      final beforeReopen = await attempts();
      close();
      await open(paths);
      for (final item in cases) {
        await waitForResult(item['capture_id'] as String);
      }
      checkGrid();
      expect(await attempts(), beforeReopen, reason: 'reopening must reuse bound results');

      // A separate pre-existing library has native records but no KR provenance
      // or campaign receipts. Reprocessing must begin with the ordinary inventory.
      close();
      final historicalDir = DirectoryPath(p.join(temp.path, 'historical'));
      final historical = paths.withDataRoot(historicalDir);
      final historicalMod = Directory(historical.modulesDir.path)..createSync(recursive: true);
      for (final name in ['version_info.json', 'labels.json', 'race_title_info.json']) {
        await File(p.join(mod.path, name)).copy(p.join(historicalMod.path, name));
      }
      for (final item in cases) {
        final dir = Directory(p.join(historical.charaDetailActiveDir.path, item['capture_id'] as String))
          ..createSync(recursive: true);
        for (final name in ['record.json', 'campaign.png', 'campaign.json', 'prediction.json']) {
          await File(p.join(item['capture'] as String, name)).copy(p.join(dir.path, name));
        }
      }
      await open(historical);
      await service.configure(config(historical));
      await service.inventory();
      final keys = [for (final item in cases) "active/${item['capture_id']}"];
      for (final key in keys) {
        final entry = container.read(campaignQueueProvider).entries[key]!;
        expect(
          entry.eligible && !entry.knownKr && entry.projection == null,
          isTrue,
          reason: 'historical provenance requires selection',
        );
      }
      await service.enqueue(keys, confirmKorean: true);
      for (final item in cases) {
        await waitForResult(item['capture_id'] as String);
      }
      checkGrid();
      for (final item in cases) {
        for (final name in ['record.json', 'campaign.png', 'campaign.json', 'prediction.json']) {
          for (final layout in [paths, historical]) {
            final stored = File(p.join(layout.charaDetailActiveDir.path, item['capture_id'] as String, name));
            expect(await hash(stored) == item['source_hashes'][name], isTrue, reason: 'preserved input bytes');
          }
        }
      }
    },
    skip: _manifest.isEmpty ? 'Private custodian manifest required' : false,
    timeout: const Timeout(Duration(minutes: 50)),
  );
}
