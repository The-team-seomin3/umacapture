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
import 'package:umacapture/src/core/fs/record_id_safety.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/path_entity.dart';
import 'package:umacapture/src/core/platform_channel.dart';
import 'package:umacapture/src/core/platform_controller.dart';
import 'package:umacapture/src/core/providers.dart';
import 'package:umacapture/src/core/version_check.dart';

import 'support/hive.dart';
import 'support/localization.dart';

const _manifest = String.fromEnvironment('NUMERIC_FIXTURE_MANIFEST');
const _sourceNames = ['record.json', 'prediction.json', 'skill.png'];
final _refProvider = Provider<Ref>((ref) => ref);
final _numbers = {
  'evaluation_value': EvaluationValueParser(),
  'speed': StatusSpeedParser(),
  'stamina': StatusStaminaParser(),
  'power': StatusPowerParser(),
  'guts': StatusGutsParser(),
  'intelligence': StatusIntelligenceParser(),
};
final _aptitudes = {
  'turf': TurfGroundAptitudeParser(),
  'dirt': DirtGroundAptitudeParser(),
  'short': ShortRangeAptitudeParser(),
  'mile': MileRangeAptitudeParser(),
  'middle': MiddleRangeAptitudeParser(),
  'long': LongRangeAptitudeParser(),
  'lead': LeadPaceAptitudeParser(),
  'with': WithPaceAptitudeParser(),
  'off': OffPaceAptitudeParser(),
  'late': LateChargeAptitudeParser(),
};

List<ColumnSpec> _columns() => [
  for (final field in _numbers.entries)
    RangedIntegerColumnSpec(
      id: field.key,
      title: field.key,
      parser: field.value,
      predicate: IsInRangeIntegerPredicate(),
    ),
  CharaRankColumnSpec(
    id: 'rank',
    title: 'rank',
    parser: EvaluationValueParser(),
    labelKey: LabelKeys.charaRank,
    predicate: IsInRangeIntegerPredicate(),
  ),
  for (final field in _aptitudes.entries)
    RangedLabelColumnSpec(
      id: field.key,
      title: field.key,
      parser: field.value,
      labelKey: LabelKeys.aptitude,
      predicate: IsInRangeIntegerPredicate(),
    ),
];

Future<String> _hash(File file) async => (await sha256.bind(file.openRead()).first).toString();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useHiveForTest(['settings']);
  test(
    'retained KR numeric evidence reaches live and historical Hall of Fame rows',
    () async {
      expect(isKoreanFactorApp, isTrue);
      initializeMappers();
      loadAppTranslations();
      final manifest = jsonDecode(await File(_manifest).readAsString()) as Map;
      final cases = (manifest['cases'] as List).cast<Map>();
      expect(cases.length, greaterThanOrEqualTo(2));
      expect(cases.map((item) => item['capture_id']).toSet().length, cases.length);
      final temp = await Directory.systemTemp.createTemp('numeric-grid-');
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
      for (final name in ['labels.json', 'rank_border.json']) {
        await File(p.join(manifest['module'] as String, name)).copy(p.join(modules.path, name));
      }
      final labelsRaw = jsonDecode(await File(p.join(modules.path, 'labels.json')).readAsString()) as Map;
      final labels = {for (final e in labelsRaw.entries) e.key as String: (e.value as List).cast<String>()};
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
            currentColumnSpecsProvider.overrideWith((ref) => _columns()),
          ],
        );
        controller = PlatformController(container.read(_refProvider), const {});
        container.listen(campaignQueueProvider, (_, _) {});
        await container.read(charaDetailRecordStorageLoaderProvider.future);
        await container.read(charaDetailArchiveStorageLoaderProvider.future);
        await container.read(charaRankBorderLoader.future);
      }

      void close() {
        controller.dispose();
        container.dispose();
      }

      await open();
      addTearDown(close);
      final service = container.read(campaignQueueProvider.notifier);
      await service.configure({
        for (final key in ['python', 'model']) key: manifest[key] as String,
      });
      final historicalId = cases.last['capture_id'] as String;
      await service.inventory();
      final historical = container.read(campaignQueueProvider).entries['active/$historicalId']!;
      expect(historical.knownKr, isFalse);
      expect(historical.numeric.eligible, isTrue);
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
            final numeric = state.entries['active/$id']?.numeric;
            if (ready.isCompleted || numeric == null) return;
            if (numeric.status == 'current') ready.complete();
            if (['partial', 'incompatible', 'error', 'missing'].contains(numeric.status)) {
              ready.completeError(StateError('Numeric receipt: ${numeric.status}'));
            }
          }, fireImmediately: true);
          try {
            await ready.future.timeout(const Duration(minutes: 5));
          } finally {
            sub.close();
          }
          final grid = container.read(currentGridProvider);
          final row = grid.rows.singleWhere((row) => row.getUserData<CharaDetailRecord>()?.id == id);
          final original = originals[id]!;
          final expected = item['expected'] as Map;
          for (final key in [..._numbers.keys, 'rank']) {
            expect(expected[key], isA<int>(), reason: 'independent expected $key');
            final cell = row.cells[key]!;
            expect(cell.value == expected[key], isTrue, reason: 'grid $key');
            expect(cell.getUserData<CampaignGridCellData>()?.source, '한국어 보정 결과', reason: 'grid evidence: $key');
          }
          final rank = expected['rank'] as int;
          expect(
            row.cells['rank']!.getUserData<CampaignGridCellData>()?.display == labels[LabelKeys.charaRank]![rank],
            isTrue,
            reason: 'displayed management rank label',
          );
          for (final field in _aptitudes.entries) {
            expect(
              row.cells[field.key]!.value == field.value.parse(original),
              isTrue,
              reason: 'preserved aptitude: ${field.key}',
            );
          }
          expect(
            row.getUserData<CharaDetailRecord>()!.trainee.rank == original.trainee.rank,
            isTrue,
            reason: 'trainee icon rank',
          );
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
      final receipts = Directory(p.join(paths.storageDir.path, 'kr_campaign', 'numeric-results'));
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
