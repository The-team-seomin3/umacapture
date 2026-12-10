import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

enum KrReceiptStatus { reusable, missing, stale, invalid, blocked }

/// The result of read-only inspection against the target runtime's inputs.
class KrReceiptInspection<T> {
  const KrReceiptInspection(
    this.status, {
    this.binding = const {},
    this.projection,
    this.complete,
    this.changedKeys = const [],
    this.reason,
  });

  final KrReceiptStatus status;
  final Map<String, String> binding;
  final T? projection;
  final bool? complete;
  final List<String> changedKeys;
  final String? reason;
}

/// Checks the app's existing pointer and invokes the reader-specific validator
/// only when its saved input binding matches the current binding.
Future<KrReceiptInspection<T>> inspectKrReceipt<T>({
  required File pointer,
  required String id,
  required Map<String, String> binding,
  required Future<({T projection, String reportDigest})> Function(String output, int exitCode) readReport,
  int? receiptVersion,
}) async {
  KrReceiptInspection<T> invalid(String reason) =>
      KrReceiptInspection(KrReceiptStatus.invalid, binding: binding, reason: reason);
  try {
    switch (await FileSystemEntity.type(pointer.path)) {
      case FileSystemEntityType.notFound:
        return KrReceiptInspection(KrReceiptStatus.missing, binding: binding);
      case FileSystemEntityType.file:
        break;
      default:
        return invalid('The result pointer is not a file.');
    }
    final saved = jsonDecode(await pointer.readAsString());
    if (saved is! Map || saved['id'] != id || (receiptVersion != null && saved['version'] != receiptVersion)) {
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
    if (changed.isNotEmpty) {
      return KrReceiptInspection(KrReceiptStatus.stale, binding: binding, changedKeys: List.unmodifiable(changed));
    }

    final parsed = await readReport(p.join(pointer.parent.path, attempt, 'output'), exit);
    if (parsed.reportDigest != saved['report_sha256']) return invalid('The report SHA-256 does not match the pointer.');
    return KrReceiptInspection(
      KrReceiptStatus.reusable,
      binding: binding,
      projection: parsed.projection,
      complete: exit == 0,
    );
  } on FileSystemException catch (error) {
    return invalid(error.message);
  } on FormatException catch (error) {
    return invalid(error.message);
  } on TypeError {
    return invalid('The saved result has an invalid structure.');
  }
}
