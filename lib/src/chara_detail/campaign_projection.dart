import 'kr_raw_evidence.dart';

/// Only the display fields that can be proved by a bound campaign-reader receipt.
/// An absent projection belongs to the native record; a pending projection has no verified values.
class CampaignProjection {
  final bool complete;
  final int? fans;
  final int? scenarioSid;
  final String? scenarioLabel;
  final DateTime? trainedDate;
  final DateTime? registrationDate;
  final int? g1Wins;
  final KrRawEvidence? raw;

  /// Independent of title resolution. Never substitute a later race.
  final int? strategy;
  final List<int?> _g1WinningTitles;
  final Set<int> _g1Sids;

  const CampaignProjection.pending()
    : complete = false,
      fans = null,
      scenarioSid = null,
      scenarioLabel = null,
      trainedDate = null,
      registrationDate = null,
      g1Wins = null,
      raw = null,
      strategy = null,
      _g1WinningTitles = const [],
      _g1Sids = const {};

  CampaignProjection._({
    required this.complete,
    required this.scenarioSid,
    required this.scenarioLabel,
    required this.registrationDate,
    this.fans,
    this.trainedDate,
    this.g1Wins,
    this.strategy,
    List<int?> winningTitles = const [],
    Set<int> g1Sids = const {},
    this.raw,
  }) : _g1WinningTitles = List.unmodifiable(winningTitles),
       _g1Sids = Set.unmodifiable(g1Sids);

  /// The caller verifies file identity/digests and passes references from those same inputs.
  factory CampaignProjection.fromReport(
    Map<String, dynamic> report, {
    required List<int> nativePlacings,
    required Map<int, int> titleGids,
    required Set<int> g1Sids,
    required List<String> scenarioLabels,
    required Map<String, dynamic> scenarioAliases,
    String? rawImageDigest,
    bool inheritanceOnly = false,
  }) {
    if (report['schema_version'] is! int ||
        report['schema_version'] != 1 ||
        report['complete'] is! bool ||
        report['fields'] is! Map ||
        (inheritanceOnly
            ? report['record_type'] != 'InheritanceOnly' ||
                  report.containsKey('races') ||
                  report.containsKey('derived_sha256')
            : report['races'] is! List || report['record_type'] == 'InheritanceOnly')) {
      throw const FormatException('Invalid campaign report header');
    }
    final fields = report['fields'] as Map;
    Object? field(String name) {
      final field = fields[name];
      if (field is Map) {
        if (field['status'] == 'resolved' && field['value'] != null) return field['value'];
        if (field['status'] == 'unresolved' && field['value'] == null) return null;
      }
      throw FormatException('Invalid campaign field: $name');
    }

    DateTime? calendarDay(String name) {
      final date = field(name);
      if (date == null) return null;
      final match = date is String ? RegExp(r'^(\d{4})/(\d{2})/(\d{2})$').firstMatch(date) : null;
      if (match == null) throw FormatException('Invalid campaign date: $name');
      final year = int.parse(match[1]!);
      final month = int.parse(match[2]!);
      final day = int.parse(match[3]!);
      final parsed = DateTime(year, month, day);
      if (year == 0 || parsed.year != year || parsed.month != month || parsed.day != day) {
        throw FormatException('Invalid campaign calendar day: $name');
      }
      return parsed;
    }

    final scenario = field('scenario');
    if (scenario != null && (scenario is! int || scenario < 0 || scenario >= scenarioLabels.length)) {
      throw const FormatException('Invalid campaign scenario');
    }
    final canonical = scenario == null ? null : scenarioLabels[scenario as int];
    final names = scenarioAliases[canonical];
    final label = names is List && names.isNotEmpty && names.first is String ? names.first as String : canonical;
    final registrationDate = inheritanceOnly || fields.containsKey('registration_date')
        ? calendarDay('registration_date')
        : null;
    if (inheritanceOnly) {
      final complete = scenario != null && registrationDate != null;
      if (report['complete'] != complete || fields.length != 2) {
        throw const FormatException('Invalid inheritance campaign coverage');
      }
      return CampaignProjection._(
        complete: complete,
        scenarioSid: scenario as int?,
        scenarioLabel: label,
        registrationDate: registrationDate,
        raw: rawImageDigest == null ? null : krCampaignEvidence(report, rawImageDigest),
      );
    }
    final fans = field('fans');
    if (fans != null && (fans is! int || fans < 0)) throw const FormatException('Invalid campaign fans');
    final trainedDate = calendarDay('trained_date');
    final races = report['races'] as List;
    if (races.length != nativePlacings.length) throw const FormatException('Campaign race length mismatch');
    var unknownWinningGrades = 0;
    int? firstStrategy;
    var rowsResolved = true;
    final winningTitles = <int?>[];
    const grades = {'G1', 'G2', 'G3', 'PRE-OP', 'OP', 'EX', 'L', '데뷔', '미승리'};
    for (final (index, row) in races.indexed) {
      if (row is! Map ||
          row['position'] != nativePlacings[index] ||
          row['position'] is! int ||
          nativePlacings[index] < 1) {
        throw const FormatException('Campaign placing mismatch');
      }
      final strategy = row['strategy'];
      if (strategy != null && (strategy is! int || strategy < 0 || strategy > 3)) {
        throw const FormatException('Invalid campaign strategy');
      }
      if (index == 0) firstStrategy = strategy as int?;
      final grade = row['grade'];
      if (grade != null && !grades.contains(grade)) throw const FormatException('Unknown campaign grade');
      final sid = row['title_sid'];
      final gid = row['title_gid'];
      if (row['status'] == 'resolved') {
        if (sid is! int ||
            gid is! int ||
            titleGids[sid] != gid ||
            grade == null ||
            (grade == 'G1') != g1Sids.contains(sid)) {
          throw const FormatException('Campaign title does not match its bound module');
        }
      } else if (row['status'] == 'unresolved' && sid == null && gid == null) {
        rowsResolved = false;
      } else {
        throw const FormatException('Invalid campaign title status');
      }
      if (nativePlacings[index] == 1) {
        if (grade == null) unknownWinningGrades++;
        if (grade == 'G1') winningTitles.add(sid as int?);
      }
    }
    final summary = field('race_summary');
    if (summary != null &&
        (summary is! Map ||
            summary['races'] is! int ||
            summary['wins'] is! int ||
            (summary['wins'] as int) < 0 ||
            (summary['races'] as int) < (summary['wins'] as int))) {
      throw const FormatException('Invalid resolved campaign race summary');
    }
    final covered =
        summary is Map &&
        summary['races'] == races.length &&
        summary['wins'] == nativePlacings.where((p) => p == 1).length;
    final g1Wins = covered && unknownWinningGrades == 0 ? winningTitles.length : null;
    final complete = covered && rowsResolved && fans != null && scenario != null && trainedDate != null;
    if (report['known_g1_wins'] is! int ||
        report['unclassified_wins'] is! int ||
        (report['g1_wins'] != null && report['g1_wins'] is! int) ||
        report['race_summary_matches'] != covered ||
        report['known_g1_wins'] != winningTitles.length ||
        report['unclassified_wins'] != unknownWinningGrades ||
        report['g1_wins'] != g1Wins ||
        report['complete'] != complete) {
      throw const FormatException('Inconsistent campaign coverage or totals');
    }
    return CampaignProjection._(
      complete: complete,
      fans: fans as int?,
      scenarioSid: scenario as int?,
      scenarioLabel: label,
      trainedDate: trainedDate,
      registrationDate: registrationDate,
      g1Wins: g1Wins,
      strategy: covered ? firstStrategy : null,
      winningTitles: winningTitles,
      g1Sids: g1Sids,
      raw: rawImageDigest == null ? null : krCampaignEvidence(report, rawImageDigest),
    );
  }

  int? countG1(Set<int> selectedTitles) {
    if (g1Wins == null || selectedTitles.isEmpty) return g1Wins;
    final targets = selectedTitles.intersection(_g1Sids);
    if (targets.isEmpty) return 0;
    if (targets.length == _g1Sids.length) return g1Wins;
    if (_g1WinningTitles.contains(null)) return null;
    return _g1WinningTitles.where(targets.contains).length;
  }
}
