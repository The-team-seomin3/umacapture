import 'package:flutter_riverpod/flutter_riverpod.dart';

import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/kr_raw_evidence.dart';
import '/src/chara_detail/storage.dart';

class KrRawPreviewCapture {
  const KrRawPreviewCapture({
    this.numeric,
    this.green,
    this.factor,
    this.factorStatus = 'unlinked',
    this.campaign,
    required this.numericStatus,
    required this.campaignStatus,
    required this.greenStatus,
    required this.greenVerified,
  });

  final KrRawEvidence? numeric, campaign, green, factor;
  final String numericStatus, campaignStatus, greenStatus, factorStatus;
  final bool greenVerified;
}

typedef KrRawPreviewLookup =
    KrRawPreviewCapture? Function(RecordSource source, CharaDetailRecord record, String directory);

KrRawPreviewCapture? _unavailable(RecordSource source, CharaDetailRecord record, String directory) => null;

/// The correction queue publishes here after its ordinary validation. Reading
/// this provider never constructs the queue or opens a receipt.
final krRawPreviewFeedProvider = NotifierProvider<KrRawPreviewFeed, KrRawPreviewLookup>(KrRawPreviewFeed.new);

class KrRawPreviewFeed extends Notifier<KrRawPreviewLookup> {
  KrRawPreviewLookup _lookup = _unavailable;
  @override
  KrRawPreviewLookup build() => _unavailable;

  void publish(KrRawPreviewLookup lookup) {
    _lookup = lookup;
    state = (source, record, directory) => lookup(source, record, directory);
  }

  void clear(KrRawPreviewLookup lookup) {
    if (ref.mounted && _lookup == lookup) publish(_unavailable);
  }
}
