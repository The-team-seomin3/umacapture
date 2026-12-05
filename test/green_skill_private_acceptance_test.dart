// Opt-in end-to-end check. Capture copies and independent expectations are
// supplied by their custodian, outside the checkout.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/green_skill_projection.dart';
import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/builder.dart';
import 'package:umacapture/src/chara_detail/spec/item_cell.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/campaign_queue.dart';
import 'package:umacapture/src/core/fs/record_id_safety.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/path_entity.dart';
import 'package:umacapture/src/core/platform_channel.dart';
import 'package:umacapture/src/core/platform_controller.dart';
import 'package:umacapture/src/core/providers.dart';
import 'package:umacapture/src/core/utils.dart';
import 'package:umacapture/src/core/version_check.dart';

import 'support/hive.dart';
import 'support/localization.dart';

const _manifest = String.fromEnvironment('GREEN_SKILL_FIXTURE_MANIFEST');
const _sourceNames = ['record.json', 'prediction.json', 'skill.png'];
final _refProvider = Provider<Ref>((ref) => ref);
Future<String> _hash(File file) async => (await sha256.bind(file.openRead()).first).toString();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useHiveForTest(['settings']);
  test(
    'retained KR green skills reach the shipped preset after admission and reopen',
    () async {
      expect(isKoreanFactorApp, isTrue);
      initializeMappers();
      loadAppTranslations();
      final manifest = jsonDecode(await File(_manifest).readAsString()) as Map;
      final cases = (manifest['cases'] as List).cast<Map>();
      expect(cases.length, greaterThanOrEqualTo(2));
      expect(cases.map((item) => item['capture_id']).toSet().length, cases.length);
      final temp = await Directory.systemTemp.createTemp('green-grid-');
      addTearDown(() => temp.delete(recursive: true));
      final root = DirectoryPath(temp.path);
      final paths = PathInfo(
        documentDir: root,
        supportDir: root,
        downloadDir: root,
        executableDir: DirectoryPath(Directory.current.path),
        dataRoot: root,
      );
      final modules = Directory(paths.modulesDir.path)..createSync(recursive: true);
      for (final name in ['labels.json', 'skill_info.json']) {
        await File(p.join(manifest['module'] as String, name)).copy(p.join(modules.path, name));
      }
      final labelsRaw = jsonDecode(await File(p.join(modules.path, 'labels.json')).readAsString()) as Map;
      final labels = {for (final e in labelsRaw.entries) e.key as String: (e.value as List).cast<String>()};
      final skills =
          (jsonDecode(await File(p.join(modules.path, 'skill_info.json')).readAsString()) as List)
              .cast<Map<String, dynamic>>()
              .map(SkillInfoMapper.fromMap)
              .toList()
            ..sort((a, b) => a.sortKey.compareTo(b.sortKey));
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(PlatformChannel.channel, (call) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(PlatformChannel.channel, null));
      final originals = <String, CharaDetailRecord>{};
      Future<void> stage(Map item) async {
        final id = item['capture_id'] as String;
        expect(isSafeRecordId(id), isTrue);
        final dest = Directory(p.join(paths.charaDetailActiveDir.path, id))..createSync(recursive: true);
        for (final name in _sourceNames) {
          final src = File(p.join(item['capture'] as String, name));
          expect(await _hash(src) == item['source_hashes'][name], isTrue, reason: 'bound input: $name');
          await src.copy(p.join(dest.path, name));
        }
        originals[id] = CharaDetailRecord.fromRecordJson(await File(p.join(dest.path, 'record.json')).readAsString());
        expect(originals[id]!.id == id, isTrue, reason: 'record identity');
      }

      // Stage the control before the first inventory to exercise explicit
      // historical KR provenance. Deliver the other cases through native completion.
      await stage(cases.last);
      late ProviderContainer container;
      late PlatformController controller;
      Future<void> open() async {
        capturedRecordRetention.clear();
        container = ProviderContainer(
          overrides: [
            pathInfoLoader.overrideWith((ref) async => paths),
            moduleVersionLoader.overrideWith((ref) async => null),
            labelMapProvider.overrideWithValue(labels),
            skillInfoProvider.overrideWithValue(skills),
            factorInfoProvider.overrideWithValue([]),
            charaDetailRecordRatingStorageDataLoader.overrideWith((ref) async => []),
            charaDetailRecordMemoStorageDataLoader.overrideWith((ref) async => []),
            currentColumnSpecsProvider.overrideWith(
              (ref) => [
                ref.watch(columnBuilderProvider).singleWhere((b) => b.builderId == 'skill_status_up').build(ref.base),
              ],
            ),
          ],
        );
        controller = PlatformController(container.read(_refProvider), const {});
        container.listen(campaignQueueProvider, (_, _) {});
        await container.read(charaDetailRecordStorageLoaderProvider.future);
        await container.read(charaDetailArchiveStorageLoaderProvider.future);
        await container.read(charaDetailRecordRatingStorageDataLoader.future);
        await container.read(charaDetailRecordMemoStorageDataLoader.future);
      }

      void close() {
        controller.dispose();
        container.dispose();
      }

      await open();
      addTearDown(close);
      final service = container.read(campaignQueueProvider.notifier);
      await service.configure({
        for (final key in ['python', 'model', 'master', 'master_sha256']) key: manifest[key] as String,
      });
      final historicalId = cases.last['capture_id'] as String;
      await service.inventory();
      final historical = container.read(campaignQueueProvider).entries['active/$historicalId']!;
      expect(historical.knownKr, isFalse);
      expect(historical.greenSkill.eligible, isTrue);
      await service.enqueue(['active/$historicalId'], confirmKorean: true);
      for (final item in cases.take(cases.length - 1)) {
        await stage(item);
        controller.handleNativeMessage(
          jsonEncode({'type': 'onCharaDetailFinished', 'id': item['capture_id'], 'success': true}),
        );
      }

      Future<void> verify() async {
        for (final item in cases) {
          final id = item['capture_id'] as String;
          final ready = Completer<void>();
          final sub = container.listen(campaignQueueProvider, (_, state) {
            final green = state.entries['active/$id']?.greenSkill;
            if (ready.isCompleted || green == null) return;
            if (['current', 'partial'].contains(green.status)) ready.complete();
            if (['incompatible', 'error', 'missing'].contains(green.status)) {
              ready.completeError(StateError('Green skill receipt: ${green.status}'));
            }
          }, fireImmediately: true);
          try {
            await ready.future.timeout(const Duration(minutes: 5));
          } finally {
            sub.close();
          }
          final grid = container.read(currentGridProvider);
          final rows = grid.rows.where((row) => row.getUserData<CharaDetailRecord>()?.id == id).toList();
          final expected = item['expected'] as Map;
          final projection = container.read(greenSkillProjectionsProvider)[id]!;
          for (final position in (expected['positions'] as List? ?? const []).cast<Map>()) {
            final observed = projection.positions[position['index'] as int];
            final category = switch (observed.category) {
              GreenSkillCategory.green => 'green',
              GreenSkillCategory.nonGreen => 'non_green',
              GreenSkillCategory.unknown => 'unknown',
            };
            expect(category == position['category'], isTrue, reason: 'independent position category');
            expect(
              observed.skillId == position['skill_id'] && observed.name == position['name'],
              isTrue,
              reason: 'independent position identity',
            );
          }
          expect(expected['included'], isA<bool>());
          expect(rows.isNotEmpty == expected['included'], isTrue, reason: 'actual Green Skills preset membership');
          if (expected.containsKey('native_included')) {
            final tagged = skills
                .where((skill) => skill.tags.contains('skill_status_up'))
                .map((skill) => skill.sid)
                .toSet();
            expect(
              originals[id]!.skills.any((skill) => tagged.contains(skill.id)) == expected['native_included'],
              isTrue,
              reason: 'original status-up membership',
            );
          }
          if (rows.isNotEmpty) {
            final spec = container.read(currentColumnSpecsProvider).single;
            final data = rows.single.cells[spec.id]!.getUserData<ItemCellData>()!;
            final names = data.items.map((cell) => cell.text.whole).toList();
            expect(names.contains('미확인') == expected['unknown'], isTrue, reason: 'unknown indicator');
            names.removeWhere((name) => name == '미확인');
            names.sort();
            final wanted = (expected['names'] as List).cast<String>().toList()..sort();
            expect(names.join('\n') == wanted.join('\n'), isTrue, reason: 'independently identified Korean skills');
          }
          for (final name in _sourceNames) {
            final copy = File(p.join(paths.charaDetailActiveDir.path, id, name));
            final source = File(p.join(item['capture'] as String, name));
            expect(
              await _hash(copy) == item['source_hashes'][name] && await _hash(source) == item['source_hashes'][name],
              isTrue,
              reason: 'preserved bytes: $name',
            );
          }
        }
      }

      await verify();
      final receipts = Directory(p.join(paths.storageDir.path, 'kr_campaign', 'green-skill-results'));
      Future<int> attempts() => receipts.list().where((entry) => entry is Directory).length;
      final beforeReopen = await attempts();
      expect(beforeReopen, cases.length, reason: 'one real reader attempt per retained capture');
      close();
      await open();
      await verify();
      expect(await attempts(), beforeReopen, reason: 'bound receipts reused after reopening');
    },
    skip: _manifest.isEmpty ? 'Private custodian manifest required' : false,
    timeout: const Timeout(Duration(minutes: 25)),
  );
}
