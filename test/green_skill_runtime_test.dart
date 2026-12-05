import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/core/green_skill_runtime_io.dart';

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
  Map<String, Object?> report(Map position, {bool covered = true}) => {
    'schema_version': 1,
    'source_sha256': {
      for (final key in ['record.json', 'prediction.json', 'skill.png']) key: binding[key],
    },
    'kr_master_sha256': binding['master'],
    'model_sha256': binding['model'],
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
