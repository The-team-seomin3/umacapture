import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/storage.dart';
import '/src/core/providers.dart';
import 'reviewed_factors.dart';

Future<ManagementFactors> loadReviewedFactors(
  PathInfo info,
  RecordSource shelf,
  List<CharaDetailRecord> records,
  bool Function() current,
) async => const ManagementFactors({});
