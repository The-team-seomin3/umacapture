import 'package:umacapture/src/chara_detail/spec/base.dart';
import 'package:umacapture/src/chara_detail/spec/datetime.dart';
import 'package:umacapture/src/chara_detail/spec/parser.dart';
import 'package:umacapture/src/chara_detail/spec/race_grade.dart';
import 'package:umacapture/src/chara_detail/spec/ranged_integer.dart';
import 'package:umacapture/src/chara_detail/spec/simple_label.dart';

List<ColumnSpec> campaignTestSpecs({Set<int> selected = const {}, int? exactG1}) => [
  RangedIntegerColumnSpec(id: 'fans', title: 'Fans', parser: FansParser(), predicate: IsInRangeIntegerPredicate()),
  SimpleLabelColumnSpec(
    id: 'scenario',
    title: 'Scenario',
    parser: CampaignScenarioParser(),
    labelKey: LabelKeys.campaignScenario,
    predicate: SimpleLabelPredicate.any(),
  ),
  DateTimeColumnSpec(id: 'date', title: 'Date', parser: TrainedDateParser(), predicate: IsInRangeDateTimePredicate()),
  RaceGradeWinningCountColumnSpec(
    id: 'g1',
    title: 'G1',
    predicate: IsInRangeIntegerPredicate(min: exactG1, max: exactG1),
  ),
  RaceGradeWinningCountColumnSpec(
    id: 'selection',
    title: 'Selected G1',
    selection: selected,
    predicate: IsInRangeIntegerPredicate(),
  ),
];
