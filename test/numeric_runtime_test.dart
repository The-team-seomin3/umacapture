import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/core/kr_command_transport.dart';
import 'package:umacapture/src/core/kr_receipt_inspection.dart';
import 'package:umacapture/src/core/numeric_runtime_io.dart';

import 'support/reader_restore.dart';

class _Reader implements KrCommandTransport {
  int calls = 0;
  bool partial = false;
  void Function()? onExecute;
  bool changeImage = false;
  bool wrongNative = false;
  bool wrongDigest = false;
  @override
  Future<void> cancel() async {}

  @override
  Future<KrProcessOutput> execute(String executable, List<String> arguments) async {
    calls++;
    onExecute?.call();
    String arg(String key) => arguments[arguments.indexOf(key) + 1];
    final capture = arg('--capture');
    final output = await Directory(arg('--output')).create();
    final inputs = {
      for (final name in ['record.json', 'prediction.json', 'skill.png']) name: p.join(capture, name),
      'model': arg('--model'),
    };
    final report = {
      'schema_version': 1,
      'complete': !partial,
      'inputs_sha256': {
        for (final e in inputs.entries) e.key: sha256.convert(await File(e.value).readAsBytes()).toString(),
        if (wrongDigest) 'model': 'invalid',
      },
      'fields': {
        for (final key in ['evaluation_value', 'speed', 'stamina', 'power', 'guts', 'intelligence'])
          key: {
            'status': partial && key == 'speed' ? 'unresolved' : 'resolved',
            'value': partial && key == 'speed' ? null : 100,
            'native': wrongNative ? 10 : 300,
            'readings': ['100', partial && key == 'speed' ? '10' : '100'],
          },
      },
    };
    await File(p.join(output.path, 'numeric-review.json')).writeAsString(jsonEncode(report));
    if (changeImage) await File(inputs['skill.png']!).writeAsString('new image');
    return (exitCode: partial ? 2 : 0, stdout: '', stderr: '');
  }
}

void main() {
  late Directory temp;
  late String capture;
  late NumericRuntime runtime;
  late _Reader reader;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('kr-numeric-');
    capture = p.join(temp.path, 'capture');
    Future<File> file(String path, String text) async {
      final f = File(p.join(temp.path, path));
      await f.parent.create(recursive: true);
      return f.writeAsString(text);
    }

    await file(
      'capture/record.json',
      jsonEncode({
        'metadata': {
          'record_id': {'self': 'test'},
          'record_type': 'Normal',
          'captured_date': '2026/12/01',
        },
        'evaluation_value': 300,
        'status': {
          for (final k in ['speed', 'stamina', 'power', 'guts', 'intelligence']) k: 300,
        },
      }),
    );
    await file(
      'capture/prediction.json',
      jsonEncode({
        'status_header': [
          for (var i = 0; i < 7; i++)
            {
              'model': i == 0
                  ? 'evaluation_value'
                  : i == 6
                  ? 'aptitude'
                  : 'status_value',
              'rect': {
                'top_left': {'x': i * 50, 'y': 5},
                'bottom_right': {'x': i * 50 + 30, 'y': 12},
              },
            },
        ],
      }),
    );
    await file('capture/skill.png', 'image');
    final script = await file('tool/kr_numeric_ocr/kr_numeric.py', 'reader');
    await file('tool/kr_factor_ocr/kr_factor_ocr.py', 'shared OCR');
    final model = await file('model', 'model');
    reader = _Reader();
    runtime = NumericRuntime(
      python: 'python',
      reader: script.path,
      model: model.path,
      cacheDirectory: p.join(temp.path, 'cache'),
      transport: reader,
    );
  });
  tearDown(() => temp.delete(recursive: true));

  test('reopens bound partial results and re-reads when shared OCR changes', () async {
    reader.partial = true;
    final first = await runtime.process('test', capture);
    expect(first.speed, isNull);
    expect(first.guts, 100);
    expect((await runtime.process('test', capture)).complete, isFalse);
    expect(reader.calls, 1);
    reader.partial = false;
    await File(p.join(temp.path, 'tool/kr_factor_ocr/kr_factor_ocr.py')).writeAsString('edited');
    expect((await runtime.process('test', capture)).complete, isTrue);
    expect(reader.calls, 2);
    expect((jsonDecode(await File(p.join(capture, 'record.json')).readAsString()))['status']['guts'], 300);
  });

  test('partial and complete numeric readback skip OCR and preserve the pointed attempt', () async {
    final events = <String>[];
    reader.onExecute = () => events.add('transport');
    void onReaderExecution(bool running) => events.add(running ? 'start' : 'finish');

    for (final partial in [true, false]) {
      reader.partial = partial;
      events.clear();
      final result = await runtime.process('test', capture, force: !partial, onReaderExecution: onReaderExecution);
      expect(result.complete, !partial);
      expect(events, ['start', 'transport', 'finish']);

      events.clear();
      await expectReadOnlyRestore(Directory(runtime.cacheDirectory), () async {
        final restored = await runtime.process('test', capture, onReaderExecution: onReaderExecution);
        expect(restored.complete, !partial);
        expect(restored.speed, partial ? null : 100);
        expect(restored.guts, 100);
        expect(restored.raw!.headerNeighbors.single.left, 300);
        final speed = restored.raw!.fields.singleWhere((field) => field.key == 'speed');
        expect(speed.readings.map((reading) => reading.text), ['100', partial ? '10' : '100']);
        expect(speed.readings.every((reading) => reading.score == null), isTrue);
      });
      expect(events, isEmpty);
    }
    expect(reader.calls, 2);
  });

  test('numeric inspection reuses a partial receipt and planned work rejects changed inputs', () async {
    const date = '2026/12/01';
    final cache = Directory(runtime.cacheDirectory);
    final missing = await runtime.inspect('test', capture, expectedCapturedDate: date);
    expect(missing.status, KrReceiptStatus.missing);
    expect(cache.existsSync(), isFalse);
    expect(reader.calls, 0);
    reader.partial = true;
    await runtime.processPlanned('test', capture, expectedBinding: missing.binding, expectedCapturedDate: date);

    await expectReadOnlyRestore(cache, () async {
      final reusable = await runtime.inspect('test', capture, expectedCapturedDate: date);
      expect(reusable.status, KrReceiptStatus.reusable);
      expect(reusable.complete, isFalse);
      expect(reusable.projection?.guts, 100);
      expect(reusable.projection?.speed, isNull);
      await runtime.processPlanned('test', capture, expectedBinding: reusable.binding, expectedCapturedDate: date);
      await File(runtime.reader).writeAsString('updated');
      final stale = await runtime.inspect('test', capture, expectedCapturedDate: date);
      expect(stale.status, KrReceiptStatus.stale);
      expect(stale.changedKeys, ['reader']);
      await expectLater(
        runtime.processPlanned('test', capture, expectedBinding: reusable.binding, expectedCapturedDate: date),
        throwsFormatException,
      );
      final wrongDate = await runtime.inspect('test', capture, expectedCapturedDate: '2026/12/02');
      expect(wrongDate.status, KrReceiptStatus.blocked);
    });
    expect(reader.calls, 1);
  });

  test('refuses inconsistent native values, model digest and input changes during OCR', () async {
    reader.wrongNative = true;
    await expectLater(runtime.process('test', capture), throwsFormatException);
    reader.wrongNative = false;
    reader.wrongDigest = true;
    await expectLater(runtime.process('test', capture), throwsFormatException);
    reader.wrongDigest = false;
    reader.changeImage = true;
    await expectLater(runtime.process('test', capture), throwsFormatException);
    expect(Directory(runtime.cacheDirectory).listSync().whereType<File>(), isEmpty);
  });
  test('rejects unsafe IDs and a cache under the original capture', () async {
    await expectLater(runtime.process('../test', capture), throwsFormatException);
    final unsafe = NumericRuntime(
      python: 'python',
      reader: runtime.reader,
      model: runtime.model,
      cacheDirectory: p.join(capture, 'new'),
      transport: reader,
    );
    await expectLater(unsafe.process('test', capture), throwsFormatException);
    expect(await Directory(unsafe.cacheDirectory).exists(), isFalse);
    expect(reader.calls, 0);
  });
}
