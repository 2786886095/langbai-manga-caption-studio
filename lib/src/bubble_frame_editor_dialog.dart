import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';

import 'app_localization.dart';
import 'app_theme.dart';
import 'bubble_combo_tail_section.dart';
import 'bubble_painter.dart';
import 'custom_bubble_library.dart';
import 'custom_tail_library.dart';
import 'interactive_bubble_guide.dart';
import 'models.dart';
import 'text_context_menu.dart';
import 'text_layout_service.dart';

enum BubbleFrameBaseShape {
  roundedRect,
  oval,
  chamfer,
  doubleFrame,
  cloud,
  burst,
  wavy,
  softGlow,
  blank,
}

enum BubbleFrameStrokeStyle {
  solid,
  dashed,
  doubleLine,
}

/// Normalized freehand stroke (`points` in 0..1 relative to design canvas).
@immutable
class BubbleFreehandStroke {
  const BubbleFreehandStroke({
    required this.points,
    required this.colorValue,
    required this.width,
  });

  final List<Offset> points;
  final int colorValue;
  final double width;

  Map<String, Object?> toJson() => {
        'colorValue': colorValue,
        'width': width,
        'points': [
          for (final p in points)
            [
              double.parse(p.dx.toStringAsFixed(4)),
              double.parse(p.dy.toStringAsFixed(4)),
            ],
        ],
      };

  factory BubbleFreehandStroke.fromJson(Map<String, dynamic> json) {
    final rawPts = json['points'] as List? ?? const [];
    final pts = <Offset>[];
    for (final item in rawPts) {
      if (item is List && item.length >= 2) {
        final x = (item[0] as num?)?.toDouble();
        final y = (item[1] as num?)?.toDouble();
        if (x != null && y != null && x.isFinite && y.isFinite) {
          pts.add(Offset(x.clamp(0.0, 1.0), y.clamp(0.0, 1.0)));
        }
      }
    }
    return BubbleFreehandStroke(
      points: pts,
      colorValue: (json['colorValue'] as num?)?.toInt() ?? 0xff17181b,
      width: ((json['width'] as num?)?.toDouble() ?? 6.0).clamp(1.0, 36.0),
    );
  }
}

/// Editable design recipe for the built-in Bubble Frame Editor.
/// Saved inside [CustomBubbleStyle.editorRecipe] so frames can be reopened,
/// tweaked losslessly, and shared with other users.
@immutable
class BubbleFrameRecipe {
  const BubbleFrameRecipe({
    this.baseShape = BubbleFrameBaseShape.roundedRect,
    this.fillColorValue = 0xffffffff,
    this.fillOpacity = 1.0,
    this.strokeColorValue = 0xff17181b,
    this.strokeWidth = 6.0,
    this.strokeStyle = BubbleFrameStrokeStyle.solid,
    this.cornerRadius = 0.18,
    this.detailCount = 16,
    this.detailAmplitude = 0.08,
    this.shadowBlur = 0.0,
    this.shadowColorValue = 0x55000000,
    this.sparkleAccents = false,
    this.freehandStrokes = const [],
  });

  final BubbleFrameBaseShape baseShape;
  final int fillColorValue;
  final double fillOpacity;
  final int strokeColorValue;
  final double strokeWidth;
  final BubbleFrameStrokeStyle strokeStyle;
  final double cornerRadius;
  final int detailCount;
  final double detailAmplitude;
  final double shadowBlur;
  final int shadowColorValue;
  final bool sparkleAccents;
  final List<BubbleFreehandStroke> freehandStrokes;

  BubbleFrameRecipe copyWith({
    BubbleFrameBaseShape? baseShape,
    int? fillColorValue,
    double? fillOpacity,
    int? strokeColorValue,
    double? strokeWidth,
    BubbleFrameStrokeStyle? strokeStyle,
    double? cornerRadius,
    int? detailCount,
    double? detailAmplitude,
    double? shadowBlur,
    int? shadowColorValue,
    bool? sparkleAccents,
    List<BubbleFreehandStroke>? freehandStrokes,
  }) =>
      BubbleFrameRecipe(
        baseShape: baseShape ?? this.baseShape,
        fillColorValue: fillColorValue ?? this.fillColorValue,
        fillOpacity: fillOpacity ?? this.fillOpacity,
        strokeColorValue: strokeColorValue ?? this.strokeColorValue,
        strokeWidth: strokeWidth ?? this.strokeWidth,
        strokeStyle: strokeStyle ?? this.strokeStyle,
        cornerRadius: cornerRadius ?? this.cornerRadius,
        detailCount: detailCount ?? this.detailCount,
        detailAmplitude: detailAmplitude ?? this.detailAmplitude,
        shadowBlur: shadowBlur ?? this.shadowBlur,
        shadowColorValue: shadowColorValue ?? this.shadowColorValue,
        sparkleAccents: sparkleAccents ?? this.sparkleAccents,
        freehandStrokes: freehandStrokes ?? this.freehandStrokes,
      );

  Map<String, Object?> toJson() => {
        'baseShape': baseShape.name,
        'fillColorValue': fillColorValue,
        'fillOpacity': double.parse(fillOpacity.toStringAsFixed(3)),
        'strokeColorValue': strokeColorValue,
        'strokeWidth': double.parse(strokeWidth.toStringAsFixed(2)),
        'strokeStyle': strokeStyle.name,
        'cornerRadius': double.parse(cornerRadius.toStringAsFixed(3)),
        'detailCount': detailCount,
        'detailAmplitude': double.parse(detailAmplitude.toStringAsFixed(3)),
        'shadowBlur': double.parse(shadowBlur.toStringAsFixed(2)),
        'shadowColorValue': shadowColorValue,
        'sparkleAccents': sparkleAccents,
        if (freehandStrokes.isNotEmpty)
          'freehandStrokes': [for (final s in freehandStrokes) s.toJson()],
      };

  static int _parseColor(Object? raw, int fallback) {
    if (raw is num) return raw.toInt();
    if (raw is String) {
      final hex = raw.trim().replaceFirst('#', '');
      if (hex.length == 6) {
        final v = int.tryParse(hex, radix: 16);
        if (v != null) return 0xff000000 | v;
      } else if (hex.length == 8) {
        final v = int.tryParse(hex, radix: 16);
        if (v != null) return v;
      }
    }
    return fallback;
  }

  factory BubbleFrameRecipe.fromJson(Map<String, dynamic> json) {
    final shapeRaw = json['baseShape']?.toString() ?? 'roundedRect';
    final baseShape = BubbleFrameBaseShape.values.firstWhere(
      (s) => s.name == shapeRaw,
      orElse: () => BubbleFrameBaseShape.roundedRect,
    );
    final styleRaw = json['strokeStyle']?.toString() ?? 'solid';
    final strokeStyle = BubbleFrameStrokeStyle.values.firstWhere(
      (s) => s.name == styleRaw,
      orElse: () => BubbleFrameStrokeStyle.solid,
    );
    final strokes = <BubbleFreehandStroke>[];
    if (json['freehandStrokes'] is List) {
      for (final item in (json['freehandStrokes'] as List)) {
        if (item is Map) {
          strokes.add(
            BubbleFreehandStroke.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    return BubbleFrameRecipe(
      baseShape: baseShape,
      fillColorValue:
          _parseColor(json['fillColor'] ?? json['fillColorValue'], 0xffffffff),
      fillOpacity:
          ((json['fillOpacity'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0),
      strokeColorValue: _parseColor(
        json['strokeColor'] ?? json['strokeColorValue'],
        0xff17181b,
      ),
      strokeWidth:
          ((json['strokeWidth'] as num?)?.toDouble() ?? 6.0).clamp(0.0, 24.0),
      strokeStyle: strokeStyle,
      cornerRadius:
          ((json['cornerRadius'] as num?)?.toDouble() ?? 0.24).clamp(0.0, 0.5),
      detailCount: ((json['detailCount'] as num?)?.toInt() ?? 16).clamp(6, 36),
      detailAmplitude: ((json['detailAmplitude'] as num?)?.toDouble() ?? 0.08)
          .clamp(0.02, 0.22),
      shadowBlur:
          ((json['shadowBlur'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 32.0),
      shadowColorValue: _parseColor(
        json['shadowColor'] ?? json['shadowColorValue'],
        0x55000000,
      ),
      sparkleAccents: json['sparkleAccents'] == true,
      freehandStrokes: strokes,
    );
  }
}

/// Paints a [BubbleFrameRecipe] onto [canvas] inside [bounds] (used both by
/// the live editor preview and by the 800×480 PNG rasterizer).
void paintBubbleFrameRecipe(
  Canvas canvas,
  Rect bounds,
  BubbleFrameRecipe recipe,
) {
  if (bounds.isEmpty) return;
  final shortest = bounds.shortestSide;
  final scale = shortest / 480.0;
  final strokeW = recipe.strokeWidth * scale;
  final pad = math.max(12.0 * scale, strokeW * 1.4 + recipe.shadowBlur * scale);
  final inner = bounds.deflate(math.min(shortest * 0.22, pad));
  if (inner.width <= 4 || inner.height <= 4) return;

  Path? shapePath;
  switch (recipe.baseShape) {
    case BubbleFrameBaseShape.blank:
      shapePath = null;
    case BubbleFrameBaseShape.roundedRect:
    case BubbleFrameBaseShape.doubleFrame:
      final r = inner.shortestSide * recipe.cornerRadius.clamp(0.0, 0.48);
      shapePath = Path()
        ..addRRect(RRect.fromRectAndRadius(inner, Radius.circular(r)));
    case BubbleFrameBaseShape.oval:
    case BubbleFrameBaseShape.softGlow:
      shapePath = Path()..addOval(inner);
    case BubbleFrameBaseShape.chamfer:
      final c = math.min(
        inner.shortestSide * 0.45,
        inner.shortestSide * (0.08 + recipe.cornerRadius.clamp(0.0, 0.48) * 0.45),
      );
      shapePath = Path()
        ..moveTo(inner.left + c, inner.top)
        ..lineTo(inner.right - c, inner.top)
        ..lineTo(inner.right, inner.top + c)
        ..lineTo(inner.right, inner.bottom - c)
        ..lineTo(inner.right - c, inner.bottom)
        ..lineTo(inner.left + c, inner.bottom)
        ..lineTo(inner.left, inner.bottom - c)
        ..lineTo(inner.left, inner.top + c)
        ..close();
    case BubbleFrameBaseShape.cloud:
      shapePath = _recipeCloudPath(
        inner,
        lobes: recipe.detailCount.clamp(8, 28),
        ampRatio: recipe.detailAmplitude.clamp(0.03, 0.18),
      );
    case BubbleFrameBaseShape.burst:
      shapePath = _recipeBurstPath(
        inner,
        spikes: recipe.detailCount.clamp(10, 32),
        depthRatio: recipe.detailAmplitude.clamp(0.04, 0.22),
      );
    case BubbleFrameBaseShape.wavy:
      shapePath = _recipeWavyPath(
        inner,
        waves: recipe.detailCount.clamp(8, 28),
        ampRatio: recipe.detailAmplitude.clamp(0.02, 0.14),
      );
  }

  final fillColor = Color(recipe.fillColorValue);
  final strokeColor = Color(recipe.strokeColorValue);

  if (shapePath != null) {
    if (recipe.shadowBlur > 0.5) {
      if (recipe.fillOpacity < 0.999) {
        // Clip shadow strictly outside shapePath so semi-transparent bubbles
        // are not muddied by their own drop shadow underneath.
        final exteriorClip = Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(bounds.inflate(recipe.shadowBlur * scale * 3.5 + 16))
          ..addPath(shapePath, Offset.zero);
        canvas.save();
        canvas.clipPath(exteriorClip);
        canvas.drawPath(
          shapePath.shift(Offset(0, 4.0 * scale)),
          Paint()
            ..color = Color(recipe.shadowColorValue)
            ..maskFilter =
                MaskFilter.blur(BlurStyle.normal, recipe.shadowBlur * scale),
        );
        canvas.restore();
      } else {
        canvas.drawPath(
          shapePath.shift(Offset(0, 4.0 * scale)),
          Paint()
            ..color = Color(recipe.shadowColorValue)
            ..maskFilter =
                MaskFilter.blur(BlurStyle.normal, recipe.shadowBlur * scale),
        );
      }
    }

    if (recipe.baseShape == BubbleFrameBaseShape.softGlow) {
      final sigma = math.max(8.0 * scale, inner.shortestSide * 0.11);
      if (recipe.fillOpacity > 0) {
        canvas.drawOval(
          inner.deflate(sigma * 0.35),
          Paint()
            ..color = fillColor.withValues(alpha: recipe.fillOpacity * 0.82)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma),
        );
        canvas.drawOval(
          inner.deflate(sigma * 0.85),
          Paint()
            ..color = fillColor.withValues(alpha: recipe.fillOpacity)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma * 0.45),
        );
      }
    } else {
      if (recipe.fillOpacity > 0) {
        canvas.drawPath(
          shapePath,
          Paint()
            ..color = fillColor.withValues(alpha: recipe.fillOpacity)
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
      }
    }

    if (strokeW > 0.1 && recipe.baseShape != BubbleFrameBaseShape.softGlow) {
      final strokePaint = Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW
        ..strokeJoin = recipe.baseShape == BubbleFrameBaseShape.burst
            ? StrokeJoin.miter
            : StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true;

      if (recipe.strokeStyle == BubbleFrameStrokeStyle.dashed) {
        canvas.drawPath(
          _dashPathSimple(shapePath, dash: strokeW * 2.8, gap: strokeW * 2.1),
          strokePaint,
        );
      } else {
        canvas.drawPath(shapePath, strokePaint);
      }

      if (recipe.strokeStyle == BubbleFrameStrokeStyle.doubleLine ||
          recipe.baseShape == BubbleFrameBaseShape.doubleFrame) {
        final gap = math.max(strokeW * 1.9, 10.0 * scale);
        final insetRect = inner.deflate(gap);
        if (insetRect.width > 12 && insetRect.height > 12) {
          final Path innerPath;
          switch (recipe.baseShape) {
            case BubbleFrameBaseShape.oval:
              innerPath = Path()..addOval(insetRect);
            case BubbleFrameBaseShape.chamfer:
              final c2 = math.min(
                insetRect.shortestSide * 0.45,
                math.max(
                  2.0,
                  insetRect.shortestSide *
                      (0.08 + recipe.cornerRadius.clamp(0.0, 0.48) * 0.45),
                ),
              );
              innerPath = Path()
                ..moveTo(insetRect.left + c2, insetRect.top)
                ..lineTo(insetRect.right - c2, insetRect.top)
                ..lineTo(insetRect.right, insetRect.top + c2)
                ..lineTo(insetRect.right, insetRect.bottom - c2)
                ..lineTo(insetRect.right - c2, insetRect.bottom)
                ..lineTo(insetRect.left + c2, insetRect.bottom)
                ..lineTo(insetRect.left, insetRect.bottom - c2)
                ..lineTo(insetRect.left, insetRect.top + c2)
                ..close();
            case BubbleFrameBaseShape.cloud:
              innerPath = _recipeCloudPath(
                insetRect,
                lobes: recipe.detailCount.clamp(8, 28),
                ampRatio: recipe.detailAmplitude.clamp(0.03, 0.18),
              );
            case BubbleFrameBaseShape.burst:
              innerPath = _recipeBurstPath(
                inner,
                spikes: recipe.detailCount.clamp(10, 32),
                depthRatio: recipe.detailAmplitude.clamp(0.04, 0.22),
                radialInset: gap + strokeW * 0.5,
              );
            case BubbleFrameBaseShape.wavy:
              innerPath = _recipeWavyPath(
                insetRect,
                waves: recipe.detailCount.clamp(8, 28),
                ampRatio: recipe.detailAmplitude.clamp(0.02, 0.14),
              );
            default:
              final r2 = math.max(
                0.0,
                inner.shortestSide * recipe.cornerRadius.clamp(0.0, 0.48) -
                    gap * 0.6,
              );
              innerPath = Path()
                ..addRRect(
                  RRect.fromRectAndRadius(insetRect, Radius.circular(r2)),
                );
          }
          canvas.drawPath(
            innerPath,
            strokePaint..strokeWidth = math.max(1.2 * scale, strokeW * 0.58),
          );
        }
      }
    }
  }

  if (recipe.sparkleAccents) {
    final accentPaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final starR = math.max(8.0 * scale, shortest * 0.042);
    _drawFourPointStar(
      canvas,
      Offset(inner.left + inner.width * 0.08, inner.top + inner.height * 0.10),
      starR,
      accentPaint,
    );
    _drawFourPointStar(
      canvas,
      Offset(inner.right - inner.width * 0.08, inner.bottom - inner.height * 0.12),
      starR * 0.82,
      accentPaint,
    );
    canvas.drawCircle(
      Offset(inner.right - inner.width * 0.11, inner.top + inner.height * 0.11),
      starR * 0.28,
      accentPaint,
    );
  }

  // Paint user freehand strokes on top.
  for (final stroke in recipe.freehandStrokes) {
    if (stroke.points.isEmpty) continue;
    final paint = Paint()
      ..color = Color(stroke.colorValue)
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke.width * scale
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    if (stroke.points.length == 1) {
      final p = Offset(
        bounds.left + stroke.points.first.dx * bounds.width,
        bounds.top + stroke.points.first.dy * bounds.height,
      );
      canvas.drawCircle(
        p,
        stroke.width * scale * 0.5,
        Paint()
          ..color = Color(stroke.colorValue)
          ..isAntiAlias = true,
      );
      continue;
    }
    final path = Path();
    for (var i = 0; i < stroke.points.length; i++) {
      final p = Offset(
        bounds.left + stroke.points[i].dx * bounds.width,
        bounds.top + stroke.points[i].dy * bounds.height,
      );
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    canvas.drawPath(path, paint);
  }
}

void _drawFourPointStar(Canvas canvas, Offset c, double r, Paint paint) {
  final inner = r * 0.28;
  final p = Path()
    ..moveTo(c.dx, c.dy - r)
    ..quadraticBezierTo(c.dx + inner * 0.6, c.dy - inner * 0.6, c.dx + r, c.dy)
    ..quadraticBezierTo(c.dx + inner * 0.6, c.dy + inner * 0.6, c.dx, c.dy + r)
    ..quadraticBezierTo(c.dx - inner * 0.6, c.dy + inner * 0.6, c.dx - r, c.dy)
    ..quadraticBezierTo(c.dx - inner * 0.6, c.dy - inner * 0.6, c.dx, c.dy - r)
    ..close();
  canvas.drawPath(p, paint);
}

Path _recipeCloudPath(Rect rect, {required int lobes, required double ampRatio}) {
  final inset = rect.shortestSide * ampRatio;
  final core = rect.deflate(inset);
  final rx = math.max(2.0, core.width / 2);
  final ry = math.max(2.0, core.height / 2);
  final pts = <Offset>[
    for (var i = 0; i < lobes; i++)
      Offset(
        core.center.dx + rx * math.cos(i * math.pi * 2 / lobes),
        core.center.dy + ry * math.sin(i * math.pi * 2 / lobes),
      ),
  ];
  final path = Path()..moveTo(pts.first.dx, pts.first.dy);
  for (var i = 0; i < lobes; i++) {
    final p0 = pts[i];
    final p1 = pts[(i + 1) % lobes];
    final chord = p1 - p0;
    final len = math.max(1.0, chord.distance);
    final tangent = chord / len;
    var outward = Offset(tangent.dy, -tangent.dx);
    final mid = Offset.lerp(p0, p1, 0.5)!;
    final radial = mid - core.center;
    if (outward.dx * radial.dx + outward.dy * radial.dy < 0) {
      outward = -outward;
    }
    final bulge = math.min(inset * 1.45, len * 0.52);
    final c1 = p0 + outward * bulge + tangent * (len * 0.08);
    final c2 = p1 + outward * bulge - tangent * (len * 0.08);
    path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p1.dx, p1.dy);
  }
  return path..close();
}

Path _recipeBurstPath(
  Rect rect, {
  required int spikes,
  required double depthRatio,
  double radialInset = 0.0,
}) {
  final depth = rect.shortestSide * depthRatio;
  final rx = rect.width / 2;
  final ry = rect.height / 2;
  // Cap radialInset so inner star stays strictly inside the outer burst at
  // every tip and valley (zero self-intersection or inner/outer line crossing).
  final maxSafeInset = math.max(
    0.0,
    math.min(rx, ry) - depth - 4.0,
  );
  final safeInset = radialInset.clamp(0.0, math.max(0.0, maxSafeInset));
  final tipExtra = safeInset * 1.18;
  final valleyExtra = safeInset * 0.96;
  final path = Path();
  final total = spikes * 2;
  for (var i = 0; i < total; i++) {
    final a = i * math.pi * 2 / total - math.pi / 2;
    final isTip = i.isEven;
    final jitter = isTip ? (1.0 - 0.16 * (i % 3) / 2.0) : 1.0;
    final baseInset = isTip ? depth * (1.0 - jitter) : depth;
    final totalInset = baseInset + (isTip ? tipExtra : valleyExtra);
    final px = rect.center.dx + math.max(2.0, rx - totalInset) * math.cos(a);
    final py = rect.center.dy + math.max(2.0, ry - totalInset) * math.sin(a);
    if (i == 0) {
      path.moveTo(px, py);
    } else {
      path.lineTo(px, py);
    }
  }
  return path..close();
}

Path _recipeWavyPath(Rect rect, {required int waves, required double ampRatio}) {
  final amp = rect.shortestSide * ampRatio;
  final core = rect.deflate(amp);
  final rx = math.max(2.0, core.width / 2);
  final ry = math.max(2.0, core.height / 2);
  final samples = waves * 8;
  final path = Path();
  for (var i = 0; i <= samples; i++) {
    final a = i * math.pi * 2 / samples;
    final w = math.sin(a * waves) * amp;
    final px = core.center.dx + (rx + w) * math.cos(a);
    final py = core.center.dy + (ry + w) * math.sin(a);
    if (i == 0) {
      path.moveTo(px, py);
    } else {
      path.lineTo(px, py);
    }
  }
  return path..close();
}

Path _dashPathSimple(Path source, {required double dash, required double gap}) {
  final result = Path();
  final step = math.max(2.0, dash + gap);
  for (final metric in source.computeMetrics()) {
    var d = 0.0;
    while (d < metric.length) {
      result.addPath(
        metric.extractPath(d, math.min(metric.length, d + dash)),
        Offset.zero,
      );
      d += step;
    }
  }
  return result;
}

/// Rasterizes a [BubbleFrameRecipe] into a crisp transparent PNG ready to save
/// as a [CustomBubbleStyle].
Future<Uint8List> renderBubbleFrameRecipeToPng(
  BubbleFrameRecipe recipe, {
  int width = 800,
  int height = 480,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  paintBubbleFrameRecipe(
    canvas,
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    recipe,
  );
  final picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(width, height);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('无法编码气泡框图片');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image?.dispose();
    picture.dispose();
  }
}

/// Interactive visual Bubble Frame Editor allowing creators to design custom
/// speech bubbles from scratch (vector presets + colors + strokes + freehand
/// drawing + 9-slice + text safe box), name them, write usage guidance
/// ("什么情况下使用"), and mark whether AI may generate them.
Future<CustomBubbleStyle?> showBubbleFrameEditorDialog(
  BuildContext context, {
  CustomBubbleStyle? existing,
}) async {
  return showDialog<CustomBubbleStyle>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => _BubbleFrameEditorDialog(existing: existing),
  );
}

class _BubbleFrameEditorDialog extends StatefulWidget {
  const _BubbleFrameEditorDialog({this.existing});

  final CustomBubbleStyle? existing;

  @override
  State<_BubbleFrameEditorDialog> createState() =>
      _BubbleFrameEditorDialogState();
}

class _BubbleFrameEditorDialogState extends State<_BubbleFrameEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _usageCtrl;
  late final TextEditingController _categoryCtrl;
  late final TextEditingController _authorCtrl;

  late BubbleFrameRecipe _recipe;
  late CustomBubbleScaleMode _scaleMode;
  late BubbleGuideMetrics _metrics;
  late BubbleTailComboConfig _tailCombo;
  late bool _allowAiUse;

  bool _showGuides = true;
  bool _showSampleText = true;
  bool _drawMode = false;
  int _brushColorValue = 0xffe94d72;
  double _brushWidth = 7.0;
  List<Offset>? _activeStrokePoints;
  late final String _initialGuideText;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    CustomTailLibrary.instance.ensureLoaded();
    final ex = widget.existing;
    _initialGuideText = ex?.effectiveUsageGuide ?? '';
    _nameCtrl = TextEditingController(text: ex?.name ?? '我的专属气泡');
    _usageCtrl = TextEditingController(text: _initialGuideText);
    _categoryCtrl = TextEditingController(text: ex?.category ?? '自定义');
    _authorCtrl = TextEditingController(text: ex?.author ?? '');
    _recipe = ex?.editorRecipe != null
        ? BubbleFrameRecipe.fromJson(ex!.editorRecipe!)
        : const BubbleFrameRecipe();
    _scaleMode = ex?.scaleMode ?? CustomBubbleScaleMode.nineSlice;
    _metrics = BubbleGuideMetrics(
      sliceLeft: ex?.sliceLeft ?? 0.24,
      sliceRight: ex?.sliceRight ?? 0.24,
      sliceTop: ex?.sliceTop ?? 0.24,
      sliceBottom: ex?.sliceBottom ?? 0.24,
      insetLeft: ex?.textInsetLeft ?? 0.14,
      insetRight: ex?.textInsetRight ?? 0.14,
      insetTop: ex?.textInsetTop ?? 0.18,
      insetBottom: ex?.textInsetBottom ?? 0.18,
    );
    _tailCombo = BubbleTailComboConfig(
      supportsTail: ex?.supportsTail ?? true,
      tailStyle: ex?.defaultTailStyle ?? TailStyle.curved,
      customTailStyleId: ex?.defaultCustomTailStyleId,
      tailLength: ex?.defaultTailLength ?? TextStyleLimits.defaultTailLength,
      tailBend: ex?.defaultTailBend ?? TextStyleLimits.defaultTailBend,
      tailWidth: ex?.defaultTailWidth ?? TextStyleLimits.defaultTailWidth,
    );
    _allowAiUse = ex?.allowAiUse ?? true;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _usageCtrl.dispose();
    _categoryCtrl.dispose();
    _authorCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickColor(
    String title,
    int initialValue,
    ValueChanged<int> onSelected,
  ) async {
    var current = Color(initialValue);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: LText(title),
        content: SingleChildScrollView(
          child: ColorPicker(
            pickerColor: current,
            onColorChanged: (v) => current = v,
            enableAlpha: false,
            portraitOnly: true,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: LText('确定'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      setState(() => onSelected(current.toARGB32()));
    }
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先给这个气泡框起一个名字')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final pngBytes = await renderBubbleFrameRecipeToPng(_recipe);
      final usage = _usageCtrl.text.trim();
      final ex = widget.existing;
      final usageEdited = usage != _initialGuideText.trim();
      // R4-L04: Preserve an independent `description` created via MCP/import
      // instead of merging both fields together on unrelated edits.
      final String resolvedDescription;
      final String resolvedUsageGuide;
      if (ex == null) {
        resolvedDescription = usage;
        resolvedUsageGuide = usage;
      } else if (!usageEdited) {
        resolvedDescription = ex.description;
        resolvedUsageGuide = ex.usageGuide;
      } else if (ex.description.trim().isNotEmpty &&
          ex.usageGuide.trim().isNotEmpty &&
          ex.description.trim() != ex.usageGuide.trim()) {
        resolvedDescription = ex.description;
        resolvedUsageGuide = usage;
      } else {
        resolvedDescription = usage;
        resolvedUsageGuide = usage;
      }
      final style = CustomBubbleStyle(
        id: ex?.id ?? newCustomBubbleStyleId(name),
        name: name,
        bytes: pngBytes,
        imageWidth: 800,
        imageHeight: 480,
        category: _categoryCtrl.text.trim().isEmpty
            ? '自定义'
            : _categoryCtrl.text.trim(),
        author: _authorCtrl.text.trim(),
        description: resolvedDescription,
        usageGuide: resolvedUsageGuide,
        allowAiUse: _allowAiUse,
        editorRecipe: _recipe.toJson(),
        scaleMode: _scaleMode,
        sliceLeft: _metrics.sliceLeft,
        sliceRight: _metrics.sliceRight,
        sliceTop: _metrics.sliceTop,
        sliceBottom: _metrics.sliceBottom,
        textInsetLeft: _metrics.insetLeft,
        textInsetRight: _metrics.insetRight,
        textInsetTop: _metrics.insetTop,
        textInsetBottom: _metrics.insetBottom,
        supportsTail: _tailCombo.supportsTail,
        defaultTailStyle: _tailCombo.resolvedTailStyle,
        defaultCustomTailStyleId:
            _tailCombo.supportsTail &&
                    _tailCombo.resolvedTailStyle == TailStyle.custom
                ? _tailCombo.customTailStyleId
                : null,
        defaultTailLength: _tailCombo.tailLength,
        defaultTailBend: _tailCombo.tailBend,
        defaultTailWidth: _tailCombo.tailWidth,
        recommendedFont: widget.existing?.recommendedFont,
        recommendedTextColorValue: widget.existing?.recommendedTextColorValue,
        createdAt: widget.existing?.createdAt ?? DateTime.now().toUtc(),
      );
      final saved = await CustomBubbleLibrary.instance.upsert(style);
      if (mounted) Navigator.pop(context, saved);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存气泡框失败：$error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _colorRow(
    String label,
    int currentValue,
    List<Color> presets,
    ValueChanged<int> onPick,
  ) =>
      Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 60,
            child: LText(
              label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
          for (final c in presets)
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => setState(() => onPick(c.toARGB32())),
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: c,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: currentValue == c.toARGB32()
                        ? AppColors.pink
                        : AppColors.line,
                    width: currentValue == c.toARGB32() ? 2.5 : 1,
                  ),
                ),
              ),
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: tr('自定义颜色'),
            onPressed: () => _pickColor(label, currentValue, onPick),
            icon: const Icon(Icons.colorize, size: 17),
          ),
        ],
      );

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> changed, {
    String Function(double)? fmt,
  }) =>
      Row(
        children: [
          SizedBox(
            width: 72,
            child: Text(label, style: const TextStyle(fontSize: 12)),
          ),
          Expanded(
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              onChanged: changed,
            ),
          ),
          SizedBox(
            width: 40,
            child: Text(
              fmt?.call(value) ?? value.toStringAsFixed(0),
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    final width = math.max(260.0, math.min(960.0, viewport.width - 40.0));
    final height = math.max(220.0, math.min(680.0, viewport.height - 160.0));
    final showDetailSliders = _recipe.baseShape == BubbleFrameBaseShape.cloud ||
        _recipe.baseShape == BubbleFrameBaseShape.burst ||
        _recipe.baseShape == BubbleFrameBaseShape.wavy;
    final showCornerSlider =
        _recipe.baseShape == BubbleFrameBaseShape.roundedRect ||
            _recipe.baseShape == BubbleFrameBaseShape.doubleFrame ||
            _recipe.baseShape == BubbleFrameBaseShape.chamfer;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
      title: Row(
        children: [
          const Icon(Icons.draw_outlined, color: AppColors.pink),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LText(
                  widget.existing == null
                      ? '气泡组合编辑器（新建）'
                      : '气泡组合编辑器（编辑）',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                LText(
                  '组合「气泡框 + 专属尾巴」或保存「纯气泡框」，选一次即可直接出图',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.muted,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            tooltip: tr('关闭'),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      content: SizedBox(
        width: width,
        height: height,
        child: Builder(
          builder: (context) {
            final isNarrow = viewport.width < 720;
            final leftPane = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilterChip(
                        visualDensity: VisualDensity.compact,
                        label: LText('画笔手绘'),
                        avatar: Icon(
                          Icons.brush,
                          size: 15,
                          color: _drawMode ? AppColors.pink : AppColors.muted,
                        ),
                        selected: _drawMode,
                        onSelected: (v) => setState(() => _drawMode = v),
                      ),
                      FilterChip(
                        visualDensity: VisualDensity.compact,
                        label: LText('辅助线'),
                        selected: _showGuides,
                        onSelected: (v) => setState(() => _showGuides = v),
                      ),
                      FilterChip(
                        visualDensity: VisualDensity.compact,
                        label: LText('文字预览'),
                        selected: _showSampleText,
                        onSelected: (v) => setState(() => _showSampleText = v),
                      ),
                      Chip(
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(
                          _tailCombo.supportsTail
                              ? Icons.chat_bubble_outline
                              : Icons.crop_square_outlined,
                          size: 14,
                          color: _tailCombo.supportsTail
                              ? AppColors.pink
                              : AppColors.muted,
                        ),
                        label: Text(
                          _tailCombo.supportsTail ? '组合：框 + 尾巴' : '组合：纯气泡框',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (_recipe.freehandStrokes.isNotEmpty) ...[
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: tr('撤销上一笔'),
                          onPressed: () => setState(() {
                            final next = List<BubbleFreehandStroke>.of(
                              _recipe.freehandStrokes,
                            )..removeLast();
                            _recipe = _recipe.copyWith(freehandStrokes: next);
                          }),
                          icon: const Icon(Icons.undo, size: 17),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: tr('清空手绘笔触'),
                          onPressed: () => setState(() {
                            _recipe =
                                _recipe.copyWith(freehandStrokes: const []);
                          }),
                          icon: const Icon(Icons.layers_clear_outlined,
                              size: 17),
                        ),
                      ],
                    ],
                  ),
                  if (_drawMode) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Flexible(
                          flex: 3,
                          child: _colorRow(
                            '画笔色',
                            _brushColorValue,
                            const [
                              Color(0xff17181b),
                              Color(0xffe94d72),
                              Color(0xff2563eb),
                              Color(0xfff59e0b),
                              Color(0xffffffff),
                            ],
                            (v) => _brushColorValue = v,
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Slider(
                            value: _brushWidth,
                            min: 2,
                            max: 24,
                            onChanged: (v) => setState(() => _brushWidth = v),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  (() {
                    final canvasBox = LayoutBuilder(
                      builder: (context, box) {
                        const aspect = 800 / 480;
                        final bottomReserve =
                            _tailCombo.supportsTail ? 64.0 : 12.0;
                        final availW = math.max(40.0, box.maxWidth - 20.0);
                        final availH = math.max(
                          40.0,
                          box.maxHeight - bottomReserve - 16.0,
                        );
                        var drawW = availW;
                        var drawH = drawW / aspect;
                        if (drawH > availH) {
                          drawH = availH;
                          drawW = drawH * aspect;
                        }
                        final canvasRect = Rect.fromCenter(
                          center: Offset(
                            box.maxWidth / 2,
                            12.0 + availH / 2,
                          ),
                          width: drawW,
                          height: drawH,
                        );
                        Offset toNorm(Offset local) => Offset(
                              ((local.dx - canvasRect.left) / canvasRect.width)
                                  .clamp(0.0, 1.0),
                              ((local.dy - canvasRect.top) / canvasRect.height)
                                  .clamp(0.0, 1.0),
                            );
                        return Container(
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(
                            color: AppColors.canvas,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color:
                                  _drawMode ? AppColors.pink : AppColors.line,
                              width: _drawMode ? 1.6 : 1,
                            ),
                          ),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              RepaintBoundary(
                                child: CustomPaint(
                                  painter: _BubbleFrameEditorCanvasPainter(
                                    canvasRect: canvasRect,
                                    recipe: _activeStrokePoints == null
                                        ? _recipe
                                        : _recipe.copyWith(
                                            freehandStrokes: [
                                              ..._recipe.freehandStrokes,
                                              BubbleFreehandStroke(
                                                points: _activeStrokePoints!,
                                                colorValue: _brushColorValue,
                                                width: _brushWidth,
                                              ),
                                            ],
                                          ),
                                    showSampleText: _showSampleText,
                                    tailCombo: _tailCombo,
                                    metrics: _metrics,
                                    sampleTitle: _nameCtrl.text.trim().isEmpty
                                        ? '气泡字幕效果预览'
                                        : '${_nameCtrl.text.trim()}\n字幕居中效果预览',
                                  ),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                              if (_drawMode)
                                MouseRegion(
                                  cursor: SystemMouseCursors.precise,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onPanStart: (d) => setState(() {
                                      _activeStrokePoints = [
                                        toNorm(d.localPosition),
                                      ];
                                    }),
                                    onPanUpdate: (d) {
                                      final nextPt = toNorm(d.localPosition);
                                      final pts = _activeStrokePoints;
                                      if (pts == null) return;
                                      if (pts.isNotEmpty &&
                                          (pts.last - nextPt).distance < 0.003) {
                                        return;
                                      }
                                      setState(() => pts.add(nextPt));
                                    },
                                    onPanCancel: () => setState(
                                        () => _activeStrokePoints = null),
                                    onPanEnd: (_) {
                                      final pts = _activeStrokePoints;
                                      if (pts != null && pts.isNotEmpty) {
                                        setState(() {
                                          _recipe = _recipe.copyWith(
                                            freehandStrokes: [
                                              ..._recipe.freehandStrokes,
                                              BubbleFreehandStroke(
                                                points: List.unmodifiable(pts),
                                                colorValue: _brushColorValue,
                                                width: _brushWidth,
                                              ),
                                            ],
                                          );
                                          _activeStrokePoints = null;
                                        });
                                      }
                                    },
                                  ),
                                )
                              else
                                InteractiveBubbleGuideOverlay(
                                  contentRect: canvasRect,
                                  metrics: _metrics,
                                  showGuides: _showGuides,
                                  showNineSlice: _scaleMode ==
                                      CustomBubbleScaleMode.nineSlice,
                                  showSampleText: false,
                                  onChanged: (next) =>
                                      setState(() => _metrics = next),
                                ),
                            ],
                          ),
                        );
                      },
                    );
                    return isNarrow
                        ? SizedBox(height: 260, child: canvasBox)
                        : Expanded(child: canvasBox);
                  })(),
                  const SizedBox(height: 12),
                  // Name + "什么情况下使用" card right under the bubble canvas!
                  Material(
                    color: AppColors.paper,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: const BorderSide(color: AppColors.line),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: TextField(
                                  key: const ValueKey('frame-editor-name'),
                                  controller: _nameCtrl,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  onChanged: (_) => setState(() {}),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: tr('给气泡起个名字 *'),
                                    hintText: tr('例如：系统蓝框、傲娇吐槽泡、手绘便签'),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                flex: 2,
                                child: TextField(
                                  controller: _categoryCtrl,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: tr('分类'),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            key: const ValueKey('frame-editor-usage'),
                            controller: _usageCtrl,
                            maxLines: 2,
                            contextMenuBuilder: buildAppTextContextMenu,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: tr('什么情况下使用（简介，会同步给 AI 参考）'),
                              hintText: tr('例如：角色收到游戏系统任务提示、数值面板或机器广播时使用'),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 180,
                                  maxWidth: 260,
                                ),
                                child: CheckboxListTile(
                                  key: const ValueKey('frame-editor-allow-ai'),
                                  contentPadding: EdgeInsets.zero,
                                  dense: true,
                                  controlAffinity:
                                      ListTileControlAffinity.leading,
                                  title: LText(
                                    '允许 AI 生成字幕时选用此气泡',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  value: _allowAiUse,
                                  onChanged: (v) =>
                                      setState(() => _allowAiUse = v == true),
                                ),
                              ),
                              SizedBox(
                                width: 140,
                                child: TextField(
                                  controller: _authorCtrl,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: tr('作者署名（可选）'),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            final rightPane = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                    LText(
                      '一键风格预设（点选后再自由微调）',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final preset in const [
                          (
                            '系统蓝框',
                            '系统提示、任务面板或机械广播时使用',
                            CustomBubbleScaleMode.nineSlice,
                            BubbleFrameRecipe(
                              baseShape: BubbleFrameBaseShape.chamfer,
                              fillColorValue: 0xffeef6ff,
                              strokeColorValue: 0xff2563eb,
                              strokeWidth: 6.5,
                              cornerRadius: 0.22,
                              shadowBlur: 8.0,
                            ),
                          ),
                          (
                            '少女双线',
                            '甜蜜、心动、可爱卖萌或少女心对白时使用',
                            CustomBubbleScaleMode.nineSlice,
                            BubbleFrameRecipe(
                              baseShape: BubbleFrameBaseShape.doubleFrame,
                              fillColorValue: 0xfffff0f6,
                              strokeColorValue: 0xffe94d72,
                              strokeWidth: 5.5,
                              strokeStyle: BubbleFrameStrokeStyle.doubleLine,
                              cornerRadius: 0.30,
                              sparkleAccents: true,
                            ),
                          ),
                          (
                            '吐槽手账',
                            '轻松吐槽、小声OS或搞笑旁白时使用',
                            CustomBubbleScaleMode.nineSlice,
                            BubbleFrameRecipe(
                              baseShape: BubbleFrameBaseShape.roundedRect,
                              fillColorValue: 0xfffffbeb,
                              strokeColorValue: 0xffb45309,
                              strokeWidth: 5.5,
                              strokeStyle: BubbleFrameStrokeStyle.dashed,
                              cornerRadius: 0.24,
                              shadowBlur: 6.0,
                            ),
                          ),
                          (
                            '日漫爆发',
                            '热血宣言、激动打断或高能反转时使用',
                            CustomBubbleScaleMode.stretch,
                            BubbleFrameRecipe(
                              baseShape: BubbleFrameBaseShape.burst,
                              fillColorValue: 0xffffffff,
                              strokeColorValue: 0xff17181b,
                              strokeWidth: 7.5,
                              detailCount: 22,
                              detailAmplitude: 0.14,
                            ),
                          ),
                          (
                            '梦幻柔光',
                            '温柔回忆、梦境独白或浪漫氛围时使用',
                            CustomBubbleScaleMode.stretch,
                            BubbleFrameRecipe(
                              baseShape: BubbleFrameBaseShape.softGlow,
                              fillColorValue: 0xfffff0f6,
                              strokeColorValue: 0xffe94d72,
                              strokeWidth: 0,
                              sparkleAccents: true,
                            ),
                          ),
                          (
                            '暗黑压迫',
                            '杀气威慑、黑化威胁或绝望氛围时使用',
                            CustomBubbleScaleMode.stretch,
                            BubbleFrameRecipe(
                              baseShape: BubbleFrameBaseShape.wavy,
                              fillColorValue: 0xff17181b,
                              strokeColorValue: 0xffffffff,
                              strokeWidth: 6.0,
                              detailCount: 16,
                              detailAmplitude: 0.08,
                              shadowBlur: 12.0,
                            ),
                          ),
                        ])
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              preset.$1,
                              style: const TextStyle(fontSize: 11),
                            ),
                            onPressed: () => setState(() {
                              _recipe = preset.$4;
                              _scaleMode = preset.$3;
                              if (widget.existing == null &&
                                  (_nameCtrl.text.trim() == '我的专属气泡' ||
                                      _nameCtrl.text.trim().isEmpty)) {
                                _nameCtrl.text = preset.$1;
                              }
                              if (widget.existing == null &&
                                  _usageCtrl.text.trim().isEmpty) {
                                _usageCtrl.text = preset.$2;
                              }
                            }),
                          ),
                      ],
                    ),
                    const Divider(height: 18),
                    LText(
                      '1. 基础框型',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final item in const [
                          (BubbleFrameBaseShape.roundedRect, '圆角框'),
                          (BubbleFrameBaseShape.oval, '椭圆框'),
                          (BubbleFrameBaseShape.doubleFrame, '双线复古'),
                          (BubbleFrameBaseShape.chamfer, '切角科技'),
                          (BubbleFrameBaseShape.cloud, '云朵泡'),
                          (BubbleFrameBaseShape.burst, '爆发锯齿'),
                          (BubbleFrameBaseShape.wavy, '波浪抖动'),
                          (BubbleFrameBaseShape.softGlow, '羽化柔雾'),
                          (BubbleFrameBaseShape.blank, '纯手绘'),
                        ])
                          ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(item.$2,
                                style: const TextStyle(fontSize: 11)),
                            selected: _recipe.baseShape == item.$1,
                            onSelected: (_) => setState(() {
                              _recipe = _recipe.copyWith(baseShape: item.$1);
                              if (item.$1 == BubbleFrameBaseShape.blank) {
                                _drawMode = true;
                              }
                              final organic =
                                  item.$1 == BubbleFrameBaseShape.cloud ||
                                      item.$1 == BubbleFrameBaseShape.burst ||
                                      item.$1 == BubbleFrameBaseShape.wavy ||
                                      item.$1 == BubbleFrameBaseShape.oval ||
                                      item.$1 == BubbleFrameBaseShape.softGlow;
                              _scaleMode = organic
                                  ? CustomBubbleScaleMode.stretch
                                  : CustomBubbleScaleMode.nineSlice;
                            }),
                          ),
                      ],
                    ),
                    const Divider(height: 20),
                    LText(
                      '2. 配色与边框',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    _colorRow(
                      '底色填充',
                      _recipe.fillColorValue,
                      const [
                        Color(0xffffffff),
                        Color(0xfffff0f6),
                        Color(0xffeef6ff),
                        Color(0xfffffbeb),
                        Color(0xff17181b),
                      ],
                      (v) => _recipe = _recipe.copyWith(fillColorValue: v),
                    ),
                    _slider(
                      '填充透明',
                      _recipe.fillOpacity,
                      0,
                      1,
                      (v) => setState(
                        () => _recipe = _recipe.copyWith(fillOpacity: v),
                      ),
                      fmt: (v) => '${(v * 100).round()}%',
                    ),
                    _colorRow(
                      '边框颜色',
                      _recipe.strokeColorValue,
                      const [
                        Color(0xff17181b),
                        Color(0xffe94d72),
                        Color(0xff2563eb),
                        Color(0xff7c3aed),
                        Color(0xffffffff),
                      ],
                      (v) => _recipe = _recipe.copyWith(strokeColorValue: v),
                    ),
                    _slider(
                      '边框粗细',
                      _recipe.strokeWidth,
                      0,
                      18,
                      (v) => setState(
                        () => _recipe = _recipe.copyWith(strokeWidth: v),
                      ),
                      fmt: (v) => '${v.toStringAsFixed(1)}px',
                    ),
                    const SizedBox(height: 4),
                    SegmentedButton<BubbleFrameStrokeStyle>(
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                      ),
                      segments: [
                        ButtonSegment(
                          value: BubbleFrameStrokeStyle.solid,
                          label: LText('实线'),
                        ),
                        ButtonSegment(
                          value: BubbleFrameStrokeStyle.dashed,
                          label: LText('虚线'),
                        ),
                        ButtonSegment(
                          value: BubbleFrameStrokeStyle.doubleLine,
                          label: LText('双线'),
                        ),
                      ],
                      selected: {_recipe.strokeStyle},
                      onSelectionChanged: (v) => setState(
                        () => _recipe = _recipe.copyWith(strokeStyle: v.single),
                      ),
                    ),
                    if (showCornerSlider)
                      _slider(
                        _recipe.baseShape == BubbleFrameBaseShape.chamfer
                            ? '切角大小'
                            : '圆角半径',
                        _recipe.cornerRadius,
                        0.0,
                        0.48,
                        (v) => setState(
                          () => _recipe = _recipe.copyWith(cornerRadius: v),
                        ),
                        fmt: (v) => '${(v * 100).round()}%',
                      ),
                    if (showDetailSliders) ...[
                      _slider(
                        '波浪/刺数',
                        _recipe.detailCount.toDouble(),
                        8,
                        30,
                        (v) => setState(
                          () => _recipe =
                              _recipe.copyWith(detailCount: v.round()),
                        ),
                      ),
                      _slider(
                        '起伏幅度',
                        _recipe.detailAmplitude,
                        0.03,
                        0.20,
                        (v) => setState(
                          () => _recipe = _recipe.copyWith(detailAmplitude: v),
                        ),
                        fmt: (v) => '${(v * 100).round()}%',
                      ),
                    ],
                    _slider(
                      '外阴影',
                      _recipe.shadowBlur,
                      0,
                      24,
                      (v) => setState(
                        () => _recipe = _recipe.copyWith(shadowBlur: v),
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: LText('叠加星芒高光点缀'),
                      value: _recipe.sparkleAccents,
                      onChanged: (v) => setState(
                        () => _recipe = _recipe.copyWith(sparkleAccents: v),
                      ),
                    ),
                    const Divider(height: 18),
                    LText(
                      '3. 拉伸与文字安全区',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SegmentedButton<CustomBubbleScaleMode>(
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                      ),
                      segments: [
                        ButtonSegment(
                          value: CustomBubbleScaleMode.nineSlice,
                          label: LText('九宫格不畸变'),
                        ),
                        ButtonSegment(
                          value: CustomBubbleScaleMode.stretch,
                          label: LText('整体拉伸'),
                        ),
                      ],
                      selected: {_scaleMode},
                      onSelectionChanged: (v) =>
                          setState(() => _scaleMode = v.single),
                    ),
                    if (_scaleMode == CustomBubbleScaleMode.nineSlice)
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text(
                          '提示：关闭「画笔手绘」时，可直接在左侧画布拖动蓝框8点调文字安全区、拖动粉线调九宫格。',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: Color(0xff0369a1),
                          ),
                        ),
                      ),
                    const SizedBox(height: 6),
                    Material(
                      color: AppColors.paper,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: const BorderSide(color: AppColors.line),
                      ),
                      child: ExpansionTile(
                        tilePadding: const EdgeInsets.symmetric(horizontal: 10),
                        childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                        dense: true,
                        shape: const Border(),
                        title: LText(
                          '精确数值微调（可选）',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Text(
                          '安全区 L${(_metrics.insetLeft * 100).round()}% R${(_metrics.insetRight * 100).round()}% T${(_metrics.insetTop * 100).round()}% B${(_metrics.insetBottom * 100).round()}%',
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: AppColors.muted,
                          ),
                        ),
                        children: [
                          if (_scaleMode == CustomBubbleScaleMode.nineSlice) ...[
                            _slider(
                              '左右九宫格',
                              _metrics.sliceLeft,
                              0.06,
                              0.45,
                              (v) => setState(
                                () => _metrics = _metrics.copyWith(
                                  sliceLeft: v,
                                  sliceRight: v,
                                ),
                              ),
                              fmt: (v) => '${(v * 100).round()}%',
                            ),
                            _slider(
                              '上下九宫格',
                              _metrics.sliceTop,
                              0.06,
                              0.45,
                              (v) => setState(
                                () => _metrics = _metrics.copyWith(
                                  sliceTop: v,
                                  sliceBottom: v,
                                ),
                              ),
                              fmt: (v) => '${(v * 100).round()}%',
                            ),
                          ],
                          _slider(
                            '文字左右距',
                            _metrics.insetLeft.clamp(0.02, 0.42),
                            0.02,
                            0.42,
                            (v) => setState(
                              () => _metrics = _metrics.copyWith(
                                insetLeft: v,
                                insetRight: v,
                              ),
                            ),
                            fmt: (v) => '${(v * 100).round()}%',
                          ),
                          _slider(
                            '文字上下距',
                            _metrics.insetTop.clamp(0.02, 0.42),
                            0.02,
                            0.42,
                            (v) => setState(
                              () => _metrics = _metrics.copyWith(
                                insetTop: v,
                                insetBottom: v,
                              ),
                            ),
                            fmt: (v) => '${(v * 100).round()}%',
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    BubbleComboTailSection(
                      sectionTitle: '4. 尾巴组合（气泡框+尾巴 / 纯气泡框）',
                      value: _tailCombo,
                      onChanged: (next) => setState(() => _tailCombo = next),
                    ),
                  ],
                );
            if (isNarrow) {
              return SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    leftPane,
                    const Divider(height: 20),
                    rightPane,
                  ],
                ),
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 11, child: leftPane),
                const SizedBox(width: 16),
                Expanded(
                  flex: 9,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(top: 4, right: 2),
                    child: rightPane,
                  ),
                ),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: LText('取消'),
        ),
        FilledButton.icon(
          key: const ValueKey('frame-editor-save'),
          onPressed: _saving ? null : _save,
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check, size: 18),
          label: LText(widget.existing == null ? '保存并加入气泡库' : '保存修改'),
        ),
      ],
    );
  }
}

class _BubbleFrameEditorCanvasPainter extends CustomPainter {
  _BubbleFrameEditorCanvasPainter({
    required this.canvasRect,
    required this.recipe,
    required this.showSampleText,
    required this.tailCombo,
    required this.metrics,
    required this.sampleTitle,
  }) : super(repaint: CustomTailLibrary.instance.revision);

  final Rect canvasRect;
  final BubbleFrameRecipe recipe;
  final bool showSampleText;
  final BubbleTailComboConfig tailCombo;
  final BubbleGuideMetrics metrics;
  final String sampleTitle;

  @override
  void paint(Canvas canvas, Size size) {
    // Transparency checkerboard batched into a single Path draw call.
    const cell = 12.0;
    final light = Paint()..color = const Color(0xfff5f6f8);
    final dark = Paint()..color = const Color(0xffe4e7ec);
    canvas.drawRect(Offset.zero & size, light);
    final checker = Path();
    for (var y = 0.0; y < size.height; y += cell) {
      final rowOdd = (y ~/ cell).isOdd;
      final rh = math.min(cell, size.height - y);
      for (var x = rowOdd ? 0.0 : cell; x < size.width; x += cell * 2) {
        checker.addRect(Rect.fromLTWH(x, y, math.min(cell, size.width - x), rh));
      }
    }
    canvas.drawPath(checker, dark);

    final scale = canvasRect.shortestSide / 480.0;
    paintCustomBubbleWithBoundTail(
      canvas,
      canvasRect,
      supportsTail: tailCombo.supportsTail,
      tailStyle: tailCombo.resolvedTailStyle,
      customTailStyleId: tailCombo.customTailStyleId,
      tailLength: tailCombo.tailLength,
      tailBend: tailCombo.tailBend,
      tailWidth: tailCombo.tailWidth,
      fillColor: Color(recipe.fillColorValue),
      strokeColor: Color(recipe.strokeColorValue),
      strokeWidth: math.max(1.6, recipe.strokeWidth * scale),
      fillOpacity: recipe.fillOpacity,
      paintFrame: () {
        paintBubbleFrameRecipe(
          canvas,
          Rect.fromLTWH(0, 0, canvasRect.width, canvasRect.height),
          recipe,
        );
      },
    );

    final safeRect = Rect.fromLTRB(
      canvasRect.left + canvasRect.width * metrics.insetLeft,
      canvasRect.top + canvasRect.height * metrics.insetTop,
      canvasRect.right - canvasRect.width * metrics.insetRight,
      canvasRect.bottom - canvasRect.height * metrics.insetBottom,
    );

    if (showSampleText && safeRect.width > 12 && safeRect.height > 12) {
      final textColor = TextLayoutService.resolveCustomBubbleContrastTextColor(
        requestedColor: const Color(0xff141518),
        recipeFillColorOverride: recipe.fillColorValue,
        recipeFillOpacityOverride: recipe.fillOpacity,
      );
      final tp = TextPainter(
        text: TextSpan(
          text: sampleTitle,
          style: normalizeAppFontStyle(TextStyle(
            color: textColor,
            fontFamily: defaultBubbleFontFamily,
            fontFamilyFallback: symbolFallbackFontFamilies,
            fontSize: 15,
            fontWeight: FontWeight.w700,
            height: 1.35,
          )),
        ),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: math.max(20, safeRect.width - 8));
      tp.paint(
        canvas,
        Offset(
          safeRect.center.dx - tp.width / 2,
          safeRect.center.dy - tp.height / 2,
        ),
      );
      tp.dispose();
    }
  }

  @override
  bool shouldRepaint(covariant _BubbleFrameEditorCanvasPainter oldDelegate) =>
      canvasRect != oldDelegate.canvasRect ||
      !identical(recipe, oldDelegate.recipe) ||
      showSampleText != oldDelegate.showSampleText ||
      tailCombo != oldDelegate.tailCombo ||
      metrics != oldDelegate.metrics ||
      sampleTitle != oldDelegate.sampleTitle;
}
