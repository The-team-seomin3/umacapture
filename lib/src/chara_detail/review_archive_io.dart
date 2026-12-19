import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '/const.dart';
import '/src/core/app_variant.dart';
import '/src/core/fs/record_id_safety.dart';
import '/src/core/kr_correction_paths.dart';

const _originals = ['record.json', 'prediction.json', 'factor.json', 'factor.png'];
const _retained = [..._originals, 'factor.jpg'];

Future<String?> _hash(String path) async {
  final type = await FileSystemEntity.type(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  final file = File(path);
  if (type != FileSystemEntityType.file || !p.equals(await file.resolveSymbolicLinks(), path)) {
    throw const FormatException('Unexpected archive input');
  }
  return (await sha256.bind(file.openRead()).single).toString();
}

Future<Map<String, String?>> retainedFactorHashes(String directory) async => {
  for (final name in _retained) name: await _hash(p.join(directory, name)),
};

// Match source_key in the supplier CLI. Package receipts also bind the other two tabs.
Future<String?> _packageKey(String directory, Map<String, String?> originals) async {
  final pins = {...originals};
  for (final name in ['campaign.json', 'campaign.png', 'skill.json', 'skill.png', 'trainee.jpg']) {
    final digest = await _hash(p.join(directory, name));
    if (digest == null) {
      if (name == 'trainee.jpg') continue;
      return null;
    }
    pins[name] = digest;
  }
  final names = pins.keys.toList()..sort();
  final pairs = names.map((name) => '"$name": "${pins[name]}"');
  return sha256.convert(utf8.encode('{${pairs.join(', ')}}\n')).toString();
}

// Called after the native move and before disposal under the existing record lock.
// Keep only digests outside the capture. Older archives cannot recreate this link.
Future<Future<void> Function()?> prepareFactorArchive(String destination) async {
  if (!isKoreanFactorApp) return null;
  final id = p.basename(destination);
  if (!isSafeRecordId(id)) return null;
  final parent = p.dirname(p.dirname(p.dirname(p.dirname(destination))));
  if (!p.equals(destination, p.join(parent, storageSegment, recordsSegment, archiveShelf, id))) return null;
  final root = await Directory(parent).resolveSymbolicLinks();
  final archive = p.join(root, storageSegment, recordsSegment, archiveShelf, id);
  if (!p.equals(await Directory(destination).resolveSymbolicLinks(), archive)) return null;
  var folder = root;
  for (final segment in [krWorkflowResultsDirName, 'reviewed-factors']) {
    folder = p.join(folder, segment);
    final dir = Directory(folder);
    if (!await dir.exists()) await dir.create();
    if (!p.equals(await dir.resolveSymbolicLinks(), folder)) throw const FormatException('Linked result folder');
  }
  final key = sha256.convert(utf8.encode(id));
  final file = File(p.join(folder, 'archive-$key.json'));
  // A reused ID must not inherit a previous archive's proof on interruption.
  if (await FileSystemEntity.type(file.path, followLinks: false) == FileSystemEntityType.file) {
    await file.rename('${file.path}.${DateTime.now().microsecondsSinceEpoch}.previous');
  }
  final source = {for (final name in _originals) name: await _hash(p.join(archive, name))};
  if (source.containsValue(null)) return null;
  final package = await _packageKey(archive, source);
  return () async {
    final retained = await retainedFactorHashes(archive);
    if (retained['record.json'] != source['record.json'] || retained['prediction.json'] != null) return;
    final bytes = jsonEncode({
      'version': 1,
      'record_id': id,
      'source_sha256': source,
      'retained_sha256': retained,
      'package_source_sha256': package,
    });
    await file.create(exclusive: true);
    await file.writeAsString(bytes, flush: true);
  };
}
