import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '/src/chara_detail/campaign_projection.dart';
import '/src/core/fs/record_id_safety.dart';
import '/src/core/kr_factor_workflow.dart';

const _captureFiles = ['record.json', 'prediction.json', 'campaign.json', 'campaign.png'];
const _moduleFiles = ['version_info.json', 'race_title_info.json', 'labels.json'];
const _equal = DeepCollectionEquality();

/// The receipt (written last by the reader) is the only source of projected
/// values. A failed retry cannot overwrite a previous attempt's output.
class CampaignRuntime {
  const CampaignRuntime({
    required this.python,
    required this.reader,
    required this.master,
    required this.masterSha256,
    required this.model,
    required this.module,
    required this.config,
    required this.cacheDirectory,
    this.transport,
  });

  final String python;
  final String reader;
  final String master;
  final String masterSha256;
  final String model;
  final String module;
  final String config;
  final String cacheDirectory;
  final KrCommandTransport? transport;

  Map<String, String> _inputs(String directory) => {
    for (final file in _captureFiles) file: p.join(directory, file),
    for (final file in _moduleFiles) file: p.join(module, file),
    'config': config,
    'model': model,
    'master': master,
    'scenario_aliases': p.join(p.dirname(reader), 'scenario_aliases.v1.json'),
  };

  Map<String, String> get _readerFiles => {
    'reader': reader,
    'fields': p.join(p.dirname(reader), 'fields.py'),
    'races': p.join(p.dirname(reader), 'races.py'),
    'factor_reader': p.join(p.dirname(p.dirname(reader)), 'kr_factor_ocr', 'kr_factor_ocr.py'),
  };

  /// Inventory requires only the file presence and small native/module headers.
  /// The producer checks prediction correspondence and stitched image geometry.
  Future<void> checkEligible(String id, String captureDirectory) async {
    if (!isSafeRecordId(id)) throw FormatException('잘못된 기록 ID');
    if (python.trim().isEmpty ||
        reader.trim().isEmpty ||
        master.trim().isEmpty ||
        model.trim().isEmpty ||
        config.trim().isEmpty ||
        module.trim().isEmpty) {
      throw const FormatException('한국어 캠페인 판독기의 Python, 모델, 원본 마스터, 모듈 및 설정 경로를 확인하세요.');
    }
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(masterSha256)) {
      throw const FormatException('한국 원본 마스터의 SHA-256을 입력하세요.');
    }
    final paths = {..._inputs(captureDirectory), ..._readerFiles};
    for (final entry in paths.entries) {
      if (!await File(entry.value).exists()) {
        throw FileSystemException('필수 파일 없음 (${entry.key})', entry.value);
      }
    }
    final record = await _object(paths['record.json']!);
    final version = await _object(paths['version_info.json']!);
    final metadata = record['metadata'];
    if (metadata is! Map ||
        metadata['record_id'] is! Map ||
        metadata['record_id']['self'] != id ||
        const {'InheritanceOnly', 'FriendInheritance'}.contains(metadata['record_type'])) {
      throw const FormatException('이 기록은 선택한 ID의 전체 캡처가 아닙니다.');
    }
    for (final key in ['region', 'recognizer_version']) {
      if (metadata[key] is! String || metadata[key] != version[key]) {
        throw const FormatException('캡처와 모듈 버전이 일치하지 않습니다.');
      }
    }
  }

  File _pointer(String id) => File(p.join(cacheDirectory, '${sha256.convert(utf8.encode(id))}.json'));

  Future<CampaignProjection?> cached(String id, String captureDirectory) async {
    final pointer = _pointer(id);
    if (!await pointer.exists()) return null;
    await checkEligible(id, captureDirectory);
    return _cached(pointer, id, captureDirectory, await _binding(captureDirectory));
  }

  Future<CampaignProjection?> _cached(File pointer, String id, String directory, Map<String, String> binding) async {
    if (!await pointer.exists()) return null;
    try {
      final receipt = await _object(pointer.path);
      if (receipt['version'] != 1 || receipt['id'] != id || !_equal.equals(receipt['binding'], binding)) return null;
      final attempt = receipt['attempt'];
      if (attempt is! String || !RegExp(r'^attempt-[a-zA-Z0-9]+$').hasMatch(attempt)) return null;
      final target = p.join(cacheDirectory, attempt, 'output');
      final code = receipt['exit'];
      if (code != 0 && code != 2) return null;
      final parsed = await _readOutput(directory, target, code as int, binding);
      if (parsed.reportDigest != receipt['report_sha256']) return null;
      return parsed.projection;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<Map<String, String>> _binding(String directory) {
    final files = {..._inputs(directory), ..._readerFiles};
    final pin = masterSha256.toLowerCase();
    // Hash on a worker isolate: a raw master can occupy hundreds of megabytes.
    return Isolate.run(() async {
      final binding = <String, String>{};
      for (final entry in files.entries) {
        binding[entry.key] = (await sha256.bind(File(entry.value).openRead()).first).toString();
      }
      if (binding['master'] != pin) throw const FormatException('원본 한국 마스터의 SHA-256이 일치하지 않습니다.');
      return binding;
    });
  }

  Future<CampaignProjection> process(String id, String captureDirectory, {bool force = false}) async {
    await checkEligible(id, captureDirectory);
    final cache = Directory(cacheDirectory);
    final cachePath = await _resolvedDirectory(cache);
    for (final path in [captureDirectory, module]) {
      final protected = await Directory(path).resolveSymbolicLinks();
      if (p.equals(cachePath, protected) || p.isWithin(protected, cachePath)) {
        throw const FormatException('캠페인 결과 경로는 캡처·모듈 폴더 밖에 있어야 합니다.');
      }
    }
    final before = await _binding(captureDirectory);
    final pointer = _pointer(id);
    final existing = force ? null : await _cached(pointer, id, captureDirectory, before);
    if (existing != null) return existing;

    await cache.create(recursive: true);
    final attempt = await cache.createTemp('attempt-');
    final output = p.join(attempt.path, 'output');
    final result = await (transport ?? LocalKrCommandTransport()).execute(python, [
      '-B',
      '-X',
      'utf8',
      reader,
      '--capture',
      captureDirectory,
      '--module',
      module,
      '--config',
      config,
      '--master',
      master,
      '--master-sha256',
      masterSha256,
      '--model',
      model,
      '--output',
      output,
    ]);
    if (result.exitCode != 0 && result.exitCode != 2) {
      throw ProcessException(python, [reader], result.stderr.trim(), result.exitCode);
    }
    final parsed = await _readOutput(captureDirectory, output, result.exitCode, before);
    if (!_equal.equals(before, await _binding(captureDirectory))) {
      throw const FormatException('판독 중 입력 파일이 변경되었습니다. 다시 실행하세요.');
    }
    final staged = File(p.join(attempt.path, 'receipt.json'));
    await staged.writeAsString(
      jsonEncode({
        'version': 1,
        'id': id,
        'attempt': p.basename(attempt.path),
        'exit': result.exitCode,
        'binding': before,
        'report_sha256': parsed.reportDigest,
      }),
      flush: true,
    );
    await staged.rename(pointer.path);
    return parsed.projection;
  }

  Future<({CampaignProjection projection, String reportDigest})> _readOutput(
    String capture,
    String output,
    int code,
    Map<String, String> binding,
  ) async {
    final file = File(p.join(output, 'campaign-review.json'));
    final bytes = await file.readAsBytes();
    final report = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final paths = _inputs(capture);
    final inputs = {for (final key in paths.keys) key: binding[key]};
    if (report['schema_version'] != 1 ||
        report['complete'] != (code == 0) ||
        !_equal.equals(report['inputs_sha256'], inputs)) {
      throw const FormatException('캠페인 결과의 버전, 완료 상태 또는 입력 해시가 일치하지 않습니다.');
    }
    // Decode exactly the bytes that were bound, even if an external module
    // replacement races the initial fingerprint pass during cache reuse.
    Future<dynamic> boundJson(String key) async {
      final data = await File(paths[key]!).readAsBytes();
      if (sha256.convert(data).toString() != binding[key]) throw FormatException('입력 변경: $key');
      return jsonDecode(utf8.decode(data));
    }

    final native = await boundJson('record.json') as Map<String, dynamic>;
    final nativeRaces = (native['races'] as List).cast<Map<String, dynamic>>();
    final titles = (await boundJson('race_title_info.json') as List).cast<Map<String, dynamic>>();
    final aliases = await boundJson('scenario_aliases') as Map<String, dynamic>;
    final labels = await boundJson('labels.json') as Map<String, dynamic>;
    final projection = CampaignProjection.fromReport(
      report,
      nativePlacings: [for (final race in nativeRaces) race['position'] as int],
      titleGids: {for (final title in titles) title['sid'] as int: title['gid'] as int},
      g1Sids: {
        for (final title in titles)
          if ((title['tags'] as List).contains('grade_g1')) title['sid'] as int,
      },
      scenarioLabels: (labels['scenario.name'] as List).cast<String>(),
      scenarioAliases: aliases,
    );
    final derivedFile = File(p.join(output, 'record-kr-campaign.json'));
    if (code == 0) {
      final data = await derivedFile.readAsBytes();
      if (sha256.convert(data).toString() != report['derived_sha256']) throw const FormatException('파생 기록 해시 불일치');
      // A complete receipt may change only these native fields and race titles.
      final fields = report['fields'] as Map;
      native['fans'] = fields['fans']['value'];
      native['scenario']['id'] = fields['scenario']['value'];
      native['trained_date'] = fields['trained_date']['value'];
      for (var i = 0; i < nativeRaces.length; i++) {
        nativeRaces[i]['title'] = report['races'][i]['title_sid'];
      }
      if (!_equal.equals(native, jsonDecode(utf8.decode(data)))) throw const FormatException('파생 기록 내용 불일치');
    } else if (report.containsKey('derived_sha256') || await derivedFile.exists()) {
      throw const FormatException('부분 판독 결과에 예기치 않은 파생 기록이 있습니다.');
    }
    return (projection: projection, reportDigest: sha256.convert(bytes).toString());
  }
}

Future<dynamic> _json(String path) async => jsonDecode(await File(path).readAsString());
Future<Map<String, dynamic>> _object(String path) async => (await _json(path)) as Map<String, dynamic>;

Future<String> _resolvedDirectory(Directory dir) async {
  if (await dir.exists()) return dir.resolveSymbolicLinks();
  final absolute = dir.absolute;
  if (p.equals(absolute.parent.path, absolute.path)) throw FileSystemException('저장 볼륨을 찾을 수 없습니다.', absolute.path);
  return p.join(await _resolvedDirectory(absolute.parent), p.basename(absolute.path));
}
