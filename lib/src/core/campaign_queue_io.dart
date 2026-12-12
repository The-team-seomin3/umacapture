import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '/src/chara_detail/campaign_projection.dart';
import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/numeric_projection.dart';
import '/src/chara_detail/green_skill_projection.dart';
import '/src/chara_detail/storage.dart';
import '/src/core/app_variant.dart';
import '/src/core/campaign_runtime_io.dart';
import '/src/core/fs/record_id_safety.dart';
import '/src/core/kr_correction_paths.dart';
import '/src/core/kr_correction_runtimes_io.dart';
import '/src/core/kr_raw_preview_feed.dart';
import '/src/core/numeric_runtime_io.dart';
import '/src/core/green_skill_runtime_io.dart';
import '/src/core/path_entity.dart';
import '/src/core/platform_controller.dart';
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
  const CampaignQueueState({
    this.config = const {},
    this.entries = const {},
    this.busy = false,
    this.restorePaused = false,
    this.error,
  });
  final Map<String, String> config;
  final Map<String, CampaignQueueEntry> entries;
  final bool busy;
  final bool restorePaused;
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
final numericProjectionsForSourceProvider = Provider.family<Map<String, NumericProjection>, RecordSource>((
  ref,
  source,
) {
  if (!isKoreanFactorApp) return const {};
  return {
    for (final row in ref.watch(campaignQueueProvider).entries.values)
      if (row.shelf == source.name && row.knownKr) row.id: row.numeric.projection ?? const NumericProjection.pending(),
  };
});
final numericProjectionsProvider = Provider<Map<String, NumericProjection>>(
  (ref) => ref.watch(numericProjectionsForSourceProvider(ref.watch(recordSourceProvider))),
);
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
final campaignProjectionsForSourceProvider = Provider.family<Map<String, CampaignProjection>, RecordSource>((
  ref,
  source,
) {
  if (!isKoreanFactorApp) return const {};
  final rows = ref.watch(campaignQueueProvider).entries.values;
  return {
    for (final row in rows)
      if (row.shelf == source.name && row.knownKr) row.id: row.projection ?? const CampaignProjection.pending(),
  };
});
final campaignProjectionsProvider = Provider<Map<String, CampaignProjection>>(
  (ref) => ref.watch(campaignProjectionsForSourceProvider(ref.watch(recordSourceProvider))),
);

// The queue observes both shelves. Dispatch capture effects through the container
// lifetime ref, as for recordArrivalEffects, so the store never depends on its observer.
void startCampaignQueue(Ref ref) => ref.read(containerRefProvider).read(campaignQueueProvider);
void admitCampaignCapture(Ref ref, String id, String capturedDate, KrCaptureSession? session) =>
    unawaited(ref.read(containerRefProvider).read(campaignQueueProvider.notifier).admit(id, capturedDate, session));

class CampaignQueue extends Notifier<CampaignQueueState> {
  _Work? _work;

  @override
  CampaignQueueState build() {
    if (!isKoreanFactorApp) return const CampaignQueueState();
    final paths = ref.watch(pathInfoLoader).unwrapPrevious().asData?.value;
    if (paths == null) return const CampaignQueueState();
    final rawFeed = ref.read(krRawPreviewFeedProvider.notifier);
    late final _Work work;
    work = _Work(
      paths,
      ref.read(longReadRegistryProvider.notifier),
      ref.watch(campaignRuntimeFactoryProvider),
      ref.watch(numericRuntimeFactoryProvider),
      ref.watch(greenSkillRuntimeFactoryProvider),
      (next) {
        state = next;
        rawFeed.publish(work.rawPreview);
      },
      () => ref.read(krCapturePriorityProvider),
      () => ref.read(krCapturePriorityProvider.notifier).session,
    );
    _work = work;
    ref.onDispose(() {
      work.close();
      _work = null;
      scheduleMicrotask(() => rawFeed.clear(work.rawPreview));
    });
    void track(String shelf, AsyncValue<List<CharaDetailRecord>>? before, AsyncValue<List<CharaDetailRecord>> after) {
      work.updateShelf(shelf, after.unwrapPrevious().asData?.value ?? const []);
    }

    ref.listen(charaDetailRecordStorageLoaderProvider, (a, b) => track(activeShelf, a, b), fireImmediately: true);
    ref.listen(charaDetailArchiveStorageLoaderProvider, (a, b) => track(archiveShelf, a, b), fireImmediately: true);
    ref.listen(krCapturePriorityProvider, work.capturePriorityChanged);
    scheduleMicrotask(work.start);
    return const CampaignQueueState();
  }

  Future<void> admit(String id, String date, KrCaptureSession? session) async => _work?.admit(id, date, session);
  Future<void> configure(Map<String, String> config) async => _work?.configure(config);
  Future<void> inventory() async => _work?.inventory();
  Future<void> enqueue(Iterable<String> keys, {required bool confirmKorean}) async =>
      _work?.enqueue(keys.toList(), confirmKorean);
  Future<void> cancelPending() async => _work?.cancelPending();
}

enum _ReaderStage { campaign, numeric, greenSkill }

class _Work {
  _Work(
    this.paths,
    this.registry,
    this.runtimeFactory,
    this.numericFactory,
    this.greenSkillFactory,
    this.publish,
    this.capturePriority,
    this.captureSession,
  );
  final CampaignRuntime Function(CampaignRuntime) runtimeFactory;
  final NumericRuntime Function(NumericRuntime) numericFactory;
  final GreenSkillRuntime Function(GreenSkillRuntime) greenSkillFactory;
  final PathInfo paths;
  final LongReadRegistry registry;
  final void Function(CampaignQueueState) publish;
  final KrCapturePriority Function() capturePriority;
  final KrCaptureSession? Function() captureSession;
  final _rows = <String, CharaDetailRecord>{};
  final _entries = <String, CampaignQueueEntry>{};
  // A consent/arrival follows its capture between shelves, never an unrelated reused ID.
  Map<String, String> _known = {};
  Set<String> _cancelled = {};
  final _jobs = <String>{};
  final _nextReader = <String, _ReaderStage>{};
  final _sessionAdmissions = <String, String>{};
  final _explicit = <String>{};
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
  KrCorrectionPaths get _layout => KrCorrectionPaths(
    storageDirectory: paths.storageDir.path,
    recordsDirectory: paths.charaDetailDir.path,
    modulesDirectory: paths.modulesDir.path,
    executableDirectory: paths.executableDir.path,
  );
  Directory get _home => Directory(_layout.correctionDirectory);
  String _capture(String key) {
    final [shelf, id] = key.split('/');
    return _layout.capturePath(shelf, id);
  }

  File get _journal => File(_layout.queuePath);
  KrRawPreviewCapture? rawPreview(RecordSource source, CharaDetailRecord record, String directory) {
    final key = '${source.name}/${record.id}';
    if (_closed || !identical(_rows[key], record) || !p.equals(_capture(key), directory)) return null;
    final entry = _entries[key];
    if (entry == null || !entry.knownKr) return null;
    return KrRawPreviewCapture(
      numeric: entry.numeric.projection?.raw,
      campaign: entry.projection?.raw,
      numericStatus: entry.numeric.status,
      campaignStatus: entry.status,
      green: entry.greenSkill.projection?.raw,
      greenStatus: entry.greenSkill.status,
      greenVerified: entry.greenSkill.projection != null,
    );
  }

  KrCorrectionRuntimes get _runtimes => KrCorrectionRuntimes(_layout, _config);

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
          restorePaused: _jobs.any((key) => _isRestore(key) && !_mayRun(key)),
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
        final saved = KrCorrectionJournal.parse(await _journal.readAsString());
        _config = saved.config;
        _known = saved.known;
        _cancelled = saved.cancelled;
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
      jsonEncode(
        KrCorrectionJournal(config: config ?? _config, known: known ?? _known, cancelled: cancelled ?? _cancelled),
      ),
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
    return row != null && krRecordIsConfirmed(_known, row.id, row.metadata.capturedDate);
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
    _nextReader.remove(key);
    _explicit.remove(key);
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
      final previous = _entries[key];
      final campaignReady = previous?.projection != null;
      _set(
        key,
        campaignReady ? previous!.status : 'cancelled',
        eligible: true,
        projection: previous?.projection,
        numeric: previous?.numeric.projection != null
            ? previous!.numeric
            : const NumericQueueResult('cancelled', eligible: true),
        greenSkill: previous?.greenSkill.projection != null
            ? previous!.greenSkill
            : const GreenSkillQueueResult('cancelled', eligible: true),
      );
      return;
    }
    _set(key, 'queued', numeric: const NumericQueueResult('queued'), greenSkill: const GreenSkillQueueResult('queued'));
    _jobs.add(key);
  }

  Future<void> admit(String id, String date, KrCaptureSession? session) async {
    await _loaded.future;
    await _serial(() async {
      final key = '$activeShelf/$id';
      final row = _rows[key];
      if (row == null || row.metadata.capturedDate != date || row.isInheritanceOnly) return;
      await _save(known: {..._known, id: date}, cancelled: {..._cancelled}..remove(id));
      if (session != null && identical(session, captureSession())) _sessionAdmissions[id] = date;
      if (_entries[key]?.projection == null && _running != key && !_jobs.contains(key)) _scheduleKnown(key);
      _syncWatches();
    });
    _kick();
  }

  CampaignRuntime _runtime() => runtimeFactory(_runtimes.campaign());
  NumericRuntime _numericRuntime() => numericFactory(_runtimes.numeric());
  GreenSkillRuntime _greenSkillRuntime() => greenSkillFactory(_runtimes.greenSkills());

  Future<void> configure(Map<String, String> input) async {
    await _loaded.future;
    await _serial(() async {
      await _save(config: {for (final k in krCorrectionSettingKeys) k: (input[k] ?? '').trim()});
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
        _explicit.add(key);
        _nextReader.remove(key);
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
      final waiting = _jobs.where((key) => key != _running).toList();
      _jobs.removeAll(waiting);
      try {
        await _save(
          cancelled: {
            ..._cancelled,
            for (final key in waiting)
              if (_rows[key] case final row?) row.id,
          },
        );
      } catch (_) {
        _jobs.addAll(waiting.where(_rows.containsKey));
        rethrow;
      }
      for (final key in waiting) {
        _nextReader.remove(key);
        _explicit.remove(key);
        _force.remove(key);
        _forceNumeric.remove(key);
        _forceGreenSkill.remove(key);
        _scheduleKnown(key);
      }
    });
    _kick();
  }

  bool _isRestore(String key) {
    final row = _rows[key]!;
    return !_explicit.contains(key) && _sessionAdmissions[row.id] != row.metadata.capturedDate;
  }

  bool _mayRun(String key) => switch (capturePriority()) {
    KrCapturePriority.idle => true,
    KrCapturePriority.waiting || KrCapturePriority.dispatching => false,
    KrCapturePriority.capturing => !_isRestore(key),
  };

  void capturePriorityChanged(KrCapturePriority? before, KrCapturePriority after) {
    if (before == KrCapturePriority.capturing && after != KrCapturePriority.capturing) {
      _sessionAdmissions.clear();
    }
    scheduleMicrotask(() {
      if (_closed) return;
      _emit();
      _kick();
    });
  }

  void _kick() {
    if (_closed || _working || !_jobs.any(_mayRun)) return;
    _working = true;
    unawaited(_drain());
  }

  Future<void> _drain() async {
    try {
      while (!_closed) {
        final key = _jobs.where(_mayRun).firstOrNull;
        if (key == null) break;
        _running = key;
        final epoch = _epochs[key];
        final row = _rows[key]!;
        final stage = _nextReader[key] ?? _ReaderStage.campaign;
        final kind = _isRestore(key) ? LongReadKind.startupRestore : LongReadKind.campaign;
        final advanced = switch (stage) {
          _ReaderStage.campaign => await _processCampaign(key, row, epoch, _force.contains(key), kind),
          _ReaderStage.numeric => await _processReader<NumericProjection>(
            key,
            row,
            epoch,
            _forceNumeric.contains(key),
            kind,
            _numericRuntime,
            (p) => p.complete,
            (result) => _setReader(key, numeric: result),
          ),
          _ReaderStage.greenSkill => await _processReader<GreenSkillProjection>(
            key,
            row,
            epoch,
            _forceGreenSkill.contains(key),
            kind,
            _greenSkillRuntime,
            (p) => p.complete,
            (result) => _setReader(key, greenSkill: result),
          ),
        };
        _running = null;
        if (_closed || _epochs[key] != epoch || !advanced) continue;
        if (stage == _ReaderStage.greenSkill) {
          _jobs.remove(key);
          _nextReader.remove(key);
          _explicit.remove(key);
          _force.remove(key);
          _forceNumeric.remove(key);
          _forceGreenSkill.remove(key);
        } else {
          _nextReader[key] = _ReaderStage.values[stage.index + 1];
        }
      }
    } finally {
      _running = null;
      _working = false;
      _emit();
    }
  }

  Future<bool> _processCampaign(String key, CharaDetailRecord row, int? epoch, bool force, LongReadKind kind) async {
    var deferred = false;
    _set(key, force ? 'preparing' : 'checking');
    _emit();
    try {
      final run = _runtime();
      final projection = await registry.holdWhenFree(
        kind: kind,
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
          if (!_mayRun(key)) {
            deferred = true;
            return null;
          }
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
    if (deferred && !_closed && _epochs[key] == epoch) _set(key, 'queued');
    return !deferred;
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

  Future<bool> _processReader<T>(
    String key,
    CharaDetailRecord row,
    int? epoch,
    bool force,
    LongReadKind kind,
    SkillImageRuntime<T> Function() prepare,
    bool Function(T) complete,
    void Function(ReaderQueueResult<T>) update,
  ) async {
    var deferred = false;
    update(ReaderQueueResult<T>(force ? 'preparing' : 'checking'));
    _emit();
    try {
      final run = prepare();
      final projection = await registry.holdWhenFree<T?>(
        kind: kind,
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
          if (!_mayRun(key)) {
            deferred = true;
            return null;
          }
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
    if (deferred && !_closed && _epochs[key] == epoch) update(ReaderQueueResult<T>('queued'));
    return !deferred;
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
    for (final name in ['kr_campaign.py', 'fields.py', 'races.py', 'strategy.py', 'scenario_aliases.v1.json']) {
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
