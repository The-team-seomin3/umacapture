import 'package:flutter/foundation.dart';
import 'package:trina_grid/trina_grid.dart';

import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/green_skill_projection.dart';
import '/src/chara_detail/spec/base.dart';
import '/src/chara_detail/spec/item_cell.dart';
import '/src/chara_detail/spec/loader.dart';
import '/src/chara_detail/spec/parser.dart';
import '/src/chara_detail/spec/skill.dart';
import '/src/core/app_variant.dart';
import '/src/core/campaign_queue.dart';
import '/src/core/utils.dart';

/// Green evidence names skills in the Korean game master. Native skill IDs index
/// a different module; the connection between the two is the captured position.
class GreenSkillGridColumn {
  GreenSkillGridColumn._(this.spec, this.greenOnly, this.rows, this.nativeGreenIds, this.nativeLabels);

  final SkillColumnSpec spec;
  final bool greenOnly;
  final Map<String, GreenSkillProjection> rows;
  final Set<int> nativeGreenIds;
  final List<String> nativeLabels;

  static GreenSkillGridColumn? forSpec(RefBase ref, ColumnSpec spec) {
    if (!isKoreanFactorApp || kIsWeb || spec is! SkillColumnSpec || spec.parser is! SkillParser) return null;
    final greenOnly =
        spec.builderId == 'skill_status_up' &&
        spec.selectByTag &&
        setEquals(spec.skillTags, const {'skill_status_up'}) &&
        spec.predicate.logic == SkillSetLogicMode.anyOf;
    final allSkills =
        !spec.selectByTag && spec.showAllWhenQueryIsEmpty && spec.selectedSkillIds.isEmpty && !spec.marksMissing;
    if (!greenOnly && !allSkills) return null;
    final rows = ref.watch(greenSkillProjectionsProvider);
    if (rows.isEmpty) return null;
    return GreenSkillGridColumn._(spec, greenOnly, rows, {
      for (final skill in ref.watch(skillInfoProvider))
        if (skill.tags.contains('skill_status_up')) skill.sid,
    }, ref.watch(skillDisplayLabelsProvider));
  }

  GreenSkillProjection? _projection(CharaDetailRecord record) {
    if (record.isInheritanceOnly) return null;
    final result = rows[record.id];
    if (result == null) return null;
    final ids = result.nativeSkillIds;
    if (ids != null) {
      if (ids.length != record.skills.length) return const GreenSkillProjection.pending();
      for (var i = 0; i < ids.length; i++) {
        if (ids[i] != record.skills[i].id) return const GreenSkillProjection.pending();
      }
    }
    if (result.positions.isNotEmpty && result.positions.length != record.skills.length) {
      return const GreenSkillProjection.pending();
    }
    return result;
  }

  List<bool> filter(List<CharaDetailRecord> records, List<bool> native) {
    if (!greenOnly) return native;
    return [
      for (final (i, record) in records.indexed)
        if (_projection(record) case final projection?) projection.hasGreen == true else native[i],
    ];
  }

  TrinaCell cell(CharaDetailRecord record, TrinaCell native) {
    final projection = _projection(record);
    if (projection == null) return native;
    const unknown = '미확인';
    final names = <String>[];
    var uncertainCategory = !projection.coverageComplete;
    for (final (i, position) in projection.positions.indexed) {
      switch (position.category) {
        case GreenSkillCategory.green:
          names.add(position.name ?? unknown);
        case GreenSkillCategory.nonGreen:
          if (!greenOnly) {
            final sid = record.skills[i].id;
            names.add(nativeGreenIds.contains(sid) ? unknown : moduleDisplayLabel(nativeLabels, sid));
          }
        case GreenSkillCategory.unknown:
          uncertainCategory = true;
          if (!greenOnly) names.add(unknown);
      }
    }
    final countKnown = greenOnly ? !uncertainCategory : projection.coverageComplete;
    final count = countKnown ? names.length : null;
    if ((greenOnly && uncertainCategory) || (!greenOnly && !projection.coverageComplete)) names.add(unknown);
    final csv = native.getUserData<ItemCellData>()!.csv;
    if (spec.drawsSummary) {
      return TrinaCell(value: count?.toString().padLeft(3, '0') ?? unknown)
        ..setUserData(ItemCellData(items: const [], summary: count?.toString() ?? unknown, csv: csv));
    }
    return TrinaCell(value: names.join(', '))..setUserData(
      ItemCellData(items: [for (final name in names) CellItem(ItemText(name), ItemState.normal)], csv: csv),
    );
  }
}
