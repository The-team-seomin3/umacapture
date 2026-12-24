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
import '/src/core/kr_receipt_inspection.dart';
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
    this.saved = const {},
    this.inspecting = false,
    this.remaining = 0,
    this.inspectionTotal = 0,
    this.inspectionPaused = false,
    this.summary,
    this.lastFullCheck,
    this.error,
  });
  final Map<String, String> config;
  final Map<String, CampaignQueueEntry> entries;
  final bool busy;
  final Set<String> saved;
  final bool inspecting;
  final int remaining, inspectionTotal;
  final bool inspectionPaused;
  final String? summary;
  final DateTime? lastFullCheck;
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
      if (row.shelf == source.name && row.knownKr && row.numeric.status != 'notApplicable')
        row.id: row.numeric.projection ?? const NumericProjection.pending(),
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
      if (row.shelf == shelf && row.knownKr && row.greenSkill.status != 'notApplicable')
        row.id: row.greenSkill.projection ?? const GreenSkillProjection.pending(),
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
      work.shelvesReady(shelf, after.hasValue && !after.isLoading && !after.hasError);
      work.updateShelf(shelf, after.unwrapPrevious().asData?.value ?? const []);
    }

    ref.listen(charaDetailRecordStorageLoaderProvider, (a, b) => track(activeShelf, a, b), fireImmediately: true);
    ref.listen(charaDetailArchiveStorageLoaderProvider, (a, b) => track(archiveShelf, a, b), fireImmediately: true);
    ref.listen(krCapturePriorityProvider, work.capturePriorityChanged);
    ref.listen(
      longReadRegistryProvider.select((claims) => claims.values.any((claim) => claim.kind == LongReadKind.liveCapture)),
      (_, _) => scheduleMicrotask(work.captureClaimChanged),
    );
    scheduleMicrotask(work.start);
    return const CampaignQueueState();
  }

  Future<void> admit(String id, String date, KrCaptureSession? session) async => _work?.admit(id, date, session);
  Future<void> configure(Map<String, String> config) async => _work?.configure(config);
  Future<void> inventory() async => _work?.inventory();
  Future<void> enqueue(Iterable<String> keys, {required bool confirmKorean}) async =>
      _work?.enqueue(keys.toList(), confirmKorean);
  Future<void> inspect([Set<String>? selection]) async => _work?.inspect(selection);
  void cancelInspection() => _work?.cancelInspection();
  Future<void> cancelPending() async => _work?.cancelPending();
}

class _NeedsRepair implements Exception {
  _NeedsRepair([this.reason]);
  final Object? reason;
  @override
  String toString() => reason?.toString() ?? '저장 결과 확인 필요 · 해당 기록을 다시 처리하세요.';
}

String _failureStatus(Object error) => switch (error) {
  _NeedsRepair() => 'attention',
  FileSystemException() => 'missing',
  _ => 'error',
};

// Display never publishes maintenance. A proof upgrade alone means the record
// matches exactly. A derivative refresh still requires guarded publication.
bool _canDisplay(KrReceiptInspection<Object?> result) =>
    result.status == KrReceiptStatus.reusable &&
    result.projection != null &&
    (result.update == null || result.update?.action == KrReceiptAction.upgradeProof);

enum _ReaderStage { campaign, numeric, greenSkill }

List<_ReaderStage> _stages(CharaDetailRecord record) =>
    record.isInheritanceOnly ? const [_ReaderStage.campaign] : _ReaderStage.values;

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
  final _saved = <String>{};
  final _ready = <String>{};
  final _changed = <String>{};
  // Per capture and reader, independent of shelf. An absent pointer after a
  // successful result needs explicit repair. A never-finished pair can resume.
  Map<String, String> _history = {};
  DateTime? _lastFullCheck;
  bool _inspecting = false, _stop = false, _inspectionReading = false;
  int _remaining = 0, _inspectionTotal = 0, _inspectionRevision = 0;
  Completer<void>? _inspectionWake;
  String? _summary;

  void shelvesReady(String shelf, bool ready) {
    if (ready) {
      _ready.add(shelf);
    } else {
      _ready.remove(shelf);
      cancelInspection();
    }
  }

  String _pair(String key, _ReaderStage stage) =>
      '${_rows[key]!.id}/${_rows[key]!.metadata.capturedDate}/${stage.name}';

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
    final wake = _inspectionWake;
    if (wake != null && !wake.isCompleted) wake.complete();
    if (!_closed && _loaded.isCompleted) {
      publish(
        CampaignQueueState(
          config: Map.unmodifiable(_config),
          entries: Map.unmodifiable(_entries),
          saved: Set.unmodifiable(_saved),
          inspecting: _inspecting,
          remaining: _remaining,
          inspectionTotal: _inspectionTotal,
          inspectionPaused: _inspecting && !_inspectionReading,
          summary: _summary,
          lastFullCheck: _lastFullCheck,
          busy: _working || _jobs.isNotEmpty,
          restorePaused: _jobs.any((key) => _isRestore(key) && !_mayRun(key)),
          error: _error,
        ),
      );
    }
  }

  void close() {
    _closed = true;
    cancelInspection();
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
        _history = saved.history;
        _lastFullCheck = saved.lastFullCheck;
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

  Future<void> _save({
    Map<String, String>? config,
    Map<String, String>? known,
    Set<String>? cancelled,
    DateTime? fullCheck,
    bool Function()? fullCheckValid,
  }) async {
    if (!_journalReady) throw const FormatException('저장된 대기열을 먼저 복구한 후 앱을 다시 여세요.');
    await _home.create(recursive: true);
    final tmp = File('${_journal.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    await tmp.writeAsString(
      jsonEncode(
        KrCorrectionJournal(
          config: config ?? _config,
          known: known ?? _known,
          cancelled: cancelled ?? _cancelled,
          history: _history,
          lastFullCheck: fullCheck ?? _lastFullCheck,
        ),
      ),
      flush: true,
    );
    if (_closed || (fullCheck != null && (_stop || !(fullCheckValid?.call() ?? true)))) {
      await tmp.delete();
      return;
    }
    if (fullCheck != null) {
      tmp.renameSync(_journal.path);
      _lastFullCheck = fullCheck;
    } else {
      await tmp.rename(_journal.path);
    }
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
      numeric: row.isInheritanceOnly
          ? const NumericQueueResult('notApplicable')
          : numeric ?? _entries[key]?.numeric ?? const NumericQueueResult('queued'),
      greenSkill: row.isInheritanceOnly
          ? const GreenSkillQueueResult('notApplicable')
          : greenSkill ?? _entries[key]?.greenSkill ?? const GreenSkillQueueResult('queued'),
    );
  }

  void _invalidate(String key) {
    _inspectionRevision++;
    for (final stage in _ReaderStage.values) {
      _saved.remove('$key/${stage.name}');
    }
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
    if (!_isKnown(key) || row!.metadata.recordType == RecordType.friendInheritance) return;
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
      if (row == null || row.metadata.capturedDate != date || row.metadata.recordType == RecordType.friendInheritance) {
        return;
      }
      await _save(known: {..._known, id: date}, cancelled: {..._cancelled}..remove(id));
      _inspectionRevision++;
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
      cancelInspection();
      final newModel = input['model']?.trim() != _config['model'];
      final newMaster = input['master']?.trim() != _config['master'];
      await _save(config: {for (final k in krCorrectionSettingKeys) k: (input[k] ?? '').trim()});
      for (final key in _rows.keys) {
        if (_isKnown(key)) {
          for (final stage in _ReaderStage.values) {
            if (newModel || (newMaster && stage != _ReaderStage.numeric)) _changed.add('$key/${stage.name}');
          }
        }
        _invalidate(key);
        _scheduleKnown(key);
      }
      _syncWatches();
    });
    _kick();
  }

  Future<void> inventory() async {
    await _loaded.future;
    if (_inspecting) return;
    // Do not hold the state mutation queue across a whole historical library.
    for (final key in _rows.keys.toList()) {
      if (_closed || _inspecting) return;
      final row = _rows[key];
      final epoch = _epochs[key];
      if (row == null || _jobs.contains(key) || _running == key) continue;
      final previous = _entries[key];
      if (previous != null &&
          [previous.status, previous.numeric.status, previous.greenSkill.status].contains('attention')) {
        continue;
      }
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
      if (row.metadata.recordType == RecordType.friendInheritance) {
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

        if (!row.isInheritanceOnly) {
          numeric = await inspect(numeric, _numericRuntime);
          greenSkill = await inspect(greenSkill, _greenSkillRuntime);
        }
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
          !_inspecting &&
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
      if (_inspecting) return;
      final accepted = <String, CharaDetailRecord>{};
      for (final key in keys) {
        final row = _rows[key];
        if (row == null ||
            row.metadata.recordType == RecordType.friendInheritance ||
            (!_isKnown(key) && !confirmKorean)) {
          continue;
        }
        final entry = _entries[key];
        if (_running == key ||
            (entry?.status == 'current' &&
                (row.isInheritanceOnly ||
                    (entry?.numeric.status == 'current' && entry?.greenSkill.status == 'current')))) {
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
        // Repair identified problems without forcing a good partial sibling through OCR.
        if (_stages(accepted[key]!).any((stage) => _history[_pair(key, stage)] == 'check')) {
          _scheduleKnown(key);
          continue;
        }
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
    if (_closed || _inspectionReading || _working || !_jobs.any(_mayRun)) return;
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
        if (_closed || _epochs[key] != epoch || !advanced) continue;
        final result = _entries[key]!;
        final ready = switch (stage) {
          _ReaderStage.campaign => result.projection != null,
          _ReaderStage.numeric => result.numeric.projection != null,
          _ReaderStage.greenSkill => result.greenSkill.projection != null,
        };
        final pair = _pair(key, stage);
        if (ready && _history[pair] != 'ok') {
          _history[pair] = 'ok';
          await _serial(() => _save());
          if (_closed || _epochs[key] != epoch) continue;
        }
        if (stage == _stages(row).last) {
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
          return _resolve(
            key,
            _ReaderStage.campaign,
            force,
            () => run.restore(row.id, _capture(key), row.metadata.capturedDate),
            () => run.inspect(row.id, _capture(key), expectedCapturedDate: row.metadata.capturedDate),
            () => run.process(
              row.id,
              _capture(key),
              force: force,
              expectedCapturedDate: row.metadata.capturedDate,
              onReaderExecution: _readerExecution(key, epoch, (status) => _set(key, status)),
            ),
          );
        },
      );
      if (!_closed && projection != null && _epochs[key] == epoch) {
        _set(key, projection.complete ? 'current' : 'partial', eligible: !projection.complete, projection: projection);
      }
    } catch (e) {
      if (!_closed && _epochs[key] == epoch) {
        _set(key, _failureStatus(e), detail: e.toString(), eligible: true);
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
          return _resolve(
            key,
            _nextReader[key]!,
            force,
            () => run.restore(row.id, _capture(key), row.metadata.capturedDate),
            () => run.inspect(row.id, _capture(key), expectedCapturedDate: row.metadata.capturedDate),
            () => run.process(
              row.id,
              _capture(key),
              force: force,
              expectedCapturedDate: row.metadata.capturedDate,
              onReaderExecution: _readerExecution(key, epoch, (status) => update(ReaderQueueResult<T>(status))),
            ),
          );
        },
      );
      if (!_closed && projection != null && _epochs[key] == epoch) {
        final done = complete(projection);
        update(ReaderQueueResult<T>(done ? 'current' : 'partial', eligible: !done, projection: projection));
      }
    } catch (e) {
      if (!_closed && _epochs[key] == epoch) {
        update(ReaderQueueResult<T>(_failureStatus(e), detail: e.toString(), eligible: true));
      }
    }
    if (deferred && !_closed && _epochs[key] == epoch) update(ReaderQueueResult<T>('queued'));
    return !deferred;
  }

  Future<T> _resolve<T>(
    String key,
    _ReaderStage stage,
    bool force,
    Future<KrReceiptInspection<T>?> Function() restore,
    Future<KrReceiptInspection<T>> Function() check,
    Future<T> Function() process,
  ) async {
    final tag = '$key/${stage.name}';
    final pair = _pair(key, stage);
    final epoch = _epochs[key];
    _saved.remove(tag);
    final changed = _changed.remove(tag);
    if (force || _explicit.contains(key) && _history[pair] == 'check') return process();
    final full = changed || _history[pair] == 'check';
    final KrReceiptInspection<T>? result;
    try {
      result = full ? await check() : await restore();
    } catch (error) {
      // A malformed pointer can fail before the receipt parser returns a status.
      if (!full && (error is FormatException || error is TypeError || error is FileSystemException)) {
        if (!_closed && _epochs[key] == epoch) _history[pair] = 'check';
        if (error is! FileSystemException) throw _NeedsRepair(error);
      }
      rethrow;
    }
    if (_closed || _epochs[key] != epoch) throw const FormatException('대상이 변경되었습니다.');
    if (result != null && _canDisplay(result)) {
      if (!full) _saved.add(tag);
      return result.projection as T;
    }
    if (!_explicit.contains(key) &&
        (_history[pair] == 'check' ||
            result?.status == KrReceiptStatus.invalid ||
            ((result?.status == KrReceiptStatus.missing) && _history[pair] == 'ok'))) {
      _history[pair] = 'check';
      throw _NeedsRepair();
    }
    return process();
  }

  void cancelInspection() {
    if (!_inspecting) return;
    _stop = true;
    final wake = _inspectionWake;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  bool get _inspectionCanRead =>
      capturePriority() == KrCapturePriority.idle &&
      !registry.holdsKind(LongReadKind.liveCapture) &&
      !_working &&
      _jobs.isEmpty;

  void captureClaimChanged() {
    if (_inspecting) _emit();
  }

  Future<void> _waitInspectionTurn() async {
    while (!_closed && !_stop && !_inspectionCanRead) {
      _inspectionReading = false;
      _emit();
      _inspectionWake = Completer<void>();
      _kick();
      if (!_inspectionCanRead && !_stop && !_closed) await _inspectionWake!.future;
      _inspectionWake = null;
    }
    _inspectionReading = !_closed && !_stop;
  }

  Future<void> inspect(Set<String>? selection) async {
    await _loaded.future;
    await _tail;
    if (_closed || _inspecting || _working || _jobs.isNotEmpty) return;
    Set<(String, _ReaderStage)> pairs() => {
      for (final key in _rows.keys)
        if (_isKnown(key) &&
            _rows[key]!.metadata.recordType != RecordType.friendInheritance &&
            (selection == null || selection.contains(key)))
          for (final stage in _stages(_rows[key]!)) (key, stage),
    };
    final initial = pairs();
    if (_ready.length != 2 || !_journalReady || initial.isEmpty || capturePriority() != KrCapturePriority.idle) {
      _summary = '검사할 KR 기록이 없거나 아직 검사할 수 없습니다.';
      _emit();
      return;
    }
    _error = null;
    _inspecting = true;
    _inspectionReading = true;
    _stop = false;
    _inspectionTotal = _remaining = initial.length;
    _summary = null;
    _emit();
    // Completed checks are reusable only for the same row epoch. Reconcile
    // admissions, deletions and watched changes at the next reader boundary.
    final completed = <(String, _ReaderStage), (int?, bool)>{};
    try {
      while (!_closed && !_stop) {
        final wasPaused = !_inspectionReading || !_inspectionCanRead;
        await _waitInspectionTurn();
        if (_closed || _stop) break;
        final current = pairs();
        completed.removeWhere((pair, checked) => !current.contains(pair) || _epochs[pair.$1] != checked.$1);
        final remaining = current.length - completed.length;
        final progressChanged = _inspectionTotal != current.length || _remaining != remaining;
        _inspectionTotal = current.length;
        _remaining = remaining;
        if (wasPaused || progressChanged) _emit();
        if (_closed || _stop) break;
        if (!_inspectionCanRead) continue;
        final next = current.where((pair) => !completed.containsKey(pair)).firstOrNull;
        if (next == null) {
          if (current.isEmpty) {
            _summary = '검사 중단 · 검사할 기록이 없습니다.';
            break;
          }
          final revision = _inspectionRevision;
          final failures = completed.values.where((checked) => !checked.$2).length;
          final full = selection == null && failures == 0 && _ready.length == 2;
          final checkedAt = DateTime.now().toUtc();
          await _serial(
            () => _save(
              fullCheck: full ? checkedAt : null,
              fullCheckValid: () => revision == _inspectionRevision && _inspectionCanRead && _ready.length == 2,
            ),
          );
          if (_closed || _stop) break;
          if (revision != _inspectionRevision || !_inspectionCanRead) continue;
          if (_error != null) {
            _summary = '검사 중단 · 검사 기록을 저장하지 못했습니다.';
          } else if (full && _lastFullCheck != checkedAt) {
            // A transient capture edge can invalidate the guarded write and
            // return to idle before this continuation. Retry the publication.
            continue;
          } else {
            _summary = '검사 완료 · 확인 필요 $failures건';
          }
          break;
        }
        final (key, stage) = next;
        final row = _rows[key]!;
        final epoch = _epochs[key];
        final pair = _pair(key, stage);
        KrReceiptInspection<Object?> result;
        try {
          result = await registry.holdWhenFree(
            kind: LongReadKind.startupRestore,
            paths: [
              DirectoryPath(_capture(key)),
              DirectoryPath(_home.path),
              paths.modulesDir,
              paths.executableDir,
              for (final k in ['master', 'model', 'config'])
                if ((_config[k] ?? '').isNotEmpty) FilePath(_config[k]!),
            ],
            contention: LongReadContention.refuse,
            action: (_) => switch (stage) {
              _ReaderStage.campaign => _runtime().inspect(
                row.id,
                _capture(key),
                expectedCapturedDate: row.metadata.capturedDate,
              ),
              _ReaderStage.numeric => _numericRuntime().inspect(
                row.id,
                _capture(key),
                expectedCapturedDate: row.metadata.capturedDate,
              ),
              _ReaderStage.greenSkill => _greenSkillRuntime().inspect(
                row.id,
                _capture(key),
                expectedCapturedDate: row.metadata.capturedDate,
              ),
            },
          );
        } on LongReadNotStartedException catch (error) {
          if (capturePriority() != KrCapturePriority.idle || error.heldBy == LongReadKind.liveCapture) continue;
          rethrow;
        } on FormatException catch (e) {
          result = KrReceiptInspection(KrReceiptStatus.blocked, reason: e.message);
        }
        if (_closed || _stop) break;
        if (_epochs[key] != epoch || !_isKnown(key)) continue;
        final ok = _canDisplay(result);
        final status = ok ? (result.complete == true ? 'current' : 'partial') : 'attention';
        final detail = ok
            ? ''
            : switch (result.status) {
                KrReceiptStatus.missing => '저장 결과 없음',
                KrReceiptStatus.invalid => '저장 결과 손상',
                KrReceiptStatus.stale => '입력 변경',
                KrReceiptStatus.blocked => '입력 확인 필요',
                KrReceiptStatus.reusable => '저장 정보 갱신 필요',
              };
        final eligible = status != 'current';
        _saved.remove('$key/${stage.name}');
        _history[pair] = ok ? 'ok' : 'check';
        switch (stage) {
          case _ReaderStage.campaign:
            _set(
              key,
              status,
              detail: detail,
              eligible: eligible,
              projection: ok ? result.projection as CampaignProjection : null,
            );
          case _ReaderStage.numeric:
            _setReader(
              key,
              numeric: NumericQueueResult(
                status,
                detail: detail,
                eligible: eligible,
                projection: ok ? result.projection as NumericProjection : null,
              ),
            );
          case _ReaderStage.greenSkill:
            _setReader(
              key,
              greenSkill: GreenSkillQueueResult(
                status,
                detail: detail,
                eligible: eligible,
                projection: ok ? result.projection as GreenSkillProjection : null,
              ),
            );
        }
        completed[next] = (epoch, ok);
        _remaining--;
        _emit();
        // Give navigation and capture callbacks a turn between readers even
        // when an inspection completes synchronously.
        await Future<void>.delayed(Duration.zero);
      }
    } catch (_) {
      _summary = '검사 중단 · 미검사 $_remaining건 · 다시 검사하세요.';
    } finally {
      if (_stop) _summary = '검사 취소 · 미검사 $_remaining건';
      if (!_closed && (_stop || _summary?.startsWith('검사 중단') == true)) await _serial(() => _save());
      _inspectionReading = false;
      _inspecting = false;
      _emit();
      _kick();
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
            for (final stage in _ReaderStage.values) {
              final name = p.basename(dest ?? event.path);
              if (single == null &&
                      (name == p.basename(_config['model'] ?? '') ||
                          name == p.basename(_config['master'] ?? '') && stage != _ReaderStage.numeric) ||
                  (stage == _ReaderStage.campaign ? name == 'campaign.png' : name == 'skill.png')) {
                _changed.add('$key/${stage.name}');
              }
            }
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
          cancelInspection();
          _error = e.toString();
          _emit();
        },
      );
    }
  }

  Map<String, Set<String>> _watchTargets = {};
  Map<String, String> _watchedCaptures = {};
}
