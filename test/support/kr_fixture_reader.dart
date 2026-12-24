import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/core/kr_command_transport.dart';
import 'package:umacapture/src/core/kr_correction_paths.dart';

const _stats = ['speed', 'stamina', 'power', 'guts', 'intelligence'];

String _hash(String path) => sha256.convert(File(path).readAsBytesSync()).toString();

/// Writes synthetic reader output against the actual test input hashes.
class KrFixtureReader implements KrCommandTransport {
  final calls = <String>[];
  Future<void> Function(String record, String reader)? onCall;
  var killed = false;
  final completeCampaignIds = <String>{};
  final partialPairs = <String>{};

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
    final pair = '$id/${reader.label}';
    calls.add(pair);
    final partial = reader == KrCorrectionReader.campaign
        ? !completeCampaignIds.contains(id)
        : partialPairs.contains(pair);
    final native = jsonDecode(File(p.join(capture, 'record.json')).readAsStringSync()) as Map<String, dynamic>;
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
        final races = (native['races'] as List).cast<Map<String, dynamic>>();
        final titles = jsonDecode(File(p.join(module, 'race_title_info.json')).readAsStringSync()) as List;
        final correctedRaces = [
          for (final (index, race) in races.indexed) {...race, 'title': titles[index]['sid']},
        ];
        final g1Wins = races.indexed
            .where((entry) => entry.$2['position'] == 1 && (titles[entry.$1]['tags'] as List).contains('grade_g1'))
            .length;
        final report = <String, Object?>{
          'schema_version': 1,
          'complete': !partial,
          'fields': {
            'fans': {'status': 'resolved', 'value': 0},
            'scenario': {'status': 'resolved', 'value': 0},
            'trained_date': {'status': partial ? 'unresolved' : 'resolved', 'value': partial ? null : '2026/12/01'},
            'race_summary': {
              'status': 'resolved',
              'value': {'races': races.length, 'wins': races.where((race) => race['position'] == 1).length},
            },
          },
          'races': [
            for (final (index, race) in races.indexed)
              {
                'position': race['position'],
                'status': 'resolved',
                'grade': (titles[index]['tags'] as List).contains('grade_g1') ? 'G1' : 'G2',
                'title_sid': titles[index]['sid'],
                'title_gid': titles[index]['gid'],
              },
          ],
          'race_summary_matches': true,
          'known_g1_wins': g1Wins,
          'unclassified_wins': 0,
          'g1_wins': g1Wins,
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
        };
        if (native['metadata']['record_type'] == 'InheritanceOnly') {
          write('campaign-review.json', {
            'schema_version': 1,
            'record_type': 'InheritanceOnly',
            'complete': !partial,
            'inputs_sha256': report['inputs_sha256'],
            'fields': {
              'scenario': {
                'status': 'resolved',
                'value': 0,
                'evidence': [
                  {'role': 'value', 'text': '저장 시나리오 원문', 'score': 0},
                ],
              },
              'registration_date': {
                'status': partial ? 'unresolved' : 'resolved',
                'value': partial ? null : '2026/11/26',
                'evidence': [
                  {'role': 'value', 'text': '2026.11.26', 'score': 0.9},
                ],
              },
            },
          });
          break;
        }
        if (!partial) {
          final corrected = {
            ...native,
            'fans': 0,
            'scenario': {...native['scenario'] as Map, 'id': 0},
            'trained_date': '2026/12/01',
            'races': correctedRaces,
          };
          final derivative = File(p.join(output.path, 'record-kr-campaign.json'))
            ..writeAsStringSync(jsonEncode(corrected));
          report['derived_sha256'] = _hash(derivative.path);
        }
        write('campaign-review.json', report);
      case KrCorrectionReader.numeric:
        write('numeric-review.json', {
          'schema_version': 1,
          'complete': !partial,
          'inputs_sha256': {...sources, 'skill.png': _hash(p.join(capture, 'skill.png')), 'model': model},
          'fields': {
            for (final field in ['evaluation_value', ..._stats])
              field: {
                'status': partial && field == 'guts' ? 'unresolved' : 'resolved',
                'value': partial && field == 'guts' ? null : 10,
                'native': field == 'evaluation_value' ? native[field] : native['status'][field],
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
          'coverage_complete': !partial,
          'positions': [
            for (final (index, _) in (native['skills'] as List).indexed)
              {'index': index, 'category': 'non_green', 'skill_id': null, 'name': null},
          ],
        });
    }
    return (exitCode: partial ? 2 : 0, stdout: '', stderr: '');
  }
}
