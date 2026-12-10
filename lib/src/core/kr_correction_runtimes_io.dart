import 'package:path/path.dart' as p;

import '/src/core/campaign_runtime_io.dart';
import '/src/core/green_skill_runtime_io.dart';
import '/src/core/kr_command_transport.dart';
import '/src/core/kr_correction_paths.dart';
import '/src/core/numeric_runtime_io.dart';

/// Construct the same per-reader settings and bindings on both entry points.
class KrCorrectionRuntimes {
  const KrCorrectionRuntimes(this.paths, this.config, {this.transport});

  final KrCorrectionPaths paths;
  final Map<String, String> config;
  final KrCommandTransport? transport;

  CampaignRuntime campaign() {
    for (final key in krCorrectionSettingKeys) {
      if ((config[key] ?? '').isEmpty) throw FormatException('캠페인 보정 설정 필요 ($key)');
    }
    // Campaign SIDs must refer to the module that is loaded by the grid.
    if (!p.equals(p.normalize(p.absolute(config['module']!)), p.normalize(p.absolute(paths.modulesDirectory)))) {
      throw const FormatException('현재 KR 앱의 modules 폴더를 선택하세요.');
    }
    return CampaignRuntime(
      python: config['python']!,
      reader: paths.toolScript(KrCorrectionReader.campaign),
      master: config['master']!,
      masterSha256: config['master_sha256']!,
      model: config['model']!,
      module: config['module']!,
      config: config['config']!,
      cacheDirectory: paths.resultsPath(KrCorrectionReader.campaign),
      transport: transport,
    );
  }

  NumericRuntime numeric() {
    for (final key in ['python', 'model']) {
      if ((config[key] ?? '').isEmpty) throw FormatException('평가점·스탯 보정 설정 필요 ($key)');
    }
    return NumericRuntime(
      python: config['python']!,
      reader: paths.toolScript(KrCorrectionReader.numeric),
      model: config['model']!,
      cacheDirectory: paths.resultsPath(KrCorrectionReader.numeric),
      transport: transport,
    );
  }

  GreenSkillRuntime greenSkills() {
    for (final key in ['python', 'model', 'master', 'master_sha256']) {
      if ((config[key] ?? '').isEmpty) throw FormatException('녹색 스킬 보정 설정 필요 ($key)');
    }
    return GreenSkillRuntime(
      python: config['python']!,
      reader: paths.toolScript(KrCorrectionReader.greenSkills),
      model: config['model']!,
      master: config['master']!,
      masterSha256: config['master_sha256']!,
      cacheDirectory: paths.resultsPath(KrCorrectionReader.greenSkills),
      transport: transport,
    );
  }
}
