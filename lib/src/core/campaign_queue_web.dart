import 'package:flutter_riverpod/flutter_riverpod.dart';

import '/src/chara_detail/campaign_projection.dart';

final campaignProjectionsProvider = Provider<Map<String, CampaignProjection>>((ref) => const {});

void startCampaignQueue(Ref ref) {}
void admitCampaignCapture(Ref ref, String id, String capturedDate) {}
