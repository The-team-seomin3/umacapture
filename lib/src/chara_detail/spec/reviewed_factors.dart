import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '/src/chara_detail/chara_detail_record.dart';
import 'green_factor_catalog_io.dart' if (dart.library.js_interop) 'green_factor_catalog_web.dart';
import '/src/chara_detail/spec/loader.dart';
import '/src/chara_detail/spec/spec_tree.dart';
import '/src/chara_detail/storage.dart';
import '/src/core/app_variant.dart';
import '/src/core/providers.dart';
import '/src/core/version_check.dart';
import '/src/chara_detail/spec/reviewed_factors_io.dart' if (dart.library.js_interop) 'reviewed_factors_web.dart';

const useReviewedFactors = isKoreanFactorApp && !kIsWeb;

// The script editor and the available-only picker must follow the same shelf as the grid.
final managementRecordsProvider = Provider(
  (ref) => ref.watch(useReviewedFactors ? displayedRecordsProvider : charaDetailRecordStorageProvider),
);

enum FactorSource {
  reviewed('검수', '검수된 한국어 인자'),
  absent('원본', '등록된 검수 결과 없음'),
  conflict('원본', '검수 결과 충돌'),
  incompatible('원본', '검수 결과를 읽거나 현재 기록과 연결할 수 없음'),
  loading('원본', '검수 결과 확인 중');

  const FactorSource(this.label, this.reason);
  final String label;
  final String reason;
}

typedef FactorReview = ({FactorSet? factors, FactorSource source});

class ManagementFactors {
  const ManagementFactors(this.entries, {this.fallback = FactorSource.absent});

  final Map<String, FactorReview> entries;
  final FactorSource fallback;

  FactorSet forRecord(CharaDetailRecord record) => entries[record.id]?.factors ?? record.factors;

  // Grid predicates count holders and compare a single star total per subject and SID.
  // Scripts retain the supplier's ordered occurrences as well as their grouped totals.
  FactorSet forColumn(CharaDetailRecord record) {
    final factors = entries[record.id]?.factors;
    if (factors == null) return record.factors;
    List<Factor> totals(List<Factor> group) {
      final stars = <int, int>{};
      for (final factor in group) {
        stars[factor.id] = (stars[factor.id] ?? 0) + factor.star;
      }
      return [for (final entry in stars.entries) Factor(entry.key, entry.value)];
    }

    return FactorSet(totals(factors.self), totals(factors.parent1), totals(factors.parent2));
  }

  FactorSource source(CharaDetailRecord record) => entries[record.id]?.source ?? fallback;
}

final reviewedFactorsLoader = FutureProvider<ManagementFactors>((ref) async {
  if (!useReviewedFactors) return const ManagementFactors({});
  final info = ref.watch(pathInfoLoader).unwrapPrevious().asData?.value;
  if (info?.dataRoot == null) return const ManagementFactors({});
  final records = ref.watch(displayedRecordsProvider);
  final shelf = ref.watch(recordSourceProvider);
  final module = ref.watch(moduleVersionLoader).unwrapPrevious();
  if (module.isLoading) return const ManagementFactors({}, fallback: FactorSource.loading);
  if (module.hasError) return const ManagementFactors({}, fallback: FactorSource.incompatible);
  return loadReviewedFactors(info!, shelf, records, () => ref.mounted);
});

final managementFactorsProvider = Provider<ManagementFactors>((ref) {
  if (!useReviewedFactors) return const ManagementFactors({});
  final result = ref.watch(reviewedFactorsLoader).unwrapPrevious();
  return result.asData?.value ??
      ManagementFactors({}, fallback: result.hasError ? FactorSource.incompatible : FactorSource.loading);
});

class FactorSourceLabel extends StatelessWidget {
  const FactorSourceLabel({required this.source, required this.child, super.key});
  final FactorSource source;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Flexible(
          flex: 1,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Tooltip(
              message: '인자 · ${source.reason}',
              child: Text(source.label, style: Theme.of(context).textTheme.labelSmall),
            ),
          ),
        ),
        const SizedBox(width: 4),
        Expanded(flex: 3, child: child),
      ],
    );
  }
}

class FactorReviewStatus extends ConsumerWidget {
  const FactorReviewStatus({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(selectionModeProvider) != null) return const SizedBox.shrink();
    final records = ref.watch(displayedRecordsProvider);
    if (records.isEmpty) return const SizedBox.shrink();
    final hasSkillFilter =
        records.any((r) => r.isInheritanceOnly) &&
        flattenForest(
          ref.watch(currentColumnSpecsLoaderProvider).asData?.value ?? const [],
        ).any((spec) => spec.builderId == 'skill_status_up');
    final factors = ref.watch(managementFactorsProvider);
    final reviewed = records.where((r) => factors.source(r) == FactorSource.reviewed).length;
    final conflict = records.where((r) => factors.source(r) == FactorSource.conflict).length;
    final invalid = records.where((r) => factors.source(r) == FactorSource.incompatible).length;
    return Row(
      children: [
        Expanded(
          child: Text(
            [
              if (factors.fallback == FactorSource.loading) '검수 인자 확인 중' else '인자 검수 $reviewed건',
              '원본 ${records.length - reviewed}건',
              if (conflict > 0) '충돌 $conflict건',
              if (invalid > 0) '확인 필요 $invalid건',
              if (hasSkillFilter) '초록 스킬 조건으로 계승 전용 기록이 제외될 수 있습니다. 인자는 녹색 백인자 열에서 확인하세요.',
            ].join(' · '),
          ),
        ),
        IconButton(
          tooltip: '검수 인자 새로고침',
          onPressed: () {
            ref.invalidate(greenSkillIconsProvider);
            ref.invalidate(reviewedFactorsLoader);
          },
          icon: const Icon(Icons.refresh),
        ),
      ],
    );
  }
}
