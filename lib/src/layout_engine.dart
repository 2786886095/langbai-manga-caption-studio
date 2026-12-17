import 'dart:math' as math;
import 'dart:ui' as ui;
import 'models.dart';

class LayoutEngine {
  const LayoutEngine();

  List<BubblePlacement> arrange(
    List<CaptionLine> captions, {
    required int imageWidth,
    required int imageHeight,
    TextSizeMode defaultTextSizeMode = TextSizeMode.fit,
    double defaultManualFontSize = 34,
  }) {
    if (captions.isEmpty) return const [];
    final margin = imageWidth * .045;
    final gap = imageHeight * .025;
    final columns = captions.length == 1 ? 1 : 2;
    final maxWidth = (imageWidth - margin * 2 - (columns - 1) * gap) / columns;
    final bubbleWidth = math.min(imageWidth * .42, maxWidth);
    final placements = <BubblePlacement>[];
    for (var i = 0; i < captions.length; i++) {
      final spec = captions[i].layout;
      final column = i % columns;
      final row = i ~/ columns;
      final estimatedLines = math.max(
        2,
        (captions[i].text.runes.length / 8).ceil(),
      );
      var height = math.min(
        imageHeight * .27,
        imageHeight * (.09 + estimatedLines * .035),
      );
      var width = bubbleWidth;
      if (spec?.width != null) width = spec!.width!;
      if (spec?.widthPercent != null) {
        width = imageWidth * spec!.widthPercent! / 100;
      }
      if (spec?.height != null) height = spec!.height!;
      if (spec?.heightPercent != null) {
        height = imageHeight * spec!.heightPercent! / 100;
      }
      final maxImgW = math.max(1.0, imageWidth.toDouble());
      final maxImgH = math.max(1.0, imageHeight.toDouble());
      width = width.isFinite ? width.clamp(1.0, maxImgW).toDouble() : bubbleWidth.clamp(1.0, maxImgW).toDouble();
      height = height.isFinite ? height.clamp(1.0, maxImgH).toDouble() : (maxImgH * 0.16).clamp(1.0, maxImgH).toDouble();
      var x = column == 0 ? margin : imageWidth - margin - width;
      var y = margin + row * (imageHeight * .22 + gap);
      if (spec?.positionPreset != null) {
        final preset = spec!.positionPreset!;
        if (preset.startsWith('左')) x = margin;
        if (preset.startsWith('中') || preset == '居中') {
          x = (imageWidth - width) / 2;
        }
        if (preset.startsWith('右')) x = imageWidth - margin - width;
        if (preset.endsWith('上')) y = margin;
        if (preset.endsWith('中') || preset == '居中') {
          y = (imageHeight - height) / 2;
        }
        if (preset.endsWith('下')) y = imageHeight - margin - height;
      }
      if (spec?.xPercent != null && spec?.yPercent != null) {
        x = imageWidth * spec!.xPercent! / 100;
        y = imageHeight * spec.yPercent! / 100;
      }
      if (spec?.x != null && spec?.y != null) {
        x = spec!.x!;
        y = spec.y!;
      }
      x = (x.isFinite ? x : 0.0).clamp(0.0, math.max(0.0, imageWidth - width)).toDouble();
      y = (y.isFinite ? y : 0.0).clamp(0.0, math.max(0.0, imageHeight - height)).toDouble();
      placements.add(
        BubblePlacement(
          caption: captions[i],
          x: x,
          y: y,
          width: width,
          height: height,
          tailX: .5,
          shape: spec?.shape ?? BubbleShape.ellipse,
          tailDirection: spec?.tailDirection ??
              (column == 0 ? TailDirection.downRight : TailDirection.downLeft),
          tailStyle: spec?.tailStyle ?? TailStyle.auto,
          customTailStyleId: spec?.customTailStyleId,
          tailLength: (spec?.tailLength ?? TextStyleLimits.defaultTailLength)
              .clamp(TextStyleLimits.minTailLength,
                  TextStyleLimits.maxTailLength),
          tailTipOffsetX: spec?.tailTipOffsetX?.clamp(
            -TextStyleLimits.maxTailTipOffset,
            TextStyleLimits.maxTailTipOffset,
          ),
          tailTipOffsetY: spec?.tailTipOffsetY?.clamp(
            -TextStyleLimits.maxTailTipOffset,
            TextStyleLimits.maxTailTipOffset,
          ),
          tailBaseAngle: spec?.tailBaseAngle,
          tailBend: (spec?.tailBend ?? TextStyleLimits.defaultTailBend).clamp(
            TextStyleLimits.minTailBend,
            TextStyleLimits.maxTailBend,
          ),
          tailWidth:
              (spec?.tailWidth ?? TextStyleLimits.defaultTailWidth).clamp(
            TextStyleLimits.minTailWidth,
            TextStyleLimits.maxTailWidth,
          ),
          customBubbleStyleId: spec?.customBubbleStyleId,
          fontFamily: normalizeBubbleFontFamily(spec?.fontFamily),
          fontDisplayName: spec?.fontDisplayName,
          fontAssetId: spec?.fontAssetId,
          styleId: spec?.styleId,
          fontColorValue: spec?.fontColorValue ?? 0xff141518,
          fontSize: spec?.fontSize ??
              ((spec?.textSizeMode ?? defaultTextSizeMode) == TextSizeMode.fit
                  ? TextStyleLimits.maxFontSize
                  : defaultManualFontSize.clamp(TextStyleLimits.minFontSize,
                      TextStyleLimits.maxFontSize)),
          textSizeMode: spec?.textSizeMode ?? defaultTextSizeMode,
          textStrokeWidth: spec?.textStrokeWidth ?? 0,
          textStrokeColorValue: spec?.textStrokeColorValue ?? 0xff000000,
          letterSpacing: spec?.letterSpacing ?? 0,
          textAlign: spec?.textAlign ?? ui.TextAlign.center,
          lineHeight: spec?.lineHeight ?? 1.25,
          strokeWidth: spec?.strokeWidth ?? 3,
          fillOpacity: spec?.fillOpacity ?? 1,
        ),
      );
    }
    return placements;
  }
}
