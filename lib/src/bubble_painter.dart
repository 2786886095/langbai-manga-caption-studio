import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'custom_bubble_library.dart';
import 'custom_tail_library.dart';
import 'models.dart';
import 'text_layout_service.dart';

double _normalizedTailLength(double value) =>
    (value.isFinite ? value : TextStyleLimits.defaultTailLength).clamp(
      TextStyleLimits.minTailLength,
      TextStyleLimits.maxTailLength,
    );

double _normalizedTailWidth(double value) =>
    (value.isFinite ? value : TextStyleLimits.defaultTailWidth).clamp(
      TextStyleLimits.minTailWidth,
      TextStyleLimits.maxTailWidth,
    );

double _normalizedTailBend(double value) =>
    (value.isFinite ? value : TextStyleLimits.defaultTailBend).clamp(
      TextStyleLimits.minTailBend,
      TextStyleLimits.maxTailBend,
    );

TailStyle effectiveTailStyle(
  BubbleShape shape,
  TailStyle override, {
  CustomBubbleStyle? customStyle,
}) {
  if (shape == BubbleShape.plainText) return TailStyle.none;
  if (override != TailStyle.auto) return override;
  return switch (shape) {
    BubbleShape.ellipse || BubbleShape.whisper => TailStyle.curved,
    BubbleShape.shout || BubbleShape.gloom => TailStyle.sharp,
    BubbleShape.wavy => TailStyle.wavy,
    BubbleShape.electric => TailStyle.electric,
    BubbleShape.thought => TailStyle.thought,
    BubbleShape.rounded ||
    BubbleShape.softGlow ||
    BubbleShape.flash ||
    BubbleShape.plainText =>
      TailStyle.none,
    BubbleShape.custom =>
      customStyle?.resolvedDefaultTailStyle ?? TailStyle.none,
  };
}

/// Resolves the active custom tail ID for a bubble, falling back to the bound
/// tail of a [CustomBubbleStyle] combo when `bubble.tailStyle == TailStyle.auto`.
String? effectiveCustomTailStyleId(
  BubblePlacement bubble, {
  CustomBubbleStyle? customStyle,
}) {
  if (bubble.tailStyle == TailStyle.custom) {
    return bubble.customTailStyleId;
  }
  if (bubble.tailStyle == TailStyle.auto &&
      bubble.shape == BubbleShape.custom &&
      customStyle != null &&
      customStyle.supportsTail &&
      customStyle.resolvedDefaultTailStyle == TailStyle.custom) {
    return customStyle.defaultCustomTailStyleId;
  }
  return null;
}

double effectiveTailLengthFor(
  BubblePlacement bubble, {
  CustomBubbleStyle? customStyle,
}) {
  if (bubble.shape == BubbleShape.custom &&
      bubble.tailStyle == TailStyle.auto &&
      customStyle != null &&
      customStyle.supportsTail &&
      !bubble.hasCustomTailTip &&
      !bubble.hasExplicitTailLength &&
      (bubble.tailLength - TextStyleLimits.defaultTailLength).abs() <= 0.001) {
    return customStyle.defaultTailLength;
  }
  return bubble.tailLength;
}

double effectiveTailBendFor(
  BubblePlacement bubble, {
  CustomBubbleStyle? customStyle,
}) {
  if (bubble.shape == BubbleShape.custom &&
      bubble.tailStyle == TailStyle.auto &&
      customStyle != null &&
      customStyle.supportsTail &&
      !bubble.hasExplicitTailBend &&
      bubble.tailBend.abs() <= 0.001) {
    return customStyle.defaultTailBend;
  }
  return bubble.tailBend;
}

double effectiveTailWidthFor(
  BubblePlacement bubble, {
  CustomBubbleStyle? customStyle,
}) {
  if (bubble.shape == BubbleShape.custom &&
      bubble.tailStyle == TailStyle.auto &&
      customStyle != null &&
      customStyle.supportsTail &&
      !bubble.hasExplicitTailWidth &&
      (bubble.tailWidth - TextStyleLimits.defaultTailWidth).abs() <= 0.001) {
    return customStyle.defaultTailWidth;
  }
  return bubble.tailWidth;
}

class BubbleTailGeometry {
  const BubbleTailGeometry({
    required this.start,
    required this.tip,
    required this.end,
  });

  final Offset start;
  final Offset tip;
  final Offset end;
}

/// Complete high-freedom tail control geometry shared between rendering,
/// hit-testing, and on-canvas interactive handles (Tip / Bend / Base).
class BubbleTailControlGeometry {
  const BubbleTailControlGeometry({
    required this.baseCenter,
    required this.baseEdgePoint,
    required this.baseStart,
    required this.baseEnd,
    required this.bendControl,
    required this.bendHandle,
    required this.tip,
    required this.outwardNormal,
    required this.baseAngle,
    required this.halfBaseWidth,
    required this.usesCustomGeometry,
  });

  final Offset baseCenter;
  final Offset baseEdgePoint;
  final Offset baseStart;
  final Offset baseEnd;
  final Offset bendControl;
  final Offset bendHandle;
  final Offset tip;
  final Offset outwardNormal;
  final double baseAngle;
  final double halfBaseWidth;
  final bool usesCustomGeometry;

  Offset spinePoint(double t) {
    final u = 1.0 - t;
    return Offset(
      u * u * baseCenter.dx + 2 * u * t * bendControl.dx + t * t * tip.dx,
      u * u * baseCenter.dy + 2 * u * t * bendControl.dy + t * t * tip.dy,
    );
  }

  Offset spineTangent(double t) {
    final u = 1.0 - t;
    final dx = 2 * u * (bendControl.dx - baseCenter.dx) +
        2 * t * (tip.dx - bendControl.dx);
    final dy = 2 * u * (bendControl.dy - baseCenter.dy) +
        2 * t * (tip.dy - bendControl.dy);
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 1e-4) {
      final fallback = tip - baseCenter;
      final fl = fallback.distance;
      return fl < 1e-4 ? outwardNormal : fallback / fl;
    }
    return Offset(dx / len, dy / len);
  }

  Offset edgeSpinePoint(double t) {
    final u = 1.0 - t;
    return Offset(
      u * u * baseEdgePoint.dx + 2 * u * t * bendControl.dx + t * t * tip.dx,
      u * u * baseEdgePoint.dy + 2 * u * t * bendControl.dy + t * t * tip.dy,
    );
  }

  BubbleTailControlGeometry translated(Offset delta) {
    if (delta == Offset.zero) return this;
    return BubbleTailControlGeometry(
      baseCenter: baseCenter + delta,
      baseEdgePoint: baseEdgePoint + delta,
      baseStart: baseStart + delta,
      baseEnd: baseEnd + delta,
      bendControl: bendControl + delta,
      bendHandle: bendHandle + delta,
      tip: tip + delta,
      outwardNormal: outwardNormal,
      baseAngle: baseAngle,
      halfBaseWidth: halfBaseWidth,
      usesCustomGeometry: usesCustomGeometry,
    );
  }
}

typedef _TailControlCacheKey = (
  BubbleShape,
  TailDirection,
  TailStyle,
  double,
  double,
  int,
  int,
  int,
  int,
  int,
  int,
  bool,
);

const int _maxTailControlCacheEntries = 192;
final LinkedHashMap<_TailControlCacheKey, BubbleTailControlGeometry>
    _tailControlCache =
    LinkedHashMap<_TailControlCacheKey, BubbleTailControlGeometry>();

double _defaultQuadrantBaseAngle(TailDirection direction) => switch (direction) {
      TailDirection.downRight => math.atan2(0.88, 0.44),
      TailDirection.downLeft => math.atan2(0.88, -0.44),
      TailDirection.upRight => math.atan2(-0.88, 0.44),
      TailDirection.upLeft => math.atan2(-0.88, -0.44),
    };

({Offset point, Offset normal}) _perimeterSampleAtAngle(
  Rect rect,
  BubbleShape shape,
  double angle,
) {
  final rx = math.max(0.5, rect.width / 2);
  final ry = math.max(0.5, rect.height / 2);
  final cosA = math.cos(angle);
  final sinA = math.sin(angle);
  if (shape == BubbleShape.rounded ||
      shape == BubbleShape.electric ||
      shape == BubbleShape.custom) {
    final maxComp = math.max(cosA.abs(), sinA.abs()).clamp(1e-5, 1.0);
    var dx = (cosA / maxComp) * rx;
    var dy = (sinA / maxComp) * ry;
    if (shape == BubbleShape.electric) {
      final shortest = math.max(1.0, rect.shortestSide);
      final chamfer =
          math.min(shortest * .32, math.max(3.0, shortest * .155));
      final excessX = dx.abs() - (rx - chamfer);
      final excessY = dy.abs() - (ry - chamfer);
      if (excessX > 0 && excessY > 0 && excessX + excessY > chamfer) {
        final over = (excessX + excessY - chamfer) * 0.5;
        dx -= dx.sign * over;
        dy -= dy.sign * over;
      }
    }
    final pt = Offset(rect.center.dx + dx, rect.center.dy + dy);
    final rawN = Offset(cosA / rx, sinA / ry);
    final nLen = math.max(1e-5, rawN.distance);
    return (point: pt, normal: rawN / nLen);
  }
  var effRx = rx;
  var effRy = ry;
  final shortest = math.max(1.0, rect.shortestSide);
  if (shape == BubbleShape.shout) {
    final maxDepth = math.min(shortest * .19, math.max(6.0, shortest * .16));
    effRx = math.max(1.0, rx - maxDepth * 0.90);
    effRy = math.max(1.0, ry - maxDepth * 0.90);
  } else if (shape == BubbleShape.thought) {
    final inset = math.min(shortest * .20, math.max(3.0, shortest * .115));
    effRx = math.max(1.0, rx - inset * 0.45);
    effRy = math.max(1.0, ry - inset * 0.45);
  } else if (shape == BubbleShape.wavy) {
    final amp = math.min(shortest * .085, math.max(2.5, shortest * .050));
    effRx = math.max(1.0, rx - amp);
    effRy = math.max(1.0, ry - amp);
  } else if (shape == BubbleShape.gloom) {
    final amp = math.min(shortest * .055, math.max(1.6, shortest * .032));
    effRx = math.max(1.0, rx - amp * 1.2);
    effRy = math.max(1.0, ry - amp * 1.2);
  }
  final pt = Offset(
    rect.center.dx + effRx * cosA,
    rect.center.dy + effRy * sinA,
  );
  final rawN = Offset(cosA / effRx, sinA / effRy);
  final nLen = math.max(1e-5, rawN.distance);
  return (point: pt, normal: rawN / nLen);
}

({
  double reach,
  double baseY,
  double anchorX,
  double halfBase,
  Offset start,
  Offset end,
  Offset tip,
}) _sharpNativeTailLayout(
  Rect rect,
  TailDirection direction,
  double lengthScale, {
  BubbleShape? hostShape,
}) {
  final shortest = math.max(1.0, rect.shortestSide);
  final pointsDown =
      direction == TailDirection.downLeft || direction == TailDirection.downRight;
  final pointsRight =
      direction == TailDirection.upRight || direction == TailDirection.downRight;
  final signX = pointsRight ? 1.0 : -1.0;
  final reach = math.max(12.0, shortest * .24) * lengthScale;
  // Scale root inset proportionally with bubble size (and height on tall
  // vertical ellipses) so medium/large/tall bubbles never detach sharp tails.
  final insetRatio = hostShape == BubbleShape.gloom ? .22 : .18;
  final inset = math.min(
    rect.height * .40,
    math.max(rect.height * .08, math.max(4.0, shortest * insetRatio)),
  );
  final baseScale = 1.0 + ((lengthScale - 1.0) * 0.14).clamp(-0.10, 0.30);
  final baseY = pointsDown ? rect.bottom - inset : rect.top + inset;
  final dyNorm = ((baseY - rect.center.dy) / math.max(1.0, rect.height / 2))
      .clamp(-0.96, 0.96);
  final horizExtent =
      (rect.width / 2) * math.sqrt(math.max(0.08, 1.0 - dyNorm * dyNorm));
  final halfBase = math.min(
    math.min(rect.width * .15, horizExtent * .42),
    math.max(4.0, shortest * (hostShape == BubbleShape.gloom ? .085 : .072)) *
        baseScale,
  );
  final maxAnchorOffset = math.max(0.0, horizExtent - halfBase - 2.0);
  final anchorX =
      rect.center.dx + signX * math.min(rect.width * .21, maxAnchorOffset);
  final tip = Offset(
    anchorX + signX * reach * .52,
    pointsDown ? rect.bottom + reach : rect.top - reach,
  );
  return (
    reach: reach,
    baseY: baseY,
    anchorX: anchorX,
    halfBase: halfBase,
    start: Offset(anchorX - halfBase, baseY),
    end: Offset(anchorX + halfBase, baseY),
    tip: tip,
  );
}

({
  double reach,
  double anchorX,
  double baseY,
  double edgeY,
  double halfBase,
  Offset tip,
}) _electricNativeTailLayout(
  Rect rect,
  TailDirection direction,
  double lengthScale,
) {
  final shortest = math.max(1.0, rect.shortestSide);
  final pointsDown =
      direction == TailDirection.downLeft || direction == TailDirection.downRight;
  final pointsRight =
      direction == TailDirection.upRight || direction == TailDirection.downRight;
  final signX = pointsRight ? 1.0 : -1.0;
  final signY = pointsDown ? 1.0 : -1.0;
  final reach = math.max(17.0, shortest * .35) * lengthScale;
  final chamfer = math.max(4.0, shortest * .15);
  final inset = math.min(rect.height * .34, math.max(3.0, shortest * .12));
  final maxOffset = math.max(2.0, rect.width / 2 - chamfer - shortest * .06);
  final anchorX = rect.center.dx + signX * maxOffset * .58;
  final baseY = pointsDown ? rect.bottom - inset : rect.top + inset;
  final edgeY = pointsDown ? rect.bottom : rect.top;
  final baseScale = 1.0 + ((lengthScale - 1.0) * 0.14).clamp(-0.10, 0.30);
  final halfBase = math.min(
    maxOffset * .34,
    math.max(4.5, shortest * .088) * baseScale,
  );
  final tip = Offset(
    anchorX + signX * reach * .98,
    edgeY + signY * reach,
  );
  return (
    reach: reach,
    anchorX: anchorX,
    baseY: baseY,
    edgeY: edgeY,
    halfBase: halfBase,
    tip: tip,
  );
}

Offset _wavyNativeTailTip(
  Rect rect,
  BubbleTailGeometry base,
  TailDirection direction,
  double lengthScale,
) {
  final shortest = math.max(1.0, rect.shortestSide);
  final pointsDown =
      direction == TailDirection.downLeft || direction == TailDirection.downRight;
  final pointsRight =
      direction == TailDirection.upRight || direction == TailDirection.downRight;
  final signX = pointsRight ? 1.0 : -1.0;
  final reach = math.max(12.0, shortest * .23) * lengthScale;
  final baseMid = Offset.lerp(base.start, base.end, .5)!;
  return Offset(
    baseMid.dx + signX * reach * .64,
    pointsDown ? rect.bottom + reach : rect.top - reach,
  );
}

Offset _legacyStyleTip(
  Rect rect,
  BubblePlacement bubble,
  TailStyle effectiveTail, {
  double? resolvedLengthScale,
}) {
  final shortest = math.max(1.0, rect.shortestSide);
  final lengthScale =
      resolvedLengthScale ?? _normalizedTailLength(bubble.tailLength);
  final sizedBubble = (lengthScale - bubble.tailLength).abs() > 0.0001
      ? bubble.copyWith(tailLength: lengthScale)
      : bubble;
  final pointsDown = bubble.tailDirection == TailDirection.downLeft ||
      bubble.tailDirection == TailDirection.downRight;
  final pointsRight = bubble.tailDirection == TailDirection.upRight ||
      bubble.tailDirection == TailDirection.downRight;
  final signX = pointsRight ? 1.0 : -1.0;

  switch (effectiveTail) {
    case TailStyle.wavy:
      final base = bubbleTailGeometry(rect, sizedBubble);
      return _wavyNativeTailTip(rect, base, bubble.tailDirection, lengthScale);
    case TailStyle.sharp:
      if (bubble.shape == BubbleShape.shout && !bubble.hasCustomTailGeometry) {
        return _shoutNativeTailTip(rect, bubble.tailDirection, lengthScale);
      }
      return _sharpNativeTailLayout(
        rect,
        bubble.tailDirection,
        lengthScale,
        hostShape: bubble.shape,
      ).tip;
    case TailStyle.electric:
      return _electricNativeTailLayout(
        rect,
        bubble.tailDirection,
        lengthScale,
      ).tip;
    case TailStyle.thought:
      final base = bubbleTailGeometry(rect, sizedBubble);
      final circles = _thoughtTailCircles(
        rect,
        base,
        tailLength: lengthScale,
      );
      if (circles.isNotEmpty) return circles.last.center;
      return base.tip;
    case TailStyle.auto:
    case TailStyle.none:
    case TailStyle.curved:
    case TailStyle.custom:
      final base = bubbleTailGeometry(rect, sizedBubble);
      if (effectiveTail == TailStyle.custom) {
        final tailReach = math.max(14.0, shortest * .25) * lengthScale;
        final baseMid = Offset.lerp(base.start, base.end, .5)!;
        return Offset(
          baseMid.dx + signX * tailReach * .62,
          pointsDown ? rect.bottom + tailReach : rect.top - tailReach,
        );
      }
      return base.tip;
  }
}

BubbleTailControlGeometry bubbleTailControlGeometry(
  Rect rect,
  BubblePlacement bubble, {
  TailStyle? resolvedTail,
}) {
  final customStyle = bubble.shape == BubbleShape.custom
      ? CustomBubbleLibrary.instance.styleFor(bubble.customBubbleStyleId)
      : null;
  final effectiveTail = resolvedTail ??
      effectiveTailStyle(
        bubble.shape,
        bubble.tailStyle,
        customStyle: customStyle,
      );
  final lengthScale = _normalizedTailLength(
    effectiveTailLengthFor(bubble, customStyle: customStyle),
  );
  final widthScale = _normalizedTailWidth(
    effectiveTailWidthFor(bubble, customStyle: customStyle),
  );
  final bend = _normalizedTailBend(
    effectiveTailBendFor(bubble, customStyle: customStyle),
  );
  final hasCustomTip = bubble.hasCustomTailTip;
  final usesCustomGeometry = bubble.hasCustomTailGeometry ||
      bend.abs() > 0.001 ||
      (widthScale - TextStyleLimits.defaultTailWidth).abs() > 0.001;
  final cacheKey = (
    bubble.shape,
    bubble.tailDirection,
    effectiveTail,
    rect.width,
    rect.height,
    (lengthScale * 1000).round(),
    hasCustomTip ? (bubble.tailTipOffsetX! * 10000).round() : _nullBucket,
    hasCustomTip ? (bubble.tailTipOffsetY! * 10000).round() : _nullBucket,
    bubble.tailBaseAngle != null && bubble.tailBaseAngle!.isFinite
        ? (bubble.tailBaseAngle! * 10000).round()
        : _nullBucket,
    (bend * 10000).round(),
    (widthScale * 10000).round(),
    usesCustomGeometry,
  );
  final cached = _tailControlCache.remove(cacheKey);
  if (cached != null) {
    _tailControlCache[cacheKey] = cached;
    return cached.translated(rect.topLeft);
  }
  final localRect = Rect.fromLTWH(0, 0, rect.width, rect.height);
  final computed = _computeLocalTailControlGeometry(
    localRect,
    bubble,
    effectiveTail: effectiveTail,
    lengthScale: lengthScale,
    widthScale: widthScale,
    bend: bend,
  );
  _tailControlCache[cacheKey] = computed;
  while (_tailControlCache.length > _maxTailControlCacheEntries) {
    _tailControlCache.remove(_tailControlCache.keys.first);
  }
  return computed.translated(rect.topLeft);
}

double _ellipseShrinkFor(BubbleShape shape) => switch (shape) {
      BubbleShape.thought || BubbleShape.shout => 0.86,
      BubbleShape.wavy || BubbleShape.gloom => 0.90,
      _ => 0.96,
    };

/// Recesses `baseEdgePoint` inward so `baseCenter` is ALWAYS strictly inside
/// the bubble contour — even on highly eccentric ellipses (e.g. 1600×80 at 4°)
/// where retreating along `-outwardNormal` would punch out the far side.
Offset _recessBaseCenterInside(
  Rect rect,
  BubbleShape shape,
  Offset baseEdgePoint,
  Offset outwardNormal,
  double desiredInset,
) {
  final toCenter = rect.center - baseEdgePoint;
  final distToCenter = toCenter.distance;
  if (distToCenter < 1e-4) return rect.center;
  final safeInset = math.min(desiredInset, distToCenter * 0.60);
  var candidate = baseEdgePoint - outwardNormal * safeInset;

  if (shape == BubbleShape.rounded ||
      shape == BubbleShape.electric ||
      shape == BubbleShape.custom) {
    final margin = math.min(rect.shortestSide * 0.20, 4.0);
    final safe = rect.deflate(margin);
    if (!safe.isEmpty) {
      candidate = Offset(
        candidate.dx.clamp(safe.left, safe.right),
        candidate.dy.clamp(safe.top, safe.bottom),
      );
    }
    return candidate;
  }

  final rx = math.max(1.0, rect.width * 0.5);
  final ry = math.max(1.0, rect.height * 0.5);
  final targetScale = _ellipseShrinkFor(shape) * 0.88;
  final u = (candidate.dx - rect.center.dx) / rx;
  final v = (candidate.dy - rect.center.dy) / ry;
  if (u * u + v * v <= targetScale * targetScale) {
    return candidate;
  }
  // Retreating along local normal crossed the narrow ellipse waist: pull
  // radially toward rect.center to guarantee baseCenter stays strictly inside.
  final radialUnit = toCenter / distToCenter;
  final radialCandidate = baseEdgePoint + radialUnit * safeInset;
  final ru = (radialCandidate.dx - rect.center.dx) / rx;
  final rv = (radialCandidate.dy - rect.center.dy) / ry;
  final rNorm = math.sqrt(ru * ru + rv * rv);
  if (rNorm <= targetScale) {
    return radialCandidate;
  }
  final pull = targetScale / math.max(1e-5, rNorm);
  return Offset(
    rect.center.dx + (radialCandidate.dx - rect.center.dx) * pull,
    rect.center.dy + (radialCandidate.dy - rect.center.dy) * pull,
  );
}

double _safeRootHalfWidth(
  Rect rect,
  BubbleShape shape,
  Offset baseCenter,
  Offset axis,
  double desiredHalf,
) {
  if (desiredHalf <= 0.0 || rect.isEmpty) return 0.0;
  if (shape == BubbleShape.rounded ||
      shape == BubbleShape.electric ||
      shape == BubbleShape.custom) {
    final margin = shape == BubbleShape.electric
        ? math.min(rect.shortestSide * 0.14, 18.0)
        : 2.5;
    final safe = rect.deflate(math.min(rect.shortestSide * 0.25, margin));
    var maxT = desiredHalf;
    if (axis.dx.abs() > 1e-4) {
      final availX = math.min(baseCenter.dx - safe.left, safe.right - baseCenter.dx);
      maxT = availX > 0 ? math.min(maxT, availX / axis.dx.abs()) : 0.0;
    }
    if (axis.dy.abs() > 1e-4) {
      final availY = math.min(baseCenter.dy - safe.top, safe.bottom - baseCenter.dy);
      maxT = availY > 0 ? math.min(maxT, availY / axis.dy.abs()) : 0.0;
    }
    return math.max(0.0, math.min(desiredHalf, maxT));
  }
  final rx = math.max(1.0, rect.width * 0.5);
  final ry = math.max(1.0, rect.height * 0.5);
  final shrink = _ellipseShrinkFor(shape);
  final u0 = (baseCenter.dx - rect.center.dx) / rx;
  final v0 = (baseCenter.dy - rect.center.dy) / ry;
  final du = axis.dx / rx;
  final dv = axis.dy / ry;
  final a = du * du + dv * dv;
  if (a <= 1e-9) return desiredHalf;
  final b = u0 * du + v0 * dv;
  final c = u0 * u0 + v0 * v0 - shrink * shrink;
  if (c >= 0) return 0.0;
  final disc = b * b - a * c;
  if (disc <= 0) return 0.0;
  final maxT = (math.sqrt(disc) - b.abs()) / a;
  return math.max(0.0, math.min(desiredHalf, maxT));
}

BubbleTailControlGeometry _computeLocalTailControlGeometry(
  Rect rect,
  BubblePlacement bubble, {
  required TailStyle effectiveTail,
  required double lengthScale,
  required double widthScale,
  required double bend,
}) {
  final shortest = math.max(1.0, rect.shortestSide);
  final usesCustomGeometry = bubble.hasCustomTailGeometry ||
      bend.abs() > 0.001 ||
      (widthScale - TextStyleLimits.defaultTailWidth).abs() > 0.001;

  final rx = math.max(0.5, rect.width / 2);
  final ry = math.max(0.5, rect.height / 2);

  late final Offset tip;
  late final double baseAngle;
  late final Offset baseEdgePoint;
  late final Offset outwardNormal;
  late final Offset baseCenter;
  late final double halfBaseWidth;
  late final Offset baseStart;
  late final Offset baseEnd;

  if (!bubble.hasCustomTailTip && bubble.tailBaseAngle == null) {
    final sizedBubble = (lengthScale - bubble.tailLength).abs() > 0.0001
        ? bubble.copyWith(tailLength: lengthScale)
        : bubble;
    final legacy = bubbleTailGeometry(rect, sizedBubble);
    tip = _legacyStyleTip(
      rect,
      sizedBubble,
      effectiveTail,
      resolvedLengthScale: lengthScale,
    );
    final legacyMid = Offset.lerp(legacy.start, legacy.end, .5)!;
    baseAngle = math.atan2(
      (legacyMid.dy - rect.center.dy) / ry,
      (legacyMid.dx - rect.center.dx) / rx,
    );
    final edgeSample = _perimeterSampleAtAngle(rect, bubble.shape, baseAngle);
    baseEdgePoint = edgeSample.point;
    outwardNormal = edgeSample.normal;
    // Push root slightly deeper inside puffy/burst silhouettes so attached
    // styles (like electric on cloud) connect seamlessly with zero notch gap.
    final deepRecess = switch (bubble.shape) {
      BubbleShape.thought => math.max(6.0, shortest * .18),
      BubbleShape.shout => math.max(6.0, shortest * .22),
      _ => 0.0,
    };
    if (deepRecess > 0 && effectiveTail != TailStyle.thought) {
      baseCenter = _recessBaseCenterInside(
        rect,
        bubble.shape,
        baseEdgePoint,
        outwardNormal,
        deepRecess,
      );
    } else {
      baseCenter = legacyMid;
    }
    final baseHalf =
        ((legacy.end - legacy.start).distance * 0.5) * widthScale;
    final maxHalf = math.min(rect.width, rect.height) * 0.34;
    final rawHalf = baseHalf.clamp(2.5, math.max(3.5, maxHalf)).toDouble();
    final tangent = Offset(-outwardNormal.dy, outwardNormal.dx);
    // Clamp halfBaseWidth so wide tails never poke out as ear-wings on thin
    // ellipses or near rectangle corners.
    halfBaseWidth = _safeRootHalfWidth(
      rect,
      bubble.shape,
      baseCenter,
      tangent,
      rawHalf,
    );
    baseStart = baseCenter - tangent * halfBaseWidth;
    baseEnd = baseCenter + tangent * halfBaseWidth;
  } else {
    if (bubble.hasCustomTailTip) {
      tip = Offset(
        rect.center.dx +
            bubble.tailTipOffsetX!.clamp(
                  -TextStyleLimits.maxTailTipOffset,
                  TextStyleLimits.maxTailTipOffset,
                ) *
                rect.width,
        rect.center.dy +
            bubble.tailTipOffsetY!.clamp(
                  -TextStyleLimits.maxTailTipOffset,
                  TextStyleLimits.maxTailTipOffset,
                ) *
                rect.height,
      );
    } else {
      final a = bubble.tailBaseAngle ??
          _defaultQuadrantBaseAngle(bubble.tailDirection);
      final s = _perimeterSampleAtAngle(rect, bubble.shape, a);
      final reach = math.max(14.0, shortest * .24) * lengthScale;
      tip = s.point + s.normal * reach;
    }

    if (bubble.tailBaseAngle != null) {
      baseAngle = bubble.tailBaseAngle!;
    } else {
      final normDelta = Offset(
        (tip.dx - rect.center.dx) / rx,
        (tip.dy - rect.center.dy) / ry,
      );
      baseAngle = normDelta.distance > 0.02
          ? math.atan2(normDelta.dy, normDelta.dx)
          : _defaultQuadrantBaseAngle(bubble.tailDirection);
    }

    final sample = _perimeterSampleAtAngle(rect, bubble.shape, baseAngle);
    baseEdgePoint = sample.point;
    outwardNormal = sample.normal;

    final recessFactor = switch (bubble.shape) {
      BubbleShape.thought => 0.16,
      BubbleShape.shout => 0.16,
      BubbleShape.wavy || BubbleShape.gloom => 0.14,
      _ => 0.14,
    };
    final rawInset =
        math.min(shortest * .28, math.max(8.0, shortest * recessFactor));
    final distToCenter = (baseEdgePoint - rect.center).distance;
    baseCenter = _recessBaseCenterInside(
      rect,
      bubble.shape,
      baseEdgePoint,
      outwardNormal,
      rawInset,
    );

    final spineLen = (tip - baseEdgePoint).distance;
    final lenBoost =
        (0.88 + math.min(0.42, (spineLen / math.max(40.0, shortest)) * 0.14));
    final desiredHalf =
        math.max(4.5, shortest * .075) * widthScale * lenBoost;
    final maxHalf = math.max(3.5, math.min(shortest * 0.30, distToCenter * 0.55));
    final rawHalf = desiredHalf.clamp(2.5, maxHalf).toDouble();

    final tangent = Offset(-outwardNormal.dy, outwardNormal.dx);
    // Blend base orientation slightly toward spine perpendicular when the tip
    // sweeps at a steep grazing angle so the tail root never collapses flat.
    final spineDir = tip - baseCenter;
    final spineDist = spineDir.distance;
    var rootAxis = tangent;
    if (spineDist > 1.0) {
      final unitSpine = spineDir / spineDist;
      var spinePerp = Offset(-unitSpine.dy, unitSpine.dx);
      if (spinePerp.dx * tangent.dx + spinePerp.dy * tangent.dy < 0) {
        spinePerp = -spinePerp;
      }
      final grazing = (1.0 -
              (unitSpine.dx * outwardNormal.dx +
                      unitSpine.dy * outwardNormal.dy)
                  .abs())
          .clamp(0.0, 1.0);
      final blended = Offset(
        tangent.dx * (1.0 - grazing * 0.55) + spinePerp.dx * (grazing * 0.55),
        tangent.dy * (1.0 - grazing * 0.55) + spinePerp.dy * (grazing * 0.55),
      );
      final bl = blended.distance;
      if (bl > 1e-4) rootAxis = blended / bl;
    }
    halfBaseWidth = _safeRootHalfWidth(
      rect,
      bubble.shape,
      baseCenter,
      rootAxis,
      rawHalf,
    );
    baseStart = baseCenter - rootAxis * halfBaseWidth;
    baseEnd = baseCenter + rootAxis * halfBaseWidth;
  }

  final spineVec = tip - baseEdgePoint;
  final spineLen = math.max(1.0, spineVec.distance);
  final spineUnit = spineVec.distance > 1e-3 ? spineVec / spineLen : outwardNormal;
  final spinePerp = Offset(-spineUnit.dy, spineUnit.dx);
  final spineMid = Offset.lerp(baseEdgePoint, tip, 0.5)!;
  // Dampen bend smoothly on very short tails so left/right edges never cross
  // over each other into a pinched self-intersecting loop.
  final bendDamp =
      (spineLen / math.max(1.0, halfBaseWidth * 2.1)).clamp(0.18, 1.0);
  final bendControl =
      spineMid + spinePerp * (spineLen * bend * 0.55 * bendDamp);
  final bendHandle = Offset(
    0.25 * baseEdgePoint.dx + 0.5 * bendControl.dx + 0.25 * tip.dx,
    0.25 * baseEdgePoint.dy + 0.5 * bendControl.dy + 0.25 * tip.dy,
  );

  return BubbleTailControlGeometry(
    baseCenter: baseCenter,
    baseEdgePoint: baseEdgePoint,
    baseStart: baseStart,
    baseEnd: baseEnd,
    bendControl: bendControl,
    bendHandle: bendHandle,
    tip: tip,
    outwardNormal: outwardNormal,
    baseAngle: baseAngle,
    halfBaseWidth: halfBaseWidth,
    usesCustomGeometry: usesCustomGeometry,
  );
}

BubbleTailGeometry bubbleTailGeometry(Rect rect, BubblePlacement bubble) {
  final shortest = math.max(1.0, rect.shortestSide);
  final lengthScale = _normalizedTailLength(bubble.tailLength);
  // Measure the visible part from the bubble boundary instead of scaling an
  // indirect diagonal vector. This keeps ordinary tails clearly readable
  // while still making an extremely stretched bubble depend only on its short
  // side. The visible reach therefore never collapses into a 3-7px nub and
  // never grows into the long spikes produced by the old long-side formula.
  final visibleReach = math.max(10.0, shortest * .18) * lengthScale;
  final inset = math.min(
    rect.height * .42,
    math.max(3.0, shortest * .13),
  );
  final pointsDown = bubble.tailDirection == TailDirection.downLeft ||
      bubble.tailDirection == TailDirection.downRight;
  final pointsRight = bubble.tailDirection == TailDirection.upRight ||
      bubble.tailDirection == TailDirection.downRight;
  final baseY = pointsDown ? rect.bottom - inset : rect.top + inset;
  final radiusX = math.max(.5, rect.width / 2);
  final radiusY = math.max(.5, rect.height / 2);
  final normalizedY = ((baseY - rect.center.dy) / radiusY).clamp(-1.0, 1.0);
  final horizontalExtent =
      radiusX * math.sqrt(math.max(0.0, 1 - normalizedY * normalizedY));
  final anchorOffset = horizontalExtent * .42;
  final anchorX = rect.center.dx + (pointsRight ? anchorOffset : -anchorOffset);
  final baseScale = 1.0 + ((lengthScale - 1.0) * 0.16).clamp(-0.12, 0.35);
  final desiredHalfBase = math.max(4.0, shortest * .075) * baseScale;
  final availableHalfBase = math.max(
    .6,
    horizontalExtent - anchorOffset - shortest * .01,
  );
  final horizontalHalfBase = math.min(desiredHalfBase, availableHalfBase);

  // Keep both base points inside the body's horizontal chord. Using a
  // percentage of the long side made a tiny tail become a deep slit whenever
  // a bubble was stretched to an extreme aspect ratio.
  return BubbleTailGeometry(
    start: Offset(anchorX - horizontalHalfBase, baseY),
    tip: Offset(
      anchorX + (pointsRight ? visibleReach * .68 : -visibleReach * .68),
      pointsDown ? rect.bottom + visibleReach : rect.top - visibleReach,
    ),
    end: Offset(anchorX + horizontalHalfBase, baseY),
  );
}

List<Offset> bubbleResizeHandles(Rect rect) => [
      rect.topLeft,
      rect.topCenter,
      rect.topRight,
      rect.centerRight,
      rect.bottomRight,
      rect.bottomCenter,
      rect.bottomLeft,
      rect.centerLeft,
    ];

bool bubbleHasPointer(
  BubbleShape shape, {
  TailStyle tailStyle = TailStyle.auto,
  CustomBubbleStyle? customStyle,
}) =>
    effectiveTailStyle(shape, tailStyle, customStyle: customStyle) !=
    TailStyle.none;

/// Shapes whose non-thought vector tail is joined via boolean union.
/// (`shout` with `sharp` builds its blade pointer natively inside the burst
/// ring; `softGlow`, `flash`, and `custom` draw optional tails on a companion
/// layer so their blur / needles / raster artwork remain untouched.)
bool _usesUnionTailPath(
  BubbleShape shape,
  TailStyle effectiveTail, {
  bool usesCustomGeometry = false,
  CustomTailStyle? customTail,
}) {
  if (effectiveTail == TailStyle.none || effectiveTail == TailStyle.thought) {
    return false;
  }
  if (effectiveTail == TailStyle.custom) {
    if (customTail != null &&
        (customTail.kind != CustomTailKind.vector ||
            !customTail.recipe.canUnionWithBody)) {
      return false;
    }
  }
  if (shape == BubbleShape.shout &&
      effectiveTail == TailStyle.sharp &&
      !usesCustomGeometry) {
    return false;
  }
  return switch (shape) {
    BubbleShape.ellipse ||
    BubbleShape.whisper ||
    BubbleShape.wavy ||
    BubbleShape.gloom ||
    BubbleShape.electric ||
    BubbleShape.thought ||
    BubbleShape.rounded ||
    BubbleShape.shout =>
      true,
    BubbleShape.plainText ||
    BubbleShape.softGlow ||
    BubbleShape.flash ||
    BubbleShape.custom =>
      false,
  };
}

Offset _tailCornerAnchor(Rect rect, TailDirection direction) {
  final pointsDown =
      direction == TailDirection.downLeft || direction == TailDirection.downRight;
  final pointsRight =
      direction == TailDirection.upRight || direction == TailDirection.downRight;
  return Offset(
    rect.center.dx + (pointsRight ? rect.width * .24 : -rect.width * .24),
    pointsDown ? rect.bottom : rect.top,
  );
}

/// Smoothstep window in [0, 1] around the tail anchor so wavy / gloom edges
/// calm smoothly into the tail neck without ever cutting jagged steps.
double _tailAnchorProximity(
  Rect rect,
  Offset point,
  TailDirection? direction, {
  Offset? customAnchor,
  double halfWindow = 0.44,
}) {
  if (direction == null && customAnchor == null) return 0.0;
  final anchor = customAnchor ?? _tailCornerAnchor(rect, direction!);
  final a1 = math.atan2(point.dy - rect.center.dy, point.dx - rect.center.dx);
  final a2 = math.atan2(anchor.dy - rect.center.dy, anchor.dx - rect.center.dx);
  var diff = (a1 - a2).abs();
  if (diff > math.pi) diff = math.pi * 2 - diff;
  if (diff >= halfWindow) return 0.0;
  final t = 1.0 - diff / halfWindow;
  return t * t * (3.0 - 2.0 * t);
}

/// Builds any non-thought tail style along a 360° freeform quadratic Bezier
/// spine with consistent non-twisting root orientation.
/// Maps a canonical custom tail point `(t, s)` along [ctrl]'s 360° bent spine.
Offset _mapCustomTailCanonicalPoint(
  BubbleTailControlGeometry ctrl,
  Offset canonical, {
  bool flipLateral = false,
}) {
  final t = canonical.dx.clamp(0.0, 1.0);
  final pt = ctrl.spinePoint(t);
  final dir = ctrl.spineTangent(t);
  final leftN = Offset(-dir.dy, dir.dx);
  final sign = flipLateral ? -1.0 : 1.0;
  return pt + leftN * (canonical.dy * sign * ctrl.halfBaseWidth);
}

/// Builds a closed vector silhouette for a user-designed [CustomTailRecipe]
/// along [ctrl]'s 360° bent spine with guaranteed non-twisting orientation.
Path _customVectorTailPath(
  BubbleTailControlGeometry ctrl,
  CustomTailRecipe recipe,
) {
  final spineVec = ctrl.tip - ctrl.baseCenter;
  if (spineVec.distance < 1.5) return Path();
  final rootDir = ctrl.spineTangent(0.0);
  final rootLeft = Offset(-rootDir.dy, rootDir.dx);
  final startRel = ctrl.baseStart - ctrl.baseCenter;
  final startIsLeft = startRel.dx * rootLeft.dx + startRel.dy * rootLeft.dy >= 0;
  final leftBase = startIsLeft ? ctrl.baseStart : ctrl.baseEnd;
  final rightBase = startIsLeft ? ctrl.baseEnd : ctrl.baseStart;

  final leftPts = <Offset>[
    leftBase,
    for (final p in recipe.leftPoints)
      _mapCustomTailCanonicalPoint(ctrl, p),
  ];
  final rightPts = <Offset>[
    rightBase,
    for (final p in recipe.rightPoints)
      _mapCustomTailCanonicalPoint(ctrl, p),
  ];

  if (recipe.smoothCurve) {
    return _taperedRibbonPath(leftPts, rightPts, ctrl.tip);
  }
  final path = Path()..moveTo(leftPts.first.dx, leftPts.first.dy);
  for (var i = 1; i < leftPts.length; i++) {
    path.lineTo(leftPts[i].dx, leftPts[i].dy);
  }
  path.lineTo(ctrl.tip.dx, ctrl.tip.dy);
  for (var i = rightPts.length - 1; i >= 0; i--) {
    path.lineTo(rightPts[i].dx, rightPts[i].dy);
  }
  return path..close();
}

List<({Offset center, double radius})> _customBeadChainCircles(
  Rect rect,
  BubbleTailControlGeometry ctrl,
  CustomTailRecipe recipe, {
  Path? hostPath,
  double tailWidth = TextStyleLimits.defaultTailWidth,
  double strokeWidth = 3.0,
}) {
  final shortest = math.max(1.0, rect.shortestSide);
  final widthScale = _normalizedTailWidth(tailWidth) * recipe.beadScale;
  final path = hostPath ?? (Path()..addOval(rect));

  var tLow = 0.0;
  var tHigh = 1.0;
  if (!path.contains(ctrl.spinePoint(tHigh))) {
    for (var i = 0; i < 12; i++) {
      final mid = (tLow + tHigh) * 0.5;
      if (path.contains(ctrl.spinePoint(mid))) {
        tLow = mid;
      } else {
        tHigh = mid;
      }
    }
  } else {
    // Tip is completely inside the bubble body; avoid spilling beads over text.
    return const [];
  }

  const samples = 40;
  final ts = List<double>.filled(samples + 1, 0);
  final dists = List<double>.filled(samples + 1, 0);
  var prev = ctrl.spinePoint(tHigh);
  ts[0] = tHigh;
  var totalLen = 0.0;
  for (var i = 1; i <= samples; i++) {
    final t = tHigh + (1.0 - tHigh) * (i / samples);
    final curr = ctrl.spinePoint(t);
    totalLen += (curr - prev).distance;
    ts[i] = t;
    dists[i] = totalLen;
    prev = curr;
  }
  if (totalLen < 2.0) return const [];

  Offset pointAtDist(double d) {
    final target = d.clamp(0.0, totalLen);
    var lo = 0;
    var hi = samples;
    while (lo + 1 < hi) {
      final mid = (lo + hi) >> 1;
      if (dists[mid] < target) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final seg = math.max(1e-4, dists[hi] - dists[lo]);
    final frac = ((target - dists[lo]) / seg).clamp(0.0, 1.0);
    return ctrl.spinePoint(ts[lo] + (ts[hi] - ts[lo]) * frac);
  }

  final maxCount = recipe.beadCount.clamp(2, 7);
  final shapeFactor =
      recipe.beadShape == CustomTailBeadShape.cloudPuff ? 1.24 : 1.06;
  final strokeGap = recipe.strokeStyle == CustomTailStrokeStyle.none
      ? 1.0
      : math.max(1.5, strokeWidth * 1.15);
  const minBeadRadius = 1.4;

  // Dynamically reduce bead count when the visible tail arc is too short to
  // fit all requested beads without overlapping cloud puffs or strokes.
  var count = maxCount;
  while (count > 1) {
    final minRequired = count * (2.0 * minBeadRadius * shapeFactor) +
        (count - 1) * strokeGap;
    if (minRequired <= totalLen * 0.94) break;
    count--;
  }
  final rawMax = math.max(5.2, shortest * .072) * widthScale;
  final rawMin = math.max(2.8, shortest * .030) * math.sqrt(widthScale);
  final rawRadii = <double>[
    for (var i = 0; i < count; i++)
      ui.lerpDouble(
        rawMax,
        rawMin,
        math.pow(count == 1 ? 1.0 : i / (count - 1), 0.82).toDouble(),
      )!,
  ];
  final sumFootprints =
      rawRadii.fold<double>(0.0, (s, r) => s + r * 2.0 * shapeFactor);
  final maxAvailForBeads = math.max(
    minBeadRadius * 2.0,
    totalLen * 0.92 - (count - 1) * strokeGap,
  );
  final fitScale = sumFootprints > 0
      ? math.min(1.0, maxAvailForBeads / sumFootprints)
      : 1.0;
  final radii = [
    for (final r in rawRadii)
      math.min(
        maxAvailForBeads * 0.5 / shapeFactor,
        math.max(minBeadRadius, r * fitScale),
      ),
  ];
  final actualFootprintSum =
      radii.fold<double>(0.0, (s, r) => s + r * 2.0 * shapeFactor);
  final remaining = math.max(
    0.0,
    totalLen - actualFootprintSum - (count - 1) * strokeGap,
  );
  final startClearance = count == 1
      ? math.min(totalLen * 0.5, remaining * 0.5)
      : math.min(remaining * 0.45, radii.first * shapeFactor * 0.6 + strokeGap);
  final extraGap = count > 1
      ? math.max(0.0, (remaining - startClearance) / (count - 1))
      : 0.0;
  final circles = <({Offset center, double radius})>[];
  var cursor = startClearance;
  for (var i = 0; i < count; i++) {
    final r = radii[i];
    final centerDist =
        count == 1 ? math.min(totalLen, startClearance + r * shapeFactor) : cursor + r * shapeFactor;
    circles.add((center: pointAtDist(centerDist), radius: r));
    cursor = centerDist + r * shapeFactor + strokeGap + extraGap;
  }
  return circles;
}

Path _freeformTailPath(
  Rect rect,
  BubbleTailControlGeometry ctrl,
  TailStyle tailStyle, {
  double tailBend = 0.0,
}) {
  final shortest = math.max(1.0, rect.shortestSide);
  final spineVec = ctrl.tip - ctrl.baseCenter;
  if (spineVec.distance < 1.5) return Path();

  final rootDir = ctrl.spineTangent(0.0);
  final rootLeft = Offset(-rootDir.dy, rootDir.dx);
  final startRel = ctrl.baseStart - ctrl.baseCenter;
  final startIsLeft = startRel.dx * rootLeft.dx + startRel.dy * rootLeft.dy >= 0;
  final leftBase = startIsLeft ? ctrl.baseStart : ctrl.baseEnd;
  final rightBase = startIsLeft ? ctrl.baseEnd : ctrl.baseStart;
  final halfBase = ctrl.halfBaseWidth;

  if (tailStyle == TailStyle.sharp) {
    final backAnchor = ctrl.baseCenter -
        ctrl.outwardNormal * math.min(halfBase * 0.75, shortest * 0.08);
    if (tailBend.abs() < 0.03) {
      return Path()
        ..moveTo(backAnchor.dx, backAnchor.dy)
        ..lineTo(leftBase.dx, leftBase.dy)
        ..lineTo(ctrl.tip.dx, ctrl.tip.dy)
        ..lineTo(rightBase.dx, rightBase.dy)
        ..close();
    }
    const steps = 16;
    final leftPts = <Offset>[leftBase];
    final rightPts = <Offset>[rightBase];
    for (var i = 1; i < steps; i++) {
      final t = i / steps;
      final pt = ctrl.spinePoint(t);
      final dir = ctrl.spineTangent(t);
      final leftN = Offset(-dir.dy, dir.dx);
      final w = halfBase * (1.0 - t);
      leftPts.add(pt + leftN * w);
      rightPts.add(pt - leftN * w);
    }
    return _taperedRibbonPath(
      leftPts,
      rightPts,
      ctrl.tip,
      backAnchor: backAnchor,
    );
  }

  if (tailStyle == TailStyle.electric) {
    final visibleLen = math.max(12.0, (ctrl.tip - ctrl.baseEdgePoint).distance);
    final jog = math.min(visibleLen * 0.25, math.max(9.0, shortest * 0.28));
    Offset spineAt(double t, double lateral) {
      final pt = ctrl.spinePoint(t);
      final dir = ctrl.spineTangent(t);
      final leftN = Offset(-dir.dy, dir.dx);
      return pt + leftN * lateral;
    }

    final l1 = spineAt(0.42, jog * 0.42 + halfBase * 0.56);
    final l2 = spineAt(0.46, -jog * 0.16 + halfBase * 0.34);
    final r2 = spineAt(0.54, -jog * 0.42 - halfBase * 0.34);
    final r1 = spineAt(0.38, jog * 0.16 - halfBase * 0.52);

    final backAnchor = ctrl.baseCenter -
        ctrl.outwardNormal * math.min(halfBase * 0.75, shortest * 0.08);
    return Path()
      ..moveTo(backAnchor.dx, backAnchor.dy)
      ..lineTo(leftBase.dx, leftBase.dy)
      ..lineTo(l1.dx, l1.dy)
      ..lineTo(l2.dx, l2.dy)
      ..lineTo(ctrl.tip.dx, ctrl.tip.dy)
      ..lineTo(r2.dx, r2.dy)
      ..lineTo(r1.dx, r1.dy)
      ..lineTo(rightBase.dx, rightBase.dy)
      ..close();
  }

  if (tailStyle == TailStyle.wavy) {
    const steps = 20;
    final visibleLen = math.max(12.0, (ctrl.tip - ctrl.baseEdgePoint).distance);
    final cycles = (visibleLen / math.max(24.0, shortest * 0.28)).clamp(1.2, 3.0);
    final wiggle = (shortest * 0.036).clamp(2.2, 6.5) *
        math.min(1.4, 0.72 + visibleLen / math.max(40.0, shortest) * 0.25);
    final leftPts = <Offset>[leftBase];
    final rightPts = <Offset>[rightBase];
    for (var i = 1; i < steps; i++) {
      final t = i / steps;
      final pt = ctrl.spinePoint(t);
      final dir = ctrl.spineTangent(t);
      final leftN = Offset(-dir.dy, dir.dx);
      final envelope = math.sin(t * math.pi) * (1.0 - t * 0.35);
      final wave = math.sin(t * math.pi * 2 * cycles) * wiggle * envelope;
      final center = pt + leftN * wave;
      final w = halfBase * math.pow(1.0 - t, 1.02);
      leftPts.add(center + leftN * w);
      rightPts.add(center - leftN * w);
    }
    final backAnchor = ctrl.baseCenter -
        ctrl.outwardNormal * math.min(halfBase * 0.75, shortest * 0.08);
    return _taperedRibbonPath(
      leftPts,
      rightPts,
      ctrl.tip,
      backAnchor: backAnchor,
    );
  }

  // Default: organic manga curved tail along the quadratic Bezier spine.
  const steps = 14;
  final leftPts = <Offset>[leftBase];
  final rightPts = <Offset>[rightBase];
  for (var i = 1; i < steps; i++) {
    final t = i / steps;
    final pt = ctrl.spinePoint(t);
    final dir = ctrl.spineTangent(t);
    final leftN = Offset(-dir.dy, dir.dx);
    final w = halfBase * math.pow(1.0 - t, 1.14);
    leftPts.add(pt + leftN * w);
    rightPts.add(pt - leftN * w);
  }
  final backAnchor = ctrl.baseCenter -
      ctrl.outwardNormal * math.min(halfBase * 0.75, shortest * 0.08);
  return _taperedRibbonPath(
    leftPts,
    rightPts,
    ctrl.tip,
    backAnchor: backAnchor,
  );
}

Path buildTaperedTailRibbonPath(
  List<Offset> leftPts,
  List<Offset> rightPts,
  Offset tip, {
  Offset? backAnchor,
}) =>
    _taperedRibbonPath(leftPts, rightPts, tip, backAnchor: backAnchor);

Path _taperedRibbonPath(
  List<Offset> leftPts,
  List<Offset> rightPts,
  Offset tip, {
  Offset? backAnchor,
}) {
  final path = Path();
  if (backAnchor != null) {
    path
      ..moveTo(backAnchor.dx, backAnchor.dy)
      ..lineTo(leftPts.first.dx, leftPts.first.dy);
  } else {
    path.moveTo(leftPts.first.dx, leftPts.first.dy);
  }
  if (leftPts.length > 1) {
    final firstMid = Offset.lerp(leftPts[0], leftPts[1], 0.5)!;
    path.lineTo(firstMid.dx, firstMid.dy);
    for (var i = 1; i < leftPts.length - 1; i++) {
      final mid = Offset.lerp(leftPts[i], leftPts[i + 1], 0.5)!;
      path.quadraticBezierTo(leftPts[i].dx, leftPts[i].dy, mid.dx, mid.dy);
    }
    path.quadraticBezierTo(
      leftPts.last.dx,
      leftPts.last.dy,
      tip.dx,
      tip.dy,
    );
  } else {
    path.lineTo(tip.dx, tip.dy);
  }
  if (rightPts.length > 1) {
    final lastMid = Offset.lerp(
      rightPts.last,
      rightPts[rightPts.length - 2],
      0.5,
    )!;
    path.quadraticBezierTo(
      rightPts.last.dx,
      rightPts.last.dy,
      lastMid.dx,
      lastMid.dy,
    );
    for (var i = rightPts.length - 2; i >= 1; i--) {
      final mid = Offset.lerp(rightPts[i], rightPts[i - 1], 0.5)!;
      path.quadraticBezierTo(rightPts[i].dx, rightPts[i].dy, mid.dx, mid.dy);
    }
  }
  path
    ..lineTo(rightPts.first.dx, rightPts.first.dy)
    ..close();
  return path;
}

Path _bubbleTailPath(BubbleTailGeometry tail) {
  final firstControl = Offset.lerp(tail.start, tail.tip, .62)!;
  final secondControl = Offset.lerp(tail.tip, tail.end, .38)!;
  return Path()
    ..moveTo(tail.start.dx, tail.start.dy)
    ..quadraticBezierTo(
      firstControl.dx,
      firstControl.dy,
      tail.tip.dx,
      tail.tip.dy,
    )
    ..quadraticBezierTo(
      secondControl.dx,
      secondControl.dy,
      tail.end.dx,
      tail.end.dy,
    )
    ..close();
}

Path _tailPathForStyle(
  Rect rect,
  TailDirection direction,
  TailStyle tailStyle,
  double tailLength, {
  BubbleShape? hostShape,
}) {
  final shortest = math.max(1.0, rect.shortestSide);
  final lengthScale = _normalizedTailLength(tailLength);
  final pointsDown =
      direction == TailDirection.downLeft || direction == TailDirection.downRight;
  final pointsRight =
      direction == TailDirection.upRight || direction == TailDirection.downRight;
  final signX = pointsRight ? 1.0 : -1.0;
  final signY = pointsDown ? 1.0 : -1.0;

  if (tailStyle == TailStyle.wavy) {
    final tail = bubbleTailGeometry(
      rect,
      BubblePlacement(
        caption: const CaptionLine(speaker: '', text: ''),
        x: rect.left,
        y: rect.top,
        width: rect.width,
        height: rect.height,
        tailDirection: direction,
        tailLength: lengthScale,
      ),
    );
    final tip = _wavyNativeTailTip(rect, tail, direction, lengthScale);
    final wiggle = math.max(2.8, shortest * .048) *
        math.min(1.5, 0.75 + 0.25 * lengthScale);
    final s1 = Offset.lerp(tail.start, tip, .34)! + Offset(-signX * wiggle, 0);
    final s2 =
        Offset.lerp(tail.start, tip, .70)! + Offset(signX * wiggle * .85, 0);
    final e1 =
        Offset.lerp(tail.end, tip, .70)! + Offset(signX * wiggle * .75, 0);
    final e2 =
        Offset.lerp(tail.end, tip, .34)! + Offset(-signX * wiggle * .75, 0);
    return Path()
      ..moveTo(tail.start.dx, tail.start.dy)
      ..cubicTo(s1.dx, s1.dy, s2.dx, s2.dy, tip.dx, tip.dy)
      ..cubicTo(e1.dx, e1.dy, e2.dx, e2.dy, tail.end.dx, tail.end.dy)
      ..close();
  }

  if (tailStyle == TailStyle.sharp) {
    final layout = _sharpNativeTailLayout(
      rect,
      direction,
      lengthScale,
      hostShape: hostShape,
    );
    final start = layout.start;
    final end = layout.end;
    final tip = layout.tip;
    if (hostShape == BubbleShape.gloom) {
      final c1 = Offset.lerp(start, tip, .58)!;
      final c2 = Offset.lerp(tip, end, .42)!;
      return Path()
        ..moveTo(start.dx, start.dy)
        ..quadraticBezierTo(c1.dx, c1.dy, tip.dx, tip.dy)
        ..quadraticBezierTo(c2.dx, c2.dy, end.dx, end.dy)
        ..close();
    }
    // Crisp razor-straight angular comic blade pointer.
    return Path()
      ..moveTo(start.dx, start.dy)
      ..lineTo(tip.dx, tip.dy)
      ..lineTo(end.dx, end.dy)
      ..close();
  }

  if (tailStyle == TailStyle.electric) {
    // Classic clean manga Z-bolt lightning tail for phone / radio / broadcast.
    final layout = _electricNativeTailLayout(rect, direction, lengthScale);
    final reach = layout.reach;
    final anchorX = layout.anchorX;
    final baseY = layout.baseY;
    final edgeY = layout.edgeY;
    final halfBase = layout.halfBase;

    final outerBase = Offset(anchorX + signX * halfBase, baseY);
    final outerKnee1 = Offset(
      anchorX + signX * (halfBase * .65 + reach * .54),
      edgeY + signY * reach * .40,
    );
    final outerKnee2 = Offset(
      anchorX + signX * (reach * .28),
      edgeY + signY * reach * .45,
    );
    final tip = layout.tip;
    final innerKnee2 = Offset(
      anchorX - signX * (reach * .04),
      edgeY + signY * reach * .54,
    );
    final innerKnee1 = Offset(
      anchorX + signX * (reach * .14),
      edgeY + signY * reach * .36,
    );
    final innerBase = Offset(anchorX - signX * halfBase, baseY);

    return Path()
      ..moveTo(innerBase.dx, innerBase.dy)
      ..lineTo(innerKnee1.dx, innerKnee1.dy)
      ..lineTo(innerKnee2.dx, innerKnee2.dy)
      ..lineTo(tip.dx, tip.dy)
      ..lineTo(outerKnee2.dx, outerKnee2.dy)
      ..lineTo(outerKnee1.dx, outerKnee1.dy)
      ..lineTo(outerBase.dx, outerBase.dy)
      ..close();
  }

  return _bubbleTailPath(
    bubbleTailGeometry(
      rect,
      BubblePlacement(
        caption: const CaptionLine(speaker: '', text: ''),
        x: rect.left,
        y: rect.top,
        width: rect.width,
        height: rect.height,
        tailDirection: direction,
        tailLength: lengthScale,
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// Parametric orbit samplers (arc-length uniform ellipse / capsule hybrid)
// ---------------------------------------------------------------------------

class _OrbitSample {
  const _OrbitSample(this.point, this.normal);

  final Offset point;
  final Offset normal;
}

double _pillPerimeter(Size size) {
  final diameter = math.min(size.width, size.height);
  final straight = math.max(size.width, size.height) - diameter;
  return math.pi * diameter + straight * 2;
}

_OrbitSample _pillPointAt(Rect rect, double distance) {
  final radius = math.max(.5, rect.shortestSide / 2);
  final straight = math.max(0.0, math.max(rect.width, rect.height) - radius * 2);
  final semicircle = math.pi * radius;
  final perimeter = math.max(.001, straight * 2 + semicircle * 2);
  var cursor = distance % perimeter;
  if (cursor < 0) cursor += perimeter;

  if (rect.width >= rect.height) {
    if (cursor <= straight) {
      return _OrbitSample(
        Offset(rect.left + radius + cursor, rect.top),
        const Offset(0, -1),
      );
    }
    cursor -= straight;
    if (cursor <= semicircle) {
      final angle = -math.pi / 2 + cursor / radius;
      final nx = math.cos(angle);
      final ny = math.sin(angle);
      return _OrbitSample(
        Offset(rect.right - radius + nx * radius, rect.center.dy + ny * radius),
        Offset(nx, ny),
      );
    }
    cursor -= semicircle;
    if (cursor <= straight) {
      return _OrbitSample(
        Offset(rect.right - radius - cursor, rect.bottom),
        const Offset(0, 1),
      );
    }
    cursor -= straight;
    final angle = math.pi / 2 + cursor / radius;
    final nx = math.cos(angle);
    final ny = math.sin(angle);
    return _OrbitSample(
      Offset(rect.left + radius + nx * radius, rect.center.dy + ny * radius),
      Offset(nx, ny),
    );
  }

  if (cursor <= straight) {
    return _OrbitSample(
      Offset(rect.right, rect.top + radius + cursor),
      const Offset(1, 0),
    );
  }
  cursor -= straight;
  if (cursor <= semicircle) {
    final angle = cursor / radius;
    final nx = math.cos(angle);
    final ny = math.sin(angle);
    return _OrbitSample(
      Offset(rect.center.dx + nx * radius, rect.bottom - radius + ny * radius),
      Offset(nx, ny),
    );
  }
  cursor -= semicircle;
  if (cursor <= straight) {
    return _OrbitSample(
      Offset(rect.left, rect.bottom - radius - cursor),
      const Offset(-1, 0),
    );
  }
  cursor -= straight;
  final angle = math.pi + cursor / radius;
  final nx = math.cos(angle);
  final ny = math.sin(angle);
  return _OrbitSample(
    Offset(rect.center.dx + nx * radius, rect.top + radius + ny * radius),
    Offset(nx, ny),
  );
}

class _ClosedOrbit {
  _ClosedOrbit._(this._rect, this._usePill, this._perimeter, this._tableAngles,
      this._tableLengths);

  factory _ClosedOrbit.forRect(Rect rect, {double pillAspectThreshold = 1.85}) {
    final w = math.max(.5, rect.width);
    final h = math.max(.5, rect.height);
    final aspect = math.max(w, h) / math.min(w, h);
    if (aspect > pillAspectThreshold) {
      return _ClosedOrbit._(
        rect,
        true,
        _pillPerimeter(rect.size),
        const [],
        const [],
      );
    }
    const steps = 180;
    final rx = w / 2;
    final ry = h / 2;
    final angles = List<double>.filled(steps + 1, 0);
    final lengths = List<double>.filled(steps + 1, 0);
    var prev = Offset(rx * math.cos(-math.pi / 2), ry * math.sin(-math.pi / 2));
    var total = 0.0;
    angles[0] = -math.pi / 2;
    for (var i = 1; i <= steps; i++) {
      final angle = -math.pi / 2 + math.pi * 2 * i / steps;
      final curr = Offset(rx * math.cos(angle), ry * math.sin(angle));
      total += (curr - prev).distance;
      angles[i] = angle;
      lengths[i] = total;
      prev = curr;
    }
    return _ClosedOrbit._(rect, false, math.max(.001, total), angles, lengths);
  }

  final Rect _rect;
  final bool _usePill;
  final double _perimeter;
  final List<double> _tableAngles;
  final List<double> _tableLengths;

  double get perimeter => _perimeter;

  _OrbitSample sampleAtFraction(double fraction) {
    var f = fraction % 1.0;
    if (f < 0) f += 1.0;
    final target = f * _perimeter;
    if (_usePill) {
      return _pillPointAt(_rect, target);
    }
    var lo = 0;
    var hi = _tableLengths.length - 1;
    while (lo + 1 < hi) {
      final mid = (lo + hi) >> 1;
      if (_tableLengths[mid] < target) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final segLen = math.max(.00001, _tableLengths[hi] - _tableLengths[lo]);
    final t = ((target - _tableLengths[lo]) / segLen).clamp(0.0, 1.0);
    final angle = _tableAngles[lo] + (_tableAngles[hi] - _tableAngles[lo]) * t;
    final rx = math.max(.25, _rect.width / 2);
    final ry = math.max(.25, _rect.height / 2);
    final cosA = math.cos(angle);
    final sinA = math.sin(angle);
    final point = Offset(
      _rect.center.dx + rx * cosA,
      _rect.center.dy + ry * sinA,
    );
    final nx = cosA / rx;
    final ny = sinA / ry;
    final nLen = math.max(.00001, math.sqrt(nx * nx + ny * ny));
    return _OrbitSample(point, Offset(nx / nLen, ny / nLen));
  }
}

// ---------------------------------------------------------------------------
// 1. Clean Classic Thought Cloud (crisp white puffs + curved bubble trail)
// ---------------------------------------------------------------------------

Path _thoughtCloudPath(Rect rect) {
  if (rect.isEmpty) return Path();
  final shortest = rect.shortestSide;
  if (shortest < 10) return Path()..addOval(rect);

  final protrusionMax = math.max(3.0, shortest * .115);
  final inset = math.min(protrusionMax, shortest * .20);
  final inner = rect.deflate(inset);
  if (inner.width <= 3 || inner.height <= 3) {
    return Path()..addOval(rect);
  }

  final orbit = _ClosedOrbit.forRect(inner, pillAspectThreshold: 1.65);
  final targetLobeSpan = math.max(16.0, shortest * .34);
  final lobeCount = (orbit.perimeter / targetLobeSpan).round().clamp(11, 32);

  const weightPattern = [
    1.34,
    0.78,
    1.12,
    0.74,
    1.36,
    0.86,
    1.18,
    0.76,
    1.28,
    0.82,
    1.04,
    0.88,
  ];
  final weights = List<double>.generate(
    lobeCount,
    (i) => weightPattern[i % weightPattern.length],
    growable: false,
  );
  final weightSum = weights.fold<double>(0, (a, b) => a + b);

  final boundaryPoints = <Offset>[];
  var acc = 0.0;
  for (var i = 0; i < lobeCount; i++) {
    boundaryPoints.add(orbit.sampleAtFraction(acc / weightSum).point);
    acc += weights[i];
  }

  final path = Path()
    ..moveTo(boundaryPoints.first.dx, boundaryPoints.first.dy);
  for (var i = 0; i < lobeCount; i++) {
    final p0 = boundaryPoints[i];
    final p1 = boundaryPoints[(i + 1) % lobeCount];
    final chord = p1 - p0;
    final len = chord.distance;
    if (len < .001) continue;
    final tangent = chord / len;
    final outward = Offset(tangent.dy, -tangent.dx);
    final rhythm = 0.90 + 0.20 * (((i * 5 + 2) % 4) / 3.0);
    final bulge = math.min(
      inset * 1.18,
      math.max(len * .30, len * .42 * rhythm),
    );
    final c1 = p0 + outward * (bulge * 1.28) + tangent * (len * .05);
    final c2 = p1 + outward * (bulge * 1.28) - tangent * (len * .05);
    path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p1.dx, p1.dy);
  }
  return path..close();
}

Offset _findPathExitPoint(
  Path shapePath,
  Offset origin,
  Offset unitDirection,
  double maxDistance,
) {
  var low = 0.0;
  var high = maxDistance;
  while (high < maxDistance * 2.5 &&
      shapePath.contains(origin + unitDirection * high)) {
    high *= 1.4;
  }
  for (var i = 0; i < 14; i++) {
    final mid = (low + high) * .5;
    if (shapePath.contains(origin + unitDirection * mid)) {
      low = mid;
    } else {
      high = mid;
    }
  }
  return origin + unitDirection * high;
}

List<({Offset center, double radius})> _thoughtTailCircles(
  Rect rect,
  BubbleTailGeometry tail, {
  Path? cloudPath,
  double tailLength = TextStyleLimits.defaultTailLength,
}) {
  final anchor = Offset.lerp(tail.start, tail.end, .5)!;
  final delta = tail.tip - anchor;
  if (delta.distance < .001) return const [];
  final direction = delta / delta.distance;
  final path = cloudPath ?? _thoughtCloudPath(rect);
  final maxProbe = math.max(rect.width, rect.height) * .75;
  final edge = _findPathExitPoint(path, anchor, direction, maxProbe);

  final scale = _normalizedTailLength(tailLength);
  final shortest = math.max(1.0, rect.shortestSide);
  final radii = <double>[
    math.max(5.2, shortest * .068),
    math.max(3.6, shortest * .045),
    if (scale >= 0.56) math.max(2.3, shortest * .027),
    if (scale >= 1.55) math.max(1.9, shortest * .020),
    if (scale >= 2.20) math.max(1.6, shortest * .015),
  ];
  final baseGap = math.max(2.2, shortest * .026);
  final gap = baseGap * (0.45 + 0.55 * scale);
  final stepStretch = scale > 1.0 ? (scale - 1.0) * radii.first * 0.48 : 0.0;
  final perpSign = direction.dx >= 0 ? -1.0 : 1.0;
  final perp = Offset(-direction.dy * perpSign, direction.dx * perpSign);
  const curveOffsets = [0.0, 0.34, 0.92, 1.55, 2.15];

  final circles = <({Offset center, double radius})>[];
  var travel = gap * .65 + radii.first;
  for (var i = 0; i < radii.length; i++) {
    final radius = radii[i];
    if (i > 0) {
      travel += radii[i - 1] + radius + gap + stepStretch;
    }
    final center = edge +
        direction * travel +
        perp * (radii.first * curveOffsets[i]);
    circles.add((center: center, radius: radius));
  }
  return circles;
}

List<({Offset center, double radius})> _thoughtTailCirclesFreeform(
  Rect rect,
  BubbleTailControlGeometry ctrl, {
  Path? cloudPath,
  double tailWidth = TextStyleLimits.defaultTailWidth,
}) {
  final shortest = math.max(1.0, rect.shortestSide);
  final widthScale = _normalizedTailWidth(tailWidth);
  final path = cloudPath ?? _thoughtCloudPath(rect);

  // Locate where the spine exits the bubble outline using binary search on t.
  var tLow = 0.0;
  var tHigh = 1.0;
  if (!path.contains(ctrl.spinePoint(tHigh))) {
    for (var i = 0; i < 12; i++) {
      final mid = (tLow + tHigh) * 0.5;
      if (path.contains(ctrl.spinePoint(mid))) {
        tLow = mid;
      } else {
        tHigh = mid;
      }
    }
  } else {
    // Tip is inside the bubble; avoid dumping beads over caption text.
    return const [];
  }

  final exitPt = ctrl.spinePoint(tHigh);
  final approxArc = (ctrl.bendHandle - exitPt).distance +
      (ctrl.tip - ctrl.bendHandle).distance;
  if (approxArc < 4.0) return const [];

  final rMax = math.max(5.0, shortest * .068) * widthScale;
  final rMin = math.max(2.2, shortest * .024) * math.sqrt(widthScale);
  final stepTarget = math.max(14.0, (rMax + rMin) * 1.45);
  final count = (approxArc / stepTarget).round().clamp(2, 6);

  // Sample arc-length table along spine from tHigh..1.0 so circles space evenly
  // and the final pearl lands cleanly at ctrl.tip!
  const samples = 40;
  final ts = List<double>.filled(samples + 1, 0);
  final dists = List<double>.filled(samples + 1, 0);
  var prev = ctrl.spinePoint(tHigh);
  ts[0] = tHigh;
  var totalLen = 0.0;
  for (var i = 1; i <= samples; i++) {
    final t = tHigh + (1.0 - tHigh) * (i / samples);
    final curr = ctrl.spinePoint(t);
    totalLen += (curr - prev).distance;
    ts[i] = t;
    dists[i] = totalLen;
    prev = curr;
  }
  if (totalLen < 2.0) return const [];

  Offset pointAtDist(double d) {
    final target = d.clamp(0.0, totalLen);
    var lo = 0;
    var hi = samples;
    while (lo + 1 < hi) {
      final mid = (lo + hi) >> 1;
      if (dists[mid] < target) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final seg = math.max(1e-4, dists[hi] - dists[lo]);
    final frac = ((target - dists[lo]) / seg).clamp(0.0, 1.0);
    return ctrl.spinePoint(ts[lo] + (ts[hi] - ts[lo]) * frac);
  }

  final startClearance = math.min(totalLen * 0.42, rMax * 1.25 + 2.5);
  final span = math.max(1.0, totalLen - startClearance);
  final circles = <({Offset center, double radius})>[];
  for (var i = 0; i < count; i++) {
    final f = count == 1 ? 1.0 : i / (count - 1);
    final radius = ui.lerpDouble(rMax, rMin, math.pow(f, 0.85).toDouble())!;
    final d = count == 1 ? totalLen : startClearance + span * f;
    circles.add((center: pointAtDist(d), radius: radius));
  }
  return circles;
}

Offset _shoutNativeTailTip(
  Rect rect,
  TailDirection tailDirection,
  double tailLength,
) {
  final shortest = math.max(1.0, rect.shortestSide);
  if (shortest < 10) return rect.bottomRight;
  final orbit = _ClosedOrbit.forRect(rect, pillAspectThreshold: 1.85);
  final spikeCount =
      (orbit.perimeter / math.max(12.0, shortest * .22)).round().clamp(18, 28);
  final maxDepth = math.min(
    shortest * .19,
    math.max(6.0, shortest * .16),
  );
  const tipDepthPattern = [0.02, 0.28, 0.14, 0.34, 0.06, 0.24, 0.18];
  final target = _tailCornerAnchor(rect, tailDirection);
  var bestIdx = 0;
  var bestDist = double.infinity;
  var bestFrac = 0.0;
  _OrbitSample? bestSample;
  for (var i = 0; i < spikeCount; i++) {
    final jitter = 0.09 * math.sin(i * 2.4 + 0.7);
    final tFrac = (i + jitter) / spikeCount;
    final sample = orbit.sampleAtFraction(tFrac);
    final tip =
        sample.point - sample.normal * (maxDepth * tipDepthPattern[i % 7]);
    final d = (tip - target).distanceSquared;
    if (d < bestDist) {
      bestDist = d;
      bestIdx = i;
      bestFrac = tFrac;
      bestSample = sample;
    }
  }
  final desiredHalfArc =
      (shortest * .082 / math.max(1.0, orbit.perimeter)).clamp(.020, .042);
  final leftVSamp = orbit.sampleAtFraction(bestFrac - desiredHalfArc);
  final rightVSamp = orbit.sampleAtFraction(bestFrac + desiredHalfArc);
  final v1 = leftVSamp.point - leftVSamp.normal * (maxDepth * .95);
  final v2 = rightVSamp.point - rightVSamp.normal * (maxDepth * .95);
  final baseMid = Offset.lerp(v1, v2, .5)!;
  final pointsDown = tailDirection == TailDirection.downLeft ||
      tailDirection == TailDirection.downRight;
  final pointsRight = tailDirection == TailDirection.upRight ||
      tailDirection == TailDirection.downRight;
  final reach =
      (shortest * .27).clamp(14.0, 38.0) * _normalizedTailLength(tailLength);
  final naturalDir = bestSample!.normal;
  final lean = Offset(
    naturalDir.dx * .55 + (pointsRight ? .45 : -.45),
    naturalDir.dy * .65 + (pointsDown ? .35 : -.35),
  );
  final tailDir = lean / math.max(.001, lean.distance);
  // Reference bestIdx to keep analyzer clean.
  assert(bestIdx >= 0);
  return baseMid + tailDir * (maxDepth + reach);
}

// ---------------------------------------------------------------------------
// 2. Classic Shonen Shout Burst (taut angular spikes + sleek blade pointer)
// ---------------------------------------------------------------------------

Path _shoutBurstPath(
  Rect rect, {
  TailDirection? tailDirection,
  Offset? tailAnchor,
  double tailLength = TextStyleLimits.defaultTailLength,
}) {
  if (rect.isEmpty) return Path();
  final shortest = rect.shortestSide;
  if (shortest < 10) return Path()..addOval(rect);

  final orbit = _ClosedOrbit.forRect(rect, pillAspectThreshold: 1.85);
  // Crisp, energetic spike density (18–28 spikes) gives taut manga explosion
  // energy without looking like a sparse bat-wing umbrella.
  final spikeCount =
      (orbit.perimeter / math.max(12.0, shortest * .22)).round().clamp(18, 28);

  final maxDepth = math.min(
    shortest * .19,
    math.max(6.0, shortest * .16),
  );

  // Irregular 7-beat manga rhythm avoids robotic even/odd alternating symmetry.
  const tipDepthPattern = [0.02, 0.28, 0.14, 0.34, 0.06, 0.24, 0.18];
  const valleyVarPattern = [0.92, 0.98, 0.88, 0.96, 0.90, 1.00, 0.93];

  final tipFracs = List<double>.filled(spikeCount, 0);
  final valleyFracs = List<double>.filled(spikeCount, 0);
  final tips = <Offset>[];
  final valleys = <Offset>[];
  final tipSamples = <_OrbitSample>[];

  for (var i = 0; i < spikeCount; i++) {
    final jitter = 0.09 * math.sin(i * 2.4 + 0.7);
    final tFrac = (i + jitter) / spikeCount;
    final vFrac = (i + 0.5 + jitter * .35) / spikeCount;
    tipFracs[i] = tFrac;
    valleyFracs[i] = vFrac;

    final tipSample = orbit.sampleAtFraction(tFrac);
    final valleySample = orbit.sampleAtFraction(vFrac);
    tipSamples.add(tipSample);

    var tipInset = maxDepth * tipDepthPattern[i % tipDepthPattern.length];
    final valleyInset = maxDepth * valleyVarPattern[i % valleyVarPattern.length];
    if (tailAnchor != null) {
      final prox = _tailAnchorProximity(
        rect,
        tipSample.point,
        null,
        customAnchor: tailAnchor,
        halfWindow: 0.24,
      );
      if (prox > 0) {
        tipInset = ui.lerpDouble(tipInset, valleyInset * 0.92, prox)!;
      }
    }

    tips.add(tipSample.point - tipSample.normal * tipInset);
    valleys.add(valleySample.point - valleySample.normal * valleyInset);
  }

  var tailSpikeIdx = -1;
  if (tailDirection != null) {
    final target = _tailCornerAnchor(rect, tailDirection);
    var bestDist = double.infinity;
    for (var i = 0; i < spikeCount; i++) {
      final d = (tips[i] - target).distanceSquared;
      if (d < bestDist) {
        bestDist = d;
        tailSpikeIdx = i;
      }
    }

    // Tighten the two valleys immediately flanking the pointer spike so the
    // tail neck is sleek and blade-like rather than a wide saggy pouch!
    final prevVIdx = (tailSpikeIdx - 1 + spikeCount) % spikeCount;
    final nextVIdx = tailSpikeIdx;
    final desiredHalfArc =
        (shortest * .082 / math.max(1.0, orbit.perimeter)).clamp(.020, .042);
    final centerFrac = tipFracs[tailSpikeIdx];
    final leftVSamp = orbit.sampleAtFraction(centerFrac - desiredHalfArc);
    final rightVSamp = orbit.sampleAtFraction(centerFrac + desiredHalfArc);
    valleys[prevVIdx] = leftVSamp.point - leftVSamp.normal * (maxDepth * .95);
    valleys[nextVIdx] = rightVSamp.point - rightVSamp.normal * (maxDepth * .95);

    // Project the blade tail cleanly outward along the corner normal with a
    // subtle speakerward lean — straight, razor-sharp, and never bulging out.
    final pointsDown = tailDirection == TailDirection.downLeft ||
        tailDirection == TailDirection.downRight;
    final pointsRight = tailDirection == TailDirection.upRight ||
        tailDirection == TailDirection.downRight;
    final reach =
        (shortest * .27).clamp(14.0, 38.0) * _normalizedTailLength(tailLength);
    final baseMid = Offset.lerp(valleys[prevVIdx], valleys[nextVIdx], .5)!;
    final naturalDir = tipSamples[tailSpikeIdx].normal;
    final lean = Offset(
      naturalDir.dx * .55 + (pointsRight ? .45 : -.45),
      naturalDir.dy * .65 + (pointsDown ? .35 : -.35),
    );
    final leanLen = math.max(.001, lean.distance);
    final tailDir = lean / leanLen;
    tips[tailSpikeIdx] = baseMid + tailDir * (maxDepth + reach);
  }

  // Draw crisp, taut comic burst edges: tip -> sharp valley -> next tip, with
  // only a subtle inward tension bow (NOT deep rounded bat-wing scallops!).
  final path = Path()..moveTo(tips.first.dx, tips.first.dy);
  for (var i = 0; i < spikeCount; i++) {
    final nextIdx = (i + 1) % spikeCount;
    final p0 = tips[i];
    final v = valleys[i];
    final p1 = tips[nextIdx];

    if (i == tailSpikeIdx || nextIdx == tailSpikeIdx) {
      // Razor-straight blade edges on the pointer tail (zero outward belly).
      path
        ..lineTo(v.dx, v.dy)
        ..lineTo(p1.dx, p1.dy);
    } else {
      // Very subtle 10% inward bow on each half-blade keeps spikes razor sharp
      // and dynamic like hand-inked shonen manga.
      final mid1 = Offset.lerp(p0, v, .5)!;
      final toCenter1 = rect.center - mid1;
      final d1 = math.max(1.0, toCenter1.distance);
      final c1 = mid1 + toCenter1 / d1 * math.min(maxDepth * .08, (v - p0).distance * .06);

      final mid2 = Offset.lerp(v, p1, .5)!;
      final toCenter2 = rect.center - mid2;
      final d2 = math.max(1.0, toCenter2.distance);
      final c2 = mid2 + toCenter2 / d2 * math.min(maxDepth * .08, (p1 - v).distance * .06);

      path
        ..quadraticBezierTo(c1.dx, c1.dy, v.dx, v.dy)
        ..quadraticBezierTo(c2.dx, c2.dy, p1.dx, p1.dy);
    }
  }
  return path..close();
}

// ---------------------------------------------------------------------------
// 3. Organic Melting-Wave Tremble, Dark Gloom, Electric Comms, Dense Uni-Flash
// ---------------------------------------------------------------------------

/// Authentic manga "melting / shivering" broad-wave outline (12–18 fluid,
/// slightly uneven waves rather than busy cookie-cutter serrated teeth).
Path _wavyBodyPath(
  Rect rect, {
  TailDirection? tailDirection,
  Offset? tailAnchor,
}) {
  if (rect.isEmpty) return Path();
  final shortest = rect.shortestSide;
  if (shortest < 10) return Path()..addOval(rect);

  final amp = math.min(shortest * .085, math.max(2.5, shortest * .050));
  final baseRect = rect.deflate(amp);
  if (baseRect.width <= 3 || baseRect.height <= 3) {
    return Path()..addOval(rect);
  }
  final orbit = _ClosedOrbit.forRect(baseRect, pillAspectThreshold: 1.85);
  // Broad, fluid manga wave count (12–22 waves) reads immediately as a shaky,
  // tearful, or chilled voice without looking prickly or noisy.
  final rawWaves = (orbit.perimeter / math.max(18.0, shortest * .32)).round();
  final waveCount = (rawWaves.clamp(12, 24) ~/ 2) * 2;
  final sampleCount = (waveCount * 6).clamp(72, 168);

  final pts = <Offset>[];
  for (var i = 0; i < sampleCount; i++) {
    final f = i / sampleCount;
    final theta = f * math.pi * 2;
    final sample = orbit.sampleAtFraction(f);
    final tailDamp = 1.0 -
        _tailAnchorProximity(
              rect,
              sample.point,
              tailDirection,
              customAnchor: tailAnchor,
            ) *
            .88;
    final wobble = 0.72 * math.sin(theta * waveCount + 0.3) +
        0.28 * math.sin(theta * (waveCount ~/ 2 + 1) - 0.8);
    pts.add(sample.point + sample.normal * (amp * wobble * tailDamp));
  }
  return _smoothClosedPath(pts);
}

/// Slightly rough, ominous hand-inked organic silhouette for the dark-fill
/// negative/menace bubble.
Path _gloomBodyPath(
  Rect rect, {
  TailDirection? tailDirection,
  Offset? tailAnchor,
}) {
  if (rect.isEmpty) return Path();
  final shortest = rect.shortestSide;
  if (shortest < 10) return Path()..addOval(rect);

  final amp = math.min(shortest * .055, math.max(1.6, shortest * .032));
  final baseRect = rect.deflate(amp * 1.2);
  if (baseRect.width <= 3 || baseRect.height <= 3) {
    return Path()..addOval(rect);
  }
  final orbit = _ClosedOrbit.forRect(baseRect, pillAspectThreshold: 1.85);
  const sampleCount = 96;
  final pts = <Offset>[];
  for (var i = 0; i < sampleCount; i++) {
    final f = i / sampleCount;
    final theta = f * math.pi * 2;
    final sample = orbit.sampleAtFraction(f);
    final tailDamp = 1.0 -
        _tailAnchorProximity(
              rect,
              sample.point,
              tailDirection,
              customAnchor: tailAnchor,
            ) *
            .80;
    // Heavy irregular menacing contour with subtle jagged tension.
    final disp = amp *
        tailDamp *
        (0.55 * math.sin(theta * 7 + 0.4) +
            0.30 * math.cos(theta * 15 - 0.9) +
            0.22 * math.sin(theta * 25 + 1.8));
    pts.add(sample.point + sample.normal * disp);
  }
  return _smoothClosedPath(pts);
}

Path _electricBodyPath(Rect rect) {
  if (rect.isEmpty) return Path();
  final shortest = rect.shortestSide;
  final chamfer = math.min(
    shortest * .32,
    math.max(3.0, shortest * .155),
  );
  return Path()
    ..moveTo(rect.left + chamfer, rect.top)
    ..lineTo(rect.right - chamfer, rect.top)
    ..lineTo(rect.right, rect.top + chamfer)
    ..lineTo(rect.right, rect.bottom - chamfer)
    ..lineTo(rect.right - chamfer, rect.bottom)
    ..lineTo(rect.left + chamfer, rect.bottom)
    ..lineTo(rect.left, rect.bottom - chamfer)
    ..lineTo(rect.left, rect.top + chamfer)
    ..close();
}

Path _smoothClosedPath(List<Offset> pts) {
  if (pts.length < 3) return Path();
  final firstMid = Offset.lerp(pts.last, pts.first, .5)!;
  final path = Path()..moveTo(firstMid.dx, firstMid.dy);
  for (var i = 0; i < pts.length; i++) {
    final curr = pts[i];
    final next = pts[(i + 1) % pts.length];
    final mid = Offset.lerp(curr, next, .5)!;
    path.quadraticBezierTo(curr.dx, curr.dy, mid.dx, mid.dy);
  }
  return path..close();
}

/// High-density authentic Japanese manga Uni-Flash ("sea urchin") centripetal
/// needle ring: 110–190 ultra-fine tapered needles tightly framing a clean
/// white oval center.
Path _flashNeedlesPath(
  Rect rect,
  double strokeWidth, {
  bool isThumbnail = false,
  Offset? tailAnchor,
}) {
  if (rect.isEmpty || strokeWidth <= 0) return Path();
  final shortest = rect.shortestSide;
  if (shortest < 10) return Path();

  final outerOrbit = _ClosedOrbit.forRect(rect, pillAspectThreshold: 1.85);
  final rayCount = isThumbnail
      ? 48
      : (outerOrbit.perimeter / math.max(3.2, shortest * .034))
          .round()
          .clamp(108, 196);

  final maxNeedleDepth = math.min(
    shortest * .215,
    math.max(6.5, shortest * .195),
  );
  // Ultra-fine razor ink needles (much crisper than sparse thick black bars).
  final baseHalfWidth = isThumbnail
      ? (strokeWidth * .40).clamp(0.7, 3.0)
      : (strokeWidth * .28).clamp(0.45, 2.4);
  final tailClearRadius =
      tailAnchor != null ? math.max(10.0, shortest * .14) : 0.0;

  final path = Path();
  for (var i = 0; i < rayCount; i++) {
    final jitter = 0.28 * math.sin(i * 3.17 + 0.5);
    final f = (i + jitter) / rayCount;
    final sample = outerOrbit.sampleAtFraction(f);
    if (tailAnchor != null &&
        (sample.point - tailAnchor).distance < tailClearRadius) {
      continue;
    }
    final toCenter = rect.center - sample.point;
    final dist = math.max(1.0, toCenter.distance);
    final radial = toCenter / dist;
    final rawDir = Offset(
      -sample.normal.dx * .76 + radial.dx * .24,
      -sample.normal.dy * .76 + radial.dy * .24,
    );
    final dirLen = math.max(.001, rawDir.distance);
    final dir = rawDir / dirLen;
    final perp = Offset(-dir.dy, dir.dx);

    final mod = i % 4;
    final harmonic = 0.5 + 0.5 * math.sin(i * 2.39996 + 0.7);
    final outerInset = maxNeedleDepth * (0.02 + 0.14 * (1.0 - harmonic));
    final needleLen = maxNeedleDepth *
        switch (mod) {
          0 => 0.90 + 0.12 * harmonic, // Deep crisp primary needles
          1 => 0.68 + 0.16 * harmonic, // Mid needles
          2 => 0.50 + 0.16 * harmonic, // Dense filler needles
          _ => 0.78 + 0.14 * harmonic, // Secondary long needles
        };

    final outerPt = sample.point + dir * outerInset;
    final innerPt = outerPt + dir * needleLen;
    final shoulder = Offset.lerp(outerPt, innerPt, .18)!;
    final halfW = baseHalfWidth * (mod == 0 ? 1.2 : mod == 2 ? 0.72 : 0.92);
    path
      ..moveTo(outerPt.dx, outerPt.dy)
      ..lineTo(shoulder.dx + perp.dx * halfW, shoulder.dy + perp.dy * halfW)
      ..lineTo(innerPt.dx, innerPt.dy)
      ..lineTo(shoulder.dx - perp.dx * halfW, shoulder.dy - perp.dy * halfW)
      ..close();
  }
  return path;
}

typedef _BodyShapeCacheKey = (
  BubbleShape,
  double,
  double,
  int,
  int,
  int,
  int,
);
const int _maxBodyShapeCacheEntries = 192;
final LinkedHashMap<_BodyShapeCacheKey, Path> _bodyShapeCache =
    LinkedHashMap<_BodyShapeCacheKey, Path>();

Path _bubbleShapePath(
  Rect rect,
  BubbleShape shape, {
  TailDirection? tailDirection,
  Offset? tailAnchor,
  double tailLength = TextStyleLimits.defaultTailLength,
}) {
  final cacheable = rect.left == 0.0 &&
      rect.top == 0.0 &&
      (shape == BubbleShape.thought ||
          shape == BubbleShape.shout ||
          shape == BubbleShape.wavy ||
          shape == BubbleShape.gloom ||
          shape == BubbleShape.electric);
  if (cacheable) {
    final anchorSensitive = shape == BubbleShape.wavy ||
        shape == BubbleShape.gloom ||
        shape == BubbleShape.shout;
    final dirSensitive = anchorSensitive;
    final lenSensitive = shape == BubbleShape.shout && tailDirection != null;
    final bodyKey = (
      shape,
      rect.width,
      rect.height,
      dirSensitive ? (tailDirection?.index ?? -1) : -1,
      anchorSensitive && tailAnchor != null ? (tailAnchor.dx * 10).round() : _nullBucket,
      anchorSensitive && tailAnchor != null ? (tailAnchor.dy * 10).round() : _nullBucket,
      lenSensitive ? (tailLength * 100).round() : 100,
    );
    final hit = _bodyShapeCache.remove(bodyKey);
    if (hit != null) {
      _bodyShapeCache[bodyKey] = hit;
      return hit;
    }
    final built = _buildBubbleShapePathUncached(
      rect,
      shape,
      tailDirection: tailDirection,
      tailAnchor: tailAnchor,
      tailLength: tailLength,
    );
    _bodyShapeCache[bodyKey] = built;
    while (_bodyShapeCache.length > _maxBodyShapeCacheEntries) {
      _bodyShapeCache.remove(_bodyShapeCache.keys.first);
    }
    return built;
  }
  return _buildBubbleShapePathUncached(
    rect,
    shape,
    tailDirection: tailDirection,
    tailAnchor: tailAnchor,
    tailLength: tailLength,
  );
}

Path _buildBubbleShapePathUncached(
  Rect rect,
  BubbleShape shape, {
  TailDirection? tailDirection,
  Offset? tailAnchor,
  double tailLength = TextStyleLimits.defaultTailLength,
}) {
  switch (shape) {
    case BubbleShape.ellipse:
    case BubbleShape.whisper:
    case BubbleShape.flash:
    case BubbleShape.softGlow:
      return Path()..addOval(rect);
    case BubbleShape.rounded:
    case BubbleShape.plainText:
    case BubbleShape.custom:
      return Path()..addRect(rect);
    case BubbleShape.shout:
      return _shoutBurstPath(
        rect,
        tailDirection: tailDirection,
        tailAnchor: tailAnchor,
        tailLength: tailLength,
      );
    case BubbleShape.thought:
      return _thoughtCloudPath(rect);
    case BubbleShape.wavy:
      return _wavyBodyPath(
        rect,
        tailDirection: tailDirection,
        tailAnchor: tailAnchor,
      );
    case BubbleShape.gloom:
      return _gloomBodyPath(
        rect,
        tailDirection: tailDirection,
        tailAnchor: tailAnchor,
      );
    case BubbleShape.electric:
      return _electricBodyPath(rect);
  }
}

Path _safeUnion(Path body, Path tail) {
  try {
    final combined = Path.combine(PathOperation.union, body, tail);
    if (!combined.getBounds().isEmpty) return combined;
  } catch (_) {
    // Graceful fallback for degenerate ultra-thin rectangles.
  }
  return Path()
    ..addPath(body, Offset.zero)
    ..addPath(tail, Offset.zero);
}

// ---------------------------------------------------------------------------
// Local-origin LRU geometry cache (eliminates per-frame Path.combine, trig,
// dash metric probing, and needle generation during drag / hover / repaint)
// ---------------------------------------------------------------------------

typedef _BubbleGeometryKey = (
  BubbleShape,
  TailDirection,
  TailStyle,
  String,
  int,
  int,
  int,
  int,
  int,
  int,
  int,
  bool,
  double,
  double,
  double,
  bool,
);

class _CachedBubbleGeometry {
  const _CachedBubbleGeometry({
    required this.outlinePath,
    required this.hitBounds,
    required this.effectiveTail,
    this.tailControl,
    this.detachedTailPath,
    this.detachedTailDashPath,
    this.softGlowPath,
    this.flashBodyClipPath,
    this.whisperDashPath,
    this.flashNeedlesPath,
    this.thoughtCircles = const [],
  });

  final Path outlinePath;
  final Rect hitBounds;
  final TailStyle effectiveTail;
  final BubbleTailControlGeometry? tailControl;
  final Path? detachedTailPath;
  final Path? detachedTailDashPath;
  final Path? softGlowPath;
  final Path? flashBodyClipPath;
  final Path? whisperDashPath;
  final Path? flashNeedlesPath;
  final List<({Offset center, double radius})> thoughtCircles;
}

const int _maxGeometryCacheEntries = 256;
final LinkedHashMap<_BubbleGeometryKey, _CachedBubbleGeometry>
    _bubbleGeometryCache =
    LinkedHashMap<_BubbleGeometryKey, _CachedBubbleGeometry>();

@visibleForTesting
int get debugBubbleGeometryCacheLength => _bubbleGeometryCache.length;

@visibleForTesting
void debugClearBubbleGeometryCache() {
  _bubbleGeometryCache.clear();
  _tailControlCache.clear();
  _bodyShapeCache.clear();
}

const int _nullBucket = -999999;

_CachedBubbleGeometry _cachedBubbleGeometry({
  required double width,
  required double height,
  required BubbleShape shape,
  required TailDirection tailDirection,
  required TailStyle effectiveTail,
  String? customTailStyleId,
  required double tailLength,
  double? tailTipOffsetX,
  double? tailTipOffsetY,
  double? tailBaseAngle,
  double tailBend = TextStyleLimits.defaultTailBend,
  double tailWidth = TextStyleLimits.defaultTailWidth,
  required double strokeWidth,
  required bool isThumbnail,
}) {
  final hasTail = effectiveTail != TailStyle.none;
  final isCustomTail = effectiveTail == TailStyle.custom;
  final tailKeyId = isCustomTail ? (customTailStyleId ?? '') : '';
  final tailRev = isCustomTail ? CustomTailLibrary.instance.activeRevision : 0;
  final normalizedTail = hasTail ? tailDirection : TailDirection.downRight;
  final normalizedLength = hasTail
      ? _normalizedTailLength(tailLength)
      : TextStyleLimits.defaultTailLength;
  final lengthBucket = (normalizedLength * 1000).round();
  final hasCustomTip = hasTail &&
      tailTipOffsetX != null &&
      tailTipOffsetY != null &&
      tailTipOffsetX.isFinite &&
      tailTipOffsetY.isFinite;
  final tipXBucket =
      hasCustomTip ? (tailTipOffsetX * 10000).round() : _nullBucket;
  final tipYBucket =
      hasCustomTip ? (tailTipOffsetY * 10000).round() : _nullBucket;
  final angleBucket = hasTail && tailBaseAngle != null && tailBaseAngle.isFinite
      ? (tailBaseAngle * 10000).round()
      : _nullBucket;
  final normBend = hasTail ? _normalizedTailBend(tailBend) : 0.0;
  final normWidth = hasTail ? _normalizedTailWidth(tailWidth) : 1.0;
  final bendBucket = (normBend * 10000).round();
  final widthBucket = (normWidth * 10000).round();
  final usesCustomGeometryFlag = hasTail &&
      (hasCustomTip ||
          (tailBaseAngle != null && tailBaseAngle.isFinite) ||
          normBend.abs() > 0.001 ||
          (normWidth - TextStyleLimits.defaultTailWidth).abs() > 0.001);
  final customTail = isCustomTail
      ? CustomTailLibrary.instance.styleFor(customTailStyleId)
      : null;
  final isDashedCustomTail = customTail != null &&
      customTail.kind == CustomTailKind.vector &&
      customTail.recipe.strokeStyle == CustomTailStrokeStyle.dashed;
  final isBeadChainCustomTail = customTail != null &&
      customTail.kind == CustomTailKind.vector &&
      customTail.recipe.mode == CustomTailMode.beadChain;
  final strokeSensitive =
      shape == BubbleShape.whisper ||
      shape == BubbleShape.flash ||
      isDashedCustomTail ||
      isBeadChainCustomTail;
  final normalizedStroke = strokeSensitive ? strokeWidth : 0.0;
  final normalizedThumb = strokeSensitive ? isThumbnail : false;
  final key = (
    shape,
    normalizedTail,
    effectiveTail,
    tailKeyId,
    tailRev,
    lengthBucket,
    tipXBucket,
    tipYBucket,
    angleBucket,
    bendBucket,
    widthBucket,
    usesCustomGeometryFlag,
    width,
    height,
    normalizedStroke,
    normalizedThumb,
  );
  final existing = _bubbleGeometryCache.remove(key);
  if (existing != null) {
    _bubbleGeometryCache[key] = existing;
    return existing;
  }

  final localRect = Rect.fromLTWH(0, 0, width, height);
  final localBubble = BubblePlacement(
    caption: const CaptionLine(speaker: '', text: ''),
    x: 0,
    y: 0,
    width: width,
    height: height,
    shape: shape,
    tailDirection: normalizedTail,
    tailStyle: effectiveTail,
    customTailStyleId: isCustomTail ? customTailStyleId : null,
    tailLength: normalizedLength,
    tailTipOffsetX: hasCustomTip ? tailTipOffsetX : null,
    tailTipOffsetY: hasCustomTip ? tailTipOffsetY : null,
    tailBaseAngle: hasTail ? tailBaseAngle : null,
    tailBend: hasTail ? _normalizedTailBend(tailBend) : 0.0,
    tailWidth: hasTail ? _normalizedTailWidth(tailWidth) : 1.0,
    strokeWidth: strokeWidth,
  );

  final usesCustomGeometry = localBubble.hasCustomTailGeometry;
  final ctrl = hasTail
      ? bubbleTailControlGeometry(
          localRect,
          localBubble,
          resolvedTail: effectiveTail,
        )
      : null;

  final outlinePath = _buildBubbleOutlinePath(
    localRect,
    localBubble,
    resolvedTail: effectiveTail,
    controlGeometry: ctrl,
    customTail: customTail,
  );
  var hitBounds = outlinePath.getBounds();
  Path? detachedTailPath;
  Path? detachedTailDashPath;
  List<({Offset center, double radius})> thoughtCircles = const [];
  Path? whisperDashPath;
  Path? flashNeedlesPath;

  if (effectiveTail == TailStyle.custom && ctrl != null) {
    if (customTail == null) {
      if (!_usesUnionTailPath(
        shape,
        TailStyle.curved,
        usesCustomGeometry: usesCustomGeometry,
      )) {
        detachedTailPath = _freeformTailPath(
          localRect,
          ctrl,
          TailStyle.curved,
          tailBend: localBubble.tailBend,
        );
        hitBounds = hitBounds.expandToInclude(detachedTailPath.getBounds());
      }
    } else if (customTail.kind == CustomTailKind.image) {
      final pad = math.max(24.0, ctrl.halfBaseWidth * 2.2);
      hitBounds = hitBounds.expandToInclude(
        Rect.fromPoints(ctrl.baseEdgePoint, ctrl.tip).inflate(pad),
      );
    } else if (customTail.recipe.mode == CustomTailMode.beadChain) {
      thoughtCircles = _customBeadChainCircles(
        localRect,
        ctrl,
        customTail.recipe,
        hostPath: outlinePath,
        tailWidth: localBubble.tailWidth,
        strokeWidth: strokeWidth,
      );
      for (final c in thoughtCircles) {
        hitBounds = hitBounds.expandToInclude(
          Rect.fromCircle(center: c.center, radius: c.radius * 1.25),
        );
      }
    } else if (!_usesUnionTailPath(
      shape,
      effectiveTail,
      usesCustomGeometry: usesCustomGeometry,
      customTail: customTail,
    )) {
      detachedTailPath = _customVectorTailPath(ctrl, customTail.recipe);
      hitBounds = hitBounds.expandToInclude(detachedTailPath.getBounds());
    }
  } else if (effectiveTail != TailStyle.none &&
      effectiveTail != TailStyle.thought &&
      !_usesUnionTailPath(
        shape,
        effectiveTail,
        usesCustomGeometry: usesCustomGeometry,
      ) &&
      !(shape == BubbleShape.shout &&
          effectiveTail == TailStyle.sharp &&
          !usesCustomGeometry)) {
    detachedTailPath = usesCustomGeometry && ctrl != null
        ? _freeformTailPath(
            localRect,
            ctrl,
            effectiveTail,
            tailBend: localBubble.tailBend,
          )
        : _tailPathForStyle(
            localRect,
            normalizedTail,
            effectiveTail,
            normalizedLength,
            hostShape: shape,
          );
    hitBounds = hitBounds.expandToInclude(detachedTailPath.getBounds());
  }

  if (effectiveTail == TailStyle.thought) {
    if (usesCustomGeometry && ctrl != null) {
      thoughtCircles = _thoughtTailCirclesFreeform(
        localRect,
        ctrl,
        cloudPath: outlinePath,
        tailWidth: localBubble.tailWidth,
      );
    } else {
      final tail = bubbleTailGeometry(localRect, localBubble);
      thoughtCircles = _thoughtTailCircles(
        localRect,
        tail,
        cloudPath: outlinePath,
        tailLength: normalizedLength,
      );
    }
    for (final c in thoughtCircles) {
      hitBounds = hitBounds.expandToInclude(
        Rect.fromCircle(center: c.center, radius: c.radius),
      );
    }
  }
  if (shape == BubbleShape.whisper && strokeWidth > 0) {
    final shortest = math.max(1.0, localRect.shortestSide);
    final fineWidth = math.max(
      0.9,
      strokeWidth * (isThumbnail ? .85 : .74),
    );
    // Keep dash and gap well above round-cap extension (`fineWidth`) so thick
    // 16–20px strokes never fuse dashed segments into a solid line.
    final targetDash = math.max(
      fineWidth * 1.95,
      (fineWidth * 2.8 + shortest * .025).clamp(5.0, 32.0),
    );
    final targetGap = math.max(
      fineWidth * 1.75,
      (fineWidth * 2.4 + shortest * .022).clamp(4.5, 28.0),
    );
    final anchor = hasTail && effectiveTail != TailStyle.thought
        ? (ctrl?.tip ?? bubbleTailGeometry(localRect, localBubble).tip)
        : null;
    whisperDashPath = _buildAlignedDashedPath(
      outlinePath,
      targetDash: targetDash,
      targetGap: targetGap,
      anchorPoint: anchor,
    );
  } else if (shape == BubbleShape.flash && strokeWidth > 0) {
    Offset? tailAnchor;
    if (hasTail &&
        effectiveTail != TailStyle.thought &&
        effectiveTail != TailStyle.none) {
      if (ctrl != null) {
        tailAnchor = ctrl.baseEdgePoint;
      } else if (detachedTailPath != null) {
        final tb = detachedTailPath.getBounds();
        final pointsDown = normalizedTail == TailDirection.downLeft ||
            normalizedTail == TailDirection.downRight;
        tailAnchor = Offset(
          tb.center.dx.clamp(localRect.left, localRect.right),
          pointsDown ? localRect.bottom : localRect.top,
        );
      } else {
        tailAnchor = Offset.lerp(
          bubbleTailGeometry(localRect, localBubble).start,
          bubbleTailGeometry(localRect, localBubble).end,
          0.5,
        );
      }
    }
    flashNeedlesPath = _flashNeedlesPath(
      localRect,
      strokeWidth,
      isThumbnail: isThumbnail,
      tailAnchor: tailAnchor,
    );
  }

  Path? softGlowPath;
  if (shape == BubbleShape.softGlow &&
      detachedTailPath != null &&
      !(effectiveTail == TailStyle.custom && customTail != null)) {
    final shortest = math.max(1.0, localRect.shortestSide);
    final sigma = (shortest * .115).clamp(3.0, 24.0);
    final outerRect = localRect.deflate(math.min(shortest * .10, sigma * .32));
    softGlowPath = _safeUnion(Path()..addOval(outerRect), detachedTailPath);
  }

  Path? flashBodyClipPath;
  if (shape == BubbleShape.flash &&
      detachedTailPath != null &&
      !(effectiveTail == TailStyle.custom && customTail != null)) {
    final shortest = math.max(1.0, localRect.shortestSide);
    final clipRect = localRect.deflate(shortest * .08);
    if (clipRect.width > 2 && clipRect.height > 2) {
      final aspect = math.max(
        clipRect.width / clipRect.height,
        clipRect.height / clipRect.width,
      );
      if (aspect >= 1.85) {
        final r = clipRect.shortestSide * 0.5;
        flashBodyClipPath = Path()
          ..addRRect(RRect.fromRectAndRadius(clipRect, Radius.circular(r)));
      } else {
        flashBodyClipPath = Path()..addOval(clipRect);
      }
    }
  }

  if (detachedTailPath != null &&
      isDashedCustomTail &&
      strokeWidth > 0 &&
      ctrl != null) {
    detachedTailDashPath = _buildAlignedDashedPath(
      detachedTailPath,
      targetDash: math.max(4.0, strokeWidth * 2.6),
      targetGap: math.max(3.5, strokeWidth * 2.0),
      anchorPoint: ctrl.tip,
    );
  }

  final entry = _CachedBubbleGeometry(
    outlinePath: outlinePath,
    hitBounds: hitBounds,
    effectiveTail: effectiveTail,
    tailControl: ctrl,
    detachedTailPath: detachedTailPath,
    detachedTailDashPath: detachedTailDashPath,
    softGlowPath: softGlowPath,
    flashBodyClipPath: flashBodyClipPath,
    whisperDashPath: whisperDashPath,
    flashNeedlesPath: flashNeedlesPath,
    thoughtCircles: thoughtCircles,
  );
  _bubbleGeometryCache[key] = entry;
  while (_bubbleGeometryCache.length > _maxGeometryCacheEntries) {
    _bubbleGeometryCache.remove(_bubbleGeometryCache.keys.first);
  }
  return entry;
}

Path _buildBubbleOutlinePath(
  Rect rect,
  BubblePlacement bubble, {
  TailStyle? resolvedTail,
  BubbleTailControlGeometry? controlGeometry,
  CustomTailStyle? customTail,
}) {
  if (bubble.shape == BubbleShape.plainText) return Path();
  final customStyle = bubble.shape == BubbleShape.custom
      ? CustomBubbleLibrary.instance.styleFor(bubble.customBubbleStyleId)
      : null;
  final effectiveTail = resolvedTail ??
      effectiveTailStyle(
        bubble.shape,
        bubble.tailStyle,
        customStyle: customStyle,
      );
  final resolvedCustomTail = customTail ??
      (effectiveTail == TailStyle.custom
          ? CustomTailLibrary.instance.styleFor(bubble.customTailStyleId)
          : null);
  final lengthScale = _normalizedTailLength(bubble.tailLength);
  final usesCustomGeometry = bubble.hasCustomTailGeometry;
  final ctrl = effectiveTail != TailStyle.none
      ? (controlGeometry ??
          bubbleTailControlGeometry(
            rect,
            bubble,
            resolvedTail: effectiveTail,
          ))
      : null;
  final usesUnion = _usesUnionTailPath(
    bubble.shape,
    effectiveTail,
    usesCustomGeometry: usesCustomGeometry,
    customTail: resolvedCustomTail,
  );

  Path buildTail() {
    if (effectiveTail == TailStyle.custom && ctrl != null) {
      if (resolvedCustomTail != null &&
          resolvedCustomTail.kind == CustomTailKind.vector &&
          resolvedCustomTail.recipe.mode == CustomTailMode.vectorOutline) {
        return _customVectorTailPath(ctrl, resolvedCustomTail.recipe);
      }
      return _freeformTailPath(
        rect,
        ctrl,
        TailStyle.curved,
        tailBend: bubble.tailBend,
      );
    }
    // Use freeform spine builder whenever user customized tip/base/bend/width,
    // OR when attaching an electric tail onto an organic silhouette, OR when
    // thought/shout uses non-native curved/wavy/sharp tails (ensuring deep root
    // recess into cloud scallops & starburst valleys with zero floating gaps).
    final needsFreeform = usesCustomGeometry ||
        (effectiveTail == TailStyle.electric &&
            bubble.shape != BubbleShape.electric) ||
        bubble.shape == BubbleShape.thought ||
        (bubble.shape == BubbleShape.shout &&
            effectiveTail != TailStyle.sharp);
    if (needsFreeform && ctrl != null) {
      return _freeformTailPath(
        rect,
        ctrl,
        effectiveTail,
        tailBend: bubble.tailBend,
      );
    }
    return _tailPathForStyle(
      rect,
      bubble.tailDirection,
      effectiveTail,
      lengthScale,
      hostShape: bubble.shape,
    );
  }

  if (bubble.shape == BubbleShape.shout) {
    final nativeShoutTail =
        effectiveTail == TailStyle.sharp && !usesCustomGeometry;
    final tailExtendsOut = ctrl != null &&
        ((ctrl.tip - ctrl.baseEdgePoint).dx * ctrl.outwardNormal.dx +
                (ctrl.tip - ctrl.baseEdgePoint).dy * ctrl.outwardNormal.dy) >
            4.0;
    final burst = _bubbleShapePath(
      rect,
      BubbleShape.shout,
      tailDirection: nativeShoutTail ? bubble.tailDirection : null,
      tailAnchor: usesUnion && tailExtendsOut ? ctrl.baseEdgePoint : null,
      tailLength: lengthScale,
    );
    if (usesUnion) {
      return _safeUnion(burst, buildTail());
    }
    return burst;
  }

  final body = _bubbleShapePath(
    rect,
    bubble.shape,
    tailDirection: usesUnion && !usesCustomGeometry && effectiveTail != TailStyle.custom
        ? bubble.tailDirection
        : null,
    tailAnchor: usesUnion && (usesCustomGeometry || effectiveTail == TailStyle.custom)
        ? ctrl?.baseEdgePoint
        : null,
    tailLength: lengthScale,
  );
  if (!usesUnion) {
    return body;
  }
  return _safeUnion(body, buildTail());
}

Path bubbleOutlinePath(Rect rect, BubblePlacement bubble) {
  if (bubble.shape == BubbleShape.plainText) return Path();
  final customStyle = bubble.shape == BubbleShape.custom
      ? CustomBubbleLibrary.instance.styleFor(bubble.customBubbleStyleId)
      : null;
  final effectiveTail = effectiveTailStyle(
    bubble.shape,
    bubble.tailStyle,
    customStyle: customStyle,
  );
  final resolvedCustomTailId =
      effectiveCustomTailStyleId(bubble, customStyle: customStyle);
  final geom = _cachedBubbleGeometry(
    width: rect.width,
    height: rect.height,
    shape: bubble.shape,
    tailDirection: bubble.tailDirection,
    effectiveTail: effectiveTail,
    customTailStyleId: resolvedCustomTailId,
    tailLength: effectiveTailLengthFor(bubble, customStyle: customStyle),
    tailTipOffsetX: bubble.tailTipOffsetX,
    tailTipOffsetY: bubble.tailTipOffsetY,
    tailBaseAngle: bubble.tailBaseAngle,
    tailBend: effectiveTailBendFor(bubble, customStyle: customStyle),
    tailWidth: effectiveTailWidthFor(bubble, customStyle: customStyle),
    strokeWidth: 0,
    isThumbnail: false,
  );
  if (rect.left == 0 && rect.top == 0) {
    return geom.outlinePath;
  }
  return geom.outlinePath.shift(rect.topLeft);
}

bool bubbleContainsPoint(BubblePlacement bubble, Offset point) {
  final rect = Rect.fromLTWH(
    bubble.x,
    bubble.y,
    bubble.width,
    bubble.height,
  );
  if (bubble.shape == BubbleShape.plainText) return rect.contains(point);
  final customStyle = bubble.shape == BubbleShape.custom
      ? CustomBubbleLibrary.instance.styleFor(bubble.customBubbleStyleId)
      : null;
  final lengthBoost = math.max(
    1.0,
    _normalizedTailLength(
      effectiveTailLengthFor(bubble, customStyle: customStyle),
    ),
  );
  // Fast O(1) padded bounding-box reject before touching any path geometry.
  // Long custom/thought or freeform dragged tails can extend far past rect.
  var marginX = math.max(96.0, rect.shortestSide * 0.70) * lengthBoost;
  var marginY = marginX;
  if (bubble.hasCustomTailTip) {
    marginX = math.max(
      marginX,
      (bubble.tailTipOffsetX!.abs() + 0.8) * rect.width + 48.0,
    );
    marginY = math.max(
      marginY,
      (bubble.tailTipOffsetY!.abs() + 0.8) * rect.height + 48.0,
    );
  }
  if (point.dx < rect.left - marginX ||
      point.dx > rect.right + marginX ||
      point.dy < rect.top - marginY ||
      point.dy > rect.bottom + marginY) {
    return false;
  }
  final effectiveTail = effectiveTailStyle(
    bubble.shape,
    bubble.tailStyle,
    customStyle: customStyle,
  );
  final resolvedCustomTailId =
      effectiveCustomTailStyleId(bubble, customStyle: customStyle);
  final localPoint = point - rect.topLeft;
  final geom = _cachedBubbleGeometry(
    width: rect.width,
    height: rect.height,
    shape: bubble.shape,
    tailDirection: bubble.tailDirection,
    effectiveTail: effectiveTail,
    customTailStyleId: resolvedCustomTailId,
    tailLength: effectiveTailLengthFor(bubble, customStyle: customStyle),
    tailTipOffsetX: bubble.tailTipOffsetX,
    tailTipOffsetY: bubble.tailTipOffsetY,
    tailBaseAngle: bubble.tailBaseAngle,
    tailBend: effectiveTailBendFor(bubble, customStyle: customStyle),
    tailWidth: effectiveTailWidthFor(bubble, customStyle: customStyle),
    strokeWidth: 0,
    isThumbnail: false,
  );
  if (!geom.hitBounds.contains(localPoint)) return false;
  if (geom.outlinePath.contains(localPoint)) return true;
  if (geom.detachedTailPath?.contains(localPoint) == true) return true;
  if (effectiveTail == TailStyle.custom && geom.tailControl != null) {
    final ct = CustomTailLibrary.instance.styleFor(resolvedCustomTailId);
    if (ct != null && ct.kind == CustomTailKind.image) {
      // Capsule hit-test along the anchored PNG tail spine.
      final a = geom.tailControl!.baseEdgePoint;
      final b = geom.tailControl!.tip;
      final ab = b - a;
      final lenSq = math.max(1.0, ab.dx * ab.dx + ab.dy * ab.dy);
      final t =
          (((localPoint - a).dx * ab.dx + (localPoint - a).dy * ab.dy) / lenSq)
              .clamp(0.0, 1.0);
      final proj = a + ab * t;
      if ((localPoint - proj).distance <=
          math.max(16.0, geom.tailControl!.halfBaseWidth * 1.8)) {
        return true;
      }
    }
  }
  if (geom.thoughtCircles.isEmpty) return false;
  for (final circle in geom.thoughtCircles) {
    if ((localPoint - circle.center).distance <= circle.radius * 1.15) {
      return true;
    }
  }
  return false;
}

int hitTestBubble(List<BubblePlacement> bubbles, Offset point) {
  for (var index = bubbles.length - 1; index >= 0; index--) {
    if (bubbleContainsPoint(bubbles[index], point)) {
      return index;
    }
  }
  return -1;
}

bool placedImageContainsPoint(PlacedImage image, Offset point) {
  final center = Offset(image.x + image.width / 2, image.y + image.height / 2);
  final local = point - center;
  final cosine = math.cos(-image.rotation);
  final sine = math.sin(-image.rotation);
  final rotated = Offset(
    local.dx * cosine - local.dy * sine,
    local.dx * sine + local.dy * cosine,
  );
  return Rect.fromCenter(
    center: Offset.zero,
    width: image.width,
    height: image.height,
  ).contains(rotated);
}

int hitTestPlacedImage(List<PlacedImage> images, Offset point) {
  for (var index = images.length - 1; index >= 0; index--) {
    if (placedImageContainsPoint(images[index], point)) return index;
  }
  return -1;
}

// Compatibility API; preview and export both use TextLayoutService.
TextPainter layoutBubbleText(BubblePlacement bubble) =>
    const TextLayoutService().layout(bubble, includeStroke: false).painter;

// ---------------------------------------------------------------------------
// Clean, authentic print-grade manga bubble renderer
// ---------------------------------------------------------------------------

void _paintBubbleBody(
  Canvas canvas,
  Rect sourceRect,
  BubblePlacement bubble, {
  Color? strokeColorOverride,
  Color? fillColorOverride,
  bool isThumbnail = false,
  CustomBubbleStyle? customStyleOverride,
  VoidCallback? customFrameOverride,
  FilterQuality imageFilterQuality = FilterQuality.high,
}) {
  if (bubble.shape == BubbleShape.plainText ||
      sourceRect.width <= 0 ||
      sourceRect.height <= 0) {
    return;
  }

  final opacity = bubble.fillOpacity.clamp(0.0, 1.0);
  final fillColor = fillColorOverride ?? Colors.white;
  final fill = Paint()
    ..color = fillColor.withOpacity(opacity)
    ..isAntiAlias = true;
  final strokeWidth = math.max(0.0, bubble.strokeWidth);
  final hasStroke = strokeWidth > 0;
  final baseStrokeColor = strokeColorOverride ??
      (bubble.shape == BubbleShape.rounded
          ? Colors.black
          : const Color(0xff17181b));
  final shortest = math.max(1.0, sourceRect.shortestSide);

  Paint makeStroke({
    double? width,
    Color? color,
    StrokeJoin join = StrokeJoin.round,
    StrokeCap cap = StrokeCap.round,
    double miterLimit = 6.0,
  }) =>
      Paint()
        ..color = color ?? baseStrokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = width ?? strokeWidth
        ..strokeJoin = join
        ..strokeCap = cap
        ..strokeMiterLimit = miterLimit
        ..isAntiAlias = true;

  final customStyle = customStyleOverride ??
      (bubble.shape == BubbleShape.custom
          ? CustomBubbleLibrary.instance.styleFor(bubble.customBubbleStyleId)
          : null);
  final effectiveTail = effectiveTailStyle(
    bubble.shape,
    bubble.tailStyle,
    customStyle: customStyle,
  );
  final resolvedCustomTailId =
      effectiveCustomTailStyleId(bubble, customStyle: customStyle);
  final customTail = effectiveTail == TailStyle.custom
      ? CustomTailLibrary.instance.styleFor(resolvedCustomTailId)
      : null;
  final effTailLength =
      effectiveTailLengthFor(bubble, customStyle: customStyle);
  final effTailBend = effectiveTailBendFor(bubble, customStyle: customStyle);
  final effTailWidth = effectiveTailWidthFor(bubble, customStyle: customStyle);
  final localRect = Rect.fromLTWH(0, 0, sourceRect.width, sourceRect.height);
  final geom = _cachedBubbleGeometry(
    width: sourceRect.width,
    height: sourceRect.height,
    shape: bubble.shape,
    tailDirection: bubble.tailDirection,
    effectiveTail: effectiveTail,
    customTailStyleId: resolvedCustomTailId,
    tailLength: effTailLength,
    tailTipOffsetX: bubble.tailTipOffsetX,
    tailTipOffsetY: bubble.tailTipOffsetY,
    tailBaseAngle: bubble.tailBaseAngle,
    tailBend: effTailBend,
    tailWidth: effTailWidth,
    strokeWidth: strokeWidth,
    isThumbnail: isThumbnail,
  );
  final recipeFillInt = bubble.shape == BubbleShape.custom
      ? customStyle?.recipeFillColorValue
      : null;
  final recipeStrokeInt = bubble.shape == BubbleShape.custom
      ? customStyle?.recipeStrokeColorValue
      : null;
  final recipeOpacity = bubble.shape == BubbleShape.custom
      ? (customStyle?.recipeFillOpacity ?? 1.0)
      : 1.0;
  final hostFillColor =
      recipeFillInt != null ? Color(recipeFillInt) : fillColor;
  final hostStrokeColor =
      recipeStrokeInt != null ? Color(recipeStrokeInt) : baseStrokeColor;
  final hostEffectiveOpacity = (opacity * recipeOpacity).clamp(0.0, 1.0);

  void paintCustomTailUnderlay() {
    if (effectiveTail != TailStyle.custom ||
        customTail == null ||
        geom.tailControl == null) {
      return;
    }
    final ctrl = geom.tailControl!;
    if (customTail.kind == CustomTailKind.image) {
      final img = CustomTailLibrary.instance.imageFor(customTail.id);
      if (img == null) {
        CustomTailLibrary.instance.ensureDecoded(customTail);
        return;
      }
      final anchorOrigin = bubble.shape == BubbleShape.custom
          ? Offset.lerp(ctrl.baseEdgePoint, ctrl.baseCenter, 0.35)!
          : ctrl.baseEdgePoint;
      paintTransformedImageTail(
        canvas,
        img,
        rootAnchorX: customTail.rootAnchorX,
        rootAnchorY: customTail.rootAnchorY,
        tipAnchorX: customTail.tipAnchorX,
        tipAnchorY: customTail.tipAnchorY,
        anchorOrigin: anchorOrigin,
        tipPoint: ctrl.tip,
        widthScaleMultiplier: _normalizedTailWidth(effTailWidth),
        opacity: opacity,
        filterQuality: imageFilterQuality,
      );
      return;
    }

    // Detached vector custom tail (custom colors, dashed stroke, or non-union host)
    final detached = geom.detachedTailPath;
    if (detached == null) return;
    final recipe = customTail.recipe;
    final useCustomColors = !recipe.followBubbleColors;
    final tailFillPaint = useCustomColors
        ? (Paint()
          ..color = Color(recipe.fillColorValue).withValues(alpha: opacity)
          ..isAntiAlias = true)
        : (bubble.shape == BubbleShape.gloom
            ? (Paint()
              ..color = (strokeColorOverride ?? const Color(0xff16171d))
                  .withValues(alpha: opacity)
              ..isAntiAlias = true)
            : (Paint()
              ..color =
                  hostFillColor.withValues(alpha: hostEffectiveOpacity)
              ..isAntiAlias = true));
    // Clip out built-in body interior when semi-transparent so the buried tail
    // root never double-blends or leaks its closed baseline stroke through body.
    final clipExterior = opacity < 0.999 &&
        bubble.shape != BubbleShape.custom &&
        bubble.shape != BubbleShape.plainText &&
        !geom.outlinePath.getBounds().isEmpty;
    if (clipExterior) {
      final clipBounds =
          localRect.expandToInclude(detached.getBounds()).inflate(strokeWidth * 3 + 24);
      final exteriorClip = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(clipBounds)
        ..addPath(geom.outlinePath, Offset.zero);
      canvas.save();
      canvas.clipPath(exteriorClip);
    }
    if (opacity > 0) {
      canvas.drawPath(detached, tailFillPaint);
    }
    if (hasStroke && recipe.strokeStyle != CustomTailStrokeStyle.none) {
      final tailStrokeColor =
          useCustomColors ? Color(recipe.strokeColorValue) : hostStrokeColor;
      final strokePaint = makeStroke(
        color: tailStrokeColor,
        join: recipe.smoothCurve ? StrokeJoin.round : StrokeJoin.miter,
      );
      if (recipe.strokeStyle == CustomTailStrokeStyle.dashed) {
        final dashed = geom.detachedTailDashPath ??
            _buildAlignedDashedPath(
              detached,
              targetDash: math.max(4.0, strokeWidth * 2.6),
              targetGap: math.max(3.5, strokeWidth * 2.0),
              anchorPoint: ctrl.tip,
            );
        canvas.drawPath(dashed, strokePaint);
      } else {
        canvas.drawPath(detached, strokePaint);
      }
    }
    if (clipExterior) {
      canvas.restore();
    }
  }

  void paintCustomTailOverlays() {
    if (effectiveTail != TailStyle.custom ||
        customTail == null ||
        customTail.kind != CustomTailKind.vector ||
        geom.tailControl == null) {
      return;
    }
    final ctrl = geom.tailControl!;
    final recipe = customTail.recipe;
    // Tip ornament (arrow / heart / star / dot) only applies to vectorOutline mode.
    if (recipe.mode == CustomTailMode.vectorOutline &&
        recipe.tipOrnament != CustomTailTipOrnament.none) {
      final ornamentR =
          math.max(4.5, ctrl.halfBaseWidth * 0.72) *
              (isThumbnail ? 1.1 : 1.0);
      final followedFill = bubble.shape == BubbleShape.gloom
          ? (strokeColorOverride ?? const Color(0xff16171d))
          : hostFillColor;
      final ornamentFill = Paint()
        ..color = (recipe.followBubbleColors
                ? followedFill
                : Color(recipe.fillColorValue))
            .withValues(alpha: opacity)
        ..isAntiAlias = true;
      final ornamentStroke = makeStroke(
        width: math.max(1.2, strokeWidth * 0.82),
        color: recipe.followBubbleColors
            ? hostStrokeColor
            : Color(recipe.strokeColorValue),
      );
      Path? ornPath;
      switch (recipe.tipOrnament) {
        case CustomTailTipOrnament.none:
          break;
        case CustomTailTipOrnament.dot:
          ornPath = Path()
            ..addOval(Rect.fromCircle(center: ctrl.tip, radius: ornamentR * 0.75));
        case CustomTailTipOrnament.heart:
          ornPath = customTailBeadPath(
            CustomTailBeadShape.heart,
            ctrl.tip,
            ornamentR,
          );
        case CustomTailTipOrnament.star:
          ornPath = customTailBeadPath(
            CustomTailBeadShape.star,
            ctrl.tip,
            ornamentR * 1.08,
          );
        case CustomTailTipOrnament.arrow:
          final dir = ctrl.spineTangent(1.0);
          final leftN = Offset(-dir.dy, dir.dx);
          final back = ctrl.tip - dir * (ornamentR * 1.9);
          ornPath = Path()
            ..moveTo(ctrl.tip.dx + dir.dx * ornamentR * 0.6,
                ctrl.tip.dy + dir.dy * ornamentR * 0.6)
            ..lineTo(back.dx + leftN.dx * ornamentR * 1.15,
                back.dy + leftN.dy * ornamentR * 1.15)
            ..lineTo(back.dx + dir.dx * ornamentR * 0.45,
                back.dy + dir.dy * ornamentR * 0.45)
            ..lineTo(back.dx - leftN.dx * ornamentR * 1.15,
                back.dy - leftN.dy * ornamentR * 1.15)
            ..close();
      }
      if (ornPath != null) {
        if (opacity > 0) canvas.drawPath(ornPath, ornamentFill);
        if (hasStroke && recipe.strokeStyle != CustomTailStrokeStyle.none) {
          canvas.drawPath(ornPath, ornamentStroke);
        }
      }
    }
    // Freehand decorative strokes mapped along the 360° bent spine
    if (recipe.freehandStrokes.isNotEmpty) {
      final scaleW = math.max(0.5, ctrl.halfBaseWidth / 12.0);
      for (final s in recipe.freehandStrokes) {
        if (s.points.isEmpty) continue;
        final strokeColor = Color(s.colorValue);
        final pPaint = Paint()
          ..color = strokeColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = (s.width * scaleW).clamp(1.0, 24.0)
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..isAntiAlias = true;
        if (s.points.length == 1) {
          final pt = _mapCustomTailCanonicalPoint(ctrl, s.points.first);
          canvas.drawCircle(
            pt,
            pPaint.strokeWidth * 0.5,
            Paint()
              ..color = strokeColor
              ..isAntiAlias = true,
          );
          continue;
        }
        final path = Path();
        for (var i = 0; i < s.points.length; i++) {
          final pt = _mapCustomTailCanonicalPoint(ctrl, s.points[i]);
          if (i == 0) {
            path.moveTo(pt.dx, pt.dy);
          } else {
            path.lineTo(pt.dx, pt.dy);
          }
        }
        canvas.drawPath(path, pPaint);
      }
    }
  }

  void paintThoughtCircles({
    Paint? customFill,
    Paint? customStroke,
    Paint? haloStroke,
  }) {
    if (geom.thoughtCircles.isEmpty) return;
    final isCustomBead = effectiveTail == TailStyle.custom &&
        customTail != null &&
        customTail.kind == CustomTailKind.vector &&
        customTail.recipe.mode == CustomTailMode.beadChain;
    final beadShape = isCustomBead
        ? customTail.recipe.beadShape
        : CustomTailBeadShape.circle;
    final useCustomBeadColors =
        isCustomBead && !customTail.recipe.followBubbleColors;
    final circleFill = useCustomBeadColors
        ? (Paint()
          ..color = Color(customTail.recipe.fillColorValue)
              .withValues(alpha: opacity)
          ..isAntiAlias = true)
        : (customFill ?? fill);
    final circleStroke = useCustomBeadColors
        ? makeStroke(
            color: Color(customTail.recipe.strokeColorValue),
            join: StrokeJoin.round,
            cap: StrokeCap.round,
          )
        : (customStroke ??
            makeStroke(join: StrokeJoin.round, cap: StrokeCap.round));
    final drawBeadStroke = !isCustomBead ||
        customTail.recipe.strokeStyle != CustomTailStrokeStyle.none;
    final dashedBeadStroke = isCustomBead &&
        customTail.recipe.strokeStyle == CustomTailStrokeStyle.dashed;
    final beadDash = math.max(3.0, strokeWidth * 2.1);
    final beadGap = math.max(2.5, strokeWidth * 1.6);

    final beadPaths =
        (beadShape == CustomTailBeadShape.circle && !dashedBeadStroke)
            ? null
            : <Path>[
                for (final circle in geom.thoughtCircles)
                  beadShape == CustomTailBeadShape.circle
                      ? (Path()
                        ..addOval(Rect.fromCircle(
                          center: circle.center,
                          radius: circle.radius,
                        )))
                      : customTailBeadPath(
                          beadShape,
                          circle.center,
                          circle.radius,
                        ),
              ];

    if (haloStroke != null && hasStroke && drawBeadStroke && !useCustomBeadColors) {
      if (beadPaths == null) {
        for (final circle in geom.thoughtCircles) {
          canvas.drawCircle(circle.center, circle.radius, haloStroke);
        }
      } else {
        for (final bp in beadPaths) {
          canvas.drawPath(bp, haloStroke);
        }
      }
    }
    if (beadPaths == null) {
      for (final circle in geom.thoughtCircles) {
        if (opacity > 0) {
          canvas.drawCircle(circle.center, circle.radius, circleFill);
        }
        if (drawBeadStroke &&
            ((hasStroke && customStroke != null) ||
                (hasStroke && customFill == null) ||
                (hasStroke && useCustomBeadColors))) {
          canvas.drawCircle(circle.center, circle.radius, circleStroke);
        }
      }
    } else {
      for (final bp in beadPaths) {
        if (opacity > 0) canvas.drawPath(bp, circleFill);
        if (hasStroke && drawBeadStroke) {
          if (dashedBeadStroke) {
            final dashed = _buildAlignedDashedPath(
              bp,
              targetDash: beadDash,
              targetGap: beadGap,
            );
            canvas.drawPath(dashed, circleStroke);
          } else {
            canvas.drawPath(bp, circleStroke);
          }
        }
      }
    }
  }

  canvas.save();
  canvas.translate(sourceRect.left, sourceRect.top);
  try {
    paintCustomTailUnderlay();
    switch (bubble.shape) {
      case BubbleShape.plainText:
        return;

      case BubbleShape.ellipse:
        // Pure, crisp classic manga dialogue oval with seamless tail.
        final combined = geom.outlinePath;
        if (opacity > 0) canvas.drawPath(combined, fill);
        if (hasStroke) {
          canvas.drawPath(combined, makeStroke(join: StrokeJoin.round));
        }
        paintThoughtCircles();
        return;

      case BubbleShape.thought:
        // Pure snow-white plush hand-drawn cloud + customizable tail.
        final cloud = geom.outlinePath;
        final stroke = makeStroke(join: StrokeJoin.round, cap: StrokeCap.round);
        if (opacity > 0) canvas.drawPath(cloud, fill);
        if (hasStroke) canvas.drawPath(cloud, stroke);
        paintThoughtCircles(customStroke: stroke);
        return;

      case BubbleShape.whisper:
        // Clean, refined manga whisper: crisp white fill + pre-baked aligned
        // round-capped dashes cleanly closing the tail tip (zero per-frame
        // metric probing).
        final combined = geom.outlinePath;
        if (opacity > 0) canvas.drawPath(combined, fill);
        final dashPath = geom.whisperDashPath;
        final fineWidth = math.max(
          0.9,
          strokeWidth * (isThumbnail ? .85 : .74),
        );
        final whisperStroke = makeStroke(
          width: fineWidth,
          color: strokeColorOverride ?? const Color(0xff23262e),
          join: StrokeJoin.round,
          cap: StrokeCap.round,
        );
        if (hasStroke && dashPath != null) {
          canvas.drawPath(dashPath, whisperStroke);
        }
        paintThoughtCircles(customStroke: whisperStroke);
        return;

      case BubbleShape.softGlow:
        // Pure borderless feathered white glow + optional feathered tail.
        final sigma = (shortest * .115).clamp(3.0, 24.0);
        final fillAlpha = fillColor.opacity * opacity;
        if (fillAlpha > 0) {
          final outerPaint = Paint()
            ..color = fillColor.withOpacity(fillAlpha * .78)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma);
          final outerRect =
              localRect.deflate(math.min(shortest * .10, sigma * .32));
          if (geom.softGlowPath != null) {
            canvas.drawPath(geom.softGlowPath!, outerPaint);
          } else {
            canvas.drawOval(outerRect, outerPaint);
          }
          final innerRect =
              localRect.deflate(math.min(shortest * .22, sigma * .78));
          canvas.drawOval(
            innerRect,
            Paint()
              ..color = fillColor.withOpacity(fillAlpha)
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma * .42),
          );
          if (!(effectiveTail == TailStyle.custom && customTail != null) &&
              geom.thoughtCircles.isNotEmpty) {
            final dotPaint = Paint()
              ..color = fillColor.withOpacity(fillAlpha * .90)
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma * .36);
            for (final circle in geom.thoughtCircles) {
              canvas.drawCircle(circle.center, circle.radius, dotPaint);
            }
          }
        }
        if (effectiveTail == TailStyle.custom && customTail != null) {
          paintThoughtCircles();
        }
        return;

      case BubbleShape.wavy:
        // Clean broad melting-wave trembling balloon + customizable tail.
        final combined = geom.outlinePath;
        if (opacity > 0) canvas.drawPath(combined, fill);
        if (hasStroke) {
          canvas.drawPath(combined, makeStroke(join: StrokeJoin.round));
        }
        paintThoughtCircles();
        return;

      case BubbleShape.shout:
        // Pure, bold shonen starburst with seamless integrated/custom pointer tail.
        final burst = geom.outlinePath;
        final shoutStroke = makeStroke(
          width: strokeWidth * 1.08,
          join: StrokeJoin.miter,
          cap: StrokeCap.butt,
          miterLimit: 12,
        );
        if (opacity > 0) canvas.drawPath(burst, fill);
        if (hasStroke) {
          canvas.drawPath(burst, shoutStroke);
        }
        paintThoughtCircles();
        return;

      case BubbleShape.flash:
        // Authentic ultra-dense Japanese manga Uni-Flash (sea-urchin burst)
        // + optional companion tail when user enables one.
        if (geom.detachedTailPath != null &&
            !(effectiveTail == TailStyle.custom && customTail != null)) {
          final bodyClip = geom.flashBodyClipPath;
          if (bodyClip != null) {
            final exteriorClip = Path()
              ..fillType = PathFillType.evenOdd
              ..addRect(
                localRect
                    .expandToInclude(geom.detachedTailPath!.getBounds())
                    .inflate(strokeWidth * 2 + 24),
              )
              ..addPath(bodyClip, Offset.zero);
            canvas.save();
            canvas.clipPath(exteriorClip);
            if (opacity > 0) canvas.drawPath(geom.detachedTailPath!, fill);
            if (hasStroke) {
              canvas.drawPath(
                geom.detachedTailPath!,
                makeStroke(join: StrokeJoin.round),
              );
            }
            canvas.restore();
          } else {
            if (opacity > 0) canvas.drawPath(geom.detachedTailPath!, fill);
            if (hasStroke) {
              canvas.drawPath(
                geom.detachedTailPath!,
                makeStroke(join: StrokeJoin.round),
              );
            }
          }
        }
        if (opacity > 0) {
          final outerSigma = (shortest * .085).clamp(2.5, 16.0);
          final innerSigma = (shortest * .04).clamp(1.5, 8.0);
          canvas.drawOval(
            localRect.deflate(shortest * .04),
            Paint()
              ..color = fillColor.withOpacity(opacity * .80)
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, outerSigma),
          );
          final coreInset = (shortest * .15).clamp(3.0, 32.0);
          final innerCore = localRect.deflate(
            math.min(shortest * .24, coreInset),
          );
          if (innerCore.width > 2 && innerCore.height > 2) {
            canvas.drawOval(
              innerCore,
              Paint()
                ..color = fillColor.withOpacity(opacity)
                ..maskFilter = MaskFilter.blur(BlurStyle.normal, innerSigma),
            );
          }
        }
        final needles = geom.flashNeedlesPath;
        if (hasStroke && needles != null) {
          canvas.drawPath(
            needles,
            Paint()
              ..color = baseStrokeColor
              ..style = PaintingStyle.fill
              ..isAntiAlias = true,
          );
        }
        paintThoughtCircles();
        return;

      case BubbleShape.gloom:
        // Classic manga / webtoon dark-fill ("negative") menace balloon:
        // deep charcoal ink fill + crisp outer white rim + hand-rough dark contour.
        final combined = geom.outlinePath;
        final darkFillColor = strokeColorOverride ?? const Color(0xff16171d);
        final haloAlpha = opacity <= 0 ? 0.0 : math.max(.45, opacity);
        final haloPaint = makeStroke(
          width: strokeWidth * (isThumbnail ? 2.1 : 1.9),
          color: Colors.white.withOpacity(haloAlpha),
          join: StrokeJoin.round,
        );
        final darkFillPaint = Paint()
          ..color = darkFillColor.withOpacity(opacity)
          ..isAntiAlias = true;
        final darkOutlinePaint = makeStroke(
          width: math.max(1.0, strokeWidth * .85),
          color: darkFillColor,
          join: StrokeJoin.round,
        );
        if (hasStroke && haloAlpha > 0) {
          if (opacity < 0.999) {
            // Clip the outer white halo strictly outside `combined` when semi-
            // transparent so gloom bubbles never leak an opaque white inner ring.
            final haloClipBounds =
                combined.getBounds().inflate(strokeWidth * 3 + 16);
            final exteriorClip = Path()
              ..fillType = PathFillType.evenOdd
              ..addRect(haloClipBounds)
              ..addPath(combined, Offset.zero);
            canvas.save();
            canvas.clipPath(exteriorClip);
            canvas.drawPath(combined, haloPaint);
            canvas.restore();
          } else {
            canvas.drawPath(combined, haloPaint);
          }
        }
        if (opacity > 0) {
          canvas.drawPath(combined, darkFillPaint);
        }
        if (hasStroke) {
          canvas.drawPath(combined, darkOutlinePaint);
        }
        paintThoughtCircles(
          customFill: darkFillPaint,
          customStroke: darkOutlinePaint,
          haloStroke: haloAlpha > 0 ? haloPaint : null,
        );
        return;

      case BubbleShape.electric:
        // Pure, classic chamfered comms frame + customizable tail.
        final combined = geom.outlinePath;
        if (opacity > 0) canvas.drawPath(combined, fill);
        if (hasStroke) {
          canvas.drawPath(
            combined,
            makeStroke(join: StrokeJoin.miter, cap: StrokeCap.butt, miterLimit: 7),
          );
        }
        paintThoughtCircles();
        return;

      case BubbleShape.rounded:
        final shapePath = geom.outlinePath;
        if (opacity > 0) canvas.drawPath(shapePath, fill);
        if (hasStroke) {
          canvas.drawPath(
            shapePath,
            makeStroke(join: StrokeJoin.miter, cap: StrokeCap.square),
          );
        }
        paintThoughtCircles();
        return;

      case BubbleShape.custom:
        final customTailFill = Paint()
          ..color = hostFillColor.withOpacity(hostEffectiveOpacity)
          ..isAntiAlias = true;
        final customTailStroke = makeStroke(
          color: hostStrokeColor,
          join: StrokeJoin.round,
        );
        if (geom.detachedTailPath != null &&
            !(effectiveTail == TailStyle.custom && customTail != null)) {
          if (opacity > 0) canvas.drawPath(geom.detachedTailPath!, customTailFill);
          if (hasStroke) {
            canvas.drawPath(geom.detachedTailPath!, customTailStroke);
          }
        }
        if (customFrameOverride != null) {
          customFrameOverride();
        } else {
          final customImage =
              CustomBubbleLibrary.instance.imageFor(bubble.customBubbleStyleId);
          if (customImage != null) {
            final imgPaint = Paint()
              ..filterQuality = imageFilterQuality
              ..isAntiAlias = true
              ..color = Colors.white.withOpacity(opacity);
            final slice = customStyle?.centerSliceFor(
              customImage.width,
              customImage.height,
            );
            if (slice != null) {
              final fixedW =
                  slice.left + (customImage.width.toDouble() - slice.right);
              final fixedH =
                  slice.top + (customImage.height.toDouble() - slice.bottom);
              // Uniformly scale down nine-slice corners when the bubble rect is
              // smaller than the source corner borders so the center slice
              // never collapses and borders stay proportional on every size.
              final maxBorderW = math.max(1.0, localRect.width * 0.84);
              final maxBorderH = math.max(1.0, localRect.height * 0.84);
              final scaleW = fixedW > maxBorderW ? maxBorderW / fixedW : 1.0;
              final scaleH = fixedH > maxBorderH ? maxBorderH / fixedH : 1.0;
              final uniformScale = math.min(scaleW, scaleH).clamp(0.005, 1.0);
              if (uniformScale < 0.999) {
                canvas.save();
                canvas.translate(localRect.left, localRect.top);
                canvas.scale(uniformScale, uniformScale);
                canvas.drawImageNine(
                  customImage,
                  slice,
                  Rect.fromLTWH(
                    0,
                    0,
                    localRect.width / uniformScale,
                    localRect.height / uniformScale,
                  ),
                  imgPaint,
                );
                canvas.restore();
              } else {
                canvas.drawImageNine(customImage, slice, localRect, imgPaint);
              }
            } else {
              canvas.drawImageRect(
                customImage,
                Rect.fromLTWH(
                  0,
                  0,
                  customImage.width.toDouble(),
                  customImage.height.toDouble(),
                ),
                localRect,
                imgPaint,
              );
            }
          } else {
            if (customStyle != null) {
              CustomBubbleLibrary.instance.ensureDecoded(customStyle);
            }
            final rrect = RRect.fromRectAndRadius(
              localRect,
              Radius.circular((shortest * .12).clamp(4.0, 18.0)),
            );
            if (opacity > 0) {
              canvas.drawRRect(
                rrect,
                Paint()
                  ..color = fillColor.withOpacity(opacity * .86)
                  ..isAntiAlias = true,
              );
            }
            canvas.drawRRect(
              rrect,
              makeStroke(
                width: math.max(1.5, strokeWidth * .75),
                color: const Color(0xffb56279),
              ),
            );
          }
        }
        paintThoughtCircles(
          customFill: customTailFill,
          customStroke: customTailStroke,
        );
        return;
    }
  } finally {
    paintCustomTailOverlays();
    canvas.restore();
  }
}

/// Shared live renderer for any `[Bubble Frame + Bound Tail]` or `[Frame-Only]`
/// combo inside editors, configurators, and MCP `preview_custom_bubble`.
/// [paintFrame] is invoked in local `[0, 0, bubbleRect.width, bubbleRect.height]`
/// coordinates right between the tail underlay and tail overlays (beads / tip
/// ornaments / freehand tail strokes).
void paintCustomBubbleWithBoundTail(
  Canvas canvas,
  Rect bubbleRect, {
  required VoidCallback paintFrame,
  required bool supportsTail,
  required TailStyle tailStyle,
  String? customTailStyleId,
  TailDirection tailDirection = TailDirection.downRight,
  double tailLength = TextStyleLimits.defaultTailLength,
  double tailBend = TextStyleLimits.defaultTailBend,
  double tailWidth = TextStyleLimits.defaultTailWidth,
  Color fillColor = Colors.white,
  Color strokeColor = const Color(0xff17181b),
  double strokeWidth = 3.0,
  double fillOpacity = 1.0,
}) {
  if (!supportsTail || tailStyle == TailStyle.none) {
    canvas.save();
    canvas.translate(bubbleRect.left, bubbleRect.top);
    paintFrame();
    canvas.restore();
    return;
  }
  final resolved =
      tailStyle == TailStyle.auto ? TailStyle.curved : tailStyle;
  final synthetic = BubblePlacement(
    caption: const CaptionLine(speaker: '', text: ''),
    x: bubbleRect.left,
    y: bubbleRect.top,
    width: bubbleRect.width,
    height: bubbleRect.height,
    shape: BubbleShape.custom,
    tailDirection: tailDirection,
    tailStyle: resolved,
    customTailStyleId: resolved == TailStyle.custom ? customTailStyleId : null,
    tailLength: tailLength,
    tailBend: tailBend,
    tailWidth: tailWidth,
    strokeWidth: strokeWidth,
    fillOpacity: fillOpacity,
  );
  _paintBubbleBody(
    canvas,
    bubbleRect,
    synthetic,
    fillColorOverride: fillColor,
    strokeColorOverride: strokeColor,
    customFrameOverride: paintFrame,
  );
}

Path _buildAlignedDashedPath(
  Path path, {
  required double targetDash,
  required double targetGap,
  Offset? anchorPoint,
}) {
  final result = Path();
  final rawCycle = math.max(1.0, targetDash + targetGap);
  final dashRatio = (targetDash / rawCycle).clamp(.08, .85);
  for (final metric in path.computeMetrics()) {
    final total = metric.length;
    if (total <= 0.1) continue;
    final cycles = math.max(2, (total / rawCycle).round());
    final step = total / cycles;
    final dash = math.max(0.5, step * dashRatio);
    final phase = _phaseAlignedToAnchor(metric, total, step, dash, anchorPoint);

    for (var i = 0; i < cycles; i++) {
      _appendWrappedSegment(result, metric, total, phase + i * step, dash);
    }
  }
  return result;
}

double _phaseAlignedToAnchor(
  ui.PathMetric metric,
  double total,
  double step,
  double dash,
  Offset? anchorPoint,
) {
  if (anchorPoint == null) return 0.0;
  var bestDist = double.infinity;
  var bestPos = 0.0;
  final probes = math.max(36, math.min(180, (total / 4).round()));
  for (var i = 0; i < probes; i++) {
    final d = total * i / probes;
    final tangent = metric.getTangentForOffset(d);
    if (tangent == null) continue;
    final distSq = (tangent.position - anchorPoint).distanceSquared;
    if (distSq < bestDist) {
      bestDist = distSq;
      bestPos = d;
    }
  }
  var phase = (bestPos - dash * .5) % step;
  if (phase < 0) phase += step;
  return phase;
}

void _appendWrappedSegment(
  Path target,
  ui.PathMetric metric,
  double total,
  double rawStart,
  double length,
) {
  var start = rawStart % total;
  if (start < 0) start += total;
  final end = start + length;
  if (end <= total) {
    target.addPath(metric.extractPath(start, end), Offset.zero);
  } else {
    target.addPath(metric.extractPath(start, total), Offset.zero);
    target.addPath(metric.extractPath(0, end - total), Offset.zero);
  }
}

/// Compact vector thumbnail preview for the inspector shape picker.
class BubbleShapePreviewPainter extends CustomPainter {
  BubbleShapePreviewPainter({
    required this.shape,
    required this.strokeColor,
    required this.fillColor,
    this.customBubbleStyleId,
  })  : _customBubbleRevision = shape == BubbleShape.custom
            ? CustomBubbleLibrary.instance.revision.value
            : 0,
        _customTailRevision = shape == BubbleShape.custom
            ? CustomTailLibrary.instance.revision.value
            : 0;

  final BubbleShape shape;
  final Color strokeColor;
  final Color fillColor;
  final String? customBubbleStyleId;
  final int _customBubbleRevision;
  final int _customTailRevision;

  @override
  void paint(Canvas canvas, Size size) {
    if (shape == BubbleShape.plainText) {
      final cx = size.width * .5;
      final cy = size.height * .5;
      final h = size.height * .62;
      final w = h * .82;
      final top = cy - h * .46;
      final bottom = cy + h * .46;
      final stroke = Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = (size.height * .085).clamp(1.6, 2.4)
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;
      canvas
        ..drawLine(Offset(cx - w * .5, top), Offset(cx + w * .5, top), stroke)
        ..drawLine(Offset(cx - w * .5, top), Offset(cx - w * .5, top + h * .18), stroke)
        ..drawLine(Offset(cx + w * .5, top), Offset(cx + w * .5, top + h * .18), stroke)
        ..drawLine(Offset(cx, top), Offset(cx, bottom), stroke)
        ..drawLine(
          Offset(cx - w * .22, bottom),
          Offset(cx + w * .22, bottom),
          stroke,
        );
      return;
    }

    const virtualW = 140.0;
    const virtualH = 88.0;
    final customStyle = shape == BubbleShape.custom
        ? CustomBubbleLibrary.instance.styleFor(customBubbleStyleId)
        : null;
    final hasTail = bubbleHasPointer(shape, customStyle: customStyle);
    final extraH = shape == BubbleShape.shout || shape == BubbleShape.electric
        ? 52.0
        : hasTail
            ? 44.0
            : 22.0;
    final virtualCanvasW = virtualW + (shape == BubbleShape.shout ? 30.0 : 24.0);
    final virtualCanvasH = virtualH + extraH;
    final scale = math.min(
      size.width / virtualCanvasW,
      size.height / virtualCanvasH,
    );
    final dx = (size.width - virtualCanvasW * scale) / 2;
    final dy = (size.height - virtualCanvasH * scale) / 2;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale, scale);

    final rect = Rect.fromLTWH(
      (virtualCanvasW - virtualW) / 2,
      shape == BubbleShape.shout ? 10.0 : hasTail ? 6.0 : 11.0,
      virtualW,
      virtualH,
    );
    final strokeW = switch (shape) {
      BubbleShape.flash => 6.0,
      BubbleShape.whisper => 6.0,
      BubbleShape.wavy => 5.5,
      _ => 5.4,
    };
    final previewBubble = BubblePlacement(
      caption: const CaptionLine(speaker: '', text: ''),
      x: rect.left,
      y: rect.top,
      width: rect.width,
      height: rect.height,
      shape: shape,
      tailDirection: TailDirection.downRight,
      customBubbleStyleId: customBubbleStyleId,
      strokeWidth: strokeW,
      fillOpacity: shape == BubbleShape.softGlow ? 0.92 : 1.0,
    );

    _paintBubbleBody(
      canvas,
      rect,
      previewBubble,
      strokeColorOverride: shape == BubbleShape.custom ? null : strokeColor,
      fillColorOverride: shape == BubbleShape.custom
          ? null
          : (shape == BubbleShape.softGlow
              ? strokeColor.withValues(alpha: 0.48)
              : fillColor),
      isThumbnail: true,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant BubbleShapePreviewPainter oldDelegate) =>
      shape != oldDelegate.shape ||
      strokeColor != oldDelegate.strokeColor ||
      fillColor != oldDelegate.fillColor ||
      customBubbleStyleId != oldDelegate.customBubbleStyleId ||
      _customBubbleRevision != oldDelegate._customBubbleRevision ||
      _customTailRevision != oldDelegate._customTailRevision;
}

class TailStylePreviewPainter extends CustomPainter {
  const TailStylePreviewPainter({
    required this.tailStyle,
    required this.strokeColor,
    required this.fillColor,
  });

  final TailStyle tailStyle;
  final Color strokeColor;
  final Color fillColor;

  @override
  void paint(Canvas canvas, Size size) {
    const virtualW = 110.0;
    const virtualH = 56.0;
    const virtualCanvasW = 136.0;
    const virtualCanvasH = 104.0;
    final scale = math.min(
      size.width / virtualCanvasW,
      size.height / virtualCanvasH,
    );
    final dx = (size.width - virtualCanvasW * scale) / 2;
    final dy = (size.height - virtualCanvasH * scale) / 2;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale, scale);

    final rect = Rect.fromLTWH(
      (virtualCanvasW - virtualW) / 2,
      8.0,
      virtualW,
      virtualH,
    );
    final previewBubble = BubblePlacement(
      caption: const CaptionLine(speaker: '', text: ''),
      x: rect.left,
      y: rect.top,
      width: rect.width,
      height: rect.height,
      shape: BubbleShape.ellipse,
      tailDirection: TailDirection.downRight,
      tailStyle: tailStyle == TailStyle.auto ? TailStyle.curved : tailStyle,
      tailLength: 1.15,
      strokeWidth: 5.0,
    );
    _paintBubbleBody(
      canvas,
      rect,
      previewBubble,
      strokeColorOverride: strokeColor,
      fillColorOverride: fillColor,
      isThumbnail: true,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant TailStylePreviewPainter oldDelegate) =>
      tailStyle != oldDelegate.tailStyle ||
      strokeColor != oldDelegate.strokeColor ||
      fillColor != oldDelegate.fillColor;
}

/// Renders a single [BubblePlacement] shape + tail directly onto [canvas] at
/// [rect] for live previews (such as MCP `preview_custom_tail` visual checks).
void paintBubblePreviewOnCanvas(
  Canvas canvas,
  Rect rect,
  BubblePlacement bubble, {
  Color? strokeColorOverride,
  Color? fillColorOverride,
}) {
  _paintBubbleBody(
    canvas,
    rect,
    bubble,
    strokeColorOverride: strokeColorOverride,
    fillColorOverride: fillColorOverride,
    isThumbnail: false,
  );
}

/// Compact live thumbnail preview for any user-created [CustomTailStyle].
class CustomTailPreviewPainter extends CustomPainter {
  CustomTailPreviewPainter({
    required this.tailStyle,
    required this.strokeColor,
    required this.fillColor,
  }) : _libraryRevision = CustomTailLibrary.instance.revision.value;

  final CustomTailStyle tailStyle;
  final Color strokeColor;
  final Color fillColor;
  final int _libraryRevision;

  @override
  void paint(Canvas canvas, Size size) {
    const virtualW = 110.0;
    const virtualH = 56.0;
    const virtualCanvasW = 136.0;
    const virtualCanvasH = 108.0;
    final scale = math.min(
      size.width / virtualCanvasW,
      size.height / virtualCanvasH,
    );
    final dx = (size.width - virtualCanvasW * scale) / 2;
    final dy = (size.height - virtualCanvasH * scale) / 2;

    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale, scale);

    final rect = Rect.fromLTWH(
      (virtualCanvasW - virtualW) / 2,
      8.0,
      virtualW,
      virtualH,
    );
    final previewBubble = BubblePlacement(
      caption: const CaptionLine(speaker: '', text: ''),
      x: rect.left,
      y: rect.top,
      width: rect.width,
      height: rect.height,
      shape: BubbleShape.ellipse,
      tailDirection: TailDirection.downRight,
      tailStyle: TailStyle.custom,
      customTailStyleId: tailStyle.id,
      tailLength: 1.25,
      strokeWidth: 4.8,
    );
    _paintBubbleBody(
      canvas,
      rect,
      previewBubble,
      strokeColorOverride: strokeColor,
      fillColorOverride: fillColor,
      isThumbnail: true,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomTailPreviewPainter oldDelegate) =>
      tailStyle != oldDelegate.tailStyle ||
      strokeColor != oldDelegate.strokeColor ||
      fillColor != oldDelegate.fillColor ||
      _libraryRevision != oldDelegate._libraryRevision;
}

/// Owns a preview painter's native paragraph cache across delegate replacement
/// and widget disposal. FontLoader changes invalidate metrics as well as pixels.
/// Exporters that paint without a widget must call PagePainter.releaseLayouts.
class ManagedPagePaint extends StatefulWidget {
  const ManagedPagePaint({
    super.key,
    required this.painter,
    this.staticSliceRepaint,
    this.size = Size.zero,
    this.isComplex = false,
    this.willChange = false,
    this.child,
  });

  final PagePainter painter;
  final Listenable? staticSliceRepaint;
  final Size size;
  final bool isComplex;
  final bool willChange;
  final Widget? child;

  @override
  State<ManagedPagePaint> createState() => _ManagedPagePaintState();
}

class _ManagedPagePaintState extends State<ManagedPagePaint> {
  final GlobalKey _mainPaintKey = GlobalKey();
  final ValueNotifier<int> _layerInvalidation = ValueNotifier<int>(0);
  late Listenable _selectionRepaint;

  @override
  void initState() {
    super.initState();
    _selectionRepaint = Listenable.merge([_layerInvalidation, widget.painter]);
    PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
    CustomBubbleLibrary.instance.revision.addListener(_customBubblesChanged);
    CustomTailLibrary.instance.revision.addListener(_customBubblesChanged);
    widget.staticSliceRepaint?.addListener(_staticSliceChanged);
  }

  void _staticSliceChanged() {
    _layerInvalidation.value++;
  }

  void _fontsChanged() {
    widget.painter.invalidateLayouts();
    _layerInvalidation.value++;
  }

  void _customBubblesChanged() {
    widget.painter.invalidateCustomLayouts();
    _layerInvalidation.value++;
  }

  @override
  void didUpdateWidget(covariant ManagedPagePaint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.staticSliceRepaint, widget.staticSliceRepaint)) {
      oldWidget.staticSliceRepaint?.removeListener(_staticSliceChanged);
      widget.staticSliceRepaint?.addListener(_staticSliceChanged);
    }
    if (!identical(oldWidget.painter, widget.painter)) {
      _selectionRepaint =
          Listenable.merge([_layerInvalidation, widget.painter]);
      if (oldWidget.painter.page.pageId == widget.painter.page.pageId) {
        widget.painter._adoptTextCacheFrom(oldWidget.painter);
      } else {
        oldWidget.painter.releaseLayouts();
      }
    }
  }

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_fontsChanged);
    CustomBubbleLibrary.instance.revision.removeListener(_customBubblesChanged);
    CustomTailLibrary.instance.revision.removeListener(_customBubblesChanged);
    widget.staticSliceRepaint?.removeListener(_staticSliceChanged);
    widget.painter.releaseLayouts();
    _layerInvalidation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final painter = widget.painter;
    if (painter.paintBackground) {
      painter._delegatedStaticLayers = false;
      return CustomPaint(
        painter: painter,
        size: widget.size,
        isComplex: widget.isComplex,
        willChange: widget.willChange,
        child: widget.child,
      );
    }

    final split = painter._computeInteractiveSplit();
    painter._delegatedStaticLayers = split.active;

    final behindPainter = _StaticPageSlicePainter(
      host: painter,
      slice: split.behind,
      repaint: _layerInvalidation,
    );
    final frontPainter = _StaticPageSlicePainter(
      host: painter,
      slice: split.front,
      repaint: _layerInvalidation,
    );

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: behindPainter,
                  isComplex: true,
                  willChange: false,
                ),
              ),
            ),
          ),
          CustomPaint(
            key: _mainPaintKey,
            painter: painter,
            size: widget.size,
            isComplex: !split.active && widget.isComplex,
            willChange: split.active || widget.willChange,
            child: widget.child,
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: frontPainter,
                  isComplex: true,
                  willChange: false,
                ),
              ),
            ),
          ),
          if (split.active &&
              (painter.selectedIndex != null ||
                  painter.selectedImageIndex != null))
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _SelectionOverlayPainter(
                    host: painter,
                    repaint: _selectionRepaint,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PageSliceSpec {
  const _PageSliceSpec({
    this.isEmpty = true,
    this.bubbleStart = 0,
    this.bubbleEnd = 0,
    this.behindImageStart = 0,
    this.behindImageEnd = 0,
    this.aboveImageStart = 0,
    this.aboveImageEnd = 0,
    this.signature = 0,
  });

  final bool isEmpty;
  final int bubbleStart;
  final int bubbleEnd;
  final int behindImageStart;
  final int behindImageEnd;
  final int aboveImageStart;
  final int aboveImageEnd;
  final int signature;

  static const empty = _PageSliceSpec();
}

class _StaticPageSlicePainter extends CustomPainter {
  _StaticPageSlicePainter({
    required this.host,
    required this.slice,
    super.repaint,
  });

  final PagePainter host;
  final _PageSliceSpec slice;

  @override
  void paint(Canvas canvas, Size size) {
    if (slice.isEmpty || !host.showBubbles) return;
    final destination = Offset.zero & size;
    final sx = size.width / host.page.originalWidth;
    final sy = size.height / host.page.originalHeight;
    canvas.save();
    canvas.clipRect(destination);
    host._paintSlice(canvas, sx, sy, slice);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StaticPageSlicePainter oldDelegate) =>
      slice.isEmpty != oldDelegate.slice.isEmpty ||
      (!slice.isEmpty && slice.signature != oldDelegate.slice.signature);
}

class _SelectionOverlayPainter extends CustomPainter {
  _SelectionOverlayPainter({
    required this.host,
    super.repaint,
  });

  final PagePainter host;

  @override
  void paint(Canvas canvas, Size size) {
    host.paintSelectionOverlay(canvas, size);
  }

  @override
  bool shouldRepaint(covariant _SelectionOverlayPainter oldDelegate) =>
      host.shouldRepaint(oldDelegate.host);
}

class PagePainter extends CustomPainter {
  PagePainter({
    required this.page,
    this.selectedIndex,
    this.selectedImageIndex,
    this.showBubbles = true,
    this.tailEditMode = false,
    this.paintBackground = true,
    this.sourceImage,
    super.repaint,
  })  : _placementCount = page.placements.length,
        _placedImageCount = page.placedImages.length,
        _customBubbleRevision = CustomBubbleLibrary.instance.revision.value,
        _customTailRevision = CustomTailLibrary.instance.revision.value,
        _paintSignature = Object.hashAll([
          paintBackground,
          page.pageId,
          page.image,
          sourceImage,
          selectedIndex == null ? 0 : selectedIndex + 1,
          selectedImageIndex == null ? 0 : selectedImageIndex + 1,
          showBubbles,
          tailEditMode,
          CustomBubbleLibrary.instance.revision.value,
          CustomTailLibrary.instance.revision.value,
          page.placements.length,
          for (final bubble in page.placements) ...[
            bubble.caption.text,
            bubble.x,
            bubble.y,
            bubble.width,
            bubble.height,
            bubble.shape,
            bubble.tailDirection,
            bubble.tailStyle,
            bubble.customTailStyleId != null,
            bubble.customTailStyleId ?? '',
            bubble.tailLength,
            bubble.tailTipOffsetX != null,
            bubble.tailTipOffsetX ?? 0.0,
            bubble.tailTipOffsetY != null,
            bubble.tailTipOffsetY ?? 0.0,
            bubble.tailBaseAngle != null,
            bubble.tailBaseAngle ?? 0.0,
            bubble.tailBend,
            bubble.tailWidth,
            bubble.hasExplicitTailLength,
            bubble.hasExplicitTailBend,
            bubble.hasExplicitTailWidth,
            bubble.customBubbleStyleId != null,
            bubble.customBubbleStyleId ?? '',
            bubble.fontSize,
            bubble.textSizeMode,
            bubble.textStrokeWidth,
            bubble.textStrokeColorValue,
            bubble.letterSpacing,
            bubble.textAlign,
            bubble.fontAssetId != null,
            bubble.fontAssetId ?? '',
            bubble.lineHeight,
            bubble.strokeWidth,
            bubble.fillOpacity,
            bubble.fontFamily,
            bubble.fontColorValue,
          ],
          page.placedImages.length,
          for (final image in page.placedImages) ...[
            image.image,
            image.x,
            image.y,
            image.width,
            image.height,
            image.rotation,
            image.opacity,
            image.fit,
            image.cropX,
            image.cropY,
            image.layer,
            image.bubbleId != null,
            image.bubbleId ?? '',
          ],
        ]);
  final ImagePage page;
  final int? selectedIndex;
  final int? selectedImageIndex;
  final bool showBubbles;
  final bool tailEditMode;
  final bool paintBackground;
  final ui.Image? sourceImage;
  final int _placementCount;
  final int _placedImageCount;
  final int _customBubbleRevision;
  final int _customTailRevision;
  final int _paintSignature;
  final Map<String, ({int signature, TextLayoutResult layout})> _textCache = {};
  List<VoidCallback>? _invalidationListeners;
  bool _delegatedStaticLayers = false;
  ui.Picture? _staticBehindPicture;
  int? _staticBehindSignature;
  ui.Picture? _staticFrontPicture;
  int? _staticFrontSignature;

  void _releaseStaticPictures() {
    _staticBehindPicture?.dispose();
    _staticBehindPicture = null;
    _staticBehindSignature = null;
    _staticFrontPicture?.dispose();
    _staticFrontPicture = null;
    _staticFrontSignature = null;
  }

  void _notifyInvalidationListeners() {
    final listeners = _invalidationListeners;
    if (listeners == null || listeners.isEmpty) return;
    for (final listener in List<VoidCallback>.of(listeners)) {
      listener();
    }
  }

  void _adoptTextCacheFrom(PagePainter previous) {
    if (previous._textCache.isNotEmpty) {
      for (final entry in previous._textCache.entries) {
        final existing = _textCache[entry.key];
        if (existing != null) {
          entry.value.layout.dispose();
        } else {
          _textCache[entry.key] = entry.value;
        }
      }
      previous._textCache.clear();
    }
    if (_staticBehindPicture == null && previous._staticBehindPicture != null) {
      _staticBehindPicture = previous._staticBehindPicture;
      _staticBehindSignature = previous._staticBehindSignature;
      previous._staticBehindPicture = null;
      previous._staticBehindSignature = null;
    } else {
      previous._staticBehindPicture?.dispose();
      previous._staticBehindPicture = null;
    }
    if (_staticFrontPicture == null && previous._staticFrontPicture != null) {
      _staticFrontPicture = previous._staticFrontPicture;
      _staticFrontSignature = previous._staticFrontSignature;
      previous._staticFrontPicture = null;
      previous._staticFrontSignature = null;
    } else {
      previous._staticFrontPicture?.dispose();
      previous._staticFrontPicture = null;
    }
  }

  /// Reusable and idempotent: a subsequent paint reconstructs its paragraphs.
  /// Call in a finally block after offscreen painting, or use ManagedPagePaint.
  void releaseLayouts() {
    for (final cached in _textCache.values) {
      cached.layout.dispose();
    }
    _textCache.clear();
    _releaseStaticPictures();
  }

  /// A registered font can change glyph metrics without changing fontFamily.
  /// Clearing the cache is therefore necessary even with the same signature.
  void invalidateLayouts() {
    releaseLayouts();
    _notifyInvalidationListeners();
  }

  /// Custom bubble/tail updates only alter custom-bubble text insets and
  /// vector/image overlays; keep normal bubbles' cached text paragraphs intact.
  void invalidateCustomLayouts() {
    if (_textCache.isNotEmpty) {
      final customKeys = <String>{};
      for (var i = 0; i < page.placements.length; i++) {
        final bubble = page.placements[i];
        if (bubble.shape == BubbleShape.custom) {
          customKeys.add(
            bubble.caption.bubbleId.isNotEmpty ? bubble.caption.bubbleId : '#$i',
          );
        }
      }
      for (final key in customKeys) {
        _textCache.remove(key)?.layout.dispose();
      }
    }
    _releaseStaticPictures();
    _notifyInvalidationListeners();
  }

  @visibleForTesting
  int get debugCachedLayoutCount => _textCache.length;

  @visibleForTesting
  int get debugPaintSignature => _paintSignature;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    (_invalidationListeners ??= <VoidCallback>[]).add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    _invalidationListeners?.remove(listener);
  }

  ({bool active, _PageSliceSpec behind, _PageSliceSpec front})
      _computeInteractiveSplit() {
    if (paintBackground || !showBubbles) {
      return (active: false, behind: _PageSliceSpec.empty, front: _PageSliceSpec.empty);
    }
    final bubbleCount = page.placements.length;
    final imageCount = page.placedImages.length;

    // Mode A: single active bubble isolated between GPU-cached behind/front slices.
    if (selectedIndex != null &&
        selectedIndex! >= 0 &&
        selectedIndex! < bubbleCount &&
        selectedImageIndex == null &&
        (bubbleCount >= 2 || imageCount > 0)) {
      final sel = selectedIndex!;
      final behindEmpty = sel == 0 &&
          !page.placedImages.any(
            (img) => img.bubbleId == null && img.layer == PlacedImageLayer.behindBubbles,
          );
      final frontEmpty = sel + 1 >= bubbleCount &&
          !page.placedImages.any(
            (img) => img.bubbleId == null && img.layer == PlacedImageLayer.aboveBubbles,
          );
      final behind = behindEmpty
          ? _PageSliceSpec.empty
          : _buildSliceSpec(
              bubbleStart: 0,
              bubbleEnd: sel,
              behindImageStart: 0,
              behindImageEnd: imageCount,
              aboveImageStart: 0,
              aboveImageEnd: 0,
            );
      final front = frontEmpty
          ? _PageSliceSpec.empty
          : _buildSliceSpec(
              bubbleStart: sel + 1,
              bubbleEnd: bubbleCount,
              behindImageStart: 0,
              behindImageEnd: 0,
              aboveImageStart: 0,
              aboveImageEnd: imageCount,
            );
      return (active: true, behind: behind, front: front);
    }

    // Mode B: single active unbound sticker isolated from static bubbles & sibling stickers.
    if (selectedIndex == null &&
        selectedImageIndex != null &&
        selectedImageIndex! >= 0 &&
        selectedImageIndex! < imageCount &&
        page.placedImages[selectedImageIndex!].bubbleId == null &&
        (bubbleCount > 0 || imageCount >= 2)) {
      final selImg = selectedImageIndex!;
      final selLayer = page.placedImages[selImg].layer;
      if (selLayer == PlacedImageLayer.behindBubbles) {
        final hasBefore = page.placedImages
            .take(selImg)
            .any((img) => img.bubbleId == null && img.layer == PlacedImageLayer.behindBubbles);
        final behind = hasBefore
            ? _buildSliceSpec(
                bubbleStart: 0,
                bubbleEnd: 0,
                behindImageStart: 0,
                behindImageEnd: selImg,
                aboveImageStart: 0,
                aboveImageEnd: 0,
              )
            : _PageSliceSpec.empty;
        final front = _buildSliceSpec(
          bubbleStart: 0,
          bubbleEnd: bubbleCount,
          behindImageStart: selImg + 1,
          behindImageEnd: imageCount,
          aboveImageStart: 0,
          aboveImageEnd: imageCount,
        );
        return (active: true, behind: behind, front: front);
      } else {
        final behind = _buildSliceSpec(
          bubbleStart: 0,
          bubbleEnd: bubbleCount,
          behindImageStart: 0,
          behindImageEnd: imageCount,
          aboveImageStart: 0,
          aboveImageEnd: selImg,
        );
        final hasAfter = page.placedImages
            .skip(selImg + 1)
            .any((img) => img.bubbleId == null && img.layer == PlacedImageLayer.aboveBubbles);
        final front = hasAfter
            ? _buildSliceSpec(
                bubbleStart: 0,
                bubbleEnd: 0,
                behindImageStart: 0,
                behindImageEnd: 0,
                aboveImageStart: selImg + 1,
                aboveImageEnd: imageCount,
              )
            : _PageSliceSpec.empty;
        return (active: true, behind: behind, front: front);
      }
    }

    return (active: false, behind: _PageSliceSpec.empty, front: _PageSliceSpec.empty);
  }

  _PageSliceSpec _buildSliceSpec({
    required int bubbleStart,
    required int bubbleEnd,
    required int behindImageStart,
    required int behindImageEnd,
    required int aboveImageStart,
    required int aboveImageEnd,
  }) {
    final sig = _sliceSignature(
      bubbleStart: bubbleStart,
      bubbleEnd: bubbleEnd,
      behindImageStart: behindImageStart,
      behindImageEnd: behindImageEnd,
      aboveImageStart: aboveImageStart,
      aboveImageEnd: aboveImageEnd,
    );
    return _PageSliceSpec(
      isEmpty: false,
      bubbleStart: bubbleStart,
      bubbleEnd: bubbleEnd,
      behindImageStart: behindImageStart,
      behindImageEnd: behindImageEnd,
      aboveImageStart: aboveImageStart,
      aboveImageEnd: aboveImageEnd,
      signature: sig,
    );
  }

  void _paintSlice(Canvas canvas, double sx, double sy, _PageSliceSpec slice) {
    if (slice.behindImageEnd > slice.behindImageStart) {
      _drawPlacedImagesRange(
        canvas,
        sx,
        sy,
        PlacedImageLayer.behindBubbles,
        slice.behindImageStart,
        slice.behindImageEnd,
      );
    }
    for (var i = slice.bubbleStart; i < slice.bubbleEnd; i++) {
      final bubble = page.placements[i];
      final rect = Rect.fromLTWH(
        bubble.x * sx,
        bubble.y * sy,
        bubble.width * sx,
        bubble.height * sy,
      );
      _drawBubble(canvas, rect, bubble, sx, sy, false, i);
    }
    if (slice.aboveImageEnd > slice.aboveImageStart) {
      _drawPlacedImagesRange(
        canvas,
        sx,
        sy,
        PlacedImageLayer.aboveBubbles,
        slice.aboveImageStart,
        slice.aboveImageEnd,
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final destination = Offset.zero & size;
    if (paintBackground) {
      final raster = sourceImage ?? page.image;
      final source = Rect.fromLTWH(
        0,
        0,
        raster.width.toDouble(),
        raster.height.toDouble(),
      );
      canvas.drawImageRect(
        raster,
        source,
        destination,
        Paint()..filterQuality = FilterQuality.high,
      );
    }
    if (!showBubbles) return;
    if (_textCache.length > page.placements.length) {
      final activeKeys = <String>{
        for (var i = 0; i < page.placements.length; i++)
          page.placements[i].caption.bubbleId.isNotEmpty
              ? page.placements[i].caption.bubbleId
              : '#$i',
      };
      final staleKeys = _textCache.keys
          .where((k) => !activeKeys.contains(k))
          .toList(growable: false);
      for (final key in staleKeys) {
        _textCache.remove(key)?.layout.dispose();
      }
    }
    final sx = size.width / page.originalWidth;
    final sy = size.height / page.originalHeight;
    canvas.save();
    // Fixed-size text may cross its own editing rectangle, never the page.
    canvas.clipRect(destination);
    if (_delegatedStaticLayers) {
      _releaseStaticPictures();
      if (selectedIndex != null &&
          selectedIndex! >= 0 &&
          selectedIndex! < page.placements.length &&
          selectedImageIndex == null) {
        final sel = selectedIndex!;
        final activeBubble = page.placements[sel];
        final activeRect = Rect.fromLTWH(
          activeBubble.x * sx,
          activeBubble.y * sy,
          activeBubble.width * sx,
          activeBubble.height * sy,
        );
        _drawBubble(canvas, activeRect, activeBubble, sx, sy, true, sel);
      } else if (selectedImageIndex != null &&
          selectedImageIndex! >= 0 &&
          selectedImageIndex! < page.placedImages.length) {
        final selImg = selectedImageIndex!;
        _drawPlacedImage(canvas, page.placedImages[selImg], selImg, sx, sy);
      }
      canvas.restore();
      return;
    }

    final canUseStaticLayerCache = !paintBackground &&
        selectedIndex != null &&
        selectedIndex! >= 0 &&
        selectedIndex! < page.placements.length &&
        page.placements.length >= 2 &&
        selectedImageIndex == null;

    if (canUseStaticLayerCache) {
      final sel = selectedIndex!;
      final behindSig = Object.hash(
        size.width,
        size.height,
        _sliceSignature(
          bubbleStart: 0,
          bubbleEnd: sel,
          behindImageStart: 0,
          behindImageEnd: page.placedImages.length,
          aboveImageStart: 0,
          aboveImageEnd: 0,
        ),
      );
      if (_staticBehindPicture == null || _staticBehindSignature != behindSig) {
        _staticBehindPicture?.dispose();
        final rec = ui.PictureRecorder();
        final c = Canvas(rec, destination);
        _drawPlacedImages(c, sx, sy, PlacedImageLayer.behindBubbles);
        for (var i = 0; i < sel; i++) {
          final bubble = page.placements[i];
          final rect = Rect.fromLTWH(
            bubble.x * sx,
            bubble.y * sy,
            bubble.width * sx,
            bubble.height * sy,
          );
          _drawBubble(c, rect, bubble, sx, sy, false, i);
        }
        _staticBehindPicture = rec.endRecording();
        _staticBehindSignature = behindSig;
      }
      canvas.drawPicture(_staticBehindPicture!);

      final activeBubble = page.placements[sel];
      final activeRect = Rect.fromLTWH(
        activeBubble.x * sx,
        activeBubble.y * sy,
        activeBubble.width * sx,
        activeBubble.height * sy,
      );
      _drawBubble(canvas, activeRect, activeBubble, sx, sy, true, sel);

      final frontSig = Object.hash(
        size.width,
        size.height,
        _sliceSignature(
          bubbleStart: sel + 1,
          bubbleEnd: page.placements.length,
          behindImageStart: 0,
          behindImageEnd: 0,
          aboveImageStart: 0,
          aboveImageEnd: page.placedImages.length,
        ),
      );
      if (_staticFrontPicture == null || _staticFrontSignature != frontSig) {
        _staticFrontPicture?.dispose();
        final rec = ui.PictureRecorder();
        final c = Canvas(rec, destination);
        for (var i = sel + 1; i < page.placements.length; i++) {
          final bubble = page.placements[i];
          final rect = Rect.fromLTWH(
            bubble.x * sx,
            bubble.y * sy,
            bubble.width * sx,
            bubble.height * sy,
          );
          _drawBubble(c, rect, bubble, sx, sy, false, i);
        }
        _drawPlacedImages(c, sx, sy, PlacedImageLayer.aboveBubbles);
        _staticFrontPicture = rec.endRecording();
        _staticFrontSignature = frontSig;
      }
      canvas.drawPicture(_staticFrontPicture!);
    } else {
      _releaseStaticPictures();
      _drawPlacedImages(
        canvas,
        sx,
        sy,
        PlacedImageLayer.behindBubbles,
      );
      for (var i = 0; i < page.placements.length; i++) {
        final bubble = page.placements[i];
        final rect = Rect.fromLTWH(
          bubble.x * sx,
          bubble.y * sy,
          bubble.width * sx,
          bubble.height * sy,
        );
        _drawBubble(canvas, rect, bubble, sx, sy, selectedIndex == i, i);
      }
      _drawPlacedImages(
        canvas,
        sx,
        sy,
        PlacedImageLayer.aboveBubbles,
      );
    }
    canvas.restore();
    if (!_delegatedStaticLayers) {
      paintSelectionOverlay(canvas, size);
    }
  }

  int _sliceSignature({
    required int bubbleStart,
    required int bubbleEnd,
    required int behindImageStart,
    required int behindImageEnd,
    required int aboveImageStart,
    required int aboveImageEnd,
  }) {
    Set<String>? sliceBubbleIds;
    if (page.placedImages.isNotEmpty && bubbleEnd > bubbleStart) {
      sliceBubbleIds = <String>{
        for (var i = bubbleStart; i < bubbleEnd; i++)
          if (page.placements[i].caption.bubbleId.isNotEmpty)
            page.placements[i].caption.bubbleId,
      };
    }
    return Object.hashAll([
      page.pageId,
      page.originalWidth,
      page.originalHeight,
      bubbleStart,
      bubbleEnd,
      behindImageStart,
      behindImageEnd,
      aboveImageStart,
      aboveImageEnd,
      _customBubbleRevision,
      _customTailRevision,
      for (var i = bubbleStart; i < bubbleEnd; i++) ...[
        page.placements[i].caption.bubbleId,
        page.placements[i].caption.text,
        page.placements[i].x,
        page.placements[i].y,
        page.placements[i].width,
        page.placements[i].height,
        page.placements[i].shape,
        page.placements[i].tailDirection,
        page.placements[i].tailStyle,
        page.placements[i].customTailStyleId != null,
        page.placements[i].customTailStyleId ?? '',
        page.placements[i].tailLength,
        page.placements[i].tailTipOffsetX != null,
        page.placements[i].tailTipOffsetX ?? 0.0,
        page.placements[i].tailTipOffsetY != null,
        page.placements[i].tailTipOffsetY ?? 0.0,
        page.placements[i].tailBaseAngle != null,
        page.placements[i].tailBaseAngle ?? 0.0,
        page.placements[i].tailBend,
        page.placements[i].tailWidth,
        page.placements[i].hasExplicitTailLength,
        page.placements[i].hasExplicitTailBend,
        page.placements[i].hasExplicitTailWidth,
        page.placements[i].customBubbleStyleId != null,
        page.placements[i].customBubbleStyleId ?? '',
        page.placements[i].fontSize,
        page.placements[i].textSizeMode,
        page.placements[i].textStrokeWidth,
        page.placements[i].textStrokeColorValue,
        page.placements[i].letterSpacing,
        page.placements[i].textAlign,
        page.placements[i].fontAssetId != null,
        page.placements[i].fontAssetId ?? '',
        page.placements[i].lineHeight,
        page.placements[i].strokeWidth,
        page.placements[i].fillOpacity,
        page.placements[i].fontFamily,
        page.placements[i].fontColorValue,
      ],
      for (var idx = 0; idx < page.placedImages.length; idx++)
        if (_imageBelongsToSlice(
          idx,
          page.placedImages[idx],
          behindImageStart: behindImageStart,
          behindImageEnd: behindImageEnd,
          aboveImageStart: aboveImageStart,
          aboveImageEnd: aboveImageEnd,
          sliceBubbleIds: sliceBubbleIds,
        )) ...[
          page.placedImages[idx].id,
          page.placedImages[idx].image,
          page.placedImages[idx].x,
          page.placedImages[idx].y,
          page.placedImages[idx].width,
          page.placedImages[idx].height,
          page.placedImages[idx].rotation,
          page.placedImages[idx].opacity,
          page.placedImages[idx].fit,
          page.placedImages[idx].cropX,
          page.placedImages[idx].cropY,
          page.placedImages[idx].layer,
          page.placedImages[idx].bubbleId != null,
          page.placedImages[idx].bubbleId ?? '',
          selectedImageIndex == idx,
        ],
    ]);
  }

  bool _imageBelongsToSlice(
    int index,
    PlacedImage image, {
    required int behindImageStart,
    required int behindImageEnd,
    required int aboveImageStart,
    required int aboveImageEnd,
    required Set<String>? sliceBubbleIds,
  }) {
    if (image.bubbleId != null) {
      return sliceBubbleIds != null && sliceBubbleIds.contains(image.bubbleId);
    }
    if (image.layer == PlacedImageLayer.behindBubbles) {
      return index >= behindImageStart && index < behindImageEnd;
    }
    return index >= aboveImageStart && index < aboveImageEnd;
  }

  void _drawPlacedImages(
    Canvas canvas,
    double sx,
    double sy,
    PlacedImageLayer layer,
  ) =>
      _drawPlacedImagesRange(
        canvas,
        sx,
        sy,
        layer,
        0,
        page.placedImages.length,
      );

  void _drawPlacedImagesRange(
    Canvas canvas,
    double sx,
    double sy,
    PlacedImageLayer layer,
    int startIndex,
    int endIndex,
  ) {
    final safeStart = startIndex.clamp(0, page.placedImages.length);
    final safeEnd = endIndex.clamp(safeStart, page.placedImages.length);
    for (var index = safeStart; index < safeEnd; index++) {
      final image = page.placedImages[index];
      if (image.layer != layer || image.bubbleId != null) continue;
      _drawPlacedImage(canvas, image, index, sx, sy);
    }
  }

  void _drawPlacedImage(
    Canvas canvas,
    PlacedImage image,
    int index,
    double sx,
    double sy, {
    Path? clipPath,
  }) {
    final rect = Rect.fromLTWH(
      image.x * sx,
      image.y * sy,
      image.width * sx,
      image.height * sy,
    );
    canvas.save();
    if (clipPath != null) canvas.clipPath(clipPath);
    canvas.translate(rect.center.dx, rect.center.dy);
    canvas.rotate(image.rotation);
    canvas.translate(-rect.center.dx, -rect.center.dy);
    final source = _placedImageSourceRect(image);
    var destination = rect;
    if (image.fit == PlacedImageFit.contain &&
        source.height > 0 &&
        rect.height > 0) {
      final sourceRatio = source.width / source.height;
      final targetRatio = rect.width / rect.height;
      destination = sourceRatio > targetRatio
          ? Rect.fromCenter(
              center: rect.center,
              width: rect.width,
              height: rect.width / sourceRatio,
            )
          : Rect.fromCenter(
              center: rect.center,
              width: rect.height * sourceRatio,
              height: rect.height,
            );
    }
    canvas.drawImageRect(
      image.image,
      source,
      destination,
      Paint()
        ..filterQuality =
            paintBackground ? FilterQuality.high : FilterQuality.medium
        ..color = Colors.white.withOpacity(image.opacity.clamp(0, 1)),
    );
    canvas.restore();
  }

  void _drawBoundImages(
    Canvas canvas,
    BubblePlacement bubble,
    Rect bubbleRect,
    double sx,
    double sy,
    PlacedImageLayer layer,
  ) {
    if (page.placedImages.isEmpty) return;
    final bubbleId = bubble.caption.bubbleId;
    var hasBound = false;
    for (final image in page.placedImages) {
      if (image.bubbleId == bubbleId && image.layer == layer) {
        hasBound = true;
        break;
      }
    }
    if (!hasBound) return;
    final rawOutline = bubble.shape == BubbleShape.plainText
        ? (Path()
          ..addRect(
              Rect.fromLTWH(bubble.x, bubble.y, bubble.width, bubble.height)))
        : bubbleOutlinePath(
            Rect.fromLTWH(bubble.x, bubble.y, bubble.width, bubble.height),
            bubble,
          );
    final effectiveOutline = rawOutline.getBounds().isEmpty
        ? (Path()
          ..addRect(
              Rect.fromLTWH(bubble.x, bubble.y, bubble.width, bubble.height)))
        : rawOutline;
    final clip = effectiveOutline.transform(Float64List.fromList([
      sx,
      0,
      0,
      0,
      0,
      sy,
      0,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      0,
      1,
    ]));
    for (var index = 0; index < page.placedImages.length; index++) {
      final image = page.placedImages[index];
      if (image.bubbleId != bubble.caption.bubbleId || image.layer != layer) {
        continue;
      }
      _drawPlacedImage(canvas, image, index, sx, sy, clipPath: clip);
    }
  }

  Rect _placedImageSourceRect(PlacedImage image) {
    final rasterWidth = image.image.width.toDouble();
    final rasterHeight = image.image.height.toDouble();
    if (image.fit == PlacedImageFit.contain) {
      return Rect.fromLTWH(0, 0, rasterWidth, rasterHeight);
    }
    final targetRatio = image.width / image.height;
    final sourceRatio = rasterWidth / rasterHeight;
    if (sourceRatio > targetRatio) {
      final width = rasterHeight * targetRatio;
      final left = (rasterWidth - width) * image.cropX;
      return Rect.fromLTWH(left, 0, width, rasterHeight);
    }
    final height = rasterWidth / targetRatio;
    final top = (rasterHeight - height) * image.cropY;
    return Rect.fromLTWH(0, top, rasterWidth, height);
  }

  void _drawImageSelection(Canvas canvas, Rect rect, double rotation) {
    canvas.save();
    canvas.translate(rect.center.dx, rect.center.dy);
    canvas.rotate(rotation);
    canvas.translate(-rect.center.dx, -rect.center.dy);
    final outline = Paint()
      ..color = const Color(0xffe94d72)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(rect.inflate(5), outline);
    final handlePaint = Paint()..color = Colors.white;
    for (final point in bubbleResizeHandles(rect)) {
      final handle = Rect.fromCenter(center: point, width: 10, height: 10);
      canvas.drawRect(handle, handlePaint);
      canvas.drawRect(handle, outline);
    }
    final rotationStart = Offset(rect.center.dx, rect.top - 5);
    final rotationHandle = Offset(rect.center.dx, rect.top - 30);
    canvas.drawLine(rotationStart, rotationHandle, outline);
    canvas.drawCircle(rotationHandle, 6, handlePaint);
    canvas.drawCircle(rotationHandle, 6, outline);
    canvas.restore();
  }

  void _drawBubble(
    Canvas canvas,
    Rect rect,
    BubblePlacement bubble,
    double sx,
    double sy,
    bool selected,
    int bubbleIndex,
  ) {
    final sourceRect =
        Rect.fromLTWH(bubble.x, bubble.y, bubble.width, bubble.height);
    canvas.save();
    canvas.scale(sx, sy);
    _paintBubbleBody(
      canvas,
      sourceRect,
      bubble,
      imageFilterQuality:
          paintBackground ? FilterQuality.high : FilterQuality.medium,
    );
    canvas.restore();

    _drawBoundImages(
      canvas,
      bubble,
      rect,
      sx,
      sy,
      PlacedImageLayer.behindBubbles,
    );

    final effectiveColor = TextLayoutService.effectiveTextColorFor(bubble);
    final textSignature = Object.hash(
      bubble.caption.text,
      bubble.fontSize,
      bubble.fontFamily,
      effectiveColor.toARGB32(),
      bubble.lineHeight,
      bubble.shape,
      bubble.customBubbleStyleId != null,
      bubble.customBubbleStyleId ?? '',
      bubble.shape == BubbleShape.custom ? _customBubbleRevision : 0,
      bubble.width,
      bubble.height,
      bubble.textSizeMode,
      bubble.textStrokeWidth,
      bubble.textStrokeColorValue,
      bubble.letterSpacing,
      bubble.textAlign,
      bubble.fontAssetId != null,
      bubble.fontAssetId ?? '',
    );
    final cacheKey = bubble.caption.bubbleId.isNotEmpty
        ? bubble.caption.bubbleId
        : '#$bubbleIndex';
    final cached = _textCache[cacheKey];
    late final TextLayoutResult layout;
    if (cached != null && cached.signature == textSignature) {
      layout = cached.layout;
    } else {
      cached?.layout.dispose();
      layout = const TextLayoutService().layout(bubble);
      _textCache[cacheKey] = (
        signature: textSignature,
        layout: layout,
      );
    }
    canvas.save();
    canvas.scale(sx, sy);
    layout.paint(canvas, Offset(bubble.x, bubble.y));
    canvas.restore();
    _drawBoundImages(
      canvas,
      bubble,
      rect,
      sx,
      sy,
      PlacedImageLayer.aboveBubbles,
    );
  }

  /// Paints active bubble / sticker selection chrome, resize squares,
  /// rotation handle, and tail control handles unclipped on top of all layers.
  void paintSelectionOverlay(Canvas canvas, Size size) {
    if (!showBubbles || size.isEmpty) return;
    final sx = size.width / page.originalWidth;
    final sy = size.height / page.originalHeight;
    if (selectedImageIndex != null &&
        selectedImageIndex! >= 0 &&
        selectedImageIndex! < page.placedImages.length) {
      final image = page.placedImages[selectedImageIndex!];
      final rect = Rect.fromLTWH(
        image.x * sx,
        image.y * sy,
        image.width * sx,
        image.height * sy,
      );
      _drawImageSelection(canvas, rect, image.rotation);
      return;
    }
    if (selectedIndex == null ||
        selectedIndex! < 0 ||
        selectedIndex! >= page.placements.length) {
      return;
    }
    final bubble = page.placements[selectedIndex!];
    final rect = Rect.fromLTWH(
      bubble.x * sx,
      bubble.y * sy,
      bubble.width * sx,
      bubble.height * sy,
    );
    final sourceRect =
        Rect.fromLTWH(bubble.x, bubble.y, bubble.width, bubble.height);
    if (true) {
      final customStyle = bubble.shape == BubbleShape.custom
          ? CustomBubbleLibrary.instance.styleFor(bubble.customBubbleStyleId)
          : null;
      final resolvedTail = effectiveTailStyle(
        bubble.shape,
        bubble.tailStyle,
        customStyle: customStyle,
      );
      final showTailHandles = tailEditMode &&
          resolvedTail != TailStyle.none &&
          bubble.shape != BubbleShape.plainText;

      if (!showTailHandles) {
        // Normal Box Mode: crisp pink frame + 8 resize squares only (no tail clutter).
        canvas.drawRect(
          rect.inflate(5),
          Paint()
            ..color = const Color(0xffe94d72)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
        final handlePaint = Paint()
          ..color = Colors.white
          ..style = PaintingStyle.fill;
        final handleStroke = Paint()
          ..color = const Color(0xffe94d72)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2;
        for (final point in bubbleResizeHandles(rect)) {
          final handle = Rect.fromCenter(center: point, width: 10, height: 10);
          canvas.drawRect(handle, handlePaint);
          canvas.drawRect(handle, handleStroke);
        }
      } else {
        // Tail Edit Mode: subtle sky-blue reference rect (NO resize squares)
        // + high-freedom interactive tail handles (Tip / Bend / Base).
        const teal = Color(0xff0284c7);
        const tealSoft = Color(0xff38bdf8);
        const amber = Color(0xfff59e0b);

        canvas.drawRect(
          rect.inflate(4),
          Paint()
            ..color = const Color(0x660284c7)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4,
        );

        final ctrl = bubbleTailControlGeometry(
          sourceRect,
          bubble,
          resolvedTail: resolvedTail,
        );
        final resolvedCustomTailId =
            effectiveCustomTailStyleId(bubble, customStyle: customStyle);
        final activeCustomTail = resolvedTail == TailStyle.custom
            ? CustomTailLibrary.instance.styleFor(resolvedCustomTailId)
            : null;
        final isImageTail = activeCustomTail?.kind == CustomTailKind.image;
        Offset toScreen(Offset p) => Offset(p.dx * sx, p.dy * sy);
        final basePt = toScreen(ctrl.baseEdgePoint);
        final bendCtrlPt = toScreen(ctrl.bendControl);
        final bendPt = toScreen(ctrl.bendHandle);
        final tipPt = toScreen(ctrl.tip);

        // Lightweight analytical dashed spine guide (avoids per-frame computeMetrics)
        final guidePaint = Paint()
          ..color = tealSoft.withOpacity(.76)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.7
          ..strokeCap = StrokeCap.round
          ..isAntiAlias = true;
        final approxLen = (bendCtrlPt - basePt).distance + (tipPt - bendCtrlPt).distance;
        final dashCount = (approxLen / 9.0).ceil().clamp(2, 32);
        final dashedGuide = Path();
        Offset evalSpine(double t) {
          final u = 1.0 - t;
          return Offset(
            u * u * basePt.dx + 2 * u * t * bendCtrlPt.dx + t * t * tipPt.dx,
            u * u * basePt.dy + 2 * u * t * bendCtrlPt.dy + t * t * tipPt.dy,
          );
        }
        for (var d = 0; d < dashCount; d++) {
          final t0 = d / dashCount;
          final t1 = math.min(1.0, (d + 0.56) / dashCount);
          final p0 = evalSpine(t0);
          final p1 = evalSpine(t1);
          dashedGuide
            ..moveTo(p0.dx, p0.dy)
            ..lineTo(p1.dx, p1.dy);
        }
        canvas.drawPath(dashedGuide, guidePaint);

        // Base anchor dot (drag 360° around bubble perimeter)
        canvas.drawCircle(
          basePt,
          5.2,
          Paint()
            ..color = Colors.white
            ..isAntiAlias = true,
        );
        canvas.drawCircle(
          basePt,
          5.2,
          Paint()
            ..color = teal
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.1
            ..isAntiAlias = true,
        );

        // Mid-spine bend dot (drag to curve left/right/straight; hidden for non-bending PNG image tails)
        if (!isImageTail && (tipPt - basePt).distance >= 26.0) {
          canvas.drawCircle(
            bendPt,
            5.4,
            Paint()
              ..color = Colors.white
              ..isAntiAlias = true,
          );
          canvas.drawCircle(
            bendPt,
            5.4,
            Paint()
              ..color = amber
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.2
              ..isAntiAlias = true,
          );
        }

        // Primary Tip Diamond Handle (drag 360° anywhere, double-click to reset)
        const dSize = 7.6;
        final diamond = Path()
          ..moveTo(tipPt.dx, tipPt.dy - dSize)
          ..lineTo(tipPt.dx + dSize, tipPt.dy)
          ..lineTo(tipPt.dx, tipPt.dy + dSize)
          ..lineTo(tipPt.dx - dSize, tipPt.dy)
          ..close();
        canvas.drawPath(
          diamond,
          Paint()
            ..color = teal.withOpacity(.22)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 5.0
            ..strokeJoin = StrokeJoin.round
            ..isAntiAlias = true,
        );
        canvas.drawPath(
          diamond,
          Paint()
            ..color = teal
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
        canvas.drawPath(
          diamond,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0
            ..isAntiAlias = true,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant PagePainter oldDelegate) =>
      paintBackground != oldDelegate.paintBackground ||
      page.pageId != oldDelegate.page.pageId ||
      !identical(page.image, oldDelegate.page.image) ||
      !identical(sourceImage, oldDelegate.sourceImage) ||
      selectedIndex != oldDelegate.selectedIndex ||
      selectedImageIndex != oldDelegate.selectedImageIndex ||
      showBubbles != oldDelegate.showBubbles ||
      tailEditMode != oldDelegate.tailEditMode ||
      _placementCount != oldDelegate._placementCount ||
      _placedImageCount != oldDelegate._placedImageCount ||
      _customBubbleRevision != oldDelegate._customBubbleRevision ||
      _customTailRevision != oldDelegate._customTailRevision ||
      _paintSignature != oldDelegate._paintSignature;
}
