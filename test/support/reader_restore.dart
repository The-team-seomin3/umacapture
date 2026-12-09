import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A verified read must leave both the pointer and the set of OCR attempts untouched.
Future<void> expectReadOnlyRestore(Directory cache, Future<void> Function() restore) async {
  Set<String> attemptPaths() => cache.listSync().whereType<Directory>().map((dir) => dir.path).toSet();
  final attempts = attemptPaths();
  final pointer = cache.listSync().whereType<File>().single;
  final bytes = await pointer.readAsBytes();
  // Use a distinguishable mtime even on filesystems with coarse timestamps.
  await pointer.setLastModified(DateTime.utc(2020));
  final modified = await pointer.lastModified();

  await restore();

  expect(attemptPaths(), attempts);
  expect(await pointer.readAsBytes(), orderedEquals(bytes));
  expect(await pointer.lastModified(), modified);
}
