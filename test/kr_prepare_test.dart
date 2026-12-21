import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/core/kr_correction_paths.dart';
import 'package:umacapture/src/core/kr_correction_runtimes_io.dart';
import 'package:umacapture/src/core/kr_prepare_io.dart';
import 'package:umacapture/src/core/kr_prepare_target_io.dart';

import 'support/kr_fixture_reader.dart';

const _nativeVersion = {'region': 'JPN', 'recognizer_version': 'fixture'};
const _stats = ['speed', 'stamina', 'power', 'guts', 'intelligence'];

String _hash(String file) => sha256.convert(File(file).readAsBytesSync()).toString();

void main() {
  late Directory temporary;
  late KrPrepareTarget target;
  late KrCorrectionPaths paths;
  late Map<String, String> config;
  late KrFixtureReader transport;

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
      'fans': 5,
      'scenario': {'id': 0},
      'trained_date': '2000/01/01',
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
    write('package/tool/kr_campaign_ocr/strategy.py', 'strategy');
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
    transport = KrFixtureReader();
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

  Map<String, String> correctionFiles() => {
    for (final entity in Directory(paths.correctionDirectory).listSync(recursive: true).whereType<File>())
      entity.path: _hash(entity.path),
  };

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

  test('legacy proof upgrade and inheritance-only maintenance preserve all reader origins without OCR', () async {
    transport.completeCampaignIds.add('a');
    transport.partialPairs.addAll(['a/numeric', 'a/green_skills']);
    record('grandchild', shelf: archiveShelf);
    journal(known: {'a': '2026/12/01', 'b': '2026/12/01', 'grandchild': '2026/12/01'});
    final aFile = File(p.join(paths.capturePath(activeShelf, 'a'), 'record.json'));
    final aRecord = jsonDecode(aFile.readAsStringSync()) as Map<String, dynamic>;
    aRecord['races'] = [
      {'title': 44, 'position': 2, 'distance': 1800},
      {'title': 55, 'position': 1, 'distance': 2400},
    ];
    aFile.writeAsStringSync(jsonEncode(aRecord));
    write('store/modules/race_title_info.json', [
      {'sid': 1, 'gid': 1001, 'tags': []},
      {
        'sid': 2,
        'gid': 1002,
        'tags': ['grade_g1'],
      },
    ]);
    final initial = await run();
    expect((await run(digest: digest(initial.data))).exit, 0);
    expect(transport.calls, hasLength(9));
    transport.calls.clear();

    const ids = ['a', 'b', 'grandchild'];
    final receipts = [
      for (final reader in KrCorrectionReader.values)
        for (final id in ids) pointer(id, reader),
    ];
    Map<String, dynamic> decode(File file) => jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    Map<String, String> attemptFiles() => {
      for (final entity in Directory(paths.correctionDirectory).listSync(recursive: true).whereType<File>())
        if (p.split(entity.path).any((part) => part.startsWith('attempt-'))) entity.path: _hash(entity.path),
    };
    final origin = [for (final file in receipts) decode(file)..remove('record_proof')];
    for (final (index, file) in receipts.indexed) {
      file.writeAsStringSync(jsonEncode(origin[index]));
    }
    final originalAttempts = attemptFiles();
    final legacyFiles = correctionFiles();
    final upgrade = await run();
    expect(upgrade.exit, 0, reason: upgrade.error);
    expect((upgrade.data['pairs'] as List).map((pair) => pair['action']), everyElement('proof_upgrade'));
    expect(correctionFiles(), legacyFiles);
    final appliedUpgrade = await run(digest: digest(upgrade.data));
    expect(appliedUpgrade.exit, 0, reason: appliedUpgrade.error);
    expect((appliedUpgrade.data['results'] as List).map((pair) => pair['status']), everyElement('upgraded_proof'));
    expect([for (final file in receipts) decode(file)..remove('record_proof')], origin);
    expect(attemptFiles(), originalAttempts);

    aRecord['metadata']['record_id']['parent1'] = 'parent-a';
    aRecord['metadata']['record_id']['parent2'] = 'parent-b';
    aRecord['metadata']['relation_bonus'] = 4;
    aFile.writeAsStringSync(jsonEncode(aRecord));
    final bFile = File(p.join(paths.capturePath(archiveShelf, 'b'), 'record.json'));
    final bRecord = decode(bFile);
    bRecord['metadata']['record_id']['parent2'] = 'parent-c';
    bFile.writeAsStringSync(jsonEncode(bRecord));
    final grandchildFile = File(p.join(paths.capturePath(archiveShelf, 'grandchild'), 'record.json'));
    final grandchild = decode(grandchildFile);
    grandchild['metadata']['relation_bonus'] = 8;
    grandchildFile.writeAsStringSync(jsonEncode(grandchild));

    final beforeRefresh = correctionFiles();
    final refresh = await run();
    expect(refresh.exit, 0, reason: refresh.error);
    final pairs = (refresh.data['pairs'] as List).cast<Map>();
    expect(pairs.map((pair) => pair['status']), everyElement('reusable'));
    expect(pairs.where((pair) => pair['action'] == 'derived_refresh').map((pair) => pair['record_id']), ['a']);
    expect(pairs.where((pair) => pair['complete'] == false), hasLength(4));
    expect(correctionFiles(), beforeRefresh, reason: 'preflight must not publish the derivative');

    final applied = await run(digest: digest(refresh.data));
    expect(applied.exit, 0, reason: applied.error);
    expect((applied.data['results'] as List).where((row) => row['status'] == 'refreshed_derived'), hasLength(1));
    expect(transport.calls, isEmpty);
    expect(attemptFiles(), originalAttempts);
    expect([
      for (final file in receipts)
        decode(file)
          ..remove('record_proof')
          ..remove('current_derived'),
    ], origin);

    final campaign = pointer('a', KrCorrectionReader.campaign);
    final active = decode(campaign);
    final refreshed = active['current_derived'] as Map;
    final derivative = File(p.join(campaign.parent.path, 'derived-${refreshed['sha256']}.json'));
    expect(_hash(derivative.path), refreshed['sha256']);
    expect(refreshed['record_sha256'], _hash(aFile.path));
    expect(decode(derivative), {
      ...aRecord,
      'fans': 0,
      'trained_date': '2026/12/01',
      'races': [
        {'title': 1, 'position': 2, 'distance': 1800},
        {'title': 2, 'position': 1, 'distance': 2400},
      ],
    });
    final archive = pointer('b', KrCorrectionReader.campaign);
    expect(decode(archive), isNot(contains('current_derived')));
    expect(
      File(p.join(archive.parent.path, decode(archive)['attempt'], 'output', 'record-kr-campaign.json')).existsSync(),
      isFalse,
    );

    final prepared = correctionFiles();
    final app = KrCorrectionRuntimes(paths, config, transport: transport);
    expect((await app.campaign().cached('a', aFile.parent.path))!.countG1({2}), 1);
    final number = await app.numeric().process('a', aFile.parent.path);
    expect(number.score, 10);
    expect(number.guts, isNull);
    expect((await app.greenSkills().process('a', aFile.parent.path)).coverageComplete, isFalse);
    final repeat = await run();
    expect((repeat.data['pairs'] as List).map((pair) => pair['action']), everyElement(isNull));
    expect((await run(digest: digest(repeat.data))).exit, 0);
    expect(transport.calls, isEmpty);
    expect(correctionFiles(), prepared);

    // A legacy mismatch must never acquire its proof from the modified record.
    final numeric = pointer('a', KrCorrectionReader.numeric);
    numeric.writeAsStringSync(jsonEncode(decode(numeric)..remove('record_proof')));
    final stale = await run();
    final changed = (stale.data['pairs'] as List).where((pair) => pair['status'] == 'stale').single as Map;
    expect(changed['reader'], 'numeric');
    expect(changed['changed_keys'], ['record.json']);
    expect((await run(digest: digest(stale.data))).exit, 0);
    expect(transport.calls, ['a/numeric']);

    // A native data change must not reuse any reader, even with a saved proof.
    transport.calls.clear();
    aRecord['evaluation_value'] = 100;
    aFile.writeAsStringSync(jsonEncode(aRecord));
    final nonInheritance = await run();
    expect(
      (nonInheritance.data['pairs'] as List)
          .where((pair) => pair['status'] == 'stale')
          .map((pair) => [pair['record_id'], pair['reader'], pair['changed_keys']]),
      [
        for (final reader in KrCorrectionReader.values)
          [
            'a',
            reader.label,
            ['record.json'],
          ],
      ],
    );
    expect((await run(digest: digest(nonInheritance.data))).exit, 0);
    expect(transport.calls, [for (final reader in KrCorrectionReader.values) 'a/${reader.label}']);
  });

  test('apply never turns a planned derived refresh into OCR when the origin is damaged mid-apply', () async {
    transport.completeCampaignIds.add('b');
    final first = await run();
    expect((await run(digest: digest(first.data))).exit, 0);
    transport.calls.clear();
    final archive = File(p.join(paths.capturePath(archiveShelf, 'b'), 'record.json'));
    final modified = jsonDecode(archive.readAsStringSync()) as Map;
    modified['metadata']['record_id']['parent1'] = 'new-parent';
    archive.writeAsStringSync(jsonEncode(modified));
    pointer('a', KrCorrectionReader.numeric).deleteSync();
    final plan = await run();
    final refresh = (plan.data['pairs'] as List).where((pair) => pair['action'] == 'derived_refresh').single as Map;
    expect(refresh['record_id'], 'b');

    final campaign = pointer('b', KrCorrectionReader.campaign);
    final originalPointer = campaign.readAsStringSync();
    final attempt = jsonDecode(originalPointer)['attempt'] as String;
    final report = File(p.join(campaign.parent.path, attempt, 'output', 'campaign-review.json'));
    transport.onCall = (id, reader) async {
      if (id == 'a' && reader == 'numeric') report.writeAsStringSync('{}');
    };
    final attempted = await run(digest: digest(plan.data));
    expect(attempted.exit, 1);
    expect(transport.calls, ['a/numeric']);
    expect(campaign.readAsStringSync(), originalPointer);
    final failed = (attempted.data['results'] as List).where((result) => result['status'] == 'failed').single as Map;
    expect(failed['record_id'], 'b');
    expect(failed['reader'], 'campaign');
  });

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

  test('display skips large inputs but manual checks still detect an unannounced change', () async {
    final plan = await run();
    expect((await run(digest: digest(plan.data))).exit, 0);
    final app = KrCorrectionRuntimes(paths, config, transport: transport);
    final before = correctionFiles();
    transport.calls.clear();
    for (final (shelf, id) in [(activeShelf, 'a'), (archiveShelf, 'b')]) {
      final capture = paths.capturePath(shelf, id);
      for (final name in ['skill.png', 'campaign.png']) {
        File(p.join(capture, name)).writeAsStringSync('changed offline');
      }
      const date = '2026/12/01';
      expect((await app.campaign().restore(id, capture, date))?.complete, isFalse);
      expect((await app.numeric().restore(id, capture, date))?.projection?.score, 10);
      expect((await app.greenSkills().restore(id, capture, date))?.complete, isTrue);
      expect((await app.campaign().inspect(id, capture)).changedKeys, ['campaign.png']);
      expect((await app.numeric().inspect(id, capture)).changedKeys, ['skill.png']);
      expect((await app.greenSkills().inspect(id, capture)).changedKeys, ['skill.png']);
      await expectLater(app.campaign().restore(id, capture, 'other date'), throwsFormatException);
      await expectLater(app.numeric().restore(id, capture, 'other date'), throwsFormatException);
    }
    expect(transport.calls, isEmpty);
    expect(correctionFiles(), before);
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

  test('confirmed owned inheritance prepares only campaign and reuses complete and partial reports', () async {
    record('a', type: 'InheritanceOnly');
    record('b', shelf: archiveShelf, type: 'InheritanceOnly');
    transport.completeCampaignIds.add('a');
    final before = originals();
    final plan = await run();
    expect(plan.exit, 0, reason: plan.error);
    expect(plan.data['pairs'], hasLength(2));
    expect(plan.data['counts']['campaign']['missing'], 2);
    expect(pointers(), isEmpty);
    final applied = await run(digest: digest(plan.data));
    expect(applied.exit, 0, reason: applied.error);
    expect(transport.calls, ['a/campaign', 'b/campaign']);
    expect(pointers(), hasLength(2));
    final runtime = KrCorrectionRuntimes(paths, config, transport: transport).campaign();
    final complete = await runtime.cached('a', paths.capturePath(activeShelf, 'a'));
    expect(complete!.complete, isTrue);
    expect(complete.registrationDate, DateTime(2026, 11, 26));
    expect(complete.scenarioSid, 0);
    expect(complete.trainedDate, isNull);
    expect(complete.g1Wins, isNull);
    final partial = await runtime.cached('b', paths.capturePath(archiveShelf, 'b'));
    expect(partial!.complete, isFalse);
    expect(partial.scenarioSid, 0);
    expect(partial.registrationDate, isNull);
    expect(correctionFiles().keys.where((path) => path.endsWith('record-kr-campaign.json')), isEmpty);
    final repeat = await run();
    expect(repeat.data['counts']['campaign']['reusable_complete'], 1);
    expect(repeat.data['counts']['campaign']['reusable_partial'], 1);
    expect((await run(digest: digest(repeat.data))).exit, 0);
    expect(transport.calls, hasLength(2));
    expect(originals(), before);
  });

  test('unconfirmed, cancelled, and friend inheritance captures are blocked', () async {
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
