import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '/src/chara_detail/kr_raw_evidence.dart';
import '/src/core/fs/record_id_safety.dart';
import '/src/core/fs/resolve_future_directory_io.dart';
import '/src/core/kr_command_transport.dart';
import '/src/core/kr_receipt_inspection.dart';
import '/src/core/kr_record_snapshot.dart';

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
  bool get includeNumericGeometry => false;
  T parseReport(
    List<int> bytes,
    Map native,
    Map<String, String> binding,
    Object? exit, {
    KrNumericGeometry? numericGeometry,
  });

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

  /// Display-only path. Never publishes a proof, derivative or new result.
  Future<KrReceiptInspection<T>?> restore(String id, String captureDirectory, String date) async {
    final pointer = _pointer(id);
    if (!await pointer.exists()) return KrReceiptInspection(KrReceiptStatus.missing);
    await checkEligible(id, captureDirectory, expectedCapturedDate: date);
    await _checkCacheLocation(captureDirectory);
    final files = _paths(captureDirectory);
    KrNumericGeometry? geometry;
    final binding = await krDisplayBinding(
      pointer,
      files,
      onPrediction: includeNumericGeometry
          ? (bytes) {
              try {
                geometry = krNumericGeometry(jsonDecode(utf8.decode(bytes)));
              } on FormatException {
                // Optional geometry has the same fallback as the full input check.
              }
            }
          : null,
    );
    if (binding == null) return null;
    try {
      checkBinding(binding);
    } on FormatException {
      return null;
    }
    final record = await KrRecordSnapshot.read(files['record.json']!, binding['record.json']!);
    _checkIdentity(record.record, id, date);
    return _inspectReceipt(id, binding, record, numericGeometry: geometry);
  }

  Future<KrReceiptInspection<T>> inspect(String id, String captureDirectory, {String? expectedCapturedDate}) async {
    try {
      await checkEligible(id, captureDirectory, expectedCapturedDate: expectedCapturedDate);
      final files = _paths(captureDirectory);
      final (binding, geometry) = await _hashInputs(files, includeNumericGeometry: includeNumericGeometry);
      checkBinding(binding);
      await _checkCacheLocation(captureDirectory);
      final record = await KrRecordSnapshot.read(files['record.json']!, binding['record.json']!);
      _checkIdentity(record.record, id, expectedCapturedDate);
      return _inspectReceipt(id, binding, record, numericGeometry: geometry);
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

  Future<KrReceiptInspection<T>> _inspectReceipt(
    String id,
    Map<String, String> binding,
    KrRecordSnapshot record, {
    KrNumericGeometry? numericGeometry,
  }) => inspectKrReceipt(
    pointer: _pointer(id),
    id: id,
    binding: binding,
    record: record,
    readReport: (output, exit, origin) => _readOutput(output, record.record, origin, exit, numericGeometry),
  );

  Future<KrReceiptReport<T>> _readOutput(
    String output,
    Map native,
    Map<String, String> binding,
    int exit,
    KrNumericGeometry? numericGeometry,
  ) async {
    final bytes = await reportFile(output).readAsBytes();
    return (
      projection: parseReport(bytes, native, binding, exit, numericGeometry: numericGeometry),
      reportDigest: sha256.convert(bytes).toString(),
      derived: null,
    );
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

  Future<T> _process(
    String id,
    String captureDirectory, {
    required bool force,
    String? expectedCapturedDate,
    Map<String, String>? expectedBinding,
    KrReceiptInspection<Object?>? expectedReceipt,
    void Function(bool running)? onReaderExecution,
  }) async {
    await checkEligible(id, captureDirectory, expectedCapturedDate: expectedCapturedDate);
    final files = _paths(captureDirectory);
    final (binding, numericGeometry) = await _hashInputs(files, includeNumericGeometry: includeNumericGeometry);
    checkBinding(binding);
    if (expectedBinding != null && !_equal.equals(expectedBinding, binding)) {
      throw const FormatException('The reader inputs no longer match the checked plan.');
    }
    await _checkCacheLocation(captureDirectory);
    final cache = Directory(cacheDirectory);
    final pointer = _pointer(id);
    final record = await KrRecordSnapshot.read(files['record.json']!, binding['record.json']!);
    _checkIdentity(record.record, id, expectedCapturedDate);
    if (!force) {
      final receipt = await _inspectReceipt(id, binding, record, numericGeometry: numericGeometry);
      receipt.checkPlan(expectedReceipt);
      if (receipt.projection case final existing?) {
        await receipt.update?.publish(pointer, () async {
          if (!_equal.equals(binding, await _hashFiles(files))) {
            throw const FormatException('The capture inputs changed before publication.');
          }
        });
        return existing;
      }
    }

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
    final parsed = await _readOutput(output, record.record, binding, run.exitCode, numericGeometry);
    if (!_equal.equals(binding, await _hashFiles(files))) throw const FormatException('판독 중 입력이 변경되었습니다.');
    final staged = File(p.join(attempt.path, 'receipt.json'));
    await staged.writeAsString(
      jsonEncode({
        'id': id,
        'binding': binding,
        'attempt': p.basename(attempt.path),
        'exit': run.exitCode,
        'model_hint': await krModelHint(model),
        'report_sha256': parsed.reportDigest,
        'record_proof': ?record.proof,
      }),
      flush: true,
    );
    await staged.rename(pointer.path);
    return parsed.projection;
  }
}

Future<Map<String, String>> _hashFiles(Map<String, String> paths) async => (await _hashInputs(paths)).$1;

Future<(Map<String, String>, KrNumericGeometry?)> _hashInputs(
  Map<String, String> paths, {
  bool includeNumericGeometry = false,
}) => Isolate.run(() async {
  final hashes = <String, String>{};
  KrNumericGeometry? geometry;
  for (final entry in paths.entries) {
    var stream = File(entry.value).openRead();
    if (includeNumericGeometry && entry.key == 'prediction.json') {
      BytesBuilder? bytes = BytesBuilder(copy: false);
      stream = stream.map((chunk) {
        if (bytes != null && bytes!.length + chunk.length <= 2 * 1024 * 1024) {
          bytes!.add(chunk);
        } else {
          bytes = null;
        }
        return chunk;
      });
      hashes[entry.key] = (await sha256.bind(stream).first).toString();
      if (bytes != null) {
        try {
          geometry = krNumericGeometry(jsonDecode(utf8.decode(bytes!.takeBytes())));
        } on FormatException {
          // Optional placement data does not change the admission of a receipt.
        }
      }
    } else {
      hashes[entry.key] = (await sha256.bind(stream).first).toString();
    }
  }
  return (hashes, geometry);
});

Future<Map> _object(String path) async {
  final value = jsonDecode(await File(path).readAsString());
  if (value is! Map) throw const FormatException('JSON 객체가 필요합니다.');
  return value;
}
