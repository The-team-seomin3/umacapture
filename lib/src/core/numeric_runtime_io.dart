import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '/src/chara_detail/numeric_projection.dart';
import '/src/core/fs/record_id_safety.dart';
import '/src/core/fs/resolve_future_directory_io.dart';
import '/src/core/kr_factor_workflow.dart';

const _sources = ['record.json', 'prediction.json', 'skill.png'];
const _fields = ['evaluation_value', 'speed', 'stamina', 'power', 'guts', 'intelligence'];
const _equal = DeepCollectionEquality();

class NumericRuntime {
  const NumericRuntime({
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

  Map<String, String> _paths(String directory) => {
    for (final name in _sources) name: p.join(directory, name),
    'model': model,
    'reader': reader,
    'shared_reader': p.join(p.dirname(p.dirname(reader)), 'kr_factor_ocr', 'kr_factor_ocr.py'),
  };

  Future<void> checkEligible(String id, String captureDirectory, {String? expectedCapturedDate}) async {
    if (!isSafeRecordId(id)) throw const FormatException('잘못된 기록 ID');
    if ([python, reader, model].any((path) => path.trim().isEmpty)) {
      throw const FormatException('한국어 수치 판독기의 Python 및 모델 설정을 확인하세요.');
    }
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

  Future<NumericProjection> process(
    String id,
    String captureDirectory, {
    bool force = false,
    String? expectedCapturedDate,
  }) async {
    await checkEligible(id, captureDirectory, expectedCapturedDate: expectedCapturedDate);
    final files = _paths(captureDirectory);
    final binding = await _hashFiles(files);
    final cache = Directory(cacheDirectory);
    final protected = await Directory(captureDirectory).resolveSymbolicLinks();
    final destination = await resolveFutureDirectory(cache);
    if (p.equals(protected, destination) || p.isWithin(protected, destination)) {
      throw const FormatException('수치 결과 경로는 원본 캡처 폴더 밖에 있어야 합니다.');
    }
    final pointer = File(p.join(cache.path, '${sha256.convert(utf8.encode(id))}.json'));
    final native = await _object(files['record.json']!);
    _checkIdentity(native, id, expectedCapturedDate);
    if (!force && await pointer.exists()) {
      try {
        final saved = await _object(pointer.path);
        final attempt = saved['attempt'];
        if (_equal.equals(binding, saved['binding']) &&
            saved['id'] == id &&
            attempt is String &&
            RegExp(r'^attempt-[a-zA-Z0-9]+$').hasMatch(attempt)) {
          final bytes = await File(p.join(cache.path, attempt, 'output', 'numeric-review.json')).readAsBytes();
          if (sha256.convert(bytes).toString() == saved['report_sha256']) {
            return _parse(bytes, native, binding, saved['exit']);
          }
        }
      } on FormatException {
        // A damaged receipt is replaced only after a new successful read.
      } on FileSystemException {
        // An incomplete attempt can be reproduced from the original capture.
      }
    }
    await cache.create(recursive: true);
    final attempt = await cache.createTemp('attempt-');
    final output = p.join(attempt.path, 'output');
    final run = await (transport ?? LocalKrCommandTransport()).execute(python, [
      '-B',
      '-X',
      'utf8',
      reader,
      '--capture',
      captureDirectory,
      '--model',
      model,
      '--output',
      output,
    ]);
    if (run.exitCode != 0 && run.exitCode != 2) {
      throw ProcessException(python, [reader], run.stderr.trim(), run.exitCode);
    }
    final bytes = await File(p.join(output, 'numeric-review.json')).readAsBytes();
    final projection = _parse(bytes, native, binding, run.exitCode);
    if (!_equal.equals(binding, await _hashFiles(files))) throw const FormatException('판독 중 입력이 변경되었습니다.');
    final staged = File(p.join(attempt.path, 'receipt.json'));
    await staged.writeAsString(
      jsonEncode({
        'id': id,
        'binding': binding,
        'attempt': p.basename(attempt.path),
        'exit': run.exitCode,
        'report_sha256': sha256.convert(bytes).toString(),
      }),
      flush: true,
    );
    await staged.rename(pointer.path);
    return projection;
  }
}

Future<Map<String, String>> _hashFiles(Map<String, String> paths) => Isolate.run(
  () async => {for (final e in paths.entries) e.key: (await sha256.bind(File(e.value).openRead()).first).toString()},
);

Future<Map> _object(String path) async {
  final value = jsonDecode(await File(path).readAsString());
  if (value is! Map) throw const FormatException('JSON 객체가 필요합니다.');
  return value;
}

NumericProjection _parse(List<int> bytes, Map native, Map<String, String> binding, Object? exit) {
  final report = jsonDecode(utf8.decode(bytes));
  final hashes = {
    for (final key in [..._sources, 'model']) key: binding[key],
  };
  if (report is! Map ||
      report['schema_version'] is! int ||
      report['schema_version'] != 1 ||
      !_equal.equals(report['inputs_sha256'], hashes) ||
      report['fields'] is! Map ||
      (exit != 0 && exit != 2) ||
      report['complete'] != (exit == 0)) {
    throw const FormatException('수치 판독 보고서의 버전, 상태 또는 입력 해시가 일치하지 않습니다.');
  }
  final values = <String, int?>{};
  for (final field in _fields) {
    final row = report['fields'][field];
    final status = native['status'];
    final stored = field == 'evaluation_value'
        ? native[field]
        : status is Map
        ? status[field]
        : null;
    if (row is! Map ||
        stored is! int ||
        row['native'] is! int ||
        row['native'] != stored ||
        row['readings'] is! List ||
        !(row['readings'] as List).every((value) => value is String)) {
      throw FormatException('수치 판독 근거 불일치 ($field)');
    }
    final value = row['value'];
    if (row['status'] == 'resolved' && value is int && value >= 0) {
      values[field] = value;
    } else if (row['status'] == 'unresolved' && row.containsKey('value') && value == null) {
      values[field] = null;
    } else {
      throw FormatException('잘못된 수치 판독 상태 ($field)');
    }
  }
  final result = NumericProjection(
    score: values['evaluation_value'],
    speed: values['speed'],
    stamina: values['stamina'],
    power: values['power'],
    guts: values['guts'],
    intelligence: values['intelligence'],
  );
  if (result.complete != report['complete']) throw const FormatException('수치 판독 완료 상태 불일치');
  return result;
}
