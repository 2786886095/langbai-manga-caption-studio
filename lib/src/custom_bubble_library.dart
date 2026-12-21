import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'custom_bubble_library_io.dart'
    if (dart.library.js_interop) 'custom_bubble_library_web.dart'
    as implementation;
import 'custom_tail_library.dart';
import 'image_decoder.dart';
import 'models.dart';

final Expando<String> _cachedBubbleBase64 = Expando<String>();

String _encodeBubbleBase64(Uint8List bytes) =>
    _cachedBubbleBase64[bytes] ??= base64Encode(bytes);

void _disposeBubbleImageDeferred(ui.Image? image) {
  if (image == null) return;
  try {
    SchedulerBinding.instance.addPostFrameCallback((_) => image.dispose());
  } catch (_) {
    image.dispose();
  }
}

/// Unified pairwise safe-inset normalizer shared by creation, update, copyWith,
/// JSON deserialization, and textArea layout so safe areas never drift across
/// save/reopen (F25).
(double, double) normalizeBubbleInsetPair(double first, double second) {
  final a = first.isFinite ? first.clamp(0.0, 0.82) : 0.14;
  final b = second.isFinite ? second.clamp(0.0, 0.82) : 0.14;
  final sum = a + b;
  if (sum <= 0.84) return (a, b);
  final scale = 0.84 / sum;
  return (a * scale, b * scale);
}

(double, double) _safeInsetPair(double first, double second) =>
    normalizeBubbleInsetPair(first, second);

/// How a user-imported custom bubble frame image scales when resized.
enum CustomBubbleScaleMode {
  /// Preserves corner details and border thickness using a 9-slice center box.
  nineSlice,

  /// Stretches the whole artwork proportionally into the bubble rectangle.
  stretch,
}

const customBubbleLibraryFormat = 'langbai-custom-bubble-library';
const customBubblePackFormat = 'langbai-custom-bubble-pack';
const customBubbleSingleFormat = 'langbai-custom-bubble-style';
const customBubbleSchemaVersion = 1;

/// User-imported custom speech bubble frame with safe text insets and optional
/// 9-slice stretching metadata. Can be exported as a self-contained JSON bundle
/// and shared with other users.
class CustomBubbleStyle {
  const CustomBubbleStyle({
    required this.id,
    required this.name,
    required this.bytes,
    required this.imageWidth,
    required this.imageHeight,
    required this.createdAt,
    this.category = '自定义',
    this.author = '',
    this.description = '',
    this.usageGuide = '',
    this.allowAiUse = true,
    this.editorRecipe,
    this.scaleMode = CustomBubbleScaleMode.nineSlice,
    this.sliceLeft = 0.25,
    this.sliceTop = 0.25,
    this.sliceRight = 0.25,
    this.sliceBottom = 0.25,
    this.textInsetLeft = 0.14,
    this.textInsetTop = 0.16,
    this.textInsetRight = 0.14,
    this.textInsetBottom = 0.16,
    this.supportsTail = false,
    this.defaultTailStyle = TailStyle.curved,
    this.defaultCustomTailStyleId,
    this.defaultTailLength = TextStyleLimits.defaultTailLength,
    this.defaultTailBend = TextStyleLimits.defaultTailBend,
    this.defaultTailWidth = TextStyleLimits.defaultTailWidth,
    this.recommendedFont,
    this.recommendedTextColorValue,
  });

  final String id;
  final String name;
  final String category;
  final String author;
  final String description;
  final String usageGuide;
  final bool allowAiUse;
  final Map<String, dynamic>? editorRecipe;
  final Uint8List bytes;
  final int imageWidth;
  final int imageHeight;
  final CustomBubbleScaleMode scaleMode;
  final double sliceLeft;
  final double sliceTop;
  final double sliceRight;
  final double sliceBottom;
  final double textInsetLeft;
  final double textInsetTop;
  final double textInsetRight;
  final double textInsetBottom;
  /// `false` = 纯气泡框（无尾巴），`true` = 气泡框 + 尾巴完整组合。
  final bool supportsTail;
  /// 组合绑定的默认尾巴样式（当 `supportsTail == true` 时生效）。
  final TailStyle defaultTailStyle;
  /// 当 `defaultTailStyle == TailStyle.custom` 时绑定的自定义尾巴 ID。
  final String? defaultCustomTailStyleId;
  /// 组合默认尾巴长度倍率。
  final double defaultTailLength;
  /// 组合默认尾巴弯曲弧度。
  final double defaultTailBend;
  /// 组合默认尾根粗细倍率。
  final double defaultTailWidth;
  final String? recommendedFont;
  final int? recommendedTextColorValue;
  final DateTime createdAt;

  String get effectiveUsageGuide =>
      usageGuide.trim().isNotEmpty ? usageGuide.trim() : description.trim();

  /// Safely parsed `editorRecipe['fillColorValue']`, immune to non-numeric
  /// external share-bundle payloads.
  int? get recipeFillColorValue =>
      _parseRecipeColorInt(editorRecipe?['fillColorValue']);

  /// Safely parsed `editorRecipe['strokeColorValue']`.
  int? get recipeStrokeColorValue =>
      _parseRecipeColorInt(editorRecipe?['strokeColorValue']);

  /// Safely parsed and clamped `editorRecipe['fillOpacity']` in `[0.0, 1.0]`.
  double? get recipeFillOpacity {
    final raw = editorRecipe?['fillOpacity'];
    if (raw == null) return null;
    final parsed = _parseRecipeFiniteDouble(raw);
    return parsed?.clamp(0.0, 1.0).toDouble();
  }

  bool get isFrameOnly => !supportsTail;

  TailStyle get resolvedDefaultTailStyle {
    if (!supportsTail) return TailStyle.none;
    if (defaultTailStyle == TailStyle.auto ||
        defaultTailStyle == TailStyle.none) {
      return TailStyle.curved;
    }
    return defaultTailStyle;
  }

  String comboSummaryLabel({String? customTailName}) {
    if (!supportsTail) return '纯气泡框';
    return switch (resolvedDefaultTailStyle) {
      TailStyle.curved => '框 + 弯尾',
      TailStyle.sharp => '框 + 尖尾',
      TailStyle.wavy => '框 + 波浪尾',
      TailStyle.electric => '框 + 闪电尾',
      TailStyle.thought => '框 + 圆珠尾',
      TailStyle.custom =>
        '框 + ${(customTailName != null && customTailName.trim().isNotEmpty) ? customTailName.trim() : '自定义尾'}',
      _ => '框 + 弯尾',
    };
  }

  /// Safe text rectangle inside a bubble of `[width] x [height]`.
  ui.Rect textAreaFor(double width, double height, {double stroke = 0}) {
    final (lFrac, rFrac) =
        normalizeBubbleInsetPair(textInsetLeft, textInsetRight);
    final (tFrac, bFrac) =
        normalizeBubbleInsetPair(textInsetTop, textInsetBottom);
    final left = width * lFrac;
    final right = width * rFrac;
    final top = height * tFrac;
    final bottom = height * bFrac;
    final baseW = (width - left - right).clamp(0.0001, width).toDouble();
    final baseH = (height - top - bottom).clamp(0.0001, height).toDouble();
    final innerW = (baseW - stroke).clamp(0.0001, baseW).toDouble();
    final innerH = (baseH - stroke).clamp(0.0001, baseH).toDouble();
    return ui.Rect.fromCenter(
      center: ui.Offset(left + baseW * 0.5, top + baseH * 0.5),
      width: innerW,
      height: innerH,
    );
  }

  /// Nine-slice center rect in source-image pixel coordinates.
  ui.Rect? centerSliceFor(int rasterWidth, int rasterHeight) {
    if (scaleMode != CustomBubbleScaleMode.nineSlice) return null;
    if (rasterWidth < 6 || rasterHeight < 6) return null;
    final l = (rasterWidth * sliceLeft.clamp(0.05, 0.45)).roundToDouble();
    final r = (rasterWidth * (1.0 - sliceRight.clamp(0.05, 0.45)))
        .roundToDouble();
    final t = (rasterHeight * sliceTop.clamp(0.05, 0.45)).roundToDouble();
    final b = (rasterHeight * (1.0 - sliceBottom.clamp(0.05, 0.45)))
        .roundToDouble();
    if (r - l < 2 || b - t < 2) return null;
    return ui.Rect.fromLTRB(l, t, r, b);
  }

  CustomBubbleStyle copyWith({
    String? id,
    String? name,
    String? category,
    String? author,
    String? description,
    String? usageGuide,
    bool? allowAiUse,
    Map<String, dynamic>? editorRecipe,
    bool clearEditorRecipe = false,
    Uint8List? bytes,
    int? imageWidth,
    int? imageHeight,
    CustomBubbleScaleMode? scaleMode,
    double? sliceLeft,
    double? sliceTop,
    double? sliceRight,
    double? sliceBottom,
    double? textInsetLeft,
    double? textInsetTop,
    double? textInsetRight,
    double? textInsetBottom,
    bool? supportsTail,
    TailStyle? defaultTailStyle,
    String? defaultCustomTailStyleId,
    bool clearDefaultCustomTailStyleId = false,
    double? defaultTailLength,
    double? defaultTailBend,
    double? defaultTailWidth,
    String? recommendedFont,
    int? recommendedTextColorValue,
    DateTime? createdAt,
  }) {
    final (safeLeft, safeRight) = normalizeBubbleInsetPair(
      textInsetLeft ?? this.textInsetLeft,
      textInsetRight ?? this.textInsetRight,
    );
    final (safeTop, safeBottom) = normalizeBubbleInsetPair(
      textInsetTop ?? this.textInsetTop,
      textInsetBottom ?? this.textInsetBottom,
    );
    return CustomBubbleStyle(
      id: id ?? this.id,
      name: name ?? this.name,
      category: category ?? this.category,
      author: author ?? this.author,
      description: description ?? this.description,
      usageGuide: usageGuide ?? this.usageGuide,
      allowAiUse: allowAiUse ?? this.allowAiUse,
      editorRecipe:
          clearEditorRecipe ? null : (editorRecipe ?? this.editorRecipe),
      bytes: bytes ?? this.bytes,
      imageWidth: imageWidth ?? this.imageWidth,
      imageHeight: imageHeight ?? this.imageHeight,
      scaleMode: scaleMode ?? this.scaleMode,
      sliceLeft: (sliceLeft ?? this.sliceLeft).clamp(0.05, 0.45),
      sliceTop: (sliceTop ?? this.sliceTop).clamp(0.05, 0.45),
      sliceRight: (sliceRight ?? this.sliceRight).clamp(0.05, 0.45),
      sliceBottom: (sliceBottom ?? this.sliceBottom).clamp(0.05, 0.45),
      textInsetLeft: safeLeft,
      textInsetTop: safeTop,
      textInsetRight: safeRight,
      textInsetBottom: safeBottom,
      supportsTail: supportsTail ?? this.supportsTail,
      defaultTailStyle: defaultTailStyle ?? this.defaultTailStyle,
      defaultCustomTailStyleId: clearDefaultCustomTailStyleId
          ? null
          : (defaultCustomTailStyleId ?? this.defaultCustomTailStyleId),
      defaultTailLength: defaultTailLength ?? this.defaultTailLength,
      defaultTailBend: defaultTailBend ?? this.defaultTailBend,
      defaultTailWidth: defaultTailWidth ?? this.defaultTailWidth,
      recommendedFont: recommendedFont ?? this.recommendedFont,
      recommendedTextColorValue:
          recommendedTextColorValue ?? this.recommendedTextColorValue,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, Object?> toJson({bool includeBytes = true}) => {
        'id': id,
        'name': name,
        'category': category,
        if (author.isNotEmpty) 'author': author,
        if (description.isNotEmpty) 'description': description,
        // R3-L01: Persist explicit `usageGuide` key whenever `description` is
        // non-empty or `usageGuide` is non-empty so clearing `usageGuide` to ''
        // never silently resurrects `description` on JSON reload.
        if (usageGuide.isNotEmpty || description.isNotEmpty)
          'usageGuide': usageGuide,
        'allowAiUse': allowAiUse,
        if (editorRecipe != null) 'editorRecipe': editorRecipe,
        'imageWidth': imageWidth,
        'imageHeight': imageHeight,
        'scaleMode': scaleMode.name,
        'slice': {
          'left': _round4(sliceLeft),
          'top': _round4(sliceTop),
          'right': _round4(sliceRight),
          'bottom': _round4(sliceBottom),
        },
        'textInset': {
          'left': _round4(textInsetLeft),
          'top': _round4(textInsetTop),
          'right': _round4(textInsetRight),
          'bottom': _round4(textInsetBottom),
        },
        'supportsTail': supportsTail,
        if (supportsTail) ...{
          'defaultTailStyle': resolvedDefaultTailStyle.name,
          if (defaultCustomTailStyleId != null &&
              defaultCustomTailStyleId!.isNotEmpty)
            'defaultCustomTailStyleId': defaultCustomTailStyleId,
          if ((defaultTailLength - TextStyleLimits.defaultTailLength).abs() >
              0.001)
            'defaultTailLength': _round4(defaultTailLength),
          if (defaultTailBend.abs() > 0.001)
            'defaultTailBend': _round4(defaultTailBend),
          if ((defaultTailWidth - TextStyleLimits.defaultTailWidth).abs() >
              0.001)
            'defaultTailWidth': _round4(defaultTailWidth),
        },
        if (recommendedFont != null && recommendedFont!.isNotEmpty)
          'recommendedFont': recommendedFont,
        if (recommendedTextColorValue != null)
          'recommendedTextColor':
              '#${recommendedTextColorValue!.toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}',
        'createdAt': createdAt.toUtc().toIso8601String(),
        if (includeBytes) 'imageBase64': _encodeBubbleBase64(bytes),
      };

  static CustomBubbleStyle fromJson(Map<String, dynamic> json) {
    final rawBase64 = (json['imageBase64'] ?? json['bytes'])?.toString() ?? '';
    if (rawBase64.isEmpty) {
      throw const FormatException('自定义气泡缺少图片数据（imageBase64）');
    }
    final cleaned = rawBase64.contains(',')
        ? rawBase64.substring(rawBase64.indexOf(',') + 1)
        : rawBase64;
    final bytes = base64Decode(cleaned.trim());
    if (bytes.isEmpty) {
      throw const FormatException('自定义气泡图片数据为空');
    }
    final id = (json['id']?.toString() ?? '').trim();
    final name = (json['name']?.toString() ?? '').trim();
    if (name.isEmpty) {
      throw const FormatException('自定义气泡缺少名称（name）');
    }
    final slice = json['slice'] is Map<String, dynamic>
        ? json['slice'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final inset = json['textInset'] is Map<String, dynamic>
        ? json['textInset'] as Map<String, dynamic>
        : const <String, dynamic>{};

    final sl = _clampInset(slice['left'] ?? json['sliceLeft'], 0.25, 0.05, 0.45);
    final sr =
        _clampInset(slice['right'] ?? json['sliceRight'], 0.25, 0.05, 0.45);
    final st = _clampInset(slice['top'] ?? json['sliceTop'], 0.25, 0.05, 0.45);
    final sb =
        _clampInset(slice['bottom'] ?? json['sliceBottom'], 0.25, 0.05, 0.45);

    final (tl, tr) = _safeInsetPair(
      _clampInset(inset['left'] ?? json['textInsetLeft'], 0.14, 0.0, 0.82),
      _clampInset(inset['right'] ?? json['textInsetRight'], 0.14, 0.0, 0.82),
    );
    final (tt, tb) = _safeInsetPair(
      _clampInset(inset['top'] ?? json['textInsetTop'], 0.16, 0.0, 0.82),
      _clampInset(inset['bottom'] ?? json['textInsetBottom'], 0.16, 0.0, 0.82),
    );

    final modeRaw = json['scaleMode']?.toString().trim() ?? 'nineSlice';
    final scaleMode = modeRaw == 'stretch'
        ? CustomBubbleScaleMode.stretch
        : CustomBubbleScaleMode.nineSlice;

    int? parsedColor;
    final rawColor =
        (json['recommendedTextColor'] ?? json['recommendedFontColor'])
            ?.toString()
            .trim();
    if (rawColor != null && rawColor.isNotEmpty) {
      final hex = rawColor.replaceFirst('#', '');
      if (hex.length == 6) {
        final v = int.tryParse(hex, radix: 16);
        if (v != null) parsedColor = 0xff000000 | v;
      } else if (hex.length == 8) {
        parsedColor = int.tryParse(hex, radix: 16);
      }
    } else if (json['recommendedTextColorValue'] is num) {
      parsedColor = (json['recommendedTextColorValue'] as num).toInt();
    }

    final rawFont =
        (json['recommendedFont'] ?? json['recommendedFontFamily'])
            ?.toString()
            .trim();
    return CustomBubbleStyle(
      id: id.isEmpty ? newCustomBubbleStyleId(name) : id,
      name: name,
      category: (json['category']?.toString().trim() ?? '').isEmpty
          ? '自定义'
          : json['category'].toString().trim(),
      author: json['author']?.toString().trim() ?? '',
      description: json['description']?.toString().trim() ?? '',
      usageGuide: json.containsKey('usageGuide')
          ? (json['usageGuide']?.toString().trim() ?? '')
          : (json['description']?.toString().trim() ?? ''),
      allowAiUse: json['allowAiUse'] != false,
      editorRecipe: json['editorRecipe'] is Map
          ? sanitizeEditorRecipeMap(json['editorRecipe'] as Map)
          : null,
      bytes: bytes,
      imageWidth: ((json['imageWidth'] as num?)?.toInt() ?? 0).clamp(0, 16384),
      imageHeight: ((json['imageHeight'] as num?)?.toInt() ?? 0).clamp(0, 16384),
      scaleMode: scaleMode,
      sliceLeft: sl,
      sliceTop: st,
      sliceRight: sr,
      sliceBottom: sb,
      textInsetLeft: tl,
      textInsetTop: tt,
      textInsetRight: tr,
      textInsetBottom: tb,
      supportsTail: json['supportsTail'] == true,
      defaultTailStyle: _parseDefaultTailStyle(json['defaultTailStyle']),
      defaultCustomTailStyleId:
          json['defaultCustomTailStyleId']?.toString().trim().isNotEmpty == true
              ? json['defaultCustomTailStyleId'].toString().trim()
              : null,
      defaultTailLength: _clampInset(
        json['defaultTailLength'],
        TextStyleLimits.defaultTailLength,
        TextStyleLimits.minTailLength,
        TextStyleLimits.maxTailLength,
      ),
      defaultTailBend: _clampInset(
        json['defaultTailBend'],
        TextStyleLimits.defaultTailBend,
        TextStyleLimits.minTailBend,
        TextStyleLimits.maxTailBend,
      ),
      defaultTailWidth: _clampInset(
        json['defaultTailWidth'],
        TextStyleLimits.defaultTailWidth,
        TextStyleLimits.minTailWidth,
        TextStyleLimits.maxTailWidth,
      ),
      recommendedFont: rawFont == null || rawFont.isEmpty
          ? null
          : normalizeBubbleFontFamily(rawFont),
      recommendedTextColorValue: parsedColor,
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}

double _round4(double value) => (value * 10000).round() / 10000;

TailStyle _parseDefaultTailStyle(Object? raw) {
  final name = raw?.toString().trim() ?? '';
  if (name.isEmpty) return TailStyle.curved;
  for (final s in TailStyle.values) {
    if (s.name.toLowerCase() == name.toLowerCase()) {
      return s == TailStyle.auto || s == TailStyle.none
          ? TailStyle.curved
          : s;
    }
  }
  return TailStyle.curved;
}

double _clampInset(Object? raw, double fallback, double min, double max) {
  final n = raw is num ? raw.toDouble() : double.tryParse(raw?.toString() ?? '');
  if (n == null || !n.isFinite) return fallback;
  return n.clamp(min, max).toDouble();
}

int? _parseRecipeColorInt(Object? raw) {
  if (raw is int) return raw & 0xffffffff;
  if (raw is num && raw.isFinite) return raw.round() & 0xffffffff;
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('#')) {
      final hex = trimmed.substring(1);
      if (hex.length == 6) {
        final v = int.tryParse(hex, radix: 16);
        return v == null ? null : (0xff000000 | v);
      }
      if (hex.length == 8) {
        return int.tryParse(hex, radix: 16);
      }
      return null;
    }
    final asInt = int.tryParse(trimmed);
    if (asInt != null) return asInt & 0xffffffff;
    final asDouble = double.tryParse(trimmed);
    if (asDouble != null && asDouble.isFinite) {
      return asDouble.round() & 0xffffffff;
    }
  }
  return null;
}

double? _parseRecipeFiniteDouble(Object? raw) {
  final n = raw is num ? raw.toDouble() : double.tryParse(raw?.toString() ?? '');
  return (n != null && n.isFinite) ? n : null;
}

/// Normalizes an untrusted `editorRecipe` JSON map from share bundles so
/// downstream layout, painting, export preflight, and MCP preview never throw
/// `TypeError` on stringified numbers, NaN/Infinity, or invalid color values.
Map<String, dynamic> sanitizeEditorRecipeMap(Map<dynamic, dynamic> raw) {
  final out = <String, dynamic>{};
  for (final entry in raw.entries) {
    final key = entry.key?.toString();
    if (key == null || key.isEmpty) continue;
    final value = entry.value;
    switch (key) {
      case 'fillColorValue':
      case 'strokeColorValue':
      case 'shadowColorValue':
        final color = _parseRecipeColorInt(value);
        if (color != null) out[key] = color;
      case 'fillOpacity':
        final d = _parseRecipeFiniteDouble(value);
        if (d != null) out[key] = d.clamp(0.0, 1.0).toDouble();
      case 'strokeWidth':
        final d = _parseRecipeFiniteDouble(value);
        if (d != null) out[key] = d.clamp(0.0, 40.0).toDouble();
      case 'cornerRadius':
        final d = _parseRecipeFiniteDouble(value);
        if (d != null) out[key] = d.clamp(0.0, 0.5).toDouble();
      case 'detailCount':
        final d = _parseRecipeFiniteDouble(value);
        if (d != null) out[key] = d.round().clamp(4, 64);
      case 'detailAmplitude':
        final d = _parseRecipeFiniteDouble(value);
        if (d != null) out[key] = d.clamp(0.0, 0.4).toDouble();
      case 'shadowBlur':
        final d = _parseRecipeFiniteDouble(value);
        if (d != null) out[key] = d.clamp(0.0, 64.0).toDouble();
      case 'sparkleAccents':
        if (value is bool) {
          out[key] = value;
        } else if (value is String) {
          if (value.toLowerCase() == 'true') out[key] = true;
          if (value.toLowerCase() == 'false') out[key] = false;
        }
      default:
        out[key] = value;
    }
  }
  return out;
}

int _customBubbleCounter = 0;
String newCustomBubbleStyleId([String hint = 'style']) {
  final slug = hint
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
      .replaceAll(RegExp(r'-+'), '-')
      .replaceAll(RegExp(r'^-|-$'), '');
  final prefix = slug.isEmpty ? 'style' : slug.substring(0, slug.length > 20 ? 20 : slug.length);
  return 'cb-$prefix-${DateTime.now().microsecondsSinceEpoch}-${_customBubbleCounter++}';
}

/// Encodes one or multiple custom bubble styles into a self-contained JSON share
/// bundle (`.bcs-bubble.json` / `.bcs-bubbles.json`) for sharing with other users.
/// Any custom tails referenced by [CustomBubbleStyle.defaultCustomTailStyleId]
/// are automatically embedded under `bundledTails` so the full Frame+Tail combo
/// imports in a single click on another device.
String encodeCustomBubbleShareBundle(
  List<CustomBubbleStyle> styles, {
  String? bundleName,
  String? author,
  Iterable<CustomTailStyle>? extraTails,
}) {
  final tailMap = <String, CustomTailStyle>{};
  for (final s in styles) {
    final tid = s.defaultCustomTailStyleId;
    if (s.supportsTail &&
        s.resolvedDefaultTailStyle == TailStyle.custom &&
        tid != null &&
        tid.isNotEmpty) {
      final found = CustomTailLibrary.instance.styleFor(tid);
      if (found != null) tailMap[tid] = found;
    }
  }
  if (extraTails != null) {
    for (final t in extraTails) {
      tailMap[t.id] = t;
    }
  }
  final bundledTailsJson = tailMap.isEmpty
      ? null
      : [for (final t in tailMap.values) t.toJson()];
  if (styles.length == 1 && bundleName == null) {
    final style = styles.single;
    return const JsonEncoder.withIndent('  ').convert({
      'format': customBubbleSingleFormat,
      'schemaVersion': customBubbleSchemaVersion,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'style': style.toJson(),
      if (bundledTailsJson != null) 'bundledTails': bundledTailsJson,
    });
  }
  return const JsonEncoder.withIndent('  ').convert({
    'format': customBubblePackFormat,
    'schemaVersion': customBubbleSchemaVersion,
    'bundleName': (bundleName?.trim().isNotEmpty == true)
        ? bundleName!.trim()
        : '浪白自定义气泡样式包',
    if (author != null && author.trim().isNotEmpty) 'author': author.trim(),
    'exportedAt': DateTime.now().toUtc().toIso8601String(),
    'styles': [for (final style in styles) style.toJson()],
    if (bundledTailsJson != null) 'bundledTails': bundledTailsJson,
  });
}

class CustomBubbleImportResult {
  const CustomBubbleImportResult({
    required this.styles,
    this.bundledTails = const [],
    this.warnings = const [],
    this.bundleName = '',
    this.author = '',
  });

  final List<CustomBubbleStyle> styles;
  final List<CustomTailStyle> bundledTails;
  final List<String> warnings;
  final String bundleName;
  final String author;
}

/// Decodes either a single-style share file (`langbai-custom-bubble-style`),
/// a multi-style share pack (`langbai-custom-bubble-pack`), or a library backup
/// (`langbai-custom-bubble-library`).
CustomBubbleImportResult decodeCustomBubbleShareBundle(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('气泡样式包必须是有效的 JSON 对象');
  }
  final format = decoded['format']?.toString();
  final warnings = <String>[];
  final rawItems = <Map<String, dynamic>>[];

  if (format == customBubbleSingleFormat) {
    final style = decoded['style'];
    if (style is! Map<String, dynamic>) {
      throw const FormatException('单款气泡分享包缺少 style 对象');
    }
    rawItems.add(style);
  } else if (format == customBubblePackFormat ||
      format == customBubbleLibraryFormat) {
    final list = decoded['styles'];
    if (list is! List || list.isEmpty) {
      throw const FormatException('气泡样式包中没有有效的 styles 列表');
    }
    for (final entry in list) {
      if (entry is Map<String, dynamic>) {
        rawItems.add(entry);
      } else {
        warnings.add('已跳过格式异常的气泡条目');
      }
    }
  } else {
    throw const FormatException(
      '不是受支持的浪白自定义气泡样式包（需包含 format: "langbai-custom-bubble-style" 或 "langbai-custom-bubble-pack"）',
    );
  }

  final styles = <CustomBubbleStyle>[];
  for (var i = 0; i < rawItems.length; i++) {
    try {
      styles.add(CustomBubbleStyle.fromJson(rawItems[i]));
    } catch (error) {
      warnings.add('第 ${i + 1} 款气泡解析失败：$error');
    }
  }
  if (styles.isEmpty) {
    throw FormatException(
      warnings.isEmpty ? '没有可导入的有效自定义气泡样式' : warnings.join('；'),
    );
  }
  final bundledTails = <CustomTailStyle>[];
  if (decoded.containsKey('bundledTails')) {
    final rawTails = decoded['bundledTails'];
    if (rawTails is! List) {
      // R3-M05 & R4-L03: Reject non-list `bundledTails` (including explicit null)
      // instead of silently ignoring, matching CustomTailLibrary.
      throw const FormatException('气泡样式包的 bundledTails 字段必须是数组');
    }
    for (var i = 0; i < rawTails.length; i++) {
      final rawTail = rawTails[i];
      if (rawTail is! Map) {
        throw FormatException('第 ${i + 1} 款配套自定义尾巴格式无效');
      }
      try {
        bundledTails.add(
          CustomTailStyle.fromJson(Map<String, dynamic>.from(rawTail)),
        );
      } catch (error) {
        // H10: Do NOT silently swallow corrupted bundled tail entries.
        throw FormatException('第 ${i + 1} 款配套自定义尾巴解析失败：$error');
      }
    }
  }
  return CustomBubbleImportResult(
    styles: styles,
    bundledTails: bundledTails,
    warnings: warnings,
    bundleName:
        (decoded['bundleName'] ?? decoded['packName'])?.toString().trim() ?? '',
    author: decoded['author']?.toString().trim() ?? '',
  );
}

String customBubbleShareFileName(List<CustomBubbleStyle> styles) {
  if (styles.length == 1) {
    final safe = styles.single.name
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceFirst(RegExp(r'[. ]+$'), '');
    final base = safe.isEmpty ? '自定义气泡' : safe;
    return '$base.bcs-bubble.json';
  }
  return '浪白自定义气泡包-${styles.length}款.bcs-bubbles.json';
}

/// Concise specification shown inside the app and copyable for designers/AI.
String customBubbleImportSpecMarkdown() => '''# 浪白漫画字幕工坊 · 自定义气泡样式导入规范 (v1.0)

## 一、直接导入图片（推荐给画师与日常用户）
1. **图片格式**：透明底 **PNG**（推荐）或 **WebP**，单张建议 `<= 2 MB`。
2. **推荐尺寸**：横向/常规气泡建议 `600×360 px` ~ `1024×640 px`；描边线条尽量清晰、中心区域留出纯色/透明文字区。
3. **缩放模式**：
   - `nineSlice`（九宫格拉伸，推荐）：四角与边框粗细不变形，适合矩形/切角/圆角装饰框、对话栏、花边框；`slice` 建议设置在 `0.18–0.32` 之间（`left + right < 0.90`，`top + bottom < 0.90`）。
   - `stretch`（整体拉伸）：适合手绘云朵、涂鸦、水彩晕染等异形整体气泡。
4. **安全文字区（`textInset`）**：以气泡总宽高比例（`0.0–0.42`）定义文字排版内边距，软件的 **8–200 自动挡字号** 会严格在此区域内计算，避免文字压边框。
5. **气泡组合形态（`supportsTail` + `defaultTailStyle`）**：
   - **纯气泡框**（`supportsTail: false`）：适合旁白框、系统提示框或原图自带固定尖角的成品图；
   - **气泡框 + 尾巴组合**（`supportsTail: true`）：可同时绑定默认尾巴（`defaultTailStyle`: `curved`/`sharp`/`wavy`/`electric`/`thought`/`custom`、自定义尾巴 ID `defaultCustomTailStyleId`，以及默认长度/弯度/粗细），导出分享包时会自动内嵌所绑定的自定义尾巴（`bundledTails`），对方导入一个文件即可一键获得完整「框+尾」组合！

## 二、分享包 JSON 规范（`.bcs-bubble.json` / `.bcs-bubbles.json`）
单款分享使用 `format: "langbai-custom-bubble-style"`，多款合集使用 `format: "langbai-custom-bubble-pack"`：

```json
{
  "format": "langbai-custom-bubble-style",
  "schemaVersion": 1,
  "style": {
    "id": "cb-sakura-frame-01",
    "name": "樱花手绘框",
    "category": "情绪",
    "author": "画师名",
    "description": "柔和花瓣边，适合少女漫内心独白",
    "imageWidth": 800,
    "imageHeight": 480,
    "scaleMode": "nineSlice",
    "slice": { "left": 0.24, "top": 0.26, "right": 0.24, "bottom": 0.26 },
    "textInset": { "left": 0.14, "top": 0.18, "right": 0.14, "bottom": 0.18 },
    "supportsTail": false,
    "recommendedFont": "LXGW WenKai",
    "recommendedTextColor": "#4A2B38",
    "imageBase64": "<透明底PNG的Base64字符串>"
  }
}
```
''';

/// Global custom bubble library + decoded `ui.Image` cache for live preview
/// and offscreen PNG export. Also holds ephemeral project-embedded styles when
/// opening a `.bcs.json` shared from another user.
class CustomBubbleLibrary {
  CustomBubbleLibrary._();

  static final CustomBubbleLibrary instance = CustomBubbleLibrary._();

  final List<CustomBubbleStyle> _styles = <CustomBubbleStyle>[];
  final Map<String, CustomBubbleStyle> _byId = <String, CustomBubbleStyle>{};
  final Map<String, CustomBubbleStyle> _embedded = <String, CustomBubbleStyle>{};
  final Map<String, ui.Image> _decodedImages = <String, ui.Image>{};
  /// R3-M07: Exact bytes that produced each cached `ui.Image` in `_decodedImages`.
  final Map<String, Uint8List> _decodedImageSourceBytes = <String, Uint8List>{};
  final Map<String, Future<ui.Image?>> _pendingDecodes =
      <String, Future<ui.Image?>>{};
  final Map<String, int> _decodeEpoch = <String, int>{};
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  bool _loaded = false;
  Future<void>? _loadFuture;

  List<CustomBubbleStyle> get styles => List<CustomBubbleStyle>.unmodifiable(_styles);

  List<CustomBubbleStyle> get allAvailableStyles {
    final map = <String, CustomBubbleStyle>{
      for (final s in _embedded.values) s.id: s,
      for (final s in _styles) s.id: s,
    };
    return map.values.toList(growable: false);
  }

  static const Object _frozenScopeZoneKey = #_bcsFrozenCustomBubbleScope;
  static int _frozenScopeSeq = 0;

  /// M8-09: Allocates a process-wide unique frozen scope ID shared by both
  /// preview and export scopes so negative cache revisions can never collide.
  static int nextFrozenScopeId() => ++_frozenScopeSeq;

  /// Runs [action] in a Zone where [styleFor], [imageFor], and [activeRevision]
  /// resolve ONLY from the frozen export snapshot maps instead of live mutable
  /// global libraries (R22 & F21).
  static T runWithFrozenStyles<T>({
    required Map<String, CustomBubbleStyle> styles,
    required Map<String, ui.Image> images,
    int? scopeId,
    required T Function() action,
  }) =>
      runZoned(
        action,
        zoneValues: {
          _frozenScopeZoneKey: (
            id: scopeId ?? ++_frozenScopeSeq,
            styles: styles,
            images: images,
          ),
        },
      );

  ({int id, Map<String, CustomBubbleStyle> styles, Map<String, ui.Image> images})?
      get _frozenScope => Zone.current[_frozenScopeZoneKey] as ({
            int id,
            Map<String, CustomBubbleStyle> styles,
            Map<String, ui.Image> images,
          })?;

  /// Active cache revision for text layout & painters: returns a unique
  /// negative scope ID inside a frozen export Zone so live library edits never
  /// leak into frozen export layout caches (F21).
  int get activeRevision {
    final frozen = _frozenScope;
    return frozen != null ? -frozen.id : revision.value;
  }

  CustomBubbleStyle? styleFor(String? id) {
    if (id == null || id.isEmpty) return null;
    final frozen = _frozenScope;
    if (frozen != null) return frozen.styles[id];
    return _byId[id] ?? _embedded[id];
  }

  ui.Image? imageFor(String? id) {
    if (id == null || id.isEmpty) return null;
    final frozen = _frozenScope;
    if (frozen != null) return frozen.images[id];
    final style = styleFor(id);
    final cached = _decodedImages[id];
    if (cached != null) {
      if (style == null) return cached;
      final cachedBytes = _decodedImageSourceBytes[id];
      if (cachedBytes != null &&
          (identical(cachedBytes, style.bytes) ||
              listEquals(cachedBytes, style.bytes))) {
        if (!identical(cachedBytes, style.bytes)) {
          _decodedImageSourceBytes[id] = style.bytes;
        }
        return cached;
      }
      // R4-M07: Cached texture bytes do not match current effective style — evict!
      _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
      _pendingDecodes.remove(id);
      _decodedImageSourceBytes.remove(id);
      _disposeBubbleImageDeferred(_decodedImages.remove(id));
    }
    if (style != null && !_pendingDecodes.containsKey(id)) {
      // Kick off async decode so canvas repaints automatically once ready.
      ensureDecoded(style);
    }
    return null;
  }

  Future<ui.Image?> ensureDecoded(
    CustomBubbleStyle style, {
    bool notify = true,
  }) {
    final existing = _decodedImages[style.id];
    final existingBytes = _decodedImageSourceBytes[style.id];
    if (existing != null &&
        existingBytes != null &&
        (identical(existingBytes, style.bytes) ||
            listEquals(existingBytes, style.bytes))) {
      return Future<ui.Image?>.value(existing);
    }
    if (existing != null) {
      _decodeEpoch[style.id] = (_decodeEpoch[style.id] ?? 0) + 1;
      _pendingDecodes.remove(style.id);
      _decodedImageSourceBytes.remove(style.id);
      _disposeBubbleImageDeferred(_decodedImages.remove(style.id));
    }
    final inflight = _pendingDecodes[style.id];
    if (inflight != null) return inflight;
    final epoch = _decodeEpoch[style.id] ?? 0;
    final task = () async {
      try {
        final img = await decodeOriginalImage(style.bytes);
        final currentStyle = styleFor(style.id);
        if ((_decodeEpoch[style.id] ?? 0) != epoch ||
            currentStyle == null ||
            !identical(currentStyle.bytes, style.bytes)) {
          img.dispose();
          return _decodedImages[style.id];
        }
        final previous = _decodedImages[style.id];
        _decodedImages[style.id] = img;
        _decodedImageSourceBytes[style.id] = style.bytes;
        if (notify) revision.value++;
        _disposeBubbleImageDeferred(previous);
        return img;
      } catch (_) {
        return null;
      } finally {
        _pendingDecodes.remove(style.id);
      }
    }();
    _pendingDecodes[style.id] = task;
    return task;
  }

  Future<ui.Image?> ensureDecodedById(String? id, {bool notify = true}) {
    final style = styleFor(id);
    if (style == null) return Future<ui.Image?>.value(null);
    return ensureDecoded(style, notify: notify);
  }

  Future<void> ensureDecodedAll(
    Iterable<CustomBubbleStyle> items, {
    bool notify = true,
  }) async {
    final toDecode = [
      for (final s in items)
        if (!_decodedImages.containsKey(s.id)) s,
    ];
    if (toDecode.isEmpty) return;
    await Future.wait([
      for (final s in toDecode) ensureDecoded(s, notify: false),
    ]);
    if (notify) revision.value++;
  }

  Future<void> ensureDecodedIds(Iterable<String> ids) async {
    await ensureLoaded();
    final pending = [
      for (final id in ids)
        if (!_decodedImages.containsKey(id)) id,
    ];
    if (pending.isEmpty) return;
    await Future.wait([
      for (final id in pending) ensureDecodedById(id, notify: false),
    ]);
    revision.value++;
  }

  Future<CustomBubbleStyle> createFromImageBytes({
    String? id,
    required String name,
    required Uint8List bytes,
    String category = '自定义',
    String author = '',
    String description = '',
    String usageGuide = '',
    bool allowAiUse = true,
    Map<String, dynamic>? editorRecipe,
    CustomBubbleScaleMode scaleMode = CustomBubbleScaleMode.nineSlice,
    double sliceLeft = 0.25,
    double sliceTop = 0.25,
    double sliceRight = 0.25,
    double sliceBottom = 0.25,
    double textInsetLeft = 0.14,
    double textInsetTop = 0.16,
    double textInsetRight = 0.14,
    double textInsetBottom = 0.16,
    bool supportsTail = false,
    TailStyle defaultTailStyle = TailStyle.curved,
    String? defaultCustomTailStyleId,
    double defaultTailLength = TextStyleLimits.defaultTailLength,
    double defaultTailBend = TextStyleLimits.defaultTailBend,
    double defaultTailWidth = TextStyleLimits.defaultTailWidth,
    String? recommendedFont,
    int? recommendedTextColorValue,
    bool persist = true,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw ArgumentError('自定义气泡名称不能为空');
    final (safeLeft, safeRight) = _safeInsetPair(textInsetLeft, textInsetRight);
    final (safeTop, safeBottom) = _safeInsetPair(textInsetTop, textInsetBottom);
    final style = CustomBubbleStyle(
      id: (id != null && id.trim().isNotEmpty)
          ? id.trim()
          : newCustomBubbleStyleId(trimmed),
      name: trimmed,
      bytes: bytes,
      imageWidth: 0,
      imageHeight: 0,
      createdAt: DateTime.now().toUtc(),
      category: category.trim().isEmpty ? '自定义' : category.trim(),
      author: author.trim(),
      description: description.trim(),
      usageGuide:
          usageGuide.trim().isNotEmpty ? usageGuide.trim() : description.trim(),
      allowAiUse: allowAiUse,
      editorRecipe: editorRecipe,
      scaleMode: scaleMode,
      sliceLeft: sliceLeft.clamp(0.05, 0.45),
      sliceTop: sliceTop.clamp(0.05, 0.45),
      sliceRight: sliceRight.clamp(0.05, 0.45),
      sliceBottom: sliceBottom.clamp(0.05, 0.45),
      textInsetLeft: safeLeft,
      textInsetTop: safeTop,
      textInsetRight: safeRight,
      textInsetBottom: safeBottom,
      supportsTail: supportsTail,
      defaultTailStyle: defaultTailStyle,
      defaultCustomTailStyleId: defaultCustomTailStyleId,
      defaultTailLength: defaultTailLength.clamp(
        TextStyleLimits.minTailLength,
        TextStyleLimits.maxTailLength,
      ),
      defaultTailBend: defaultTailBend.clamp(
        TextStyleLimits.minTailBend,
        TextStyleLimits.maxTailBend,
      ),
      defaultTailWidth: defaultTailWidth.clamp(
        TextStyleLimits.minTailWidth,
        TextStyleLimits.maxTailWidth,
      ),
      recommendedFont: recommendedFont,
      recommendedTextColorValue: recommendedTextColorValue,
    );
    return upsert(style, persist: persist);
  }

  Future<void> ensureLoaded({bool force = false}) {
    if (_loaded && !force) return Future<void>.value();
    if (!force && _loadFuture != null) return _loadFuture!;
    final future = () async {
      try {
        final loaded = await implementation.loadCustomBubbleLibrary();
        if (force) {
          for (final id in _decodedImages.keys.toList()) {
            if (!_embedded.containsKey(id)) {
              _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
              _pendingDecodes.remove(id);
              _decodedImageSourceBytes.remove(id);
              _disposeBubbleImageDeferred(_decodedImages.remove(id));
            }
          }
        }
        _styles
          ..clear()
          ..addAll(loaded);
        _byId
          ..clear()
          ..addEntries(loaded.map((s) => MapEntry(s.id, s)));
        // R4-M07: Evict any decoded texture whose source bytes no longer match
        // the effective `styleFor(id)` (e.g. cold-start global style overriding
        // an earlier embedded style with the same ID).
        for (final id in _decodedImages.keys.toList()) {
          final effective = styleFor(id);
          final cachedBytes = _decodedImageSourceBytes[id];
          final matches = effective != null &&
              cachedBytes != null &&
              (identical(cachedBytes, effective.bytes) ||
                  listEquals(cachedBytes, effective.bytes));
          if (!matches) {
            _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
            _pendingDecodes.remove(id);
            _decodedImageSourceBytes.remove(id);
            _disposeBubbleImageDeferred(_decodedImages.remove(id));
          }
        }
        _loaded = true;
        revision.value++;
      } finally {
        _loadFuture = null;
      }
    }();
    _loadFuture = future;
    return future;
  }

  @visibleForTesting
  Future<void> Function(List<CustomBubbleStyle> styles)? debugSaveOverride;

  Future<void>? _activeMutation;
  final List<({Future<void> done, Object? Function() error})> _activeJobs = [];
  bool _rejectNewWritesForClose = false;

  void setRejectNewWritesForClose(bool reject) {
    _rejectNewWritesForClose = reject;
  }

  bool get hasPendingMutations =>
      _activeJobs.isNotEmpty || _activeMutation != null;

  Future<T> _runSerialized<T>(
    Future<T> Function() action, {
    bool allowDuringClose = false,
  }) async {
    if (!allowDuringClose && _rejectNewWritesForClose) {
      throw StateError('窗口正在保存并关闭，已拒绝新的自定义气泡库写入');
    }
    final completer = Completer<void>();
    Object? caughtError;
    final job = (done: completer.future, error: () => caughtError);
    _activeJobs.add(job);
    try {
      while (_activeMutation != null) {
        try {
          await _activeMutation;
        } catch (_) {}
      }
      _activeMutation = completer.future;
      return await action();
    } catch (error) {
      caughtError = error;
      rethrow;
    } finally {
      if (identical(_activeMutation, completer.future)) {
        _activeMutation = null;
      }
      if (!completer.isCompleted) completer.complete();
      _activeJobs.remove(job);
    }
  }

  Future<void> _persistStyles(List<CustomBubbleStyle> styles) =>
      (debugSaveOverride ?? implementation.saveCustomBubbleLibrary)(styles);

  /// Waits for any in-flight bubble library mutation transaction to settle (H09/R3-M10).
  Future<void> waitForPendingMutations({bool propagateError = false}) async {
    Object? firstError;
    while (_activeJobs.isNotEmpty || _activeMutation != null) {
      final snapshot = List.of(_activeJobs);
      if (snapshot.isNotEmpty) {
        await Future.wait([for (final j in snapshot) j.done]);
        for (final j in snapshot) {
          final err = j.error();
          if (err != null && firstError == null) {
            firstError = err;
          }
        }
      } else if (_activeMutation != null) {
        try {
          await _activeMutation;
        } catch (_) {}
      }
    }
    if (propagateError && firstError != null) {
      throw StateError('自定义气泡库保存事务失败：$firstError');
    }
  }

  Future<CustomBubbleStyle> upsert(
    CustomBubbleStyle style, {
    bool persist = true,
    bool notify = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        final decoded = await decodeOriginalImage(style.bytes);
        try {
          // F25: Always normalize insets/slices via copyWith even when dimensions are set.
          final normalized = style.copyWith(
            imageWidth: style.imageWidth > 0 ? style.imageWidth : decoded.width,
            imageHeight:
                style.imageHeight > 0 ? style.imageHeight : decoded.height,
          );
          final nextStyles = List<CustomBubbleStyle>.of(_styles);
          final idx = nextStyles.indexWhere((s) => s.id == normalized.id);
          if (idx >= 0) {
            nextStyles[idx] = normalized;
          } else {
            nextStyles.insert(0, normalized);
          }
          if (persist) {
            await _persistStyles(nextStyles);
          }
          _decodeEpoch[normalized.id] = (_decodeEpoch[normalized.id] ?? 0) + 1;
          _pendingDecodes.remove(normalized.id);
          final oldImg = _decodedImages[normalized.id];
          _decodedImages[normalized.id] = decoded;
          _decodedImageSourceBytes[normalized.id] = normalized.bytes;
          _styles
            ..clear()
            ..addAll(nextStyles);
          _byId[normalized.id] = normalized;
          _loaded = true;
          if (notify) revision.value++;
          _disposeBubbleImageDeferred(oldImg);
          return normalized;
        } catch (_) {
          decoded.dispose();
          rethrow;
        }
      });

  Future<List<CustomBubbleStyle>> upsertAll(
    Iterable<CustomBubbleStyle> incoming, {
    bool persist = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        // Deduplicate by ID (last wins) before decoding/committing.
        final dedupedById = <String, CustomBubbleStyle>{};
        for (final style in incoming) {
          dedupedById[style.id] = style;
        }
        final uniqueList = dedupedById.values.toList(growable: false);
        final saved = <CustomBubbleStyle>[];
        final decodedById = <String, ui.Image>{};
        try {
          for (final style in uniqueList) {
            final decoded = await decodeOriginalImage(style.bytes);
            decodedById[style.id] = decoded;
            final normalized = style.copyWith(
              imageWidth:
                  style.imageWidth > 0 ? style.imageWidth : decoded.width,
              imageHeight:
                  style.imageHeight > 0 ? style.imageHeight : decoded.height,
            );
            saved.add(normalized);
          }
          final nextStyles = List<CustomBubbleStyle>.of(_styles);
          for (final normalized in saved) {
            final idx = nextStyles.indexWhere((s) => s.id == normalized.id);
            if (idx >= 0) {
              nextStyles[idx] = normalized;
            } else {
              nextStyles.insert(0, normalized);
            }
          }
          if (persist) {
            await _persistStyles(nextStyles);
          }
          final bytesById = {for (final s in saved) s.id: s.bytes};
          final toDispose = <ui.Image>[];
          for (final entry in decodedById.entries) {
            _decodeEpoch[entry.key] = (_decodeEpoch[entry.key] ?? 0) + 1;
            _pendingDecodes.remove(entry.key);
            final oldImg = _decodedImages[entry.key];
            if (oldImg != null) toDispose.add(oldImg);
            _decodedImages[entry.key] = entry.value;
            final srcBytes = bytesById[entry.key];
            if (srcBytes != null) {
              _decodedImageSourceBytes[entry.key] = srcBytes;
            }
          }
          _styles
            ..clear()
            ..addAll(nextStyles);
          _byId
            ..clear()
            ..addEntries(nextStyles.map((s) => MapEntry(s.id, s)));
          _loaded = true;
          revision.value++;
          for (final img in toDispose) {
            _disposeBubbleImageDeferred(img);
          }
          return saved;
        } catch (_) {
          for (final img in decodedById.values) {
            img.dispose();
          }
          rethrow;
        }
      });

  Future<void> remove(String id, {bool persist = true}) =>
      _runSerialized(() async {
        await ensureLoaded();
        final nextStyles =
            _styles.where((s) => s.id != id).toList(growable: false);
        ui.Image? embeddedDecoded;
        final embeddedFallback = _embedded[id];
        if (embeddedFallback != null) {
          try {
            embeddedDecoded = await decodeOriginalImage(embeddedFallback.bytes);
          } catch (_) {
            embeddedDecoded = null;
          }
        }
        try {
          if (persist) {
            await _persistStyles(nextStyles);
          }
          // M08 & R3-M06: Re-check whether `_embedded[id]` changed during disk
          // persist or re-decode before synchronously publishing.
          var expectedEmbedded = embeddedFallback;
          if (!identical(_embedded[id], expectedEmbedded)) {
            embeddedDecoded?.dispose();
            embeddedDecoded = null;
            expectedEmbedded = _embedded[id];
            if (expectedEmbedded != null) {
              try {
                embeddedDecoded =
                    await decodeOriginalImage(expectedEmbedded.bytes);
              } catch (_) {}
            }
          }
          _styles
            ..clear()
            ..addAll(nextStyles);
          _byId.remove(id);
          _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
          _pendingDecodes.remove(id);
          final removedImg = _decodedImages.remove(id);
          _decodedImageSourceBytes.remove(id);
          var needsLiveDecode = false;
          final liveEmb = _embedded[id];
          if (liveEmb != null) {
            if (embeddedDecoded != null &&
                expectedEmbedded != null &&
                listEquals(liveEmb.bytes, expectedEmbedded.bytes)) {
              _decodedImages[id] = embeddedDecoded;
              _decodedImageSourceBytes[id] = liveEmb.bytes;
            } else {
              embeddedDecoded?.dispose();
              needsLiveDecode = true;
            }
          } else {
            embeddedDecoded?.dispose();
          }
          revision.value++;
          _disposeBubbleImageDeferred(removedImg);
          if (needsLiveDecode) {
            unawaited(ensureDecodedById(id));
          }
        } catch (_) {
          embeddedDecoded?.dispose();
          rethrow;
        }
      });

  /// Atomically replaces the persisted custom bubble library with [snapshot]
  /// (used for Agent timeline rollback / restore).
  Future<void> replaceAll(
    Iterable<CustomBubbleStyle> snapshot, {
    bool persist = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        final deduped = <String, CustomBubbleStyle>{};
        for (final s in snapshot) {
          deduped[s.id] = s.copyWith();
        }
        final nextList = deduped.values.toList(growable: false);
        final decodedNext = <String, ui.Image>{};
        try {
          for (final style in nextList) {
            try {
              final decoded = await decodeOriginalImage(style.bytes);
              decodedNext[style.id] = decoded;
            } catch (_) {
              // Allow non-decodable legacy entries to remain persisted while
              // keeping the commit atomic.
            }
          }
          final nextIds = {for (final s in nextList) s.id};
          // R21: For any ID that used to exist globally (or had cached image)
          // and is falling back to an embedded project style, pre-decode the
          // embedded image so imageFor(id) never serves stale deleted global pixels.
          final embeddedFallbackImages = <String, ui.Image>{};
          final embeddedFallbackBytes = <String, Uint8List>{};
          try {
            for (final id in _embedded.keys) {
              if (!nextIds.contains(id)) {
                final embedded = _embedded[id]!;
                try {
                  embeddedFallbackImages[id] =
                      await decodeOriginalImage(embedded.bytes);
                  embeddedFallbackBytes[id] = embedded.bytes;
                } catch (_) {}
              }
            }
          } catch (_) {
            for (final img in embeddedFallbackImages.values) {
              img.dispose();
            }
            rethrow;
          }
          if (persist) {
            try {
              await _persistStyles(nextList);
            } catch (_) {
              for (final img in embeddedFallbackImages.values) {
                img.dispose();
              }
              rethrow;
            }
          }
          final toDispose = <ui.Image>[];
          final staleEmbeddedToDecode = <String>[];
          for (final id in _decodedImages.keys.toList()) {
            if (!nextIds.contains(id)) {
              _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
              _pendingDecodes.remove(id);
              final img = _decodedImages.remove(id);
              _decodedImageSourceBytes.remove(id);
              if (img != null) toDispose.add(img);
            }
          }
          for (final entry in embeddedFallbackImages.entries) {
            final liveEmb = _embedded[entry.key];
            final expectedBytes = embeddedFallbackBytes[entry.key];
            if (liveEmb != null &&
                expectedBytes != null &&
                listEquals(liveEmb.bytes, expectedBytes)) {
              _decodedImages[entry.key] = entry.value;
              _decodedImageSourceBytes[entry.key] = expectedBytes;
            } else {
              toDispose.add(entry.value);
              if (liveEmb != null) staleEmbeddedToDecode.add(entry.key);
            }
          }
          for (final style in nextList) {
            _decodeEpoch[style.id] = (_decodeEpoch[style.id] ?? 0) + 1;
            _pendingDecodes.remove(style.id);
            final old = _decodedImages.remove(style.id);
            _decodedImageSourceBytes.remove(style.id);
            if (old != null) toDispose.add(old);
            final nextImg = decodedNext[style.id];
            if (nextImg != null) {
              _decodedImages[style.id] = nextImg;
              _decodedImageSourceBytes[style.id] = style.bytes;
            }
          }
          _styles
            ..clear()
            ..addAll(nextList);
          _byId
            ..clear()
            ..addEntries(nextList.map((s) => MapEntry(s.id, s)));
          revision.value++;
          for (final img in toDispose) {
            _disposeBubbleImageDeferred(img);
          }
          for (final id in staleEmbeddedToDecode) {
            unawaited(ensureDecodedById(id));
          }
        } catch (_) {
          for (final img in decodedNext.values) {
            img.dispose();
          }
          rethrow;
        }
      });

  /// Unlocked two-phase bubble stage — MUST ONLY be called from inside [_runSerialized].
  /// Persists disk WITHOUT mutating `_styles`/`_byId`/`_decodedImages`/`revision` yet (F04).
  Future<({
    List<CustomBubbleStyle> saved,
    Map<String, CustomBubbleStyle?> previousById,
    List<CustomBubbleStyle> nextStyles,
    Map<String, ui.Image> decodedById,
    bool persist,
  })> _stageUpsertAllUnlocked(
    Iterable<CustomBubbleStyle> items, {
    bool persist = true,
  }) async {
    await ensureLoaded();
    final dedupedById = <String, CustomBubbleStyle>{};
    for (final style in items) {
      dedupedById[style.id] = style;
    }
    final incoming = dedupedById.values.toList(growable: false);
    final previousById = <String, CustomBubbleStyle?>{
      for (final style in incoming) style.id: _byId[style.id],
    };
    final decodedById = <String, ui.Image>{};
    final saved = <CustomBubbleStyle>[];
    try {
      for (final style in incoming) {
        final decoded = await decodeOriginalImage(style.bytes);
        decodedById[style.id] = decoded;
        // F25: copyWith applies unified normalizeBubbleInsetPair (0.84) & slice clamp.
        saved.add(
          style.copyWith(
            imageWidth: decoded.width,
            imageHeight: decoded.height,
          ),
        );
      }
      final nextStyles = List<CustomBubbleStyle>.of(_styles);
      for (final s in saved) {
        final existingIdx = nextStyles.indexWhere((e) => e.id == s.id);
        if (existingIdx >= 0) {
          nextStyles[existingIdx] = s;
        } else {
          nextStyles.add(s);
        }
      }
      if (persist) {
        await _persistStyles(nextStyles);
      }
      return (
        saved: saved,
        previousById: previousById,
        nextStyles: nextStyles,
        decodedById: decodedById,
        persist: persist,
      );
    } catch (_) {
      for (final img in decodedById.values) {
        img.dispose();
      }
      rethrow;
    }
  }

  void _publishStagedUpsertUnlocked({
    required List<CustomBubbleStyle> nextStyles,
    required Map<String, ui.Image> decodedById,
  }) {
    final bytesById = {for (final s in nextStyles) s.id: s.bytes};
    final toDispose = <ui.Image>[];
    for (final entry in decodedById.entries) {
      _decodeEpoch[entry.key] = (_decodeEpoch[entry.key] ?? 0) + 1;
      _pendingDecodes.remove(entry.key);
      final oldImg = _decodedImages[entry.key];
      if (oldImg != null) toDispose.add(oldImg);
      _decodedImages[entry.key] = entry.value;
      final srcBytes = bytesById[entry.key];
      if (srcBytes != null) {
        _decodedImageSourceBytes[entry.key] = srcBytes;
      }
    }
    _styles
      ..clear()
      ..addAll(nextStyles);
    _byId
      ..clear()
      ..addEntries(nextStyles.map((s) => MapEntry(s.id, s)));
    _loaded = true;
    revision.value++;
    for (final img in toDispose) {
      _disposeBubbleImageDeferred(img);
    }
  }

  /// Unlocked two-phase stage for scoped per-ID delta (`null` = delete) against
  /// LIVE `_styles`/`_byId` INSIDE [_runSerialized] (F03/F04/F24).
  Future<({
    Map<String, CustomBubbleStyle?> targetById,
    List<CustomBubbleStyle> nextStyles,
    Map<String, ui.Image> decodedById,
    Map<String, Uint8List> decodedSourceBytesById,
    bool persist,
  })> _stageDeltaUnlocked(
    Map<String, CustomBubbleStyle?> targetById, {
    bool persist = true,
  }) async {
    await ensureLoaded();
    final nextStyles = List<CustomBubbleStyle>.of(_styles);
    final previousEmbeddedById = <String, CustomBubbleStyle?>{
      for (final id in targetById.keys) id: _embedded[id],
    };
    final decodedById = <String, ui.Image>{};
    final decodedSourceBytesById = <String, Uint8List>{};
    try {
      for (final entry in targetById.entries) {
        final id = entry.key;
        final rawStyle = entry.value;
        if (rawStyle == null) {
          nextStyles.removeWhere((s) => s.id == id);
          final embedded = previousEmbeddedById[id];
          if (embedded != null) {
            try {
              decodedById[id] = await decodeOriginalImage(embedded.bytes);
              decodedSourceBytesById[id] = embedded.bytes;
            } catch (_) {}
          }
        } else {
          final normalized = rawStyle.copyWith();
          final existingIdx = nextStyles.indexWhere((s) => s.id == id);
          if (existingIdx >= 0) {
            nextStyles[existingIdx] = normalized;
          } else {
            nextStyles.add(normalized);
          }
          try {
            decodedById[id] = await decodeOriginalImage(normalized.bytes);
            decodedSourceBytesById[id] = normalized.bytes;
          } catch (_) {}
        }
      }
      if (persist) {
        await _persistStyles(nextStyles);
      }
      // M08: Re-check if `_embedded[id]` changed while persisting disk.
      for (final entry in targetById.entries) {
        if (entry.value == null &&
            !identical(_embedded[entry.key], previousEmbeddedById[entry.key])) {
          decodedById.remove(entry.key)?.dispose();
          decodedSourceBytesById.remove(entry.key);
          final latestEmbedded = _embedded[entry.key];
          if (latestEmbedded != null) {
            try {
              decodedById[entry.key] =
                  await decodeOriginalImage(latestEmbedded.bytes);
              decodedSourceBytesById[entry.key] = latestEmbedded.bytes;
            } catch (_) {}
          }
        }
      }
      return (
        targetById: Map<String, CustomBubbleStyle?>.of(targetById),
        nextStyles: nextStyles,
        decodedById: decodedById,
        decodedSourceBytesById: decodedSourceBytesById,
        persist: persist,
      );
    } catch (_) {
      for (final img in decodedById.values) {
        img.dispose();
      }
      rethrow;
    }
  }

  void _publishStagedDeltaUnlocked({
    required Map<String, CustomBubbleStyle?> targetById,
    required List<CustomBubbleStyle> nextStyles,
    required Map<String, ui.Image> decodedById,
    required Map<String, Uint8List> decodedSourceBytesById,
  }) {
    if (targetById.isEmpty) return;
    final toDispose = <ui.Image>[];
    final staleEmbeddedToDecode = <String>[];
    for (final entry in targetById.entries) {
      final id = entry.key;
      _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
      _pendingDecodes.remove(id);
      final oldImg = _decodedImages.remove(id);
      _decodedImageSourceBytes.remove(id);
      if (oldImg != null) toDispose.add(oldImg);
      final nextImg = decodedById[id];
      final stagedBytes = decodedSourceBytesById[id];
      if (entry.value == null) {
        // R3-M06: Synchronously verify `_embedded[id]` still matches staged bytes.
        final liveEmb = _embedded[id];
        if (liveEmb != null) {
          if (nextImg != null &&
              stagedBytes != null &&
              listEquals(liveEmb.bytes, stagedBytes)) {
            _decodedImages[id] = nextImg;
            _decodedImageSourceBytes[id] = stagedBytes;
          } else {
            if (nextImg != null) toDispose.add(nextImg);
            staleEmbeddedToDecode.add(id);
          }
        } else if (nextImg != null) {
          toDispose.add(nextImg);
        }
      } else if (nextImg != null && stagedBytes != null) {
        _decodedImages[id] = nextImg;
        _decodedImageSourceBytes[id] = stagedBytes;
      } else if (nextImg != null) {
        toDispose.add(nextImg);
      }
    }
    _styles
      ..clear()
      ..addAll(nextStyles);
    _byId
      ..clear()
      ..addEntries(nextStyles.map((s) => MapEntry(s.id, s)));
    _loaded = true;
    revision.value++;
    for (final img in toDispose) {
      _disposeBubbleImageDeferred(img);
    }
    for (final id in staleEmbeddedToDecode) {
      unawaited(ensureDecodedById(id));
    }
  }

  /// Atomically runs a scoped delta across Bubble and/or Tail libraries under
  /// the fixed two-library lock order (Tail -> Bubble) with optional in-lock
  /// conflict validation (`validateInLock`) and two-phase disk persistence +
  /// rollback (F03, F18, F24).
  ///
  /// Returning `null` from [prepareInLock] aborts cleanly with zero writes.
  Future<T> runCombinedDeltaTransaction<T>({
    required T Function(
      Map<String, CustomBubbleStyle> liveBubbles,
      Map<String, CustomTailStyle> liveTails,
    )? validateInLock,
    required ({
      Map<String, CustomBubbleStyle?> bubbleDelta,
      Map<String, CustomTailStyle?> tailDelta,
    })? Function(
      Map<String, CustomBubbleStyle> liveBubbles,
      Map<String, CustomTailStyle> liveTails,
    ) prepareInLock,
    required T Function() onCommitted,
    bool persist = true,
  }) {
    if (_rejectNewWritesForClose) {
      return Future.error(
        StateError('窗口正在保存并关闭，已拒绝新的自定义气泡库写入'),
      );
    }
    return CustomTailLibrary.instance.runWithLock(() async {
      return _runSerialized(() async {
        await ensureLoaded();
        final liveBubbles = Map<String, CustomBubbleStyle>.unmodifiable(_byId);
        final liveTails = CustomTailLibrary.instance.snapshotByIdUnlocked();
        if (validateInLock != null) {
          final early = validateInLock(liveBubbles, liveTails);
          if (early != null) return early;
        }
        final plan = prepareInLock(liveBubbles, liveTails);
        if (plan == null) return onCommitted();
        final hasTailDelta = plan.tailDelta.isNotEmpty;
        final hasBubbleDelta = plan.bubbleDelta.isNotEmpty;
        StagedCustomTailCommit? stagedTail;
        try {
          if (hasTailDelta) {
            stagedTail = await CustomTailLibrary.instance.stageDeltaUnlocked(
              plan.tailDelta,
              persist: persist,
            );
          }
          ({
            Map<String, CustomBubbleStyle?> targetById,
            List<CustomBubbleStyle> nextStyles,
            Map<String, ui.Image> decodedById,
            Map<String, Uint8List> decodedSourceBytesById,
            bool persist,
          })? stagedBubble;
          if (hasBubbleDelta) {
            stagedBubble = await _stageDeltaUnlocked(
              plan.bubbleDelta,
              persist: persist,
            );
          }
          // Both disk writes succeeded — publish both memory maps synchronously.
          if (stagedTail != null) {
            CustomTailLibrary.instance.publishStagedCommitUnlocked(stagedTail);
          }
          if (stagedBubble != null) {
            _publishStagedDeltaUnlocked(
              targetById: stagedBubble.targetById,
              nextStyles: stagedBubble.nextStyles,
              decodedById: stagedBubble.decodedById,
              decodedSourceBytesById: stagedBubble.decodedSourceBytesById,
            );
          }
          return onCommitted();
        } catch (commitError) {
          if (stagedTail != null) {
            try {
              await CustomTailLibrary.instance
                  .rollbackStagedCommitUnlocked(stagedTail);
            } catch (rollbackError) {
              throw StateError(
                '同步更新自定义气泡/尾巴失败（$commitError），且回滚配套尾巴失败（$rollbackError）',
              );
            }
          }
          rethrow;
        }
      }, allowDuringClose: true);
    });
  }

  /// Atomically commits a bubble style together with an optional inline tail
  /// under a fixed two-library lock order (Tail -> Bubble) using two-phase
  /// staged persistence so neither library is visible in memory before BOTH
  /// disk writes succeed (R02, R03, F04, F14).
  Future<({
    CustomBubbleStyle savedBubble,
    CustomBubbleStyle? previousBubble,
    CustomTailStyle? savedTail,
    CustomTailStyle? previousTail,
  })> upsertWithOptionalTailAtomic({
    required CustomBubbleStyle style,
    CustomTailStyle? inlineTail,
    bool persist = true,
  }) async {
    if (inlineTail == null) {
      return _runSerialized(() async {
        final staged = await _stageUpsertAllUnlocked([style], persist: persist);
        _publishStagedUpsertUnlocked(
          nextStyles: staged.nextStyles,
          decodedById: staged.decodedById,
        );
        return (
          savedBubble: staged.saved.first,
          previousBubble: staged.previousById[style.id],
          savedTail: null,
          previousTail: null,
        );
      });
    }
    if (_rejectNewWritesForClose) {
      return Future.error(
        StateError('窗口正在保存并关闭，已拒绝新的自定义气泡库写入'),
      );
    }
    return CustomTailLibrary.instance.runWithLock(() async {
      return _runSerialized(() async {
        await ensureLoaded();
        // R3-H08: Protect existing image tails from accidental overwrite by an
        // inline vector tail definition inside the exclusive Tail -> Bubble lock.
        final existingTail = CustomTailLibrary.instance.styleFor(inlineTail.id);
        if (existingTail != null &&
            existingTail.kind == CustomTailKind.image &&
            inlineTail.kind == CustomTailKind.vector) {
          throw StateError(
            '自定义尾巴「${existingTail.name}」（ID: ${inlineTail.id}）为图片尾巴，禁止通过内联矢量 customTail 覆盖；请改用 defaultCustomTailStyleId 绑定或使用 update_custom_tail',
          );
        }
        // Pre-validate bubble bytes before persisting the tail so a bad bubble
        // image fails cleanly without ever writing the tail library.
        final probe = await decodeOriginalImage(style.bytes);
        probe.dispose();
        final stagedTail = await CustomTailLibrary.instance
            .stageUpsertAllUnlocked([inlineTail], persist: persist);
        try {
          final stagedBubble =
              await _stageUpsertAllUnlocked([style], persist: persist);
          // F04: Publish both libraries synchronously ONLY after both disk
          // writes succeeded.
          CustomTailLibrary.instance.publishStagedCommitUnlocked(stagedTail);
          _publishStagedUpsertUnlocked(
            nextStyles: stagedBubble.nextStyles,
            decodedById: stagedBubble.decodedById,
          );
          return (
            savedBubble: stagedBubble.saved.first,
            previousBubble: stagedBubble.previousById[style.id],
            savedTail: stagedTail.saved.first,
            previousTail: stagedTail.previousById[inlineTail.id],
          );
        } catch (bubbleError) {
          try {
            await CustomTailLibrary.instance
                .rollbackStagedCommitUnlocked(stagedTail);
          } catch (rollbackError) {
            throw StateError(
              '保存自定义气泡失败（$bubbleError），且回滚配套尾巴失败（$rollbackError）',
            );
          }
          rethrow;
        }
      }, allowDuringClose: true);
    });
  }

  /// H02: Reads live `existing` and commits an updated bubble (with optional
  /// inline tail) atomically INSIDE the fixed Tail -> Bubble lock order so
  /// concurrent manual edits to unrelated fields are never overwritten.
  Future<({
    CustomBubbleStyle savedBubble,
    CustomBubbleStyle? previousBubble,
    CustomTailStyle? savedTail,
    CustomTailStyle? previousTail,
  })> updateByIdWithOptionalTailAtomic({
    required String styleId,
    required Future<({CustomBubbleStyle style, CustomTailStyle? inlineTail})>
        Function(CustomBubbleStyle liveExisting) transform,
    bool persist = true,
  }) {
    if (_rejectNewWritesForClose) {
      return Future.error(
        StateError('窗口正在保存并关闭，已拒绝新的自定义气泡库写入'),
      );
    }
    return CustomTailLibrary.instance.runWithLock(() async {
      return _runSerialized(() async {
        await ensureLoaded();
        final live = _byId[styleId] ?? _embedded[styleId];
        if (live == null) {
          throw StateError('未找到自定义气泡：$styleId');
        }
        final built = await transform(live);
        final style = built.style;
        final inlineTail = built.inlineTail;
        if (inlineTail == null) {
          final staged = await _stageUpsertAllUnlocked([style], persist: persist);
          _publishStagedUpsertUnlocked(
            nextStyles: staged.nextStyles,
            decodedById: staged.decodedById,
          );
          return (
            savedBubble: staged.saved.first,
            previousBubble: staged.previousById[style.id],
            savedTail: null,
            previousTail: null,
          );
        }
        // R3-H08: Protect existing image tails inside the exclusive lock.
        final existingTail = CustomTailLibrary.instance.styleFor(inlineTail.id);
        if (existingTail != null &&
            existingTail.kind == CustomTailKind.image &&
            inlineTail.kind == CustomTailKind.vector) {
          throw StateError(
            '自定义尾巴「${existingTail.name}」（ID: ${inlineTail.id}）为图片尾巴，禁止通过内联矢量 customTail 覆盖；请改用 defaultCustomTailStyleId 绑定或使用 update_custom_tail',
          );
        }
        final probe = await decodeOriginalImage(style.bytes);
        probe.dispose();
        final stagedTail = await CustomTailLibrary.instance
            .stageUpsertAllUnlocked([inlineTail], persist: persist);
        try {
          final stagedBubble =
              await _stageUpsertAllUnlocked([style], persist: persist);
          CustomTailLibrary.instance.publishStagedCommitUnlocked(stagedTail);
          _publishStagedUpsertUnlocked(
            nextStyles: stagedBubble.nextStyles,
            decodedById: stagedBubble.decodedById,
          );
          return (
            savedBubble: stagedBubble.saved.first,
            previousBubble: stagedBubble.previousById[style.id],
            savedTail: stagedTail.saved.first,
            previousTail: stagedTail.previousById[inlineTail.id],
          );
        } catch (bubbleError) {
          try {
            await CustomTailLibrary.instance
                .rollbackStagedCommitUnlocked(stagedTail);
          } catch (rollbackError) {
            throw StateError(
              '更新自定义气泡失败（$bubbleError），且回滚配套尾巴失败（$rollbackError）',
            );
          }
          rethrow;
        }
      }, allowDuringClose: true);
    });
  }

  /// Serialized remove returning the removed style (if any) for scoped AI checkpoints (R02).
  Future<CustomBubbleStyle?> removeWithDelta(
    String id, {
    bool persist = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        final existing = _byId[id];
        if (existing == null) return null;
        final nextStyles =
            _styles.where((s) => s.id != id).toList(growable: false);
        ui.Image? embeddedDecoded;
        final embeddedFallback = _embedded[id];
        if (embeddedFallback != null) {
          try {
            embeddedDecoded = await decodeOriginalImage(embeddedFallback.bytes);
          } catch (_) {
            embeddedDecoded = null;
          }
        }
        try {
          if (persist) {
            await _persistStyles(nextStyles);
          }
          // M08 & R3-M06: Re-check whether `_embedded[id]` changed during disk
          // persist or re-decode before synchronously publishing.
          var expectedEmbedded = embeddedFallback;
          if (!identical(_embedded[id], expectedEmbedded)) {
            embeddedDecoded?.dispose();
            embeddedDecoded = null;
            expectedEmbedded = _embedded[id];
            if (expectedEmbedded != null) {
              try {
                embeddedDecoded =
                    await decodeOriginalImage(expectedEmbedded.bytes);
              } catch (_) {}
            }
          }
          _styles
            ..clear()
            ..addAll(nextStyles);
          _byId.remove(id);
          _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
          _pendingDecodes.remove(id);
          final removedImg = _decodedImages.remove(id);
          _decodedImageSourceBytes.remove(id);
          var needsLiveDecode = false;
          final liveEmb = _embedded[id];
          if (liveEmb != null) {
            if (embeddedDecoded != null &&
                expectedEmbedded != null &&
                listEquals(liveEmb.bytes, expectedEmbedded.bytes)) {
              _decodedImages[id] = embeddedDecoded;
              _decodedImageSourceBytes[id] = liveEmb.bytes;
            } else {
              embeddedDecoded?.dispose();
              needsLiveDecode = true;
            }
          } else {
            embeddedDecoded?.dispose();
          }
          revision.value++;
          _disposeBubbleImageDeferred(removedImg);
          if (needsLiveDecode) {
            unawaited(ensureDecodedById(id));
          }
          return existing;
        } catch (_) {
          embeddedDecoded?.dispose();
          rethrow;
        }
      });

  /// Atomically imports a combined custom bubble + bundled tail share bundle
  /// under a fixed two-library lock order (Tail -> Bubble), returning per-ID
  /// deltas for scoped AI checkpoints and propagating any rollback failure (R02/R03).
  Future<({
    List<CustomBubbleStyle> savedBubbles,
    Map<String, CustomBubbleStyle?> previousBubblesById,
    List<CustomTailStyle> savedTails,
    Map<String, CustomTailStyle?> previousTailsById,
  })> importShareBundleAtomicWithDelta(
    CustomBubbleImportResult bundle,
  ) {
    if (_rejectNewWritesForClose) {
      return Future.error(
        StateError('窗口正在保存并关闭，已拒绝新的自定义气泡库写入'),
      );
    }
    return CustomTailLibrary.instance.runWithLock(() async {
      return _runSerialized(() async {
        await ensureLoaded();
        // Pre-validate every bubble image BEFORE writing tails so malformed
        // bubble bytes abort with zero tail writes.
        final prechecked = <ui.Image>[];
        try {
          for (final s in bundle.styles) {
            prechecked.add(await decodeOriginalImage(s.bytes));
          }
        } finally {
          for (final img in prechecked) {
            img.dispose();
          }
        }
        StagedCustomTailCommit? stagedTail;
        try {
          if (bundle.bundledTails.isNotEmpty) {
            stagedTail = await CustomTailLibrary.instance
                .stageUpsertAllUnlocked(bundle.bundledTails);
          }
          final stagedBubble = await _stageUpsertAllUnlocked(bundle.styles);
          // F04: Both libraries persisted cleanly; publish memory & revisions
          // synchronously with zero async gap.
          if (stagedTail != null) {
            CustomTailLibrary.instance.publishStagedCommitUnlocked(stagedTail);
          }
          _publishStagedUpsertUnlocked(
            nextStyles: stagedBubble.nextStyles,
            decodedById: stagedBubble.decodedById,
          );
          return (
            savedBubbles: stagedBubble.saved,
            previousBubblesById: stagedBubble.previousById,
            savedTails: stagedTail?.saved ?? const <CustomTailStyle>[],
            previousTailsById:
                stagedTail?.previousById ?? const <String, CustomTailStyle?>{},
          );
        } catch (bubbleError) {
          if (stagedTail != null) {
            try {
              await CustomTailLibrary.instance
                  .rollbackStagedCommitUnlocked(stagedTail);
            } catch (rollbackError) {
              throw StateError(
                '导入自定义气泡分享包失败（$bubbleError），且回滚配套尾巴失败（$rollbackError）',
              );
            }
          }
          rethrow;
        }
      }, allowDuringClose: true);
    });
  }

  /// Atomically imports a combined custom bubble + bundled tail share bundle.
  /// Holds both library locks (Tail -> Bubble) and rolls back ONLY bundled tail
  /// IDs written by this import if bubble persistence fails.
  Future<List<CustomBubbleStyle>> importShareBundleAtomic(
    CustomBubbleImportResult bundle,
  ) async {
    final res = await importShareBundleAtomicWithDelta(bundle);
    return res.savedBubbles;
  }

  /// Registers custom bubble styles embedded inside an opened project file
  /// without polluting the user's permanent library.
  /// F20 & M09: Deduplicates duplicate IDs (last wins) before parallel decode
  /// so a live image handle is never disposed and re-installed.
  Future<void> registerEmbeddedStyles(
    Iterable<CustomBubbleStyle> styles,
  ) async {
    // R4-M07: Wait for global library load before registering embedded styles
    // (matching CustomTailLibrary.registerEmbedded), preventing cold-start
    // races where an embedded texture caches ahead of a same-ID global style.
    await ensureLoaded();
    final dedupedById = <String, CustomBubbleStyle>{};
    for (final s in styles) {
      dedupedById[s.id] = s;
    }
    final list = dedupedById.values.toList(growable: false);
    if (list.isEmpty) return;
    final toReplaceImage = <CustomBubbleStyle>[];
    var changed = false;
    for (final style in list) {
      _embedded[style.id] = style;
      if (_byId.containsKey(style.id)) continue;
      changed = true;
      // R3-M07: Compare against the ACTUAL bytes currently cached in
      // `_decodedImages[id]`, not previous `_embedded` metadata, so overlapping
      // async registrations never leave stale texture A cached.
      final cachedBytes = _decodedImageSourceBytes[style.id];
      final cacheMatches = _decodedImages.containsKey(style.id) &&
          cachedBytes != null &&
          listEquals(cachedBytes, style.bytes);
      if (!cacheMatches) {
        toReplaceImage.add(style);
      }
    }
    final decodedNext = <String, ui.Image?>{};
    if (toReplaceImage.isNotEmpty) {
      await Future.wait([
        for (final s in toReplaceImage)
          () async {
            try {
              decodedNext[s.id] = await decodeOriginalImage(s.bytes);
            } catch (_) {
              decodedNext[s.id] = null;
            }
          }(),
      ]);
    }
    final toDispose = <ui.Image>[];
    for (final style in toReplaceImage) {
      final nextImg = decodedNext[style.id];
      if (_byId.containsKey(style.id) ||
          !identical(_embedded[style.id], style)) {
        nextImg?.dispose();
        continue;
      }
      _decodeEpoch[style.id] = (_decodeEpoch[style.id] ?? 0) + 1;
      _pendingDecodes.remove(style.id);
      final old = _decodedImages.remove(style.id);
      _decodedImageSourceBytes.remove(style.id);
      if (old != null) toDispose.add(old);
      if (nextImg != null) {
        _decodedImages[style.id] = nextImg;
        _decodedImageSourceBytes[style.id] = style.bytes;
      }
    }
    if (changed) revision.value++;
    for (final img in toDispose) {
      _disposeBubbleImageDeferred(img);
    }
  }

  void clearEmbeddedStyles() {
    final removedIds = _embedded.keys.toList(growable: false);
    _embedded.clear();
    final toDispose = <ui.Image>[];
    for (final id in removedIds) {
      if (!_byId.containsKey(id)) {
        _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
        _pendingDecodes.remove(id);
        final img = _decodedImages.remove(id);
        _decodedImageSourceBytes.remove(id);
        if (img != null) toDispose.add(img);
      }
    }
    revision.value++;
    for (final img in toDispose) {
      _disposeBubbleImageDeferred(img);
    }
  }

  @visibleForTesting
  void debugReset() {
    _styles.clear();
    _byId.clear();
    _embedded.clear();
    for (final img in _decodedImages.values) {
      img.dispose();
    }
    _decodedImages.clear();
    _decodedImageSourceBytes.clear();
    _pendingDecodes.clear();
    _rejectNewWritesForClose = false;
    _loaded = false;
    revision.value++;
  }
}
