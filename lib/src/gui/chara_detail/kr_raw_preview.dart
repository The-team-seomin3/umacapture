import 'dart:typed_data';

import 'package:flutter/material.dart';

import '/src/chara_detail/kr_raw_evidence.dart';
import '/src/core/kr_raw_preview_feed.dart';

const _names = {
  'evaluation_value': '평가점',
  'speed': '스피드',
  'stamina': '스태미나',
  'power': '파워',
  'guts': '근성',
  'intelligence': '지능',
  'fans': '팬 수',
  'scenario': '육성 시나리오',
  'trained_date': '육성일',
  'registration_date': '등록일',
  'race_summary': '레이스 전적',
  'race_title': '레이스명',
  'race_badge': '레이스 등급 표기',
  'race_course': '레이스 코스',
  'races': '레이스명·등급 표기',
  'green': '녹색 스킬 이름',
  'factors': '인자 원문',
  'self': '본인 인자',
  'parent1': '부모 1 인자',
  'parent2': '부모 2 인자',
  'strategy': '레이스 작전',
  'aptitude': '적성·기타 스킬',
  'inheritance_other': '계승 전용 기록의 기타 항목',
};

String _name(KrRawField field) {
  if (field.row == null) return _names[field.key]!;
  if (field.key == 'green') return '스킬 ${field.row}번';
  return '${field.row}행 ${_names[field.key]}';
}

String _reason(String? reason) => switch (reason) {
  'checking' || 'queued' || 'preparing' || 'running' || 'validating' => '저장 결과 확인 대기',
  'error' || 'incompatible' => '현재 캡처에 대해 검증된 결과가 없습니다',
  'missing' => '필요한 원본이나 결과 파일이 없습니다',
  'source_changed' => '현재 이미지가 저장 결과의 원본과 다릅니다',
  'image_unavailable' => '저장 결과에 연결된 원본 이미지를 읽을 수 없습니다',
  'cancelled' => '대기 작업이 취소되었습니다',
  'not_green' => '녹색 아이콘이 아니어서 이름을 판독하지 않았습니다',
  'unknown_category' => '아이콘 분류 미확정 · 이름 판독 안 함',
  'no_view' => '녹색 아이콘 · 이름 영역을 찾을 수 없습니다',
  'low_score' => '녹색 아이콘 · 이름 판독 점수 미달',
  'empty' => '녹색 아이콘 · 이름 판독 중 하나 이상이 비어 있습니다',
  'disagreement' => '녹색 아이콘 · 두 판독 결과가 일치하지 않습니다',
  'unknown_tier' => '녹색 아이콘 · 기호를 확정할 수 없습니다',
  'ambiguous' => '녹색 아이콘 · 일치하는 스킬이 여러 개입니다',
  'unmatched' => '녹색 아이콘 · 일치하는 스킬이 없습니다',
  'matched' => '녹색 아이콘 · 이름 대조 완료',
  'not_retained' => '이 보고서는 OCR 원문을 보존하지 않습니다',
  'strategy_class' => '작전 판독기는 분류값만 저장하고 원문은 저장하지 않습니다',
  'retry_failed' => '인자 재판독 실패 · 최초 판독만 표시합니다',
  'unlinked' => '현재 캡처와 연결된 원문이 없습니다',
  'summary_mismatch' => '전적과 개별 레이스의 경기 수 또는 승수가 일치하지 않습니다',
  'missing_label' => '저장 결과에서 항목을 찾지 못했습니다',
  'duplicate_label' => '같은 항목이 여러 번 발견되었습니다',
  'invalid_text' => '저장된 원문 형식을 읽을 수 없습니다',
  _ => '',
};

// Visual emphasis only. Selection thresholds remain reader-specific.
Color? _scoreColor(ColorScheme colors, num? score) =>
    score == null ? null : Color.lerp(colors.error, colors.onSurface, ((score.toDouble() - 0.8) / 0.2).clamp(0.0, 1.0));

class KrRawPreviewList extends StatelessWidget {
  const KrRawPreviewList({super.key, required this.capture, required this.inheritanceOnly});
  final KrRawPreviewCapture? capture;
  final bool inheritanceOnly;

  @override
  Widget build(BuildContext context) {
    final capture = this.capture;
    final fields = inheritanceOnly
        ? [
            for (final key in krInheritanceCampaignKeys)
              capture?.campaign?.fields.where((field) => field.key == key).firstOrNull ??
                  KrRawField(key, KrRawState.missing, reason: capture?.campaignStatus),
            const KrRawField('inheritance_other', KrRawState.unsupported),
          ]
        : [
            ...capture?.numeric?.fields ??
                [for (final key in krNumericKeys) KrRawField(key, KrRawState.missing, reason: capture?.numericStatus)],
            ...capture?.campaign?.fields ??
                [
                  for (final key in [...krCampaignKeys, 'races'])
                    KrRawField(key, KrRawState.missing, reason: capture?.campaignStatus),
                ],
            ...capture?.green?.fields ??
                [
                  KrRawField(
                    'green',
                    KrRawState.missing,
                    reason: capture?.greenVerified == true ? 'not_retained' : capture?.greenStatus,
                  ),
                ],
            ...capture?.factor?.fields ??
                [KrRawField('factors', KrRawState.missing, reason: capture?.factorStatus ?? 'unlinked')],
            const KrRawField('strategy', KrRawState.missing, reason: 'strategy_class'),
            const KrRawField('aptitude', KrRawState.unsupported),
          ];
    final style = Theme.of(context).textTheme;
    return ListView.builder(
      primary: false,
      itemCount: fields.length,
      itemBuilder: (context, index) {
        final field = fields[index];
        final textSaved = field.readings.any((reading) => reading.text.isNotEmpty);
        final state = switch (field.state) {
          KrRawState.unsupported => 'KR 미지원',
          KrRawState.failed => 'KR 판독 실패',
          KrRawState.missing => 'KR 결과 없음',
          KrRawState.reading => textSaved ? null : 'KR 결과 없음',
        };
        final reason = _reason(field.reason);
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text([_name(field), ?state].join(' · '), style: style.labelLarge),
              if (reason.isNotEmpty)
                Text(reason, style: style.bodySmall)
              else if (field.state == KrRawState.failed)
                Text(textSaved ? '저장 원문은 있으나 대조 또는 검증이 미확정입니다' : '확인된 원문이 없습니다', style: style.bodySmall),
              if (field.suffix case final suffix?) Text('기호 판독 · $suffix', style: style.bodySmall),
              for (final (index, reading) in field.readings.indexed) ...[
                Text(
                  [
                    switch (reading.role) {
                      'original' => '최초 판독',
                      'padded' => '여백 추가',
                      'wider' => '세로 확장',
                      'horizontal' => '가로 확장',
                      'digit' => '숫자 재판독',
                      'digit_shifted' => '숫자 위치 이동',
                      'label' => '항목명',
                      'value' => '값',
                      'retry' => '재판독',
                      _ => '원문',
                    },
                    '${index + 1}',
                    if (reading.score case final score?) '점수 $score',
                  ].join(' · '),
                  style: style.labelSmall?.copyWith(color: _scoreColor(Theme.of(context).colorScheme, reading.score)),
                ),
                if (reading.text.isNotEmpty) SelectableText(reading.text) else Text('빈 판독', style: style.bodySmall),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Finds a clear strip under each authenticated crop, including protection
/// for source marks that have no saved rectangle.
List<Widget> krRawMarkers(
  BuildContext context,
  KrRawEvidence? evidence,
  String digest,
  int width,
  int height,
  ByteData? rgba,
) {
  if (evidence == null || evidence.imageSha256 != digest || rgba?.lengthInBytes != width * height * 4) return const [];
  Rect? inBounds(KrRawRect? rect) {
    if (rect == null ||
        rect.left < 0 ||
        rect.top < 0 ||
        rect.left >= rect.right ||
        rect.top >= rect.bottom ||
        rect.right > width ||
        rect.bottom > height) {
      return null;
    }
    return Rect.fromLTRB(rect.left.toDouble(), rect.top.toDouble(), rect.right.toDouble(), rect.bottom.toDouble());
  }

  final protected = [
    for (final rect in evidence.headerNeighbors) ?inBounds(rect),
    for (final field in evidence.fields)
      for (final reading in field.readings) ?inBounds(reading.rect),
  ];
  if (evidence.headerNeighbors.any((rect) => inBounds(rect) == null)) return const [];
  final occupied = <Rect>[];
  final markers = <Widget>[];
  final colors = Theme.of(context).colorScheme;
  final direction = Directionality.of(context);
  final scaler = MediaQuery.textScalerOf(context);
  for (final field in evidence.fields) {
    // Campaign evidence can include independently measured label and value
    // crops, including a second physical line. Other readers annotate only
    // their first reading, even if a later view happens to have geometry.
    final readings = evidence.image == KrRawImage.campaign ? field.readings : field.readings.take(1);
    final seen = <Rect>{};
    for (final reading in readings) {
      final crop = inBounds(reading.rect);
      if (crop == null ||
          !seen.add(crop) ||
          reading.text.isEmpty ||
          reading.score == null ||
          !const {null, 'original', 'label', 'value'}.contains(reading.role)) {
        continue;
      }
      final numeric = evidence.image == KrRawImage.skill && krNumericKeys.contains(field.key);
      if (numeric && reading.role != null && reading.role != 'original') continue;
      final caption = numeric
          ? '${reading.text} (${reading.score!.toStringAsFixed(2)})'
          : '${reading.text} · 점수 ${reading.score}';
      final style = TextStyle(
        inherit: false,
        fontSize: 9,
        color: _scoreColor(colors, reading.score),
        backgroundColor: numeric ? colors.surface.withValues(alpha: 0.5) : colors.surface,
      );
      final painter = TextPainter(
        text: TextSpan(text: caption, style: style),
        textDirection: direction,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final strip = Rect.fromLTWH(
        crop.left,
        numeric ? crop.bottom : crop.bottom + 2,
        painter.width.ceilToDouble(),
        painter.height.ceilToDouble(),
      );
      final clipped = painter.didExceedMaxLines || strip.isEmpty || strip.right > width || strip.bottom > height;
      painter.dispose();
      if (clipped ||
          protected.where(crop.overlaps).length != 1 ||
          protected.any(strip.overlaps) ||
          occupied.any(strip.overlaps) ||
          !numeric && !_clearStrip(rgba!, width, strip)) {
        continue;
      }
      occupied.add(strip);
      markers.addAll([
        Positioned.fromRect(
          rect: crop,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(border: Border.all(color: colors.outline)),
            ),
          ),
        ),
        Positioned.fromRect(
          rect: strip,
          child: IgnorePointer(
            child: ClipRect(
              child: Text(
                caption,
                style: style,
                textDirection: direction,
                textScaler: scaler,
                maxLines: 1,
                softWrap: false,
              ),
            ),
          ),
        ),
      ]);
    }
  }
  return markers;
}

bool _clearStrip(ByteData rgba, int stride, Rect strip) {
  // Bound both the overall color range and every adjacent pixel step. No
  // averaging, sampling, or outlier allowance can hide a narrow source mark.
  const maxChannelRange = 8;
  const maxChannelStep = 3;
  final left = strip.left.toInt();
  final right = strip.right.toInt();
  final top = strip.top.toInt();
  final bottom = strip.bottom.toInt();
  final minChannels = [255, 255, 255];
  final maxChannels = [0, 0, 0];
  for (var y = top; y < bottom; y++) {
    for (var x = left; x < right; x++) {
      final pixel = (y * stride + x) * 4;
      if (rgba.getUint8(pixel + 3) != 255) return false;
      for (var channel = 0; channel < 3; channel++) {
        final offset = pixel + channel;
        final value = rgba.getUint8(offset);
        if (value < minChannels[channel]) minChannels[channel] = value;
        if (value > maxChannels[channel]) maxChannels[channel] = value;
        if (maxChannels[channel] - minChannels[channel] > maxChannelRange ||
            (x > left && (value - rgba.getUint8(offset - 4)).abs() > maxChannelStep) ||
            (y > top && (value - rgba.getUint8(offset - stride * 4)).abs() > maxChannelStep)) {
          return false;
        }
      }
    }
  }
  return true;
}
