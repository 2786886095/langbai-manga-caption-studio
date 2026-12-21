import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'custom_bubble_library.dart';
import 'font_library.dart';
import 'models.dart';

class TextLayoutMetrics {
  const TextLayoutMetrics({
    required this.effectiveFontSize,
    required this.overflow,
    required this.availableRect,
    required this.lineCount,
    required this.painterHeight,
  });

  final double effectiveFontSize;
  final bool overflow;
  final ui.Rect availableRect;
  final int lineCount;
  final double painterHeight;
}

typedef _TextMetricsKey = (
  String,
  BubbleShape,
  String,
  int,
  double,
  double,
  String,
  String,
  double,
  double,
  double,
  ui.TextAlign,
  TextSizeMode,
  double,
);

const int _maxTextMetricsCacheEntries = 512;
final LinkedHashMap<_TextMetricsKey, TextLayoutMetrics> _textMetricsCache =
    LinkedHashMap<_TextMetricsKey, TextLayoutMetrics>();
const int _maxSizeHintEntries = 256;
final LinkedHashMap<(String, BubbleShape, String), double> _sizeHintCache =
    LinkedHashMap<(String, BubbleShape, String), double>();
bool _systemFontsListenerAttached = false;

void clearTextLayoutCache() {
  _textMetricsCache.clear();
  _sizeHintCache.clear();
}

int get debugTextLayoutMetricsCacheLength => _textMetricsCache.length;

void _ensureSystemFontsInvalidationHook() {
  if (_systemFontsListenerAttached) return;
  try {
    PaintingBinding.instance.systemFonts.addListener(clearTextLayoutCache);
    _systemFontsListenerAttached = true;
  } catch (_) {
    // PaintingBinding may not be initialized in pure Dart tests.
  }
}

/// One source-image-pixel layout for the inspector, preview and PNG exporter.
/// Fixed mode never changes the chosen size or truncates the caption. Auto mode
/// independently chooses the largest fitting original-pixel size in 8–200.
/// Callers
/// may warn on [TextLayoutResult.overflow]; rendering is clipped only by the page.
class TextLayoutService {
  const TextLayoutService();

  static const String _zcoolXiaoWeiAssetId =
      'sha256:a42b620140f493db42f741351dfbf343c0936d58588ee8004b8b2a218d997ff1:face0';
  static const String _zcoolXiaoWeiHashPrefix =
      'BCS_Font_a42b620140f493db42f741351dfbf343c0936d58588ee8004b8b2a218d997ff1';
  static const String _longCangAssetId =
      'sha256:e5bf2c3f24ef2327c6f136d8f73e2f9dfdf44896fdbeb35a9515f44777bb91bc:face0';
  static const String _longCangHashPrefix =
      'BCS_Font_e5bf2c3f24ef2327c6f136d8f73e2f9dfdf44896fdbeb35a9515f44777bb91bc';

  /// Upstream `ZCOOLXiaoWei-Regular.ttf` contains known defective glyphs:
  /// - Inverted inner-hole winding producing solid black blocks:
  ///   回/圃/圄/圊/崮/徊/痼/蛔
  /// - Wrong/corrupted glyph shapes:
  ///   灭 (missing top bar, looks like 火), 庭 (drawn with 疒 radical),
  ///   棘 (drawn identically to 刺).
  static const Set<int> _zcoolXiaoWeiDefectiveRunes = <int>{
    0x706D, // 灭
    0x5EAD, // 庭
    0x68D8, // 棘
    0x56DE, // 回
    0x5703, // 圃
    0x5704, // 圄
    0x570A, // 圊
    0x5D2E, // 崮
    0x5F8A, // 徊
    0x75FC, // 痼
    0x86D4, // 蛔
  };

  /// Upstream `LongCang-Regular.ttf` draws 柘 (U+67D8) with 扌 like 拓.
  static const Set<int> _longCangDefectiveRunes = <int>{
    0x67D8, // 柘
  };

  static bool _isZcoolXiaoWei(String? family, String? assetId) {
    if (assetId == _zcoolXiaoWeiAssetId) return true;
    if (family == null || family.isEmpty) return false;
    return family == 'ZCOOL XiaoWei' ||
        family == '站酷小薇' ||
        family == '站酷小薇体' ||
        family.startsWith(_zcoolXiaoWeiHashPrefix);
  }

  static bool _isLongCang(String? family, String? assetId) {
    if (assetId == _longCangAssetId) return true;
    if (family == null || family.isEmpty) return false;
    return family == 'Long Cang' ||
        family == '龙藏体' ||
        family.startsWith(_longCangHashPrefix);
  }

  static String defectFallbackTargetFor(String? family, String? assetId) {
    final isZcool = _isZcoolXiaoWei(family, assetId);
    final isLongCang = !isZcool && _isLongCang(family, assetId);
    var target = isZcool
        ? 'Noto Serif SC'
        : isLongCang
            ? 'LXGW WenKai'
            : defaultBubbleFontFamily;
    // Never fall back onto the same family that owns the defective outline.
    if (target == family) {
      target = 'LXGW WenKai';
    }
    return target;
  }

  static bool _isPrivateUseRune(int rune) =>
      (rune >= 0xe000 && rune <= 0xf8ff) ||
      (rune >= 0xf0000 && rune <= 0xffffd) ||
      (rune >= 0x100000 && rune <= 0x10fffd);

  static bool _isSequenceJoinerOrModifier(int rune) =>
      rune == 0x200d || // ZWJ
      (rune >= 0x0300 && rune <= 0x036f) || // Combining diacritics
      (rune >= 0xfe00 && rune <= 0xfe0f) || // Variation selectors
      (rune >= 0xe0020 && rune <= 0xe007f) || // Emoji TAG chars
      (rune >= 0xe0100 && rune <= 0xe01ef); // IVS

  /// Returns the bundled fallback family that must be preloaded if [text]
  /// triggers a defective-glyph substitution under [family] / [assetId], or
  /// `null` when no extra defect-repair font is needed.
  static String? defectFallbackFamilyFor(
    String? family, {
    String? assetId,
    required String text,
    SfntFontMetadata? metadata,
  }) {
    if (text.isEmpty) return null;
    final isZcool = _isZcoolXiaoWei(family, assetId);
    final isLongCang = !isZcool && _isLongCang(family, assetId);
    for (final rune in text.runes) {
      final hit = (isZcool && _zcoolXiaoWeiDefectiveRunes.contains(rune)) ||
          (isLongCang && _longCangDefectiveRunes.contains(rune)) ||
          (metadata != null && metadata.hasDefectiveOutline(rune));
      if (hit) {
        return defectFallbackTargetFor(family, assetId);
      }
    }
    return null;
  }

  /// Builds a caption [TextSpan] that automatically routes known upstream wrong
  /// glyphs AND dynamically detected TrueType outline defects (inverted-hole
  /// solid black blocks or empty 0-contour shells on BOTH bundled and
  /// user-imported fonts) to a verified clean bundled fallback font with
  /// matched weight. Never substitutes to a fallback that lacks the glyph.
  static TextSpan buildCaptionTextSpan(
    String text,
    TextStyle baseStyle, {
    String? fontAssetId,
    SfntFontMetadata? metadata,
  }) {
    if (text.isEmpty) {
      return TextSpan(text: text, style: baseStyle);
    }
    final family = baseStyle.fontFamily;
    final isZcool = _isZcoolXiaoWei(family, fontAssetId);
    final isLongCang = !isZcool && _isLongCang(family, fontAssetId);
    final resolvedMeta = metadata ??
        (family != null && family.isNotEmpty
            ? FontLibrary.instance
                .cachedMetadataFor(family, assetId: fontAssetId)
            : null);

    final preferredFallback = defectFallbackTargetFor(family, fontAssetId);
    final libraryLoaded = FontLibrary.instance.fallbackFontsLoaded ||
        FontLibrary.instance.extendedFallbackLoaded;

    String? repairFamilyForRune(int rune) {
      final knownWrong =
          (isZcool && _zcoolXiaoWeiDefectiveRunes.contains(rune)) ||
              (isLongCang && _longCangDefectiveRunes.contains(rune));
      final dynamicDefect =
          resolvedMeta != null && resolvedMeta.hasDefectiveOutline(rune);
      if (!knownWrong && !dynamicDefect) return null;

      // Always verify that the chosen repair font actually covers `rune` cleanly
      // once fallback metadata is available so we never replace a PUA/rare glyph
      // with a missing tofu box.
      final verified = FontLibrary.instance.findCleanFallbackFamilyForRune(
        rune,
        preferredFamily: preferredFallback,
        excludeFamily: family,
      );
      if (verified != null) return verified;
      if (knownWrong) return preferredFallback;
      if (libraryLoaded) return null;
      // Before fallback fonts finish loading (e.g. cold startup or pure unit
      // tests), only speculatively repair non-PUA standard Unicode code points.
      if (_isPrivateUseRune(rune)) return null;
      return preferredFallback;
    }

    TextStyle styleForFallback(String fallbackFamily) {
      final isVariableFallback = fallbackFamily == defaultBubbleFontFamily ||
          fallbackFamily == 'Noto Serif SC';
      final List<ui.FontVariation>? fallbackVariations;
      if (isZcool && fallbackFamily == 'Noto Serif SC') {
        // Match ZCOOL XiaoWei's lighter Regular stroke density instead of heavy 600.
        fallbackVariations = const <ui.FontVariation>[
          ui.FontVariation('wght', 430),
        ];
      } else if (isVariableFallback) {
        final existingWght = baseStyle.fontVariations
            ?.where((v) => v.axis == 'wght')
            .firstOrNull
            ?.value;
        final safeWght = existingWght != null && existingWght >= 300
            ? existingWght.clamp(300.0, 900.0).toDouble()
            : 600.0;
        fallbackVariations = <ui.FontVariation>[
          ui.FontVariation('wght', safeWght),
        ];
      } else {
        fallbackVariations = baseStyle.fontVariations;
      }
      return baseStyle.copyWith(
        fontFamily: fallbackFamily,
        fontFamilyFallback: appUiFontFamilyFallback,
        fontWeight: ui.FontWeight.w400,
        fontVariations: fallbackVariations,
      );
    }

    var hasAnyRepair = false;
    final runes = text.runes.toList(growable: false);
    final targets = List<String?>.filled(runes.length, null);
    for (var i = 0; i < runes.length; i++) {
      final rune = runes[i];
      if (i > 0 && _isSequenceJoinerOrModifier(rune)) {
        // Keep ZWJ / variation selectors / TAG / combining marks attached to
        // the preceding rune's span so grapheme/emoji shaping never splits.
        targets[i] = targets[i - 1];
        continue;
      }
      final target = repairFamilyForRune(rune);
      if (target != null) {
        targets[i] = target;
        hasAnyRepair = true;
      }
    }
    if (!hasAnyRepair) {
      return TextSpan(text: text, style: baseStyle);
    }

    final fallbackStyles = <String, TextStyle>{};
    final children = <InlineSpan>[];
    final buffer = StringBuffer();
    String? currentTarget = targets[0];
    buffer.writeCharCode(runes[0]);
    for (var i = 1; i < runes.length; i++) {
      final nextTarget = targets[i];
      if (nextTarget != currentTarget) {
        children.add(TextSpan(
          text: buffer.toString(),
          style: currentTarget == null
              ? null
              : fallbackStyles.putIfAbsent(
                  currentTarget,
                  () => styleForFallback(currentTarget!),
                ),
        ));
        buffer.clear();
        currentTarget = nextTarget;
      }
      buffer.writeCharCode(runes[i]);
    }
    if (buffer.isNotEmpty) {
      children.add(TextSpan(
        text: buffer.toString(),
        style: currentTarget == null
            ? null
            : fallbackStyles.putIfAbsent(
                currentTarget,
                () => styleForFallback(currentTarget!),
              ),
      ));
    }
    return TextSpan(style: baseStyle, children: children);
  }

  /// Unified dark-background automatic text contrast rule shared across
  /// workspace canvas, bubble frame editor preview, and MCP preview.
  static ui.Color resolveCustomBubbleContrastTextColor({
    required ui.Color requestedColor,
    CustomBubbleStyle? customStyle,
    double instanceFillOpacity = 1.0,
    int? recipeFillColorOverride,
    double? recipeFillOpacityOverride,
    double textStrokeWidth = 0.0,
    int textStrokeColorValue = 0xff000000,
  }) {
    final hasLightStroke = textStrokeWidth >= 1.5 &&
        ui.Color(textStrokeColorValue).computeLuminance() > .55;
    if (requestedColor.computeLuminance() >= .24 || hasLightStroke) {
      return requestedColor;
    }
    final safeInstanceOpacity =
        instanceFillOpacity.isFinite ? instanceFillOpacity.clamp(0.0, 1.0) : 1.0;
    final recipeFillInt =
        recipeFillColorOverride ?? customStyle?.recipeFillColorValue;
    final recipeOpacity =
        recipeFillOpacityOverride ?? customStyle?.recipeFillOpacity ?? 1.0;
    final effectiveOpacity = safeInstanceOpacity * recipeOpacity;
    if (effectiveOpacity < .45) return requestedColor;

    final isDarkRecipe =
        recipeFillInt != null && ui.Color(recipeFillInt).computeLuminance() < .24;
    final recText = customStyle?.recommendedTextColorValue;
    final isDarkImported = customStyle != null &&
        customStyle.editorRecipe == null &&
        recipeFillColorOverride == null &&
        recText != null &&
        ui.Color(recText).computeLuminance() > .65;
    if (isDarkRecipe || isDarkImported) {
      return recText != null && ui.Color(recText).computeLuminance() > .45
          ? ui.Color(recText)
          : const ui.Color(0xfff5f6fa);
    }
    return requestedColor;
  }

  static ui.Color effectiveTextColorFor(BubblePlacement bubble) {
    // Dark-fill gloom or dark custom bubbles automatically lift very dark
    // unstroked text to crisp light ink so default #141518 captions remain
    // 100% legible without mutating the user's stored fontColorValue (so
    // switching back to a white bubble never leaves white-on-white text).
    final requested = ui.Color(bubble.fontColorValue);
    final hasLightStroke = bubble.textStrokeWidth >= 1.5 &&
        ui.Color(bubble.textStrokeColorValue).computeLuminance() > .55;
    if (requested.computeLuminance() < .24 && !hasLightStroke) {
      if (bubble.shape == BubbleShape.gloom && bubble.fillOpacity >= .45) {
        return const ui.Color(0xfff5f6fa);
      }
      if (bubble.shape == BubbleShape.custom &&
          bubble.customBubbleStyleId?.isNotEmpty == true) {
        final style = CustomBubbleLibrary.instance
            .styleFor(bubble.customBubbleStyleId);
        if (style != null) {
          return resolveCustomBubbleContrastTextColor(
            requestedColor: requested,
            customStyle: style,
            instanceFillOpacity: bubble.fillOpacity,
            textStrokeWidth: bubble.textStrokeWidth,
            textStrokeColorValue: bubble.textStrokeColorValue,
          );
        }
      }
    }
    return requested;
  }

  _TextMetricsKey _metricsKey(BubblePlacement bubble) {
    final isCustom = bubble.shape == BubbleShape.custom;
    final isEmptyFit = bubble.textSizeMode == TextSizeMode.fit &&
        bubble.caption.text.trim().isEmpty;
    final requestedSize =
        (bubble.textSizeMode == TextSizeMode.fit && !isEmptyFit)
            ? TextStyleLimits.maxFontSize
            : (bubble.fontSize.isFinite && bubble.fontSize > 0
                ? bubble.fontSize
                : TextStyleLimits.maxFontSize);
    return (
      bubble.caption.text,
      bubble.shape,
      isCustom ? (bubble.customBubbleStyleId ?? '') : '',
      isCustom ? CustomBubbleLibrary.instance.activeRevision : 0,
      bubble.width,
      bubble.height,
      bubble.fontFamily,
      bubble.fontAssetId ?? '',
      requestedSize,
      bubble.lineHeight,
      bubble.letterSpacing,
      bubble.textAlign,
      bubble.textSizeMode,
      bubble.textStrokeWidth,
    );
  }

  TextLayoutMetrics? _lookupMetrics(_TextMetricsKey key) {
    final hit = _textMetricsCache.remove(key);
    if (hit != null) {
      _textMetricsCache[key] = hit;
    }
    return hit;
  }

  void _storeMetrics(_TextMetricsKey key, TextLayoutMetrics value) {
    _textMetricsCache.remove(key);
    _textMetricsCache[key] = value;
    while (_textMetricsCache.length > _maxTextMetricsCacheEntries) {
      _textMetricsCache.remove(_textMetricsCache.keys.first);
    }
  }

  /// Fast cached typography measurement for inspector labels and mode switches
  /// (returns O(1) on cache hit without building or laying out any TextPainter).
  TextLayoutMetrics measureMetrics(BubblePlacement bubble) {
    _ensureSystemFontsInvalidationHook();
    final key = _metricsKey(bubble);
    final cached = _lookupMetrics(key);
    if (cached != null) return cached;
    final result = layout(bubble, includeStroke: false);
    final metrics = TextLayoutMetrics(
      effectiveFontSize: result.effectiveFontSize,
      overflow: result.overflow,
      availableRect: result.availableRect,
      lineCount: result.lineCount,
      painterHeight: result.painter.height,
    );
    result.dispose();
    return metrics;
  }

  TextLayoutResult layout(BubblePlacement bubble, {bool includeStroke = true}) {
    _ensureSystemFontsInvalidationHook();
    final key = _metricsKey(bubble);
    final cachedMetrics = _lookupMetrics(key);
    final availableRect = cachedMetrics?.availableRect ?? textArea(bubble);
    final availableWidth = math.max(.0001, availableRect.width);
    final availableHeight = math.max(.0001, availableRect.height);
    final requestedSize = bubble.fontSize.isFinite && bubble.fontSize > 0
        ? bubble.fontSize
        : TextStyleLimits.maxFontSize;
    final effectiveTextColor = effectiveTextColorFor(bubble);

    final cachedMeta = FontLibrary.instance.cachedMetadataFor(
      bubble.fontFamily,
      assetId: bubble.fontAssetId,
    );
    final targetWght = cachedMeta?.recommendedWght(target: 600.0) ?? 600.0;

    TextPainter create(double size, {bool stroke = false}) {
      final outline = stroke
          ? (ui.Paint()
            ..color = ui.Color(bubble.textStrokeColorValue)
            ..style = ui.PaintingStyle.stroke
            ..strokeCap = ui.StrokeCap.round
            ..strokeJoin = ui.StrokeJoin.round
            ..strokeWidth = bubble.textStrokeWidth)
          : null;
      final baseStyle = TextStyle(
        color: stroke ? null : effectiveTextColor,
        foreground: outline,
        fontFamily: bubble.fontFamily,
        fontFamilyFallback: bubbleFontFamilyFallbackFor(bubble.fontFamily),
        fontSize: size,
        height: bubble.lineHeight,
        letterSpacing: bubble.letterSpacing,
        // Drive semi-bold weight through the OpenType `wght` axis while
        // keeping FontStyle weight at w400 so Skia/FreeType WebGL glyph
        // atlases never synthesize fake-bold (`FT_Outline_EmboldenXY`)
        // and clip tall CJK ascenders on variable (usWeightClass 100/200)
        // or single-face Regular (usWeightClass 400) fonts.
        fontWeight: ui.FontWeight.w400,
        fontVariations: <ui.FontVariation>[
          ui.FontVariation('wght', targetWght),
        ],
      );
      return TextPainter(
        text: buildCaptionTextSpan(
          bubble.caption.text,
          baseStyle,
          fontAssetId: bubble.fontAssetId,
          metadata: cachedMeta,
        ),
        textAlign: bubble.textAlign,
        textDirection: ui.TextDirection.ltr,
      )..layout(minWidth: availableWidth, maxWidth: availableWidth);
    }

    if (cachedMetrics != null) {
      final painter = create(cachedMetrics.effectiveFontSize);
      return TextLayoutResult(
        painter: painter,
        strokePainter: includeStroke && bubble.textStrokeWidth > 0
            ? create(cachedMetrics.effectiveFontSize, stroke: true)
            : null,
        effectiveFontSize: cachedMetrics.effectiveFontSize,
        overflow: cachedMetrics.overflow,
        availableRect: cachedMetrics.availableRect,
        lineCount: cachedMetrics.lineCount,
        paintOffset: ui.Offset(
          cachedMetrics.availableRect.left,
          cachedMetrics.availableRect.center.dy - painter.height / 2,
        ),
      );
    }

    bool fitsWithMetrics(TextPainter p, List<ui.LineMetrics> lines, double size) {
      // When lineHeight < 1.0 (e.g. 0.8), painter.height can shrink below the
      // actual glyph cap-to-descender span `(lines - 1) * size * lineHeight + size`,
      // which would let auto-fit inflate a single line up to 1.25x availableHeight.
      final effectiveHeight = bubble.lineHeight < 1.0 && lines.isNotEmpty
          ? math.max(
              p.height,
              (lines.length - 1) * size * bubble.lineHeight + size,
            )
          : p.height;
      return effectiveHeight <= availableHeight + .0001 &&
          lines.every((line) => line.width <= availableWidth + .0001);
    }

    final hintKey = (
      bubble.caption.bubbleId.isNotEmpty
          ? 'id:${bubble.caption.bubbleId}'
          : 'len:${bubble.caption.text.length}',
      bubble.shape,
      bubble.fontFamily,
    );
    double effectiveSize;
    TextPainter painter;
    List<ui.LineMetrics> metrics;
    bool didFit;

    if (bubble.textSizeMode != TextSizeMode.fit ||
        bubble.caption.text.trim().isEmpty) {
      final lineCountEstimate = math.max(1, '\n'.allMatches(bubble.caption.text).length + 1);
      final lineH = math.max(1.0, bubble.lineHeight);
      final safeEmptyFit =
          availableHeight / (lineCountEstimate * lineH) * 0.45;
      effectiveSize = bubble.textSizeMode != TextSizeMode.fit
          ? requestedSize
          : math.min(
              requestedSize,
              math.max(TextStyleLimits.minFontSize, safeEmptyFit),
            );
      painter = create(effectiveSize);
      metrics = painter.computeLineMetrics();
      didFit = fitsWithMetrics(painter, metrics, effectiveSize);
    } else {
      // Warm-start bracketed search: during bubble resize the new fitting size
      // is almost always within a few pixels of the previous frame's result,
      // cutting WASM CanvasKit TextPainter.layout() calls from 16 down to 2–7!
      final hint = _sizeHintCache[hintKey];
      double? bracketLow;
      double? bracketHigh;
      TextPainter? bestPainter;
      List<ui.LineMetrics>? bestMetrics;

      if (hint != null &&
          hint > TextStyleLimits.minFontSize &&
          hint < TextStyleLimits.maxFontSize) {
        final probe = create(hint);
        final probeMetrics = probe.computeLineMetrics();
        if (fitsWithMetrics(probe, probeMetrics, hint)) {
          bracketLow = hint;
          bestPainter = probe;
          bestMetrics = probeMetrics;
          // Fast-path when resizing along a non-bottleneck axis (2 layouts total!)
          final tinyUp = math.min(TextStyleLimits.maxFontSize, hint + 0.04);
          if (tinyUp > hint) {
            final upProbe = create(tinyUp);
            final upMetrics = upProbe.computeLineMetrics();
            if (!fitsWithMetrics(upProbe, upMetrics, tinyUp)) {
              bracketHigh = tinyUp;
              upProbe.dispose();
            } else {
              bracketLow = tinyUp;
              bestPainter.dispose();
              bestPainter = upProbe;
              bestMetrics = upMetrics;
              var step = 2.0;
              while (bracketLow! < TextStyleLimits.maxFontSize) {
                final next = math.min(
                  TextStyleLimits.maxFontSize,
                  bracketLow + step,
                );
                final p = create(next);
                final m = p.computeLineMetrics();
                if (fitsWithMetrics(p, m, next)) {
                  bracketLow = next;
                  bestPainter!.dispose();
                  bestPainter = p;
                  bestMetrics = m;
                  step *= 2.5;
                } else {
                  bracketHigh = next;
                  p.dispose();
                  break;
                }
              }
            }
          }
        } else {
          bracketHigh = hint;
          probe.dispose();
          var step = 2.0;
          while (bracketHigh! > TextStyleLimits.minFontSize) {
            final next = math.max(
              TextStyleLimits.minFontSize,
              bracketHigh - step,
            );
            final p = create(next);
            final m = p.computeLineMetrics();
            if (fitsWithMetrics(p, m, next)) {
              bracketLow = next;
              bestPainter = p;
              bestMetrics = m;
              break;
            } else {
              bracketHigh = next;
              p.dispose();
              step *= 2.5;
            }
          }
        }
      }

      if (bestPainter != null && bracketLow != null) {
        var low = bracketLow;
        var high = bracketHigh ?? TextStyleLimits.maxFontSize;
        if (high > low + 0.04) {
          for (var attempt = 0; attempt < 14 && (high - low) > 0.04; attempt++) {
            final middle = (low + high) / 2;
            final probe = create(middle);
            final probeMetrics = probe.computeLineMetrics();
            if (fitsWithMetrics(probe, probeMetrics, middle)) {
              low = middle;
              bestPainter!.dispose();
              bestPainter = probe;
              bestMetrics = probeMetrics;
            } else {
              high = middle;
              probe.dispose();
            }
          }
        }
        effectiveSize = low;
        painter = bestPainter!;
        metrics = bestMetrics!;
        didFit = true;
      } else if (bracketHigh != null && bracketLow == null) {
        // Even minFontSize did not fit during downward bracketing.
        effectiveSize = TextStyleLimits.minFontSize;
        painter = create(effectiveSize);
        metrics = painter.computeLineMetrics();
        didFit = fitsWithMetrics(painter, metrics, effectiveSize);
      } else {
        effectiveSize = TextStyleLimits.maxFontSize;
        painter = create(effectiveSize);
        metrics = painter.computeLineMetrics();
        didFit = fitsWithMetrics(painter, metrics, effectiveSize);
        if (!didFit) {
          painter.dispose();
          effectiveSize = TextStyleLimits.minFontSize;
          painter = create(effectiveSize);
          metrics = painter.computeLineMetrics();
          didFit = fitsWithMetrics(painter, metrics, effectiveSize);
          if (didFit) {
            var coldBestPainter = painter;
            var coldBestMetrics = metrics;
            var low = TextStyleLimits.minFontSize;
            var high = TextStyleLimits.maxFontSize;
            for (var attempt = 0; attempt < 14 && (high - low) > 0.04; attempt++) {
              final middle = (low + high) / 2;
              final probe = create(middle);
              final probeMetrics = probe.computeLineMetrics();
              if (fitsWithMetrics(probe, probeMetrics, middle)) {
                low = middle;
                coldBestPainter.dispose();
                coldBestPainter = probe;
                coldBestMetrics = probeMetrics;
              } else {
                high = middle;
                probe.dispose();
              }
            }
            effectiveSize = low;
            painter = coldBestPainter;
            metrics = coldBestMetrics;
            didFit = true;
          }
        }
      }
      _sizeHintCache.remove(hintKey);
      _sizeHintCache[hintKey] = effectiveSize;
      while (_sizeHintCache.length > _maxSizeHintEntries) {
        _sizeHintCache.remove(_sizeHintCache.keys.first);
      }
    }

    final overflow = !didFit;
    _storeMetrics(
      key,
      TextLayoutMetrics(
        effectiveFontSize: effectiveSize,
        overflow: overflow,
        availableRect: availableRect,
        lineCount: metrics.length,
        painterHeight: painter.height,
      ),
    );

    return TextLayoutResult(
      painter: painter,
      strokePainter: includeStroke && bubble.textStrokeWidth > 0
          ? create(effectiveSize, stroke: true)
          : null,
      effectiveFontSize: effectiveSize,
      overflow: overflow,
      availableRect: availableRect,
      lineCount: metrics.length,
      paintOffset: ui.Offset(
        availableRect.left,
        availableRect.center.dy - painter.height / 2,
      ),
    );
  }

  /// The same interior margins previously used by auto-fit; plain text uses
  /// its complete rectangle. A text outline reserves its own half-stroke.
  ui.Rect textArea(BubblePlacement bubble) {
    final width = math.max(.0001, bubble.width);
    final height = math.max(.0001, bubble.height);
    final shortest = math.min(width, height);

    // Compute safe interior text rectangles matching each shape's real contour
    // in bubble_painter.dart. Decorative shapes use _ClosedOrbit (ellipse when
    // square-ish, flat-sided stadium/pill when wide or tall), so we must not
    // apply an extra circular shrink on top of the decorative rim inset—doing
    // so squashed wide thought/shout/flash bubbles down to 41–53% height and
    // trapped auto-fit at tiny 2-line sizes.
    (double, double) orbitSafeBox({
      required double inset,
      required double pillThreshold,
      required double ellipseW,
      required double ellipseH,
      required double pillShortFill,
    }) {
      final innerW = math.max(.0001, width - inset * 2);
      final innerH = math.max(.0001, height - inset * 2);
      final ellipseBoxW = innerW * ellipseW;
      final ellipseBoxH = innerH * ellipseH;

      final wideAspect = innerW / innerH;
      final tallAspect = innerH / innerW;
      final blendStart = math.max(1.15, pillThreshold - 0.45);
      final capSpan = math.sqrt(math.max(0.0, 1.0 - pillShortFill * pillShortFill));

      if (wideAspect > blendStart) {
        final t = ((wideAspect - blendStart) / (pillThreshold - blendStart))
            .clamp(0.0, 1.0);
        final s = t * t * (3.0 - 2.0 * t);
        final pillW = math.max(
          ellipseBoxW,
          (innerW - innerH) + innerH * capSpan,
        );
        final pillH = innerH * pillShortFill;
        return (
          ellipseBoxW + (pillW - ellipseBoxW) * s,
          ellipseBoxH + (pillH - ellipseBoxH) * s,
        );
      }
      if (tallAspect > blendStart) {
        final t = ((tallAspect - blendStart) / (pillThreshold - blendStart))
            .clamp(0.0, 1.0);
        final s = t * t * (3.0 - 2.0 * t);
        // Horizontal text glyphs sit flush to the left/right edges without
        // vertical half-leading cushion, so keep narrow tall pills slightly
        // tighter horizontally than wide pills are vertically.
        final tallShortFill = (pillShortFill - 0.06).clamp(.62, .84);
        final tallCapSpan =
            math.sqrt(math.max(0.0, 1.0 - tallShortFill * tallShortFill));
        final pillW = innerW * tallShortFill;
        final pillH = math.max(
          ellipseBoxH,
          (innerH - innerW) + innerW * tallCapSpan,
        );
        return (
          ellipseBoxW + (pillW - ellipseBoxW) * s,
          ellipseBoxH + (pillH - ellipseBoxH) * s,
        );
      }
      return (ellipseBoxW, ellipseBoxH);
    }

    final thoughtInset =
        math.min(shortest * .20, math.max(3.0, shortest * .115));
    final shoutDepth =
        math.min(shortest * .19, math.max(6.0, shortest * .16));
    final flashDepth =
        math.min(shortest * .215, math.max(6.5, shortest * .195));
    final wavyAmp =
        math.min(shortest * .085, math.max(2.5, shortest * .050));
    final gloomAmp =
        math.min(shortest * .055, math.max(1.6, shortest * .032));

    final stroke = math.max(0.0, bubble.textStrokeWidth);
    if (bubble.shape == BubbleShape.custom) {
      final style =
          CustomBubbleLibrary.instance.styleFor(bubble.customBubbleStyleId);
      if (style != null) {
        return style.textAreaFor(width, height, stroke: stroke);
      }
      return ui.Rect.fromCenter(
        center: ui.Offset(width / 2, height / 2),
        width: math.max(.0001, width * .76 - stroke),
        height: math.max(.0001, height * .68 - stroke),
      );
    }

    final (boxW, boxH) = switch (bubble.shape) {
      BubbleShape.ellipse || BubbleShape.whisper => (width * .78, height * .68),
      BubbleShape.rounded => (width * .86, height * .78),
      BubbleShape.thought => orbitSafeBox(
          inset: thoughtInset,
          pillThreshold: 1.65,
          ellipseW: .75,
          ellipseH: .70,
          pillShortFill: .88,
        ),
      BubbleShape.shout => orbitSafeBox(
          inset: shoutDepth * .94,
          pillThreshold: 1.85,
          ellipseW: .74,
          ellipseH: .66,
          pillShortFill: .80,
        ),
      BubbleShape.flash => orbitSafeBox(
          inset: flashDepth * .90,
          pillThreshold: 1.85,
          ellipseW: .74,
          ellipseH: .66,
          pillShortFill: .80,
        ),
      BubbleShape.wavy => orbitSafeBox(
          inset: wavyAmp * 1.65,
          pillThreshold: 1.85,
          ellipseW: .75,
          ellipseH: .70,
          pillShortFill: .86,
        ),
      BubbleShape.gloom => orbitSafeBox(
          inset: gloomAmp * 1.80,
          pillThreshold: 1.85,
          ellipseW: .75,
          ellipseH: .70,
          pillShortFill: .84,
        ),
      BubbleShape.softGlow => (width * .76, height * .66),
      BubbleShape.electric => (width * .84, height * .76),
      BubbleShape.plainText => (width, height),
      BubbleShape.custom => (width * .76, height * .68),
    };
    return ui.Rect.fromCenter(
      center: ui.Offset(width / 2, height / 2),
      width: math.max(.0001, boxW - stroke),
      height: math.max(.0001, boxH - stroke),
    );
  }
}

class TextLayoutResult {
  const TextLayoutResult({
    required this.painter,
    required this.strokePainter,
    required this.effectiveFontSize,
    required this.overflow,
    required this.availableRect,
    required this.lineCount,
    required this.paintOffset,
  });

  final TextPainter painter;
  final TextPainter? strokePainter;
  final double effectiveFontSize;
  final bool overflow;
  // Coordinates relative to the placement's top-left, in original pixels.
  final ui.Rect availableRect;
  final int lineCount;
  final ui.Offset paintOffset;

  void paint(ui.Canvas canvas, ui.Offset placementOrigin) {
    final origin = placementOrigin + paintOffset;
    strokePainter?.paint(canvas, origin);
    painter.paint(canvas, origin);
  }

  void dispose() {
    painter.dispose();
    strokePainter?.dispose();
  }
}
