import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/core/green_skill_runtime_io.dart';
import 'package:umacapture/src/core/kr_command_transport.dart';
import 'package:umacapture/src/core/kr_receipt_inspection.dart';

import 'support/reader_restore.dart';

class _GreenReader implements KrCommandTransport {
  _GreenReader(this.run);
  final Future<KrProcessOutput> Function(String, List<String>) run;

  @override
  Future<KrProcessOutput> execute(String executable, List<String> arguments) => run(executable, arguments);

  @override
  Future<void> cancel() async {}
}

void main() {
  const runtime = GreenSkillRuntime(
    python: 'python',
    reader: 'reader',
    model: 'model',
    master: 'master',
    masterSha256: 'pin',
    cacheDirectory: 'results',
  );
  final binding = {
    for (final key in ['record.json', 'prediction.json', 'skill.png', 'model', 'master']) key: 'hash-$key',
  };
  Map<String, Object?> row(String category, {int? id, String? name}) => {
    'index': 0,
    'category': category,
    'skill_id': id,
    'name': name,
  };
  Map<String, Object?> report(Map position, {bool covered = true, Map<String, String>? hashes}) => {
    'schema_version': 1,
    'source_sha256': {
      for (final key in ['record.json', 'prediction.json', 'skill.png']) key: (hashes ?? binding)[key],
    },
    'kr_master_sha256': (hashes ?? binding)['master'],
    'model_sha256': (hashes ?? binding)['model'],
    'coverage_complete': covered,
    'positions': [position],
  };
  final native = {
    'skills': [
      {'id': 8, 'level': 1},
    ],
  };
  test('verifies presence separately from Korean identity and coverage', () {
    final known = runtime.parseReport(
      utf8.encode(jsonEncode(report(row('green', id: 180023, name: '합성 스킬')))),
      native,
      binding,
      0,
    );
    expect(known.hasGreen, true);
    expect(known.positions.single.skillId, 180023);
    expect(known.positions.single.name, '합성 스킬');
    final unnamed = runtime.parseReport(utf8.encode(jsonEncode(report(row('green')))), native, binding, 2);
    expect(unnamed.hasGreen, true);
    expect(unnamed.complete, false);
    final absent = runtime.parseReport(utf8.encode(jsonEncode(report(row('non_green')))), native, binding, 0);
    expect(absent.hasGreen, false);
    for (final uncertain in [report(row('non_green'), covered: false), report(row('unknown'))]) {
      expect(runtime.parseReport(utf8.encode(jsonEncode(uncertain)), native, binding, 2).hasGreen, isNull);
    }
  });
  test('verified name diagnostics remain independent of IDs and membership', () {
    final entry = row('green', id: 180023, name: '정식 이름');
    final views = [
      {'role': 'original', 'text': '원·문', 'score': 0.87},
      {'role': 'padded', 'text': '원・문', 'score': 1},
    ];
    entry['name_evidence'] = {'readings': views, 'suffix': '◎', 'reason': 'matched'};
    final known = runtime.parseReport(utf8.encode(jsonEncode(report(entry))), native, binding, 0);
    expect(known.raw!.imageSha256, binding['skill.png']);
    final field = known.raw!.fields.single;
    expect(field.row, 1);
    expect(field.suffix, '◎');
    expect(field.readings.map((r) => r.text), ['원·문', '원・문']);
    expect(field.readings.map((r) => r.score), [0.87, 1]);
    views.last['role'] = 'original';
    final invalid = runtime.parseReport(utf8.encode(jsonEncode(report(entry))), native, binding, 0);
    expect(invalid.raw!.fields.single.readings, isEmpty);
    expect(invalid.positions.single.skillId, 180023);
    expect(invalid.hasGreen, true);
    entry.remove('name_evidence');
    expect(runtime.parseReport(utf8.encode(jsonEncode(report(entry))), native, binding, 0).raw, isNull);
  });

  test('Green Skills readback preserves complete and partial receipts and never starts OCR', () async {
    final root = await Directory.systemTemp.createTemp('kr-green-restore-');
    addTearDown(() => root.delete(recursive: true));
    File write(String path, String value) {
      final file = File(p.join(root.path, path));
      file.parent.createSync(recursive: true);
      return file..writeAsStringSync(value);
    }

    final record = write(
      'capture/record.json',
      jsonEncode({
        ...native,
        'metadata': {
          'record_id': {'self': 'test'},
          'record_type': 'Standard',
        },
      }),
    );
    final files = {
      'record.json': record,
      'prediction.json': write('capture/prediction.json', '{}'),
      'skill.png': write('capture/skill.png', 'image'),
      'model': write('model', 'model'),
      'master': write('master', 'master'),
    };
    final hashes = {
      for (final entry in files.entries) entry.key: sha256.convert(entry.value.readAsBytesSync()).toString(),
    };
    final reader = write('tool/kr_green_skill_ocr/read_green_skills.py', 'reader');
    write('tool/kr_factor_ocr/kr_factor_ocr.py', 'shared');
    final events = <String>[];
    var partial = true;
    final transport = _GreenReader((executable, args) async {
      events.add('transport');
      final output = await Directory(args[args.indexOf('--output-dir') + 1]).create();
      final skill = partial ? row('green') : row('green', id: 180023, name: '합성 스킬');
      await File(
        p.join(output.path, 'green-skill-review.json'),
      ).writeAsString(jsonEncode(report(skill, hashes: hashes)));
      return (exitCode: partial ? 2 : 0, stderr: '', stdout: '');
    });
    final cache = Directory(p.join(root.path, 'results'));
    GreenSkillRuntime open() => GreenSkillRuntime(
      python: 'python',
      reader: reader.path,
      model: files['model']!.path,
      master: files['master']!.path,
      masterSha256: hashes['master']!,
      cacheDirectory: cache.path,
      transport: transport,
    );
    void onReaderExecution(bool running) => events.add(running ? 'start' : 'finish');
    for (final isPartial in [true, false]) {
      partial = isPartial;
      events.clear();
      final result = await open().process(
        'test',
        record.parent.path,
        force: !isPartial,
        onReaderExecution: onReaderExecution,
      );
      expect(result.complete, !partial);
      expect(events, ['start', 'transport', 'finish']);

      events.clear();
      await expectReadOnlyRestore(cache, () async {
        final inspected = await open().inspect('test', record.parent.path);
        expect(inspected.status, KrReceiptStatus.reusable);
        expect(inspected.complete, !partial);
        expect(inspected.projection?.hasGreen, true);
        final restored = await open().process('test', record.parent.path, onReaderExecution: onReaderExecution);
        expect(restored.complete, !partial);
        expect(restored.hasGreen, true);
        expect(restored.positions.single.name, partial ? null : '합성 스킬');
      });
      expect(events, isEmpty);
    }
    await expectReadOnlyRestore(cache, () async {
      await files['master']!.writeAsString('wrong master');
      final inspected = await open().inspect('test', record.parent.path);
      expect(inspected.status, KrReceiptStatus.blocked);
      expect(events, isEmpty);
    });
  });
  test('rejects misbound, invalid or missing positions and mismatched exit', () {
    for (final malformed in [
      {...report(row('non_green')), 'positions': []},
      report({...row('non_green'), 'index': 1}),
      report(row('non_green', id: 1, name: '잘못된 이름')),
      report(row('green', id: 1)),
      report(row('green', name: '이름')),
      report(row('green', id: 0, name: '이름')),
      {...report(row('non_green')), 'model_sha256': 'other'},
      {...report(row('non_green')), 'kr_master_sha256': 'other'},
      {...report(row('non_green')), 'source_sha256': {}},
      report(row('unknown')),
    ]) {
      expect(() => runtime.parseReport(utf8.encode(jsonEncode(malformed)), native, binding, 0), throwsFormatException);
    }
    expect(() => runtime.checkBinding(binding), throwsFormatException);
  });
}
