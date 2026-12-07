import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'models.dart';

/// One source-image-pixel layout for the inspector, preview and PNG exporter.
/// Fixed mode never changes the chosen size or truncates the caption. Auto mode
/// independently chooses the largest fitting original-pixel size in 8–200.
/// Callers
/// may warn on [TextLayoutResult.overflow]; rendering is clipped only by the page.
class TextLayoutService {
  const TextLayoutService();

  TextLayoutResult layout(BubblePlacement bubble, {bool includeStroke = true}) {
    final availableRect = textArea(bubble);
    final availableWidth = math.max(.0001, availableRect.width);
    final availableHeight = math.max(.0001, availableRect.height);
    final requestedSize = bubble.fontSize.isFinite && bubble.fontSize > 0
        ? bubble.fontSize
        : TextStyleLimits.maxFontSize;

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

    TextPainter create(double size, {bool stroke = false}) {
      final outline = ui.Paint()
        ..color = ui.Color(bubble.textStrokeColorValue)
        ..style = ui.PaintingStyle.stroke
        ..strokeJoin = ui.StrokeJoin.round
        ..strokeWidth = bubble.textStrokeWidth;
      return TextPainter(
        text: TextSpan(
          text: bubble.caption.text,
          style: TextStyle(
            color: stroke ? null : effectiveTextColor,
            foreground: stroke ? outline : null,
            fontFamily: bubble.fontFamily,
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

    bool fits(TextPainter painter) =>
        painter.height <= availableHeight + .0001 &&
        painter.computeLineMetrics().every(
              (line) => line.width <= availableWidth + .0001,
            );

    var effectiveSize = bubble.textSizeMode == TextSizeMode.fit
        ? TextStyleLimits.maxFontSize
        : requestedSize;
    var painter = create(effectiveSize);
    if (bubble.textSizeMode == TextSizeMode.fit && !fits(painter)) {
      painter.dispose();
      effectiveSize = TextStyleLimits.minFontSize;
      painter = create(effectiveSize);
      // Keep the complete paragraph at 8 even if it still overflows. Never
      // shrink below the readable lower bound or replace text with ellipses.
      if (fits(painter)) {
        painter.dispose();
        var low = TextStyleLimits.minFontSize;
        var high = TextStyleLimits.maxFontSize;
        for (var attempt = 0; attempt < 20; attempt++) {
          final middle = (low + high) / 2;
          painter = create(middle);
          if (fits(painter)) {
            low = middle;
          } else {
            high = middle;
          }
          painter.dispose();
        }
        effectiveSize = low;
        painter = create(effectiveSize);
      }
    }
    final metrics = painter.computeLineMetrics();
    return TextLayoutResult(
      painter: painter,
      strokePainter: includeStroke && bubble.textStrokeWidth > 0
          ? create(effectiveSize, stroke: true)
          : null,
      effectiveFontSize: effectiveSize,
      overflow: !fits(painter),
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
        math.min(shortest * .20, (shortest * .115).clamp(3.0, 22.0));
    final shoutDepth =
        math.min(shortest * .19, (shortest * .168).clamp(6.0, 35.0));
    final flashDepth =
        math.min(shortest * .215, (shortest * .20).clamp(6.5, 44.0));
    final wavyAmp =
        math.min(shortest * .085, (shortest * .050).clamp(2.5, 11.0));
    final gloomAmp =
        math.min(shortest * .055, (shortest * .032).clamp(1.6, 7.0));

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
    };
    final stroke = math.max(0.0, bubble.textStrokeWidth);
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
