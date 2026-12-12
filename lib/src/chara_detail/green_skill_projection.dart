import 'kr_raw_evidence.dart';

enum GreenSkillCategory { green, nonGreen, unknown }

class GreenSkillPosition {
  const GreenSkillPosition({required this.category, this.skillId, this.name});

  final GreenSkillCategory category;

  /// The raw KR master ID, independent of the native module's label index.
  final int? skillId;
  final String? name;
}

class GreenSkillProjection {
  const GreenSkillProjection({required this.positions, required this.coverageComplete, this.nativeSkillIds, this.raw});
  final KrRawEvidence? raw;
  const GreenSkillProjection.pending() : this(positions: const [], coverageComplete: false);

  final List<GreenSkillPosition> positions;
  final bool coverageComplete;

  /// Native module indices in capture order, used to match the displayed shelf row.
  final List<int>? nativeSkillIds;

  bool? get hasGreen {
    if (positions.any((row) => row.category == GreenSkillCategory.green)) return true;
    if (!coverageComplete || positions.any((row) => row.category == GreenSkillCategory.unknown)) return null;
    return false;
  }

  bool get complete =>
      coverageComplete &&
      positions.every(
        (row) =>
            row.category == GreenSkillCategory.nonGreen ||
            (row.category == GreenSkillCategory.green && row.name != null),
      );
}
