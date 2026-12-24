import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:dart_mappable/dart_mappable.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;

import '/src/chara_detail/chara_detail_record.dart';
import '/src/chara_detail/kr_raw_evidence.dart';
import '/src/chara_detail/spec/base.dart';
import '/src/chara_detail/spec/loader.dart';
import '/src/chara_detail/storage.dart';
import '/src/core/path_entity.dart';
import '/src/core/app_variant.dart';
import '/src/core/kr_factor_preview_io.dart' if (dart.library.js_interop) '/src/core/kr_factor_preview_web.dart';
import '/src/core/kr_raw_preview_feed.dart';
import '/src/core/utils.dart';
import '/src/gui/common.dart';
import '/src/gui/chara_detail/kr_raw_preview.dart';
import '/src/gui/record_image.dart';

part 'preview_dialog.mapper.dart';

// ignore: constant_identifier_names
const tr_preview = "pages.chara_detail.preview";

@MappableClass(caseStyle: CaseStyle.snakeCase)
class Anchor with AnchorMappable {
  final String h;
  final String v;

  Anchor(this.h, this.v);
}

@MappableClass(caseStyle: CaseStyle.snakeCase)
class Point with PointMappable {
  final int x;
  final int y;
  final Anchor anchor;

  Point(this.x, this.y, this.anchor);
}

@MappableClass(caseStyle: CaseStyle.snakeCase)
class Rect with RectMappable {
  final Point topLeft;
  final Point bottomRight;

  int get width => bottomRight.x - topLeft.x;

  int get height => bottomRight.y - topLeft.y;

  Size get size => Size(width.toDouble(), height.toDouble());

  Rect(this.topLeft, this.bottomRight);
}

@MappableClass(caseStyle: CaseStyle.snakeCase)
class Prediction with PredictionMappable {
  final double confidence;
  final dynamic label;

  Prediction(this.confidence, this.label);
}

@MappableClass(caseStyle: CaseStyle.snakeCase)
class PredictionData with PredictionDataMappable {
  final String model;
  final Rect rect;
  final Prediction prediction;

  PredictionData(this.model, this.rect, this.prediction);

  String getLabelString(LabelMap labelMap) {
    if (prediction.label is String) {
      return prediction.label;
    }
    if (prediction.label is int) {
      final labels = labelMap["$model.name"];
      final i = (prediction.label as int);
      // Fall back to the raw index when the label list lacks the entry or the
      // index is out of range (like the Map branch below), instead of throwing
      // a RangeError during overlay render.
      if (labels != null && i >= 0 && i < labels.length) {
        return labels[i];
      }
      return i.toNumberString();
    }
    if (prediction.label is Map) {
      final Map<String, dynamic> m = prediction.label;
      // Resolve an index against the model's label list, falling back to the
      // raw index (like the int branch) when the label map lacks the entry or
      // the index is out of range, instead of throwing during overlay render.
      String labelAt(String key, Object? index) {
        final labels = labelMap["$model.$key"];
        final i = (index as num?)?.toInt();
        if (labels != null && i != null && i >= 0 && i < labels.length) {
          return labels[i];
        }
        return "${i ?? "?"}";
      }

      if (m.containsKey("chara")) {
        final rental = (m["rental"] == true ? " (${"$tr_preview.rental".tr()})" : "");
        return labelAt("card", m["card"]) + rental;
      } else if (m.containsKey("place")) {
        final place = labelAt("place", m["place"]);
        final ground = labelAt("ground", m["ground"]);
        final distance = labelAt("distance", m["distance"]);
        final variation = labelAt("variation", m["variation"]);
        return "$place $ground $distance $variation";
      }
      throw UnsupportedError(toString());
    }
    throw UnsupportedError(toString());
  }

  String toFormatString(LabelMap labelMap) {
    return "${getLabelString(labelMap)} (${prediction.confidence.toStringAsFixed(2)})";
  }

  Color getColor() {
    const lowerThreshold = 0.8;
    final v = (1.0 - (prediction.confidence - lowerThreshold) / (1.0 - lowerThreshold)).clamp(0.0, 1.0);
    return HSVColor.fromAHSV(1.0, 0.0, 1.0, v).toColor();
  }
}

@MappableClass(caseStyle: CaseStyle.snakeCase)
class PredictionContainer with PredictionContainerMappable {
  final List<PredictionData> statusHeader;
  final List<PredictionData> skillTab;
  final List<PredictionData> factorTab;
  final List<PredictionData> campaignTab;

  PredictionContainer(this.statusHeader, this.skillTab, this.factorTab, this.campaignTab);

  static Future<PredictionContainer?> load(DirectoryPath recordDir) async {
    // Optional overlay data: an older or quarantined record may lack a readable
    // prediction.json. Degrade to no overlay instead of throwing during build.
    try {
      return PredictionContainerMapper.fromJson(await recordDir.filePath("prediction.json").readAsString());
    } catch (e, s) {
      logger.w("Failed to load prediction.json for ${recordDir.name}: $e\n$s");
      return null;
    }
  }
}

@MappableClass(caseStyle: CaseStyle.snakeCase)
class ImageSizeInfo with ImageSizeInfoMappable {
  final Rect intersection;

  ImageSizeInfo(this.intersection);
}

class ImageSizeContainer {
  final ImageSizeInfo skill;
  final ImageSizeInfo factor;
  final ImageSizeInfo campaign;

  ImageSizeContainer({required this.skill, required this.factor, required this.campaign});

  static Future<ImageSizeContainer?> load(DirectoryPath recordDir) async {
    return ImageSizeContainer(
      skill: await recordDir.filePath("skill.json").deserialize<ImageSizeInfo>(),
      factor: await recordDir.filePath("factor.json").deserialize<ImageSizeInfo>(),
      campaign: await recordDir.filePath("campaign.json").deserialize<ImageSizeInfo>(),
    );
  }
}

/// The three per-tab preview images, resolved (existence-checked) once per record.
///
/// Mirrors how [ImageSizeContainer] loads all three tabs together so the preview
/// dialog and side panel resolve image paths in a single async pass rather than
/// probing the filesystem synchronously on every layout.
class PreviewImagePaths {
  final FilePath? skill;
  final FilePath? factor;
  final FilePath? campaign;

  const PreviewImagePaths({this.skill, this.factor, this.campaign});

  FilePath? forMode(CharaDetailRecordImageMode mode) => switch (mode) {
    CharaDetailRecordImageMode.skillPlain => skill,
    CharaDetailRecordImageMode.factorPlain => factor,
    CharaDetailRecordImageMode.campaignPlain => campaign,
    CharaDetailRecordImageMode.none => null,
  };

  bool get hasAny => skill != null || factor != null || campaign != null;

  static Future<PreviewImagePaths> load(DirectoryPath recordDir) async {
    return PreviewImagePaths(
      skill: await resolveImagePath(recordDir, CharaDetailRecordImageMode.skillPlain),
      factor: await resolveImagePath(recordDir, CharaDetailRecordImageMode.factorPlain),
      campaign: await resolveImagePath(recordDir, CharaDetailRecordImageMode.campaignPlain),
    );
  }
}

/// Memoized, layout-independent loaders for a record's preview data, keyed by the
/// record directory's path string.
///
/// Both loaders do synchronous disk I/O, so they must not run on every layout
/// pass: the preview dialog and side panel both read them from inside a
/// `LayoutBuilder` that re-runs on resize / splitter drag / overlay toggle.
/// `autoDispose.family` keeps the result cached while continuously watched and
/// frees it a frame after the last watcher leaves (e.g. navigating to another
/// record). The key is the path string because [DirectoryPath] uses identity
/// equality (a fresh instance per build would never cache-hit).
final imageSizeContainerProvider = FutureProvider.autoDispose.family<ImageSizeContainer?, String>((ref, path) async {
  // size json may be missing or corrupt (e.g. an archived record); degrade to a
  // placeholder instead of throwing out of the watching build.
  try {
    return await ImageSizeContainer.load(DirectoryPath(path));
  } catch (e, s) {
    logger.w("Failed to load image size for $path: $e\n$s");
    return null;
  }
});

final predictionContainerProvider = FutureProvider.autoDispose.family<PredictionContainer?, String>((ref, path) {
  // PredictionContainer.load already degrades to null on a missing/unreadable
  // prediction.json.
  return PredictionContainer.load(DirectoryPath(path));
});

/// Whether a record still has its `prediction.json` (a cheap existence check, no
/// parse). Archiving drops it, so the overlay visualization is offered only when
/// this is true.
final predictionAvailableProvider = FutureProvider.autoDispose.family<bool, String>((ref, path) {
  return DirectoryPath(path).filePath("prediction.json").exists();
});

/// Resolved (existence-checked) preview image paths for a record, memoized like
/// [imageSizeContainerProvider] so the async filesystem probes run once per
/// record rather than on every layout pass.
final previewImagePathsProvider = FutureProvider.autoDispose.family<PreviewImagePaths, String>((ref, path) {
  return PreviewImagePaths.load(DirectoryPath(path));
});

class _KrPreviewImage {
  _KrPreviewImage(this.bytes) : digest = sha256.convert(bytes).toString();
  final Uint8List bytes;
  final String digest;

  bool matchesSize(int width, int height) {
    if (bytes.length < 24 ||
        !const ListEquality<int>().equals(bytes.sublist(0, 8), const [137, 80, 78, 71, 13, 10, 26, 10])) {
      return false;
    }
    final data = ByteData.sublistView(bytes);
    return data.getUint32(16) == width && data.getUint32(20) == height;
  }
}

// Decode only the matched snapshot currently being annotated. A failed
// decode leaves the original image/list path available and draws no markers.
final _krPreviewPixelsProvider = FutureProvider.autoDispose.family<ByteData?, _KrPreviewImage>((ref, snapshot) async {
  final codec = await ui.instantiateImageCodec(snapshot.bytes);
  try {
    final frame = await codec.getNextFrame();
    try {
      return await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
});

final krFactorPreviewProvider = FutureProvider.autoDispose
    .family<KrFactorLookup, (String, String, String, CharaDetailRecord)>(
      (ref, key) => readFactorPreview(key.$1, key.$2, key.$3, key.$4),
    );

/// These snapshots replace the corresponding image reads for the KR grid
/// dialog in every mode. The factor link is verified on entering KR mode.
final _krPreviewImagesProvider = FutureProvider.autoDispose.family<Map<KrRawImage, _KrPreviewImage>, String>((
  ref,
  path,
) async {
  final paths = await ref.watch(previewImagePathsProvider(path).future);
  final result = <KrRawImage, _KrPreviewImage>{};
  await Future.wait([
    for (final (tab, mode) in [
      (KrRawImage.skill, CharaDetailRecordImageMode.skillPlain),
      (KrRawImage.factor, CharaDetailRecordImageMode.factorPlain),
      (KrRawImage.campaign, CharaDetailRecordImageMode.campaignPlain),
    ])
      if (paths.forMode(mode) case final file?)
        () async {
          try {
            result[tab] = _KrPreviewImage(await file.readAsBytes());
          } on Exception {
            // The viewer uses the ordinary missing-image placeholder.
          }
        }(),
  ]);
  return result;
});

KrRawPreviewCapture? _matchRawImages(
  KrRawPreviewCapture? raw,
  Map<KrRawImage, _KrPreviewImage>? images,
  AsyncValue<KrFactorLookup>? factor, {
  required bool inheritanceOnly,
}) {
  if (raw == null && factor == null) return null;
  raw ??= const KrRawPreviewCapture(
    numericStatus: 'missing',
    campaignStatus: 'missing',
    greenStatus: 'missing',
    greenVerified: false,
  );
  (KrRawEvidence?, String) match(KrRawEvidence? evidence, String status) {
    if (evidence == null) return (null, status);
    if (images == null) return (null, 'checking');
    final image = images[evidence.image];
    if (image == null) return (null, 'image_unavailable');
    return image.digest == evidence.imageSha256 ? (evidence, status) : (null, 'source_changed');
  }

  final (numeric, numericStatus) = match(inheritanceOnly ? null : raw.numeric, raw.numericStatus);
  final (campaign, campaignStatus) = match(raw.campaign, raw.campaignStatus);
  final (green, greenStatus) = match(inheritanceOnly ? null : raw.green, raw.greenStatus);
  final (verifiedFactor, factorStatus) = match(
    factor?.asData?.value.evidence,
    factor == null ? 'unlinked' : factor.asData?.value.status ?? (factor.hasError ? 'incompatible' : 'checking'),
  );
  return KrRawPreviewCapture(
    factor: verifiedFactor,
    factorStatus: factorStatus,
    green: green,
    numeric: numeric,
    campaign: campaign,
    numericStatus: numericStatus,
    campaignStatus: campaignStatus,
    greenStatus: greenStatus,
    greenVerified: raw.greenVerified && raw.green == null,
  );
}

/// Every provider above that reads a record's files, keyed by the record directory's path.
///
/// **The list a write drops when it replaces a record's files** (`record_write_effects.dart`): each
/// of them memoizes what it read for as long as something watches it, so a preview left open across
/// a write keeps the old geometry, overlay and image paths unless the write names it here. [family]
/// drops every record at once; [at] addresses one record by the same key its readers build.
final List<({ProviderOrFamily family, ProviderOrFamily Function(String recordDir) at})> recordPreviewReaders = [
  (family: imageSizeContainerProvider, at: imageSizeContainerProvider.call),
  (family: predictionContainerProvider, at: predictionContainerProvider.call),
  (family: predictionAvailableProvider, at: predictionAvailableProvider.call),
  (family: previewImagePathsProvider, at: previewImagePathsProvider.call),
  (family: _krPreviewImagesProvider, at: _krPreviewImagesProvider.call),
];

class _ImageViewer extends ConsumerStatefulWidget {
  final DirectoryPath recordDir;
  final ImageSizeContainer imageSize;
  final PreviewImagePaths imagePaths;
  final Size viewportSize;
  final Size contentSize;
  final bool overlay;
  final double initialScale;
  final double maxScale;
  final PredictionContainer? prediction;
  final Map<KrRawImage, _KrPreviewImage>? krImages;
  final KrRawPreviewCapture? krRaw;

  const _ImageViewer({
    required this.recordDir,
    required this.imageSize,
    required this.imagePaths,
    required this.viewportSize,
    required this.contentSize,
    required this.overlay,
    required this.initialScale,
    required this.maxScale,
    required this.prediction,
    this.krImages,
    this.krRaw,
  });

  @override
  ConsumerState<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends ConsumerState<_ImageViewer> {
  Widget predictionTabOverlay(
    FilePath? imagePath,
    ImageSizeInfo sizeInfo,
    List<PredictionData>? predictions, {
    KrRawImage? tab,
    KrRawEvidence? raw,
  }) {
    final labelMap = predictions == null || predictions.isEmpty ? null : ref.watch(labelMapProvider);
    final cs = Theme.of(context).colorScheme;
    final textStyle = TextStyle(color: cs.onSurface, backgroundColor: cs.surface.withValues(alpha: 0.5), fontSize: 9);
    // Archived records may carry no image for this tab, or the file may be
    // missing/corrupt; keep the layout slot but show a placeholder instead of a
    // broken-image box (and instead of throwing per frame from the image codec).
    Widget placeholder() => Container(
      width: sizeInfo.intersection.width.toDouble(),
      height: sizeInfo.intersection.height.toDouble(),
      color: cs.onSurface.withValues(alpha: 0.04),
      alignment: Alignment.center,
      child: Icon(Symbols.hide_image_rounded, color: cs.onSurfaceVariant),
    );
    if (imagePath == null) {
      return placeholder();
    }
    final w = sizeInfo.intersection.width;
    final h = sizeInfo.intersection.height;
    final useSnapshot = tab != null && widget.krImages != null;
    final snapshot = useSnapshot ? widget.krImages![tab] : null;
    final markers =
        snapshot != null &&
            raw != null &&
            raw.image == tab &&
            raw.imageSha256 == snapshot.digest &&
            snapshot.matchesSize(w, h)
        ? krRawMarkers(context, raw, snapshot.digest, w, h, ref.watch(_krPreviewPixelsProvider(snapshot)).asData?.value)
        : const <Widget>[];
    return Stack(
      children: [
        if (snapshot != null)
          Image.memory(
            snapshot.bytes,
            width: w.toDouble(),
            height: h.toDouble(),
            fit: BoxFit.none,
            errorBuilder: (_, _, _) => placeholder(),
            frameBuilder: (_, child, frame, _) =>
                frame == null || markers.isEmpty ? child : Stack(children: [child, ...markers]),
          )
        else if (useSnapshot)
          placeholder()
        else
          RecordImage(
            imagePath,
            width: sizeInfo.intersection.width.toDouble(),
            height: sizeInfo.intersection.height.toDouble(),
            fit: BoxFit.none,
            errorBuilder: (context, error, stackTrace) => placeholder(),
          ),
        ...(predictions ?? []).map((PredictionData data) {
          return Positioned(
            left: data.rect.topLeft.x.toDouble(),
            top: data.rect.topLeft.y.toDouble(),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: data.rect.width.toDouble() + 1,
                  height: data.rect.height.toDouble() + 1,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.zero,
                    border: Border.all(color: cs.outline),
                  ),
                ),
                SizedBox(
                  width: data.rect.width.toDouble() + (sizeInfo.intersection.width * 0.04),
                  child: Text(data.toFormatString(labelMap!), style: textStyle.copyWith(color: data.getColor())),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return WheelZoomViewer(
      contentSize: widget.contentSize,
      viewportSize: widget.viewportSize,
      initialScale: widget.initialScale,
      maxScale: widget.maxScale,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          predictionTabOverlay(
            widget.imagePaths.forMode(CharaDetailRecordImageMode.skillPlain),
            widget.imageSize.skill,
            !widget.overlay
                ? null
                : [...(widget.prediction?.statusHeader ?? []), ...(widget.prediction?.skillTab ?? [])],
            tab: KrRawImage.skill,
            raw: widget.krRaw?.numeric,
          ),
          predictionTabOverlay(
            widget.imagePaths.forMode(CharaDetailRecordImageMode.factorPlain),
            widget.imageSize.factor,
            !widget.overlay ? null : widget.prediction?.factorTab,
            tab: KrRawImage.factor,
            raw: widget.krRaw?.factor,
          ),
          predictionTabOverlay(
            widget.imagePaths.forMode(CharaDetailRecordImageMode.campaignPlain),
            widget.imageSize.campaign,
            !widget.overlay ? null : widget.prediction?.campaignTab,
            tab: KrRawImage.campaign,
            raw: widget.krRaw?.campaign,
          ),
        ],
      ),
    );
  }
}

/// The dialog's zoomable image area: turns the already-loaded [imageSize] into a
/// fit-to-width [_ImageViewer], or shows the load-error placeholder when the size
/// data is missing or degenerate.
///
/// Takes the loaded data as inputs (watched by the dialog's build) so the disk
/// reads stay out of the [LayoutBuilder], which re-runs during layout.
class _PreviewContent extends StatelessWidget {
  // At 2x source scale the 9-unit KR caption reaches 18 logical pixels even
  // when fitting all three tabs into a narrow window starts well below 1x.
  static const double _krCaptionMaxScale = 2;
  final bool showKr;
  final DirectoryPath recordDir;
  final ImageSizeContainer? imageSize;
  final PreviewImagePaths imagePaths;
  final PredictionContainer? prediction;
  final bool overlay;
  final Map<KrRawImage, _KrPreviewImage>? krImages;
  final KrRawPreviewCapture? krRaw;

  const _PreviewContent({
    required this.recordDir,
    required this.imageSize,
    required this.imagePaths,
    required this.prediction,
    required this.overlay,
    required this.showKr,
    this.krImages,
    this.krRaw,
  });

  @override
  Widget build(BuildContext context) {
    final imageSize = this.imageSize;
    if (imageSize == null) {
      // The size json is gone. If the images are gone too, this is an intentional
      // image-less archive (the geometry json is dropped alongside the images), so
      // show the neutral "no image" message; otherwise it is a genuine load error.
      return ErrorMessageWidget(
        message: imagePaths.hasAny ? "$tr_preview.loading_error".tr() : "$tr_preview.no_image".tr(),
      );
    }
    final imageWidth = [
      imageSize.skill.intersection.width,
      imageSize.factor.intersection.width,
      imageSize.campaign.intersection.width,
    ].sum;
    if (imageWidth <= 0) {
      return ErrorMessageWidget(message: "$tr_preview.loading_error".tr());
    }
    // The three tabs render side by side, so the content is as wide as their
    // combined width and as tall as the tallest one.
    final maxHeight = [
      imageSize.skill.intersection.height,
      imageSize.factor.intersection.height,
      imageSize.campaign.intersection.height,
    ].reduce((a, b) => a > b ? a : b);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final scale = constraints.maxWidth / imageWidth;
        return _ImageViewer(
          recordDir: recordDir,
          imageSize: imageSize,
          imagePaths: imagePaths,
          viewportSize: Size(constraints.maxWidth, constraints.maxHeight),
          contentSize: Size(imageWidth.toDouble(), maxHeight.toDouble()),
          overlay: overlay,
          initialScale: scale,
          maxScale: showKr && scale * 3 < _krCaptionMaxScale ? _krCaptionMaxScale : scale * 3,
          prediction: prediction,
          krImages: krImages,
          krRaw: krRaw,
        );
      },
    );
  }
}

class CharaDetailPreviewDialog extends ConsumerStatefulWidget {
  final List<DirectoryPath> recordDirs;
  final int initialIdx;
  final List<CharaDetailRecord>? gridRecords;
  final RecordSource? gridSource;
  final String? gridRoot;

  /// Whether this preview was opened on top of other dialogs rather than in place of them.
  ///
  /// Carried into everything the preview opens in turn, so a dialog it hands over to replaces only
  /// the preview and leaves the dialogs underneath where they were.
  final bool over;

  const CharaDetailPreviewDialog({
    super.key,
    required this.recordDirs,
    required this.initialIdx,
    this.over = false,
    this.gridRecords,
    this.gridSource,
    this.gridRoot,
  });

  /// Shows the preview in place of every open dialog, or, with [over], on top of them.
  static void show(
    RefBase ref,
    List<DirectoryPath> recordDirs,
    int initialIdx, {
    bool over = false,
    List<CharaDetailRecord>? gridRecords,
    RecordSource? gridSource,
    String? gridRoot,
  }) {
    CardDialog.show(
      ref,
      (_) => CharaDetailPreviewDialog(
        recordDirs: recordDirs,
        initialIdx: initialIdx,
        over: over,
        gridRecords: gridRecords,
        gridSource: gridSource,
        gridRoot: gridRoot,
      ),
      over: over,
    );
  }

  @override
  ConsumerState<ConsumerStatefulWidget> createState() => _CharaDetailPreviewDialogState();
}

enum _PreviewMode { image, jp, kr }

class _CharaDetailPreviewDialogState extends ConsumerState<CharaDetailPreviewDialog> {
  _PreviewMode mode = _PreviewMode.image;
  void toggle(_PreviewMode next) => setState(() => mode = mode == next ? _PreviewMode.image : next);
  late int currentIdx = widget.initialIdx;

  @override
  Widget build(BuildContext context) {
    final recordDir = widget.recordDirs[currentIdx];
    final record = widget.gridRecords?.elementAtOrNull(currentIdx);
    final hasKr = isKoreanFactorApp && widget.gridSource != null && record != null && !record.isFriend;
    final showKr = hasKr && mode == _PreviewMode.kr;
    final krImages = hasKr ? ref.watch(_krPreviewImagesProvider(recordDir.path)).unwrapPrevious().asData?.value : null;
    final root = widget.gridRoot;
    final factor = showKr && root != null && !record.isInheritanceOnly
        ? ref.watch(krFactorPreviewProvider((root, recordDir.path, widget.gridSource!.name, record))).unwrapPrevious()
        : null;
    final raw = showKr
        ? _matchRawImages(
            ref.watch(krRawPreviewFeedProvider)(widget.gridSource!, record, recordDir.path),
            krImages,
            factor,
            inheritanceOnly: record.isInheritanceOnly,
          )
        : null;
    // Watch the memoized disk loads here in the build phase (not inside the
    // LayoutBuilder below, which runs during layout): re-running on resize /
    // overlay toggle reuses the cached value, so only navigating to another record
    // re-reads json. The overlay's prediction is read only while it is on. These
    // are async (FutureProvider) so the record data can come from OPFS on web; on
    // desktop the reads are fast local disk behind a resolved Future.
    final imageSizeAsync = ref.watch(imageSizeContainerProvider(recordDir.path));
    final imagePathsAsync = ref.watch(previewImagePathsProvider(recordDir.path));
    // The overlay is only meaningful while prediction.json exists; archiving drops
    // it. Gate on availability so the toggle isn't a dead button on archived
    // records, but keep the user's `overlay` preference so it re-applies when
    // navigating back to a record that still has predictions.
    final predictionAvailable = ref.watch(predictionAvailableProvider(recordDir.path)).value ?? false;
    final effectiveOverlay = mode == _PreviewMode.jp && predictionAvailable;
    final prediction = effectiveOverlay ? ref.watch(predictionContainerProvider(recordDir.path)).value : null;
    // Distinguish "still loading" from "loaded but missing/corrupt": the loaders
    // catch their own errors and resolve to null, so a null value past the load
    // frame is a genuine no-data case handled by _PreviewContent.
    final loading = imageSizeAsync.isLoading || imagePathsAsync.isLoading;
    final imagePaths = imagePathsAsync.value ?? const PreviewImagePaths();
    final selectedSourceStyle = OutlinedButton.styleFrom(
      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
    );
    final controls = <Widget>[
      if (predictionAvailable || hasKr)
        Tooltip(
          message: "$tr_preview.dialog.visualize_prediction.$effectiveOverlay.tooltip".tr(),
          child: OutlinedButton.icon(
            icon: Icon(effectiveOverlay ? Symbols.subtitles_off_rounded : Symbols.subtitles_rounded),
            label: Text(hasKr ? "JP 인식 결과" : "$tr_preview.dialog.visualize_prediction.$effectiveOverlay.label".tr()),
            style: hasKr && effectiveOverlay ? selectedSourceStyle : null,
            onPressed: predictionAvailable ? () => toggle(_PreviewMode.jp) : null,
          ),
        ),
      if (hasKr)
        OutlinedButton.icon(
          icon: const Icon(Symbols.subtitles_rounded),
          label: const Text('KR 인식 결과'),
          style: showKr ? selectedSourceStyle : null,
          onPressed: () => toggle(_PreviewMode.kr),
        ),
      if (effectiveOverlay) ...[
        const SizedBox(width: 8),
        Tooltip(
          message: "$tr_preview.dialog.report_button.tooltip".tr(),
          child: OutlinedButton.icon(
            icon: const Icon(Symbols.report_rounded),
            label: Text(
              "$tr_preview.dialog.report_button.label".tr(),
              style: const TextStyle(decoration: TextDecoration.lineThrough),
            ),
            onPressed: null,
          ),
        ),
      ],
      if (!hasKr) const Spacer(),
      // A sentence goes to [Disabled] too, not only to the inner [Tooltip]: `Disabled` wraps
      // its child in an `IgnorePointer`, which refuses hover as well as taps, so a `Tooltip`
      // inside it says nothing for exactly as long as the button is unavailable. Both are
      // needed -- `Disabled` mounts its own only while disabled, the inner one covers the
      // offered state.
      //
      // THE TWO SENTENCES ARE DIFFERENT, and that is the point of handing them separately.
      // The inner one names the action; the outer one names the reason there is no action,
      // because promising "shows the trainee one row above" to a button that cannot move is
      // announcing something that will not happen. Same split as
      // `report_import_dialog._stepButton`'s `tooltip` / `disabled_tooltip`.
      Disabled(
        disabled: currentIdx == 0,
        tooltip: "$tr_preview.dialog.up_button.disabled_tooltip".tr(),
        child: Tooltip(
          message: "$tr_preview.dialog.up_button.tooltip".tr(),
          child: OutlinedButton(
            child: const Icon(Symbols.arrow_upward_rounded),
            onPressed: () {
              setState(() {
                currentIdx = Math.clamp(0, currentIdx - 1, widget.recordDirs.length - 1);
              });
            },
          ),
        ),
      ),
      const SizedBox(width: 8),
      Disabled(
        disabled: currentIdx == widget.recordDirs.length - 1,
        tooltip: "$tr_preview.dialog.down_button.disabled_tooltip".tr(),
        child: Tooltip(
          message: "$tr_preview.dialog.down_button.tooltip".tr(),
          child: OutlinedButton(
            child: const Icon(Symbols.arrow_downward_rounded),
            onPressed: () {
              setState(() {
                currentIdx = Math.clamp(0, currentIdx + 1, widget.recordDirs.length - 1);
              });
            },
          ),
        ),
      ),
      if (!hasKr) const VerticalDivider(width: 20, indent: 8, endIndent: 8),
      Tooltip(
        message: "$tr_preview.dialog.close_button.tooltip".tr(),
        child: FilledButton.icon(
          icon: const Icon(Symbols.close_rounded),
          label: Text("$tr_preview.dialog.close_button.label".tr()),
          onPressed: () {
            CardDialog.dismiss(ref.base);
          },
        ),
      ),
    ];
    return CardDialog(
      dialogTitle: "$tr_preview.dialog.title".tr(),
      closeButtonTooltip: "$tr_preview.dialog.close_button.tooltip".tr(),
      usePageView: false,
      content: Expanded(
        child: GestureDetector(
          onSecondaryTap: () {
            CardDialog.dismiss(ref.base);
          },
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: Column(
              children: [
                Expanded(
                  flex: 2,
                  child: loading
                      ? const Center(child: CircularProgressIndicator())
                      : _PreviewContent(
                          recordDir: recordDir,
                          imageSize: imageSizeAsync.value,
                          imagePaths: imagePaths,
                          prediction: prediction,
                          overlay: effectiveOverlay,
                          showKr: showKr,
                          krImages: hasKr ? krImages ?? const {} : null,
                          krRaw: raw,
                        ),
                ),
                if (showKr) ...[
                  const Divider(height: 8),
                  Expanded(
                    child: KrRawPreviewList(capture: raw, inheritanceOnly: record.isInheritanceOnly),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      bottom: hasKr
          ? Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: controls)
          : IntrinsicHeight(
              child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: controls),
            ),
    );
  }
}
