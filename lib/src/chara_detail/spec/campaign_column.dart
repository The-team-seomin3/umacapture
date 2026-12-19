import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:trina_grid/trina_grid.dart';

import '/src/chara_detail/campaign_projection.dart';
import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/numeric_projection.dart';
import '/src/chara_detail/spec/base.dart';
import '/src/chara_detail/spec/chara_rank.dart';
import '/src/chara_detail/spec/datetime.dart';
import '/src/chara_detail/spec/loader.dart';
import '/src/chara_detail/spec/parser.dart';
import '/src/chara_detail/spec/race_grade.dart';
import '/src/chara_detail/spec/ranged_integer.dart';
import '/src/chara_detail/spec/simple_label.dart';
import '/src/chara_detail/storage.dart';
import '/src/core/app_variant.dart';
import '/src/core/campaign_queue.dart';
import '/src/core/utils.dart';

/// Grid-only projection: stored records and the original cell's export remain native.
class CampaignGridColumn<T> {
  final Map<String, T> projections;
  final Object? Function(T) read;
  final bool unrestricted;
  final bool numeric;
  final bool date;
  final bool registration;
  final bool scenario;
  final bool raceStrategy;
  final bool skipInheritance;
  final String? Function(T)? label;
  final List<String>? rankLabels;

  const CampaignGridColumn._(
    this.projections,
    this.read,
    this.unrestricted, {
    this.numeric = false,
    this.date = false,
    this.registration = false,
    this.scenario = false,
    this.raceStrategy = false,
    this.skipInheritance = false,
    this.label,
    this.rankLabels,
  });

  T? projectionFor(CharaDetailRecord record) =>
      skipInheritance && record.isInheritanceOnly ? null : projections[record.id];

  static CampaignGridColumn<NumericProjection> score(
    Map<String, NumericProjection> projections, {
    bool unrestricted = true,
  }) => CampaignGridColumn._(projections, (p) => p.score, unrestricted, numeric: true, skipInheritance: true);

  static CampaignGridColumn<CampaignProjection> strategy(
    Map<String, CampaignProjection> projections, {
    bool unrestricted = true,
  }) => CampaignGridColumn._(projections, (p) => p.strategy, unrestricted, raceStrategy: true);

  static CampaignGridColumn<CampaignProjection> trainingDate(
    Map<String, CampaignProjection> projections, {
    bool unrestricted = true,
  }) => CampaignGridColumn._(projections, (p) => p.trainedDate, unrestricted, date: true);

  static CampaignGridColumn<CampaignProjection> g1Wins(
    Map<String, CampaignProjection> projections, {
    Set<int> selection = const {},
    bool unrestricted = true,
  }) => CampaignGridColumn._(projections, (p) => p.countG1(selection), unrestricted, numeric: true);

  static CampaignGridColumn? forSpec(RefBase ref, ColumnSpec spec) {
    if (!isKoreanFactorApp || kIsWeb) return null;
    if (spec is CharaRankColumnSpec && spec.parser is EvaluationValueParser) {
      final borders = ref.watch(charaRankBorderProvider);
      return CampaignGridColumn<NumericProjection>._(
        ref.watch(numericProjectionsProvider),
        (p) => p.score == null ? null : rankIndexForScore(p.score!, borders),
        spec.predicate.min == null && spec.predicate.max == null,
        numeric: true,
        skipInheritance: true,
        rankLabels: ref.watch(labelMapProvider)[spec.labelKey]!,
      );
    }
    if (spec is RangedIntegerColumnSpec) {
      final unrestricted = spec.predicate.min == null && spec.predicate.max == null;
      if (spec.parser is EvaluationValueParser) {
        return score(ref.watch(numericProjectionsProvider), unrestricted: unrestricted);
      }
      final int? Function(NumericProjection)? readNumeric = switch (spec.parser) {
        StatusSpeedParser() => (p) => p.speed,
        StatusStaminaParser() => (p) => p.stamina,
        StatusPowerParser() => (p) => p.power,
        StatusGutsParser() => (p) => p.guts,
        StatusIntelligenceParser() => (p) => p.intelligence,
        _ => null,
      };
      if (readNumeric != null) {
        return CampaignGridColumn<NumericProjection>._(
          ref.watch(numericProjectionsProvider),
          readNumeric,
          unrestricted,
          numeric: true,
          skipInheritance: true,
        );
      }
    }
    Map<String, CampaignProjection> projections() => ref.watch(campaignProjectionsProvider);
    return switch (spec) {
      RangedIntegerColumnSpec(parser: FansParser(), :final predicate) => CampaignGridColumn<CampaignProjection>._(
        projections(),
        (p) => p.fans,
        predicate.min == null && predicate.max == null,
        numeric: true,
      ),
      SimpleLabelColumnSpec(parser: RaceStrategyParser(), :final predicate) => strategy(
        projections(),
        unrestricted: predicate.rejects.isEmpty,
      ),
      SimpleLabelColumnSpec(parser: CampaignScenarioParser(), :final predicate) =>
        CampaignGridColumn<CampaignProjection>._(
          projections(),
          (p) => p.scenarioSid,
          predicate.rejects.isEmpty,
          scenario: true,
          label: (p) => p.scenarioLabel,
        ),
      DateTimeColumnSpec(parser: RegistrationDateParser(), :final predicate) =>
        CampaignGridColumn<CampaignProjection>._(
          projections(),
          (p) => p.registrationDate,
          predicate.min == null && predicate.max == null,
          registration: true,
        ),
      DateTimeColumnSpec(parser: TrainedDateParser(), :final predicate) => trainingDate(
        projections(),
        unrestricted: predicate.min == null && predicate.max == null,
      ),
      RaceGradeWinningCountColumnSpec(grade: 'grade_g1', :final selection, :final predicate) => g1Wins(
        projections(),
        selection: selection,
        unrestricted: predicate.min == null && predicate.max == null,
      ),
      _ => null,
    };
  }

  bool _missingNativeDate(CharaDetailRecord record) =>
      date && DateTime.tryParse(record.trainedDate.replaceAll('/', '-')) == null;

  bool _requiresEvidence(CharaDetailRecord record) =>
      registration || (scenario && record.metadata.recordType == RecordType.inheritanceOnly);

  Object? effectiveValue(CharaDetailRecord record, Object? native) {
    final projection = projectionFor(record);
    if (_requiresEvidence(record)) {
      return projection == null ? null : read(projection);
    }
    if (raceStrategy) {
      if (record.races.isEmpty) return null;
      if (projection != null) return read(projection);
      final slot = record.metadata.strategy;
      return slot >= 0 && slot < 4 && slot == record.races.first.strategy ? slot : null;
    }
    return projection != null ? read(projection) : (_missingNativeDate(record) ? null : native);
  }

  /// Use the spec's own evaluator for known values (including zero). An unknown
  /// value passes an unfiltered column, but cannot satisfy a value restriction.
  List<bool> evaluate(RefBase ref, ColumnSpec spec, List<CharaDetailRecord> records, List native) {
    final effective = native.toList();
    final unknown = <int>[];
    for (final (index, record) in records.indexed) {
      final value = effectiveValue(record, native[index]);
      if (value == null) {
        unknown.add(index);
      } else {
        effective[index] = value;
      }
    }
    final result = spec.evaluate(ref, effective);
    for (final index in unknown) {
      result[index] = unrestricted;
    }
    return result;
  }

  TrinaCell cell(CharaDetailRecord record, TrinaCell native) {
    final original = native.getUserData<CellData>()!;
    final projection = projectionFor(record);
    final value = effectiveValue(record, native.value);
    final display = switch (value) {
      null => '미확인',
      int _ when skipInheritance && projection == null && (rankLabels != null || value == evaluationValueAbsent) =>
        original.csv,
      int n when raceStrategy => strategyDisplayName(const [], n, korean: true),
      int n when rankLabels != null => rankLabels!.getOrNull(n) ?? n.toString(),
      int n when numeric => n.toNumberString(),
      DateTime day => day.toDateString(),
      _ => (projection == null ? null : label?.call(projection)) ?? value.toString(),
    };
    final sortValue = numeric
        ? value ?? -1
        : value == null
        ? ''
        : display;
    return TrinaCell(value: sortValue)..setUserData(
      CampaignGridCellData(
        display,
        projection == null && !_requiresEvidence(record)
            ? '원본 기록'
            : value == null
            ? '한국어 보정 미확인'
            : '한국어 보정 결과',
        registration ? (value == null ? '' : display) : original.csv,
      ),
    );
  }

  List<V> filterValues<V>(List<CharaDetailRecord> records, List<V> native) {
    final values = <V>[];
    for (final (index, record) in records.indexed) {
      if (effectiveValue(record, native[index]) case final V value) values.add(value);
    }
    return values;
  }

  static Widget render(TrinaColumnRendererContext context) {
    final data = context.cell.getUserData<CampaignGridCellData>()!;
    return Tooltip(
      message: data.source,
      child: CellText(data.display, textAlign: TextAlign.center),
    );
  }
}

class CampaignGridCellData implements DisplayTextCellData {
  @override
  final String display;
  final String source;
  @override
  final String csv;
  const CampaignGridCellData(this.display, this.source, this.csv);

  @override
  Object get paintState => (display, source, csv);

  @override
  CellSelectedCallback? get onSelected => null;
}

/// Filter editors derive their bounds from the same known values as the grid.
/// The caller chooses the existing no-values behavior when every value is pending.
List<T> campaignFilterValues<T>(RefBase ref, ColumnSpec<T> spec) {
  final column = CampaignGridColumn.forSpec(ref, spec);
  final records = ref.watch(column == null ? charaDetailRecordStorageProvider : displayedRecordsProvider);
  final native = spec.parse(ref, records);
  return column?.filterValues(records, native) ?? native;
}

/// Use verified labels for the same bound scenario SIDs the predicate accepts.
List<String> campaignScenarioOptions(RefBase ref, SimpleLabelColumnSpec spec, List<String> labels) {
  if (!isKoreanFactorApp || kIsWeb || spec.parser is! CampaignScenarioParser) return labels;
  final projections = ref.watch(campaignProjectionsProvider);
  final bySid = {
    for (final p in projections.values)
      if (p.scenarioSid != null && p.scenarioLabel != null) p.scenarioSid!: p.scenarioLabel!,
  };
  return [for (final (sid, label) in labels.indexed) bySid[sid] ?? label];
}
