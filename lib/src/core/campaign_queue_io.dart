import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '/const.dart';
import '/src/chara_detail/campaign_projection.dart';
import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/numeric_projection.dart';
import '/src/chara_detail/green_skill_projection.dart';
import '/src/chara_detail/storage.dart';
import '/src/core/app_variant.dart';
import '/src/core/campaign_runtime_io.dart';
import '/src/core/fs/record_id_safety.dart';
import '/src/core/numeric_runtime_io.dart';
import '/src/core/green_skill_runtime_io.dart';
import '/src/core/path_entity.dart';
import '/src/core/providers.dart';
import '/src/core/storage/long_read_registry.dart';
import '/src/core/skill_image_runtime_io.dart';

typedef NumericQueueResult = ReaderQueueResult<NumericProjection>;
typedef GreenSkillQueueResult = ReaderQueueResult<GreenSkillProjection>;

class ReaderQueueResult<T> {
  const ReaderQueueResult(this.status, {this.detail = '', this.eligible = false, this.projection});
  final String status, detail;
  final bool eligible;
  final T? projection;
}

const _activeReaderStatuses = {'checking', 'preparing', 'running', 'validating'};

class CampaignQueueEntry {
  const CampaignQueueEntry({
    required this.id,
    required this.shelf,
    required this.status,
    this.detail = '',
    this.knownKr = false,
    this.eligible = false,
    this.projection,
    this.numeric = const NumericQueueResult('queued'),
    this.greenSkill = const GreenSkillQueueResult('queued'),
  });
  final String id, shelf, status, detail;
  final bool knownKr, eligible;
  final CampaignProjection? projection;
  final NumericQueueResult numeric;
  final GreenSkillQueueResult greenSkill;
  bool get canProcess =>
      status != 'queued' &&
      !_activeReaderStatuses.contains(status) &&
      !_activeReaderStatuses.contains(numeric.status) &&
      !_activeReaderStatuses.contains(greenSkill.status) &&
      (eligible || numeric.eligible || greenSkill.eligible);
}

class CampaignQueueState {
  const CampaignQueueState({this.config = const {}, this.entries = const {}, this.busy = false, this.error});
  final Map<String, String> config;
  final Map<String, CampaignQueueEntry> entries;
  final bool busy;
  final String? error;

  int get verifiedResultCount => entries.values
      .expand((entry) => [entry.projection, entry.numeric.projection, entry.greenSkill.projection])
      .whereType<Object>()
      .length;
}

final campaignRuntimeFactoryProvider = Provider<CampaignRuntime Function(CampaignRuntime)>(
  (ref) =>
      (runtime) => runtime,
);
final numericRuntimeFactoryProvider = Provider<NumericRuntime Function(NumericRuntime)>(
  (ref) =>
      (runtime) => runtime,
);
final numericProjectionsProvider = Provider<Map<String, NumericProjection>>((ref) {
  if (!isKoreanFactorApp) return const {};
  final shelf = ref.watch(recordSourceProvider).name;
  return {
    for (final row in ref.watch(campaignQueueProvider).entries.values)
      if (row.shelf == shelf && row.knownKr) row.id: row.numeric.projection ?? const NumericProjection.pending(),
  };
});
final greenSkillRuntimeFactoryProvider = Provider<GreenSkillRuntime Function(GreenSkillRuntime)>(
  (ref) =>
      (runtime) => runtime,
);
final greenSkillProjectionsProvider = Provider<Map<String, GreenSkillProjection>>((ref) {
  if (!isKoreanFactorApp) return const {};
  final shelf = ref.watch(recordSourceProvider).name;
  return {
    for (final row in ref.watch(campaignQueueProvider).entries.values)
      if (row.shelf == shelf && row.knownKr) row.id: row.greenSkill.projection ?? const GreenSkillProjection.pending(),
  };
});
final campaignQueueProvider = NotifierProvider<CampaignQueue, CampaignQueueState>(CampaignQueue.new);
final campaignProjectionsProvider = Provider<Map<String, CampaignProjection>>((ref) {
  if (!isKoreanFactorApp) return const {};
  final shelf = ref.watch(recordSourceProvider).name;
  final rows = ref.watch(campaignQueueProvider).entries.values;
  return {
    for (final row in rows)
      if (row.shelf == shelf && row.knownKr) row.id: row.projection ?? const CampaignProjection.pending(),
  };
});

// The queue observes both shelves. Dispatch capture effects through the container
// lifetime ref, as for recordArrivalEffects, so the store never depends on its observer.
void startCampaignQueue(Ref ref) => ref.read(containerRefProvider).read(campaignQueueProvider);
void admitCampaignCapture(Ref ref, String id, String capturedDate) =>
    unawaited(ref.read(containerRefProvider).read(campaignQueueProvider.notifier).admit(id, capturedDate));

class CampaignQueue extends Notifier<CampaignQueueState> {
  _Work? _work;

  @override
  CampaignQueueState build() {
    if (!isKoreanFactorApp) return const CampaignQueueState();
    final paths = ref.watch(pathInfoLoader).unwrapPrevious().asData?.value;
    if (paths == null) return const CampaignQueueState();
    final work = _Work(
      paths,
      ref.read(longReadRegistryProvider.notifier),
      ref.watch(campaignRuntimeFactoryProvider),
      ref.watch(numericRuntimeFactoryProvider),
      ref.watch(greenSkillRuntimeFactoryProvider),
      (next) => state = next,
    );
    _work = work;
    ref.onDispose(() {
      work.close();
      _work = null;
    });
    void track(String shelf, AsyncValue<List<CharaDetailRecord>>? before, AsyncValue<List<CharaDetailRecord>> after) {
      work.updateShelf(shelf, after.unwrapPrevious().asData?.value ?? const []);
    }

    ref.listen(charaDetailRecordStorageLoaderProvider, (a, b) => track('active', a, b), fireImmediately: true);
    ref.listen(charaDetailArchiveStorageLoaderProvider, (a, b) => track('archive', a, b), fireImmediately: true);
    scheduleMicrotask(work.start);
    return const CampaignQueueState();
  }

  Future<void> admit(String id, String date) async => _work?.admit(id, date);
  Future<void> configure(Map<String, String> config) async => _work?.configure(config);
  Future<void> inventory() async => _work?.inventory();
  Future<void> enqueue(Iterable<String> keys, {required bool confirmKorean}) async =>
      _work?.enqueue(keys.toList(), confirmKorean);
  Future<void> cancelPending() async => _work?.cancelPending();
}

class _Work {
  _Work(this.paths, this.registry, this.runtimeFactory, this.numericFactory, this.greenSkillFactory, this.publish);
  final CampaignRuntime Function(CampaignRuntime) runtimeFactory;
  final NumericRuntime Function(NumericRuntime) numericFactory;
  final GreenSkillRuntime Function(GreenSkillRuntime) greenSkillFactory;
  final PathInfo paths;
  final LongReadRegistry registry;
  final void Function(CampaignQueueState) publish;
  final _rows = <String, CharaDetailRecord>{};
  final _entries = <String, CampaignQueueEntry>{};
  // A consent/arrival follows its capture between shelves, never an unrelated reused ID.
  Map<String, String> _known = {};
  Set<String> _cancelled = {};
  final _jobs = <String>{};
  final _force = <String>{};
  final _forceNumeric = <String>{};
  final _forceGreenSkill = <String>{};
  final _epochs = <String, int>{};
  final _watches = <String, StreamSubscription<FileSystemEvent>>{};
  Map<String, String> _config = {};
  Future<void> _tail = Future.value();
  final _loaded = Completer<void>();
  bool _closed = false, _working = false, _started = false, _journalReady = false;
  String? _error;
  String? _running;
  static const _settingsKeys = ['python', 'model', 'master', 'master_sha256', 'module', 'config'];
  Directory get _home => Directory(p.join(paths.storageDir.path, krCampaignDirectoryName));
  String _capture(String key) => p.joinAll([paths.charaDetailDir.path, ...key.split('/')]);
  File get _journal => File(p.join(_home.path, 'queue.json'));

  Future<void> _serial(Future<void> Function() action) {
    _tail = _tail.then((_) async {
      if (_closed) return;
      try {
        await action();
      } catch (e) {
        _error = e.toString();
      }
      _emit();
    });
    return _tail;
  }

  void _emit() {
    if (!_closed && _loaded.isCompleted) {
      publish(
        CampaignQueueState(
          config: Map.unmodifiable(_config),
          entries: Map.unmodifiable(_entries),
          busy: _working || _jobs.isNotEmpty,
          error: _error,
        ),
      );
    }
  }

  void close() {
    _closed = true;
    for (final w in _watches.values) {
      unawaited(w.cancel());
    }
    _watches.clear();
    if (!_loaded.isCompleted) _loaded.complete();
  }

  Future<void> start() async {
    if (_started || _closed) return;
    _started = true;
    await _serial(() async {
      if (await _journal.exists()) {
        final saved = jsonDecode(await _journal.readAsString()) as Map;
        if (saved['version'] != 1) throw const FormatException('캠페인 대기열 버전을 확인하세요.');
        final config = Map<String, String>.from(saved['config'] as Map);
        final known = Map<String, String>.from(saved['captures'] as Map);
        final cancelled = Set<String>.from(saved['cancelled'] as List);
        _config = config;
        _known = known;
        _cancelled = cancelled;
      }
      _journalReady = true;
    });
    if (!_loaded.isCompleted) _loaded.complete();
    if (_closed) return;
    for (final key in _rows.keys.toList()) {
      _scheduleKnown(key);
    }
    _syncWatches();
    _emit();
    _kick();
  }

  Future<void> _save({Map<String, String>? config, Map<String, String>? known, Set<String>? cancelled}) async {
    if (!_journalReady) throw const FormatException('저장된 대기열을 먼저 복구한 후 앱을 다시 여세요.');
    await _home.create(recursive: true);
    final tmp = File('${_journal.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'version': 1,
        'config': config ?? _config,
        'captures': known ?? _known,
        'cancelled': (cancelled ?? _cancelled).toList(),
      }),
      flush: true,
    );
    if (_closed) {
      await tmp.delete();
      return;
    }
    await tmp.rename(_journal.path);
    _config = config ?? _config;
    _known = known ?? _known;
    _cancelled = cancelled ?? _cancelled;
    _error = null;
  }

  bool _isKnown(String key) {
    final row = _rows[key];
    return row != null && _known[row.id] == row.metadata.capturedDate;
  }

  void _set(
    String key,
    String status, {
    String detail = '',
    bool eligible = false,
    CampaignProjection? projection,
    NumericQueueResult? numeric,
    GreenSkillQueueResult? greenSkill,
  }) {
    final row = _rows[key];
    if (row == null) return;
    _entries[key] = CampaignQueueEntry(
      id: row.id,
      shelf: key.split('/').first,
      status: status,
      knownKr: _isKnown(key),
      eligible: eligible,
      detail: detail,
      projection: projection,
      numeric: numeric ?? _entries[key]?.numeric ?? const NumericQueueResult('queued'),
      greenSkill: greenSkill ?? _entries[key]?.greenSkill ?? const GreenSkillQueueResult('queued'),
    );
  }

  void _invalidate(String key) {
    _epochs[key] = (_epochs[key] ?? 0) + 1;
    _entries.remove(key);
    _jobs.remove(key);
    _force.remove(key);
    _forceNumeric.remove(key);
    _forceGreenSkill.remove(key);
  }

  void updateShelf(String shelf, List<CharaDetailRecord> records) {
    final old = _rows.keys.where((k) => k.startsWith('$shelf/')).toSet();
    for (final row in records) {
      if (!isSafeRecordId(row.id)) continue;
      final key = '$shelf/${row.id}';
      old.remove(key);
      if (identical(_rows[key], row)) continue;
      _rows[key] = row;
      _invalidate(key);
      if (_loaded.isCompleted) _scheduleKnown(key);
    }
    for (final key in old) {
      _rows.remove(key);
      _invalidate(key);
    }
    if (_loaded.isCompleted && !_closed) {
      _syncWatches();
      // Store callbacks can run during another provider's build.
      scheduleMicrotask(() {
        _emit();
        _kick();
      });
    }
  }

  void _scheduleKnown(String key) {
    final row = _rows[key];
    if (!_isKnown(key) || row!.isInheritanceOnly) return;
    if (_cancelled.contains(row.id)) {
      _set(
        key,
        'cancelled',
        eligible: true,
        numeric: const NumericQueueResult('cancelled', eligible: true),
        greenSkill: const GreenSkillQueueResult('cancelled', eligible: true),
      );
      return;
    }
    _set(key, 'queued', numeric: const NumericQueueResult('queued'), greenSkill: const GreenSkillQueueResult('queued'));
    _jobs.add(key);
  }

  Future<void> admit(String id, String date) async {
    await _loaded.future;
    await _serial(() async {
      final key = 'active/$id';
      final row = _rows[key];
      if (row == null || row.metadata.capturedDate != date || row.isInheritanceOnly) return;
      await _save(known: {..._known, id: date}, cancelled: {..._cancelled}..remove(id));
      if (_entries[key]?.projection == null && _running != key) _scheduleKnown(key);
      _syncWatches();
    });
    _kick();
  }

  CampaignRuntime _runtime() {
    for (final key in _settingsKeys) {
      if ((_config[key] ?? '').isEmpty) throw FormatException('캠페인 보정 설정 필요 ($key)');
    }
    // The SIDs used for filtering must refer to the module loaded by the grid.
    if (!p.equals(p.normalize(p.absolute(_config['module']!)), p.normalize(p.absolute(paths.modulesDir.path)))) {
      throw const FormatException('현재 KR 앱의 modules 폴더를 선택하세요.');
    }
    return runtimeFactory(
      CampaignRuntime(
        python: _config['python']!,
        reader: p.join(paths.executableDir.path, 'tool', 'kr_campaign_ocr', 'kr_campaign.py'),
        master: _config['master']!,
        masterSha256: _config['master_sha256']!,
        model: _config['model']!,
        module: _config['module']!,
        config: _config['config']!,
        cacheDirectory: p.join(_home.path, 'results'),
      ),
    );
  }

  NumericRuntime _numericRuntime() {
    for (final key in ['python', 'model']) {
      if ((_config[key] ?? '').isEmpty) throw FormatException('평가점·스탯 보정 설정 필요 ($key)');
    }
    return numericFactory(
      NumericRuntime(
        python: _config['python']!,
        reader: p.join(paths.executableDir.path, 'tool', 'kr_numeric_ocr', 'kr_numeric.py'),
        model: _config['model']!,
        cacheDirectory: p.join(_home.path, 'numeric-results'),
      ),
    );
  }

  GreenSkillRuntime _greenSkillRuntime() {
    for (final key in ['python', 'model', 'master', 'master_sha256']) {
      if ((_config[key] ?? '').isEmpty) throw FormatException('녹색 스킬 보정 설정 필요 ($key)');
    }
    return greenSkillFactory(
      GreenSkillRuntime(
        python: _config['python']!,
        reader: p.join(paths.executableDir.path, 'tool', 'kr_green_skill_ocr', 'read_green_skills.py'),
        model: _config['model']!,
        master: _config['master']!,
        masterSha256: _config['master_sha256']!,
        cacheDirectory: p.join(_home.path, 'green-skill-results'),
      ),
    );
  }

  Future<void> configure(Map<String, String> input) async {
    await _loaded.future;
    await _serial(() async {
      await _save(config: {for (final k in _settingsKeys) k: (input[k] ?? '').trim()});
      for (final key in _rows.keys) {
        _invalidate(key);
        _scheduleKnown(key);
      }
      _syncWatches();
    });
    _kick();
  }

  Future<void> inventory() async {
    await _loaded.future;
    // Do not hold the state mutation queue across a whole historical library.
    for (final key in _rows.keys.toList()) {
      if (_closed) return;
      final row = _rows[key];
      final epoch = _epochs[key];
      if (row == null || _jobs.contains(key) || _running == key) continue;
      final previous = _entries[key];
      if (previous?.projection != null &&
          previous?.numeric.projection != null &&
          previous?.greenSkill.projection != null) {
        continue;
      }
      final eligible = _cancelled.contains(row.id) ? 'cancelled' : 'eligible';
      var status = previous?.status ?? eligible;
      var detail = previous?.detail ?? '';
      var campaignEligible = previous?.eligible ?? false;
      var numeric = previous?.numeric ?? NumericQueueResult(eligible);
      var greenSkill = previous?.greenSkill ?? GreenSkillQueueResult(eligible);
      if (row.isInheritanceOnly) {
        status = 'incompatible';
        detail = '계승 전용 기록';
        numeric = NumericQueueResult(status);
        greenSkill = GreenSkillQueueResult(status);
      } else {
        Future<ReaderQueueResult<T>> inspect<T>(
          ReaderQueueResult<T> current,
          SkillImageRuntime<T> Function() runtime,
        ) async {
          if (current.projection != null) return current;
          try {
            await runtime().checkEligible(row.id, _capture(key), expectedCapturedDate: row.metadata.capturedDate);
            return ReaderQueueResult<T>(eligible, eligible: true);
          } catch (e) {
            return ReaderQueueResult<T>(e is FileSystemException ? 'missing' : 'incompatible', detail: e.toString());
          }
        }

        numeric = await inspect(numeric, _numericRuntime);
        greenSkill = await inspect(greenSkill, _greenSkillRuntime);
        if (previous?.projection == null) {
          try {
            await _runtime().checkEligible(row.id, _capture(key));
            status = eligible;
            detail = '';
            campaignEligible = true;
          } catch (e) {
            status = e is FileSystemException ? 'missing' : 'incompatible';
            detail = e.toString();
            campaignEligible = false;
          }
        }
      }
      if (!_closed &&
          _epochs[key] == epoch &&
          identical(_entries[key], previous) &&
          !_jobs.contains(key) &&
          _running != key) {
        _set(
          key,
          status,
          detail: detail,
          eligible: campaignEligible,
          projection: previous?.projection,
          numeric: numeric,
          greenSkill: greenSkill,
        );
      }
    }
    _emit();
  }

  Future<void> enqueue(List<String> keys, bool confirmKorean) async {
    await _loaded.future;
    await _serial(() async {
      final accepted = <String, CharaDetailRecord>{};
      for (final key in keys) {
        final row = _rows[key];
        if (row == null || row.isInheritanceOnly || (!_isKnown(key) && !confirmKorean)) continue;
        final entry = _entries[key];
        if (_running == key ||
            (entry?.status == 'current' &&
                entry?.numeric.status == 'current' &&
                entry?.greenSkill.status == 'current')) {
          continue;
        }
        accepted[key] = row;
      }
      if (accepted.isEmpty) return;
      await _save(
        known: {..._known, for (final row in accepted.values) row.id: row.metadata.capturedDate},
        cancelled: {..._cancelled}..removeAll(accepted.values.map((r) => r.id)),
      );
      for (final key in accepted.keys) {
        if (_entries[key]?.status == 'partial') _force.add(key);
        if (_entries[key]?.numeric.status == 'partial') _forceNumeric.add(key);
        if (_entries[key]?.greenSkill.status == 'partial') _forceGreenSkill.add(key);
        _scheduleKnown(key);
      }
      _syncWatches();
    });
    _kick();
  }

  Future<void> cancelPending() async {
    await _loaded.future;
    await _serial(() async {
      final waiting = _jobs.toList();
      _jobs.clear();
      try {
        await _save(
          cancelled: {
            ..._cancelled,
            for (final key in waiting)
              if (_rows[key] case final row?) row.id,
          },
        );
      } catch (_) {
        for (final key in waiting) {
          _scheduleKnown(key);
        }
        rethrow;
      }
      for (final key in waiting) {
        _force.remove(key);
        _forceNumeric.remove(key);
        _forceGreenSkill.remove(key);
        _scheduleKnown(key);
      }
    });
    _kick();
  }

  void _kick() {
    if (_closed || _working || _jobs.isEmpty) return;
    _working = true;
    unawaited(_drain());
  }

  Future<void> _drain() async {
    try {
      while (!_closed && _jobs.isNotEmpty) {
        final key = _jobs.first;
        _jobs.remove(key);
        _running = key;
        final force = _force.remove(key);
        final forceNumeric = _forceNumeric.remove(key);
        final forceGreenSkill = _forceGreenSkill.remove(key);
        final epoch = _epochs[key];
        final row = _rows[key];
        if (row == null) continue;
        await _processCampaign(key, row, epoch, force);
        if (!_closed && _epochs[key] == epoch) {
          await _processReader<NumericProjection>(
            key,
            row,
            epoch,
            forceNumeric,
            _numericRuntime,
            (p) => p.complete,
            (result) => _setReader(key, numeric: result),
          );
        }
        if (!_closed && _epochs[key] == epoch) {
          await _processReader<GreenSkillProjection>(
            key,
            row,
            epoch,
            forceGreenSkill,
            _greenSkillRuntime,
            (p) => p.complete,
            (result) => _setReader(key, greenSkill: result),
          );
        }
      }
    } finally {
      _running = null;
      _working = false;
      _emit();
    }
  }

  Future<void> _processCampaign(String key, CharaDetailRecord row, int? epoch, bool force) async {
    _set(key, force ? 'preparing' : 'checking');
    _emit();
    try {
      final run = _runtime();
      final projection = await registry.holdWhenFree(
        kind: LongReadKind.campaign,
        paths: [
          DirectoryPath(_capture(key)),
          DirectoryPath(run.module),
          DirectoryPath(_home.path),
          FilePath(run.master),
          FilePath(run.config),
          FilePath(run.model),
        ],
        contention: LongReadContention.defer,
        // Capture can remain armed across many trainees. The admitted record is
        // read-only here and the runner rechecks the source before publication.
        disregarding: const {LongReadKind.liveCapture},
        action: (_) async {
          if (_closed || _epochs[key] != epoch) return null;
          final cached = force ? null : await run.cached(row.id, _capture(key));
          return cached ??
              await run.process(
                row.id,
                _capture(key),
                force: force,
                onReaderExecution: _readerExecution(key, epoch, (status) => _set(key, status)),
              );
        },
      );
      if (!_closed && projection != null && _epochs[key] == epoch) {
        _set(key, projection.complete ? 'current' : 'partial', eligible: !projection.complete, projection: projection);
      }
    } catch (e) {
      if (!_closed && _epochs[key] == epoch) {
        _set(key, e is FileSystemException ? 'missing' : 'error', detail: e.toString(), eligible: true);
      }
    }
  }

  void Function(bool) _readerExecution(String key, int? epoch, void Function(String) update) => (running) {
    if (_closed || _epochs[key] != epoch) return;
    update(running ? 'running' : 'validating');
    _emit();
  };

  void _setReader(String key, {NumericQueueResult? numeric, GreenSkillQueueResult? greenSkill}) {
    final entry = _entries[key]!;
    _set(
      key,
      entry.status,
      detail: entry.detail,
      eligible: entry.eligible,
      projection: entry.projection,
      numeric: numeric,
      greenSkill: greenSkill,
    );
  }

  Future<void> _processReader<T>(
    String key,
    CharaDetailRecord row,
    int? epoch,
    bool force,
    SkillImageRuntime<T> Function() prepare,
    bool Function(T) complete,
    void Function(ReaderQueueResult<T>) update,
  ) async {
    update(ReaderQueueResult<T>(force ? 'preparing' : 'checking'));
    _emit();
    try {
      final run = prepare();
      final projection = await registry.holdWhenFree<T?>(
        kind: LongReadKind.campaign,
        paths: [
          DirectoryPath(_capture(key)),
          DirectoryPath(_home.path),
          FilePath(run.model),
          FilePath(run.reader),
          for (final path in run.additionalInputs.values) FilePath(path),
        ],
        contention: LongReadContention.defer,
        disregarding: const {LongReadKind.liveCapture},
        action: (_) async {
          if (_closed || _epochs[key] != epoch) return null;
          return run.process(
            row.id,
            _capture(key),
            force: force,
            expectedCapturedDate: row.metadata.capturedDate,
            onReaderExecution: _readerExecution(key, epoch, (status) => update(ReaderQueueResult<T>(status))),
          );
        },
      );
      if (!_closed && projection != null && _epochs[key] == epoch) {
        final done = complete(projection);
        update(ReaderQueueResult<T>(done ? 'current' : 'partial', eligible: !done, projection: projection));
      }
    } catch (e) {
      if (!_closed && _epochs[key] == epoch) {
        update(
          ReaderQueueResult<T>(e is FileSystemException ? 'missing' : 'error', detail: e.toString(), eligible: true),
        );
      }
    }
  }

  void _syncWatches() {
    if (_closed) return;
    final targets = <String, Set<String>>{};
    void watchFile(String name) {
      if (name.isEmpty) return;
      targets.putIfAbsent(p.dirname(name), () => {}).add(p.basename(name));
    }

    for (final key in ['master', 'config', 'model']) {
      watchFile(_config[key] ?? '');
    }
    final module = _config['module'];
    if (module != null && module.isNotEmpty) {
      for (final file in ['version_info.json', 'labels.json', 'race_title_info.json']) {
        watchFile(p.join(module, file));
      }
    }
    final tools = p.join(paths.executableDir.path, 'tool');
    for (final name in ['kr_campaign.py', 'fields.py', 'races.py', 'scenario_aliases.v1.json']) {
      watchFile(p.join(tools, 'kr_campaign_ocr', name));
    }
    watchFile(p.join(tools, 'kr_factor_ocr', 'kr_factor_ocr.py'));
    watchFile(p.join(tools, 'kr_numeric_ocr', 'kr_numeric.py'));
    watchFile(p.join(tools, 'kr_green_skill_ocr', 'read_green_skills.py'));
    _watchTargets = targets;
    final captureKeys = <String, String>{};
    for (final key in _rows.keys.where(_isKnown)) {
      final dir = _capture(key);
      captureKeys[dir] = key;
      targets[dir] = {'record.json', 'prediction.json', 'campaign.png', 'campaign.json', 'skill.png'};
    }
    _watchedCaptures = captureKeys;
    for (final dir in _watches.keys.where((dir) => !targets.containsKey(dir)).toList()) {
      unawaited(_watches.remove(dir)!.cancel());
    }
    for (final dir in targets.keys) {
      if (_watches.containsKey(dir) || !Directory(dir).existsSync()) continue;
      _watches[dir] = Directory(dir).watch().listen(
        (event) {
          if (event is FileSystemModifyEvent && !event.contentChanged) return;
          final files = _watchTargets[dir];
          final dest = event is FileSystemMoveEvent ? event.destination : null;
          if (_closed ||
              files == null ||
              (!p.equals(event.path, dir) &&
                  !files.contains(p.basename(event.path)) &&
                  (dest == null || !files.contains(p.basename(dest))))) {
            return;
          }
          final single = _watchedCaptures[dir];
          final affected = single == null ? _rows.keys.where(_isKnown).toList() : [single];
          for (final key in affected) {
            _invalidate(key);
            _scheduleKnown(key);
          }
          _emit();
          _kick();
        },
        onDone: () {
          _watches.remove(dir);
        },
        onError: (Object e) {
          _error = e.toString();
          _emit();
        },
      );
    }
  }

  Map<String, Set<String>> _watchTargets = {};
  Map<String, String> _watchedCaptures = {};
}
