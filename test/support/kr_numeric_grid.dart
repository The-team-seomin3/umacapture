import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/chara_rank.dart';
import 'package:umacapture/src/chara_detail/spec/parser.dart';
import 'package:umacapture/src/chara_detail/spec/ranged_integer.dart';

List<ColumnSpec> numericTestSpecs() => [
  for (final field in <String, Parser<int>>{
    'score': EvaluationValueParser(),
    'speed': StatusSpeedParser(),
    'stamina': StatusStaminaParser(),
    'power': StatusPowerParser(),
    'guts': StatusGutsParser(),
    'intelligence': StatusIntelligenceParser(),
  }.entries)
    RangedIntegerColumnSpec(
      id: field.key,
      title: field.key,
      parser: field.value,
      predicate: IsInRangeIntegerPredicate(),
    ),
  CharaRankColumnSpec(
    id: 'rank',
    title: 'rank',
    parser: EvaluationValueParser(),
    labelKey: LabelKeys.charaRank,
    predicate: IsInRangeIntegerPredicate(),
  ),
];
