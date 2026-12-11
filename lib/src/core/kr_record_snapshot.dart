import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// The JSON projection and the digest are both taken from the same record bytes.
class KrRecordSnapshot {
  KrRecordSnapshot._(this.digest, this.record);

  static Future<KrRecordSnapshot> read(String path, String expectedDigest) async {
    final bytes = await File(path).readAsBytes();
    final digest = sha256.convert(bytes).toString();
    if (digest != expectedDigest) throw const FormatException('The capture record changed during inspection.');
    final record = jsonDecode(utf8.decode(bytes));
    if (record is! Map<String, dynamic>) throw const FormatException('JSON 객체가 필요합니다.');
    return KrRecordSnapshot._(digest, record);
  }

  final String digest;
  final Map<String, dynamic> record;

  Map<String, Object>? get proof {
    final equivalent = krInheritanceEquivalenceDigest(record);
    if (equivalent == null) return null;
    return {'version': 1, 'record_sha256': digest, 'equivalence_sha256': equivalent};
  }
}

/// V1 compares the complete JSON tree, with sorted keys and only the three
/// inheritance metadata members omitted. Other fields, including unknown
/// fields and array order, stay bound.
String? krInheritanceEquivalenceDigest(Map<String, dynamic> record) {
  final metadata = record['metadata'];
  if (metadata is! Map<String, dynamic>) return null;
  final id = metadata['record_id'];
  if (id is! Map<String, dynamic> ||
      id['self'] is! String ||
      (id['parent1'] != null && id['parent1'] is! String) ||
      (id['parent2'] != null && id['parent2'] is! String) ||
      (metadata['relation_bonus'] != null && metadata['relation_bonus'] is! int)) {
    return null;
  }
  final recordId = Map.of(id)
    ..remove('parent1')
    ..remove('parent2');
  final boundMetadata = {...metadata, 'record_id': recordId}..remove('relation_bonus');
  try {
    final canon = _sortedJson({...record, 'metadata': boundMetadata});
    return sha256.convert(utf8.encode(jsonEncode(canon))).toString();
  } on FormatException {
    return null;
  }
}

Object? _sortedJson(Object? value) {
  if (value is Map) {
    return {for (final key in value.keys.cast<String>().toList()..sort()) key: _sortedJson(value[key])};
  }
  if (value is List) return value.map(_sortedJson).toList();
  // Stay within the numeric range represented exactly for integers by both
  // the Dart verifier and the producers' JSON readers.
  if (value is num && (!value.isFinite || value < -9007199254740991 || value > 9007199254740991)) {
    throw const FormatException('Record number exceeds the equivalence proof range.');
  }
  return value;
}
