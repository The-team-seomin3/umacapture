import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import 'fs/record_store_names.dart';
import 'kr_correction_paths.dart';
import 'kr_root_selection_io.dart';

const _manifestName = 'build-manifest.json';
const _appName = 'umacapture_kr.exe';
const _prepareName = 'umacapture_kr_prepare.exe';
const _requiredPackageFiles = {
  _appName,
  _prepareName,
  'data/app.so',
  'flutter_windows.dll',
  'tool/kr_campaign_ocr/kr_campaign.py',
  'tool/kr_campaign_ocr/fields.py',
  'tool/kr_campaign_ocr/races.py',
  'tool/kr_campaign_ocr/strategy.py',
  'tool/kr_campaign_ocr/scenario_aliases.v1.json',
  'tool/kr_factor_ocr/kr_factor_ocr.py',
  'tool/kr_numeric_ocr/kr_numeric.py',
  'tool/kr_green_skill_ocr/read_green_skills.py',
};
final _sha256 = RegExp(r'^[a-f0-9]{64}$');
final _revision = RegExp(r'^[a-f0-9]{40}$');

class KrPrepareTarget {
  const KrPrepareTarget({
    required this.packageDirectory,
    required this.dataRoot,
    required this.manifestSha256,
    required this.executableSha256,
    required this.sourceHead,
    required this.version,
  });

  final String packageDirectory;
  final String dataRoot;
  final String manifestSha256;
  final String executableSha256;
  final String sourceHead;
  final String version;

  String get storageDirectory => KrCorrectionPaths.storageUnder(dataRoot);
  String get modulesDirectory => KrCorrectionPaths.modulesUnder(dataRoot);
  String get recordsDirectory => KrCorrectionPaths.recordsUnder(storageDirectory);
  String get queuePath => KrCorrectionPaths(
    storageDirectory: storageDirectory,
    recordsDirectory: recordsDirectory,
    modulesDirectory: modulesDirectory,
    executableDirectory: packageDirectory,
  ).queuePath;
}

String _knownFolder(String guid) {
  final id = calloc<GUID>()..ref.setGUID(guid);
  try {
    final path = SHGetKnownFolderPath(id, KF_FLAG_DEFAULT, null);
    try {
      return path.toDartString();
    } finally {
      CoTaskMemFree(path);
    }
  } finally {
    calloc.free(id);
  }
}

Future<KrPrepareTarget> verifyKrPrepareTarget(
  String packagePath,
  String dataRootPath, {
  required String executablePath,
}) {
  if (!Platform.isWindows) throw const FormatException('The preparation package must run on Windows.');
  final roaming = _knownFolder('3EB685DB-65F9-4CF6-A03A-E3EF65729F3D');
  final documents = _knownFolder('FDD39AD0-238F-46AF-ADB4-6C85480369C7');
  // The Windows package builder verifies both version-resource fields used by path_provider.
  final support = Directory(p.join(roaming, 'umasagashi', 'umacapture Korean Factor OCR'));
  return inspectKrPrepareTarget(
    packagePath,
    dataRootPath,
    executablePath: executablePath,
    supportDirectory: support,
    documentsDirectory: Directory(documents),
    environment: Platform.environment,
  );
}

Future<KrPrepareTarget> inspectKrPrepareTarget(
  String packagePath,
  String dataRootPath, {
  required String executablePath,
  required Directory supportDirectory,
  required Directory documentsDirectory,
  required Map<String, String> environment,
}) async {
  if (!p.isAbsolute(packagePath) || !p.isAbsolute(dataRootPath)) {
    throw const FormatException('Use absolute package and KR data-root paths.');
  }
  final package = await Directory(packagePath).resolveSymbolicLinks();
  final launched = await File(executablePath).resolveSymbolicLinks();
  if (!p.equals(launched, p.join(package, _prepareName))) {
    throw const FormatException('Run the prepare executable from the named KR package.');
  }
  final root = await Directory(dataRootPath).resolveSymbolicLinks();
  final selection = selectKoreanDataRoot(supportDirectory, environment);
  if (!p.isAbsolute(selection.configured) ||
      !p.equals(root, await Directory(selection.configured).resolveSymbolicLinks())) {
    throw const FormatException('The selected directory differs from the KR app’s effective data root.');
  }
  checkKoreanRootOverlap(root, supportDirectory, documentsDirectory, environment);
  if (pathsOverlap(root, package)) {
    throw const FormatException('The KR data root and the package must be separate directories.');
  }

  final manifestPath = p.join(package, _manifestName);
  await _requireLocalPath(manifestPath, FileSystemEntityType.file);
  final manifestBytes = await File(manifestPath).readAsBytes();
  final manifest = jsonDecode(utf8.decode(manifestBytes));
  if (manifest is! Map ||
      manifest['variant'] != 'kr' ||
      manifest['executable'] != _appName ||
      manifest['prepare_executable'] != _prepareName ||
      manifest['version'] is! String ||
      (manifest['version'] as String).trim().isEmpty ||
      manifest['source_head'] is! String ||
      !_revision.hasMatch(manifest['source_head'] as String) ||
      manifest['files'] is! List) {
    throw const FormatException(
      'The build manifest must identify the KR app, prepare executable, version and revision.',
    );
  }
  final files = <String, String>{};
  for (final entry in manifest['files'] as List) {
    if (entry is! Map ||
        entry['path'] is! String ||
        entry['sha256'] is! String ||
        entry['bytes'] is! int ||
        (entry['bytes'] as int) < 0) {
      throw const FormatException('The package manifest contains an invalid file entry.');
    }
    final segments = (entry['path'] as String).split(RegExp(r'[/\\]'));
    if (segments.any(
      (segment) =>
          segment.isEmpty ||
          segment == '.' ||
          segment == '..' ||
          segment.contains(':') ||
          segment.endsWith('.') ||
          segment.endsWith(' '),
    )) {
      throw const FormatException('The manifest contains an invalid relative path.');
    }
    final key = segments.join('/').toLowerCase();
    final digest = (entry['sha256'] as String).toLowerCase();
    if (key == _manifestName || files.containsKey(key) || !_sha256.hasMatch(digest)) {
      throw const FormatException('The manifest contains a duplicate path or invalid digest.');
    }
    final file = File(p.joinAll([package, ...segments]));
    await _requireLocalPath(file.path, FileSystemEntityType.file);
    if (await file.length() != entry['bytes'] || (await sha256.bind(file.openRead()).first).toString() != digest) {
      throw FormatException('Package file does not match its manifest: $key');
    }
    files[key] = digest;
  }
  final absent = _requiredPackageFiles.difference(files.keys.toSet());
  if (absent.isNotEmpty) throw FormatException('Required package files absent from manifest: ${absent.join(', ')}');
  await for (final item in Directory(package).list(recursive: true, followLinks: false)) {
    if (item is Directory) {
      await _requireLocalPath(item.path, FileSystemEntityType.directory);
      continue;
    }
    final key = p.split(p.relative(item.path, from: package)).join('/').toLowerCase();
    if (item is! File || (key != _manifestName && !files.containsKey(key))) {
      throw FormatException('Unexpected linked or unlisted package entry: $key');
    }
  }

  final target = KrPrepareTarget(
    packageDirectory: package,
    dataRoot: root,
    manifestSha256: sha256.convert(manifestBytes).toString(),
    executableSha256: files[_appName]!,
    sourceHead: manifest['source_head'] as String,
    version: manifest['version'] as String,
  );
  await _checkStore(target);
  return target;
}

Future<void> _checkStore(KrPrepareTarget target) async {
  await _requireLocalPath(target.storageDirectory, FileSystemEntityType.directory);
  await _requireLocalPath(target.recordsDirectory, FileSystemEntityType.directory);
  await _requireLocalPath(target.modulesDirectory, FileSystemEntityType.directory, optional: true);
  await _requireLocalPath(File(target.queuePath).parent.path, FileSystemEntityType.directory, optional: true);
  await _requireLocalPath(target.queuePath, FileSystemEntityType.file, optional: true);
  for (final reader in KrCorrectionReader.values) {
    final result = p.join(File(target.queuePath).parent.path, reader.resultDirectory);
    await _requireLocalPath(result, FileSystemEntityType.directory, optional: true);
    if (!await Directory(result).exists()) continue;
    // Validate below the writable root as well: a reused receipt must not read through a junction.
    await for (final entry in Directory(result).list(recursive: true, followLinks: false)) {
      await _requireLocalPath(
        entry.path,
        entry is Directory ? FileSystemEntityType.directory : FileSystemEntityType.file,
      );
    }
  }
  for (final shelf in [activeShelf, archiveShelf]) {
    await _requireLocalPath(p.join(target.recordsDirectory, shelf), FileSystemEntityType.directory, optional: true);
  }
  for (final name in recordStoreJournalNames) {
    final journal = p.join(target.recordsDirectory, name);
    await _requireLocalPath(journal, FileSystemEntityType.directory, optional: true);
    if (!await Directory(journal).exists()) continue;
    await for (final entry in Directory(journal).list(followLinks: false)) {
      if (entry is Directory && p.basename(entry.path) == 'v1') {
        await _requireLocalPath(entry.path, FileSystemEntityType.directory);
        if (await entry.list(followLinks: false).isEmpty) continue;
      }
      throw const FormatException('A record-store transaction is pending. Let the app settle it before preparing.');
    }
  }
}

Future<void> _requireLocalPath(String path, FileSystemEntityType expected, {bool optional = false}) async {
  final type = await FileSystemEntity.type(path, followLinks: false);
  if (optional && type == FileSystemEntityType.notFound) return;
  final entity = expected == FileSystemEntityType.directory ? Directory(path) : File(path);
  if (type != expected || !p.equals(path, await entity.resolveSymbolicLinks())) {
    throw FormatException(
      'Expected an ordinary ${expected == FileSystemEntityType.file ? 'file' : 'directory'} at $path',
    );
  }
}
