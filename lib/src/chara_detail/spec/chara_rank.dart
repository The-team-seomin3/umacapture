import 'package:dart_mappable/dart_mappable.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:trina_grid/trina_grid.dart';
import 'package:uuid/uuid.dart';

import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/spec/base.dart';
import '/src/chara_detail/spec/loader.dart';
import '/src/chara_detail/spec/parser.dart';
import '/src/chara_detail/spec/ranged_integer.dart';
import '/src/chara_detail/spec/ranged_label.dart';
import '/src/core/utils.dart';

part 'chara_rank.mapper.dart';

// Sentinel marking "argument not provided" in copyWith, so a description can be
// explicitly cleared back to null (which `?? this` would never allow).
const _unset = Object();

/// The module lists the exclusive upper border of each rank except the highest.
int rankIndexForScore(int score, List<int> borders) {
  if (score == evaluationValueAbsent) return evaluationValueAbsent;
  final index = borders.indexWhere((border) => border > score);
  return index < 0 ? borders.length : index;
}

@MappableClass(discriminatorValue: 'CharaRankColumnSpec', ignoreNull: true)
class CharaRankColumnSpec extends RangedLabelColumnSpec with CharaRankColumnSpecMappable {
  CharaRankColumnSpec({
    required super.id,
    required super.title,
    required super.parser,
    required super.labelKey,
    required super.predicate,
    super.hidden,
    super.description,
    super.width,
    super.builderId,
  });

  @override
  ColumnDescription get typeDescription => _typeDescription();

  @override
  List<int> parse(RefBase ref, List<CharaDetailRecord> records) {
    final charaRankBorder = ref.watch(charaRankBorderProvider);
    return [for (final record in records) rankIndexForScore(parser.parse(record), charaRankBorder)];
  }

  @override
  CellBuilder<int> cellBuilder(RefBase ref) {
    final labelCell = super.cellBuilder(ref);
    // The rank sentinel is not a valid label index, so it must not reach the base
    // label lookup. Render an empty cell instead.
    return CellBuilder(
      (value) => value == evaluationValueAbsent
          ? (TrinaCell(value: value)..setUserData(RangedLabelCellData(absentValueLabel)))
          : labelCell(value),
    );
  }

  @override
  CharaRankColumnSpec copyWith({
    String? id,
    String? title,
    Parser? parser,
    String? labelKey,
    IsInRangeIntegerPredicate? predicate,
    bool? hidden,
    Object? description = _unset,
    Object? width = _unset,
    String? builderId,
  }) {
    return CharaRankColumnSpec(
      id: id ?? this.id,
      title: title ?? this.title,
      parser: parser ?? this.parser,
      labelKey: labelKey ?? this.labelKey,
      predicate: predicate ?? this.predicate,
      hidden: hidden ?? this.hidden,
      description: identical(description, _unset) ? this.description : description as String?,
      width: identical(width, _unset) ? this.width : width as double?,
      builderId: builderId ?? this.builderId,
    );
  }
}

class CharaRankColumnBuilder extends ColumnBuilder {
  final Parser parser;
  final int? min;
  final int? max;

  @override
  final String title;

  @override
  final ColumnCategory category;

  @override
  final ColumnBuilderType type;

  @override
  final String? builderId;

  @override
  final String? presetDescription;

  CharaRankColumnBuilder({
    required this.title,
    required this.category,
    required this.parser,
    this.min,
    this.max,
    this.builderId,
    this.presetDescription,
  }) : type = (min != null || max != null) ? ColumnBuilderType.filter : ColumnBuilderType.normal;

  @override
  ColumnDescription get typeDescription => _typeDescription();

  @override
  CharaRankColumnSpec build(RefBase ref) {
    return CharaRankColumnSpec(
      id: const Uuid().v4(),
      title: title,
      parser: parser,
      labelKey: LabelKeys.charaRank,
      builderId: builderId,
      predicate: IsInRangeIntegerPredicate(min: min, max: max),
    );
  }
}

/// [ColumnSpec.typeDescription] of a rank column and [ColumnBuilder.typeDescription] of its builder.
ColumnDescription _typeDescription() =>
    (text: "$tr_columns.descriptions.ranged".tr(args: ["$tr_columns.chara_rank.title".tr()]), truthTable: null);
