import 'dart:convert';

import 'models.dart';

class ScriptImportOptions {
  const ScriptImportOptions(
      {this.text = true, this.style = true, this.geometry = true});
  final bool text, style, geometry;
}

/// Three-way field merge. Unchanged draft fields must never overwrite a newer
/// document or round hand-adjusted coordinates to exported integers.
List<BubblePlacement> mergeScriptPlacements(
  List<BubblePlacement> current,
  List<BubblePlacement> generated,
  List<CaptionLine> baseline, {
  ScriptImportOptions options = const ScriptImportOptions(),
  int scriptVersion = 3,
  Map<String, BubblePlacement>? globalCurrentById,
  Map<String, CaptionLine>? globalBaselineById,
  Set<String>? globalIncomingIds,
}) {
  final isV3OrNewer = scriptVersion >= 3;
  final byId = {
    for (final b in current)
      if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId: b
  };
  final originals = {
    for (final c in baseline)
      if (c.bubbleId.isNotEmpty) c.bubbleId: c
  };
  T pick<T>(T old, T incoming, T? original, bool enabled) =>
      enabled && incoming != original ? incoming : old;

  BubblePlacement mergeOne(
    BubblePlacement old,
    BubblePlacement incoming,
    CaptionLine? before,
  ) {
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
    return old.copyWith(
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
          ? (isV3OrNewer && options.style && initial?.tailStyle != null
              ? TailStyle.auto
              : old.tailStyle)
          : pick(old.tailStyle, incoming.tailStyle, initial?.tailStyle,
              options.style),
      customTailStyleId: spec?.customTailStyleId == null
          ? (isV3OrNewer &&
                  options.style &&
                  (initial?.customTailStyleId != null ||
                      (spec?.tailStyle != null &&
                          spec!.tailStyle != TailStyle.custom &&
                          spec.tailStyle != initial?.tailStyle))
              ? null
              : old.customTailStyleId)
          : pick(old.customTailStyleId, incoming.customTailStyleId,
              initial?.customTailStyleId, options.style),
      tailLength: spec?.tailLength == null
          ? (isV3OrNewer && options.style && initial?.tailLength != null
              ? TextStyleLimits.defaultTailLength
              : old.tailLength)
          : pick(old.tailLength, incoming.tailLength, initial?.tailLength,
              options.style),
      tailTipOffsetX: spec?.tailTipOffsetX == null
          ? (isV3OrNewer && options.geometry && initial?.tailTipOffsetX != null
              ? null
              : old.tailTipOffsetX)
          : pick(old.tailTipOffsetX, incoming.tailTipOffsetX,
              initial?.tailTipOffsetX, options.geometry),
      tailTipOffsetY: spec?.tailTipOffsetY == null
          ? (isV3OrNewer && options.geometry && initial?.tailTipOffsetY != null
              ? null
              : old.tailTipOffsetY)
          : pick(old.tailTipOffsetY, incoming.tailTipOffsetY,
              initial?.tailTipOffsetY, options.geometry),
      tailBaseAngle: spec?.tailBaseAngle == null
          ? (isV3OrNewer && options.geometry && initial?.tailBaseAngle != null
              ? null
              : old.tailBaseAngle)
          : pick(old.tailBaseAngle, incoming.tailBaseAngle,
              initial?.tailBaseAngle, options.geometry),
      tailBend: spec?.tailBend == null
          ? (isV3OrNewer && options.style && initial?.tailBend != null
              ? TextStyleLimits.defaultTailBend
              : old.tailBend)
          : pick(old.tailBend, incoming.tailBend, initial?.tailBend,
              options.style),
      tailWidth: spec?.tailWidth == null
          ? (isV3OrNewer && options.style && initial?.tailWidth != null
              ? TextStyleLimits.defaultTailWidth
              : old.tailWidth)
          : pick(old.tailWidth, incoming.tailWidth, initial?.tailWidth,
              options.style),
      customBubbleStyleId: spec?.customBubbleStyleId == null
          ? (options.style &&
                  ((isV3OrNewer && initial?.customBubbleStyleId != null) ||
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
          ? (isV3OrNewer && options.style && initial?.styleId != null
              ? null
              : old.styleId)
          : pick(
              old.styleId, incoming.styleId, initial?.styleId, options.style),
    );
  }

  String styleConflictSignature(BubblePlacement b) => jsonEncode([
        b.shape.name,
        b.tailDirection.name,
        b.tailStyle.name,
        b.customTailStyleId,
        double.parse(b.tailLength.toStringAsFixed(3)),
        double.parse(b.tailBend.toStringAsFixed(3)),
        double.parse(b.tailWidth.toStringAsFixed(3)),
        b.customBubbleStyleId,
        b.fontAssetId ?? b.fontFamily,
        b.fontDisplayName,
        b.fontColorValue,
        b.textSizeMode == TextSizeMode.fit
            ? TextStyleLimits.maxFontSize
            : double.parse(b.fontSize.toStringAsFixed(3)),
        double.parse(b.lineHeight.toStringAsFixed(3)),
        double.parse(b.strokeWidth.toStringAsFixed(3)),
        double.parse(b.fillOpacity.toStringAsFixed(3)),
        b.textSizeMode.name,
        double.parse(b.textStrokeWidth.toStringAsFixed(3)),
        b.textStrokeColorValue,
        double.parse(b.letterSpacing.toStringAsFixed(3)),
        b.textAlign.name,
        b.styleId,
      ]);

  // R12 & F11: Shared concurrent same-ID add conflict guard for ALL import
  // modes (both text=true and text=false), checking all enabled field groups.
  void verifyNoConcurrentAddConflict(
    BubblePlacement old,
    BubblePlacement incoming,
    CaptionLine? before,
  ) {
    final id = incoming.caption.bubbleId;
    if (before != null || id.isEmpty) return;
    // H07: If this bubble did not exist in baseline and was concurrently added
    // on a DIFFERENT page (`!byId.containsKey(id)`), block cross-page hijack
    // even when text/style happen to match!
    if (!byId.containsKey(id) && globalCurrentById?.containsKey(id) == true) {
      throw FormatException(
        '检测到跨页并发新增冲突：气泡 ID「$id」已在其他页面被独立新增，请修改草稿中的 @气泡ID 后再应用。',
      );
    }
    final candidate = mergeOne(old, incoming, null);
    final textConflict = options.text &&
        (old.caption.text != incoming.caption.text ||
            old.caption.speaker != incoming.caption.speaker);
    final geometryConflict = options.geometry &&
        ((old.x - incoming.x).abs() >= 0.01 ||
            (old.y - incoming.y).abs() >= 0.01 ||
            (old.width - incoming.width).abs() >= 0.01 ||
            (old.height - incoming.height).abs() >= 0.01 ||
            (old.x - candidate.x).abs() >= 0.01 ||
            (old.y - candidate.y).abs() >= 0.01 ||
            (old.width - candidate.width).abs() >= 0.01 ||
            (old.height - candidate.height).abs() >= 0.01 ||
            old.tailTipOffsetX != candidate.tailTipOffsetX ||
            old.tailTipOffsetY != candidate.tailTipOffsetY ||
            old.tailBaseAngle != candidate.tailBaseAngle);
    final styleConflict = options.style &&
        (styleConflictSignature(old) != styleConflictSignature(candidate) ||
            styleConflictSignature(old) != styleConflictSignature(incoming));
    if (textConflict || geometryConflict || styleConflict) {
      throw FormatException(
        '检测到并发新增冲突：气泡 ID「$id」在草稿和当前画布中均被独立新增且内容不一致，请修改草稿中的 @气泡ID 后再应用。',
      );
    }
  }

  // When text/membership import is disabled, never add, remove, or migrate
  // bubbles across pages — only patch style/geometry of bubbles already on
  // this page in their existing order.
  if (!options.text) {
    final generatedById = {
      for (final inc in generated)
        if (inc.caption.bubbleId.isNotEmpty) inc.caption.bubbleId: inc,
    };
    final patched = <BubblePlacement>[];
    for (final old in current) {
      final incoming = generatedById[old.caption.bubbleId];
      if (incoming == null) {
        patched.add(old);
        continue;
      }
      final before = originals[old.caption.bubbleId] ??
          globalBaselineById?[old.caption.bubbleId];
      verifyNoConcurrentAddConflict(old, incoming, before);
      if (before == null && old.caption.bubbleId.isNotEmpty) {
        patched.add(old);
      } else {
        patched.add(mergeOne(old, incoming, before));
      }
    }
    return patched;
  }

  final result = <BubblePlacement>[];
  for (final incoming in generated) {
    final id = incoming.caption.bubbleId;
    final old = id.isEmpty ? null : (byId[id] ?? globalCurrentById?[id]);
    final before =
        id.isEmpty ? null : (originals[id] ?? globalBaselineById?[id]);
    if (old == null) {
      // If a bubble existed in the draft baseline, was deleted concurrently in
      // `current`, and was left unchanged in the draft, do not resurrect it.
      if (before != null &&
          incoming.caption.text == before.text &&
          incoming.caption.speaker == before.speaker) {
        continue;
      }
      result.add(incoming);
      continue;
    }
    if (before == null && id.isNotEmpty) {
      verifyNoConcurrentAddConflict(old, incoming, before);
      result.add(old);
      continue;
    }
    result.add(mergeOne(old, incoming, before));
  }
  final resultIds = result.map((b) => b.caption.bubbleId).toSet();
  final baselineIds = <String>{
    for (final c in baseline)
      if (c.bubbleId.isNotEmpty) c.bubbleId,
    if (globalBaselineById != null) ...globalBaselineById.keys,
  };
  for (final b in current) {
    final id = b.caption.bubbleId;
    if (id.isNotEmpty &&
        !resultIds.contains(id) &&
        !baselineIds.contains(id) &&
        !(globalIncomingIds?.contains(id) ?? false)) {
      result.add(b);
      resultIds.add(id);
    }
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
