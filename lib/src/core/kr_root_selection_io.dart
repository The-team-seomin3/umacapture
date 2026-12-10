import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

const bootstrapFileName = 'data_root.json';
const dataRootOverrideEnvVar = 'UMACAPTURE_DATA_ROOT';
const koreanBootstrapFileName = 'data_root_kr.json';
const koreanDefaultDataDirName = 'kr-factor-app';
const koreanDataRootEnvVar = 'UMACAPTURE_KR_DATA_ROOT';

/// Selects the same root for the desktop app and the read-only prepare verifier.
({String configured, bool createDefault}) selectKoreanDataRoot(
  Directory supportDirectory,
  Map<String, String> environment,
) {
  final override = environment[koreanDataRootEnvVar];
  if (override != null && override.trim().isNotEmpty) {
    return (configured: override, createDefault: false);
  }
  final file = File(p.join(supportDirectory.path, koreanBootstrapFileName));
  if (!file.existsSync()) {
    return (configured: p.join(supportDirectory.path, koreanDefaultDataDirName), createDefault: true);
  }
  final value = jsonDecode(file.readAsStringSync());
  if (value is! Map ||
      value['version'] != 1 ||
      value['data_root'] is! String ||
      (value['data_root'] as String).trim().isEmpty) {
    throw const FormatException('KR 데이터 경로 설정 형식이 올바르지 않습니다.');
  }
  return (configured: value['data_root'] as String, createDefault: false);
}

void checkKoreanRootOverlap(
  String actual,
  Directory supportDirectory,
  Directory documentsDirectory,
  Map<String, String> environment,
) {
  final jpSupport = Directory(p.join(supportDirectory.parent.path, 'umacapture'));
  final protected = <String>[
    p.join(documentsDirectory.path, 'umacapture'),
    jpSupport.path,
    p.join(jpSupport.path, 'modules'),
    p.join(supportDirectory.path, 'modules'),
  ];
  final jpEnv = environment[dataRootOverrideEnvVar];
  if (jpEnv != null && jpEnv.trim().isNotEmpty) protected.add(jpEnv);
  final jpFile = File(p.join(jpSupport.path, bootstrapFileName));
  if (jpFile.existsSync()) {
    final jp = jsonDecode(jpFile.readAsStringSync());
    if (jp is Map && jp['data_root'] is String) protected.add(jp['data_root'] as String);
  }
  for (final source in protected) {
    if (!p.isAbsolute(source)) continue;
    final target = Directory(source).existsSync() ? Directory(source).resolveSymbolicLinksSync() : p.normalize(source);
    if (pathsOverlap(actual, target)) {
      throw const FormatException('KR 데이터 경로가 JP 저장소와 겹칩니다. 별도 폴더를 선택하세요.');
    }
  }
}

bool pathsOverlap(String a, String b) => p.equals(a, b) || p.isWithin(a, b) || p.isWithin(b, a);
