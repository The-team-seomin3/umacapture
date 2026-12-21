import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '/src/core/campaign_queue_io.dart';
import '/src/core/kr_command_transport.dart';
import '/src/core/providers.dart';
import '/src/core/version_check.dart';

/// Only started by a green white-factor column. A missing link stays unknown.
final greenSkillIconsProvider = FutureProvider<Map<int, bool>>((ref) async {
  final (python, master, pin, module) = ref.watch(
    campaignQueueProvider.select((queue) {
      final c = queue.config;
      return (c['python'], c['master'], c['master_sha256']?.toLowerCase(), c['module']);
    }),
  );
  if (python == null ||
      python.isEmpty ||
      master == null ||
      master.isEmpty ||
      pin == null ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(pin) ||
      module == null) {
    return {};
  }
  final infoFuture = ref.watch(pathInfoLoader.future);
  final version = ref.watch(moduleVersionLoader.future);
  final transport = LocalKrCommandTransport();
  ref.onDispose(transport.cancel);
  final paths = await infoFuture;
  await version;
  if (!ref.mounted || !p.equals(p.normalize(p.absolute(module)), p.normalize(p.absolute(paths.modulesDir.path)))) {
    return {};
  }
  final script = p.join(paths.executableDir.path, 'tool', 'kr_campaign_ocr', 'green_factor_catalog.py');
  final output = await transport.execute(python, ['-B', script, '--master', master, '--master-sha256', pin]);
  if (output.exitCode != 0) throw const FormatException('한국 스킬 목록을 확인할 수 없습니다.');
  return linkSkillIcons(await paths.modulesDir.filePath('skill_info.json').readAsString(), output.stdout, pin);
});

/// Skill SIDs in the installed factor module are distinct from KR game IDs.
Map<int, bool> linkSkillIcons(String skills, String report, String pin) {
  final data = jsonDecode(report) as Map;
  if (data['version'] != 1 || data['master_sha256'] != pin) throw const FormatException('한국 스킬 목록 불일치');
  final known = Set<int>.from(data['known'] as List);
  final green = Set<int>.from(data['green'] as List);
  if (!known.containsAll(green)) throw const FormatException('잘못된 스킬 목록');
  final seen = <int>{};
  final result = <int, bool>{};
  for (final row in jsonDecode(skills) as List) {
    final sid = row['sid'] as int;
    final gid = row['gid'];
    if (!seen.add(sid)) {
      result.remove(sid);
    } else if (gid is int && known.contains(gid)) {
      result[sid] = green.contains(gid);
    }
  }
  return result;
}
