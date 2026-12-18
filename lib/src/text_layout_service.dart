import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'custom_bubble_library.dart';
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

  static ui.Color effectiveTextColorFor(BubblePlacement bubble) {
    // Dark-fill gloom bubbles automatically lift very dark unstroked text to
    // crisp light ink so default #141518 captions remain 100% legible without
    // mutating the user's stored fontColorValue.
    var effectiveTextColor = ui.Color(bubble.fontColorValue);
    if (bubble.shape == BubbleShape.gloom &&
        bubble.fillOpacity >= .45 &&
        effectiveTextColor.computeLuminance() < .24) {
      final hasLightStroke = bubble.textStrokeWidth >= 1.5 &&
          ui.Color(bubble.textStrokeColorValue).computeLuminance() > .55;
      if (!hasLightStroke) {
        effectiveTextColor = const ui.Color(0xfff5f6fa);
      }
    }
    return effectiveTextColor;
  }

  _TextMetricsKey _metricsKey(BubblePlacement bubble) {
    final isCustom = bubble.shape == BubbleShape.custom;
    final requestedSize = bubble.textSizeMode == TextSizeMode.fit
        ? TextStyleLimits.maxFontSize
        : (bubble.fontSize.isFinite && bubble.fontSize > 0
            ? bubble.fontSize
            : TextStyleLimits.maxFontSize);
    return (
      bubble.caption.text,
      bubble.shape,
      isCustom ? (bubble.customBubbleStyleId ?? '') : '',
      isCustom ? CustomBubbleLibrary.instance.revision.value : 0,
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

    TextPainter create(double size, {bool stroke = false}) {
      final outline = stroke
          ? (ui.Paint()
            ..color = ui.Color(bubble.textStrokeColorValue)
            ..style = ui.PaintingStyle.stroke
            ..strokeJoin = ui.StrokeJoin.round
            ..strokeWidth = bubble.textStrokeWidth)
          : null;
      return TextPainter(
        text: TextSpan(
          text: bubble.caption.text,
          style: TextStyle(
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
            fontVariations: const <ui.FontVariation>[
              ui.FontVariation('wght', 600),
            ],
          ),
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

    bool fitsWithMetrics(TextPainter p, List<ui.LineMetrics> lines) =>
        p.height <= availableHeight + .0001 &&
        lines.every((line) => line.width <= availableWidth + .0001);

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
      effectiveSize = bubble.textSizeMode != TextSizeMode.fit
          ? requestedSize
          : math.min(requestedSize, math.max(TextStyleLimits.minFontSize, availableHeight * 0.45));
      painter = create(effectiveSize);
      metrics = painter.computeLineMetrics();
      didFit = fitsWithMetrics(painter, metrics);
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
        if (fitsWithMetrics(probe, probeMetrics)) {
          bracketLow = hint;
          bestPainter = probe;
          bestMetrics = probeMetrics;
          // Fast-path when resizing along a non-bottleneck axis (2 layouts total!)
          final tinyUp = math.min(TextStyleLimits.maxFontSize, hint + 0.04);
          if (tinyUp > hint) {
            final upProbe = create(tinyUp);
            final upMetrics = upProbe.computeLineMetrics();
            if (!fitsWithMetrics(upProbe, upMetrics)) {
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
                if (fitsWithMetrics(p, m)) {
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
            if (fitsWithMetrics(p, m)) {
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
            if (fitsWithMetrics(probe, probeMetrics)) {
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
        didFit = fitsWithMetrics(painter, metrics);
      } else {
        effectiveSize = TextStyleLimits.maxFontSize;
        painter = create(effectiveSize);
        metrics = painter.computeLineMetrics();
        didFit = fitsWithMetrics(painter, metrics);
        if (!didFit) {
          painter.dispose();
          effectiveSize = TextStyleLimits.minFontSize;
          painter = create(effectiveSize);
          metrics = painter.computeLineMetrics();
          didFit = fitsWithMetrics(painter, metrics);
          if (didFit) {
            var coldBestPainter = painter;
            var coldBestMetrics = metrics;
            var low = TextStyleLimits.minFontSize;
            var high = TextStyleLimits.maxFontSize;
            for (var attempt = 0; attempt < 14 && (high - low) > 0.04; attempt++) {
              final middle = (low + high) / 2;
              final probe = create(middle);
              final probeMetrics = probe.computeLineMetrics();
              if (fitsWithMetrics(probe, probeMetrics)) {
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
