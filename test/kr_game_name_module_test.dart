import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:umacapture/src/chara_detail/spec/loader.dart';
import 'package:umacapture/src/core/path_entity.dart';
import 'package:umacapture/src/core/providers.dart';
import 'package:umacapture/src/core/version_check.dart';

void main() {
  test('a known revision with different label bytes cannot enable either KR name group', () async {
    final directory = await Directory.systemTemp.createTemp('kr-name-bytes-');
    addTearDown(() => directory.delete(recursive: true));
    final modules = await Directory('${directory.path}/modules').create();
    await File('${modules.path}/labels.json').writeAsString('{}');
    final root = DirectoryPath(directory.path);
    final date = DateTime.utc(2026, 11, 30, 2);
    final container = ProviderContainer.test(
      overrides: [
        moduleVersionLoader.overrideWith((ref) async => ModuleVersion(recognizerVersion: date, minimumVersion: date)),
        pathInfoLoader.overrideWith(
          (ref) async =>
              PathInfo(documentDir: root, supportDir: root, executableDir: root, downloadDir: root, dataRoot: root),
        ),
      ],
    );
    for (final group in GameNameGroup.values) {
      expect(await container.read(gameNameModuleCompatible(group).future), isFalse);
    }
  });
}
