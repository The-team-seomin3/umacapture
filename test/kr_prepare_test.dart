import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/core/kr_command_transport.dart';
import 'package:umacapture/src/core/kr_correction_paths.dart';
import 'package:umacapture/src/core/kr_correction_runtimes_io.dart';
import 'package:umacapture/src/core/kr_prepare_io.dart';
import 'package:umacapture/src/core/kr_prepare_target_io.dart';

const _nativeVersion = {'region': 'JPN', 'recognizer_version': 'fixture'};
const _stats = ['speed', 'stamina', 'power', 'guts', 'intelligence'];

String _hash(String file) => sha256.convert(File(file).readAsBytesSync()).toString();

class _Reader implements KrCommandTransport {
  final calls = <String>[];
  Future<void> Function(String record, String reader)? onCall;
  var killed = false;

  @override
  Future<void> cancel() async => killed = true;

  @override
  Future<KrProcessOutput> execute(String executable, List<String> args) async {
    final script = args[3];
    final reader = KrCorrectionReader.values.singleWhere((reader) => reader.script == p.basename(script));
    final green = reader == KrCorrectionReader.greenSkills;
    String arg(String name) => args[args.indexOf('--$name') + 1];
    final capture = arg(green ? 'capture-dir' : 'capture');
    final id = p.basename(capture);
    calls.add('$id/${reader.label}');
    await onCall?.call(id, reader.label);
    if (killed) return (exitCode: 1, stdout: '', stderr: 'Interrupted fixture reader');
    final output = Directory(arg(green ? 'output-dir' : 'output'))..createSync();
    void write(String file, Map<String, Object?> report) =>
        File(p.join(output.path, file)).writeAsStringSync(jsonEncode(report));
    final sources = {
      for (final name in ['record.json', 'prediction.json']) name: _hash(p.join(capture, name)),
    };
    final model = _hash(arg('model'));
    switch (reader) {
      case KrCorrectionReader.campaign:
        final module = arg('module');
        write('campaign-review.json', {
          'schema_version': 1,
          'complete': false,
          'fields': {
            'fans': {'status': 'resolved', 'value': 0},
            'scenario': {'status': 'resolved', 'value': 0},
            'trained_date': {'status': 'unresolved', 'value': null},
            'race_summary': {
              'status': 'resolved',
              'value': {'races': 0, 'wins': 0},
            },
          },
          'races': [],
          'race_summary_matches': true,
          'known_g1_wins': 0,
          'unclassified_wins': 0,
          'g1_wins': 0,
          'inputs_sha256': {
            ...sources,
            for (final name in ['campaign.json', 'campaign.png']) name: _hash(p.join(capture, name)),
            for (final name in ['labels.json', 'version_info.json', 'race_title_info.json'])
              name: _hash(p.join(module, name)),
            'config': _hash(arg('config')),
            'master': _hash(arg('master')),
            'model': model,
            'scenario_aliases': _hash(p.join(p.dirname(script), 'scenario_aliases.v1.json')),
          },
        });
        return (exitCode: 2, stdout: '', stderr: '');
      case KrCorrectionReader.numeric:
        write('numeric-review.json', {
          'schema_version': 1,
          'complete': true,
          'inputs_sha256': {...sources, 'skill.png': _hash(p.join(capture, 'skill.png')), 'model': model},
          'fields': {
            for (final field in ['evaluation_value', ..._stats])
              field: {
                'status': 'resolved',
                'value': 10,
                'native': 0,
                'readings': ['10'],
              },
          },
        });
      case KrCorrectionReader.greenSkills:
        write('green-skill-review.json', {
          'schema_version': 1,
          'source_sha256': {...sources, 'skill.png': _hash(p.join(capture, 'skill.png'))},
          'kr_master_sha256': _hash(arg('kr-master')),
          'model_sha256': model,
          'coverage_complete': true,
          'positions': [],
        });
    }
    return (exitCode: 0, stdout: '', stderr: '');
  }
}

void main() {
  late Directory temporary;
  late KrPrepareTarget target;
  late KrCorrectionPaths paths;
  late Map<String, String> config;
  late _Reader transport;

  File write(String path, Object value) {
    final file = File(p.join(temporary.path, path));
    file.parent.createSync(recursive: true);
    return file..writeAsStringSync(value is String ? value : jsonEncode(value));
  }

  void record(String id, {String shelf = activeShelf, String type = 'Standard'}) {
    final capture = 'store/storage/chara_detail/$shelf/$id';
    write('$capture/record.json', {
      'metadata': {
        ..._nativeVersion,
        'record_id': {'self': id},
        'record_type': type,
        'captured_date': '2026/12/01',
      },
      'evaluation_value': 0,
      'status': {for (final stat in _stats) stat: 0},
      'skills': [],
      'races': [],
    });
    for (final name in ['prediction.json', 'campaign.json', 'campaign.png', 'skill.png']) {
      write('$capture/$name', 'fixture');
    }
  }

  void journal({Map<String, String>? known, Set<String> cancelled = const {}}) {
    write(
      'store/storage/kr_campaign/queue.json',
      KrCorrectionJournal(
        config: config,
        known: known ?? {'a': '2026/12/01', 'b': '2026/12/01'},
        cancelled: cancelled,
      ).toJson(),
    );
  }

  setUp(() {
    // This fixture bypasses verifyKrPrepareTarget. Supply the resolved paths
    // it would return, even when Windows TEMP uses an 8.3 alias.
    final fixture = Directory.systemTemp.createTempSync('kr-prepare-cli-');
    temporary = Directory(fixture.resolveSymbolicLinksSync());
    target = KrPrepareTarget(
      packageDirectory: p.join(temporary.path, 'package'),
      dataRoot: p.join(temporary.path, 'store'),
      manifestSha256: 'manifest',
      executableSha256: 'app',
      sourceHead: 'revision',
      version: '1.2.3',
    );
    paths = KrCorrectionPaths(
      storageDirectory: target.storageDirectory,
      recordsDirectory: target.recordsDirectory,
      modulesDirectory: target.modulesDirectory,
      executableDirectory: target.packageDirectory,
    );
    final master = write('dependencies/master', 'master');
    final model = write('dependencies/model', 'model');
    config = {
      'python': 'fixture-python',
      'master': master.path,
      'master_sha256': _hash(master.path),
      'model': model.path,
      'module': paths.modulesDirectory,
      'config': write('dependencies/config', '{}').path,
    };
    for (final reader in KrCorrectionReader.values) {
      write('package/tool/${reader.toolDirectory}/${reader.script}', 'reader');
    }
    write('package/tool/kr_campaign_ocr/fields.py', 'fields');
    write('package/tool/kr_campaign_ocr/races.py', 'races');
    write('package/tool/kr_campaign_ocr/scenario_aliases.v1.json', {});
    write('package/tool/kr_factor_ocr/kr_factor_ocr.py', 'shared reader');
    write('store/modules/version_info.json', _nativeVersion);
    write('store/modules/labels.json', {
      'scenario.name': ['fixture'],
    });
    write('store/modules/race_title_info.json', <Object>[]);
    record('a');
    record('b', shelf: archiveShelf);
    journal();
    transport = _Reader();
  });
  tearDown(() => temporary.deleteSync(recursive: true));

  Future<({int exit, Map data, String error})> run({
    String? digest,
    KrPrepareCancellation? cancellation,
    KrPrepareGuard? guard,
  }) async {
    final output = StringBuffer();
    final error = StringBuffer();
    final status = await runKrPrepare(
      [
        if (digest == null) 'preflight' else 'apply',
        '--package',
        target.packageDirectory,
        '--data-root',
        target.dataRoot,
        if (digest != null) ...['--expect-plan', digest],
        '--json',
      ],
      output: output,
      errors: error,
      verifyTarget: (package, root, {required executablePath}) async {
        expect(package, target.packageDirectory);
        expect(root, target.dataRoot);
        return target;
      },
      guard: guard ?? (run, {required apply}) => run(),
      transport: transport,
      cancellation: cancellation,
    );
    return (exit: status, data: output.isEmpty ? {} : jsonDecode(output.toString()) as Map, error: error.toString());
  }

  String digest(Map plan) => plan['plan_digest'] as String;
  File pointer(String id, KrCorrectionReader reader) =>
      File(p.join(paths.resultsPath(reader), '${sha256.convert(utf8.encode(id))}.json'));

  Map<String, String> pointers() => {
    for (final reader in KrCorrectionReader.values)
      for (final id in ['a', 'b'])
        if (pointer(id, reader).existsSync()) '$id/${reader.label}': _hash(pointer(id, reader).path),
  };

  Map<String, String> originals() => {
    for (final (shelf, id) in [(activeShelf, 'a'), (archiveShelf, 'b')])
      for (final entry in Directory(paths.capturePath(shelf, id)).listSync().whereType<File>())
        entry.path: _hash(entry.path),
  };

  test('preflight is read-only, prepares fresh pairs, then reuses all complete and partial results', () async {
    final before = originals();
    final first = await run();
    expect(first.exit, 0, reason: first.error);
    expect(first.data['pairs'], hasLength(6));
    expect(first.data['counts']['campaign']['missing'], 2);
    expect(pointers(), isEmpty);
    expect(transport.calls, isEmpty);
    expect(Directory(paths.correctionDirectory).listSync().map((entry) => p.basename(entry.path)), [krQueueFilename]);
    expect((await run()).data['plan_digest'], digest(first.data));

    final apply = await run(digest: digest(first.data));
    expect(apply.exit, 0, reason: apply.error);
    expect(transport.calls, ['a/campaign', 'a/numeric', 'a/green_skills', 'b/campaign', 'b/numeric', 'b/green_skills']);
    expect(apply.data['results'].map((item) => item['status']), [
      'new_partial',
      'new_complete',
      'new_complete',
      'new_partial',
      'new_complete',
      'new_complete',
    ]);
    expect(originals(), before);

    final prepared = pointers();
    expect(prepared, hasLength(6));
    transport.calls.clear();
    final repeat = await run();
    expect(repeat.data['counts']['campaign']['reusable_partial'], 2);
    expect(repeat.data['counts']['numeric']['reusable_complete'], 2);
    expect((await run(digest: digest(repeat.data))).exit, 0);
    expect(transport.calls, isEmpty);
    expect(pointers(), prepared);

    // Open the same constructors and app reuse entry points on the prepared root.
    final app = KrCorrectionRuntimes(paths, config, transport: transport);
    for (final (shelf, id) in [(activeShelf, 'a'), (archiveShelf, 'b')]) {
      final capture = paths.capturePath(shelf, id);
      expect((await app.campaign().cached(id, capture))!.complete, isFalse);
      expect((await app.numeric().process(id, capture)).score, 10);
      expect((await app.greenSkills().process(id, capture)).complete, isTrue);
    }
    expect(transport.calls, isEmpty);
    expect(pointers(), prepared);
  });

  test('a reader-only change and an absent pointer select their own record/reader pairs', () async {
    final initial = await run();
    expect((await run(digest: digest(initial.data))).exit, 0);

    final prepared = pointers();
    transport.calls.clear();
    write('package/tool/kr_numeric_ocr/kr_numeric.py', 'revised Numeric fixture');
    pointer('b', KrCorrectionReader.greenSkills).deleteSync();
    final stale = await run();
    expect(stale.exit, 0);
    final changes = (stale.data['pairs'] as List).where((pair) => pair['status'] == 'stale');
    expect(changes.map((pair) => pair['reader']), ['numeric', 'numeric']);
    expect(changes.map((pair) => pair['changed_keys']), [
      ['reader'],
      ['reader'],
    ]);
    expect(stale.data['counts']['green_skills']['missing'], 1);
    final apply = await run(digest: digest(stale.data));
    expect(apply.exit, 0, reason: apply.error);
    expect(transport.calls, ['a/numeric', 'b/numeric', 'b/green_skills']);
    expect(pointers()['a/campaign'], prepared['a/campaign']);
    expect(pointers()['b/campaign'], prepared['b/campaign']);
    expect(pointers()['a/green_skills'], prepared['a/green_skills']);
  });

  test('plan mismatch and guard refusal perform no work', () async {
    final initial = await run();
    write('store/storage/chara_detail/active/a/skill.png', 'revised capture');
    final mismatch = await run(digest: digest(initial.data));
    expect(mismatch.exit, 2);
    expect(mismatch.error, contains('Run preflight again'));
    expect(pointers(), isEmpty);
    final refused = await run(guard: (_, {required apply}) async => throw StateError('App running.'));
    expect(refused.exit, 2);
    expect(refused.error, contains('App running'));
    expect(transport.calls, isEmpty);
    expect(pointers(), isEmpty);
  });

  test('interruption leaves the completed pair published and resume executes the remaining pairs', () async {
    final stop = KrPrepareCancellation();
    final plan = await run();
    transport.onCall = (id, reader) async {
      if (id == 'a' && reader == 'numeric') await stop.cancel();
    };
    final stopped = await run(digest: digest(plan.data), cancellation: stop);
    expect(stopped.exit, 1);
    expect(stopped.data['interrupted'], isTrue);
    expect(transport.calls, ['a/campaign', 'a/numeric']);
    final completed = pointers()['a/campaign']!;
    expect(pointers(), {'a/campaign': completed});

    transport.calls.clear();
    transport.killed = false;
    transport.onCall = null;
    final resume = await run();
    expect((await run(digest: digest(resume.data))).exit, 0);
    expect(transport.calls, ['a/numeric', 'a/green_skills', 'b/campaign', 'b/numeric', 'b/green_skills']);
    expect(pointers()['a/campaign'], completed);
  });

  test('a failed stale pair retains its prior pointer while other pairs can finish', () async {
    final initial = await run();
    expect((await run(digest: digest(initial.data))).exit, 0);
    final prepared = pointers();
    transport.calls.clear();
    write('package/tool/kr_numeric_ocr/kr_numeric.py', 'revised reader');
    transport.onCall = (id, reader) async {
      if (id == 'a' && reader == 'numeric') throw const FormatException('Fixture reader failure.');
    };

    final changed = await run();
    final apply = await run(digest: digest(changed.data));
    expect(apply.exit, 1);
    expect(transport.calls, ['a/numeric', 'b/numeric']);
    expect(pointers()['a/numeric'], prepared['a/numeric']);
    expect(pointers()['b/numeric'], isNot(prepared['b/numeric']));

    transport.calls.clear();
    transport.onCall = null;
    final resume = await run();
    expect((await run(digest: digest(resume.data))).exit, 0);
    expect(transport.calls, ['a/numeric']);
  });

  test('record and source aliases cannot enter the write plan', () async {
    final a = paths.capturePath(activeShelf, 'a');
    final alias = paths.capturePath(activeShelf, 'alias');
    Link(alias).createSync(a);
    final alternate = write('elsewhere/skill.png', 'alias input');
    final skill = p.join(a, 'skill.png');
    File(skill).deleteSync();
    Link(skill).createSync(alternate.path);

    final preflight = await run();
    expect(preflight.exit, 3);
    final pairs = (preflight.data['pairs'] as List).cast<Map>();
    expect(pairs.where((pair) => pair['record_id'] == 'alias').map((pair) => pair['status']), [
      'blocked',
      'blocked',
      'blocked',
    ]);
    expect(pairs.where((pair) => pair['record_id'] == 'a').map((pair) => pair['status']), [
      'missing',
      'blocked',
      'blocked',
    ]);
    expect((await run(digest: digest(preflight.data))).exit, 3);
    expect(transport.calls, ['a/campaign', 'b/campaign', 'b/numeric', 'b/green_skills']);
    expect(alternate.readAsStringSync(), 'alias input');
  }, skip: Platform.isWindows);

  test('unconfirmed, cancelled, and inheritance-only captures are blocked', () async {
    record('c', type: 'FriendInheritance');
    journal(known: {'a': 'wrong date', 'b': '2026/12/01', 'c': '2026/12/01'}, cancelled: {'b'});
    final plan = await run();
    expect(plan.exit, 3);
    expect(plan.data['counts']['green_skills']['blocked'], 3);
    expect((plan.data['pairs'] as List).where((pair) => pair['reader'] == 'campaign').map((pair) => pair['reason']), [
      'KR origin is unconfirmed for this capture.',
      'Inheritance-only capture.',
      'Cancelled in the app.',
    ]);
    expect((await run(digest: digest(plan.data))).exit, 3);
    expect(transport.calls, isEmpty);
    expect(pointers(), isEmpty);
  });
}
