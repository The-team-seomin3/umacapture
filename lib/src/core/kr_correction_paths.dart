import 'dart:convert';

import 'package:path/path.dart' as p;

const storageSegment = 'storage';
const modulesSegment = 'modules';
const recordsSegment = 'chara_detail';
const activeShelf = 'active';
const archiveShelf = 'archive';
const krCampaignDirectoryName = 'kr_campaign';
const krRecognitionDirectoryName = 'kr_recognition';
const krQueueFilename = 'queue.json';

enum KrCorrectionReader {
  campaign('campaign', 'kr_campaign_ocr', 'kr_campaign.py', 'results'),
  numeric('numeric', 'kr_numeric_ocr', 'kr_numeric.py', 'numeric-results'),
  greenSkills('green_skills', 'kr_green_skill_ocr', 'read_green_skills.py', 'green-skill-results');

  const KrCorrectionReader(this.label, this.toolDirectory, this.script, this.resultDirectory);

  final String label;
  final String toolDirectory;
  final String script;
  final String resultDirectory;
}

/// Locations used by both the running app and the headless package tool.
class KrCorrectionPaths {
  const KrCorrectionPaths({
    required this.storageDirectory,
    required this.recordsDirectory,
    required this.modulesDirectory,
    required this.executableDirectory,
  });

  final String storageDirectory;
  final String recordsDirectory;
  final String modulesDirectory;
  final String executableDirectory;

  static String storageUnder(String root) => p.join(root, storageSegment);
  static String modulesUnder(String root) => p.join(root, modulesSegment);
  static String recordsUnder(String storage) => p.join(storage, recordsSegment);

  String get correctionDirectory => p.join(storageDirectory, krCampaignDirectoryName);
  String get queuePath => p.join(correctionDirectory, krQueueFilename);

  String capturePath(String shelf, String id) => p.join(recordsDirectory, shelf, id);

  String toolScript(KrCorrectionReader reader) =>
      p.join(executableDirectory, 'tool', reader.toolDirectory, reader.script);

  String resultsPath(KrCorrectionReader reader) => p.join(correctionDirectory, reader.resultDirectory);
}

const krCorrectionSettingKeys = ['python', 'model', 'master', 'master_sha256', 'module', 'config'];

bool krRecordIsConfirmed(Map<String, String> known, String id, String date) => known[id] == date;

/// The app keeps consent, settings and cancellation together in its existing queue journal.
class KrCorrectionJournal {
  const KrCorrectionJournal({
    this.config = const {},
    this.known = const {},
    this.cancelled = const {},
    this.history = const {},
    this.lastFullCheck,
  });
  final Map<String, String> config;
  final Map<String, String> known;
  final Set<String> cancelled;
  final Map<String, String> history;
  final DateTime? lastFullCheck;

  factory KrCorrectionJournal.parse(String source) {
    final saved = jsonDecode(source);
    if (saved is! Map || saved['version'] != 1) {
      throw const FormatException('캠페인 대기열 버전을 확인하세요.');
    }
    return KrCorrectionJournal(
      config: Map<String, String>.from(saved['config'] as Map),
      known: Map<String, String>.from(saved['captures'] as Map),
      history: Map<String, String>.from(saved['history'] as Map? ?? const {}),
      lastFullCheck: DateTime.tryParse(saved['last_full_check'] as String? ?? ''),
      cancelled: Set<String>.from(saved['cancelled'] as List),
    );
  }

  Map<String, Object> toJson() => {
    'version': 1,
    'config': config,
    'captures': known,
    'cancelled': cancelled.toList(),
    if (history.isNotEmpty) 'history': history,
    'last_full_check': ?lastFullCheck?.toUtc().toIso8601String(),
  };
}
