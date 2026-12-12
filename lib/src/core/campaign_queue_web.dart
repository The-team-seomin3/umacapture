import 'package:flutter_riverpod/flutter_riverpod.dart';

import '/src/chara_detail/campaign_projection.dart';
import '/src/chara_detail/numeric_projection.dart';
import '/src/chara_detail/green_skill_projection.dart';
import '/src/chara_detail/storage.dart' show RecordSource;
import '/src/core/platform_controller.dart' show KrCaptureSession;

final greenSkillProjectionsProvider = Provider<Map<String, GreenSkillProjection>>((ref) => const {});
final numericProjectionsProvider = Provider<Map<String, NumericProjection>>((ref) => const {});
final campaignProjectionsProvider = Provider<Map<String, CampaignProjection>>((ref) => const {});
final numericProjectionsForSourceProvider = Provider.family<Map<String, NumericProjection>, RecordSource>(
  (ref, source) => const {},
);
final campaignProjectionsForSourceProvider = Provider.family<Map<String, CampaignProjection>, RecordSource>(
  (ref, source) => const {},
);

void startCampaignQueue(Ref ref) {}
void admitCampaignCapture(Ref ref, String id, String capturedDate, KrCaptureSession? session) {}
