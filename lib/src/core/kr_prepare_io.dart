import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '/src/core/fs/record_id_safety.dart';
import '/src/core/kr_command_transport.dart';
import '/src/core/kr_correction_paths.dart';
import '/src/core/kr_correction_runtimes_io.dart';
import '/src/core/kr_prepare_guard_io.dart';
import '/src/core/kr_prepare_target_io.dart';
import '/src/core/kr_receipt_inspection.dart';

typedef KrPrepareTargetVerifier =
    Future<KrPrepareTarget> Function(String packagePath, String dataRootPath, {required String executablePath});
typedef KrPrepareGuard = Future<int> Function(Future<int> Function() run, {required bool apply});

const krPrepareUsage = '''
umacapture_kr_prepare preflight --package <kr-package> --data-root <kr-data-root> [--json]
umacapture_kr_prepare apply     --package <kr-package> --data-root <kr-data-root> --expect-plan <digest> [--json]
''';

/// Stops the current transport and prevents any subsequent reader from starting.
class KrPrepareCancellation {
  bool _requested = false;
  KrCommandTransport? _transport;

  bool get requested => _requested;

  Future<void> cancel() async {
    _requested = true;
    await _transport?.cancel();
  }
}

class _PrepareTransport implements KrCommandTransport {
  _PrepareTransport(this.delegate, this.cancellation);

  final KrCommandTransport delegate;
  final KrPrepareCancellation cancellation;
  int launches = 0;

  @override
  Future<void> cancel() => delegate.cancel();

  @override
  Future<KrProcessOutput> execute(String executable, List<String> arguments) {
    if (cancellation.requested) throw StateError('Preparation interrupted.');
    launches++;
    return delegate.execute(executable, arguments);
  }
}

typedef _Options = ({bool apply, bool json, String package, String dataRoot, String? plan});
typedef _Record = ({String id, String shelf, String path, String? date, String? blocked, bool campaignOnly});

_Options _parse(List<String> args) {
  if (args.isEmpty || !const {'preflight', 'apply'}.contains(args.first)) {
    throw const FormatException('Specify preflight or apply.');
  }
  const pathOptions = {'--package', '--data-root', '--expect-plan'};
  final values = <String, String>{};
  var json = false;
  for (var index = 1; index < args.length; index++) {
    final key = args[index];
    if (key == '--json' && !json) {
      json = true;
      continue;
    }
    if (!pathOptions.contains(key) || values.containsKey(key) || index + 1 == args.length) {
      throw FormatException('Unknown, duplicate, or missing argument: $key');
    }
    final value = args[++index];
    if (value.isEmpty || value.startsWith('--')) throw FormatException('Value required for $key');
    values[key] = value;
  }
  final apply = args.first == 'apply';
  final plan = values['--expect-plan'];
  if ((apply && (plan == null || !RegExp(r'^[a-f0-9]{64}$').hasMatch(plan))) || (!apply && plan != null)) {
    throw const FormatException('Apply requires a lowercase SHA-256 from preflight.');
  }
  final package = values['--package'];
  final dataRoot = values['--data-root'];
  if (package == null || dataRoot == null) throw const FormatException('Both target paths are required.');
  return (apply: apply, json: json, package: package, dataRoot: dataRoot, plan: plan);
}

class _Pair {
  const _Pair(this.record, this.reader, this.inspection);

  final _Record record;
  final KrCorrectionReader reader;
  final KrReceiptInspection<Object?> inspection;

  bool get needsProcessing => switch (inspection.status) {
    KrReceiptStatus.missing || KrReceiptStatus.stale || KrReceiptStatus.invalid => true,
    KrReceiptStatus.reusable => inspection.update != null,
    KrReceiptStatus.blocked => false,
  };

  Map<String, Object?> toJson() => {
    'shelf': record.shelf,
    'record_id': record.id,
    'reader': reader.label,
    'status': inspection.status.name,
    'complete': ?inspection.complete,
    if (inspection.changedKeys.isNotEmpty) 'changed_keys': inspection.changedKeys.toList()..sort(),
    'reason': ?inspection.reason,
    'pointer_sha256': ?inspection.pointerDigest,
    if (inspection.update case final update?) 'action': update.action.planLabel,
    if (inspection.binding.isNotEmpty) 'binding': SplayTreeMap.of(inspection.binding),
  };
}

class _Plan {
  _Plan(this.target, this.journal, this.journalHash, this.pairs);

  final KrPrepareTarget target;
  final KrCorrectionJournal journal;
  final String? journalHash;
  final List<_Pair> pairs;

  Map<String, String> get identity => {
    'package': target.packageDirectory,
    'data_root': target.dataRoot,
    'manifest_sha256': target.manifestSha256,
    'executable_sha256': target.executableSha256,
    'source_head': target.sourceHead,
    'version': target.version,
  };

  String get digest => sha256
      .convert(
        utf8.encode(
          jsonEncode({
            'schema_version': 1,
            'target': identity,
            'queue_sha256': journalHash,
            'pairs': pairs.map((pair) => pair.toJson()).toList(),
          }),
        ),
      )
      .toString();

  bool get hasBlocked => pairs.any((pair) => pair.inspection.status == KrReceiptStatus.blocked);

  Map<String, Map<String, int>> get counts {
    final result = {
      for (final reader in KrCorrectionReader.values)
        reader.label: {
          'reusable_complete': 0,
          'reusable_partial': 0,
          'missing': 0,
          'stale': 0,
          'invalid': 0,
          'blocked': 0,
          for (final action in KrReceiptAction.values) action.planLabel: 0,
        },
    };
    for (final pair in pairs) {
      final verdict = pair.inspection;
      final status =
          verdict.update?.action.planLabel ??
          (verdict.status == KrReceiptStatus.reusable
              ? (verdict.complete! ? 'reusable_complete' : 'reusable_partial')
              : verdict.status.name);
      result[pair.reader.label]!.update(status, (count) => count + 1);
    }
    return result;
  }

  Map<String, Object?> toJson() => {
    'schema_version': 1,
    'target': identity,
    'queue_sha256': journalHash,
    'queue_config': journal.config,
    'plan_digest': digest,
    'counts': counts,
    'pairs': pairs.map((pair) => pair.toJson()).toList(),
  };
}

Future<List<int>?> _journalBytes(String path) async {
  final type = await FileSystemEntity.type(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  if (!await _isLocalFile(path)) throw const FormatException('The correction journal must be a local file.');
  return File(path).readAsBytes();
}

String? _digestBytes(List<int>? bytes) => bytes == null ? null : sha256.convert(bytes).toString();

Future<bool> _isLocalDirectory(String path) async =>
    await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.directory &&
    p.equals(await Directory(path).resolveSymbolicLinks(), path);

Future<bool> _isLocalFile(String path) async =>
    await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.file &&
    p.equals(await File(path).resolveSymbolicLinks(), path);

Future<_Record> _readRecord(String shelf, FileSystemEntity entry, KrCorrectionJournal journal) async {
  final id = p.basename(entry.path);
  String? date;
  String? blocked;
  var campaignOnly = false;
  if (entry is! Directory || !isSafeRecordId(id)) {
    blocked = 'Unsafe record directory or link.';
  } else {
    try {
      if (!await _isLocalDirectory(entry.path)) {
        throw const FormatException('Unsafe record directory or link.');
      }
      final file = File(p.join(entry.path, 'record.json'));
      if (!await _isLocalFile(file.path)) {
        throw const FormatException('record.json is missing or is a link.');
      }
      final decoded = jsonDecode(await file.readAsString());
      final metadata = decoded is Map ? decoded['metadata'] : null;
      final recordId = metadata is Map ? metadata['record_id'] : null;
      final capturedDate = metadata is Map ? metadata['captured_date'] : null;
      if (recordId is! Map || recordId['self'] != id || capturedDate is! String) {
        throw const FormatException('Record identity or capture date is unavailable.');
      }
      date = capturedDate;
      campaignOnly = (metadata as Map)['record_type'] == 'InheritanceOnly';
      if (metadata['record_type'] == 'FriendInheritance') {
        blocked = 'Inheritance-only capture.';
      } else if (!krRecordIsConfirmed(journal.known, id, capturedDate)) {
        blocked = 'KR origin is unconfirmed for this capture.';
      } else if (journal.cancelled.contains(id)) {
        blocked = 'Cancelled in the app.';
      }
    } on FormatException catch (error) {
      blocked = error.message;
    } on FileSystemException catch (error) {
      blocked = error.message;
    }
  }
  return (id: id, shelf: shelf, path: entry.path, date: date, blocked: blocked, campaignOnly: campaignOnly);
}

Future<List<_Record>> _records(KrCorrectionPaths paths, KrCorrectionJournal journal) async {
  final records = <_Record>[];
  for (final shelf in [activeShelf, archiveShelf]) {
    final dir = Directory(p.join(paths.recordsDirectory, shelf));
    final type = await FileSystemEntity.type(dir.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) continue;
    if (!await _isLocalDirectory(dir.path)) {
      throw FormatException('The $shelf shelf must be a local directory.');
    }
    final entries = await dir.list(followLinks: false).where((entry) => entry is Directory || entry is Link).toList();
    entries.sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
    for (final entry in entries) {
      records.add(await _readRecord(shelf, entry, journal));
    }
  }
  return records;
}

Future<void> _checkCaptureFiles(String directory, KrCorrectionReader reader) async {
  if (!await _isLocalDirectory(directory)) {
    throw const FormatException('Capture directory is missing or is a link.');
  }
  final files = [
    'record.json',
    'prediction.json',
    if (reader == KrCorrectionReader.campaign) ...['campaign.json', 'campaign.png'] else 'skill.png',
  ];
  for (final name in files) {
    final path = p.join(directory, name);
    if (!await _isLocalFile(path)) {
      throw FormatException('$name is missing or is a link.');
    }
  }
}

Future<KrReceiptInspection<Object?>> _inspect(
  _Record record,
  KrCorrectionReader reader,
  KrCorrectionRuntimes runtimes,
) async {
  try {
    await _checkCaptureFiles(record.path, reader);
    return await switch (reader) {
      KrCorrectionReader.campaign => runtimes.campaign().inspect(
        record.id,
        record.path,
        expectedCapturedDate: record.date,
      ),
      KrCorrectionReader.numeric => runtimes.numeric().inspect(
        record.id,
        record.path,
        expectedCapturedDate: record.date,
      ),
      KrCorrectionReader.greenSkills => runtimes.greenSkills().inspect(
        record.id,
        record.path,
        expectedCapturedDate: record.date,
      ),
    };
  } on Exception catch (error) {
    return KrReceiptInspection<Object?>(KrReceiptStatus.blocked, reason: error.toString());
  }
}

Future<_Plan> _plan(
  KrPrepareTarget target,
  KrCorrectionPaths paths,
  KrCommandTransport transport,
  KrPrepareCancellation cancellation,
) async {
  final bytes = await _journalBytes(paths.queuePath);
  final journal = bytes == null ? const KrCorrectionJournal() : KrCorrectionJournal.parse(utf8.decode(bytes));
  final runtimes = KrCorrectionRuntimes(paths, journal.config, transport: transport);
  final records = await _records(paths, journal);
  final counts = <String, int>{};
  for (final record in records) {
    counts.update(record.id, (count) => count + 1, ifAbsent: () => 1);
  }
  final pairs = <_Pair>[];
  for (final record in records) {
    final reason = record.blocked ?? (counts[record.id]! > 1 ? 'Duplicate record across shelves.' : null);
    for (final reader in KrCorrectionReader.values) {
      if (record.campaignOnly && reader != KrCorrectionReader.campaign) continue;
      if (cancellation.requested) throw const _Interrupted();
      final verdict = reason == null
          ? await _inspect(record, reader, runtimes)
          : KrReceiptInspection<Object?>(KrReceiptStatus.blocked, reason: reason);
      pairs.add(_Pair(record, reader, verdict));
    }
  }
  return _Plan(target, journal, _digestBytes(bytes), pairs);
}

Future<bool> _process(_Pair pair, KrCorrectionRuntimes runtimes) async {
  final (:id, :path, :date, shelf: _, blocked: _, campaignOnly: _) = pair.record;
  final binding = pair.inspection.binding;
  await _checkCaptureFiles(path, pair.reader);
  return switch (pair.reader) {
    KrCorrectionReader.campaign => (await runtimes.campaign().processPlanned(
      id,
      path,
      expectedBinding: binding,
      expectedReceipt: pair.inspection,
      expectedCapturedDate: date,
    )).complete,
    KrCorrectionReader.numeric => (await runtimes.numeric().processPlanned(
      id,
      path,
      expectedBinding: binding,
      expectedReceipt: pair.inspection,
      expectedCapturedDate: date,
    )).complete,
    KrCorrectionReader.greenSkills => (await runtimes.greenSkills().processPlanned(
      id,
      path,
      expectedBinding: binding,
      expectedReceipt: pair.inspection,
      expectedCapturedDate: date,
    )).complete,
  };
}

class _Interrupted implements Exception {
  const _Interrupted();
}

Future<int> _apply(
  _Plan plan,
  _Options options,
  KrCorrectionPaths paths,
  _PrepareTransport transport,
  KrPrepareCancellation cancellation,
  StringSink output,
) async {
  if (options.plan != plan.digest) {
    throw const FormatException('The target or work changed. Run preflight again.');
  }
  final runtimes = KrCorrectionRuntimes(paths, plan.journal.config, transport: transport);
  final results = <Map<String, Object?>>[];
  var failed = false;
  for (final pair in plan.pairs) {
    if (cancellation.requested) break;
    String status;
    String? reason;
    if (pair.needsProcessing) {
      try {
        if (_digestBytes(await _journalBytes(paths.queuePath)) != plan.journalHash) {
          throw const FormatException('The correction journal changed during apply.');
        }
        final wasLaunched = transport.launches;
        final complete = await _process(pair, runtimes);
        status =
            pair.inspection.update?.action.resultLabel ??
            (transport.launches == wasLaunched ? 'reused' : (complete ? 'new_complete' : 'new_partial'));
      } catch (error) {
        failed = true;
        status = 'failed';
        reason = error.toString();
      }
    } else if (pair.inspection.status == KrReceiptStatus.blocked) {
      status = 'blocked';
      reason = pair.inspection.reason;
    } else {
      status = 'reused';
    }
    if (options.json) {
      results.add({
        'shelf': pair.record.shelf,
        'record_id': pair.record.id,
        'reader': pair.reader.label,
        'status': status,
        'reason': ?reason,
      });
    } else {
      final detail = reason == null ? '' : ' ($reason)';
      output.writeln('${pair.record.shelf}/${pair.record.id} ${pair.reader.label} $status$detail');
    }
  }
  if (options.json) {
    output.writeln(jsonEncode({...plan.toJson(), 'results': results, 'interrupted': cancellation.requested}));
  } else if (cancellation.requested) {
    output.writeln('Interrupted. Run preflight again before resuming.');
  }
  if (failed || cancellation.requested) return 1;
  return plan.hasBlocked ? 3 : 0;
}

/// Runs the production CLI with injectable platform dependencies for portable tests.
Future<int> runKrPrepare(
  List<String> args, {
  required StringSink output,
  required StringSink errors,
  String? executablePath,
  KrPrepareTargetVerifier verifyTarget = verifyKrPrepareTarget,
  KrPrepareGuard guard = withKrPrepareGuard,
  KrCommandTransport? transport,
  KrPrepareCancellation? cancellation,
}) async {
  if (args.length == 1 && (args.single == '--help' || args.single == '-h')) {
    output.write(krPrepareUsage);
    return 0;
  }
  final stop = cancellation ?? KrPrepareCancellation();
  final readerTransport = _PrepareTransport(transport ?? LocalKrCommandTransport(), stop);
  stop._transport = readerTransport;
  try {
    final options = _parse(args);
    return await guard(() async {
      final target = await verifyTarget(
        options.package,
        options.dataRoot,
        executablePath: executablePath ?? Platform.resolvedExecutable,
      );
      final paths = KrCorrectionPaths(
        storageDirectory: target.storageDirectory,
        recordsDirectory: target.recordsDirectory,
        modulesDirectory: target.modulesDirectory,
        executableDirectory: target.packageDirectory,
      );
      final plan = await _plan(target, paths, readerTransport, stop);
      if (stop.requested) throw const _Interrupted();
      if (!options.json) {
        for (final entry in plan.identity.entries) {
          output.writeln('${entry.key} ${entry.value}');
        }
        output.writeln('Queue config ${jsonEncode(plan.journal.config)}');
        for (final entry in plan.counts.entries) {
          output.writeln('${entry.key} ${jsonEncode(entry.value)}');
        }
        output.writeln('Plan SHA-256 ${plan.digest}');
      }
      if (options.apply) return _apply(plan, options, paths, readerTransport, stop, output);
      if (options.json) output.writeln(jsonEncode(plan.toJson()));
      return plan.hasBlocked ? 3 : 0;
    }, apply: options.apply);
  } on _Interrupted {
    errors.writeln('Interrupted. Run preflight again before resuming.');
    return 1;
  } catch (error) {
    errors.writeln('Preparation refused. $error');
    return 2;
  } finally {
    stop._transport = null;
  }
}
