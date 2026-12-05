import 'dart:io';

import 'package:path/path.dart' as p;

/// Resolves existing ancestors before validating a future output directory.
Future<String> resolveFutureDirectory(Directory dir) async {
  if (await dir.exists()) return dir.resolveSymbolicLinks();
  final absolute = dir.absolute;
  if (p.equals(absolute.path, absolute.parent.path)) throw FileSystemException('저장 볼륨을 찾을 수 없습니다.', dir.path);
  return p.join(await resolveFutureDirectory(absolute.parent), p.basename(absolute.path));
}
