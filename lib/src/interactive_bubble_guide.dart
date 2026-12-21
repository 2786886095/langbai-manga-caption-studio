import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'models.dart';

/// Normalized 9-slice ratios and text safe-area insets for a custom bubble.
@immutable
class BubbleGuideMetrics {
  const BubbleGuideMetrics({
    this.sliceLeft = 0.25,
    this.sliceRight = 0.25,
    this.sliceTop = 0.25,
    this.sliceBottom = 0.25,
    this.insetLeft = 0.14,
    this.insetRight = 0.14,
    this.insetTop = 0.16,
    this.insetBottom = 0.16,
  });

  final double sliceLeft;
  final double sliceRight;
  final double sliceTop;
  final double sliceBottom;
  final double insetLeft;
  final double insetRight;
  final double insetTop;
  final double insetBottom;

  BubbleGuideMetrics copyWith({
    double? sliceLeft,
    double? sliceRight,
    double? sliceTop,
    double? sliceBottom,
    double? insetLeft,
    double? insetRight,
    double? insetTop,
    double? insetBottom,
  }) =>
      BubbleGuideMetrics(
        sliceLeft: sliceLeft ?? this.sliceLeft,
        sliceRight: sliceRight ?? this.sliceRight,
        sliceTop: sliceTop ?? this.sliceTop,
        sliceBottom: sliceBottom ?? this.sliceBottom,
        insetLeft: insetLeft ?? this.insetLeft,
        insetRight: insetRight ?? this.insetRight,
        insetTop: insetTop ?? this.insetTop,
        insetBottom: insetBottom ?? this.insetBottom,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BubbleGuideMetrics &&
          sliceLeft == other.sliceLeft &&
          sliceRight == other.sliceRight &&
          sliceTop == other.sliceTop &&
          sliceBottom == other.sliceBottom &&
          insetLeft == other.insetLeft &&
          insetRight == other.insetRight &&
          insetTop == other.insetTop &&
          insetBottom == other.insetBottom;

  @override
  int get hashCode => Object.hash(
        sliceLeft,
        sliceRight,
        sliceTop,
        sliceBottom,
        insetLeft,
        insetRight,
        insetTop,
        insetBottom,
      );
}

/// Result of processing a raw imported bubble/tail image (optional exterior
/// background removal + transparent margin trimming + auto safe-area guides).
class ProcessedBubbleImageResult {
  const ProcessedBubbleImageResult({
    required this.pngBytes,
    required this.width,
    required this.height,
    required this.metrics,
    required this.backgroundRemoved,
    required this.trimmed,
    this.tailAnchors,
  });

  final Uint8List pngBytes;
  final int width;
  final int height;
  final BubbleGuideMetrics metrics;
  final bool backgroundRemoved;
  final bool trimmed;
  final ({double rootX, double rootY, double tipX, double tipY})? tailAnchors;
}

/// Processes a raw speech-bubble or tail image into a clean transparent PNG:
/// - When [removeBackground] is true and borders are opaque, runs exterior BFS
///   flood-fill from image edges so the outer background becomes transparent
///   while preserving closed white bubble interiors!
/// - When [trimTransparent] is true, tightly crops excess empty transparent
///   margins with a clean [trimPadding] pixel cushion.
/// - Automatically computes [BubbleGuideMetrics] on the resulting frame.
Future<ProcessedBubbleImageResult> processImportedBubbleImage(
  ui.Image source, {
  bool removeBackground = true,
  int bgTolerance = 32,
  bool trimTransparent = true,
  int trimPadding = 6,
  int maxDimension = 1280,
  bool computeBubbleMetrics = true,
  bool computeTailAnchors = false,
}) async {
  ui.Image working = source;
  ui.Image? resizedTemp;
  final longest = math.max(source.width, source.height);
  if (longest > maxDimension && maxDimension >= 64) {
    final scale = maxDimension / longest;
    final rw = (source.width * scale).round().clamp(1, source.width);
    final rh = (source.height * scale).round().clamp(1, source.height);
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    c.drawImageRect(
      source,
      ui.Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble()),
      ui.Rect.fromLTWH(0, 0, rw.toDouble(), rh.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final pic = rec.endRecording();
    try {
      resizedTemp = await pic.toImage(rw, rh);
      working = resizedTemp;
    } finally {
      pic.dispose();
    }
  }
  final ByteData? rawData;
  final int w;
  final int h;
  try {
    rawData = await working.toByteData(format: ui.ImageByteFormat.rawRgba);
    w = working.width;
    h = working.height;
  } finally {
    resizedTemp?.dispose();
  }
  if (rawData == null) {
    throw StateError('无法读取图片像素数据');
  }
  final rgba = Uint8List.fromList(
    rawData.buffer.asUint8List(rawData.offsetInBytes, rawData.lengthInBytes),
  );

  var backgroundRemoved = false;
  if (removeBackground && w >= 4 && h >= 4) {
    // Check corners to determine whether an opaque exterior backdrop exists.
    final cornerCoords = [
      (0, 0),
      (w - 1, 0),
      (0, h - 1),
      (w - 1, h - 1),
    ];
    final opaqueCorners = <(int, int, int)>[];
    for (final (cx, cy) in cornerCoords) {
      final idx = (cy * w + cx) * 4;
      final a = rgba[idx + 3];
      if (a >= 200) {
        // Unpremultiply so bright backgrounds match accurately.
        final r = a < 255 ? ((rgba[idx] * 255) ~/ a).clamp(0, 255) : rgba[idx];
        final g =
            a < 255 ? ((rgba[idx + 1] * 255) ~/ a).clamp(0, 255) : rgba[idx + 1];
        final b =
            a < 255 ? ((rgba[idx + 2] * 255) ~/ a).clamp(0, 255) : rgba[idx + 2];
        opaqueCorners.add((r, g, b));
      }
    }
    if (opaqueCorners.length >= 2) {
      final tol = bgTolerance.clamp(4, 140);
      final tolSum = tol * 3;
      // Pick the dominant corner cluster so 1 dark ink corner cannot poison 3 white corners.
      var bestCluster = <int>[];
      for (var i = 0; i < opaqueCorners.length; i++) {
        final ci = opaqueCorners[i];
        final cluster = <int>[];
        for (var j = 0; j < opaqueCorners.length; j++) {
          final cj = opaqueCorners[j];
          final d =
              (ci.$1 - cj.$1).abs() + (ci.$2 - cj.$2).abs() + (ci.$3 - cj.$3).abs();
          if (d <= tolSum) cluster.add(j);
        }
        if (cluster.length > bestCluster.length) bestCluster = cluster;
      }
      final bgR = bestCluster.fold<int>(0, (a, i) => a + opaqueCorners[i].$1) ~/
          bestCluster.length;
      final bgG = bestCluster.fold<int>(0, (a, i) => a + opaqueCorners[i].$2) ~/
          bestCluster.length;
      final bgB = bestCluster.fold<int>(0, (a, i) => a + opaqueCorners[i].$3) ~/
          bestCluster.length;
      final visited = Uint8List(w * h);
      final queue = Int32List(w * h);
      var head = 0;
      var tail = 0;

      bool isBgPixel(int pIdx) {
        final i = pIdx * 4;
        final a = rgba[i + 3];
        if (a < 24) return true;
        // Raw RGBA from Flutter is premultiplied; unpremultiply before
        // comparing with straight-alpha corner backdrop color.
        final r = a < 255 ? ((rgba[i] * 255) ~/ a).clamp(0, 255) : rgba[i];
        final g =
            a < 255 ? ((rgba[i + 1] * 255) ~/ a).clamp(0, 255) : rgba[i + 1];
        final b =
            a < 255 ? ((rgba[i + 2] * 255) ~/ a).clamp(0, 255) : rgba[i + 2];
        final diff = (r - bgR).abs() + (g - bgG).abs() + (b - bgB).abs();
        return diff <= tolSum;
      }

      void enqueueIfBg(int x, int y) {
        final p = y * w + x;
        if (visited[p] != 0) return;
        if (isBgPixel(p)) {
          visited[p] = 1;
          queue[tail++] = p;
        }
      }

      for (var x = 0; x < w; x++) {
        enqueueIfBg(x, 0);
        enqueueIfBg(x, h - 1);
      }
      for (var y = 1; y < h - 1; y++) {
        enqueueIfBg(0, y);
        enqueueIfBg(w - 1, y);
      }

      var originalOpaque = 0;
      for (var p = 0; p < w * h; p++) {
        if (rgba[p * 4 + 3] >= 24) originalOpaque++;
      }

      var cleared = 0;
      while (head < tail) {
        final p = queue[head++];
        final i = p * 4;
        if (rgba[i + 3] >= 24) cleared++;
        final x = p % w;
        final y = p ~/ w;
        if (x > 0) enqueueIfBg(x - 1, y);
        if (x + 1 < w) enqueueIfBg(x + 1, y);
        if (y > 0) enqueueIfBg(x, y - 1);
        if (y + 1 < h) enqueueIfBg(x, y + 1);
      }
      final remainingOpaque = originalOpaque - cleared;
      final minKeptOpaque = math.max(16, (originalOpaque * 0.02).round());
      if (cleared > 0 && remainingOpaque >= minKeptOpaque) {
        backgroundRemoved = true;
        // Zero all 4 channels (valid premultiplied transparent) to prevent white edge halos.
        for (var p = 0; p < w * h; p++) {
          if (visited[p] != 0) {
            final i = p * 4;
            rgba[i] = 0;
            rgba[i + 1] = 0;
            rgba[i + 2] = 0;
            rgba[i + 3] = 0;
          }
        }
        // Soft 1px fringe de-haloing & color unmixing on EVERY opaque edge pixel
        // touching deleted exterior background (including outermost border rows
        // and cols). Uses nearby interior foreground reference color to accurately
        // unmix colored anti-aliased fringes (e.g. red-on-white pink halo) while
        // leaving solid pastel fills intact.
        final softTol = (tolSum * 1.65).round();
        final isBoundary = Uint8List(w * h);
        for (var y = 0; y < h; y++) {
          final row = y * w;
          for (var x = 0; x < w; x++) {
            final p = row + x;
            if (visited[p] != 0) continue;
            if ((x > 0 && visited[p - 1] != 0) ||
                (x + 1 < w && visited[p + 1] != 0) ||
                (y > 0 && visited[p - w] != 0) ||
                (y + 1 < h && visited[p + w] != 0)) {
              isBoundary[p] = 1;
            }
          }
        }
        // Snapshot pre-modified RGBA so interior neighbor lookup stays pure.
        final origRgba = Uint8List.fromList(rgba);
        double minChannelKeep(int c, int bg) {
          if (c < bg) return (bg - c) / math.max(1, bg);
          if (c > bg) return (c - bg) / math.max(1, 255 - bg);
          return 0.0;
        }

        for (var y = 0; y < h; y++) {
          final row = y * w;
          for (var x = 0; x < w; x++) {
            final p = row + x;
            if (isBoundary[p] == 0) continue;
            final i = p * 4;
            final a = origRgba[i + 3];
            if (a == 0) continue;
            final sr =
                a < 255 ? ((origRgba[i] * 255) ~/ a).clamp(0, 255) : origRgba[i];
            final sg = a < 255
                ? ((origRgba[i + 1] * 255) ~/ a).clamp(0, 255)
                : origRgba[i + 1];
            final sb = a < 255
                ? ((origRgba[i + 2] * 255) ~/ a).clamp(0, 255)
                : origRgba[i + 2];
            final diff = (sr - bgR).abs() + (sg - bgG).abs() + (sb - bgB).abs();

            // Estimate foreground coverage from interior non-boundary neighbors
            // (resolves colored anti-aliased edges like (255,127,127) over white).
            double? refAlpha;
            var bestRefDist = -1;
            var refR = sr;
            var refG = sg;
            var refB = sb;
            var foundInterior = false;
            for (var dy = -1; dy <= 1; dy++) {
              final ny = y + dy;
              if (ny < 0 || ny >= h) continue;
              for (var dx = -1; dx <= 1; dx++) {
                if (dx == 0 && dy == 0) continue;
                final nx = x + dx;
                if (nx < 0 || nx >= w) continue;
                final np = ny * w + nx;
                if (visited[np] != 0 || isBoundary[np] != 0) continue;
                final ni = np * 4;
                final na = origRgba[ni + 3];
                if (na < 200) continue;
                final nr = na < 255
                    ? ((origRgba[ni] * 255) ~/ na).clamp(0, 255)
                    : origRgba[ni];
                final ng = na < 255
                    ? ((origRgba[ni + 1] * 255) ~/ na).clamp(0, 255)
                    : origRgba[ni + 1];
                final nb = na < 255
                    ? ((origRgba[ni + 2] * 255) ~/ na).clamp(0, 255)
                    : origRgba[ni + 2];
                final nd =
                    (nr - bgR).abs() + (ng - bgG).abs() + (nb - bgB).abs();
                if (nd > bestRefDist) {
                  bestRefDist = nd;
                  refR = nr;
                  refG = ng;
                  refB = nb;
                  foundInterior = true;
                }
              }
            }

            if (foundInterior && bestRefDist > tolSum) {
              final dr = (refR - bgR).toDouble();
              final dg = (refG - bgG).toDouble();
              final db = (refB - bgB).toDouble();
              final lenSq = dr * dr + dg * dg + db * db;
              if (lenSq > 25.0) {
                final cr = (sr - bgR).toDouble();
                final cg = (sg - bgG).toDouble();
                final cb = (sb - bgB).toDouble();
                final t = (cr * dr + cg * dg + cb * db) / lenSq;
                if (t > 0.0 && t < 0.94) {
                  final pr = cr - t * dr;
                  final pg = cg - t * dg;
                  final pb = cb - t * db;
                  final perpDist = math.sqrt(pr * pr + pg * pg + pb * pb);
                  final segLen = math.sqrt(lenSq);
                  if (perpDist <= math.max(28.0, segLen * 0.24)) {
                    refAlpha = t.clamp(0.0, 1.0);
                  }
                }
              }
            }

            final double? alphaFactor;
            if (refAlpha != null) {
              alphaFactor = refAlpha;
            } else if (diff < softTol) {
              alphaFactor = ((diff - tolSum * 0.5) /
                      math.max(1.0, softTol - tolSum * 0.5))
                  .clamp(0.0, 1.0);
            } else {
              alphaFactor = null;
            }

            if (alphaFactor != null) {
              final nextA = (a * alphaFactor).round().clamp(0, 255);
              if (nextA == 0) {
                rgba[i] = 0;
                rgba[i + 1] = 0;
                rgba[i + 2] = 0;
                rgba[i + 3] = 0;
              } else {
                // Enforce physically valid minimum opacity `kMin` across R/G/B
                // so saturated colored strokes on white/dark backdrops never
                // clip channels to 0 (preventing dark edges or hue shifts).
                final kMin = math.max(
                  minChannelKeep(sr, bgR),
                  math.max(minChannelKeep(sg, bgG), minChannelKeep(sb, bgB)),
                );
                final keep = math.max(alphaFactor, kMin).clamp(0.08, 1.0);
                final safeA = (a * keep).round().clamp(0, 255);
                final fgR = ((sr - (1.0 - keep) * bgR) / keep).clamp(0.0, 255.0);
                final fgG = ((sg - (1.0 - keep) * bgG) / keep).clamp(0.0, 255.0);
                final fgB = ((sb - (1.0 - keep) * bgB) / keep).clamp(0.0, 255.0);
                rgba[i] = (fgR * safeA / 255.0).round().clamp(0, safeA);
                rgba[i + 1] = (fgG * safeA / 255.0).round().clamp(0, safeA);
                rgba[i + 2] = (fgB * safeA / 255.0).round().clamp(0, safeA);
                rgba[i + 3] = safeA;
              }
            }
          }
        }
      }
    }
  }

  var cropLeft = 0;
  var cropTop = 0;
  var cropRight = w - 1;
  var cropBottom = h - 1;
  var trimmed = false;

  if (trimTransparent && w >= 8 && h >= 8) {
    var minX = w;
    var maxX = -1;
    var minY = h;
    var maxY = -1;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (rgba[(y * w + x) * 4 + 3] >= 18) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX > minX && maxY > minY) {
      final pad = trimPadding.clamp(0, 32);
      cropLeft = math.max(0, minX - pad);
      cropTop = math.max(0, minY - pad);
      cropRight = math.min(w - 1, maxX + pad);
      cropBottom = math.min(h - 1, maxY + pad);
      trimmed = cropLeft > 0 ||
          cropTop > 0 ||
          cropRight < w - 1 ||
          cropBottom < h - 1;
    }
  }

  final outW = math.max(1, cropRight - cropLeft + 1);
  final outH = math.max(1, cropBottom - cropTop + 1);
  final outRgba = (outW == w && outH == h)
      ? rgba
      : () {
          final dst = Uint8List(outW * outH * 4);
          for (var y = 0; y < outH; y++) {
            final srcRowStart = ((cropTop + y) * w + cropLeft) * 4;
            final dstRowStart = y * outW * 4;
            dst.setRange(
              dstRowStart,
              dstRowStart + outW * 4,
              rgba,
              srcRowStart,
            );
          }
          return dst;
        }();

  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    outRgba,
    outW,
    outH,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final outImage = await completer.future;
  try {
    final pngData = await outImage.toByteData(format: ui.ImageByteFormat.png);
    if (pngData == null) throw StateError('无法编码处理后的 PNG 图片');
    final metrics = computeBubbleMetrics
        ? detectAutoBubbleGuideMetricsFromRgba(outRgba, outW, outH)
        : const BubbleGuideMetrics();
    final tailAnchors = computeTailAnchors
        ? detectTailImageAnchorsFromRgba(outRgba, outW, outH)
        : null;
    return ProcessedBubbleImageResult(
      pngBytes: pngData.buffer
          .asUint8List(pngData.offsetInBytes, pngData.lengthInBytes),
      width: outW,
      height: outH,
      metrics: metrics,
      backgroundRemoved: backgroundRemoved,
      trimmed: trimmed,
      tailAnchors: tailAnchors,
    );
  } finally {
    outImage.dispose();
  }
}

/// Inspects a transparent tail image's opaque pixels to guess sensible initial
/// `(rootX, rootY, tipX, tipY)` normalized anchors: the wider end attaches to
/// the bubble perimeter (`root`), and the narrower/pointier end points toward
/// the speaker (`tip`).
Future<({double rootX, double rootY, double tipX, double tipY})>
    detectTailImageAnchors(ui.Image image) async {
  const fallback = (rootX: 0.5, rootY: 0.12, tipX: 0.5, tipY: 0.90);
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) return fallback;
    final bytes = byteData.buffer
        .asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
    return detectTailImageAnchorsFromRgba(bytes, image.width, image.height);
  } catch (_) {
    return fallback;
  }
}

({double rootX, double rootY, double tipX, double tipY})
    detectTailImageAnchorsFromRgba(Uint8List bytes, int w, int h) {
  const fallback = (rootX: 0.5, rootY: 0.12, tipX: 0.5, tipY: 0.90);
  try {
    if (w < 6 || h < 6) return fallback;

    var minX = w;
    var maxX = -1;
    var minY = h;
    var maxY = -1;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (bytes[(y * w + x) * 4 + 3] >= 28) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX <= minX || maxY <= minY) return fallback;
    final boxW = maxX - minX + 1;
    final boxH = maxY - minY + 1;

    ({double span, double cx, double cy}) bandStats(
      int x0,
      int x1,
      int y0,
      int y1, {
      required bool measureHorizontal,
    }) {
      var sumX = 0.0;
      var sumY = 0.0;
      var count = 0;
      var lo = measureHorizontal ? w : h;
      var hi = -1;
      for (var y = y0; y <= y1; y++) {
        for (var x = x0; x <= x1; x++) {
          if (bytes[(y * w + x) * 4 + 3] >= 28) {
            sumX += x;
            sumY += y;
            count++;
            final coord = measureHorizontal ? x : y;
            if (coord < lo) lo = coord;
            if (coord > hi) hi = coord;
          }
        }
      }
      if (count == 0) {
        return (
          span: 0.0,
          cx: (x0 + x1) * 0.5 / w,
          cy: (y0 + y1) * 0.5 / h,
        );
      }
      return (
        span: (hi - lo + 1).toDouble(),
        cx: (sumX / count) / w,
        cy: (sumY / count) / h,
      );
    }

    if (boxH >= boxW * 0.85) {
      final band = math.max(1, (boxH * 0.24).round());
      final top = bandStats(
        minX,
        maxX,
        minY,
        math.min(maxY, minY + band),
        measureHorizontal: true,
      );
      final bottom = bandStats(
        minX,
        maxX,
        math.max(minY, maxY - band),
        maxY,
        measureHorizontal: true,
      );
      final topIsRoot = top.span >= bottom.span * 0.96;
      final root = topIsRoot ? top : bottom;
      final tip = topIsRoot ? bottom : top;
      return (
        rootX: root.cx.clamp(0.05, 0.95),
        rootY: (topIsRoot ? (minY + boxH * 0.08) / h : (maxY - boxH * 0.08) / h)
            .clamp(0.04, 0.96),
        tipX: tip.cx.clamp(0.05, 0.95),
        tipY: (topIsRoot ? (maxY - boxH * 0.04) / h : (minY + boxH * 0.04) / h)
            .clamp(0.04, 0.96),
      );
    } else {
      final band = math.max(1, (boxW * 0.24).round());
      final left = bandStats(
        minX,
        math.min(maxX, minX + band),
        minY,
        maxY,
        measureHorizontal: false,
      );
      final right = bandStats(
        math.max(minX, maxX - band),
        maxX,
        minY,
        maxY,
        measureHorizontal: false,
      );
      final leftIsRoot = left.span >= right.span * 0.96;
      final root = leftIsRoot ? left : right;
      final tip = leftIsRoot ? right : left;
      return (
        rootX: (leftIsRoot ? (minX + boxW * 0.08) / w : (maxX - boxW * 0.08) / w)
            .clamp(0.04, 0.96),
        rootY: root.cy.clamp(0.05, 0.95),
        tipX: (leftIsRoot ? (maxX - boxW * 0.04) / w : (minX + boxW * 0.04) / w)
            .clamp(0.04, 0.96),
        tipY: tip.cy.clamp(0.05, 0.95),
      );
    }
  } catch (_) {
    return fallback;
  }
}

/// Inspects an imported bubble image's alpha channel and center cavity to
/// suggest optimal text safe-area insets and 9-slice margins in one click.
Future<BubbleGuideMetrics> detectAutoBubbleGuideMetrics(ui.Image image) async {
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) return const BubbleGuideMetrics();
    return detectAutoBubbleGuideMetricsFromRgba(
      byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      ),
      image.width,
      image.height,
    );
  } catch (_) {
    return const BubbleGuideMetrics();
  }
}

BubbleGuideMetrics detectAutoBubbleGuideMetricsFromRgba(
  Uint8List bytes,
  int w,
  int h,
) {
  try {
    if (w < 8 || h < 8) return const BubbleGuideMetrics();

    final stepX = math.max(1, w ~/ 160);
    final stepY = math.max(1, h ~/ 160);

    var minX = w;
    var maxX = 0;
    var minY = h;
    var maxY = 0;
    var opaqueCount = 0;
    var totalSamples = 0;

    for (var y = 0; y < h; y += stepY) {
      for (var x = 0; x < w; x += stepX) {
        totalSamples++;
        final a = bytes[(y * w + x) * 4 + 3];
        if (a >= 28) {
          opaqueCount++;
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }

    if (opaqueCount == 0 || maxX <= minX || maxY <= minY) {
      return const BubbleGuideMetrics();
    }

    // If the image is nearly fully opaque (e.g., rectangular sticker / photo),
    // use clean balanced margins instead of hugging the outer frame too tightly.
    final opaqueRatio = opaqueCount / math.max(1, totalSamples);
    if (opaqueRatio > 0.94) {
      return const BubbleGuideMetrics(
        sliceLeft: 0.22,
        sliceRight: 0.22,
        sliceTop: 0.22,
        sliceBottom: 0.22,
        insetLeft: 0.14,
        insetRight: 0.14,
        insetTop: 0.16,
        insetBottom: 0.16,
      );
    }

    // Estimate the interior safe rectangle relative to the opaque bubble hull.
    final hullLeft = minX / w;
    final hullRight = 1.0 - (maxX + 1) / w;
    final hullTop = minY / h;
    final hullBottom = 1.0 - (maxY + 1) / h;
    final hullW = math.max(0.2, 1.0 - hullLeft - hullRight);
    final hullH = math.max(0.2, 1.0 - hullTop - hullBottom);

    // Probe horizontally & vertically through the hull center to see if there's
    // a bright/uniform interior fill inside a thicker border or tail overhang.
    final midX = ((minX + maxX) ~/ 2).clamp(0, w - 1);
    final midY = ((minY + maxY) ~/ 2).clamp(0, h - 1);
    final centerIdx = (midY * w + midX) * 4;
    final cR = bytes[centerIdx];
    final cG = bytes[centerIdx + 1];
    final cB = bytes[centerIdx + 2];
    final cA = bytes[centerIdx + 3];

    bool matchesInterior(int x, int y) {
      final idx = (y * w + x) * 4;
      final a = bytes[idx + 3];
      if (cA < 28) return a < 28;
      if (a < 140) return false;
      final dr = (bytes[idx] - cR).abs();
      final dg = (bytes[idx + 1] - cG).abs();
      final db = (bytes[idx + 2] - cB).abs();
      return dr + dg + db < 78;
    }

    var inLeft = midX;
    while (inLeft > minX && matchesInterior(inLeft - 1, midY)) {
      inLeft--;
    }
    var inRight = midX;
    while (inRight < maxX && matchesInterior(inRight + 1, midY)) {
      inRight++;
    }
    var inTop = midY;
    while (inTop > minY && matchesInterior(midX, inTop - 1)) {
      inTop--;
    }
    var inBottom = midY;
    while (inBottom < maxY && matchesInterior(midX, inBottom + 1)) {
      inBottom++;
    }

    final cavityW = (inRight - inLeft) / w;
    final cavityH = (inBottom - inTop) / h;

    double insetLeft;
    double insetRight;
    double insetTop;
    double insetBottom;

    if (cavityW >= hullW * 0.42 && cavityH >= hullH * 0.36) {
      // Found a clear clean interior cavity! Pad slightly inward from cavity rim.
      final padX = math.max(0.03, cavityW * 0.08);
      final padY = math.max(0.03, cavityH * 0.09);
      insetLeft = (inLeft / w + padX).clamp(0.04, 0.42);
      insetRight = (1.0 - inRight / w + padX).clamp(0.04, 0.42);
      insetTop = (inTop / h + padY).clamp(0.04, 0.42);
      insetBottom = (1.0 - inBottom / h + padY).clamp(0.04, 0.42);
    } else {
      insetLeft = (hullLeft + hullW * 0.14).clamp(0.04, 0.40);
      insetRight = (hullRight + hullW * 0.14).clamp(0.04, 0.40);
      insetTop = (hullTop + hullH * 0.16).clamp(0.04, 0.40);
      insetBottom = (hullBottom + hullH * 0.16).clamp(0.04, 0.40);
    }

    // Ensure the resulting text safe box has comfortable usable width/height.
    if (insetLeft + insetRight > 0.80) {
      final excess = (insetLeft + insetRight - 0.72) * 0.5;
      insetLeft = math.max(0.04, insetLeft - excess);
      insetRight = math.max(0.04, insetRight - excess);
    }
    if (insetTop + insetBottom > 0.80) {
      final excess = (insetTop + insetBottom - 0.72) * 0.5;
      insetTop = math.max(0.04, insetTop - excess);
      insetBottom = math.max(0.04, insetBottom - excess);
    }

    final sliceLeft = math.max(insetLeft + 0.04, 0.14).clamp(0.08, 0.42);
    final sliceRight = math.max(insetRight + 0.04, 0.14).clamp(0.08, 0.42);
    final sliceTop = math.max(insetTop + 0.04, 0.14).clamp(0.08, 0.42);
    final sliceBottom = math.max(insetBottom + 0.04, 0.14).clamp(0.08, 0.42);

    return BubbleGuideMetrics(
      sliceLeft: sliceLeft,
      sliceRight: sliceRight,
      sliceTop: sliceTop,
      sliceBottom: sliceBottom,
      insetLeft: insetLeft,
      insetRight: insetRight,
      insetTop: insetTop,
      insetBottom: insetBottom,
    );
  } catch (_) {
    return const BubbleGuideMetrics();
  }
}

enum _GuideDragTarget {
  none,
  textMove,
  textLeft,
  textRight,
  textTop,
  textBottom,
  textTopLeft,
  textTopRight,
  textBottomLeft,
  textBottomRight,
  sliceLeft,
  sliceRight,
  sliceTop,
  sliceBottom,
}

/// Interactive direct-manipulation canvas overlay allowing users to drag
/// the blue text safe-area box (8 handles + drag inside to move) and 4 pink
/// 9-slice guide lines directly on top of a bubble image or vector frame.
class InteractiveBubbleGuideOverlay extends StatefulWidget {
  const InteractiveBubbleGuideOverlay({
    super.key,
    required this.contentRect,
    required this.metrics,
    required this.onChanged,
    this.showGuides = true,
    this.showNineSlice = true,
    this.showSampleText = true,
    this.sampleText = '文字安全区预览\n直接拖拽蓝框或粉线',
    this.enabled = true,
  });

  final Rect contentRect;
  final BubbleGuideMetrics metrics;
  final ValueChanged<BubbleGuideMetrics> onChanged;
  final bool showGuides;
  final bool showNineSlice;
  final bool showSampleText;
  final String sampleText;
  final bool enabled;

  @override
  State<InteractiveBubbleGuideOverlay> createState() =>
      _InteractiveBubbleGuideOverlayState();
}

class _InteractiveBubbleGuideOverlayState
    extends State<InteractiveBubbleGuideOverlay> {
  _GuideDragTarget _hover = _GuideDragTarget.none;
  _GuideDragTarget _active = _GuideDragTarget.none;
  Offset _lastLocal = Offset.zero;

  Rect _textRect(Rect r, BubbleGuideMetrics m) => Rect.fromLTRB(
        r.left + r.width * m.insetLeft,
        r.top + r.height * m.insetTop,
        r.right - r.width * m.insetRight,
        r.bottom - r.height * m.insetBottom,
      );

  _GuideDragTarget _hitTest(Offset local) {
    if (!widget.enabled || !widget.showGuides || widget.contentRect.isEmpty) {
      return _GuideDragTarget.none;
    }
    final r = widget.contentRect;
    final m = widget.metrics;
    final tr = _textRect(r, m);

    const cornerHit = 13.0;
    const edgeHit = 9.0;

    // 1. Blue text-box corners (highest priority)
    if ((local - tr.topLeft).distance <= cornerHit) {
      return _GuideDragTarget.textTopLeft;
    }
    if ((local - tr.topRight).distance <= cornerHit) {
      return _GuideDragTarget.textTopRight;
    }
    if ((local - tr.bottomLeft).distance <= cornerHit) {
      return _GuideDragTarget.textBottomLeft;
    }
    if ((local - tr.bottomRight).distance <= cornerHit) {
      return _GuideDragTarget.textBottomRight;
    }

    // 2. Blue text-box edges
    if ((local.dx - tr.left).abs() <= edgeHit &&
        local.dy >= tr.top - 4 &&
        local.dy <= tr.bottom + 4) {
      return _GuideDragTarget.textLeft;
    }
    if ((local.dx - tr.right).abs() <= edgeHit &&
        local.dy >= tr.top - 4 &&
        local.dy <= tr.bottom + 4) {
      return _GuideDragTarget.textRight;
    }
    if ((local.dy - tr.top).abs() <= edgeHit &&
        local.dx >= tr.left - 4 &&
        local.dx <= tr.right + 4) {
      return _GuideDragTarget.textTop;
    }
    if ((local.dy - tr.bottom).abs() <= edgeHit &&
        local.dx >= tr.left - 4 &&
        local.dx <= tr.right + 4) {
      return _GuideDragTarget.textBottom;
    }

    // 3. Pink 9-slice guide lines
    if (widget.showNineSlice) {
      final lx = r.left + r.width * m.sliceLeft;
      final rx = r.right - r.width * m.sliceRight;
      final ty = r.top + r.height * m.sliceTop;
      final by = r.bottom - r.height * m.sliceBottom;

      final inY = local.dy >= r.top - 10 && local.dy <= r.bottom + 10;
      final inX = local.dx >= r.left - 10 && local.dx <= r.right + 10;
      if (inY && (local.dx - lx).abs() <= edgeHit) {
        return _GuideDragTarget.sliceLeft;
      }
      if (inY && (local.dx - rx).abs() <= edgeHit) {
        return _GuideDragTarget.sliceRight;
      }
      if (inX && (local.dy - ty).abs() <= edgeHit) {
        return _GuideDragTarget.sliceTop;
      }
      if (inX && (local.dy - by).abs() <= edgeHit) {
        return _GuideDragTarget.sliceBottom;
      }
    }

    // 4. Inside blue text box -> move whole text safe area
    if (tr.contains(local)) {
      return _GuideDragTarget.textMove;
    }
    return _GuideDragTarget.none;
  }

  MouseCursor _cursorFor(_GuideDragTarget target) => switch (target) {
        _GuideDragTarget.textTopLeft ||
        _GuideDragTarget.textBottomRight =>
          SystemMouseCursors.resizeUpLeftDownRight,
        _GuideDragTarget.textTopRight ||
        _GuideDragTarget.textBottomLeft =>
          SystemMouseCursors.resizeUpRightDownLeft,
        _GuideDragTarget.textLeft ||
        _GuideDragTarget.textRight ||
        _GuideDragTarget.sliceLeft ||
        _GuideDragTarget.sliceRight =>
          SystemMouseCursors.resizeLeftRight,
        _GuideDragTarget.textTop ||
        _GuideDragTarget.textBottom ||
        _GuideDragTarget.sliceTop ||
        _GuideDragTarget.sliceBottom =>
          SystemMouseCursors.resizeUpDown,
        _GuideDragTarget.textMove => SystemMouseCursors.move,
        _GuideDragTarget.none => SystemMouseCursors.basic,
      };

  void _applyDrag(Offset local) {
    final r = widget.contentRect;
    if (r.width <= 4 || r.height <= 4) return;
    final m = widget.metrics;
    final normX = ((local.dx - r.left) / r.width).clamp(0.02, 0.98);
    final normY = ((local.dy - r.top) / r.height).clamp(0.02, 0.98);
    const minInset = 0.02;
    const minTextSpan = 0.14;
    const minSlice = 0.06;
    const maxSlice = 0.45;

    BubbleGuideMetrics next = m;
    switch (_active) {
      case _GuideDragTarget.none:
        return;
      case _GuideDragTarget.textMove:
        final delta = local - _lastLocal;
        final dx = delta.dx / r.width;
        final dy = delta.dy / r.height;
        final maxSpan = 1.0 - minInset * 2;
        final spanX = (1.0 - m.insetLeft - m.insetRight)
            .clamp(minTextSpan, maxSpan)
            .toDouble();
        final spanY = (1.0 - m.insetTop - m.insetBottom)
            .clamp(minTextSpan, maxSpan)
            .toDouble();
        final maxLeft = math.max(minInset, 1.0 - minInset - spanX);
        final maxTop = math.max(minInset, 1.0 - minInset - spanY);
        final nextLeft = (m.insetLeft + dx).clamp(minInset, maxLeft).toDouble();
        final nextTop = (m.insetTop + dy).clamp(minInset, maxTop).toDouble();
        next = m.copyWith(
          insetLeft: nextLeft,
          insetRight: (1.0 - nextLeft - spanX).clamp(minInset, 0.84).toDouble(),
          insetTop: nextTop,
          insetBottom: (1.0 - nextTop - spanY).clamp(minInset, 0.84).toDouble(),
        );
      case _GuideDragTarget.textLeft:
        final maxL = math.max(minInset, 1.0 - m.insetRight - minTextSpan);
        next = m.copyWith(insetLeft: normX.clamp(minInset, maxL).toDouble());
      case _GuideDragTarget.textRight:
        final maxR = math.max(minInset, 1.0 - m.insetLeft - minTextSpan);
        next = m.copyWith(
            insetRight: (1.0 - normX).clamp(minInset, maxR).toDouble());
      case _GuideDragTarget.textTop:
        final maxT = math.max(minInset, 1.0 - m.insetBottom - minTextSpan);
        next = m.copyWith(insetTop: normY.clamp(minInset, maxT).toDouble());
      case _GuideDragTarget.textBottom:
        final maxB = math.max(minInset, 1.0 - m.insetTop - minTextSpan);
        next = m.copyWith(
            insetBottom: (1.0 - normY).clamp(minInset, maxB).toDouble());
      case _GuideDragTarget.textTopLeft:
        final maxL = math.max(minInset, 1.0 - m.insetRight - minTextSpan);
        final maxT = math.max(minInset, 1.0 - m.insetBottom - minTextSpan);
        next = m.copyWith(
          insetLeft: normX.clamp(minInset, maxL).toDouble(),
          insetTop: normY.clamp(minInset, maxT).toDouble(),
        );
      case _GuideDragTarget.textTopRight:
        final maxR = math.max(minInset, 1.0 - m.insetLeft - minTextSpan);
        final maxT = math.max(minInset, 1.0 - m.insetBottom - minTextSpan);
        next = m.copyWith(
          insetRight: (1.0 - normX).clamp(minInset, maxR).toDouble(),
          insetTop: normY.clamp(minInset, maxT).toDouble(),
        );
      case _GuideDragTarget.textBottomLeft:
        final maxL = math.max(minInset, 1.0 - m.insetRight - minTextSpan);
        final maxB = math.max(minInset, 1.0 - m.insetTop - minTextSpan);
        next = m.copyWith(
          insetLeft: normX.clamp(minInset, maxL).toDouble(),
          insetBottom: (1.0 - normY).clamp(minInset, maxB).toDouble(),
        );
      case _GuideDragTarget.textBottomRight:
        final maxR = math.max(minInset, 1.0 - m.insetLeft - minTextSpan);
        final maxB = math.max(minInset, 1.0 - m.insetTop - minTextSpan);
        next = m.copyWith(
          insetRight: (1.0 - normX).clamp(minInset, maxR).toDouble(),
          insetBottom: (1.0 - normY).clamp(minInset, maxB).toDouble(),
        );
      case _GuideDragTarget.sliceLeft:
        final maxSL = math.max(minSlice, math.min(maxSlice, 0.90 - m.sliceRight));
        next = m.copyWith(
          sliceLeft: normX.clamp(minSlice, maxSL).toDouble(),
        );
      case _GuideDragTarget.sliceRight:
        final maxSR = math.max(minSlice, math.min(maxSlice, 0.90 - m.sliceLeft));
        next = m.copyWith(
          sliceRight: (1.0 - normX).clamp(minSlice, maxSR).toDouble(),
        );
      case _GuideDragTarget.sliceTop:
        final maxST =
            math.max(minSlice, math.min(maxSlice, 0.90 - m.sliceBottom));
        next = m.copyWith(
          sliceTop: normY.clamp(minSlice, maxST).toDouble(),
        );
      case _GuideDragTarget.sliceBottom:
        final maxSB = math.max(minSlice, math.min(maxSlice, 0.90 - m.sliceTop));
        next = m.copyWith(
          sliceBottom: (1.0 - normY).clamp(minSlice, maxSB).toDouble(),
        );
    }
    _lastLocal = local;
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final activeOrHover = _active != _GuideDragTarget.none ? _active : _hover;
    final paintWidget = CustomPaint(
      painter: _InteractiveBubbleGuidePainter(
        contentRect: widget.contentRect,
        metrics: widget.metrics,
        showGuides: widget.showGuides,
        showNineSlice: widget.showNineSlice,
        showSampleText: widget.showSampleText,
        sampleText: widget.sampleText,
        highlighted: activeOrHover,
      ),
      child: const SizedBox.expand(),
    );

    if (!widget.enabled || !widget.showGuides) {
      return IgnorePointer(child: paintWidget);
    }

    return MouseRegion(
      cursor: _cursorFor(activeOrHover),
      onHover: (e) {
        if (_active != _GuideDragTarget.none) return;
        final hit = _hitTest(e.localPosition);
        if (hit != _hover) setState(() => _hover = hit);
      },
      onExit: (_) {
        if (_active == _GuideDragTarget.none && _hover != _GuideDragTarget.none) {
          setState(() => _hover = _GuideDragTarget.none);
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onPanStart: (d) {
          final hit = _hitTest(d.localPosition);
          if (hit == _GuideDragTarget.none) return;
          setState(() {
            _active = hit;
            _hover = hit;
            _lastLocal = d.localPosition;
          });
        },
        onPanUpdate: (d) {
          if (_active == _GuideDragTarget.none) return;
          _applyDrag(d.localPosition);
        },
        onPanEnd: (_) => setState(() => _active = _GuideDragTarget.none),
        onPanCancel: () => setState(() => _active = _GuideDragTarget.none),
        child: paintWidget,
      ),
    );
  }
}

class _InteractiveBubbleGuidePainter extends CustomPainter {
  const _InteractiveBubbleGuidePainter({
    required this.contentRect,
    required this.metrics,
    required this.showGuides,
    required this.showNineSlice,
    required this.showSampleText,
    required this.sampleText,
    required this.highlighted,
  });

  final Rect contentRect;
  final BubbleGuideMetrics metrics;
  final bool showGuides;
  final bool showNineSlice;
  final bool showSampleText;
  final String sampleText;
  final _GuideDragTarget highlighted;

  void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    final vec = b - a;
    final len = vec.distance;
    if (len < 1) return;
    final u = vec / len;
    var d = 0.0;
    while (d < len) {
      final p0 = a + u * d;
      final p1 = a + u * math.min(len, d + 6.0);
      canvas.drawLine(p0, p1, paint);
      d += 10.0;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final dst = contentRect;
    if (dst.isEmpty) return;

    final textRect = Rect.fromLTRB(
      dst.left + dst.width * metrics.insetLeft,
      dst.top + dst.height * metrics.insetTop,
      dst.right - dst.width * metrics.insetRight,
      dst.bottom - dst.height * metrics.insetBottom,
    );

    if (showGuides && showNineSlice) {
      final lx = dst.left + dst.width * metrics.sliceLeft;
      final rx = dst.right - dst.width * metrics.sliceRight;
      final ty = dst.top + dst.height * metrics.sliceTop;
      final by = dst.bottom - dst.height * metrics.sliceBottom;

      void drawSliceLine(
        Offset a,
        Offset b,
        _GuideDragTarget target,
        Offset handlePos,
        bool vertical,
      ) {
        final active = highlighted == target;
        final paint = Paint()
          ..color = AppColors.pink.withValues(alpha: active ? 0.98 : 0.72)
          ..strokeWidth = active ? 2.2 : 1.4
          ..strokeCap = StrokeCap.round;
        _drawDashedLine(canvas, a, b, paint);

        // Small draggable pill tab at the edge of the slice line
        final tabRect = vertical
            ? Rect.fromCenter(center: handlePos, width: 10, height: 18)
            : Rect.fromCenter(center: handlePos, width: 18, height: 10);
        final rrect = RRect.fromRectAndRadius(tabRect, const Radius.circular(5));
        canvas.drawRRect(
          rrect,
          Paint()..color = active ? AppColors.pink : Colors.white,
        );
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = AppColors.pink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6,
        );
      }

      drawSliceLine(
        Offset(lx, dst.top),
        Offset(lx, dst.bottom),
        _GuideDragTarget.sliceLeft,
        Offset(lx, dst.top + 12),
        true,
      );
      drawSliceLine(
        Offset(rx, dst.top),
        Offset(rx, dst.bottom),
        _GuideDragTarget.sliceRight,
        Offset(rx, dst.top + 12),
        true,
      );
      drawSliceLine(
        Offset(dst.left, ty),
        Offset(dst.right, ty),
        _GuideDragTarget.sliceTop,
        Offset(dst.left + 12, ty),
        false,
      );
      drawSliceLine(
        Offset(dst.left, by),
        Offset(dst.right, by),
        _GuideDragTarget.sliceBottom,
        Offset(dst.left + 12, by),
        false,
      );
    }

    if (textRect.width > 4 && textRect.height > 4) {
      if (showGuides) {
        final boxActive = highlighted.name.startsWith('text');
        canvas.drawRect(
          textRect,
          Paint()
            ..color = const Color(0xff2563eb)
                .withValues(alpha: boxActive ? 0.16 : 0.10),
        );
        canvas.drawRect(
          textRect,
          Paint()
            ..color = const Color(0xff2563eb)
            ..style = PaintingStyle.stroke
            ..strokeWidth = boxActive ? 2.1 : 1.6,
        );

        // 8 crisp blue draggable handles on corners and edge midpoints
        final handles = [
          (textRect.topLeft, _GuideDragTarget.textTopLeft),
          (textRect.topCenter, _GuideDragTarget.textTop),
          (textRect.topRight, _GuideDragTarget.textTopRight),
          (textRect.centerRight, _GuideDragTarget.textRight),
          (textRect.bottomRight, _GuideDragTarget.textBottomRight),
          (textRect.bottomCenter, _GuideDragTarget.textBottom),
          (textRect.bottomLeft, _GuideDragTarget.textBottomLeft),
          (textRect.centerLeft, _GuideDragTarget.textLeft),
        ];
        for (final h in handles) {
          final isHot = highlighted == h.$2;
          final s = isHot ? 10.5 : 8.5;
          final hr = Rect.fromCenter(center: h.$1, width: s, height: s);
          canvas.drawRRect(
            RRect.fromRectAndRadius(hr, const Radius.circular(2.5)),
            Paint()..color = isHot ? const Color(0xff2563eb) : Colors.white,
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(hr, const Radius.circular(2.5)),
            Paint()
              ..color = const Color(0xff2563eb)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.8,
          );
        }
      }

      if (showSampleText) {
        final tp = TextPainter(
          text: TextSpan(
            text: sampleText,
            style: normalizeAppFontStyle(const TextStyle(
              color: Color(0xff1e3a8a),
              fontFamily: defaultBubbleFontFamily,
              fontFamilyFallback: symbolFallbackFontFamilies,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              height: 1.32,
              shadows: [
                Shadow(color: Colors.white, blurRadius: 4),
              ],
            )),
          ),
          textAlign: TextAlign.center,
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: math.max(12, textRect.width - 10));
        canvas.save();
        canvas.clipRect(textRect);
        tp.paint(
          canvas,
          Offset(
            textRect.center.dx - tp.width / 2,
            textRect.center.dy - tp.height / 2,
          ),
        );
        canvas.restore();
        tp.dispose();
      }
    }
  }

  @override
  bool shouldRepaint(covariant _InteractiveBubbleGuidePainter oldDelegate) =>
      contentRect != oldDelegate.contentRect ||
      metrics != oldDelegate.metrics ||
      showGuides != oldDelegate.showGuides ||
      showNineSlice != oldDelegate.showNineSlice ||
      showSampleText != oldDelegate.showSampleText ||
      sampleText != oldDelegate.sampleText ||
      highlighted != oldDelegate.highlighted;
}
