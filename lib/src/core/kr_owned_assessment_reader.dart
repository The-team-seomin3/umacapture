import 'dart:convert';

import 'package:crypto/crypto.dart';

const _sourceFiles = {
  'record.json',
  'prediction.json',
  'factor.json',
  'factor.png',
  'skill.json',
  'skill.png',
  'campaign.json',
  'campaign.png',
};
final _sha = RegExp(r'^[0-9a-f]{64}$');
final _key = RegExp(r'^sha256:[0-9a-f]{64}$');
bool _isSha(Object? value) => value is String && _sha.hasMatch(value);
bool _isKey(Object? value) => value is String && _key.hasMatch(value);
String _digest(List<int> bytes) => sha256.convert(bytes).toString();

void _require(bool condition, String reason) {
  if (!condition) throw FormatException(reason);
}

Map<String, Object?> _object(Object? value, String reason) {
  if (value is! Map<String, Object?>) throw FormatException(reason);
  return value;
}

List<Object?> _list(Object? value, String reason) {
  if (value is! List<Object?>) throw FormatException(reason);
  return value;
}

/// Binds exactly the current capture bytes under the handoff snapshot contract.
final class KrHandoffSourceSnapshot {
  const KrHandoffSourceSnapshot._(this.sha256);

  final String sha256;

  factory KrHandoffSourceSnapshot.fromFiles(Map<String, List<int>> files) {
    _require(
      _sourceFiles.every((name) => files[name]?.isNotEmpty == true) &&
          files.keys.every((name) => _sourceFiles.contains(name) || name == 'trainee.jpg') &&
          (files['trainee.jpg']?.isNotEmpty ?? true),
      'Incomplete or unexpected handoff source files.',
    );
    final record = _JsonDocument(files['record.json']!).root;
    final metadata = _object(record['metadata'], 'Missing capture metadata.');
    final layout = metadata.containsKey('record_type') ? metadata['record_type'] : 'Standard';
    _require(
      metadata['format_version'] == '2.0.0' && (layout == 'Standard' || layout == 'InheritanceOnly'),
      'Unsupported owned capture format.',
    );
    // Match tool/kr_capture_handoff/identity.py encode(), including Python's
    // default separators and the terminal LF. The file names and hashes are ASCII.
    final names = files.keys.toList()..sort();
    final fields = names.map((name) => '${jsonEncode(name)}: "${_digest(files[name]!)}"').join(', ');
    return KrHandoffSourceSnapshot._(_digest(utf8.encode('{$fields}\n')));
  }
}

typedef _Binding = ({String captureKey, String packageBatch});

final class KrOwnedBindingIndex {
  KrOwnedBindingIndex._(this._bindings, this._conflicts);

  final Map<String, _Binding> _bindings;
  final Set<String> _conflicts;

  factory KrOwnedBindingIndex.read(List<int> bytes) {
    final root = _JsonDocument(bytes).root;
    _require(
      root.length == 3 && root['schema_version'] is int && root['schema_version'] == 1,
      'Unsupported binding index.',
    );
    final conflicts = <String>{
      for (final digest in _list(root['conflicts'], 'Missing binding conflicts.'))
        if (_isSha(digest)) digest as String else throw const FormatException('Invalid source conflict digest.'),
    };
    final bindings = <String, _Binding>{};
    for (final entry in _list(root['bindings'], 'Missing binding entries.')) {
      final row = _object(entry, 'Invalid binding entry.');
      final source = row['source_sha256'];
      final key = row['capture_key'];
      final batch = row['package_batch'];
      _require(row.length == 3 && _isSha(source) && _isKey(key) && _isSha(batch), 'Invalid binding pins.');
      final digest = source as String;
      final binding = (captureKey: key as String, packageBatch: batch as String);
      final previous = bindings[digest];
      if (previous != null && previous != binding) conflicts.add(digest);
      bindings[digest] = binding;
    }
    return KrOwnedBindingIndex._(bindings, conflicts);
  }
}

enum KrOwnedAssessmentContext {
  lovesOnlyYouV6('113201', 'late', 'loves-only-you-late', 'kr-kyoto-engine1-loves-only-you-runner-v6'),
  gentildonnaV2('111601', 'pace', 'gentildonna-pace', 'kr-kyoto-engine1-gentildonna-runner-v2');

  const KrOwnedAssessmentContext(this.target, this.style, this.build, this.policy);
  final String target, style, build, policy;

  bool matches(Map<String, Object?> report) =>
      report['source_kind'] == 'owned_capture' &&
      report['event'] == 'kr-kyoto-classic-2000' &&
      report['course_id'] is int &&
      report['course_id'] == 10807 &&
      report['target'] == target &&
      report['style'] == style &&
      report['purpose'] == 'runner_training' &&
      report['role'] == 'direct_parent' &&
      report['build'] == build &&
      report['policy'] == policy;
}

enum KrOwnedScoreStatus {
  available,
  unboundSnapshot,
  conflictingBinding,
  notCovered,
  unavailable,
  missingBounds,
  invalidBounds,
}

typedef KrOwnedScoreBounds = ({num lower, num upper});

final class KrOwnedScoreLookup {
  const KrOwnedScoreLookup._(
    this.status, {
    this.bounds,
    this.captureKey,
    this.packageBatch,
    this.inventoryBatch,
    this.shared = false,
    this.qualification,
    this.rank,
    this.sourceGuards = const [],
  });

  final KrOwnedScoreStatus status;
  final KrOwnedScoreBounds? bounds;
  final String? captureKey, packageBatch, inventoryBatch, qualification;
  final bool shared;
  final int? rank;
  final List<String> sourceGuards;
}

final class _Observation {
  const _Observation(this.status, this.bounds, this.batch, this.shared, this.qualification, this.rank, this.guards);
  final KrOwnedScoreStatus status;
  final KrOwnedScoreBounds? bounds;
  final String? batch, qualification;
  final bool shared;
  final int? rank;
  final List<String> guards;
}

/// Reads supplier-verified data without scoring or resolving inventory/package paths.
/// An inventory-backed report requires its exact saved verification receipt.
/// A direct single-source report requires the selected dataset's trusted input pin.
final class KrOwnedAssessmentReader {
  KrOwnedAssessmentReader._(
    this.context,
    this.reportId,
    this.reportSha256,
    this.inputSha256,
    this.inventoryReceiptSha256,
    this._bindings,
    this._observations,
  );

  final KrOwnedAssessmentContext context;
  final String reportId, reportSha256, inputSha256;
  final String? inventoryReceiptSha256;
  final KrOwnedBindingIndex _bindings;
  final Map<String, _Observation> _observations;

  factory KrOwnedAssessmentReader.read({
    required List<int> reportBytes,
    required KrOwnedBindingIndex bindings,
    required KrOwnedAssessmentContext context,
    List<int>? inventoryReceiptBytes,
    String? expectedInputSha256,
    String? expectedReportSha256,
  }) {
    final doc = _JsonDocument(reportBytes);
    final data = doc.root;
    _require(context.matches(data), 'Unsupported or mismatched owned assessment context.');
    final reportId = data['report_id'];
    final fileDigest = _digest(reportBytes);
    final inputSha = data['input_sha256'];
    _require(
      _isSha(reportId) &&
          doc.reportDigest() == reportId &&
          (expectedReportSha256 == null || expectedReportSha256 == fileDigest) &&
          _isSha(inputSha) &&
          _isSha(data['input_hash']) &&
          (expectedInputSha256 == null || expectedInputSha256 == inputSha),
      'Assessment identity or input pin mismatch.',
    );
    final entries = _list(data['entries'], 'Full assessment entries required.');
    final unavailable = _list(data['unavailable'], 'Full unavailable entries required.');
    final shortlist = _list(data['shortlist'], 'Full assessment shortlist metadata required.');
    final inventory = data.containsKey('inventory') ? _object(data['inventory'], 'Invalid inventory context.') : null;
    final sources = inventory == null ? null : _object(inventory['sources'], 'Missing assessment inventory sources.');
    final directUnavailable = <String>{};
    final usedBatches = <String>{};
    final observed = <String, _Observation>{};
    final candidates = <String>{};
    final ranked = <String>{};
    var repeats = 0;

    void index(String key, _Observation row) {
      _require(!observed.containsKey(key), 'Conflicting assessment observation.');
      observed[key] = row;
    }

    void readRow(Object? row, {required bool missing}) {
      final entry = _object(row, 'Invalid assessment row.');
      if (missing) _require(entry['state'] == 'unavailable', 'Invalid unavailable entry.');
      if (sources == null && missing) {
        // The direct adapter can emit one failure per occurrence of a repeated key.
        final key = entry['capture_key'];
        if (_isKey(key) && directUnavailable.add(key as String)) {
          index(key, const _Observation(KrOwnedScoreStatus.unavailable, null, null, false, null, null, []));
        }
        return;
      }
      final provenance = _object(entry['provenance'], 'Missing candidate provenance.');
      final key = provenance['capture_key'];
      final id = entry['candidate_id'];
      _require(
        _isKey(key) && id == 'owned-instance:$key' && candidates.add(id as String),
        'Invalid or duplicate candidate binding.',
      );
      final qualification = entry['qualification'];
      final rank = entry['recommendation_rank'];
      final guards = missing ? const <Object?>[] : _list(entry['source_guards'], 'Missing source guards.');
      _require(
        (missing ||
                (qualification is String &&
                    (rank == null || (rank is int && rank > 0)) &&
                    entry['friend_code'] == null)) &&
            guards.every((guard) => guard is String && guard.isNotEmpty),
        'Invalid assessment metadata.',
      );
      if (!missing && qualification == 'eligible' && rank is int && rank <= 3) ranked.add(id as String);
      final lower = entry['score_lower'], upper = entry['score_upper'];
      final policyStatus = entry['policy_status'];
      final valid = lower is num && upper is num && lower.isFinite && upper.isFinite && 0 <= lower && lower <= upper;
      final bounds = !missing && policyStatus == 'scored' && valid ? (lower: lower, upper: upper) : null;
      final status = missing || policyStatus == 'conflict'
          ? KrOwnedScoreStatus.unavailable
          : bounds != null
          ? KrOwnedScoreStatus.available
          : policyStatus == 'scored' && lower == null && upper == null
          ? KrOwnedScoreStatus.missingBounds
          : KrOwnedScoreStatus.invalidBounds;

      _Observation observation(String? batch, bool shared) => _Observation(
        status,
        bounds,
        batch,
        shared,
        missing ? null : qualification as String,
        missing ? null : rank as int?,
        List.unmodifiable(guards.cast<String>()),
      );

      if (sources == null) {
        _require(!provenance.containsKey('observations'), 'Consolidated entries require an inventory receipt.');
        index(key as String, observation(null, false));
        return;
      }
      final members = _list(provenance['observations'], 'Missing inventory observations.');
      _require(members.isNotEmpty, 'Empty inventory coverage.');
      if (members.length > 1) repeats++;
      for (final (i, raw) in members.indexed) {
        final member = _object(raw, 'Invalid inventory observation.');
        final memberKey = member['capture_key'];
        final batch = member['batch_id'];
        _require(
          _isKey(memberKey) &&
              (i != 0 || memberKey == key) &&
              batch is String &&
              sources.containsKey(batch) &&
              _isSha(member['evidence_sha256']),
          'Invalid inventory observation binding.',
        );
        usedBatches.add(batch as String);
        index(memberKey as String, observation(batch, members.length > 1));
      }
    }

    for (final entry in entries) {
      readRow(entry, missing: false);
    }
    for (final entry in unavailable) {
      readRow(entry, missing: true);
    }
    _require(
      shortlist.length == ranked.length &&
          shortlist.toSet().length == ranked.length &&
          shortlist.every(ranked.contains),
      'Inconsistent full assessment shortlist.',
    );
    String? receiptPin;
    if (inventory != null) {
      _require(context == KrOwnedAssessmentContext.lovesOnlyYouV6, 'Unsupported owned inventory policy.');
      receiptPin = _verifyInventory(
        doc,
        inventory,
        sources!,
        usedBatches,
        inventoryReceiptBytes,
        checked: entries.length,
        unavailable: unavailable.length,
        captures: observed.length,
        repeats: repeats,
      );
    } else {
      _require(
        inventoryReceiptBytes == null &&
            expectedInputSha256 != null &&
            _isKey(data['master_id']) &&
            _isSha(data['master_source_sha256']) &&
            _isKey(data['mapping_id']) &&
            data['mapping_namespace'] is String &&
            (data['mapping_namespace'] as String).trim().isNotEmpty,
        'Direct assessment requires a pinned owned dataset context.',
      );
    }
    return KrOwnedAssessmentReader._(
      context,
      reportId as String,
      fileDigest,
      inputSha as String,
      receiptPin,
      bindings,
      observed,
    );
  }

  KrOwnedScoreLookup lookup(KrHandoffSourceSnapshot current) {
    if (_bindings._conflicts.contains(current.sha256)) {
      return const KrOwnedScoreLookup._(KrOwnedScoreStatus.conflictingBinding);
    }
    final binding = _bindings._bindings[current.sha256];
    if (binding == null) return const KrOwnedScoreLookup._(KrOwnedScoreStatus.unboundSnapshot);
    final observation = _observations[binding.captureKey];
    return KrOwnedScoreLookup._(
      observation?.status ?? KrOwnedScoreStatus.notCovered,
      bounds: observation?.bounds,
      captureKey: binding.captureKey,
      packageBatch: binding.packageBatch,
      inventoryBatch: observation?.batch,
      shared: observation?.shared ?? false,
      qualification: observation?.qualification,
      rank: observation?.rank,
      sourceGuards: observation?.guards ?? const [],
    );
  }
}

String _verifyInventory(
  _JsonDocument document,
  Map<String, Object?> inventory,
  Map<String, Object?> sources,
  Set<String> usedBatches,
  List<int>? receiptBytes, {
  required int checked,
  required int unavailable,
  required int captures,
  required int repeats,
}) {
  const bindings = ['master_id', 'master_source_sha256', 'mapping_id', 'mapping_namespace'];
  final report = document.root;
  final pin = inventory['receipt_sha256'];
  _require(
    receiptBytes != null &&
        _isSha(pin) &&
        _digest(receiptBytes) == pin &&
        _isSha(inventory['plan_sha256']) &&
        _isSha(inventory['manifest_sha256']) &&
        _isSha(report['evidence_sha256']) &&
        document.fieldDigest(['inventory', 'sources']) == report['evidence_sha256'] &&
        bindings.every((key) => report.containsKey(key) && report[key] == null),
    'Missing or mismatched inventory receipt pin.',
  );
  final receipt = _JsonDocument(receiptBytes!).root;
  _require(
    receipt['schema_version'] is int &&
        receipt['schema_version'] == 1 &&
        receipt['kind'] == 'owned_consumer_list_verification' &&
        receipt['verified_factors_identity_partition'] == true &&
        receipt['byte_identical_regeneration'] == true &&
        receipt['output_sha256'] == report['input_sha256'] &&
        receipt['manifest_sha256'] == inventory['manifest_sha256'],
    'Inventory receipt does not bind this assessment input.',
  );
  final standalone = inventory.containsKey('evaluation_lookup');
  final lookupPin = standalone ? document.fieldDigest(['inventory', 'evaluation_lookup']) : null;
  if (standalone) {
    final lookup = _object(inventory['evaluation_lookup'], 'Invalid inventory evaluation lookup.');
    _require(
      inventory['plan_sha256'] == receipt['plan_sha256'] &&
          _isKey(lookup['master_id']) &&
          _isSha(lookup['master_source_sha256']),
      'Invalid standalone inventory lookup pin.',
    );
  }
  for (final batch in sources.entries) {
    final source = _object(batch.value, 'Invalid owned inventory source.');
    _require(
      batch.key.trim().isNotEmpty &&
          usedBatches.contains(batch.key) &&
          source['source_kind'] == 'owned_capture' &&
          _isSha(source['input_sha256']) &&
          _isSha(source['input_hash']) &&
          _isKey(source['master_id']) &&
          _isSha(source['master_source_sha256']) &&
          _isKey(source['mapping_id']) &&
          source['mapping_namespace'] is String &&
          (source['mapping_namespace'] as String).trim().isNotEmpty &&
          (standalone
              ? source['evaluation_lookup_sha256'] == lookupPin && source['evidence_sha256'] == null
              : !source.containsKey('evaluation_lookup_sha256') &&
                    (source['evidence_sha256'] == null || _isSha(source['evidence_sha256']))),
      'Invalid inventory batch binding.',
    );
  }
  final coverage = _object(inventory['coverage'], 'Missing inventory coverage.');
  final expected = {
    'batches': sources.length,
    'captures': captures,
    'consumer_candidates': checked + unavailable,
    'reviewed_repeat_groups': repeats,
  };
  bool matchCount(Map<String, Object?> data, String key, int count) => data[key] is int && data[key] == count;
  final factorRows = coverage['factor_observation_rows'];
  _require(
    expected.entries.every(
          (count) => matchCount(coverage, count.key, count.value) && matchCount(receipt, count.key, count.value),
        ) &&
        factorRows is int &&
        factorRows >= captures &&
        matchCount(receipt, 'factor_observation_rows', factorRows) &&
        matchCount(coverage, 'assessed', checked) &&
        matchCount(coverage, 'unavailable', unavailable) &&
        coverage['complete'] == (unavailable == 0),
    'Inconsistent or incomplete inventory coverage.',
  );
  return pin as String;
}

/// CLI JSON is emitted with sorted keys and Python's numeric spellings. Hash its
/// compact token stream without re-encoding floats or Unicode strings in Dart.
final class _JsonDocument {
  _JsonDocument(List<int> bytes) {
    final text = utf8.decode(bytes);
    root = _object(jsonDecode(text), 'Expected a JSON object.');
    tokens = _token.allMatches(text).map((token) => token.group(0)!).toList(growable: false);
    final stack = <Set<String>?>[];
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      switch (token) {
        case '{':
          stack.add({});
        case '[':
          stack.add(null);
        case '}':
        case ']':
          stack.removeLast();
        default:
          if (token.startsWith('"') && i + 1 < tokens.length && tokens[i + 1] == ':') {
            final key = jsonDecode(token) as String;
            _require(stack.last!.add(key), 'Duplicate JSON field.');
            if (stack.length == 1 && key == 'report_id') _reportIdIndex = i;
          }
      }
    }
  }

  static final _token = RegExp(r'"(?:[^"\\]|\\.)*"|[{}\[\],:]|[^\s{}\[\],:"]+');
  late final Map<String, Object?> root;
  late final List<String> tokens;
  int? _reportIdIndex;

  String? fieldDigest(List<String> path) {
    int afterValue(int start) {
      if (tokens[start] != '{' && tokens[start] != '[') return start + 1;
      var depth = 0;
      for (var i = start; i < tokens.length; i++) {
        switch (tokens[i]) {
          case '{':
          case '[':
            depth++;
          case '}':
          case ']':
            if (--depth == 0) return i + 1;
        }
      }
      throw const FormatException('Invalid JSON value.');
    }

    var start = 0;
    for (final field in path) {
      if (tokens[start] != '{') return null;
      var i = start + 1;
      while (tokens[i] != '}' && jsonDecode(tokens[i]) != field) {
        i = afterValue(i + 2);
        if (tokens[i] == ',') i++;
      }
      if (tokens[i] == '}') return null;
      start = i + 2;
    }
    return _digest(utf8.encode(tokens.getRange(start, afterValue(start)).join()));
  }

  String? reportDigest() {
    final index = _reportIdIndex;
    if (index == null || !_isSha(root['report_id'])) return null;
    final start = tokens[index - 1] == ',' ? index - 1 : index;
    final end = index + (start == index && tokens[index + 3] == ',' ? 4 : 3);
    return _digest(utf8.encode([...tokens.take(start), ...tokens.skip(end)].join()));
  }
}
