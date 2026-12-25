/// Raw-only evidence from a report admitted by the existing receipt validator.
typedef KrRawRect = ({int left, int top, int right, int bottom});

typedef KrFactorLookup = ({KrRawEvidence? evidence, String status});

enum KrRawImage { skill, campaign, factor }

enum KrRawState { reading, missing, unsupported, failed }

class KrRawReading {
  const KrRawReading(this.text, {this.score, this.rect, this.role});
  final String text;
  final num? score;
  final KrRawRect? rect;
  final String? role;
}

class KrRawField {
  const KrRawField(this.key, this.state, {this.readings = const [], this.reason, this.row, this.suffix});
  final String? suffix;
  final String key;
  final KrRawState state;
  final List<KrRawReading> readings;
  final String? reason;
  final int? row;
}

class KrRawEvidence {
  const KrRawEvidence(this.image, this.imageSha256, this.fields, {this.headerNeighbors = const []});
  final List<KrRawRect> headerNeighbors;
  final KrRawImage image;
  final String imageSha256;
  final List<KrRawField> fields;
}

const krNumericKeys = ['evaluation_value', 'speed', 'stamina', 'power', 'guts', 'intelligence'];
const krCampaignKeys = ['fans', 'scenario', 'trained_date', 'race_summary'];
const krInheritanceCampaignKeys = ['scenario', 'registration_date'];

KrRawRect? krRawRect(Object? raw) {
  if (raw case [final int l, final int t, final int r, final int b] when l >= 0 && t >= 0 && r > l && b > t) {
    return (left: l, top: t, right: r, bottom: b);
  }
  return null;
}

typedef KrNumericGeometry = ({List<KrRawRect> values, List<KrRawRect> neighbors});

/// Keep neighboring header crops from the same bound prediction as the values.
/// Malformed geometry leaves all raw readings usable in the list.
KrNumericGeometry? krNumericGeometry(Object? prediction) {
  if (prediction is! Map || prediction['status_header'] is! List) return null;
  final values = <KrRawRect>[];
  final neighbors = <KrRawRect>[];
  for (final entry in prediction['status_header'] as List) {
    if (entry is! Map) return null;
    final box = entry['rect'];
    if (box is! Map || box['top_left'] is! Map || box['bottom_right'] is! Map) return null;
    final rect = krRawRect([
      box['top_left']['x'],
      box['top_left']['y'],
      box['bottom_right']['x'],
      box['bottom_right']['y'],
    ]);
    if (rect == null) return null;
    final model = entry['model'];
    if (model == 'evaluation_value' || model == 'status_value') {
      if (model != (values.isEmpty ? 'evaluation_value' : 'status_value')) return null;
      values.add(rect);
    } else {
      neighbors.add(rect);
    }
  }
  return values.length == krNumericKeys.length ? (values: values, neighbors: neighbors) : null;
}

KrRawEvidence krNumericEvidence(Map fields, String imageDigest, KrNumericGeometry? geometry) {
  return KrRawEvidence(
    KrRawImage.skill,
    imageDigest,
    List.unmodifiable([
      for (final (index, key) in krNumericKeys.indexed) _numericField(key, fields[key] as Map, geometry?.values[index]),
    ]),
    headerNeighbors: List.unmodifiable(geometry?.neighbors ?? const []),
  );
}

num? _score(Object? value) => value is num && value.isFinite && value >= 0 && value <= 1 ? value : null;

// Older reports have only text. Never infer a retry's role from its index
// or attach measurements after a missing or reordered view.
bool _alignedViews(List texts, List views) {
  if (views.length != texts.length) return false;
  final roles = <String>[];
  for (final (index, entry) in views.indexed) {
    if (entry is! Map || entry['text'] != texts[index] || entry['role'] is! String) return false;
    roles.add(entry['role'] as String);
  }
  return switch (roles) {
    ['original', 'padded'] ||
    ['original', 'padded', 'wider'] ||
    ['original', 'padded', 'wider', 'horizontal'] ||
    ['original', 'padded', 'digit', 'digit_shifted'] => true,
    _ => false,
  };
}

KrRawField _numericField(String key, Map field, KrRawRect? rect) {
  final readings = field['readings'] as List;
  final evidence = field['reading_evidence'];
  final views = evidence is List && _alignedViews(readings, evidence) ? evidence : null;
  return KrRawField(
    key,
    field['status'] == 'unresolved' ? KrRawState.failed : KrRawState.reading,
    readings: List.unmodifiable([
      for (final (index, text) in readings.indexed)
        KrRawReading(
          text as String,
          rect: index == 0 ? rect : null,
          role: views?[index]['role'] as String?,
          score: _score(views?[index]['score']),
        ),
    ]),
  );
}

KrRawEvidence krCampaignEvidence(Map report, String imageDigest) {
  final fields = report['fields'] as Map;
  final inheritanceOnly = report['record_type'] == 'InheritanceOnly';
  final keys = inheritanceOnly ? krInheritanceCampaignKeys : krCampaignKeys;
  final races = inheritanceOnly ? const [] : report['races'] as List;
  return KrRawEvidence(
    KrRawImage.campaign,
    imageDigest,
    List.unmodifiable([
      for (final key in keys)
        _campaignField(
          key,
          fields[key] as Map,
          summaryMismatch: key == 'race_summary' && report['race_summary_matches'] == false,
        ),
      for (final (index, row) in races.indexed) ...[
        _raceField('race_title', index + 1, row as Map, [
          'ocr_title',
          'ocr_title_retry',
        ], failed: row['status'] == 'unresolved'),
        _raceField('race_badge', index + 1, row, ['ocr_badge'], failed: row['grade'] == null),
        if (row.containsKey('ocr_course')) _raceField('race_course', index + 1, row, ['ocr_course']),
      ],
    ]),
  );
}

KrRawField _campaignField(String key, Map field, {required bool summaryMismatch}) {
  final mismatch = summaryMismatch && field['status'] == 'resolved';
  final evidence = field['evidence'];
  final readings = <KrRawReading>[];
  var malformed = evidence != null && evidence is! List;
  for (final entry in evidence is List ? evidence : const []) {
    if (entry case {'role': final String role, 'text': final String text} when role == 'label' || role == 'value') {
      final score = entry['score'];
      readings.add(
        KrRawReading(
          text,
          role: role,
          // The producer uses empty text and zero for a crop with no measured OCR.
          score: score is num && score.isFinite && (text.isNotEmpty || score != 0) ? score : null,
          rect: krRawRect(entry['rect']),
        ),
      );
    } else {
      malformed = true;
    }
  }
  return KrRawField(
    key,
    mismatch || field['status'] == 'unresolved' ? KrRawState.failed : KrRawState.reading,
    readings: List.unmodifiable(readings),
    reason: mismatch
        ? 'summary_mismatch'
        : malformed
        ? 'invalid_text'
        : (field['reason'] is String ? field['reason'] as String : null),
  );
}

KrRawField _raceField(String key, int row, Map saved, List<String> keys, {bool failed = false}) {
  final scores = saved['ocr_scores'];
  final readings = [
    for (final name in keys)
      if (saved[name] case final String text)
        KrRawReading(
          text,
          score: scores is Map ? _score(scores[name]) : null,
          role: name == 'ocr_title_retry' ? 'retry' : null,
        ),
  ];
  return KrRawField(
    key,
    failed ? KrRawState.failed : KrRawState.reading,
    row: row,
    readings: List.unmodifiable(readings),
    reason: keys.any((name) => saved.containsKey(name) && saved[name] is! String) ? 'invalid_text' : null,
  );
}

// Position order, category and identity have already been checked against
// the capture. Optional diagnostics must never change filter membership.
KrRawEvidence? krGreenEvidence(List entries, String digest) {
  if (!entries.any((row) => row is Map && row.containsKey('name_evidence'))) return null;
  return KrRawEvidence(
    KrRawImage.skill,
    digest,
    List.unmodifiable([for (final (index, row) in entries.indexed) _greenField(row as Map, index + 1)]),
  );
}

KrRawField _greenField(Map row, int position) {
  KrRawField unavailable(String reason) => KrRawField('green', KrRawState.missing, row: position, reason: reason);
  final data = row['name_evidence'];
  if (data == null) return unavailable('not_retained');
  if (data is! Map || data['readings'] is! List) return unavailable('invalid_text');
  final views = data['readings'] as List;
  final reason = data['reason'];
  final suffix = data['suffix'];
  final category = row['category'];
  if (!const {null, '', '○', '◎'}.contains(suffix)) return unavailable('invalid_text');
  if (views.isEmpty) {
    if (category == 'non_green' && reason == 'not_green') return unavailable('not_green');
    if (category == 'unknown' && reason == 'unknown_category') return unavailable('unknown_category');
    if (category == 'green' && reason == 'no_view' && row['skill_id'] == null) {
      return KrRawField('green', KrRawState.failed, row: position, reason: 'no_view', suffix: suffix as String?);
    }
    return unavailable('invalid_text');
  }
  if (category != 'green' ||
      views.length != 2 ||
      !const {
        'matched',
        'low_score',
        'empty',
        'disagreement',
        'unknown_tier',
        'ambiguous',
        'unmatched',
      }.contains(reason) ||
      (reason == 'matched') != (row['skill_id'] != null)) {
    return unavailable('invalid_text');
  }
  final readings = <KrRawReading>[];
  for (final (index, item) in views.indexed) {
    final role = index == 0 ? 'original' : 'padded';
    if (item is! Map || item['role'] != role || item['text'] is! String) return unavailable('invalid_text');
    readings.add(KrRawReading(item['text'] as String, role: role, score: _score(item['score'])));
  }
  return KrRawField(
    'green',
    reason == 'matched' ? KrRawState.reading : KrRawState.failed,
    row: position,
    reason: reason as String,
    suffix: suffix == '' ? null : suffix as String?,
    readings: List.unmodifiable(readings),
  );
}
