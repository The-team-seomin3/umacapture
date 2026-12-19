import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '/const.dart';
import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/storage.dart';
import '/src/chara_detail/review_archive_io.dart';
import '/src/core/providers.dart';
import '/src/core/path_entity.dart';
import '/src/core/fs/record_id_safety.dart';
import 'reviewed_factors.dart';

String _digest(List<int> bytes) => sha256.convert(bytes).toString();

void _require(bool valid) {
  if (!valid) throw const FormatException('Incompatible factor registration');
}

Future<List<int>> _read(String path, String root) async {
  final file = File(path);
  _require(await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.file);
  _require(p.isWithin(root, path) && p.equals(await file.resolveSymbolicLinks(), path));
  return file.readAsBytes();
}

FactorSet _groups(Map groups) {
  List<Factor> read(String key) {
    return (groups[key] as List)
        .map((row) {
          final id = row['id'] as int;
          final star = row['star'] as int;
          _require(id >= 0 && star >= 1 && star <= 3);
          return Factor(id, star);
        })
        .toList(growable: false);
  }

  return FactorSet(read('self'), read('parent1'), read('parent2'));
}

final _hex = RegExp(r'^[a-f0-9]{64}$');

Future<ManagementFactors> loadReviewedFactors(
  PathInfo info,
  RecordSource shelf,
  List<CharaDetailRecord> records,
  bool Function() current,
) async {
  final root = await Directory(info.dataRoot!.path).resolveSymbolicLinks();
  final canonical = info.withDataRoot(DirectoryPath(root));
  final directory = p.join(root, krWorkflowResultsDirName, 'reviewed-factors');
  if (!await Directory(directory).exists()) return const ManagementFactors({});
  final entries = <String, FactorReview>{};
  final moduleHashes = <String, String>{};
  for (final record in records) {
    if (!current()) break;
    if (record.isFriend || !isSafeRecordId(record.id)) continue;
    final id = record.id;
    final path = p.join(directory, '${_digest(utf8.encode(id))}.json');
    try {
      if (await FileSystemEntity.type(path, followLinks: false) == FileSystemEntityType.notFound) continue;
      final bytes = await _read(path, root);
      final data = jsonDecode(utf8.decode(bytes)) as Map;
      _require(data['version'] is int && data['version'] == 1);
      _require(
        data['record_id'] == id && data['record_type'] == (record.isInheritanceOnly ? 'InheritanceOnly' : 'Standard'),
      );
      _require(data['recognizer_version'] == record.metadata.recognizerVersion);
      _require(const {'validated_export_receipt', 'handoff_package'}.contains(data['supplier_kind']));
      for (final key in ['review_sha256', 'output_sha256', 'supplier_sha256']) {
        _require(_hex.hasMatch(data[key] as String));
      }
      for (final file in ['factor_info.json', 'version_info.json']) {
        final digest = moduleHashes[file] ??= _digest(await _read(canonical.modulesDir.filePath(file).path, root));
        _require(data['module_sha256'][file] == digest);
      }
      final capture = recordDirOf(canonical, shelf, record);
      final proofPath = p.join(directory, 'archive-${p.basename(path)}');
      final disposed =
          shelf == RecordSource.archive &&
          await FileSystemEntity.type(proofPath, followLinks: false) != FileSystemEntityType.notFound;
      if (disposed) {
        final proof = jsonDecode(utf8.decode(await _read(proofPath, root))) as Map;
        const equal = DeepCollectionEquality();
        _require(proof['version'] is int && proof['version'] == 1 && proof['record_id'] == id);
        final source = proof['source_sha256'] as Map;
        _require(
          source.length == 4 &&
              [
                'record.json',
                'factor.json',
                'factor.png',
                'prediction.json',
              ].every((name) => _hex.hasMatch(source[name] as String)),
        );
        _require(equal.equals(source, data['source_sha256']));
        _require(proof['retained_sha256']['prediction.json'] == null);
        _require(equal.equals(proof['retained_sha256'], await retainedFactorHashes(capture.path)));
      }
      for (final file in [
        'record.json',
        if (!disposed) ...['prediction.json', 'factor.json', 'factor.png'],
      ]) {
        if (!current()) return const ManagementFactors({});
        final input = await _read(capture.filePath(file).path, root);
        _require(data['source_sha256'][file] == _digest(input));
        if (file == 'record.json') {
          final stored = CharaDetailRecord.fromRecordJson(utf8.decode(input));
          _require(const DeepCollectionEquality().equals(stored.toMap(), record.toMap()));
        }
      }
      final factors = _groups(data['factors'] as Map);
      _require(factors.flattened.isNotEmpty);
      // Registration is an atomic replacement. Never combine revisions during an in-flight read.
      if (!const ListEquality<int>().equals(bytes, await _read(path, root))) {
        entries[id] = (factors: null, source: FactorSource.conflict);
        continue;
      }
      entries[id] = (factors: factors, source: FactorSource.reviewed);
    } on Object {
      entries[id] = (factors: null, source: FactorSource.incompatible);
    }
  }
  return ManagementFactors(entries);
}
