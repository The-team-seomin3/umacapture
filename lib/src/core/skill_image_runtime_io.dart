import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '/src/core/fs/record_id_safety.dart';
import '/src/core/fs/resolve_future_directory_io.dart';
import '/src/core/kr_command_transport.dart';
import '/src/core/kr_receipt_inspection.dart';

const _sources = ['record.json', 'prediction.json', 'skill.png'];
const _equal = DeepCollectionEquality();

abstract class SkillImageRuntime<T> {
  const SkillImageRuntime({
    required this.python,
    required this.reader,
    required this.model,
    required this.cacheDirectory,
    this.transport,
  });

  final String python;
  final String reader;
  final String model;
  final String cacheDirectory;
  final KrCommandTransport? transport;

  Map<String, String> get additionalInputs => const {};
  void checkConfiguration() {}
  void checkBinding(Map<String, String> binding) {}
  File reportFile(String output);
  List<String> readerArguments(String directory, String output);
  T parseReport(List<int> bytes, Map native, Map<String, String> binding, Object? exit);

  Map<String, String> _paths(String directory) => {
    for (final name in _sources) name: p.join(directory, name),
    ...additionalInputs,
    'model': model,
    'reader': reader,
    'shared_reader': p.join(p.dirname(p.dirname(reader)), 'kr_factor_ocr', 'kr_factor_ocr.py'),
  };

  Future<void> checkEligible(String id, String captureDirectory, {String? expectedCapturedDate}) async {
    if (!isSafeRecordId(id)) throw const FormatException('잘못된 기록 ID');
    if ([python, reader, model].any((path) => path.trim().isEmpty)) {
      throw const FormatException('한국어 판독기의 Python 및 모델 설정을 확인하세요.');
    }
    checkConfiguration();
    for (final entry in _paths(captureDirectory).entries) {
      if (!await File(entry.value).exists()) throw FileSystemException('필수 파일 없음', entry.value);
    }
    final record = await _object(p.join(captureDirectory, 'record.json'));
    _checkIdentity(record, id, expectedCapturedDate);
  }

  void _checkIdentity(Map record, String id, String? expectedCapturedDate) {
    final metadata = record['metadata'];
    if (metadata is! Map ||
        metadata['record_id'] is! Map ||
        metadata['record_id']['self'] != id ||
        (expectedCapturedDate != null && metadata['captured_date'] != expectedCapturedDate) ||
        const {'InheritanceOnly', 'FriendInheritance'}.contains(metadata['record_type'])) {
      throw const FormatException('전체 캡처의 기록 ID가 일치해야 합니다.');
    }
  }

  Future<KrReceiptInspection<T>> inspect(String id, String captureDirectory, {String? expectedCapturedDate}) async {
    try {
      await checkEligible(id, captureDirectory, expectedCapturedDate: expectedCapturedDate);
      final files = _paths(captureDirectory);
      final binding = await _hashFiles(files);
      checkBinding(binding);
      await _checkCacheLocation(captureDirectory);
      final native = await _object(files['record.json']!, expectedSha256: binding['record.json']);
      _checkIdentity(native, id, expectedCapturedDate);
      return _inspectReceipt(id, binding, native);
    } on FileSystemException catch (error) {
      return KrReceiptInspection(KrReceiptStatus.blocked, reason: error.toString());
    } on FormatException catch (error) {
      return KrReceiptInspection(KrReceiptStatus.blocked, reason: error.message);
    }
  }

  Future<void> _checkCacheLocation(String captureDirectory) async {
    final protected = await Directory(captureDirectory).resolveSymbolicLinks();
    final destination = await resolveFutureDirectory(Directory(cacheDirectory));
    if (p.equals(protected, destination) || p.isWithin(protected, destination)) {
      throw const FormatException('판독 결과 경로는 원본 캡처 폴더 밖에 있어야 합니다.');
    }
  }

  File _pointer(String id) => File(p.join(cacheDirectory, '${sha256.convert(utf8.encode(id))}.json'));

  Future<KrReceiptInspection<T>> _inspectReceipt(String id, Map<String, String> binding, Map native) =>
      inspectKrReceipt(
        pointer: _pointer(id),
        id: id,
        binding: binding,
        readReport: (output, exit) => _readOutput(output, native, binding, exit),
      );

  Future<({T projection, String reportDigest})> _readOutput(
    String output,
    Map native,
    Map<String, String> binding,
    int exit,
  ) async {
    final bytes = await reportFile(output).readAsBytes();
    return (projection: parseReport(bytes, native, binding, exit), reportDigest: sha256.convert(bytes).toString());
  }

  Future<T> process(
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

  Future<T> processPlanned(
    String id,
    String captureDirectory, {
    required Map<String, String> expectedBinding,
    String? expectedCapturedDate,
    void Function(bool running)? onReaderExecution,
  }) => _process(
    id,
    captureDirectory,
    force: false,
    expectedBinding: expectedBinding,
    expectedCapturedDate: expectedCapturedDate,
    onReaderExecution: onReaderExecution,
  );

  Future<T> _process(
    String id,
    String captureDirectory, {
    required bool force,
    String? expectedCapturedDate,
    Map<String, String>? expectedBinding,
    void Function(bool running)? onReaderExecution,
  }) async {
    await checkEligible(id, captureDirectory, expectedCapturedDate: expectedCapturedDate);
    final files = _paths(captureDirectory);
    final binding = await _hashFiles(files);
    checkBinding(binding);
    if (expectedBinding != null && !_equal.equals(expectedBinding, binding)) {
      throw const FormatException('The reader inputs no longer match the checked plan.');
    }
    await _checkCacheLocation(captureDirectory);
    final cache = Directory(cacheDirectory);
    final pointer = _pointer(id);
    final native = await _object(files['record.json']!, expectedSha256: expectedBinding?['record.json']);
    _checkIdentity(native, id, expectedCapturedDate);
    final existing = force ? null : (await _inspectReceipt(id, binding, native)).projection;
    if (existing != null) return existing;

    await cache.create(recursive: true);
    final attempt = await cache.createTemp('attempt-');
    final output = p.join(attempt.path, 'output');
    final run = await (transport ?? LocalKrCommandTransport()).executeReader(python, [
      '-B',
      '-X',
      'utf8',
      reader,
      ...readerArguments(captureDirectory, output),
    ], onReaderExecution: onReaderExecution);
    if (run.exitCode != 0 && run.exitCode != 2) {
      throw ProcessException(python, [reader], run.stderr.trim(), run.exitCode);
    }
    final parsed = await _readOutput(output, native, binding, run.exitCode);
    if (!_equal.equals(binding, await _hashFiles(files))) throw const FormatException('판독 중 입력이 변경되었습니다.');
    final staged = File(p.join(attempt.path, 'receipt.json'));
    await staged.writeAsString(
      jsonEncode({
        'id': id,
        'binding': binding,
        'attempt': p.basename(attempt.path),
        'exit': run.exitCode,
        'report_sha256': parsed.reportDigest,
      }),
      flush: true,
    );
    await staged.rename(pointer.path);
    return parsed.projection;
  }
}

Future<Map<String, String>> _hashFiles(Map<String, String> paths) => Isolate.run(
  () async => {for (final e in paths.entries) e.key: (await sha256.bind(File(e.value).openRead()).first).toString()},
);

Future<Map> _object(String path, {String? expectedSha256}) async {
  final file = File(path);
  final String json;
  if (expectedSha256 == null) {
    json = await file.readAsString();
  } else {
    final bytes = await file.readAsBytes();
    if (sha256.convert(bytes).toString() != expectedSha256) {
      throw const FormatException('The capture record changed during inspection.');
    }
    json = utf8.decode(bytes);
  }
  final value = jsonDecode(json);
  if (value is! Map) throw const FormatException('JSON 객체가 필요합니다.');
  return value;
}
