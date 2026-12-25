import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:path/path.dart' as p;

import '/src/chara_detail/green_skill_projection.dart';
import '/src/chara_detail/kr_raw_evidence.dart';
import '/src/core/skill_image_runtime_io.dart';

class GreenSkillRuntime extends SkillImageRuntime<GreenSkillProjection> {
  const GreenSkillRuntime({
    required super.python,
    required super.reader,
    required super.model,
    required super.cacheDirectory,
    required this.master,
    required this.masterSha256,
    super.transport,
  });

  final String master;
  final String masterSha256;

  @override
  Map<String, String> get additionalInputs => {'master': master};
  @override
  void checkConfiguration() {
    if (master.trim().isEmpty || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(masterSha256)) {
      throw const FormatException('한국 원본 마스터 경로와 SHA-256을 확인하세요.');
    }
  }

  @override
  void checkBinding(Map<String, String> binding) {
    if (binding['master'] != masterSha256.toLowerCase()) throw const FormatException('한국 원본 마스터 해시 불일치');
  }

  @override
  File reportFile(String output) => File(p.join(output, 'green-skill-review.json'));
  @override
  List<String> readerArguments(String directory, String output) => [
    '--capture-dir',
    directory,
    '--kr-master',
    master,
    '--master-sha256',
    masterSha256.toLowerCase(),
    '--model',
    model,
    '--output-dir',
    output,
  ];

  @override
  GreenSkillProjection parseReport(
    List<int> bytes,
    Map native,
    Map<String, String> binding,
    Object? exit, {
    KrNumericGeometry? numericGeometry,
  }) {
    final report = jsonDecode(utf8.decode(bytes));
    final source = {
      for (final name in ['record.json', 'prediction.json', 'skill.png']) name: binding[name],
    };
    if (report is! Map ||
        report['schema_version'] is! int ||
        report['schema_version'] != 1 ||
        !const DeepCollectionEquality().equals(report['source_sha256'], source) ||
        report['kr_master_sha256'] != binding['master'] ||
        report['model_sha256'] != binding['model'] ||
        report['coverage_complete'] is! bool ||
        (exit != 0 && exit != 2)) {
      throw const FormatException('녹색 스킬 판독 근거 또는 버전 불일치');
    }
    final entries = report['positions'];
    final skills = native['skills'];
    if (entries is! List || skills is! List || entries.length != skills.length) {
      throw const FormatException('스킬 위치 개수 불일치');
    }
    final nativeSkillIds = <int>[];
    for (final skill in skills) {
      if (skill is! Map || skill['id'] is! int) throw const FormatException('원본 스킬 ID 불일치');
      nativeSkillIds.add(skill['id'] as int);
    }
    final positions = <GreenSkillPosition>[];
    for (final (index, row) in entries.indexed) {
      if (row is! Map ||
          row['index'] is! int ||
          row['index'] != index ||
          !row.containsKey('name') ||
          !row.containsKey('skill_id')) {
        throw const FormatException('잘못된 녹색 스킬 위치');
      }
      final category = switch (row['category']) {
        'green' => GreenSkillCategory.green,
        'non_green' => GreenSkillCategory.nonGreen,
        'unknown' => GreenSkillCategory.unknown,
        _ => throw const FormatException('잘못된 스킬 분류'),
      };
      final id = row['skill_id'];
      final name = row['name'];
      if ((id != null || name != null) &&
          (category != GreenSkillCategory.green || id is! int || id <= 0 || name is! String || name.trim().isEmpty)) {
        throw const FormatException('잘못된 녹색 스킬 식별 결과');
      }
      positions.add(GreenSkillPosition(category: category, skillId: id as int?, name: name as String?));
    }
    final result = GreenSkillProjection(
      positions: List.unmodifiable(positions),
      raw: krGreenEvidence(entries, binding['skill.png']!),
      nativeSkillIds: List.unmodifiable(nativeSkillIds),
      coverageComplete: report['coverage_complete'] as bool,
    );
    if (result.complete != (exit == 0)) throw const FormatException('녹색 스킬 판독 완료 상태 불일치');
    return result;
  }
}
