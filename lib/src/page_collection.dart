import 'dart:math' as math;

import 'models.dart';

List<ImagePage> mergeImagePages(
  List<ImagePage> existing,
  List<ImagePage> additions, {
  bool replace = false,
}) {
  final result = <ImagePage>[if (!replace) ...existing, ...additions];
  for (var i = 0; i < result.length; i++) {
    result[i].orderRank = i;
  }
  return result;
}

/// Inserts [additions] at [insertAt] (clamped to `[0, existing.length]`) while
/// preserving every existing page's ID, captions, placements, and stickers.
List<ImagePage> insertImagePages(
  List<ImagePage> existing,
  List<ImagePage> additions, {
  required int insertAt,
}) {
  final index = insertAt.clamp(0, existing.length);
  final result = <ImagePage>[
    ...existing.sublist(0, index),
    ...additions,
    ...existing.sublist(index),
  ];
  for (var i = 0; i < result.length; i++) {
    result[i].orderRank = i;
  }
  return result;
}

/// Removes the page at [index] and computes the next clean selected page index.
({List<ImagePage> pages, int nextSelectedPage}) removeImagePageAt(
  List<ImagePage> existing,
  int index, {
  required int selectedPage,
}) {
  if (index < 0 || index >= existing.length) {
    return (
      pages: List<ImagePage>.of(existing),
      nextSelectedPage:
          existing.isEmpty ? 0 : selectedPage.clamp(0, existing.length - 1),
    );
  }
  final result = <ImagePage>[
    ...existing.sublist(0, index),
    ...existing.sublist(index + 1),
  ];
  for (var i = 0; i < result.length; i++) {
    result[i].orderRank = i;
  }
  final nextSelected = result.isEmpty
      ? 0
      : selectedPage > index
          ? (selectedPage - 1).clamp(0, result.length - 1)
          : selectedPage.clamp(0, result.length - 1);
  return (pages: result, nextSelectedPage: nextSelected);
}

/// Replaces the page at [index] with [replacement] while keeping
/// [replacement]'s fresh `pageId` (required so immutable asset pools and
/// incremental project storage never collide with the replaced image bytes).
///
/// When [keepAnnotations] is true, existing bubbles, captions, and placed image
/// elements are carried over and proportionally scaled/clamped if dimensions
/// changed.
List<ImagePage> replaceImagePageAt(
  List<ImagePage> existing,
  int index,
  ImagePage replacement, {
  bool keepAnnotations = true,
}) {
  if (index < 0 || index >= existing.length) {
    return List<ImagePage>.of(existing);
  }
  final previous = existing[index];
  if (keepAnnotations) {
    final oldW = math.max(1, previous.originalWidth).toDouble();
    final oldH = math.max(1, previous.originalHeight).toDouble();
    final newW = math.max(1, replacement.originalWidth).toDouble();
    final newH = math.max(1, replacement.originalHeight).toDouble();
    final sx = newW / oldW;
    final sy = newH / oldH;
    final sameDimensions = previous.originalWidth == replacement.originalWidth &&
        previous.originalHeight == replacement.originalHeight;

    final transferredPlacements = <BubblePlacement>[];
    for (final bubble in previous.placements) {
      if (sameDimensions) {
        transferredPlacements.add(bubble.copyWith());
        continue;
      }
      final minW = math.min(newW, 1.0);
      final minH = math.min(newH, 1.0);
      final scaledW = (bubble.width * sx).clamp(minW, newW).toDouble();
      final scaledH = (bubble.height * sy).clamp(minH, newH).toDouble();
      final scaledX =
          (bubble.x * sx).clamp(0.0, math.max(0.0, newW - scaledW)).toDouble();
      final scaledY =
          (bubble.y * sy).clamp(0.0, math.max(0.0, newH - scaledH)).toDouble();
      final scaledFontSize = bubble.textSizeMode == TextSizeMode.fixed
          ? (bubble.fontSize * math.min(sx, sy))
              .clamp(
                TextStyleLimits.minFontSize,
                TextStyleLimits.maxFontSize,
              )
              .toDouble()
          : bubble.fontSize;
      transferredPlacements.add(
        bubble.copyWith(
          x: scaledX,
          y: scaledY,
          width: scaledW,
          height: scaledH,
          fontSize: scaledFontSize,
        ),
      );
    }
    replacement.placements = transferredPlacements;
    replacement.captions =
        transferredPlacements.map((bubble) => bubble.caption).toList();
    replacement.placedImages = [
      for (final item in previous.placedImages)
        if (sameDimensions)
          item.copyWith(image: item.image.clone())
        else
          () {
            final minW = math.min(newW, 1.0);
            final minH = math.min(newH, 1.0);
            final scaledW = (item.width * sx).clamp(minW, newW).toDouble();
            final scaledH = (item.height * sy).clamp(minH, newH).toDouble();
            final scaledX = (item.x * sx)
                .clamp(0.0, math.max(0.0, newW - scaledW))
                .toDouble();
            final scaledY = (item.y * sy)
                .clamp(0.0, math.max(0.0, newH - scaledH))
                .toDouble();
            return item.copyWith(
              image: item.image.clone(),
              x: scaledX,
              y: scaledY,
              width: scaledW,
              height: scaledH,
            );
          }(),
    ];
    replacement.approved = previous.approved;
  }

  final result = List<ImagePage>.of(existing);
  result[index] = replacement;
  for (var i = 0; i < result.length; i++) {
    result[i].orderRank = i;
  }
  return result;
}

/// Keeps the user's hand-tuned geometry and appearance when only the script
/// text changes. Newly-added lines still use the generated layout.
List<BubblePlacement> preserveEditedPlacements(
  List<BubblePlacement> existing,
  List<BubblePlacement> generated,
  List<CaptionLine> captions,
) {
  final result = [...generated];
  final byId = <String, BubblePlacement>{
    for (final bubble in existing)
      if (bubble.caption.bubbleId.isNotEmpty) bubble.caption.bubbleId: bubble,
  };
  for (var i = 0; i < result.length && i < captions.length; i++) {
    final id = captions[i].bubbleId;
    final previous = id.isNotEmpty ? byId[id] : null;
    final layout = captions[i].layout;
    final hasExplicitGeometry = layout != null &&
        (layout.x != null ||
            layout.y != null ||
            layout.width != null ||
            layout.height != null ||
            layout.xPercent != null ||
            layout.yPercent != null ||
            layout.widthPercent != null ||
            layout.heightPercent != null ||
            layout.positionPreset != null);
    final retained =
        previous ?? (id.isEmpty && i < existing.length ? existing[i] : null);
    if (retained != null && hasExplicitGeometry) {
      // A default is for new objects, not an implicit style edit when an
      // existing script object only supplies fresh geometry.
      result[i] = result[i].copyWith(
        textSizeMode: layout.textSizeMode ?? retained.textSizeMode,
        fontSize: layout.fontSize ?? retained.fontSize,
      );
    }
    if (retained != null && !hasExplicitGeometry) {
      // Keep manual placement, but explicit style directives are authoritative.
      final nextShape = layout?.shape ?? retained.shape;
      final nextCustomBubbleStyleId = layout?.customBubbleStyleId != null
          ? layout!.customBubbleStyleId
          : (nextShape != BubbleShape.custom
              ? null
              : retained.customBubbleStyleId);
      final nextTailStyle = layout?.tailStyle ?? retained.tailStyle;
      final nextCustomTailStyleId = layout?.customTailStyleId != null
          ? layout!.customTailStyleId
          : (nextTailStyle != TailStyle.custom &&
                  nextTailStyle != TailStyle.auto
              ? null
              : retained.customTailStyleId);
      result[i] = retained.copyWith(
        caption: captions[i],
        shape: nextShape,
        customBubbleStyleId: nextCustomBubbleStyleId,
        tailDirection: layout?.tailDirection,
        tailStyle: nextTailStyle,
        customTailStyleId: nextCustomTailStyleId,
        tailLength: layout?.tailLength,
        tailTipOffsetX: layout?.tailTipOffsetX ?? retained.tailTipOffsetX,
        tailTipOffsetY: layout?.tailTipOffsetY ?? retained.tailTipOffsetY,
        tailBaseAngle: layout?.tailBaseAngle ?? retained.tailBaseAngle,
        tailBend: layout?.tailBend,
        tailWidth: layout?.tailWidth,
        hasExplicitTailLength: layout?.tailLength != null
            ? true
            : retained.hasExplicitTailLength,
        hasExplicitTailBend:
            layout?.tailBend != null ? true : retained.hasExplicitTailBend,
        hasExplicitTailWidth:
            layout?.tailWidth != null ? true : retained.hasExplicitTailWidth,
        fontFamily: layout?.fontFamily == null
            ? null
            : normalizeBubbleFontFamily(layout!.fontFamily),
        fontAssetId: (layout?.fontAssetId != null || layout?.fontFamily != null)
            ? layout?.fontAssetId
            : retained.fontAssetId,
        fontDisplayName:
            (layout?.fontAssetId != null || layout?.fontFamily != null)
                ? layout?.fontDisplayName
                : retained.fontDisplayName,
        textSizeMode: layout?.textSizeMode,
        textStrokeWidth: layout?.textStrokeWidth,
        textStrokeColorValue: layout?.textStrokeColorValue,
        letterSpacing: layout?.letterSpacing,
        textAlign: layout?.textAlign,
        styleId: layout?.styleId ?? retained.styleId,
        fontColorValue: layout?.fontColorValue,
        fontSize: layout?.fontSize,
        lineHeight: layout?.lineHeight,
        strokeWidth: layout?.strokeWidth,
        fillOpacity: layout?.fillOpacity,
      );
    }
  }
  return result;
}
