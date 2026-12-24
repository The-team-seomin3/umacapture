import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:umacapture/src/core/kr_receipt_inspection.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/chara_detail/campaign_projection.dart';
import 'package:umacapture/src/chara_detail/chara_detail_record.dart';
import 'package:umacapture/src/chara_detail/kr_raw_evidence.dart';
import 'package:umacapture/src/chara_detail/numeric_projection.dart';
import 'package:umacapture/src/chara_detail/storage.dart';
import 'package:umacapture/src/core/app_variant.dart';
import 'package:umacapture/src/core/campaign_queue_io.dart';
import 'package:umacapture/src/core/campaign_runtime_io.dart';
import 'package:umacapture/src/core/mapper_init.dart';
import 'package:umacapture/src/core/numeric_runtime_io.dart';
import 'package:umacapture/src/core/green_skill_runtime_io.dart';
import 'package:umacapture/src/core/kr_correction_paths.dart';
import 'package:umacapture/src/core/kr_correction_runtimes_io.dart';
import 'package:umacapture/src/core/kr_raw_preview_feed.dart';
import 'package:umacapture/src/chara_detail/green_skill_projection.dart';
import 'package:umacapture/src/core/path_entity.dart';
import 'package:umacapture/src/core/platform_channel.dart';
import 'package:umacapture/src/core/platform_controller.dart';
import 'package:umacapture/src/core/providers.dart';
import 'package:umacapture/src/core/version_check.dart';
import 'package:umacapture/src/core/storage/long_read_registry.dart';
import 'package:umacapture/src/core/video_import_ops.dart';
import 'package:umacapture/src/gui/capture.dart';

import 'support/hive.dart';
import 'support/kr_fixture_reader.dart';
import 'support/records.dart';

final _captureWiring = Provider<Ref>((ref) => ref);

/// Leaves scheduling, metadata/provenance, the native capture event, storage
/// admission and grid-facing publication live; only recognition is substituted.
class _Runs {
  bool restoreSkillResults = false;
  void Function(String reader)? observe;
  final greenCalls = <(String, bool)>[];
  final numericCalls = <(String, bool)>[];
  final calls = <String>[];
  final lookups = <String>[];
  final cache = <String, (String, CampaignProjection)>{};
  final missing = <String>{};
  final cacheWaits = <String, Completer<void>>{};
  final inspectionWaits = <String, Completer<void>>{};
  final inspectionCalls = <String>[];
  final waits = <String, Completer<void>>{};
}

class _Runtime extends CampaignRuntime {
  _Runtime(CampaignRuntime config, this.runs)
    : super(
        python: config.python,
        reader: config.reader,
        master: config.master,
        masterSha256: config.masterSha256,
        model: config.model,
        module: config.module,
        config: config.config,
        cacheDirectory: config.cacheDirectory,
      );
  final _Runs runs;

  @override
  Future<void> checkEligible(String id, String captureDirectory) async {
    if (runs.missing.contains(id)) throw FileSystemException('missing campaign.png', captureDirectory);
  }

  @override
  Future<CampaignProjection?> cached(String id, String captureDirectory) async {
    runs.observe?.call('campaign');
    runs.lookups.add(id);
    await runs.cacheWaits[id]?.future;
    final saved = runs.cache[id];
    if (saved == null) return null;
    final record = File(p.join(captureDirectory, 'record.json')).readAsStringSync();
    return saved.$1 == record ? saved.$2 : null;
  }

  @override
  Future<KrReceiptInspection<CampaignProjection>?> restore(String id, String captureDirectory, String date) async {
    final value = await cached(id, captureDirectory);
    return value == null ? null : KrReceiptInspection(KrReceiptStatus.reusable, projection: value, complete: true);
  }

  @override
  Future<KrReceiptInspection<CampaignProjection>> inspect(
    String id,
    String captureDirectory, {
    String? expectedCapturedDate,
  }) async {
    runs.inspectionCalls.add(id);
    await runs.inspectionWaits[id]?.future;
    final value = await cached(id, captureDirectory);
    return value == null
        ? const KrReceiptInspection(KrReceiptStatus.missing)
        : KrReceiptInspection(KrReceiptStatus.reusable, projection: value, complete: true);
  }

  @override
  Future<CampaignProjection> process(
    String id,
    String captureDirectory, {
    bool force = false,
    String? expectedCapturedDate,
    void Function(bool running)? onReaderExecution,
  }) async {
    onReaderExecution?.call(true);
    runs.observe?.call('campaign');
    runs.calls.add(id);
    await runs.waits[id]?.future;
    await checkEligible(id, captureDirectory);
    onReaderExecution?.call(false);
    runs.observe?.call('campaign');
    final result = CampaignProjection.fromReport(
      {
        'schema_version': 1,
        'complete': true,
        'fields': {
          'fans': {'status': 'resolved', 'value': 0},
          'scenario': {'status': 'resolved', 'value': 0},
          'trained_date': {'status': 'resolved', 'value': '2026/12/01'},
          'race_summary': {
            'status': 'resolved',
            'value': {'races': 0, 'wins': 0},
          },
        },
        'races': [],
        'race_summary_matches': true,
        'known_g1_wins': 0,
        'unclassified_wins': 0,
        'g1_wins': 0,
      },
      nativePlacings: [],
      titleGids: {},
      g1Sids: {},
      scenarioLabels: ['island'],
      scenarioAliases: {
        'island': ['무인도'],
      },
    );
    runs.cache[id] = (File(p.join(captureDirectory, 'record.json')).readAsStringSync(), result);
    return result;
  }
}

class _Numeric extends NumericRuntime {
  _Numeric(NumericRuntime config, this.runs)
    : super(python: config.python, reader: config.reader, model: config.model, cacheDirectory: config.cacheDirectory);
  final _Runs runs;
  @override
  Future<void> checkEligible(String id, String captureDirectory, {String? expectedCapturedDate}) async {
    if (!File(p.join(captureDirectory, 'skill.png')).existsSync()) throw const FileSystemException('missing skill.png');
  }

  @override
  Future<KrReceiptInspection<NumericProjection>?> restore(String id, String captureDirectory, String date) async =>
      null;
  @override
  Future<NumericProjection> process(
    String id,
    String captureDirectory, {
    bool force = false,
    String? expectedCapturedDate,
    void Function(bool running)? onReaderExecution,
  }) async {
    await checkEligible(id, captureDirectory);
    runs.observe?.call('numeric');
    if (!runs.restoreSkillResults || force) {
      onReaderExecution?.call(true);
      runs.observe?.call('numeric');
      runs.numericCalls.add((id, force));
      onReaderExecution?.call(false);
      runs.observe?.call('numeric');
    }
    final score = int.parse(await File(p.join(captureDirectory, 'skill.png')).readAsString());
    return NumericProjection(score: score, speed: force ? 1 : null, stamina: 1, power: 1, guts: 1, intelligence: 1);
  }
}

class _Green extends GreenSkillRuntime {
  _Green(GreenSkillRuntime config, this.runs)
    : super(
        python: config.python,
        reader: config.reader,
        model: config.model,
        master: config.master,
        masterSha256: config.masterSha256,
        cacheDirectory: config.cacheDirectory,
      );
  final _Runs runs;
  @override
  Future<void> checkEligible(String id, String captureDirectory, {String? expectedCapturedDate}) async {
    if (!await File(p.join(captureDirectory, 'skill.png')).exists()) {
      throw const FileSystemException('missing skill.png');
    }
  }

  @override
  Future<KrReceiptInspection<GreenSkillProjection>?> restore(String id, String captureDirectory, String date) async =>
      null;
  @override
  Future<GreenSkillProjection> process(
    String id,
    String captureDirectory, {
    bool force = false,
    String? expectedCapturedDate,
    void Function(bool running)? onReaderExecution,
  }) async {
    await checkEligible(id, captureDirectory);
    runs.observe?.call('green');
    if (!runs.restoreSkillResults || force) {
      onReaderExecution?.call(true);
      runs.observe?.call('green');
      runs.greenCalls.add((id, force));
      onReaderExecution?.call(false);
      runs.observe?.call('green');
    }
    return const GreenSkillProjection.pending();
  }
}

class _Late extends CharaDetailRecordStorage {
  _Late(this.onScanned);
  final FutureOr<void> Function() onScanned;
  @override
  Future<RecordScanResult> scanRecords(DirectoryPath dir) async {
    final result = await super.scanRecords(dir);
    await onScanned();
    return result;
  }
}

class _Store {
  _Store(this.container, this.controller);
  final ProviderContainer container;
  final PlatformController controller;
  CampaignQueue get queue => container.read(campaignQueueProvider.notifier);
  CampaignQueueState get state => container.read(campaignQueueProvider);
  void finish(String id, {bool success = true, bool imported = false}) {
    controller.handleNativeMessage(
      jsonEncode({
        'type': 'onCharaDetailFinished',
        'id': id,
        'success': success,
        if (imported) 'origin': harvestOriginVideoImport,
      }),
    );
  }

  void dispose() {
    controller.dispose();
    container.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeMappers);
  useHiveForTest(['settings']);
  late Directory temp;
  late PathInfo paths;
  late _Runs runs;
  late List<_Store> stores;
  late List<String> nativeMethods;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('campaign-queue-');
    final root = DirectoryPath(temp.path);
    paths = PathInfo(
      documentDir: root,
      supportDir: root,
      executableDir: root / 'exe',
      downloadDir: root / 'dl',
      dataRoot: root,
    );
    Directory(paths.charaDetailActiveDir.path).createSync(recursive: true);
    capturedRecordRetention.clear();
    runs = _Runs();
    stores = [];
    nativeMethods = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformChannel.channel,
      (call) async {
        nativeMethods.add(call.method);
        return null;
      },
    );
  });
  tearDown(() async {
    for (final store in stores) {
      store.dispose();
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformChannel.channel,
      null,
    );
    capturedRecordRetention.clear();
    await temp.delete(recursive: true);
  });

  CharaDetailRecord write(String id, int card, {bool archived = false, RecordType type = RecordType.standard}) {
    final record = makeRecord(id: id, card: card, recordType: type);
    final shelf = archived ? paths.charaDetailArchiveDir : paths.charaDetailActiveDir;
    final file = File(p.join(shelf.path, id, 'record.json'))..createSync(recursive: true);
    file.writeAsStringSync(jsonEncode(record.toMap()));
    return record;
  }

  Future<_Store> boot({
    FutureOr<void> Function()? onScanned,
    void Function(CampaignQueueState)? onState,
    KrCorrectionRuntimes? runtimes,
  }) async {
    final container = ProviderContainer(
      overrides: [
        platformControllerProvider.overrideWith((ref) => PlatformController(ref, const {})),
        pathLayoutProvider.overrideWithValue(paths),
        pathInfoLoader.overrideWith((ref) async => paths),
        moduleVersionLoader.overrideWith((ref) async => null),
        campaignRuntimeFactoryProvider.overrideWithValue((config) => runtimes?.campaign() ?? _Runtime(config, runs)),
        greenSkillRuntimeFactoryProvider.overrideWithValue((config) => runtimes?.greenSkills() ?? _Green(config, runs)),
        numericRuntimeFactoryProvider.overrideWithValue((config) => runtimes?.numeric() ?? _Numeric(config, runs)),
        if (onScanned != null) charaDetailRecordStorageLoaderProvider.overrideWith(() => _Late(onScanned)),
      ],
    );
    container.listen(charaDetailRecordStorageLoaderProvider, (_, _) {});
    container.listen(campaignQueueProvider, (_, state) => onState?.call(state));
    await container.read(charaDetailRecordStorageLoaderProvider.future);
    await container.read(charaDetailArchiveStorageLoaderProvider.future);
    listenLiveCaptureLongRead(container.read(_captureWiring));
    final store = _Store(container, container.read(platformControllerProvider)!);
    stores.add(store);
    return store;
  }

  Map<String, String> config() => {
    'python': 'python',
    'model': p.join(temp.path, 'model'),
    'master': p.join(temp.path, 'master'),
    'master_sha256': 'a' * 64,
    'module': paths.modulesDir.path,
    'config': p.join(temp.path, 'config'),
  };
  Future<void> waitFor(bool Function() condition, String reason) async {
    final end = DateTime.now().add(const Duration(seconds: 8));
    while (!condition() && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
    expect(condition(), isTrue, reason: reason);
  }

  Future<void> startSession(_Store store) async {
    await store.controller.startCapture();
    expect(store.container.read(krCapturePriorityProvider), KrCapturePriority.dispatching);
    store.controller.handleNativeMessage('{"type":"onCaptureStarted"}');
    expect(store.container.read(krCapturePriorityProvider), KrCapturePriority.capturing);
  }

  Future<void> stopSession(_Store store) async {
    await store.controller.stopCapture();
    store.controller.handleNativeMessage('{"type":"onCaptureStopped"}');
    await waitFor(() => !store.container.read(capturingStateProvider), 'capture stopped');
  }

  Future<(_Store, Completer<void>)> bootWithStartupStage({bool twoRecords = false}) async {
    final old = write('old', 1);
    final other = twoRecords ? write('other', 3) : null;
    if (other != null) File(p.join(paths.charaDetailActiveDir.path, 'other', 'skill.png')).writeAsStringSync('12');
    File(p.join(paths.charaDetailActiveDir.path, 'old', 'skill.png')).writeAsStringSync('10');
    final journal = File(p.join(paths.storageDir.path, 'kr_campaign', 'queue.json'))..createSync(recursive: true);
    journal.writeAsStringSync(
      jsonEncode({
        'version': 1,
        'captures': {'old': old.metadata.capturedDate, if (other != null) 'other': other.metadata.capturedDate},
        'cancelled': [],
        'config': config(),
      }),
    );
    final gate = runs.cacheWaits['old'] = Completer<void>();
    if (twoRecords) runs.cacheWaits['other'] = gate;
    final store = await boot();
    await waitFor(() => runs.lookups.isNotEmpty, 'startup lookup entered');
    return (store, gate);
  }

  test(
    'capture waits for its active startup stage once; live work runs before remaining startup readers',
    () async {
      final (store, gate) = await bootWithStartupStage(twoRecords: true);
      final first = runs.lookups.single;
      final second = first == 'old' ? 'other' : 'old';
      KrCapturePriority priority() => store.container.read(krCapturePriorityProvider);
      final registry = store.container.read(longReadRegistryProvider.notifier);
      expect(registry.heldBy([paths.modulesDir]), LongReadKind.startupRestore);
      final start = store.controller.startCapture();
      final repeated = store.controller.startCapture();
      await waitFor(() => priority() == KrCapturePriority.waiting, 'capture is waiting');
      expect(nativeMethods.where((m) => m == 'startCapture'), isEmpty);
      gate.complete();
      await waitFor(() => nativeMethods.contains('startCapture'), 'single start dispatch after stage');
      expect(priority(), KrCapturePriority.dispatching);
      expect(runs.numericCalls, isEmpty);
      store.controller.handleNativeMessage('{"type":"onCaptureStarted"}');
      expect(priority(), KrCapturePriority.capturing);
      write('live', 2);
      File(p.join(paths.charaDetailActiveDir.path, 'live', 'skill.png')).writeAsStringSync('11');
      store.finish('live');
      await waitFor(
        () => store.state.entries['active/live']?.greenSkill.status == 'partial',
        'live admitted during capture',
      );
      expect(runs.numericCalls.map((call) => call.$1), ['live']);
      expect(runs.greenCalls.map((call) => call.$1), ['live']);
      expect(runs.lookups, isNot(contains(second)));
      store.controller.handleNativeMessage('{"type":"onCaptureStopped"}');
      await waitFor(
        () => store.state.entries['active/$second']?.greenSkill.status == 'partial',
        'both restore rows resumed',
      );
      await Future.wait([start, repeated]);
      expect(priority(), KrCapturePriority.idle);
      expect(nativeMethods.where((m) => m == 'startCapture'), hasLength(1));
      expect(runs.lookups.where((id) => id == first), hasLength(1));
      expect(runs.numericCalls.map((call) => call.$1), ['live', first, second]);
      expect(runs.greenCalls.map((call) => call.$1), ['live', first, second]);
    },
    skip: !isKoreanFactorApp,
  );

  File put(String path, String bytes) {
    final file = File(path)..createSync(recursive: true);
    return file..writeAsStringSync(bytes);
  }

  (KrCorrectionPaths, Map<String, String>, KrFixtureReader, KrCorrectionRuntimes) realReaders() {
    final locations = KrCorrectionPaths(
      storageDirectory: paths.storageDir.path,
      recordsDirectory: paths.charaDetailDir.path,
      modulesDirectory: paths.modulesDir.path,
      executableDirectory: paths.executableDir.path,
    );
    final settings = config();
    for (final name in ['model', 'config', 'master']) {
      put(settings[name]!, '{}');
    }
    settings['master_sha256'] = sha256.convert(utf8.encode('{}')).toString();
    for (final reader in KrCorrectionReader.values) {
      put(locations.toolScript(reader), 'fixture');
    }
    final campaignTool = p.dirname(locations.toolScript(KrCorrectionReader.campaign));
    for (final name in ['fields.py', 'races.py', 'strategy.py', 'scenario_aliases.v1.json']) {
      put(p.join(campaignTool, name), '{}');
    }
    put(p.join(locations.executableDirectory, 'tool', 'kr_factor_ocr', 'kr_factor_ocr.py'), 'fixture');
    put(p.join(locations.modulesDirectory, 'labels.json'), '{"scenario.name":["fixture"]}');
    put(p.join(locations.modulesDirectory, 'race_title_info.json'), '[]');
    put(
      p.join(locations.modulesDirectory, 'version_info.json'),
      '{"region":"JPN","recognizer_version":"2026-01-01T00:00:00+0900"}',
    );
    final transport = KrFixtureReader()
      ..completeCampaignIds.add('child')
      ..partialPairs.add('child/numeric');
    final runtimes = KrCorrectionRuntimes(locations, settings, transport: transport);

    return (locations, settings, transport, runtimes);
  }

  test('capture waits for the in-flight inspection reader and cancelled start resumes', () async {
    write('first', 10, type: RecordType.inheritanceOnly);
    write('second', 20, type: RecordType.inheritanceOnly);
    final store = await boot();
    await store.queue.configure(config());
    await store.queue.inventory();
    await store.queue.enqueue(['active/first', 'active/second'], confirmKorean: true);
    await waitFor(() => !store.state.busy && store.state.verifiedResultCount == 2, 'saved synthetic rows');
    final firstGate = Completer<void>();
    final secondGate = Completer<void>();
    runs.inspectionWaits.addAll({'first': firstGate, 'second': secondGate});
    final sweep = store.queue.inspect();
    await waitFor(() => runs.inspectionCalls.length == 1, 'first inspection holds its reader');
    final first = runs.inspectionCalls.single;
    final second = first == 'first' ? 'second' : 'first';
    final start = store.controller.startCapture();
    await waitFor(() => store.container.read(krCapturePriorityProvider) == KrCapturePriority.waiting, 'waiting start');
    expect(nativeMethods, isNot(contains('startCapture')));
    store.controller.cancelPendingCaptureStart();
    await start;
    runs.inspectionWaits[first]!.complete();
    await waitFor(() => runs.inspectionCalls.length == 2, 'second reader after cancelled start');
    final capture = store.controller.startCapture();
    await waitFor(
      () => store.container.read(krCapturePriorityProvider) == KrCapturePriority.waiting,
      'second start waits',
    );
    runs.inspectionWaits[second]!.complete();
    await capture;
    await waitFor(() => store.state.inspectionPaused, 'last reader finished; paused before success publication');
    expect(store.state.lastFullCheck, isNull);
    store.controller.handleNativeMessage('{"type":"onCaptureStarted"}');
    await stopSession(store);
    await sweep;
    expect(store.state.lastFullCheck, isNotNull);
    expect(runs.inspectionCalls, [first, second]);
    expect(runs.calls, unorderedEquals(['first', 'second']));
  }, skip: !isKoreanFactorApp);

  test('inspection yields repeatedly to capture, reconciles admissions and cancels while paused', () async {
    final (locations, settings, transport, runtimes) = realReaders();
    void capture(String id, int card, {bool archive = false}) {
      write(id, card, type: RecordType.inheritanceOnly, archived: archive);
      final folder = locations.capturePath(archive ? archiveShelf : activeShelf, id);
      for (final name in ['prediction.json', 'campaign.json', 'campaign.png']) {
        put(p.join(folder, name), 'fixture');
      }
    }

    capture('older', 10, archive: true);
    capture('child', 20);
    final store = await boot(runtimes: runtimes);
    await store.queue.configure(settings);
    await store.queue.inventory();
    await store.queue.enqueue(['archive/older', 'active/child'], confirmKorean: true);
    await waitFor(() => !store.state.busy && store.state.verifiedResultCount == 2, 'two saved receipts');

    Future<void> pauseAfterOne() async {
      final started = Completer<void>();
      final sub = store.container.listen(campaignQueueProvider, (_, state) {
        if (state.inspecting &&
            !state.inspectionPaused &&
            state.inspectionTotal - state.remaining == 1 &&
            !started.isCompleted) {
          started.complete();
          unawaited(store.controller.startCapture());
        }
      });
      final sweep = store.queue.inspect();
      await started.future.timeout(const Duration(seconds: 8));
      await waitFor(
        () =>
            store.state.inspectionPaused &&
            store.container.read(krCapturePriorityProvider) == KrCapturePriority.dispatching,
        'inspection paused',
      );
      sub.close();
      store.controller.handleNativeMessage('{"type":"onCaptureStarted"}');
      expect(store.state.remaining, 1);
      capture('fresh', 30);
      store.finish('fresh');
      await waitFor(
        () => store.state.entries['active/fresh']?.projection != null && !store.state.busy,
        'new capture processed during paused inspection',
      );
      expect(store.state.inspecting, isTrue);
      expect(store.state.lastFullCheck, isNull);
      await store.queue.inspect(); // duplicate request cannot start a second sweep
      final secondStart = Completer<void>();
      final secondSub = store.container.listen(campaignQueueProvider, (_, state) {
        if (state.inspecting &&
            !state.inspectionPaused &&
            state.inspectionTotal == 3 &&
            state.remaining == 1 &&
            !secondStart.isCompleted) {
          secondStart.complete();
          unawaited(store.controller.startCapture());
        }
      });
      await stopSession(store);
      await secondStart.future.timeout(const Duration(seconds: 8));
      await waitFor(
        () =>
            store.state.inspectionPaused &&
            store.container.read(krCapturePriorityProvider) == KrCapturePriority.dispatching,
        'repeated pause without losing finished checks',
      );
      secondSub.close();
      store.controller.handleNativeMessage('{"type":"onError","operation":"startCapture","message":"fixture"}');
      await sweep;
    }

    await pauseAfterOne();
    expect(store.state.inspectionTotal, 3);
    expect(store.state.remaining, 0);
    expect(store.state.summary, '검사 완료 · 확인 필요 0건');
    final last = store.state.lastFullCheck;
    expect(last, isNotNull);
    expect(transport.calls, unorderedEquals(['older/campaign', 'child/campaign', 'fresh/campaign']));

    final started = Completer<void>();
    final sub = store.container.listen(campaignQueueProvider, (_, state) {
      if (state.inspecting && state.remaining == 2 && !started.isCompleted) {
        started.complete();
        unawaited(store.controller.startCapture());
      }
    });
    final sweep = store.queue.inspect();
    await started.future.timeout(const Duration(seconds: 8));
    await waitFor(
      () =>
          store.state.inspectionPaused &&
          store.container.read(krCapturePriorityProvider) == KrCapturePriority.dispatching,
      'second pause',
    );
    sub.close();
    store.controller.handleNativeMessage('{"type":"onCaptureStarted"}');
    store.queue.cancelInspection();
    await sweep;
    await stopSession(store);
    expect(store.state.lastFullCheck, last);
    expect(store.state.summary, contains('검사 취소'));
    expect(store.state.inspecting, isFalse);
    expect(transport.calls, hasLength(3));

    // A vanished row must not be dereferenced or counted as checked.
    final deleteStart = Completer<void>();
    final deleteSub = store.container.listen(campaignQueueProvider, (_, state) {
      if (state.inspecting && state.remaining == 2 && !deleteStart.isCompleted) {
        deleteStart.complete();
        unawaited(store.controller.startCapture());
      }
    });
    final afterDelete = store.queue.inspect();
    await deleteStart.future.timeout(const Duration(seconds: 8));
    await waitFor(
      () =>
          store.state.inspectionPaused &&
          store.container.read(krCapturePriorityProvider) == KrCapturePriority.dispatching,
      'deletion pause',
    );
    deleteSub.close();
    store.controller.handleNativeMessage('{"type":"onCaptureStarted"}');
    // Simulate the storage publication following deletion in this disposable fixture.
    store.container.read(charaDetailRecordStorageLoaderProvider.notifier).removeRecords(['fresh']);
    await stopSession(store);
    await afterDelete;
    expect(store.state.inspectionTotal, 2);
    expect(store.state.remaining, 0, reason: store.state.summary);
    expect(store.state.summary, '검사 완료 · 확인 필요 0건');
    expect(store.state.entries, isNot(contains('active/fresh')));
    final afterDeleteLast = store.state.lastFullCheck;
    expect(afterDeleteLast, isNotNull);
    expect(transport.calls, hasLength(3));

    // A new configuration invalidates progress even while the full sweep is paused.
    final configStart = Completer<void>();
    final configSub = store.container.listen(campaignQueueProvider, (_, state) {
      if (state.inspecting && state.remaining == 1 && !configStart.isCompleted) {
        configStart.complete();
        unawaited(store.controller.startCapture());
      }
    });
    final interrupted = store.queue.inspect();
    await configStart.future.timeout(const Duration(seconds: 8));
    await waitFor(
      () =>
          store.state.inspectionPaused &&
          store.container.read(krCapturePriorityProvider) == KrCapturePriority.dispatching,
      'settings pause',
    );
    configSub.close();
    store.controller.handleNativeMessage('{"type":"onCaptureStarted"}');
    await store.queue.configure({...settings, 'python': 'changed-python'});
    await interrupted;
    await stopSession(store);
    await waitFor(() => !store.state.busy, 'configuration restored');
    expect(store.state.lastFullCheck, afterDeleteLast);
    expect(store.state.summary, contains('검사 취소'));
  }, skip: !isKoreanFactorApp);

  test(
    '72-record inspection yields to event loop and updates progress without OCR',
    () async {
      final (locations, settings, transport, runtimes) = realReaders();
      final keys = <String>[];
      for (var i = 0; i < 72; i++) {
        final id = 'record-$i';
        final archive = i.isOdd;
        write(id, i + 1, type: RecordType.inheritanceOnly, archived: archive);
        final shelf = archive ? archiveShelf : activeShelf;
        keys.add('$shelf/$id');
        for (final name in ['prediction.json', 'campaign.json', 'campaign.png']) {
          put(p.join(locations.capturePath(shelf, id), name), 'fixture');
        }
      }
      final store = await boot(runtimes: runtimes);
      await store.queue.configure(settings);
      await store.queue.inventory();
      await store.queue.enqueue(keys, confirmKorean: true);
      await waitFor(() => !store.state.busy && store.state.verifiedResultCount == 72, '72 saved synthetic receipts');
      final calls = transport.calls.length;
      final clock = Stopwatch()..start();
      var ticks = 0;
      final heartbeat = Timer.periodic(const Duration(milliseconds: 16), (_) => ticks++);
      try {
        await store.queue.inspect();
      } finally {
        heartbeat.cancel();
      }
      expect(store.state.lastFullCheck, isNotNull);
      expect(store.state.inspectionTotal, 72);
      expect(store.state.remaining, 0);
      expect(transport.calls.length, calls);
      expect(ticks, greaterThan(0));
      debugPrint('72-pair inspection: ${clock.elapsedMilliseconds}ms, $ticks event-loop ticks');
    },
    skip: !isKoreanFactorApp,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'owned inheritance live and archive admission, inspection and restore skip both skill readers',
    () async {
      final (locations, settings, transport, runtimes) = realReaders();
      void capture(String id, int card, {bool archive = false}) {
        write(id, card, type: RecordType.inheritanceOnly, archived: archive);
        final directory = locations.capturePath(archive ? archiveShelf : activeShelf, id);
        for (final name in ['prediction.json', 'campaign.json', 'campaign.png']) {
          put(p.join(directory, name), 'fixture');
        }
      }

      capture('older', 10, archive: true);
      final store = await boot(runtimes: runtimes);
      await store.queue.configure(settings);
      await store.queue.inventory();
      const older = 'archive/older';
      const live = 'active/child';
      expect(store.state.entries[older]!.eligible, isTrue);
      await store.queue.enqueue([older], confirmKorean: false);
      expect(transport.calls, isEmpty);
      capture('child', 20);
      store.finish('child');
      await waitFor(() => store.state.entries[live]?.status == 'current' && !store.state.busy, 'live inheritance');
      expect(store.state.entries[live]!.projection!.registrationDate, DateTime(2026, 11, 26));
      expect(store.state.entries[live]!.canProcess, isFalse);
      await store.queue.enqueue([older], confirmKorean: true);
      await waitFor(() => store.state.entries[older]?.status == 'partial' && !store.state.busy, 'archive inheritance');
      expect(transport.calls, ['child/campaign', 'older/campaign']);
      for (final key in [live, older]) {
        expect(store.state.entries[key]!.numeric.status, 'notApplicable');
        expect(store.state.entries[key]!.greenSkill.status, 'notApplicable');
      }
      await store.queue.inspect();
      expect(store.state.lastFullCheck, isNotNull);
      expect(store.state.remaining, 0);
      stores.remove(store);
      store.dispose();
      final next = await boot(runtimes: runtimes);
      await waitFor(() => next.state.verifiedResultCount == 2 && !next.state.busy, 'reopened inheritance');
      expect(next.state.entries[older]!.projection!.registrationDate, isNull);
      final lookup = next.container.read(krRawPreviewFeedProvider);
      final captures = {
        RecordSource.active: (await next.container.read(charaDetailRecordStorageLoaderProvider.future)).single,
        RecordSource.archive: (await next.container.read(charaDetailArchiveStorageLoaderProvider.future)).single,
      };
      for (final MapEntry(key: source, value: record) in captures.entries) {
        final directory = locations.capturePath(source.name, record.id);
        final raw = lookup(source, record, directory)!.campaign!;
        expect(raw.imageSha256, sha256.convert(File(p.join(directory, 'campaign.png')).readAsBytesSync()).toString());
        expect(raw.fields.map((field) => field.key), ['scenario', 'registration_date']);
        expect(raw.fields.first.readings.single.score, 0);
        expect(raw.fields.last.readings.single.text, '2026.11.26');
        expect(raw.fields.last.state, source == RecordSource.archive ? KrRawState.failed : KrRawState.reading);
      }
      expect(transport.calls, ['child/campaign', 'older/campaign']);
      transport.completeCampaignIds.add('older');
      await next.queue.enqueue([older], confirmKorean: false);
      await waitFor(() => next.state.entries[older]?.status == 'current' && !next.state.busy, 'explicit retry');
      expect(transport.calls, ['child/campaign', 'older/campaign', 'older/campaign']);
    },
    skip: !isKoreanFactorApp,
  );

  for (final scenario in ['proof-only upgrade', 'missing campaign', 'damaged campaign', 'malformed pointer']) {
    test('startup restores partial siblings without extra OCR: $scenario', () async {
      final (locations, settings, transport, runtimes) = realReaders();
      final child = write('child', 20);
      final capture = locations.capturePath(activeShelf, child.id);
      for (final file in ['prediction.json', 'campaign.json', 'campaign.png', 'skill.png']) {
        put(p.join(capture, file), 'fixture');
      }
      final first = await boot(runtimes: runtimes);
      await first.queue.configure(settings);
      const key = 'active/child';
      await first.queue.enqueue([key], confirmKorean: true);
      await waitFor(() => first.state.verifiedResultCount == 3 && !first.state.busy, 'seed');
      expect(first.state.entries[key]!.numeric.status, 'partial');
      stores.remove(first);
      first.dispose();
      transport.calls.clear();

      File pointer(KrCorrectionReader reader) =>
          File(p.join(locations.resultsPath(reader), '${sha256.convert(utf8.encode(child.id))}.json'));
      final campaign = pointer(KrCorrectionReader.campaign);
      switch (scenario) {
        case 'proof-only upgrade':
          for (final reader in KrCorrectionReader.values) {
            final file = pointer(reader);
            final saved = jsonDecode(file.readAsStringSync()) as Map;
            expect(saved.remove('record_proof'), isNotNull);
            saved.remove('model_hint');
            file.writeAsStringSync(jsonEncode(saved));
          }
        case 'missing campaign':
          campaign.deleteSync();
        case 'damaged campaign':
          final attempt = jsonDecode(campaign.readAsStringSync())['attempt'] as String;
          File(p.join(campaign.parent.path, attempt, 'output', 'campaign-review.json')).writeAsStringSync('{}');
        case 'malformed pointer':
          campaign.writeAsStringSync('{');
      }
      Map<String, String> results() => {
        for (final reader in KrCorrectionReader.values)
          for (final file in Directory(locations.resultsPath(reader)).listSync(recursive: true).whereType<File>())
            file.path: sha256.convert(file.readAsBytesSync()).toString(),
      };
      final before = results();
      final next = await boot(runtimes: runtimes);
      await waitFor(() => next.state.entries[key]?.greenSkill.status == 'current' && !next.state.busy, 'cold restore');
      final entry = next.state.entries[key]!;
      expect(entry.numeric.status, 'partial');
      expect(entry.numeric.projection?.score, 10);
      expect(transport.calls, isEmpty);
      expect(results(), before);
      if (scenario == 'proof-only upgrade') {
        void expectLegacy(_Store app) {
          final row = app.state.entries[key]!;
          expect(row.status, 'current');
          expect(row.projection?.complete, true);
          expect(row.numeric.status, 'partial');
          expect(row.numeric.projection?.score, 10);
          expect(row.numeric.projection?.guts, isNull);
          expect(row.greenSkill.projection?.complete, true);
          expect(transport.calls, isEmpty);
          expect(results(), before);
        }

        expectLegacy(next);
        expect(next.state.saved, hasLength(3));
        await next.queue.inspect({key});
        expect(next.state.summary, '검사 완료 · 확인 필요 0건');
        expect(next.state.lastFullCheck, isNull);
        expect(next.state.saved, isEmpty);
        expectLegacy(next);
        await next.queue.inspect();
        expect(next.state.summary, '검사 완료 · 확인 필요 0건');
        final checked = next.state.lastFullCheck;
        expect(checked, isNotNull);
        expectLegacy(next);

        Future<_Store> restart(_Store current) async {
          stores.remove(current);
          current.dispose();
          final app = await boot(runtimes: runtimes);
          await waitFor(() => app.state.entries[key] != null && !app.state.busy, 'reopen after inspection');
          expect(app.state.lastFullCheck, checked);
          return app;
        }

        final reopened = await restart(next);
        expectLegacy(reopened);
        expect(reopened.state.saved, hasLength(3));

        // Simulate a journal saved by the earlier failed manual check.
        stores.remove(reopened);
        reopened.dispose();
        final journal = File(locations.queuePath);
        final saved = jsonDecode(journal.readAsStringSync()) as Map;
        final history = saved['history'] as Map;
        expect(history, hasLength(3));
        history.updateAll((_, _) => 'check');
        journal.writeAsStringSync(jsonEncode(saved));
        final recovered = await boot(runtimes: runtimes);
        await waitFor(
          () => recovered.state.entries[key] != null && !recovered.state.busy,
          'recover previous check flags',
        );
        expectLegacy(recovered);
        expect(recovered.state.saved, isEmpty);
        expect(recovered.state.lastFullCheck, checked);
        expect(KrCorrectionJournal.parse(journal.readAsStringSync()).history.values, everyElement('ok'));
        return;
      }
      expect(entry.status, 'attention');
      expect(entry.canProcess, true);
      expect(entry.projection, isNull);
      // Direct row action. No manual inspection to prime the repair state.
      await next.queue.enqueue([key], confirmKorean: false);
      await waitFor(() => !next.state.busy && next.state.entries[key]?.greenSkill.status == 'current', 'direct repair');
      expect(transport.calls, ['child/campaign']);
      expect(next.state.entries[key]!.projection?.complete, true);
      expect(next.state.entries[key]!.numeric.status, 'partial');
      for (final reader in [KrCorrectionReader.numeric, KrCorrectionReader.greenSkills]) {
        expect(results()[pointer(reader).path], before[pointer(reader).path]);
      }
    }, skip: !isKoreanFactorApp);
  }

  test(
    'live inheritance rewrite restores saved results after capture and restart without launching a child reader',
    () async {
      final (locations, settings, transport, runtimes) = realReaders();
      final store = await boot(runtimes: runtimes);
      await store.queue.configure(settings);
      void finish(CharaDetailRecord record) {
        store.controller.handleNativeMessage(jsonEncode({'type': 'onCharaDetailStarted', 'record_id': record.id}));
        final capture = locations.capturePath(activeShelf, record.id);
        put(p.join(capture, 'record.json'), jsonEncode(record.toMap()));
        for (final name in ['prediction.json', 'campaign.json', 'campaign.png', 'skill.png']) {
          put(p.join(capture, name), 'fixture');
        }
        store.finish(record.id);
      }

      bool childReady(_Store app) {
        final child = app.state.entries['active/child'];
        return child?.status == 'current' &&
            child?.numeric.status == 'partial' &&
            child?.greenSkill.status == 'current';
      }

      Map<String, dynamic> childPointer(KrCorrectionReader reader) {
        final key = sha256.convert(utf8.encode('child'));
        return jsonDecode(File(p.join(locations.resultsPath(reader), '$key.json')).readAsStringSync())
            as Map<String, dynamic>;
      }

      Map<String, String> resultTree() {
        final root = Directory(locations.correctionDirectory);
        return {
          for (final item in root.listSync(recursive: true).whereType<File>())
            if (item.path != locations.queuePath) item.path: sha256.convert(item.readAsBytesSync()).toString(),
        };
      }

      await startSession(store);
      finish(makeRecord(id: 'child', card: 20, parent1Card: 10, parent1: const [Factor(1, 1)]));
      await waitFor(() => childReady(store) && !store.state.busy, 'first-session child results validated');
      final original = {for (final reader in KrCorrectionReader.values) reader: childPointer(reader)};
      final childFile = File(p.join(locations.capturePath(activeShelf, 'child'), 'record.json'));
      await stopSession(store);
      await startSession(store);
      final rewrite = childFile.parent
          .watch()
          .firstWhere((event) {
            final target = event is FileSystemMoveEvent ? event.destination : event.path;
            return target != null &&
                p.equals(target, childFile.path) &&
                (event is! FileSystemModifyEvent || event.contentChanged);
          })
          .timeout(const Duration(seconds: 8));
      finish(makeRecord(id: 'parent', card: 10, self: const [Factor(1, 1)]));
      await rewrite;
      final linked = childFile.readAsStringSync();
      expect(CharaDetailRecordMapper.fromJson(linked).metadata.recordId.parent1, 'parent');
      await waitFor(
        () => store.state.entries['active/parent']?.greenSkill.status == 'current',
        'new parent finished while capture was active',
      );
      expect(store.state.restorePaused, isTrue);
      expect(store.state.entries['active/child']?.projection, isNull);
      for (final reader in KrCorrectionReader.values) {
        expect(childPointer(reader), original[reader], reason: reader.label);
      }
      expect(transport.calls, [
        for (final id in ['child', 'parent'])
          for (final reader in KrCorrectionReader.values) '$id/${reader.label}',
      ]);

      await stopSession(store);
      await waitFor(() => childReady(store) && !store.state.busy, 'child restored without another OCR attempt');
      expect(transport.calls, hasLength(6));
      expect(childFile.readAsStringSync(), linked);
      final campaign = childPointer(KrCorrectionReader.campaign);
      final derivative = campaign.remove('current_derived') as Map;
      expect(campaign, original[KrCorrectionReader.campaign]);
      final digest = derivative['sha256'];
      final path = p.join(locations.resultsPath(KrCorrectionReader.campaign), 'derived-$digest.json');
      final refreshed = File(path).readAsBytesSync();
      expect(sha256.convert(refreshed).toString(), digest);
      expect(CharaDetailRecordMapper.fromJson(utf8.decode(refreshed)).metadata.recordId.parent1, 'parent');
      for (final reader in [KrCorrectionReader.numeric, KrCorrectionReader.greenSkills]) {
        expect(childPointer(reader), original[reader], reason: reader.label);
      }
      final resultHashes = resultTree();
      stores.remove(store);
      store.dispose();
      final clock = Stopwatch()..start();
      int? first;
      final reopened = await boot(
        runtimes: runtimes,
        onState: (s) {
          if (s.verifiedResultCount > 0) first ??= clock.elapsedMilliseconds;
        },
      );
      await waitFor(
        () =>
            childReady(reopened) &&
            reopened.state.entries['active/parent']?.greenSkill.status == 'current' &&
            !reopened.state.busy,
        'saved results restored after restart',
      );
      expect(transport.calls, hasLength(6));
      expect(resultTree(), resultHashes);
      expect(reopened.state.saved, hasLength(6));
      expect(first, isNotNull);
      debugPrint('Synthetic restart: first $first ms, all ${clock.elapsedMilliseconds} ms');
      await reopened.queue.inspect({'active/child'});
      expect(reopened.state.summary, '검사 완료 · 확인 필요 0건');
      expect(reopened.state.lastFullCheck, isNull);
      expect(reopened.state.saved, hasLength(3));
      expect(childReady(reopened), isTrue);
      await reopened.queue.inspect();
      final success = reopened.state.lastFullCheck;
      expect(success, isNotNull, reason: reopened.state.summary);
      final subscription = reopened.container.listen(campaignQueueProvider, (_, s) {
        if (s.inspecting && s.remaining == 5) reopened.queue.cancelInspection();
      });
      await reopened.queue.inspect();
      subscription.close();
      expect(reopened.state.summary, contains('검사 취소'));
      expect(reopened.state.lastFullCheck, success);
      expect(transport.calls, hasLength(6));
      expect(resultTree(), resultHashes);
      transport.partialPairs.remove('child/numeric');
      await reopened.queue.enqueue(['active/child'], confirmKorean: false);
      await waitFor(
        () => reopened.state.entries['active/child']?.numeric.status == 'current' && !reopened.state.busy,
        'explicit partial retry invokes only the Numeric reader',
      );
      expect(transport.calls, hasLength(7));
      expect(transport.calls.last, 'child/numeric');
      expect(childFile.readAsStringSync(), linked);
      final attempt = childPointer(KrCorrectionReader.numeric)['attempt'] as String;
      final report = File(
        p.join(locations.resultsPath(KrCorrectionReader.numeric), attempt, 'output', 'numeric-review.json'),
      );
      report.writeAsStringSync('{}');
      final damaged = resultTree();
      await reopened.queue.inspect();
      expect(reopened.state.lastFullCheck, success);
      expect(reopened.state.entries['active/child']!.numeric.status, 'attention');
      expect(reopened.state.entries['active/child']!.projection, isNotNull);
      expect(resultTree(), damaged);
      expect(transport.calls, hasLength(7));
      stores.remove(reopened);
      reopened.dispose();
      final resumed = await boot(runtimes: runtimes);
      await waitFor(
        () => resumed.state.entries['active/child']?.greenSkill.status == 'current' && !resumed.state.busy,
        'restore with damaged Numeric',
      );
      expect(resumed.state.lastFullCheck, success);
      expect(resumed.state.entries['active/child']!.numeric.projection, isNull);
      expect(transport.calls, hasLength(7));
      await resumed.queue.enqueue(['active/child'], confirmKorean: false);
      await waitFor(
        () => resumed.state.entries['active/child']?.numeric.status == 'current' && !resumed.state.busy,
        'explicit repair',
      );
      expect(transport.calls.skip(7), ['child/numeric']);
      stores.remove(resumed);
      resumed.dispose();
      put(locations.toolScript(KrCorrectionReader.numeric), 'changed reader');
      final updated = await boot(runtimes: runtimes);
      await waitFor(() => updated.state.verifiedResultCount == 6 && !updated.state.busy, 'targeted reader update');
      expect(transport.calls.skip(8), unorderedEquals(['child/numeric', 'parent/numeric']));
      expect(updated.state.saved, hasLength(4));
      stores.remove(updated);
      updated.dispose();
      put(settings['model']!, 'replacement');
      final replaced = await boot(runtimes: runtimes);
      await waitFor(
        () => replaced.state.verifiedResultCount == 6 && !replaced.state.busy,
        'approved same-path replacement',
      );
      expect(transport.calls, hasLength(16));
      expect(childFile.readAsStringSync(), linked);
    },
    skip: !isKoreanFactorApp,
  );

  test(
    'a child from the first session waits for the second capture to stop after its parent is linked',
    () async {
      final timeline = <String>[];
      final readerPhases = <String, String>{};
      final store = await boot(
        onState: (state) {
          for (final entry in state.entries.values) {
            final phases = {
              'campaign': entry.status,
              'numeric': entry.numeric.status,
              'green': entry.greenSkill.status,
            };
            for (final phase in phases.entries) {
              final reader = '${entry.id}/${phase.key}';
              if (readerPhases[reader] != phase.value && ['running', 'validating'].contains(phase.value)) {
                timeline.add('$reader/${phase.value}');
              }
              readerPhases[reader] = phase.value;
            }
          }
        },
      );
      await store.queue.configure(config());

      void finish(CharaDetailRecord record) {
        store.controller.handleNativeMessage(jsonEncode({'type': 'onCharaDetailStarted', 'record_id': record.id}));
        final dir = Directory(p.join(paths.charaDetailActiveDir.path, record.id))..createSync();
        File(p.join(dir.path, 'record.json')).writeAsStringSync(jsonEncode(record.toMap()));
        File(p.join(dir.path, 'skill.png')).writeAsStringSync('10');
        store.finish(record.id);
      }

      const child = 'active/child';
      const parent = 'active/parent';
      bool corrected(String key) => store.state.entries[key]?.greenSkill.status == 'partial';
      await startSession(store);
      finish(makeRecord(id: 'child', card: 20, parent1Card: 10, parent1: const [Factor(1, 1)]));
      await waitFor(() => corrected(child) && !store.state.busy, 'first-session child finished');
      final childFile = File(p.join(paths.charaDetailActiveDir.path, 'child', 'record.json'));
      final firstBytes = childFile.readAsStringSync();
      expect(runs.cache['child']?.$1, firstBytes);
      await stopSession(store);

      await startSession(store);
      timeline.add('second capture started');
      final rewrite = childFile.parent
          .watch()
          .firstWhere((event) {
            final target = event is FileSystemMoveEvent ? event.destination : event.path;
            return target != null &&
                p.equals(target, childFile.path) &&
                (event is! FileSystemModifyEvent || event.contentChanged);
          })
          .timeout(const Duration(seconds: 8));
      finish(makeRecord(id: 'parent', card: 10, self: const [Factor(1, 1)]));
      await rewrite;
      final linkedBytes = childFile.readAsStringSync();
      final linked = CharaDetailRecordMapper.fromJson(linkedBytes);
      expect(linked.metadata.recordId.parent1, 'parent');
      expect(linkedBytes, isNot(firstBytes));
      await waitFor(() => corrected(parent), 'new parent finished while the second capture remained active');
      expect(store.container.read(krCapturePriorityProvider), KrCapturePriority.capturing);
      expect(store.state.restorePaused, isTrue);
      expect(store.state.entries[child]?.projection, isNull);
      expect(runs.lookups, ['child', 'parent']);
      expect(runs.calls, ['child', 'parent']);

      timeline.add('second capture stopped');
      await stopSession(store);
      await waitFor(() => corrected(child) && !store.state.busy, 'rewritten child corrected after capture');
      expect(runs.lookups, ['child', 'parent', 'child']);
      expect(runs.calls, ['child', 'parent', 'child']);
      expect(runs.cache['child']?.$1, linkedBytes);
      expect(childFile.readAsStringSync(), linkedBytes);
      expect(runs.numericCalls, [('child', false), ('parent', false), ('child', false)]);
      expect(runs.greenCalls, [('child', false), ('parent', false), ('child', false)]);
      Iterable<String> stages(String id) => [
        for (final reader in ['campaign', 'numeric', 'green'])
          for (final phase in ['running', 'validating']) '$id/$reader/$phase',
      ];
      expect(timeline, [
        ...stages('child'),
        'second capture started',
        ...stages('parent'),
        'second capture stopped',
        ...stages('child'),
      ]);
      expect(nativeMethods.where((m) => m == 'startCapture'), hasLength(2));
      expect(nativeMethods.where((m) => m == 'stopCapture'), hasLength(2));
    },
    skip: !isKoreanFactorApp,
  );

  test('cancelling a waiting start releases startup work without dispatch', () async {
    final (store, gate) = await bootWithStartupStage();
    final start = store.controller.startCapture();
    await waitFor(() => store.container.read(krCapturePriorityProvider) == KrCapturePriority.waiting, 'waiting');
    store.controller.cancelPendingCaptureStart();
    gate.complete();
    await start;
    await waitFor(() => store.state.entries['active/old']?.greenSkill.status == 'partial', 'restore resumed');
    expect(store.container.read(krCapturePriorityProvider), KrCapturePriority.idle);
    expect(nativeMethods, isNot(contains('startCapture')));
    expect(store.container.read(longReadRegistryProvider), isEmpty);
  }, skip: !isKoreanFactorApp);

  test('a module writer still blocks KR start', () async {
    final store = await boot();
    final registry = store.container.read(longReadRegistryProvider.notifier);
    final token = registry.claimUntilReleased(kind: LongReadKind.moduleInstall, paths: [paths.modulesDir]);
    await store.controller.startCapture();
    expect(nativeMethods, isNot(contains('startCapture')));
    expect(store.container.read(krCapturePriorityProvider), KrCapturePriority.idle);
    registry.release(token);
  }, skip: !isKoreanFactorApp);

  test('a zip reader arriving on the scratch tree while capture waits causes refusal', () async {
    final (store, gate) = await bootWithStartupStage();
    final start = store.controller.startCapture();
    await waitFor(() => store.container.read(krCapturePriorityProvider) == KrCapturePriority.waiting, 'waiting');
    final registry = store.container.read(longReadRegistryProvider.notifier);
    final writer = registry.claimUntilReleased(kind: LongReadKind.zip, paths: [paths.tempDir]);
    await start;
    expect(nativeMethods, isNot(contains('startCapture')));
    registry.release(writer);
    gate.complete();
    await waitFor(() => store.state.entries['active/old']?.greenSkill.status == 'partial', 'old work released');
    expect(nativeMethods, isNot(contains('startCapture')));
  }, skip: !isKoreanFactorApp);
  test('a native start failure releases remaining startup readers', () async {
    final (store, gate) = await bootWithStartupStage();
    final start = store.controller.startCapture();
    await waitFor(
      () => store.container.read(krCapturePriorityProvider) == KrCapturePriority.waiting,
      'waiting for restore',
    );
    gate.complete();
    await waitFor(() => nativeMethods.contains('startCapture'), 'native start sent');
    store.controller.handleNativeMessage('{"type":"onError","operation":"startCapture","message":"pipeline refused"}');
    await start;
    await waitFor(
      () => store.state.entries['active/old']?.greenSkill.status == 'partial',
      'failed start released startup',
    );
    expect(store.container.read(krCapturePriorityProvider), KrCapturePriority.idle);
    expect(store.container.read(longReadRegistryProvider), isEmpty);
    expect(nativeMethods.where((m) => m == 'startCapture'), hasLength(1));
  }, skip: !isKoreanFactorApp);

  test('KR native dispatch already holds the capture paths and a frame error cannot release them', () async {
    final store = await boot();
    final registry = store.container.read(longReadRegistryProvider.notifier);
    final ack = Completer<void>();
    LongReadKind? blockedWriter;
    Map<LongReadToken, LongReadClaim> claims() => store.container.read(longReadRegistryProvider);
    final atDispatch = <LongReadToken>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformChannel.channel,
      (call) async {
        nativeMethods.add(call.method);
        if (call.method == 'startCapture') {
          atDispatch.addAll(claims().keys);
          try {
            final writer = registry.claimUntilReleasedWhenFree(
              kind: LongReadKind.moduleInstall,
              paths: [paths.modulesDir],
            );
            registry.release(writer);
          } on LongReadNotStartedException catch (error) {
            blockedWriter = error.heldBy;
          }
          await ack.future;
        }
        return null;
      },
    );

    final start = store.controller.startCapture();
    await waitFor(() => nativeMethods.contains('startCapture'), 'native dispatch entered');
    final token = atDispatch.single;
    final pendingHolds = claims()[token]?.holds;
    expect(claims()[token]?.kind, LongReadKind.captureStarting);
    expect(blockedWriter, LongReadKind.captureStarting);
    expect(registry.heldBy([paths.charaDetailActiveDir]), LongReadKind.captureStarting);
    expect(registry.heldBy([paths.tempDir]), LongReadKind.captureStarting);

    store.controller.handleNativeMessage('{"type":"onError","message":"updateFrame failed: camera unavailable"}');
    expect(store.container.read(krCapturePriorityProvider), KrCapturePriority.dispatching);
    expect(claims().keys, [token]);
    await store.controller.startCapture();
    expect(nativeMethods.where((method) => method == 'startCapture'), hasLength(1));

    store.controller.handleNativeMessage('{"type":"onCaptureStarted"}');
    await waitFor(() => store.container.read(capturingStateProvider), 'successful capture flag');
    expect(store.container.read(krCapturePriorityProvider), KrCapturePriority.capturing);
    expect(claims().keys, [token], reason: 'the flag must reuse the dispatch reservation');
    expect(claims()[token]?.kind, LongReadKind.liveCapture);
    expect(claims()[token]?.holds, same(pendingHolds), reason: 'acknowledgment preserves every claimed path');
    ack.complete();
    await start;
    await stopSession(store);
    expect(claims(), isEmpty);
  }, skip: !isKoreanFactorApp);

  test('a rejected native method releases the dispatch reservation and resumes earlier work', () async {
    final (store, gate) = await bootWithStartupStage();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformChannel.channel,
      (call) async {
        nativeMethods.add(call.method);
        if (call.method == 'startCapture') {
          throw PlatformException(code: 'PlatformMethodError', message: 'native start method refused');
        }
        return null;
      },
    );
    final start = store.controller.startCapture();
    await waitFor(() => store.container.read(krCapturePriorityProvider) == KrCapturePriority.waiting, 'waiting');
    gate.complete();
    await start;
    await waitFor(() => !store.state.busy, 'earlier restoration drained after rejection');
    expect(store.state.entries['active/old']?.greenSkill.status, 'partial');
    expect(store.container.read(krCapturePriorityProvider), KrCapturePriority.idle);
    expect(store.container.read(longReadRegistryProvider), isEmpty);
    expect(nativeMethods.where((method) => method == 'startCapture'), hasLength(1));
    expect(store.container.read(charaDetailCaptureStateProvider).status, CharaDetailCaptureStatus.failed);
  }, skip: !isKoreanFactorApp);

  test('retained session-one completion stays deferred after ingestion during session two', () async {
    final scanned = Completer<void>();
    final resume = Completer<void>();
    var delayScan = false;
    final store = await boot(
      onScanned: () async {
        if (!delayScan) return;
        delayScan = false;
        scanned.complete();
        await resume.future;
      },
    );
    await store.queue.configure(config());

    await startSession(store);
    final first = store.container.read(krCapturePriorityProvider.notifier).session;
    expect(first, isNotNull);
    delayScan = true;
    store.container.invalidate(charaDetailRecordStorageLoaderProvider);
    final rebuilding = store.container.read(charaDetailRecordStorageLoaderProvider.future);
    await scanned.future;
    final child = makeRecord(id: 'retained-child', card: 20, parent1Card: 10, parent1: const [Factor(1, 1)]);
    final childDir = Directory(p.join(paths.charaDetailActiveDir.path, child.id))..createSync();
    final childFile = File(p.join(childDir.path, 'record.json'))..writeAsStringSync(jsonEncode(child.toMap()));
    File(p.join(childDir.path, 'skill.png')).writeAsStringSync('10');
    store.finish(child.id);
    expect(capturedRecordRetention.pendingEvents.single.captureSession, same(first));
    expect(runs.lookups, isEmpty);
    await stopSession(store);

    await startSession(store);
    expect(store.container.read(krCapturePriorityProvider.notifier).session, isNot(same(first)));
    resume.complete();
    await rebuilding;
    final childKey = 'active/${child.id}';
    await waitFor(
      () => capturedRecordRetention.pending.isEmpty && store.state.entries[childKey]?.knownKr == true,
      'the old completion was ingested and consent journaled in session two',
    );
    final parent = makeRecord(id: 'parent', card: 10, self: const [Factor(1, 1)]);
    final parentDir = Directory(p.join(paths.charaDetailActiveDir.path, parent.id))..createSync();
    File(p.join(parentDir.path, 'record.json')).writeAsStringSync(jsonEncode(parent.toMap()));
    File(p.join(parentDir.path, 'skill.png')).writeAsStringSync('11');
    store.finish(parent.id);
    await waitFor(() => store.state.entries['active/parent']?.greenSkill.status == 'partial', 'current parent ran');
    final linkedBytes = childFile.readAsStringSync();
    expect(CharaDetailRecordMapper.fromJson(linkedBytes).metadata.recordId.parent1, parent.id);
    expect(store.state.restorePaused, isTrue);
    expect(runs.lookups, [parent.id]);
    expect(runs.calls, [parent.id]);
    expect(runs.numericCalls, [(parent.id, false)]);
    expect(runs.greenCalls, [(parent.id, false)]);

    await stopSession(store);
    await waitFor(
      () => !store.state.busy && store.state.entries[childKey]?.greenSkill.status == 'partial',
      'old work drained',
    );
    expect(runs.lookups, [parent.id, child.id]);
    expect(runs.calls, [parent.id, child.id]);
    expect(runs.numericCalls, [(parent.id, false), (child.id, false)]);
    expect(runs.greenCalls, [(parent.id, false), (child.id, false)]);
    expect(runs.cache[child.id]?.$1, linkedBytes);
  }, skip: !isKoreanFactorApp);

  test('capture completion does not activate the KR queue on JP', () async {
    final store = await boot();
    write('ordinary', 1);
    store.finish('ordinary');
    await waitFor(
      () => store.container.read(charaDetailRecordStorageLoaderProvider.notifier).getBy(id: 'ordinary') != null,
      'JP admission',
    );
    expect(store.state.entries, isEmpty);
    expect(store.container.read(campaignProjectionsProvider), isEmpty);
    expect(store.container.read(numericProjectionsProvider), isEmpty);
    expect(store.container.read(greenSkillProjectionsProvider), isEmpty);
    expect(runs.calls, isEmpty);
  }, skip: isKoreanFactorApp);

  test(
    'automatic live admission and retained replay exclude failed, duplicate, imported and friend inheritance captures',
    () async {
      write('stored', 1);
      final store = await boot(
        onScanned: () {
          write('replay', 2);
          capturedRecordRetention.retain('replay');
        },
      );
      await waitFor(
        () => store.state.entries['active/replay']?.status == 'error',
        'unconfigured replay shows a retry reason',
      );
      expect(store.state.entries['active/replay']!.detail, contains('python'));
      await store.queue.configure(config());
      await waitFor(
        () => store.state.entries['active/replay']?.status == 'current',
        'replay recognized after configuration',
      );
      write('duplicate', 1);
      store.finish('duplicate');
      write('notlive', 3);
      store.finish('notlive', imported: true);
      write('failed', 4);
      store.finish('failed', success: false);
      write('inherit', 5, type: RecordType.friendInheritance);
      store.finish('inherit');
      write('fresh', 6);
      store.finish('fresh');
      await waitFor(
        () => store.state.entries['active/fresh']?.numeric.status == 'missing',
        'admitted capture reached projected grid values',
      );
      expect(store.state.entries['active/fresh']?.status, 'current');
      expect(store.container.read(campaignProjectionsProvider)['fresh']!.g1Wins, 0);
      expect(runs.calls, ['replay', 'fresh']);
      expect(store.state.entries.keys, unorderedEquals(['active/replay', 'active/fresh']));
      expect(capturedRecordRetention.pending, isEmpty);
      final original = File(p.join(paths.charaDetailActiveDir.path, 'fresh', 'record.json')).readAsBytesSync();
      store.dispose();
      stores.remove(store);
      final next = await boot();
      await waitFor(
        () => next.state.entries['active/fresh']?.status == 'current',
        'stored eligibility and cache reopened',
      );
      expect(next.container.read(campaignProjectionsProvider)['fresh']!.scenarioLabel, '무인도');
      expect(runs.calls, ['replay', 'fresh']);
      expect(File(p.join(paths.charaDetailActiveDir.path, 'fresh', 'record.json')).readAsBytesSync(), original);
    },
    skip: !isKoreanFactorApp,
  );

  test('saved results reopen through checking; only reader calls enter running', () async {
    write('sample', 7);
    File(p.join(paths.charaDetailActiveDir.path, 'sample', 'skill.png')).writeAsStringSync('100');
    final store = await boot();
    await store.queue.configure(config());
    await store.queue.inventory();
    const key = 'active/sample';
    final phases = <String>[];
    void inspect(String reader) {
      final row = store.state.entries[key]!;
      final observed = switch (reader) {
        'campaign' => row.status,
        'numeric' => row.numeric.status,
        _ => row.greenSkill.status,
      };
      phases.add('$reader/$observed');
    }

    runs.observe = inspect;
    await store.queue.enqueue([key], confirmKorean: true);
    await waitFor(() => store.state.entries[key]?.greenSkill.status == 'partial', 'fresh results');
    expect(phases, [
      for (final reader in ['campaign', 'numeric', 'green'])
        for (final phase in ['checking', 'running', 'validating']) '$reader/$phase',
    ]);
    store.dispose();
    stores.remove(store);
    runs.restoreSkillResults = true;
    runs.observe = null;
    final observed = <String>{};
    final next = await boot(
      onState: (state) {
        final row = state.entries[key];
        if (row != null) {
          observed.addAll([
            'campaign/${row.status}',
            'numeric/${row.numeric.status}',
            'green/${row.greenSkill.status}',
          ]);
        }
      },
    );
    await waitFor(() => next.state.entries[key]?.greenSkill.status == 'partial', 'reopened saved results');
    for (final reader in ['campaign', 'numeric', 'green']) {
      expect(observed, contains('$reader/checking'));
      expect(observed, isNot(contains('$reader/running')));
    }
    expect(next.state.entries[key]?.status, 'current');
    expect(next.state.entries[key]?.numeric.status, 'partial');
    final row = (await next.container.read(charaDetailRecordStorageLoaderProvider.future)).single;
    final directory = p.join(paths.charaDetailActiveDir.path, row.id);
    final lookup = next.container.read(krRawPreviewFeedProvider);
    expect(lookup(RecordSource.active, row, directory)?.numericStatus, 'partial');
    expect(lookup(RecordSource.archive, row, directory), isNull);
    expect(lookup(RecordSource.active, makeRecord(id: row.id, card: 2), directory), isNull);
    expect(lookup(RecordSource.active, row, p.join(paths.charaDetailArchiveDir.path, row.id)), isNull);
    expect(runs.calls, ['sample']);
    expect(runs.numericCalls, [('sample', false)]);
    expect(runs.greenCalls, [('sample', false)]);
    observed.clear();
    await next.queue.enqueue([key], confirmKorean: false);
    await waitFor(() => runs.greenCalls.length == 2, 'explicit partial retry');
    for (final reader in ['numeric', 'green']) {
      expect(observed, contains('$reader/preparing'));
      expect(observed, isNot(contains('$reader/checking')));
      expect(observed, contains('$reader/running'));
    }
    expect(runs.numericCalls.last, ('sample', true));
    expect(runs.greenCalls.last, ('sample', true));
  }, skip: !isKoreanFactorApp);

  test('green skills use origin confirmation and retry independently of campaign setup', () async {
    write('legacy', 8);
    final skill = File(p.join(paths.charaDetailActiveDir.path, 'legacy', 'skill.png'))..writeAsStringSync('123');
    final store = await boot();
    await store.queue.configure(
      config()
        ..remove('module')
        ..remove('config'),
    );
    await store.queue.inventory();
    const key = 'active/legacy';
    expect(store.state.entries[key]?.greenSkill.eligible, isTrue);
    await store.queue.enqueue([key], confirmKorean: false);
    expect(runs.greenCalls, isEmpty);
    expect(store.container.read(greenSkillProjectionsProvider), isEmpty);
    await store.queue.enqueue([key], confirmKorean: true);
    await waitFor(() => store.state.entries[key]?.greenSkill.status == 'partial', 'partial green evidence');
    expect(store.container.read(greenSkillProjectionsProvider).containsKey('legacy'), isTrue);
    expect(store.state.entries[key]?.status, 'error');
    await store.queue.enqueue([key], confirmKorean: false);
    await waitFor(() => runs.greenCalls.length == 2, 'explicit green retry');
    expect(runs.greenCalls.last, ('legacy', true));
    await skill.writeAsString('456', flush: true);
    await waitFor(() => runs.greenCalls.length >= 3, 'changed green evidence');
    expect(runs.greenCalls.last, ('legacy', false));
  }, skip: !isKoreanFactorApp);

  test(
    'numeric-only inventory, explicit KR origin, partial retry and changed evidence reach the active shelf',
    () async {
      write('legacy', 8);
      final skill = File(p.join(paths.charaDetailActiveDir.path, 'legacy', 'skill.png'))..writeAsStringSync('123');
      final store = await boot();
      await store.queue.configure({'python': 'python', 'model': config()['model']!});
      await store.queue.inventory();
      const key = 'active/legacy';
      expect(store.state.entries[key]?.eligible, isFalse);
      expect(store.state.entries[key]?.numeric.eligible, isTrue);
      await store.queue.enqueue([key], confirmKorean: false);
      expect(runs.numericCalls, isEmpty);
      expect(store.container.read(numericProjectionsProvider), isEmpty);
      expect(store.container.read(greenSkillProjectionsProvider), isEmpty);

      await store.queue.enqueue([key], confirmKorean: true);
      await waitFor(() => store.state.entries[key]?.numeric.status == 'partial', 'independent numeric result');
      expect(store.state.entries[key]?.status, 'error');
      expect(store.container.read(numericProjectionsProvider)['legacy']?.score, 123);
      expect(store.container.read(numericProjectionsProvider)['legacy']?.speed, isNull);
      await store.queue.enqueue([key], confirmKorean: false);
      await waitFor(() => store.state.entries[key]?.numeric.status == 'current', 'retry of partial receipt');
      expect(runs.numericCalls, [('legacy', false), ('legacy', true)]);
      expect(store.container.read(numericProjectionsProvider)['legacy']?.speed, 1);
      await skill.writeAsString('987', flush: true);
      await waitFor(
        () => store.container.read(numericProjectionsProvider)['legacy']?.score == 987,
        'skill evidence changed',
      );
      expect(store.container.read(numericProjectionsProvider)['legacy']?.speed, isNull);
      expect(runs.calls, isEmpty);
    },
    skip: !isKoreanFactorApp,
  );

  test('an unreadable or unsupported saved journal cannot be silently replaced', () async {
    final journal = File(p.join(paths.storageDir.path, 'kr_campaign', 'queue.json'))..createSync(recursive: true);
    const original = '{"version":999,"captures":{"old":"preserved"}}';
    journal.writeAsStringSync(original);
    write('legacy', 4);
    final store = await boot();
    await store.queue.configure(config());
    expect(store.state.error, isNotNull);
    expect(store.state.config, isEmpty);
    expect(journal.readAsStringSync(), original);
    expect(runs.calls, isEmpty);
  }, skip: !isKoreanFactorApp);

  test('historical inventory requires KR selection and cancels only records still waiting', () async {
    write('historical', 8);
    write('archived', 9, archived: true);
    write('missing', 10);
    runs.missing.add('missing');
    final store = await boot();
    await store.queue.configure(config());
    await store.queue.inventory();
    expect(store.state.entries['active/missing']?.status, 'missing');
    expect(store.state.entries['archive/archived']?.eligible, isTrue);
    const selected = ['active/historical', 'archive/archived'];
    await store.queue.enqueue(selected, confirmKorean: false);
    expect(runs.calls, isEmpty);
    final gate = runs.waits['historical'] = Completer<void>();
    await store.queue.enqueue(selected, confirmKorean: true);
    await waitFor(() => runs.calls.contains('historical'), 'historical run started');
    expect(store.container.read(campaignProjectionsProvider)['historical']!.fans, isNull);
    await store.queue.cancelPending();
    gate.complete();
    await waitFor(
      () => store.state.entries['active/historical']?.status == 'current',
      'running result preserved on cancel',
    );
    expect(store.state.entries['archive/archived']?.status, 'cancelled');
    expect(runs.calls, ['historical']);
    await store.queue.enqueue(['archive/archived'], confirmKorean: false);
    await waitFor(
      () => store.state.entries['archive/archived']?.status == 'current',
      'previously consented archive can retry',
    );
    expect(store.container.read(campaignProjectionsProvider).containsKey('archived'), isFalse);
    store.container.read(recordSourceProvider.notifier).set(RecordSource.archive);
    expect(store.container.read(campaignProjectionsProvider)['archived']!.fans, 0);
  }, skip: !isKoreanFactorApp);
  test('isolated same ID across shelves and directory mismatch', () async {
    write('shared', 8);
    write('shared', 9, archived: true);
    final store = await boot();
    final c = store.container;
    await store.queue.configure(config());
    await store.queue.inventory();
    await store.queue.enqueue(['active/shared'], confirmKorean: true);
    await waitFor(() => store.state.entries['active/shared']?.status == 'current', 'active only');
    final active = (await c.read(charaDetailRecordStorageLoaderProvider.future)).single;
    final archive = (await c.read(charaDetailArchiveStorageLoaderProvider.future)).single;
    final a = p.join(paths.charaDetailActiveDir.path, active.id);
    final b = p.join(paths.charaDetailArchiveDir.path, archive.id);
    final before = List.of(runs.calls);
    final read = c.read(krRawPreviewFeedProvider);
    expect(read(RecordSource.active, active, a), isNotNull);
    expect(read(RecordSource.active, archive, a), isNull);
    expect(read(RecordSource.active, active, b), isNull);
    expect(read(RecordSource.archive, active, b), isNull);
    expect(read(RecordSource.archive, archive, b), isNull);
    expect(runs.calls, before);
  }, skip: !isKoreanFactorApp);
}
