import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/core/kr_owned_assessment_reader.dart';

const _fixtures = 'test/fixtures/kr_owned_assessment';
const _context = KrOwnedAssessmentContext.lovesOnlyYouV6;

List<int> _fixture(String name) => File('$_fixtures/$name').readAsBytesSync();
Map<String, dynamic> _json(String name) => jsonDecode(utf8.decode(_fixture(name))) as Map<String, dynamic>;
String _pin(List<int> bytes) => sha256.convert(bytes).toString();
String _key(String word) => 'sha256:${_pin(utf8.encode(word))}';

Map<String, List<int>> _capture(String label, {String layout = 'Standard', bool portrait = false}) => {
  'record.json': utf8.encode('{"metadata":{"format_version":"2.0.0","record_type":"$layout"},"fixture":"$label"}'),
  for (final name in [
    'prediction.json',
    'factor.json',
    'factor.png',
    'skill.json',
    'skill.png',
    'campaign.json',
    'campaign.png',
  ])
    name: utf8.encode('$label:$name'),
  if (portrait) 'trainee.jpg': utf8.encode('$label:trainee.jpg'),
};

KrHandoffSourceSnapshot _standard() => KrHandoffSourceSnapshot.fromFiles(_capture('standard', portrait: true));
KrHandoffSourceSnapshot _inheritance() =>
    KrHandoffSourceSnapshot.fromFiles(_capture('inheritance', layout: 'InheritanceOnly'));

Object? _sorted(Object? value) => switch (value) {
  Map<String, dynamic>() => {for (final key in value.keys.toList()..sort()) key: _sorted(value[key])},
  List() => value.map(_sorted).toList(),
  _ => value,
};

List<int> _reportWith(void Function(Map<String, dynamic>) edit) {
  final data = _json('assessment.json')..remove('report_id');
  edit(data);
  data['report_id'] = _pin(utf8.encode(jsonEncode(_sorted(data))));
  return utf8.encode(const JsonEncoder.withIndent('  ').convert(_sorted(data)));
}

KrOwnedAssessmentReader _read({List<int>? report, List<int>? index}) => KrOwnedAssessmentReader.read(
  reportBytes: report ?? _fixture('assessment.json'),
  inventoryReceiptBytes: _fixture('inventory-receipt.json'),
  bindings: KrOwnedBindingIndex.read(index ?? _fixture('binding-index.json')),
  context: _context,
);

void main() {
  test('Python CLI-shaped report binds both owned layouts by exact current snapshot', () {
    final files = {
      for (final name in ['assessment.json', 'binding-index.json', 'inventory-receipt.json']) name: _fixture(name),
    };
    final assessment = _read();
    expect(assessment.reportId, _json('assessment.json')['report_id']);
    expect(assessment.reportSha256, _pin(files['assessment.json']!));
    expect(assessment.inventoryReceiptSha256, _pin(files['inventory-receipt.json']!));
    expect(assessment.inputSha256, _json('inventory-receipt.json')['output_sha256']);

    final standard = assessment.lookup(_standard()), inheritance = assessment.lookup(_inheritance());
    for (final result in [standard, inheritance]) {
      expect(result.status, KrOwnedScoreStatus.available);
      expect(result.bounds, (lower: 0, upper: 3));
      expect(result.shared, isTrue);
      expect(result.rank, isNull);
      expect(result.qualification, 'unverified');
      expect(result.packageBatch, isNot(result.inventoryBatch));
    }
    expect(standard.captureKey, _key('a'));
    expect(inheritance.captureKey, _key('b'));
    expect(standard.inventoryBatch, 'inventory-A');
    expect(inheritance.inventoryBatch, 'inventory-B');
    expect(assessment.lookup(KrHandoffSourceSnapshot.fromFiles(_capture('other'))).bounds, (lower: 28.5, upper: 32));
    expect(assessment.lookup(KrHandoffSourceSnapshot.fromFiles(_capture('zero'))).bounds, (lower: 0, upper: 0));
    expect(assessment.lookup(KrHandoffSourceSnapshot.fromFiles(_capture('tiny'))).bounds, (lower: 1e-7, upper: 1e-7));
    final unavailable = assessment.lookup(
      KrHandoffSourceSnapshot.fromFiles(_capture('unavailable', layout: 'InheritanceOnly')),
    );
    expect(unavailable.status, KrOwnedScoreStatus.unavailable);
    expect(unavailable.bounds, isNull);
    expect(
      assessment.lookup(KrHandoffSourceSnapshot.fromFiles(_capture('not-covered'))).status,
      KrOwnedScoreStatus.notCovered,
    );
    for (final name in files.keys) {
      expect(_fixture(name), files[name]);
    }
  });

  test('source changes and legacy gaps cannot join by name, layout or partial pins', () {
    final assessment = _read();
    final original = _capture('standard', portrait: true);
    for (final name in original.keys) {
      final changed = {
        ...original,
        name: [...original[name]!, 32],
      };
      expect(assessment.lookup(KrHandoffSourceSnapshot.fromFiles(changed)).status, KrOwnedScoreStatus.unboundSnapshot);
    }
    final noPortrait = {...original}..remove('trainee.jpg');
    expect(assessment.lookup(KrHandoffSourceSnapshot.fromFiles(noPortrait)).status, KrOwnedScoreStatus.unboundSnapshot);
    expect(() => KrHandoffSourceSnapshot.fromFiles({...original}..remove('prediction.json')), throwsFormatException);
    expect(
      () => KrHandoffSourceSnapshot.fromFiles(_capture('friend', layout: 'FriendInheritance')),
      throwsFormatException,
    );
    expect(assessment.lookup(KrHandoffSourceSnapshot.fromFiles(_capture('same-name-new-capture'))).bounds, isNull);
  });

  test('producer conflicts and contradictory rows withhold bindings while identical repeats dedupe', () {
    final index = _json('binding-index.json');
    final rows = index['bindings'] as List;
    rows.add({...rows.first as Map});
    final deduped = _read(index: utf8.encode(jsonEncode(index)));
    expect(deduped.lookup(_standard()).status, KrOwnedScoreStatus.available);
    final conflict = deduped.lookup(KrHandoffSourceSnapshot.fromFiles(_capture('conflict')));
    expect(conflict.status, KrOwnedScoreStatus.conflictingBinding);
    expect(conflict.bounds, isNull);

    rows.add({...rows.first as Map, 'capture_key': _key('c')});
    final inconsistent = _read(index: utf8.encode(jsonEncode(index)));
    expect(inconsistent.lookup(_standard()).status, KrOwnedScoreStatus.conflictingBinding);
    expect(inconsistent.lookup(_inheritance()).status, KrOwnedScoreStatus.available);
    expect(
      () =>
          KrOwnedBindingIndex.read(utf8.encode('{"schema_version":1,"schema_version":1,"bindings":[],"conflicts":[]}')),
      throwsFormatException,
    );
  });

  test('invalid, absent and conflict intervals are withheld independently of qualification', () {
    for (final (lower, upper) in <(Object?, Object?)>[
      (30, 3),
      ('0', 3),
      (-1, 0),
      (1, null),
      (false, 10),
      (null, null),
    ]) {
      final report = _reportWith((data) {
        data['entries'][0]['score_lower'] = lower;
        data['entries'][0]['score_upper'] = upper;
      });
      final reader = _read(report: report);
      final result = reader.lookup(_standard());
      expect(
        result.status,
        lower == null && upper == null ? KrOwnedScoreStatus.missingBounds : KrOwnedScoreStatus.invalidBounds,
      );
      expect(result.bounds, isNull);
      expect(reader.lookup(KrHandoffSourceSnapshot.fromFiles(_capture('other'))).bounds, (lower: 28.5, upper: 32));
    }
    final conflict = _read(
      report: _reportWith((data) => data['entries'][0]['policy_status'] = 'conflict'),
    ).lookup(_standard());
    expect(conflict.status, KrOwnedScoreStatus.unavailable);
    expect(conflict.bounds, isNull);
    final guarded = _read(
      report: _reportWith((data) => data['entries'][0]['source_guards'] = ['same_character_parent']),
    ).lookup(_standard());
    expect(guarded.sourceGuards, ['same_character_parent']);
    expect(guarded.rank, isNull);
    expect(guarded.bounds, (lower: 0, upper: 3));
  });

  test('rejects incompatible context, partial reports, stale pins and inconsistent inventories', () {
    for (final (field, replacement) in <(String, Object)>[
      ('source_kind', 'rental_snapshot'),
      ('course_id', 10808),
      ('event', 'unknown'),
      ('target', 113201),
      ('style', 'pace'),
      ('purpose', 'other'),
      ('role', 'pair'),
      ('build', 'other'),
      ('policy', 'kr-kyoto-engine1-loves-only-you-runner-v8'),
    ]) {
      expect(() => _read(report: _reportWith((data) => data[field] = replacement)), throwsFormatException);
    }
    expect(() => _read(report: _reportWith((data) => data.remove('entries'))), throwsFormatException);
    expect(() => _read(report: _reportWith((data) => data['entries'].removeLast())), throwsFormatException);
    expect(() => _read(report: _reportWith((data) => data['unavailable'].clear())), throwsFormatException);
    expect(
      () => _read(report: _reportWith((data) => data['inventory']['coverage']['captures'] = 5)),
      throwsFormatException,
    );
    expect(
      () => _read(report: _reportWith((data) => data['inventory']['coverage']['complete'] = true)),
      throwsFormatException,
    );
    expect(() => _read(report: _reportWith((data) => data['input_sha256'] = 'a' * 64)), throwsFormatException);
    expect(
      () => _read(
        report: _reportWith((data) => data['entries'][0]['provenance']['observations'][1]['batch_id'] = 'package-A'),
      ),
      throwsFormatException,
    );
    expect(
      () => _read(
        report: _reportWith((data) => data['entries'][0]['provenance']['observations'][1]['capture_key'] = _key('c')),
      ),
      throwsFormatException,
    );
    final modifiedWithoutNewId = utf8.decode(_fixture('assessment.json')).replaceFirst('28.5', '28.6');
    expect(() => _read(report: utf8.encode(modifiedWithoutNewId)), throwsFormatException);
    for (final receipt in <List<int>?>[
      null,
      [..._fixture('inventory-receipt.json'), 32],
    ]) {
      expect(
        () => KrOwnedAssessmentReader.read(
          reportBytes: _fixture('assessment.json'),
          inventoryReceiptBytes: receipt,
          bindings: KrOwnedBindingIndex.read(_fixture('binding-index.json')),
          context: _context,
        ),
        throwsFormatException,
      );
    }
  });

  test('legacy planned inventory uses its own plan pin and retains exact observations', () {
    final report = _reportWith((data) {
      final inventory = data['inventory'] as Map<String, dynamic>;
      inventory.remove('evaluation_lookup');
      inventory['plan_sha256'] = 'b' * 64; // Replay plan, not the inventory creation plan.
      final sources = inventory['sources'] as Map<String, dynamic>;
      for (final source in sources.values) {
        (source as Map).remove('evaluation_lookup_sha256');
      }
      data['evidence_sha256'] = _pin(utf8.encode(jsonEncode(_sorted(sources))));
    });
    expect(_read(report: report).lookup(_inheritance()).bounds, (lower: 0, upper: 3));
    expect(() => _read(report: _reportWith((data) => data['evidence_sha256'] = 'b' * 64)), throwsFormatException);
    expect(
      () => _read(
        report: _reportWith((data) {
          final sources = data['inventory']['sources'];
          sources['inventory-B']['evaluation_lookup_sha256'] = 'b' * 64;
          data['evidence_sha256'] = _pin(utf8.encode(jsonEncode(_sorted(sources))));
        }),
      ),
      throwsFormatException,
    );
  });

  test('direct Gentildonna report needs its own selected input pin and exact capture key', () {
    final sourcePin = 'a' * 64;
    List<int> directReport(String unavailableKey) => _reportWith((data) {
      data
        ..remove('inventory')
        ..addAll({
          'target': '111601',
          'style': 'pace',
          'build': 'gentildonna-pace',
          'policy': 'kr-kyoto-engine1-gentildonna-runner-v2',
          'input_sha256': sourcePin,
          'master_id': _key('master'),
          'master_source_sha256': 'b' * 64,
          'mapping_id': _key('mapping'),
          'mapping_namespace': 'fixture@1',
          'evidence_sha256': null,
          'entries': [
            {
              ...data['entries'][0] as Map,
              'provenance': {'capture_key': _key('a')},
            },
          ],
          'shortlist': [],
          'unavailable': [
            {'state': 'unavailable', 'capture_key': unavailableKey, 'entry_index': 0},
            {'state': 'unavailable', 'capture_key': unavailableKey, 'entry_index': 2},
          ],
        });
    });
    final direct = directReport(_key('unavailable'));
    KrOwnedAssessmentReader load(String? pin, {String? reportPin, List<int>? report}) => KrOwnedAssessmentReader.read(
      reportBytes: report ?? direct,
      bindings: KrOwnedBindingIndex.read(_fixture('binding-index.json')),
      context: KrOwnedAssessmentContext.gentildonnaV2,
      expectedInputSha256: pin,
      expectedReportSha256: reportPin,
    );
    final assessment = load(sourcePin, reportPin: _pin(direct));
    expect(assessment.lookup(_standard()).bounds, (lower: 0, upper: 3));
    expect(assessment.lookup(_standard()).shared, isFalse);
    expect(assessment.lookup(_inheritance()).status, KrOwnedScoreStatus.notCovered);
    final repeatedUnavailable = KrHandoffSourceSnapshot.fromFiles(_capture('unavailable', layout: 'InheritanceOnly'));
    expect(assessment.lookup(repeatedUnavailable).status, KrOwnedScoreStatus.unavailable);
    expect(assessment.lookup(repeatedUnavailable).bounds, isNull);
    expect(() => load(sourcePin, report: directReport(_key('a'))), throwsFormatException);
    expect(() => load(null), throwsFormatException);
    expect(() => load('b' * 64), throwsFormatException);
    expect(() => load(sourcePin, reportPin: 'b' * 64), throwsFormatException);
  });
}
