import 'package:flutter_riverpod/flutter_riverpod.dart';

import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/spec/loader.dart';
import '/src/chara_detail/spec/reviewed_factors.dart';
import '/src/core/utils.dart';
import 'green_factor_catalog_io.dart' if (dart.library.js_interop) 'green_factor_catalog_web.dart';

const greenFactorBuilderId = 'kr_green_white_factor';

/// A transient subset of one reviewed record. Never serialize it as a capture.
class GreenFactors extends FactorSet {
  final bool incomplete;

  const GreenFactors(super.self, super.parent1, super.parent2, this.incomplete);

  static List<FactorSet> project(RefBase ref, List<CharaDetailRecord> records, {required bool family}) {
    final reviews = ref.watch(managementFactorsProvider);
    final icons = ref.watch(greenSkillIconsProvider).unwrapPrevious().asData?.value;
    final index = <int, bool?>{
      for (final factor in ref.watch(factorInfoProvider))
        factor.sid: factor.tags.contains('factor_normal_skill') ? (icons?[factor.skillSid]) : false,
    };
    return records.map((record) {
      if (reviews.source(record) != FactorSource.reviewed) return const GreenFactors([], [], [], true);
      final factors = reviews.forColumn(record);
      var incomplete = false;
      List<Factor> group(List<Factor> items) {
        final matches = <Factor>[];
        for (final item in items) {
          final green = index[item.id];
          if (green == null) incomplete = true;
          if (green == true) matches.add(item);
        }
        return matches;
      }

      final self = group(factors.self);
      final parent1 = family ? group(factors.parent1) : <Factor>[];
      final parent2 = family ? group(factors.parent2) : <Factor>[];
      return GreenFactors(self, parent1, parent2, incomplete);
    }).toList();
  }
}
