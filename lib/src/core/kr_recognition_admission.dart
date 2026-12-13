import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '/src/core/kr_record_snapshot.dart';
import '/src/core/path_entity.dart';
import '/src/core/utils.dart';

/// Reserve the original before the synchronous inheritance write. A partial pair
/// deliberately blocks handoff. Evidence failure must never skip normal storage.
void Function()? beginKrAdmission(DirectoryPath evidence, FilePath record, Uint8List intended) {
  try {
    final receipt = evidence.filePath('recognition-provenance.json').toFile();
    if (!receipt.existsSync() || evidence.toDirectory().listSync().length != 1) return null;
    final receiptBytes = receipt.readAsBytesSync();
    final binding = jsonDecode(utf8.decode(receiptBytes)) as Map<String, dynamic>;
    final native = record.readAsBytesSync();
    final original = jsonDecode(utf8.decode(native)) as Map<String, dynamic>;
    final admitted = jsonDecode(utf8.decode(intended)) as Map<String, dynamic>;
    final before = original['metadata']['record_id'];
    final after = admitted['metadata']['record_id'];
    final proof = krInheritanceEquivalenceDigest(original);
    if (binding['schema_version'] != 1 ||
        binding['record_id'] != evidence.name ||
        before['self'] != evidence.name ||
        before['parent1'] != null ||
        before['parent2'] != null ||
        (after['parent1'] == null && after['parent2'] == null) ||
        binding['record_sha256'] != sha256.convert(native).toString() ||
        proof == null ||
        proof != krInheritanceEquivalenceDigest(admitted)) {
      return null;
    }

    final saved = evidence.filePath('native-record.json').toFile();
    saved.createSync(exclusive: true);
    saved.writeAsBytesSync(native, flush: true);
    return () {
      try {
        final persisted = record.readAsBytesSync();
        if (!listEquals(persisted, intended) || !listEquals(receipt.readAsBytesSync(), receiptBytes)) return;
        final confirmation = evidence.filePath('admission.json').toFile();
        confirmation.createSync(exclusive: true);
        confirmation.writeAsStringSync(
          jsonEncode({
            'schema_version': 1,
            'receipt_sha256': sha256.convert(receiptBytes).toString(),
            'admitted_sha256': sha256.convert(persisted).toString(),
          }),
          flush: true,
        );
      } on FileSystemException {
        logger.w('KR admission evidence incomplete.');
      }
    };
  } catch (_) {
    logger.w('KR admission evidence unavailable.');
    return null;
  }
}
