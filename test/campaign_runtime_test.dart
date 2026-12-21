import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/core/campaign_runtime_io.dart';
import 'package:umacapture/src/core/kr_command_transport.dart';
import 'package:umacapture/src/core/kr_receipt_inspection.dart';

import 'support/reader_restore.dart';

/// Exercises the filesystem and persisted receipt with a small producer double.
class _CampaignReader implements KrCommandTransport {
  int calls = 0;
  bool partial = false;
  void Function()? onExecute;
  bool changeInput = false;
  bool corruptBinding = false;
  bool alterDerived = false;
  bool changeCode = false;
  int? forcedExit;

  @override
  Future<void> cancel() async {}

  @override
  Future<KrProcessOutput> execute(String executable, List<String> arguments) async {
    calls++;
    onExecute?.call();
    String arg(String key) => arguments[arguments.indexOf('--$key') + 1];
    final root = arg('capture');
    final module = arg('module');
    final reader = arguments[3];
    final paths = {
      for (final f in ['record.json', 'prediction.json', 'campaign.json', 'campaign.png']) f: p.join(root, f),
      for (final f in ['labels.json', 'version_info.json', 'race_title_info.json']) f: p.join(module, f),
      'config': arg('config'),
      'master': arg('master'),
      'model': arg('model'),
      'scenario_aliases': p.join(p.dirname(reader), 'scenario_aliases.v1.json'),
    };
    final hashes = {for (final e in paths.entries) e.key: sha256.convert(File(e.value).readAsBytesSync()).toString()};
    if (corruptBinding) hashes['model'] = 'incorrect';
    final out = Directory(arg('output'))..createSync();
    final report = <String, dynamic>{
      'schema_version': 1,
      'complete': !partial,
      'fields': {
        'fans': {
          'status': 'resolved',
          'value': 0,
          'evidence': [
            {
              'role': 'value',
              'text': 'O,0명?',
              'rect': [2, 4, 9, 10],
              'score': 0.625,
            },
          ],
        },
        'scenario': {'status': 'resolved', 'value': 0},
        'trained_date': {'status': partial ? 'unresolved' : 'resolved', 'value': partial ? null : '2026/12/01'},
        'race_summary': {
          'status': 'resolved',
          'value': {'races': 1, 'wins': 0},
        },
      },
      'races': [
        {'position': 2, 'title_sid': 0, 'title_gid': 10, 'grade': 'G2', 'status': 'resolved', 'strategy': 0},
      ],
      'race_summary_matches': true,
      'known_g1_wins': 0,
      'unclassified_wins': 0,
      'g1_wins': 0,
      'inputs_sha256': hashes,
    };
    if (!partial) {
      final native = jsonDecode(File(paths['record.json']!).readAsStringSync()) as Map<String, dynamic>;
      native['fans'] = 0;
      native['scenario']['id'] = 0;
      native['trained_date'] = '2026/12/01';
      if (alterDerived) native['evaluation_value'] = 999;
      final derived = File(p.join(out.path, 'record-kr-campaign.json'))..writeAsStringSync(jsonEncode(native));
      report['derived_sha256'] = sha256.convert(derived.readAsBytesSync()).toString();
    }
    File(p.join(out.path, 'campaign-review.json')).writeAsStringSync(jsonEncode(report));
    if (changeInput) File(paths['campaign.png']!).writeAsStringSync('replacement');
    if (changeCode) File(p.join(p.dirname(reader), 'fields.py')).writeAsStringSync('new reader');
    return (exitCode: forcedExit ?? (partial ? 2 : 0), stderr: '', stdout: '');
  }
}

void main() {
  late Directory root;
  late String capture;
  late String module;
  late String cache;
  late String reader;
  late String master;
  late String model;
  late String config;
  late _CampaignReader transport;
  String write(String name, Object value) {
    final file = File(p.join(root.path, name));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(value is String ? value : jsonEncode(value));
    return file.path;
  }

  CampaignRuntime runtime({String? cachePath, String? pin}) => CampaignRuntime(
    python: 'local python',
    reader: reader,
    master: master,
    masterSha256: pin ?? sha256.convert(utf8.encode('master')).toString(),
    model: model,
    module: module,
    config: config,
    cacheDirectory: cachePath ?? cache,
    transport: transport,
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('campaign-runtime-');
    addTearDown(() => root.deleteSync(recursive: true));
    transport = _CampaignReader();
    capture = p.join(root.path, 'active', 'r');
    module = p.join(root.path, 'modules');
    cache = p.join(root.path, 'campaign-results');
    reader = write('package/kr_campaign_ocr/kr_campaign.py', 'synthetic');
    write('package/kr_campaign_ocr/fields.py', 'synthetic');
    write('package/kr_campaign_ocr/races.py', 'synthetic');
    write('package/kr_campaign_ocr/strategy.py', 'synthetic');
    write('package/kr_campaign_ocr/scenario_aliases.v1.json', {
      'JP': ['한국어'],
    });
    write('package/kr_factor_ocr/kr_factor_ocr.py', 'synthetic');
    model = write('model', 'model');
    master = write('master', 'master');
    config = write('config', 'config');
    final version = {'region': 'JPN', 'recognizer_version': 'snapshot'};
    write('modules/version_info.json', version);
    write('modules/labels.json', {
      'scenario.name': ['JP'],
    });
    write('modules/race_title_info.json', [
      {
        'sid': 0,
        'gid': 10,
        'tags': ['grade_g2'],
      },
    ]);
    write('active/r/record.json', {
      'metadata': {
        ...version,
        'record_id': {'self': 'r'},
        'record_type': 'Standard',
        'captured_date': '2026/12/01',
      },
      'races': [
        {'position': 2, 'title': 0, 'strategy': 3},
      ],
      'fans': 22,
      'scenario': {'id': 4},
      'trained_date': '1999/12/31',
      'evaluation_value': 123,
    });
    for (final f in ['campaign.png', 'campaign.json', 'prediction.json']) {
      write('active/r/$f', 'synthetic');
    }
  });

  test('complete and partial results survive restart; source record and confirmed zero survive both', () async {
    final original = File(p.join(capture, 'record.json')).readAsStringSync();
    final events = <String>[];
    transport.onExecute = () => events.add('transport');
    void onReaderExecution(bool running) => events.add(running ? 'start' : 'finish');
    for (final partial in [false, true]) {
      transport.partial = partial;
      write('active/r/campaign.png', 'input-$partial');
      expect(await runtime().cached('r', capture), isNull);
      events.clear();
      final projection = await runtime().process('r', capture, onReaderExecution: onReaderExecution);
      expect(events, ['start', 'transport', 'finish']);
      expect(projection.fans, 0);
      expect(projection.g1Wins, 0);
      expect(projection.strategy, 0);
      expect(projection.scenarioLabel, '한국어');
      expect(projection.trainedDate, partial ? null : DateTime(2026, 12, 1));
      events.clear();
      await expectReadOnlyRestore(Directory(cache), () async {
        expect((await runtime().cached('r', capture))?.fans, 0);
        final restored = await runtime().process('r', capture, onReaderExecution: onReaderExecution);
        expect(restored.complete, !partial);
        expect(restored.g1Wins, 0);
        final reading = restored.raw!.fields.first.readings.single;
        expect(reading.text, 'O,0명?');
        expect(reading.score, 0.625);
        expect(reading.rect, (left: 2, top: 4, right: 9, bottom: 10));
        expect(restored.strategy, 0);
      });
      expect(events, isEmpty);
      expect(File(p.join(capture, 'record.json')).readAsStringSync(), original);
    }
    expect(transport.calls, 2);
    transport.partial = false;
    final retried = await runtime().process('r', capture, force: true, onReaderExecution: onReaderExecution);
    expect(events, ['start', 'transport', 'finish']);
    expect(retried.complete, isTrue);
    expect(transport.calls, 3);
  });

  test('a changed strategy reader invalidates a saved campaign projection', () async {
    await runtime().process('r', capture);
    write('package/kr_campaign_ocr/strategy.py', 'updated');
    final result = await runtime().inspect('r', capture);
    expect(result.status, KrReceiptStatus.stale);
    expect(result.changedKeys, ['strategy']);
    expect(await runtime().cached('r', capture), isNull);
  });

  test('campaign inspection distinguishes missing, reusable, stale, invalid and blocked without writes', () async {
    final reader = runtime();
    final cacheDir = Directory(cache);
    const date = '2026/12/01';
    final missing = await reader.inspect('r', capture, expectedCapturedDate: date);
    expect(missing.status, KrReceiptStatus.missing);
    expect(cacheDir.existsSync(), isFalse);
    expect(transport.calls, 0);

    await reader.processPlanned('r', capture, expectedBinding: missing.binding, expectedCapturedDate: date);
    final saved = await reader.inspect('r', capture, expectedCapturedDate: date);
    expect(saved.status, KrReceiptStatus.reusable);
    expect(saved.complete, isTrue);
    expect(saved.projection?.fans, 0);
    final wrongDate = await reader.inspect('r', capture, expectedCapturedDate: '2026/12/02');
    expect(wrongDate.status, KrReceiptStatus.blocked);

    await expectReadOnlyRestore(cacheDir, () async {
      write('package/kr_campaign_ocr/kr_campaign.py', 'updated');
      final stale = await reader.inspect('r', capture, expectedCapturedDate: date);
      expect(stale.status, KrReceiptStatus.stale);
      expect(stale.changedKeys, ['reader']);
      await expectLater(
        reader.processPlanned('r', capture, expectedBinding: missing.binding, expectedCapturedDate: date),
        throwsFormatException,
      );
    });

    final pointer = cacheDir.listSync().whereType<File>().single;
    pointer.writeAsStringSync('{');
    await expectReadOnlyRestore(cacheDir, () async {
      final invalid = await reader.inspect('r', capture, expectedCapturedDate: date);
      expect(invalid.status, KrReceiptStatus.invalid);
      expect(invalid.reason, isNotEmpty);
    });
    expect(transport.calls, 1);
  });

  test('a transport failure ends reader execution without publishing a result', () async {
    final events = <String>[];
    transport.onExecute = () {
      events.add('transport');
      throw StateError('reader unavailable');
    };
    await expectLater(
      runtime().process('r', capture, onReaderExecution: (running) => events.add(running ? 'start' : 'finish')),
      throwsStateError,
    );
    expect(events, ['start', 'transport', 'finish']);
    expect(await runtime().cached('r', capture), isNull);
  });

  test('changed model, reader or corrupted output invalidates the cache and can be retried', () async {
    await runtime().process('r', capture);
    write('model', 'changed');
    expect(await runtime().cached('r', capture), isNull);
    await runtime().process('r', capture);
    write('package/kr_factor_ocr/kr_factor_ocr.py', 'changed code');
    expect(await runtime().cached('r', capture), isNull);
    await runtime().process('r', capture);
    final pointer = Directory(cache).listSync().whereType<File>().single;
    final current = jsonDecode(pointer.readAsStringSync())['attempt'] as String;
    File(p.join(cache, current, 'output', 'campaign-review.json')).writeAsStringSync('{}');
    expect(await runtime().cached('r', capture), isNull);
    expect((await runtime().process('r', capture)).fans, 0);
  });

  test('rejects inconsistent bindings, output, status and in-flight input or package changes', () async {
    for (final cause in ['binding', 'derived', 'exit', 'input', 'code']) {
      transport = _CampaignReader()
        ..corruptBinding = cause == 'binding'
        ..alterDerived = cause == 'derived'
        ..forcedExit = cause == 'exit' ? 2 : null
        ..changeInput = cause == 'input'
        ..changeCode = cause == 'code';
      await expectLater(runtime().process('r', capture), throwsFormatException);
      expect(await runtime().cached('r', capture), isNull);
    }
  });

  test('preflight allows owned inheritance and rejects friend inheritance, wrong input and unsafe output', () async {
    await expectLater(runtime().checkEligible('x', capture), throwsFormatException);
    await expectLater(runtime(cachePath: p.join(capture, 'results')).process('r', capture), throwsFormatException);
    expect(Directory(p.join(capture, 'results')).existsSync(), isFalse);
    await expectLater(runtime(pin: '0' * 64).process('r', capture), throwsFormatException);
    final native = jsonDecode(File(p.join(capture, 'record.json')).readAsStringSync());
    native['metadata']['record_type'] = 'InheritanceOnly';
    write('active/r/record.json', native);
    await runtime().checkEligible('r', capture);
    native['metadata']['record_type'] = 'FriendInheritance';
    write('active/r/record.json', native);
    await expectLater(runtime().checkEligible('r', capture), throwsFormatException);
    native['metadata']['record_type'] = 'FriendStandard';
    write('active/r/record.json', native);
    write('modules/version_info.json', {'region': 'JPN', 'recognizer_version': 'other'});
    await expectLater(runtime().checkEligible('r', capture), throwsFormatException);
    File(p.join(capture, 'campaign.png')).deleteSync();
    await expectLater(runtime().checkEligible('r', capture), throwsA(isA<FileSystemException>()));
    expect(transport.calls, 0);
  });
}
