import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '/const.dart';
import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/kr_raw_evidence.dart';
import '/src/core/fs/record_id_safety.dart';
import '/src/core/kr_correction_paths.dart';

const _equal = DeepCollectionEquality();
final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');

void _require(bool valid) {
  if (!valid) throw const FormatException('인자 진단과 원본이 일치하지 않습니다.');
}

String _hash(List<int> bytes) => sha256.convert(bytes).toString();
Map _json(List<int> bytes) => jsonDecode(utf8.decode(bytes)) as Map;

// Resolve only known descendants of the selected KR root. No path from a
// diagnostic, owner answer or reviewed record is used for filesystem access.
class _Location {
  _Location(this.root, String capture) : id = p.basename(capture), shelf = p.basename(p.dirname(capture)) {
    _require(p.isAbsolute(root) && isSafeRecordId(id) && const {activeShelf, archiveShelf}.contains(shelf));
    _require(p.equals(capture, p.joinAll([root, storageSegment, recordsSegment, shelf, id])));
  }
  final String root, id, shelf;
  String get key => _hash(utf8.encode('$shelf/$id'));
  String get link => p.join(root, krWorkflowRunsDirName, 'preview-$key.json');
  String work(String run) {
    _require(_uuid.hasMatch(run));
    return p.join(root, krWorkflowRunsDirName, run);
  }

  Future<void> check(String path) async {
    final canonicalRoot = await Directory(root).resolveSymbolicLinks();
    final expected = p.join(canonicalRoot, p.relative(path, from: root));
    final actual = await File(path).resolveSymbolicLinks();
    _require(p.equals(expected, actual) && p.isWithin(canonicalRoot, actual));
  }

  Future<Uint8List> read(String file) async {
    await check(file);
    return File(file).readAsBytes();
  }
}

/// Called only after the adapter validated an explicit new run. Its review
/// bindings attest the original row order, geometry and both crop hashes.
/// Persist no review decisions, absolute paths or copies of the source images.
Future<bool> bindFactorPreview(String root, String capture, String work, Map response) async {
  try {
    final loc = _Location(root, capture);
    final run = p.basename(work);
    _require(
      response['command'] == 'run' &&
          response['completed'] == false &&
          const {'needs_review', 'ok'}.contains(response['status']) &&
          p.equals(loc.work(run), work) &&
          p.equals(response['working_dir'] as String, work) &&
          p.equals(response['source_image'] as String, p.join(capture, 'factor.png')),
    );
    final bindings = response['review']['bindings'] as Map;
    final reviewBytes = await loc.read(p.join(work, 'review.json'));
    _require(
      _hash(reviewBytes) == response['review_sha256'] && _equal.equals(_json(reviewBytes)['bindings'], bindings),
    );
    final receipt = {'version': 1, 'capture': loc.key, 'run': run, 'bindings': bindings};
    await _validate(loc, capture, receipt);
    final runs = p.dirname(loc.link);
    _require(
      p.equals(
        await Directory(runs).resolveSymbolicLinks(),
        p.join(await Directory(root).resolveSymbolicLinks(), krWorkflowRunsDirName),
      ),
    );
    // A later explicit successful run supersedes the previous pointer only.
    final temp = File('${loc.link}.$run.tmp');
    await temp.create(exclusive: true);
    await temp.writeAsString(jsonEncode(receipt), flush: true);
    await temp.rename(loc.link);
    return true;
  } catch (_) {
    return false;
  }
}

Future<KrFactorLookup> readFactorPreview(String root, String capture, String source, CharaDetailRecord record) async {
  const invalid = (evidence: null, status: 'incompatible');
  try {
    final loc = _Location(root, capture);
    if (loc.id != record.id || loc.shelf != source || record.isFriend || record.isInheritanceOnly) return invalid;
    if (await FileSystemEntity.type(loc.link, followLinks: false) == FileSystemEntityType.notFound) {
      return (evidence: null, status: 'unlinked');
    }
    final bytes = await loc.read(loc.link);
    final result = await _validate(loc, capture, _json(bytes), record: record);
    if (!_equal.equals(bytes, await loc.read(loc.link))) return invalid;
    return (evidence: result, status: 'current');
  } catch (_) {
    return invalid;
  }
}

Future<KrRawEvidence> _validate(_Location loc, String capture, Map receipt, {CharaDetailRecord? record}) async {
  _require(receipt['version'] == 1 && receipt['capture'] == loc.key);
  final work = loc.work(receipt['run'] as String);
  final bindings = receipt['bindings'] as Map;
  final diagnostics = p.join(work, 'diagnostics');
  final bytes = await loc.read(p.join(diagnostics, 'diagnostic.json'));
  _require(_hash(bytes) == bindings['diagnostic_sha256']);
  final report = _json(bytes);
  _require(report['diagnostic_version'] == 2 && report['completed'] == false);
  final pins = bindings['inputs_sha256'] as Map;
  late Map original;
  for (final file in ['record.json', 'prediction.json', 'factor.json', 'factor.png']) {
    final data = await loc.read(p.join(capture, file));
    _require(_hash(data) == pins[file] && pins[file] == report['inputs_sha256'][file]);
    if (file == 'record.json') {
      original = _json(data);
      _require(
        original['metadata']['record_id']['self'] == loc.id &&
            _equal.equals(original['metadata'], report['source_metadata']),
      );
      if (record != null) {
        final stored = CharaDetailRecord.fromRecordJson(utf8.decode(data));
        _require(_equal.equals(stored.toMap(), record.toMap()));
      }
    }
  }
  final rows = report['rows'] as List;
  final identities = bindings['rows'] as List;
  _require(rows.length == identities.length);
  final fields = <KrRawField>[];
  for (final group in ['self', 'parent1', 'parent2']) {
    final factors = original['factors'][group] as List;
    _require(factors.isNotEmpty && report['groups'][group] == factors.length);
    for (final (offset, factor) in factors.indexed) {
      final index = offset + 1;
      final row = rows[fields.length] as Map;
      final identity = identities[fields.length] as Map;
      _require(
        row['group'] == group &&
            row['index'] == index &&
            identity['group'] == group &&
            identity['index'] == index &&
            row['baseline_sid'] == factor['id'] &&
            row['star'] == factor['star'],
      );
      for (final label in ['name', 'star']) {
        final rect = row['${label}_rect'];
        _require(krRawRect(rect) != null && _equal.equals(rect, identity['${label}_rect']));
        final filename = "$group-${index.toString().padLeft(3, '0')}-$label.png";
        _require(row[label == 'name' ? 'crop' : 'star_crop'] == 'crops/$filename');
        final crop = await loc.read(p.join(diagnostics, 'crops', filename));
        _require(_hash(crop) == identity['${label}_crop_sha256']);
      }
      final retry = row['retry'];
      final readings = [_reading(row, false)];
      if (retry != null && retry['status'] != 'error') readings.add(_reading(retry as Map, true));
      fields.add(
        KrRawField(
          group,
          row['raw_text'] == '' ? KrRawState.failed : KrRawState.reading,
          row: index,
          readings: List.unmodifiable(readings),
          reason: retry?['status'] == 'error' ? 'retry_failed' : null,
        ),
      );
    }
  }
  _require(fields.length == rows.length);
  return KrRawEvidence(KrRawImage.factor, pins['factor.png'] as String, List.unmodifiable(fields));
}

KrRawReading _reading(Map row, bool retry) {
  final score = row['score'] as num;
  _require(score.isFinite && score >= 0 && score <= 1);
  return KrRawReading(
    row['raw_text'] as String,
    score: score,
    role: retry ? 'retry' : null,
    rect: retry ? null : krRawRect(row['name_rect']),
  );
}
