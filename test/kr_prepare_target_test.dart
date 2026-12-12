import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:umacapture/src/core/kr_prepare_target_io.dart';
import 'package:umacapture/src/core/kr_root_selection_io.dart';

void main() {
  late Directory temp;
  late String package;
  late String root;
  late Directory support;
  late Directory documents;
  late String executable;
  late List<Map<String, Object>> files;

  File file(String base, String relative, String contents) {
    final target = File(p.joinAll([base, ...relative.split('/')]));
    target.parent.createSync(recursive: true);
    return target..writeAsStringSync(contents);
  }

  void manifest({String variant = 'kr'}) => file(
    package,
    'build-manifest.json',
    jsonEncode({
      'variant': variant,
      'executable': 'umacapture_kr.exe',
      'prepare_executable': 'umacapture_kr_prepare.exe',
      'version': '0.0.0',
      'source_head': List.filled(40, 'c').join(),
      'files': files,
    }),
  );

  Future<KrPrepareTarget> verify({String? candidate, String? launched, Map<String, String>? environment}) =>
      inspectKrPrepareTarget(
        package,
        candidate ?? root,
        executablePath: launched ?? executable,
        supportDirectory: support,
        documentsDirectory: documents,
        environment: environment ?? {},
      );

  setUp(() {
    temp = Directory.systemTemp.createTempSync('kr-verify-');
    package = p.join(temp.path, 'package');
    root = p.join(temp.path, 'fixture');
    support = Directory(p.join(temp.path, 'roaming', 'umasagashi', 'umacapture Korean Factor OCR'));
    documents = Directory(p.join(temp.path, 'documents'))..createSync();
    file(support.path, koreanBootstrapFileName, jsonEncode({'version': 1, 'data_root': root}));
    file(root, 'storage/kr_campaign/queue.json', '{"version":1}');
    Directory(p.joinAll([root, 'storage', 'chara_detail', 'active'])).createSync(recursive: true);
    Directory(p.join(root, 'modules')).createSync();
    files = [
      for (final name in [
        'umacapture_kr.exe',
        'umacapture_kr_prepare.exe',
        'data/app.so',
        'flutter_windows.dll',
        'tool/kr_campaign_ocr/kr_campaign.py',
        'tool/kr_campaign_ocr/fields.py',
        'tool/kr_campaign_ocr/races.py',
        'tool/kr_campaign_ocr/strategy.py',
        'tool/kr_campaign_ocr/scenario_aliases.v1.json',
        'tool/kr_factor_ocr/kr_factor_ocr.py',
        'tool/kr_numeric_ocr/kr_numeric.py',
        'tool/kr_green_skill_ocr/read_green_skills.py',
      ])
        {
          'path': name,
          'sha256': sha256.convert(file(package, name, name).readAsBytesSync()).toString(),
          'bytes': name.length,
        },
    ];
    manifest();
    executable = p.join(package, 'umacapture_kr_prepare.exe');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test(
    'Windows prepare executable reaches read-only preflight with signal handlers installed',
    () async {
      // Use the Dart SDK bundled with the Flutter tester running this suite.
      final cache = p.join(p.dirname(Platform.resolvedExecutable), '..', '..', '..');
      final dart = p.normalize(p.join(cache, 'dart-sdk', 'bin', 'dart.exe'));
      final compile = await Process.run(dart, ['compile', 'exe', 'tool/kr_prepare.dart', '-o', executable]);
      expect(compile.exitCode, 0, reason: '${compile.stdout}\n${compile.stderr}');

      final compiled = File(executable);
      files.singleWhere((entry) => entry['path'] == 'umacapture_kr_prepare.exe')
        ..['sha256'] = (await sha256.bind(compiled.openRead()).first).toString()
        ..['bytes'] = await compiled.length();
      manifest();
      File(p.join(root, 'storage', 'kr_campaign', 'queue.json')).deleteSync();

      final result = await Process.run(
        executable,
        ['preflight', '--package', package, '--data-root', root, '--json'],
        environment: {koreanDataRootEnvVar: root},
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stderr, isNot(contains('SIGTERM')));
      final plan = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(plan['target']['data_root'], Directory(root).resolveSymbolicLinksSync());
      expect(plan['plan_digest'], matches(r'^[a-f0-9]{64}$'));
      expect(plan['pairs'], isEmpty);
    },
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('reads the exact package and selected root without creating a file', () async {
    List<String> inventory() => (temp.listSync(recursive: true).map((entry) => entry.path).toList()..sort());
    final before = inventory();
    final target = await verify();
    // The command accepts the caller's spelling and returns the physical root.
    final resolvedRoot = Directory(root).resolveSymbolicLinksSync();
    expect(target.dataRoot, resolvedRoot);
    expect(target.queuePath, p.joinAll([resolvedRoot, 'storage', 'kr_campaign', 'queue.json']));
    expect(target.executableSha256, files.first['sha256']);
    expect(inventory(), before);
    final other = Directory(p.join(temp.path, 'other'))..createSync();
    await expectLater(verify(candidate: other.path), throwsFormatException);
    await expectLater(verify(environment: {koreanDataRootEnvVar: other.path}), throwsFormatException);
  });

  test('refuses a different runner, JP package, unlisted package file and modified helper', () async {
    final other = file(temp.path, 'other/umacapture_kr_prepare.exe', 'other build');
    await expectLater(verify(launched: other.path), throwsFormatException);
    manifest(variant: 'jp');
    await expectLater(verify(), throwsFormatException);
    manifest();
    final extra = file(package, 'extra.dll', 'unexpected');
    await expectLater(verify(), throwsFormatException);
    extra.deleteSync();
    file(package, 'tool/kr_numeric_ocr/kr_numeric.py', 'different source');
    await expectLater(verify(), throwsFormatException);
  });

  test('refuses a JP override and a pending record-store journal', () async {
    file(p.join(support.parent.path, 'umacapture'), bootstrapFileName, jsonEncode({'version': 1, 'data_root': root}));
    await expectLater(verify(), throwsFormatException);
    File(p.join(support.parent.path, 'umacapture', bootstrapFileName)).deleteSync();
    final journal = Directory(p.joinAll([root, 'storage', 'chara_detail', '.umacapture-write-transactions', 'v1']));
    journal.createSync(recursive: true);
    await verify();
    file(journal.path, 'slot/manifest.json', '{}');
    await expectLater(verify(), throwsFormatException);
  });

  test('refuses a linked results root', () async {
    final external = Directory(p.join(temp.path, 'other'))..createSync();
    Link(p.joinAll([root, 'storage', 'kr_campaign', 'numeric-results'])).createSync(external.path);
    await expectLater(verify(), throwsFormatException);
  }, skip: Platform.isWindows ? 'Creating links is privilege-dependent on Windows' : false);
}
