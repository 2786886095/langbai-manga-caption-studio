import 'dart:convert';

import 'models.dart';

class ScriptImportOptions {
  const ScriptImportOptions(
      {this.text = true, this.style = true, this.geometry = true});
  final bool text, style, geometry;
}

/// Three-way field merge. Unchanged draft fields must never overwrite a newer
/// document or round hand-adjusted coordinates to exported integers.
List<BubblePlacement> mergeScriptPlacements(List<BubblePlacement> current,
    List<BubblePlacement> generated, List<CaptionLine> baseline,
    {ScriptImportOptions options = const ScriptImportOptions()}) {
  final byId = {
    for (final b in current)
      if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId: b
  };
  final originals = {
    for (final c in baseline)
      if (c.bubbleId.isNotEmpty) c.bubbleId: c
  };
  final result = <BubblePlacement>[];
  T pick<T>(T old, T incoming, T? original, bool enabled) =>
      enabled && incoming != original ? incoming : old;
  for (final incoming in generated) {
    final old =
        incoming.caption.bubbleId.isEmpty ? null : byId[incoming.caption.bubbleId];
    if (old == null) {
      if (options.text) result.add(incoming);
      continue;
    }
    final before = originals[incoming.caption.bubbleId];
    final spec = incoming.caption.layout;
    final initial = before?.layout;
    final fontChanged = options.style &&
        spec?.fontFamily != null &&
        spec?.fontFamily != initial?.fontFamily;
    final assetChanged = options.style &&
        spec?.fontAssetId != null &&
        spec?.fontAssetId != initial?.fontAssetId;
    final widthChanged = options.geometry &&
        ((spec?.width != null && spec?.width != initial?.width) ||
            (spec?.widthPercent != null &&
                spec?.widthPercent != initial?.widthPercent));
    final heightChanged = options.geometry &&
        ((spec?.height != null && spec?.height != initial?.height) ||
            (spec?.heightPercent != null &&
                spec?.heightPercent != initial?.heightPercent));
    final nextWidth = widthChanged ? incoming.width : old.width;
    final nextHeight = heightChanged ? incoming.height : old.height;
    var incomingX = incoming.x;
    var incomingY = incoming.y;
    final preset = spec?.positionPreset;
    if (preset != null) {
      // A position-only import preserves hand-sized rectangles. Adjust the
      // preset anchor from the generator's default size to that retained size.
      if (spec?.x == null && spec?.xPercent == null) {
        if (preset.startsWith('右')) incomingX += incoming.width - nextWidth;
        if (preset.startsWith('中') || preset == '居中') {
          incomingX += (incoming.width - nextWidth) / 2;
        }
      }
      if (spec?.y == null && spec?.yPercent == null) {
        if (preset.endsWith('下')) incomingY += incoming.height - nextHeight;
        if (preset.endsWith('中') || preset == '居中') {
          incomingY += (incoming.height - nextHeight) / 2;
        }
      }
    }
    final xChanged = options.geometry &&
        ((spec?.x != null && spec?.x != initial?.x) ||
            (spec?.xPercent != null && spec?.xPercent != initial?.xPercent) ||
            (preset != null && preset != initial?.positionPreset));
    final yChanged = options.geometry &&
        ((spec?.y != null && spec?.y != initial?.y) ||
            (spec?.yPercent != null && spec?.yPercent != initial?.yPercent) ||
            (preset != null && preset != initial?.positionPreset));
    result.add(old.copyWith(
      caption: old.caption.copyWith(
          speaker: pick(old.caption.speaker, incoming.caption.speaker,
              before?.speaker, options.text),
          text: pick(old.caption.text, incoming.caption.text, before?.text,
              options.text)),
      x: xChanged ? incomingX : old.x,
      y: yChanged ? incomingY : old.y,
      width: nextWidth,
      height: nextHeight,
      shape: spec?.shape == null
          ? old.shape
          : pick(old.shape, incoming.shape, initial?.shape, options.style),
      tailDirection: spec?.tailDirection == null
          ? old.tailDirection
          : pick(old.tailDirection, incoming.tailDirection,
              initial?.tailDirection, options.style),
      tailStyle: spec?.tailStyle == null
          ? (options.style && initial?.tailStyle != null
              ? TailStyle.auto
              : old.tailStyle)
          : pick(old.tailStyle, incoming.tailStyle, initial?.tailStyle,
              options.style),
      customTailStyleId: spec?.customTailStyleId == null
          ? (options.style &&
                  (initial?.customTailStyleId != null ||
                      (spec?.tailStyle != null &&
                          spec!.tailStyle != TailStyle.custom &&
                          spec.tailStyle != initial?.tailStyle))
              ? null
              : old.customTailStyleId)
          : pick(old.customTailStyleId, incoming.customTailStyleId,
              initial?.customTailStyleId, options.style),
      tailLength: spec?.tailLength == null
          ? (options.style && initial?.tailLength != null
              ? TextStyleLimits.defaultTailLength
              : old.tailLength)
          : pick(old.tailLength, incoming.tailLength, initial?.tailLength,
              options.style),
      tailTipOffsetX: spec?.tailTipOffsetX == null
          ? (options.geometry && initial?.tailTipOffsetX != null
              ? null
              : old.tailTipOffsetX)
          : pick(old.tailTipOffsetX, incoming.tailTipOffsetX,
              initial?.tailTipOffsetX, options.geometry),
      tailTipOffsetY: spec?.tailTipOffsetY == null
          ? (options.geometry && initial?.tailTipOffsetY != null
              ? null
              : old.tailTipOffsetY)
          : pick(old.tailTipOffsetY, incoming.tailTipOffsetY,
              initial?.tailTipOffsetY, options.geometry),
      tailBaseAngle: spec?.tailBaseAngle == null
          ? (options.geometry && initial?.tailBaseAngle != null
              ? null
              : old.tailBaseAngle)
          : pick(old.tailBaseAngle, incoming.tailBaseAngle,
              initial?.tailBaseAngle, options.geometry),
      tailBend: spec?.tailBend == null
          ? (options.style && initial?.tailBend != null
              ? TextStyleLimits.defaultTailBend
              : old.tailBend)
          : pick(old.tailBend, incoming.tailBend, initial?.tailBend,
              options.style),
      tailWidth: spec?.tailWidth == null
          ? (options.style && initial?.tailWidth != null
              ? TextStyleLimits.defaultTailWidth
              : old.tailWidth)
          : pick(old.tailWidth, incoming.tailWidth, initial?.tailWidth,
              options.style),
      customBubbleStyleId: spec?.customBubbleStyleId == null
          ? (options.style &&
                  (initial?.customBubbleStyleId != null ||
                      (spec?.shape != null &&
                          spec!.shape != BubbleShape.custom &&
                          spec.shape != initial?.shape))
              ? null
              : old.customBubbleStyleId)
          : pick(old.customBubbleStyleId, incoming.customBubbleStyleId,
              initial?.customBubbleStyleId, options.style),
      fontFamily:
          (fontChanged || assetChanged) ? incoming.fontFamily : old.fontFamily,
      fontAssetId: fontChanged && !assetChanged
          ? null
          : (spec?.fontAssetId == null
              ? old.fontAssetId
              : pick(old.fontAssetId, incoming.fontAssetId,
                  initial?.fontAssetId, options.style)),
      fontDisplayName: fontChanged || assetChanged
          ? incoming.fontDisplayName
          : old.fontDisplayName,
      fontColorValue: spec?.fontColorValue == null
          ? old.fontColorValue
          : pick(old.fontColorValue, incoming.fontColorValue,
              initial?.fontColorValue, options.style),
      fontSize: spec?.fontSize == null
          ? old.fontSize
          : pick(old.fontSize, incoming.fontSize, initial?.fontSize,
              options.style),
      lineHeight: spec?.lineHeight == null
          ? old.lineHeight
          : pick(old.lineHeight, incoming.lineHeight, initial?.lineHeight,
              options.style),
      strokeWidth: spec?.strokeWidth == null
          ? old.strokeWidth
          : pick(old.strokeWidth, incoming.strokeWidth, initial?.strokeWidth,
              options.style),
      fillOpacity: spec?.fillOpacity == null
          ? old.fillOpacity
          : pick(old.fillOpacity, incoming.fillOpacity, initial?.fillOpacity,
              options.style),
      textSizeMode: spec?.textSizeMode == null
          ? old.textSizeMode
          : pick(old.textSizeMode, incoming.textSizeMode, initial?.textSizeMode,
              options.style),
      textStrokeWidth: spec?.textStrokeWidth == null
          ? old.textStrokeWidth
          : pick(old.textStrokeWidth, incoming.textStrokeWidth,
              initial?.textStrokeWidth, options.style),
      textStrokeColorValue: spec?.textStrokeColorValue == null
          ? old.textStrokeColorValue
          : pick(old.textStrokeColorValue, incoming.textStrokeColorValue,
              initial?.textStrokeColorValue, options.style),
      letterSpacing: spec?.letterSpacing == null
          ? old.letterSpacing
          : pick(old.letterSpacing, incoming.letterSpacing,
              initial?.letterSpacing, options.style),
      textAlign: spec?.textAlign == null
          ? old.textAlign
          : pick(old.textAlign, incoming.textAlign, initial?.textAlign,
              options.style),
      styleId: spec?.styleId == null
          ? (options.style && initial?.styleId != null ? null : old.styleId)
          : pick(
              old.styleId, incoming.styleId, initial?.styleId, options.style),
    ));
  }
  if (!options.text) {
    final ids = result.map((b) => b.caption.bubbleId).toSet();
    result.addAll(current.where((b) => !ids.contains(b.caption.bubbleId)));
  }
  return result;
}

String linkedTextStyleKey(BubblePlacement b) => jsonEncode([
      b.fontAssetId ?? b.fontFamily,
      b.fontDisplayName,
      b.textSizeMode == TextSizeMode.fit
          ? TextStyleLimits.maxFontSize
          : b.fontSize,
      b.fontColorValue,
      b.lineHeight,
      b.textSizeMode.name,
      b.letterSpacing,
      b.textAlign.name,
      b.textStrokeWidth,
      b.textStrokeColorValue,
    ]);

/// Call on the entire candidate project BEFORE mutating the live document.
/// One changed definition updates the linked group. Conflicting changed/new
/// definitions are rejected, never resolved by an arbitrary last object.
List<BubblePlacement> mergeLinkedStyleChanges(
    List<BubblePlacement> before, List<BubblePlacement> after,
    {bool applyStyle = true}) {
  if (!applyStyle) return List.of(after);
  final originals = {
    for (final b in before)
      if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId: b
  };
  final groups = <String, List<BubblePlacement>>{};
  for (final b in after) {
    if (b.styleId?.isNotEmpty == true) {
      groups.putIfAbsent(b.styleId!, () => []).add(b);
    }
  }
  final definitions = <String, BubblePlacement>{};
  for (final entry in groups.entries) {
    final changed = entry.value.where((b) {
      final old = originals[b.caption.bubbleId];
      return old != null &&
          old.styleId == b.styleId &&
          linkedTextStyleKey(old) != linkedTextStyleKey(b);
    }).toList();
    final candidates = changed.isEmpty ? entry.value : changed;
    if (candidates.map(linkedTextStyleKey).toSet().length > 1) {
      throw FormatException('关联文字样式“${entry.key}”有多个不同定义。'
          '请统一字体、字号、文字描边等字段，或解除该样式关联后再应用。');
    }
    definitions[entry.key] = candidates.first;
  }
  return [
    for (final b in after)
      if (definitions[b.styleId] case final source?)
        b.copyWith(
            fontFamily: source.fontFamily,
            fontAssetId: source.fontAssetId,
            fontDisplayName: source.fontDisplayName,
            fontSize: source.fontSize,
            fontColorValue: source.fontColorValue,
            lineHeight: source.lineHeight,
            textSizeMode: source.textSizeMode,
            letterSpacing: source.letterSpacing,
            textAlign: source.textAlign,
            textStrokeWidth: source.textStrokeWidth,
            textStrokeColorValue: source.textStrokeColorValue)
      else
        b,
  ];
}
