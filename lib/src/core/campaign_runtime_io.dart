import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '/src/chara_detail/campaign_projection.dart';
import '/src/core/fs/record_id_safety.dart';
import '/src/core/fs/resolve_future_directory_io.dart';
import '/src/core/kr_command_transport.dart';
import '/src/core/kr_receipt_inspection.dart';
import '/src/core/kr_record_snapshot.dart';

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
    'strategy': p.join(p.dirname(reader), 'strategy.py'),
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
        metadata['record_type'] == 'FriendInheritance') {
      throw const FormatException('선택한 기록의 ID 또는 캡처 유형을 확인하세요.');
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
    final binding = await _binding(captureDirectory);
    final record = await _snapshot(id, captureDirectory, binding, null);
    final receipt = await _inspectReceipt(id, captureDirectory, binding, record);
    return receipt.update == null ? receipt.projection : null;
  }

  /// Display-only path. Never publishes a proof, derivative or new result.
  Future<KrReceiptInspection<CampaignProjection>?> restore(String id, String captureDirectory, String date) async {
    final pointer = _pointer(id);
    if (!await pointer.exists()) return KrReceiptInspection(KrReceiptStatus.missing);
    await _checkInputs(id, captureDirectory);
    final binding = await krDisplayBinding(pointer, {..._inputs(captureDirectory), ..._readerFiles});
    if (binding == null || binding['master'] != masterSha256.toLowerCase()) return null;
    final record = await _snapshot(id, captureDirectory, binding, date);
    return _inspectReceipt(id, captureDirectory, binding, record);
  }

  Future<KrReceiptInspection<CampaignProjection>> inspect(
    String id,
    String captureDirectory, {
    String? expectedCapturedDate,
  }) async {
    try {
      await _checkInputs(id, captureDirectory);
      final binding = await _binding(captureDirectory);
      final record = await _snapshot(id, captureDirectory, binding, expectedCapturedDate);
      return _inspectReceipt(id, captureDirectory, binding, record);
    } on FileSystemException catch (error) {
      return KrReceiptInspection(KrReceiptStatus.blocked, reason: error.toString());
    } on FormatException catch (error) {
      return KrReceiptInspection(KrReceiptStatus.blocked, reason: error.message);
    } on TypeError {
      return const KrReceiptInspection(KrReceiptStatus.blocked, reason: 'An input has an invalid JSON structure.');
    }
  }

  Future<KrReceiptInspection<CampaignProjection>> _inspectReceipt(
    String id,
    String directory,
    Map<String, String> binding,
    KrRecordSnapshot record,
  ) => inspectKrReceipt(
    pointer: _pointer(id),
    id: id,
    binding: binding,
    record: record,
    receiptVersion: 1,
    readReport: (output, exit, origin) => _readOutput(directory, output, exit, origin, record),
  );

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

  Future<CampaignProjection> process(
    String id,
    String captureDirectory, {
    bool force = false,
    String? expectedCapturedDate,
    void Function(bool running)? onReaderExecution,
  }) => _process(
    id,
    captureDirectory,
    force: force,
    expectedCapturedDate: expectedCapturedDate,
    onReaderExecution: onReaderExecution,
  );

  Future<CampaignProjection> processPlanned(
    String id,
    String captureDirectory, {
    required Map<String, String> expectedBinding,
    KrReceiptInspection<Object?>? expectedReceipt,
    String? expectedCapturedDate,
    void Function(bool running)? onReaderExecution,
  }) => _process(
    id,
    captureDirectory,
    force: false,
    expectedBinding: expectedBinding,
    expectedReceipt: expectedReceipt,
    expectedCapturedDate: expectedCapturedDate,
    onReaderExecution: onReaderExecution,
  );

  Future<KrRecordSnapshot> _snapshot(
    String id,
    String captureDirectory,
    Map<String, String> binding,
    String? expectedCapturedDate,
  ) async {
    final paths = _inputs(captureDirectory);
    final record = await KrRecordSnapshot.read(paths['record.json']!, binding['record.json']!);
    final metadata = record.record['metadata'];
    if (metadata is! Map ||
        metadata['record_id'] is! Map ||
        metadata['record_id']['self'] != id ||
        (expectedCapturedDate != null && metadata['captured_date'] != expectedCapturedDate) ||
        metadata['record_type'] == 'FriendInheritance') {
      throw const FormatException('The capture identity does not match the queue journal.');
    }
    final version = await _boundJson(paths, binding, 'version_info.json');
    if (version is! Map) throw const FormatException('JSON 객체가 필요합니다.');
    for (final key in ['region', 'recognizer_version']) {
      if (metadata[key] is! String || metadata[key] != version[key]) {
        throw const FormatException('캡처와 모듈 버전이 일치하지 않습니다.');
      }
    }
    return record;
  }

  Future<void> _checkInputs(String id, String captureDirectory) async {
    await checkEligible(id, captureDirectory);
    final cachePath = await resolveFutureDirectory(Directory(cacheDirectory));
    for (final path in [captureDirectory, module]) {
      final protected = await Directory(path).resolveSymbolicLinks();
      if (p.equals(cachePath, protected) || p.isWithin(protected, cachePath)) {
        throw const FormatException('캠페인 결과 경로는 캡처·모듈 폴더 밖에 있어야 합니다.');
      }
    }
  }

  Future<CampaignProjection> _process(
    String id,
    String captureDirectory, {
    required bool force,
    String? expectedCapturedDate,
    Map<String, String>? expectedBinding,
    KrReceiptInspection<Object?>? expectedReceipt,
    void Function(bool running)? onReaderExecution,
  }) async {
    await _checkInputs(id, captureDirectory);
    final before = await _binding(captureDirectory);
    if (expectedBinding != null && !_equal.equals(expectedBinding, before)) {
      throw const FormatException('The reader inputs no longer match the checked plan.');
    }
    final record = await _snapshot(id, captureDirectory, before, expectedCapturedDate);
    final cache = Directory(cacheDirectory);
    final pointer = _pointer(id);
    if (!force) {
      final receipt = await _inspectReceipt(id, captureDirectory, before, record);
      receipt.checkPlan(expectedReceipt);
      if (receipt.projection case final existing?) {
        await receipt.update?.publish(pointer, () async {
          if (!_equal.equals(before, await _binding(captureDirectory))) {
            throw const FormatException('The capture inputs changed before publication.');
          }
        });
        return existing;
      }
    }

    await cache.create(recursive: true);
    final attempt = await cache.createTemp('attempt-');
    final output = p.join(attempt.path, 'output');
    final result = await (transport ?? LocalKrCommandTransport()).executeReader(python, [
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
    ], onReaderExecution: onReaderExecution);
    if (result.exitCode != 0 && result.exitCode != 2) {
      throw ProcessException(python, [reader], result.stderr.trim(), result.exitCode);
    }
    final parsed = await _readOutput(captureDirectory, output, result.exitCode, before, record);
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
        'model_hint': await krModelHint(model),
        'report_sha256': parsed.reportDigest,
        'record_proof': ?record.proof,
      }),
      flush: true,
    );
    await staged.rename(pointer.path);
    return parsed.projection;
  }

  Future<KrReceiptReport<CampaignProjection>> _readOutput(
    String capture,
    String output,
    int code,
    Map<String, String> origin,
    KrRecordSnapshot record,
  ) async {
    final file = File(p.join(output, 'campaign-review.json'));
    final bytes = await file.readAsBytes();
    final report = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final paths = _inputs(capture);
    final inputs = {for (final key in paths.keys) key: origin[key]};
    if (report['schema_version'] != 1 ||
        report['complete'] != (code == 0) ||
        !_equal.equals(report['inputs_sha256'], inputs)) {
      throw const FormatException('캠페인 결과의 버전, 완료 상태 또는 입력 해시가 일치하지 않습니다.');
    }
    final native = record.record;
    final inheritance = native['metadata']['record_type'] == 'InheritanceOnly';
    final nativeRaces = inheritance
        ? const <Map<String, dynamic>>[]
        : (native['races'] as List).cast<Map<String, dynamic>>();
    final titles = (await _boundJson(paths, origin, 'race_title_info.json') as List).cast<Map<String, dynamic>>();
    final aliases = await _boundJson(paths, origin, 'scenario_aliases') as Map<String, dynamic>;
    final labels = await _boundJson(paths, origin, 'labels.json') as Map<String, dynamic>;
    final projection = CampaignProjection.fromReport(
      report,
      inheritanceOnly: inheritance,
      nativePlacings: [for (final race in nativeRaces) race['position'] as int],
      titleGids: {for (final title in titles) title['sid'] as int: title['gid'] as int},
      g1Sids: {
        for (final title in titles)
          if ((title['tags'] as List).contains('grade_g1')) title['sid'] as int,
      },
      scenarioLabels: (labels['scenario.name'] as List).cast<String>(),
      scenarioAliases: aliases,
      rawImageDigest: origin['campaign.png'],
    );
    final derivedFile = File(p.join(output, 'record-kr-campaign.json'));
    List<int>? currentDerived;
    if (code == 0 && !inheritance) {
      final data = await derivedFile.readAsBytes();
      if (sha256.convert(data).toString() != report['derived_sha256']) throw const FormatException('파생 기록 해시 불일치');
      // A complete receipt may change only these native fields and race titles.
      final fields = report['fields'] as Map;
      final corrected = <String, dynamic>{
        ...native,
        'fans': fields['fans']['value'],
        'scenario': {...native['scenario'] as Map, 'id': fields['scenario']['value']},
        'trained_date': fields['trained_date']['value'],
        'races': [
          for (var i = 0; i < nativeRaces.length; i++) {...nativeRaces[i], 'title': report['races'][i]['title_sid']},
        ],
      };
      final original = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
      if (record.digest == origin['record.json']) {
        if (!_equal.equals(corrected, original)) throw const FormatException('파생 기록 내용 불일치');
      } else {
        final expected = krInheritanceEquivalenceDigest(corrected);
        if (expected == null || expected != krInheritanceEquivalenceDigest(original)) {
          throw const FormatException('파생 기록 내용 불일치');
        }
        currentDerived = utf8.encode(jsonEncode(corrected));
      }
    } else if (report.containsKey('derived_sha256') || await derivedFile.exists()) {
      throw const FormatException('예기치 않은 캠페인 파생 기록이 있습니다.');
    }
    return (projection: projection, reportDigest: sha256.convert(bytes).toString(), derived: currentDerived);
  }
}

Future<dynamic> _boundJson(Map<String, String> paths, Map<String, String> binding, String key) async {
  final bytes = await File(paths[key]!).readAsBytes();
  if (sha256.convert(bytes).toString() != binding[key]) throw FormatException('입력 변경: $key');
  return jsonDecode(utf8.decode(bytes));
}

Future<dynamic> _json(String path) async => jsonDecode(await File(path).readAsString());
Future<Map<String, dynamic>> _object(String path) async => (await _json(path)) as Map<String, dynamic>;
