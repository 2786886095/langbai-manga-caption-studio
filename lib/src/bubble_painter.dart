import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'models.dart';
import 'text_layout_service.dart';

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

BubbleTailGeometry bubbleTailGeometry(Rect rect, BubblePlacement bubble) {
  final shortest = math.max(1.0, rect.shortestSide);
  // Measure the visible part from the bubble boundary instead of scaling an
  // indirect diagonal vector. This keeps ordinary tails clearly readable
  // while still making an extremely stretched bubble depend only on its short
  // side. The visible reach therefore never collapses into a 3-7px nub and
  // never grows into the long spikes produced by the old long-side formula.
  final visibleReach = (shortest * .18).clamp(10.0, 24.0);
  final inset = math.min(
    rect.height * .42,
    (shortest * .13).clamp(3.0, 14.0),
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
  final desiredHalfBase = (shortest * .075).clamp(4.0, 11.0);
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

bool bubbleHasPointer(BubbleShape shape) => switch (shape) {
      BubbleShape.ellipse ||
      BubbleShape.thought ||
      BubbleShape.whisper ||
      BubbleShape.wavy ||
      BubbleShape.shout ||
      BubbleShape.gloom ||
      BubbleShape.electric =>
        true,
      BubbleShape.rounded ||
      BubbleShape.plainText ||
      BubbleShape.softGlow ||
      BubbleShape.flash =>
        false,
    };

/// Shapes whose tail is joined via boolean union (shout builds its pointer
/// natively inside one single continuous burst ring with zero seam).
bool _usesUnionTailPath(BubbleShape shape) => switch (shape) {
      BubbleShape.ellipse ||
      BubbleShape.whisper ||
      BubbleShape.wavy ||
      BubbleShape.gloom ||
      BubbleShape.electric =>
        true,
      _ => false,
    };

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
  TailDirection? direction,
) {
  if (direction == null) return 0.0;
  final anchor = _tailCornerAnchor(rect, direction);
  final a1 = math.atan2(point.dy - rect.center.dy, point.dx - rect.center.dx);
  final a2 = math.atan2(anchor.dy - rect.center.dy, anchor.dx - rect.center.dx);
  var diff = (a1 - a2).abs();
  if (diff > math.pi) diff = math.pi * 2 - diff;
  const halfWindow = 0.44;
  if (diff >= halfWindow) return 0.0;
  final t = 1.0 - diff / halfWindow;
  return t * t * (3.0 - 2.0 * t);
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

Path _styledTailPath(
  Rect rect,
  TailDirection direction,
  BubbleShape shape,
) {
  final shortest = math.max(1.0, rect.shortestSide);
  final pointsDown =
      direction == TailDirection.downLeft || direction == TailDirection.downRight;
  final pointsRight =
      direction == TailDirection.upRight || direction == TailDirection.downRight;
  final signX = pointsRight ? 1.0 : -1.0;
  final signY = pointsDown ? 1.0 : -1.0;

  if (shape == BubbleShape.wavy) {
    final tail = bubbleTailGeometry(
      rect,
      BubblePlacement(
        caption: const CaptionLine(speaker: '', text: ''),
        x: rect.left,
        y: rect.top,
        width: rect.width,
        height: rect.height,
        tailDirection: direction,
      ),
    );
    final reach = (shortest * .23).clamp(12.0, 28.0);
    final baseMid = Offset.lerp(tail.start, tail.end, .5)!;
    final tip = Offset(
      baseMid.dx + signX * reach * .64,
      pointsDown ? rect.bottom + reach : rect.top - reach,
    );
    final wiggle = (shortest * .048).clamp(2.8, 7.5);
    final s1 = Offset.lerp(tail.start, tip, .34)! + Offset(-signX * wiggle, 0);
    final s2 = Offset.lerp(tail.start, tip, .70)! + Offset(signX * wiggle * .85, 0);
    final e1 = Offset.lerp(tail.end, tip, .70)! + Offset(signX * wiggle * .75, 0);
    final e2 = Offset.lerp(tail.end, tip, .34)! + Offset(-signX * wiggle * .75, 0);
    return Path()
      ..moveTo(tail.start.dx, tail.start.dy)
      ..cubicTo(s1.dx, s1.dy, s2.dx, s2.dy, tip.dx, tip.dy)
      ..cubicTo(e1.dx, e1.dy, e2.dx, e2.dy, tail.end.dx, tail.end.dy)
      ..close();
  }

  if (shape == BubbleShape.gloom) {
    // Sleek, menacing dark-bubble pointer tapering cleanly to a sharp tip.
    final reach = (shortest * .24).clamp(12.0, 32.0);
    final inset = math.min(rect.height * .40, (shortest * .16).clamp(4.0, 18.0));
    final halfBase = math.min(
      rect.width * .15,
      (shortest * .085).clamp(4.5, 13.0),
    );
    final anchorX = rect.center.dx + signX * rect.width * .21;
    final baseY = pointsDown ? rect.bottom - inset : rect.top + inset;
    final tip = Offset(
      anchorX + signX * reach * .52,
      pointsDown ? rect.bottom + reach : rect.top - reach,
    );
    final start = Offset(anchorX - halfBase, baseY);
    final end = Offset(anchorX + halfBase, baseY);
    final c1 = Offset.lerp(start, tip, .58)!;
    final c2 = Offset.lerp(tip, end, .42)!;
    return Path()
      ..moveTo(start.dx, start.dy)
      ..quadraticBezierTo(c1.dx, c1.dy, tip.dx, tip.dy)
      ..quadraticBezierTo(c2.dx, c2.dy, end.dx, end.dy)
      ..close();
  }

  if (shape == BubbleShape.electric) {
    // Classic clean manga Z-bolt lightning tail for phone / radio / broadcast.
    final reach = (shortest * .35).clamp(17.0, 46.0);
    final chamfer = (shortest * .15).clamp(4.0, 22.0);
    final inset = math.min(rect.height * .34, (shortest * .10).clamp(3.0, 12.0));
    final maxOffset = math.max(2.0, rect.width / 2 - chamfer - shortest * .06);
    final anchorX = rect.center.dx + signX * maxOffset * .58;
    final baseY = pointsDown ? rect.bottom - inset : rect.top + inset;
    final edgeY = pointsDown ? rect.bottom : rect.top;
    final halfBase = math.min(
      maxOffset * .34,
      (shortest * .088).clamp(4.5, 13.5),
    );

    final outerBase = Offset(anchorX + signX * halfBase, baseY);
    final outerKnee1 = Offset(
      anchorX + signX * (halfBase * .65 + reach * .54),
      edgeY + signY * reach * .40,
    );
    final outerKnee2 = Offset(
      anchorX + signX * (reach * .28),
      edgeY + signY * reach * .45,
    );
    final tip = Offset(
      anchorX + signX * reach * .98,
      edgeY + signY * reach,
    );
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

  final protrusionMax = (shortest * .115).clamp(3.0, 22.0);
  final inset = math.min(protrusionMax, shortest * .20);
  final inner = rect.deflate(inset);
  if (inner.width <= 3 || inner.height <= 3) {
    return Path()..addOval(rect);
  }

  final orbit = _ClosedOrbit.forRect(inner, pillAspectThreshold: 1.65);
  final targetLobeSpan = (shortest * .34).clamp(16.0, 56.0);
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
}) {
  final anchor = Offset.lerp(tail.start, tail.end, .5)!;
  final delta = tail.tip - anchor;
  if (delta.distance < .001) return const [];
  final direction = delta / delta.distance;
  final path = cloudPath ?? _thoughtCloudPath(rect);
  final maxProbe = math.max(rect.width, rect.height) * .75;
  final edge = _findPathExitPoint(path, anchor, direction, maxProbe);

  final shortest = math.max(1.0, rect.shortestSide);
  final radii = [
    (shortest * .068).clamp(5.2, 14.0),
    (shortest * .045).clamp(3.6, 9.6),
    (shortest * .027).clamp(2.3, 6.0),
  ];
  final gap = (shortest * .026).clamp(2.2, 6.5);
  final perpSign = direction.dx >= 0 ? -1.0 : 1.0;
  final perp = Offset(-direction.dy * perpSign, direction.dx * perpSign);
  const curveOffsets = [0.0, 0.34, 0.92];

  final circles = <({Offset center, double radius})>[];
  var travel = gap * .65 + radii.first;
  for (var i = 0; i < radii.length; i++) {
    final radius = radii[i];
    if (i > 0) {
      travel += radii[i - 1] + radius + gap;
    }
    final center = edge +
        direction * travel +
        perp * (radii.first * curveOffsets[i]);
    circles.add((center: center, radius: radius));
  }
  return circles;
}

// ---------------------------------------------------------------------------
// 2. Classic Shonen Shout Burst (taut angular spikes + sleek blade pointer)
// ---------------------------------------------------------------------------

Path _shoutBurstPath(Rect rect, {TailDirection? tailDirection}) {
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
    (shortest * .168).clamp(6.0, 35.0),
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

    final tipInset = maxDepth * tipDepthPattern[i % tipDepthPattern.length];
    final valleyInset = maxDepth * valleyVarPattern[i % valleyVarPattern.length];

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
    final reach = (shortest * .27).clamp(14.0, 38.0);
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
Path _wavyBodyPath(Rect rect, {TailDirection? tailDirection}) {
  if (rect.isEmpty) return Path();
  final shortest = rect.shortestSide;
  if (shortest < 10) return Path()..addOval(rect);

  final amp = math.min(shortest * .085, (shortest * .050).clamp(2.5, 11.0));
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
    final tailDamp =
        1.0 - _tailAnchorProximity(rect, sample.point, tailDirection) * .88;
    final wobble = 0.72 * math.sin(theta * waveCount + 0.3) +
        0.28 * math.sin(theta * (waveCount ~/ 2 + 1) - 0.8);
    pts.add(sample.point + sample.normal * (amp * wobble * tailDamp));
  }
  return _smoothClosedPath(pts);
}

/// Slightly rough, ominous hand-inked organic silhouette for the dark-fill
/// negative/menace bubble.
Path _gloomBodyPath(Rect rect, {TailDirection? tailDirection}) {
  if (rect.isEmpty) return Path();
  final shortest = rect.shortestSide;
  if (shortest < 10) return Path()..addOval(rect);

  final amp = math.min(shortest * .055, (shortest * .032).clamp(1.6, 7.0));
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
    final tailDamp =
        1.0 - _tailAnchorProximity(rect, sample.point, tailDirection) * .80;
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
    (shortest * .16).clamp(3.0, 24.0),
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
Path _flashNeedlesPath(Rect rect, double strokeWidth, {bool isThumbnail = false}) {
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
    (shortest * .20).clamp(6.5, 44.0),
  );
  // Ultra-fine razor ink needles (much crisper than sparse thick black bars).
  final baseHalfWidth = isThumbnail
      ? (strokeWidth * .40).clamp(0.7, 3.0)
      : (strokeWidth * .28).clamp(0.45, 2.4);

  final path = Path();
  for (var i = 0; i < rayCount; i++) {
    final jitter = 0.28 * math.sin(i * 3.17 + 0.5);
    final f = (i + jitter) / rayCount;
    final sample = outerOrbit.sampleAtFraction(f);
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

Path _bubbleShapePath(
  Rect rect,
  BubbleShape shape, {
  TailDirection? tailDirection,
}) {
  switch (shape) {
    case BubbleShape.ellipse:
    case BubbleShape.whisper:
    case BubbleShape.flash:
    case BubbleShape.softGlow:
      return Path()..addOval(rect);
    case BubbleShape.rounded:
    case BubbleShape.plainText:
      return Path()..addRect(rect);
    case BubbleShape.shout:
      return _shoutBurstPath(rect, tailDirection: tailDirection);
    case BubbleShape.thought:
      return _thoughtCloudPath(rect);
    case BubbleShape.wavy:
      return _wavyBodyPath(rect, tailDirection: tailDirection);
    case BubbleShape.gloom:
      return _gloomBodyPath(rect, tailDirection: tailDirection);
    case BubbleShape.electric:
      return _electricBodyPath(rect);
  }
}

Path _safeUnion(Path body, Path tail) {
  try {
    final combined = Path.combine(PathOperation.union, body, tail);
    if (combined.computeMetrics().isNotEmpty) return combined;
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
  double,
  double,
  double,
  bool,
);

class _CachedBubbleGeometry {
  const _CachedBubbleGeometry({
    required this.outlinePath,
    required this.hitBounds,
    this.whisperDashPath,
    this.flashNeedlesPath,
    this.thoughtCircles = const [],
  });

  final Path outlinePath;
  final Rect hitBounds;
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
void debugClearBubbleGeometryCache() => _bubbleGeometryCache.clear();

_CachedBubbleGeometry _cachedBubbleGeometry({
  required double width,
  required double height,
  required BubbleShape shape,
  required TailDirection tailDirection,
  required double strokeWidth,
  required bool isThumbnail,
}) {
  final normalizedTail =
      bubbleHasPointer(shape) ? tailDirection : TailDirection.downRight;
  final strokeSensitive =
      shape == BubbleShape.whisper || shape == BubbleShape.flash;
  final normalizedStroke = strokeSensitive ? strokeWidth : 0.0;
  final normalizedThumb = strokeSensitive ? isThumbnail : false;
  final key = (
    shape,
    normalizedTail,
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
    strokeWidth: strokeWidth,
  );

  final outlinePath = _buildBubbleOutlinePath(localRect, localBubble);
  var hitBounds = outlinePath.getBounds();
  List<({Offset center, double radius})> thoughtCircles = const [];
  Path? whisperDashPath;
  Path? flashNeedlesPath;

  if (shape == BubbleShape.thought) {
    final tail = bubbleTailGeometry(localRect, localBubble);
    thoughtCircles = _thoughtTailCircles(
      localRect,
      tail,
      cloudPath: outlinePath,
    );
    for (final c in thoughtCircles) {
      hitBounds = hitBounds.expandToInclude(
        Rect.fromCircle(center: c.center, radius: c.radius),
      );
    }
  } else if (shape == BubbleShape.whisper && strokeWidth > 0) {
    final shortest = math.max(1.0, localRect.shortestSide);
    final fineWidth = math.max(
      0.9,
      strokeWidth * (isThumbnail ? .85 : .74),
    );
    final targetDash = (fineWidth * 2.8 + shortest * .025).clamp(5.0, 20.0);
    final targetGap = (fineWidth * 2.4 + shortest * .022).clamp(4.5, 18.0);
    final tail = bubbleTailGeometry(localRect, localBubble);
    whisperDashPath = _buildAlignedDashedPath(
      outlinePath,
      targetDash: targetDash,
      targetGap: targetGap,
      anchorPoint: tail.tip,
    );
  } else if (shape == BubbleShape.flash && strokeWidth > 0) {
    flashNeedlesPath = _flashNeedlesPath(
      localRect,
      strokeWidth,
      isThumbnail: isThumbnail,
    );
  }

  final entry = _CachedBubbleGeometry(
    outlinePath: outlinePath,
    hitBounds: hitBounds,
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

Path _buildBubbleOutlinePath(Rect rect, BubblePlacement bubble) {
  if (bubble.shape == BubbleShape.plainText) return Path();
  if (bubble.shape == BubbleShape.shout) {
    return _shoutBurstPath(rect, tailDirection: bubble.tailDirection);
  }
  final body = _bubbleShapePath(
    rect,
    bubble.shape,
    tailDirection: bubbleHasPointer(bubble.shape) ? bubble.tailDirection : null,
  );
  if (!_usesUnionTailPath(bubble.shape)) {
    return body;
  }
  final tail = bubble.shape == BubbleShape.ellipse ||
          bubble.shape == BubbleShape.whisper
      ? _bubbleTailPath(bubbleTailGeometry(rect, bubble))
      : _styledTailPath(rect, bubble.tailDirection, bubble.shape);
  return _safeUnion(body, tail);
}

Path bubbleOutlinePath(Rect rect, BubblePlacement bubble) {
  if (bubble.shape == BubbleShape.plainText) return Path();
  final geom = _cachedBubbleGeometry(
    width: rect.width,
    height: rect.height,
    shape: bubble.shape,
    tailDirection: bubble.tailDirection,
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
  // Fast O(1) padded bounding-box reject before touching any path geometry.
  // Thought tail dots can extend up to ~76px past the rect on tall bubbles.
  final margin = math.max(96.0, rect.shortestSide * 0.70);
  if (point.dx < rect.left - margin ||
      point.dx > rect.right + margin ||
      point.dy < rect.top - margin ||
      point.dy > rect.bottom + margin) {
    return false;
  }
  final localPoint = point - rect.topLeft;
  final geom = _cachedBubbleGeometry(
    width: rect.width,
    height: rect.height,
    shape: bubble.shape,
    tailDirection: bubble.tailDirection,
    strokeWidth: 0,
    isThumbnail: false,
  );
  if (!geom.hitBounds.contains(localPoint)) return false;
  if (geom.outlinePath.contains(localPoint)) return true;
  if (bubble.shape != BubbleShape.thought) return false;
  for (final circle in geom.thoughtCircles) {
    if ((localPoint - circle.center).distance <= circle.radius) return true;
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

  final localRect = Rect.fromLTWH(0, 0, sourceRect.width, sourceRect.height);
  final geom = _cachedBubbleGeometry(
    width: sourceRect.width,
    height: sourceRect.height,
    shape: bubble.shape,
    tailDirection: bubble.tailDirection,
    strokeWidth: strokeWidth,
    isThumbnail: isThumbnail,
  );

  canvas.save();
  canvas.translate(sourceRect.left, sourceRect.top);
  try {
    switch (bubble.shape) {
      case BubbleShape.plainText:
        return;

      case BubbleShape.ellipse:
        // Pure, crisp classic manga dialogue oval with seamless curved tail.
        final combined = geom.outlinePath;
        if (opacity > 0) canvas.drawPath(combined, fill);
        if (hasStroke) {
          canvas.drawPath(combined, makeStroke(join: StrokeJoin.round));
        }
        return;

      case BubbleShape.thought:
        // Pure snow-white plush hand-drawn cloud + curved trail of 3 crisp beads.
        final cloud = geom.outlinePath;
        final stroke = makeStroke(join: StrokeJoin.round, cap: StrokeCap.round);
        if (opacity > 0) canvas.drawPath(cloud, fill);
        if (hasStroke) canvas.drawPath(cloud, stroke);
        for (final circle in geom.thoughtCircles) {
          if (opacity > 0) {
            canvas.drawCircle(circle.center, circle.radius, fill);
          }
          if (hasStroke) {
            canvas.drawCircle(circle.center, circle.radius, stroke);
          }
        }
        return;

      case BubbleShape.whisper:
        // Clean, refined manga whisper: crisp white fill + pre-baked aligned
        // round-capped dashes cleanly closing the tail tip (zero per-frame
        // metric probing).
        final combined = geom.outlinePath;
        if (opacity > 0) canvas.drawPath(combined, fill);
        final dashPath = geom.whisperDashPath;
        if (hasStroke && dashPath != null) {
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
          canvas.drawPath(dashPath, whisperStroke);
        }
        return;

      case BubbleShape.softGlow:
        // Pure borderless feathered white glow (webtoon / shojo memory standard,
        // with zero noisy dotted outlines or plastic star stickers).
        final sigma = (shortest * .115).clamp(3.0, 24.0);
        final fillAlpha = fillColor.opacity * opacity;
        if (fillAlpha > 0) {
          final outerRect =
              localRect.deflate(math.min(shortest * .10, sigma * .32));
          canvas.drawOval(
            outerRect,
            Paint()
              ..color = fillColor.withOpacity(fillAlpha * .78)
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma),
          );
          final innerRect =
              localRect.deflate(math.min(shortest * .22, sigma * .78));
          canvas.drawOval(
            innerRect,
            Paint()
              ..color = fillColor.withOpacity(fillAlpha)
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma * .42),
          );
        }
        return;

      case BubbleShape.wavy:
        // Clean broad melting-wave trembling balloon + swaying S-tail.
        final combined = geom.outlinePath;
        if (opacity > 0) canvas.drawPath(combined, fill);
        if (hasStroke) {
          canvas.drawPath(combined, makeStroke(join: StrokeJoin.round));
        }
        return;

      case BubbleShape.shout:
        // Pure, bold shonen starburst with seamless integrated sharp pointer tail.
        final burst = geom.outlinePath;
        if (opacity > 0) canvas.drawPath(burst, fill);
        if (hasStroke) {
          canvas.drawPath(
            burst,
            makeStroke(
              width: strokeWidth * 1.08,
              join: StrokeJoin.miter,
              cap: StrokeCap.butt,
              miterLimit: 12,
            ),
          );
        }
        return;

      case BubbleShape.flash:
        // Authentic ultra-dense Japanese manga Uni-Flash (sea-urchin burst).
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
        return;

      case BubbleShape.gloom:
        // Classic manga / webtoon dark-fill ("negative") menace balloon:
        // deep charcoal ink fill + crisp outer white rim (keeps silhouette bold
        // over dark night panels) + hand-rough dark contour.
        final combined = geom.outlinePath;
        final darkFillColor = strokeColorOverride ?? const Color(0xff16171d);
        if (hasStroke) {
          // Outer white halo rim separates the dark balloon cleanly from any background.
          canvas.drawPath(
            combined,
            makeStroke(
              width: strokeWidth * (isThumbnail ? 2.1 : 1.9),
              color: Colors.white.withOpacity(math.max(.85, opacity)),
              join: StrokeJoin.round,
            ),
          );
        }
        if (opacity > 0) {
          canvas.drawPath(
            combined,
            Paint()
              ..color = darkFillColor.withOpacity(opacity)
              ..isAntiAlias = true,
          );
        }
        if (hasStroke) {
          canvas.drawPath(
            combined,
            makeStroke(
              width: math.max(1.0, strokeWidth * .85),
              color: darkFillColor,
              join: StrokeJoin.round,
            ),
          );
        }
        return;

      case BubbleShape.electric:
        // Pure, classic chamfered comms frame + bold Z-bolt lightning tail.
        final combined = geom.outlinePath;
        if (opacity > 0) canvas.drawPath(combined, fill);
        if (hasStroke) {
          canvas.drawPath(
            combined,
            makeStroke(join: StrokeJoin.miter, cap: StrokeCap.butt, miterLimit: 7),
          );
        }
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
        return;
    }
  } finally {
    canvas.restore();
  }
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
    final cycles = math.max(6, (total / rawCycle).round());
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
  const BubbleShapePreviewPainter({
    required this.shape,
    required this.strokeColor,
    required this.fillColor,
  });

  final BubbleShape shape;
  final Color strokeColor;
  final Color fillColor;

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
    final hasTail = bubbleHasPointer(shape);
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
      strokeWidth: strokeW,
      fillOpacity: shape == BubbleShape.softGlow ? 0.34 : 1.0,
    );

    _paintBubbleBody(
      canvas,
      rect,
      previewBubble,
      strokeColorOverride: strokeColor,
      fillColorOverride: shape == BubbleShape.softGlow
          ? strokeColor.withOpacity(.55)
          : fillColor,
      isThumbnail: true,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant BubbleShapePreviewPainter oldDelegate) =>
      shape != oldDelegate.shape ||
      strokeColor != oldDelegate.strokeColor ||
      fillColor != oldDelegate.fillColor;
}

/// Owns a preview painter's native paragraph cache across delegate replacement
/// and widget disposal. FontLoader changes invalidate metrics as well as pixels.
/// Exporters that paint without a widget must call PagePainter.releaseLayouts.
class ManagedPagePaint extends StatefulWidget {
  const ManagedPagePaint({
    super.key,
    required this.painter,
    this.size = Size.zero,
    this.isComplex = false,
    this.willChange = false,
    this.child,
  });

  final PagePainter painter;
  final Size size;
  final bool isComplex;
  final bool willChange;
  final Widget? child;

  @override
  State<ManagedPagePaint> createState() => _ManagedPagePaintState();
}

class _ManagedPagePaintState extends State<ManagedPagePaint> {
  @override
  void initState() {
    super.initState();
    PaintingBinding.instance.systemFonts.addListener(_fontsChanged);
  }

  void _fontsChanged() => widget.painter.invalidateLayouts();

  @override
  void didUpdateWidget(covariant ManagedPagePaint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.painter, widget.painter)) {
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
    widget.painter.releaseLayouts();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: widget.painter,
        size: widget.size,
        isComplex: widget.isComplex,
        willChange: widget.willChange,
        child: widget.child,
      );
}

class PagePainter extends CustomPainter {
  PagePainter({
    required this.page,
    this.selectedIndex,
    this.selectedImageIndex,
    this.showBubbles = true,
    this.paintBackground = true,
    this.sourceImage,
    super.repaint,
  })  : _placementCount = page.placements.length,
        _placedImageCount = page.placedImages.length,
        _paintSignature = Object.hashAll([
          paintBackground,
          page.pageId,
          page.image,
          sourceImage,
          selectedIndex == null ? 0 : selectedIndex + 1,
          selectedImageIndex == null ? 0 : selectedImageIndex + 1,
          showBubbles,
          page.placements.length,
          for (final bubble in page.placements) ...[
            bubble.caption.text,
            bubble.x,
            bubble.y,
            bubble.width,
            bubble.height,
            bubble.shape,
            bubble.tailDirection,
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
  final bool paintBackground;
  final ui.Image? sourceImage;
  final int _placementCount;
  final int _placedImageCount;
  final int _paintSignature;
  final Map<int, ({int signature, TextLayoutResult layout})> _textCache = {};
  final ValueNotifier<int> _layoutInvalidation = ValueNotifier(0);

  void _adoptTextCacheFrom(PagePainter previous) {
    if (previous._textCache.isEmpty) return;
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

  /// Reusable and idempotent: a subsequent paint reconstructs its paragraphs.
  /// Call in a finally block after offscreen painting, or use ManagedPagePaint.
  void releaseLayouts() {
    for (final cached in _textCache.values) {
      cached.layout.dispose();
    }
    _textCache.clear();
  }

  /// A registered font can change glyph metrics without changing fontFamily.
  /// Clearing the cache is therefore necessary even with the same signature.
  void invalidateLayouts() {
    releaseLayouts();
    _layoutInvalidation.value++;
  }

  @visibleForTesting
  int get debugCachedLayoutCount => _textCache.length;

  @visibleForTesting
  int get debugPaintSignature => _paintSignature;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _layoutInvalidation.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    _layoutInvalidation.removeListener(listener);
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
      final staleKeys = _textCache.keys
          .where((k) => k >= page.placements.length)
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
    canvas.restore();
  }

  void _drawPlacedImages(
    Canvas canvas,
    double sx,
    double sy,
    PlacedImageLayer layer,
  ) {
    for (var index = 0; index < page.placedImages.length; index++) {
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
    if (image.fit == PlacedImageFit.contain) {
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
        ..filterQuality = FilterQuality.high
        ..color = Colors.white.withOpacity(image.opacity.clamp(0, 1)),
    );
    canvas.restore();
    if (selectedImageIndex == index) {
      _drawImageSelection(canvas, rect, image.rotation);
    }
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
    final clip = bubbleOutlinePath(
      Rect.fromLTWH(bubble.x, bubble.y, bubble.width, bubble.height),
      bubble,
    ).transform(Float64List.fromList([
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
    _paintBubbleBody(canvas, sourceRect, bubble);
    canvas.restore();

    _drawBoundImages(
      canvas,
      bubble,
      rect,
      sx,
      sy,
      PlacedImageLayer.behindBubbles,
    );

    final textSignature = Object.hash(
      bubble.caption.text,
      bubble.fontSize,
      bubble.fontFamily,
      bubble.fontColorValue,
      bubble.lineHeight,
      bubble.shape,
      bubble.width,
      bubble.height,
      bubble.textSizeMode,
      bubble.textStrokeWidth,
      bubble.textStrokeColorValue,
      bubble.letterSpacing,
      bubble.textAlign,
      bubble.fontAssetId != null,
      bubble.fontAssetId ?? '',
      bubble.fillOpacity,
    );
    final cached = _textCache[bubbleIndex];
    late final TextLayoutResult layout;
    if (cached != null && cached.signature == textSignature) {
      layout = cached.layout;
    } else {
      cached?.layout.dispose();
      layout = const TextLayoutService().layout(bubble);
      _textCache[bubbleIndex] = (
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
    if (selected) {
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
      _placementCount != oldDelegate._placementCount ||
      _placedImageCount != oldDelegate._placedImageCount ||
      _paintSignature != oldDelegate._paintSignature;
}
