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

    // Compute exact inscribed-oval text areas inside each decorative contour so
    // automatic 8–200 font sizing never lets corner glyphs touch cloud puffs,
    // burst valleys, melting waves, or uni-flash needles at any aspect ratio.
    double ovalFactor(
      double side,
      double inset,
      double ovalScale,
      double minFactor,
      double maxFactor,
    ) {
      final inner = math.max(.0001, side - inset * 2);
      return ((inner * ovalScale) / side).clamp(minFactor, maxFactor);
    }

    final thoughtInset = math.min(shortest * .20, (shortest * .12).clamp(4.0, 24.0));
    final burstInset = math.min(shortest * .21, (shortest * .172).clamp(6.0, 36.0));
    final flashInset = math.min(shortest * .23, (shortest * .212).clamp(6.5, 46.0));
    final wavyInset = math.min(shortest * .12, (shortest * .066).clamp(3.0, 14.0));

    final widthFactor = switch (bubble.shape) {
      BubbleShape.ellipse || BubbleShape.whisper => .78,
      BubbleShape.rounded => .84,
      BubbleShape.shout => ovalFactor(width, burstInset, .76, .40, .68),
      BubbleShape.thought => ovalFactor(width, thoughtInset, .78, .44, .74),
      BubbleShape.flash => ovalFactor(width, flashInset, .76, .38, .66),
      BubbleShape.wavy => ovalFactor(width, wavyInset, .76, .46, .72),
      BubbleShape.gloom => .74,
      BubbleShape.softGlow => .72,
      BubbleShape.electric => .80,
      BubbleShape.plainText => 1.0,
    };
    final heightFactor = switch (bubble.shape) {
      BubbleShape.ellipse || BubbleShape.whisper => .68,
      BubbleShape.rounded => .72,
      BubbleShape.shout => ovalFactor(height, burstInset, .68, .38, .58),
      BubbleShape.thought => ovalFactor(height, thoughtInset, .70, .42, .64),
      BubbleShape.flash => ovalFactor(height, flashInset, .72, .36, .52),
      BubbleShape.wavy => ovalFactor(height, wavyInset, .68, .44, .62),
      BubbleShape.gloom => .64,
      BubbleShape.softGlow => .62,
      BubbleShape.electric => .70,
      BubbleShape.plainText => 1.0,
    };
    final stroke = math.max(0.0, bubble.textStrokeWidth);
    return ui.Rect.fromCenter(
      center: ui.Offset(width / 2, height / 2),
      width: math.max(.0001, width * widthFactor - stroke),
      height: math.max(.0001, height * heightFactor - stroke),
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
