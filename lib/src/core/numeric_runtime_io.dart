import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:path/path.dart' as p;

import '/src/chara_detail/numeric_projection.dart';
import '/src/chara_detail/kr_raw_evidence.dart';
import '/src/core/skill_image_runtime_io.dart';

const _sources = ['record.json', 'prediction.json', 'skill.png'];
const _fields = ['evaluation_value', 'speed', 'stamina', 'power', 'guts', 'intelligence'];
const _equal = DeepCollectionEquality();

class NumericRuntime extends SkillImageRuntime<NumericProjection> {
  const NumericRuntime({
    required super.python,
    required super.reader,
    required super.model,
    required super.cacheDirectory,
    super.transport,
  });

  @override
  File reportFile(String output) => File(p.join(output, 'numeric-review.json'));

  @override
  List<String> readerArguments(String directory, String output) => [
    '--capture',
    directory,
    '--model',
    model,
    '--output',
    output,
  ];

  @override
  bool get includeNumericGeometry => true;

  @override
  NumericProjection parseReport(
    List<int> bytes,
    Map native,
    Map<String, String> binding,
    Object? exit, {
    KrNumericGeometry? numericGeometry,
  }) {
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
      raw: switch (binding['skill.png']) {
        final digest? => krNumericEvidence(report['fields'] as Map, digest, numericGeometry),
        null => null,
      },
    );
    if (result.complete != report['complete']) throw const FormatException('수치 판독 완료 상태 불일치');
    return result;
  }
}
