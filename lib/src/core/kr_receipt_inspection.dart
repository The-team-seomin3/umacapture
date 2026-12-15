import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'kr_record_snapshot.dart';

/// Scheduling hint only. It never substitutes for the binding when checking,
/// running a reader, publishing or preparing a package.
Future<String> krModelHint(String model) async {
  final stat = await File(model).stat();
  if (stat.type != FileSystemEntityType.file) throw FileSystemException('모델 파일 없음', model);
  return '${sha256.convert(utf8.encode(p.normalize(model)))}:${stat.size}:${stat.modified.microsecondsSinceEpoch}';
}

/// Read small inputs and retain the previous image/model/master digests for
/// display only. The operator signals offline replacements via full inspection.
/// A saved report still has to pass the ordinary parser and digest checks.
Future<Map<String, String>?> krDisplayBinding(
  File pointer,
  Map<String, String> files, {
  void Function(List<int>)? onPrediction,
}) async {
  if (await FileSystemEntity.type(pointer.path, followLinks: false) == FileSystemEntityType.notFound) return null;
  final saved = jsonDecode(await pointer.readAsString());
  if (saved is! Map || saved['binding'] is! Map) throw const FormatException('저장 결과 연결 정보 오류');
  final origin = Map<String, String>.from(saved['binding'] as Map);
  if (origin.values.any((v) => !RegExp(r'^[0-9a-f]{64}$').hasMatch(v))) throw const FormatException('저장 결과 해시 오류');
  final binding = <String, String>{};
  for (final entry in files.entries) {
    final key = entry.key;
    if (!origin.containsKey(key)) return null;
    if (key.endsWith('.png') ||
        key == 'master' ||
        (key == 'model' && (saved['model_hint'] == null || saved['model_hint'] == await krModelHint(entry.value)))) {
      binding[key] = origin[key]!;
    } else {
      if (key == 'prediction.json' && onPrediction != null && await File(entry.value).length() <= 2 * 1024 * 1024) {
        final bytes = await File(entry.value).readAsBytes();
        binding[key] = sha256.convert(bytes).toString();
        onPrediction(bytes);
        continue;
      }
      binding[key] = (await sha256.bind(File(entry.value).openRead()).first).toString();
    }
  }
  return binding;
}

enum KrReceiptStatus { reusable, missing, stale, invalid, blocked }

enum KrReceiptAction {
  upgradeProof('proof_upgrade', 'upgraded_proof'),
  refreshDerived('derived_refresh', 'refreshed_derived');

  const KrReceiptAction(this.planLabel, this.resultLabel);
  final String planLabel;
  final String resultLabel;
}

/// The result of read-only inspection against the target runtime's inputs.
class KrReceiptInspection<T> {
  const KrReceiptInspection(
    this.status, {
    this.binding = const {},
    this.projection,
    this.complete,
    this.changedKeys = const [],
    this.reason,
    this.pointerDigest,
    this.update,
  });

  final KrReceiptStatus status;
  final Map<String, String> binding;
  final T? projection;
  final bool? complete;
  final List<String> changedKeys;
  final String? reason;
  final String? pointerDigest;
  final KrReceiptUpdate? update;

  void checkPlan(KrReceiptInspection<Object?>? expected) {
    if (expected != null &&
        (expected.status != status ||
            expected.pointerDigest != pointerDigest ||
            expected.update?.action != update?.action)) {
      throw const FormatException('The saved result no longer matches the checked plan.');
    }
  }
}

typedef KrReceiptReport<T> = ({T projection, String reportDigest, List<int>? derived});

/// A change prepared by read-only inspection, published only by a guarded caller.
class KrReceiptUpdate {
  KrReceiptUpdate._(this.action, this._saved, this._pointerDigest, this._derived);

  final KrReceiptAction action;
  final Map<String, dynamic> _saved;
  final String _pointerDigest;
  final List<int>? _derived;

  Future<void> publish(File pointer, Future<void> Function() revalidate) async {
    final stage = await pointer.parent.createTemp('publish-');
    try {
      final stagedPointer = File(p.join(stage.path, 'receipt.json'));
      final stagedDerived = File(p.join(stage.path, 'derived.json'));
      await stagedPointer.writeAsString(jsonEncode(_saved), flush: true);
      final bytes = _derived;
      if (bytes != null) await stagedDerived.writeAsBytes(bytes, flush: true);
      await revalidate();
      if (sha256.convert(await pointer.readAsBytes()).toString() != _pointerDigest) {
        throw const FormatException('The saved result changed before publication.');
      }
      // The immutable derivative must exist before the new pointer can name it.
      if (bytes != null) stagedDerived.renameSync(_derivedPath(pointer, _saved['current_derived']['sha256']));
      stagedPointer.renameSync(pointer.path);
    } finally {
      try {
        await stage.delete(recursive: true);
      } on FileSystemException {
        // A private staging directory is never a result or an OCR attempt.
      }
    }
  }
}

String _derivedPath(File pointer, String digest) => p.join(pointer.parent.path, 'derived-$digest.json');

Future<bool> _matchesDerived(File pointer, Object? saved, Map<String, String> expected) async {
  if (!const MapEquality().equals(saved is Map ? saved : null, expected)) return false;
  final digest = expected['sha256']!;
  final file = File(_derivedPath(pointer, digest));
  try {
    return await FileSystemEntity.type(file.path, followLinks: false) == FileSystemEntityType.file &&
        (await sha256.bind(file.openRead()).first).toString() == digest;
  } on FileSystemException {
    return false;
  }
}

/// Validates historical reader evidence against its original binding. A changed
/// record may use it only when the other inputs match and the saved proof agrees.
Future<KrReceiptInspection<T>> inspectKrReceipt<T>({
  required File pointer,
  required String id,
  required Map<String, String> binding,
  required KrRecordSnapshot record,
  required Future<KrReceiptReport<T>> Function(String output, int exitCode, Map<String, String> origin) readReport,
  int? receiptVersion,
}) async {
  String? pointerDigest;
  KrReceiptInspection<T> invalid(String reason) =>
      KrReceiptInspection(KrReceiptStatus.invalid, binding: binding, reason: reason, pointerDigest: pointerDigest);
  try {
    switch (await FileSystemEntity.type(pointer.path)) {
      case FileSystemEntityType.notFound:
        return KrReceiptInspection(KrReceiptStatus.missing, binding: binding);
      case FileSystemEntityType.file:
        break;
      default:
        return invalid('The result pointer is not a file.');
    }
    final data = await pointer.readAsBytes();
    final savedDigest = sha256.convert(data).toString();
    pointerDigest = savedDigest;
    final saved = jsonDecode(utf8.decode(data));
    if (saved is! Map<String, dynamic> ||
        saved['id'] != id ||
        (receiptVersion != null && saved['version'] != receiptVersion)) {
      return invalid('The result pointer has an invalid record ID or version.');
    }
    final savedBinding = saved['binding'];
    final attempt = saved['attempt'];
    final exit = saved['exit'];
    if (savedBinding is! Map<String, dynamic> ||
        savedBinding.values.any((value) => value is! String) ||
        attempt is! String ||
        !RegExp(r'^attempt-[a-zA-Z0-9]+$').hasMatch(attempt) ||
        exit is! int ||
        (exit != 0 && exit != 2)) {
      return invalid('The result pointer has an invalid binding, attempt or exit status.');
    }
    final changed = {...savedBinding.keys, ...binding.keys}.where((key) => savedBinding[key] != binding[key]).toList()
      ..sort();
    final proof = record.proof;
    final savedProof = saved['record_proof'];
    final originDigest = savedBinding['record.json'];
    final equivalent =
        changed.length == 1 &&
        changed.single == 'record.json' &&
        proof != null &&
        originDigest is String &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(originDigest) &&
        savedProof is Map<String, dynamic> &&
        const MapEquality().equals(savedProof, {...proof, 'record_sha256': originDigest});
    if (changed.isNotEmpty && !equivalent) {
      return KrReceiptInspection(
        KrReceiptStatus.stale,
        binding: binding,
        changedKeys: List.unmodifiable(changed),
        pointerDigest: pointerDigest,
      );
    }

    final parsed = await readReport(
      p.join(pointer.parent.path, attempt, 'output'),
      exit,
      savedBinding.cast<String, String>(),
    );
    if (parsed.reportDigest != saved['report_sha256']) return invalid('The report SHA-256 does not match the pointer.');
    if (saved.containsKey('current_derived') && (receiptVersion == null || exit != 0)) {
      return invalid('Only complete Campaign results may name a refreshed derivative.');
    }
    final derived = parsed.derived;
    final currentDerived = derived == null
        ? null
        : {'record_sha256': record.digest, 'sha256': sha256.convert(derived).toString()};
    final refresh = currentDerived == null
        ? saved.containsKey('current_derived')
        : !await _matchesDerived(pointer, saved['current_derived'], currentDerived);
    final upgrade =
        changed.isEmpty && proof != null && !const MapEquality().equals(savedProof is Map ? savedProof : null, proof);
    KrReceiptUpdate? update;
    if (refresh || upgrade) {
      final next = {...saved};
      if (upgrade) next['record_proof'] = proof;
      if (currentDerived == null) {
        next.remove('current_derived');
      } else {
        next['current_derived'] = currentDerived;
      }
      update = KrReceiptUpdate._(
        refresh ? KrReceiptAction.refreshDerived : KrReceiptAction.upgradeProof,
        next,
        savedDigest,
        refresh ? derived : null,
      );
    }
    return KrReceiptInspection(
      KrReceiptStatus.reusable,
      binding: binding,
      projection: parsed.projection,
      complete: exit == 0,
      pointerDigest: pointerDigest,
      update: update,
    );
  } on FileSystemException catch (error) {
    return invalid(error.message);
  } on FormatException catch (error) {
    return invalid(error.message);
  } on TypeError {
    return invalid('The saved result has an invalid structure.');
  }
}
