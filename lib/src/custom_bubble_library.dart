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

(double, double) _safeInsetPair(double first, double second) {
  final a = first.clamp(0.0, 0.82);
  final b = second.clamp(0.0, 0.82);
  final sum = a + b;
  if (sum <= 0.84) return (a, b);
  final scale = 0.84 / sum;
  return (a * scale, b * scale);
}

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
    var lFrac = textInsetLeft.clamp(0.0, 0.82);
    var rFrac = textInsetRight.clamp(0.0, 0.82);
    if (lFrac + rFrac > 0.86) {
      final scale = 0.86 / (lFrac + rFrac);
      lFrac *= scale;
      rFrac *= scale;
    }
    var tFrac = textInsetTop.clamp(0.0, 0.82);
    var bFrac = textInsetBottom.clamp(0.0, 0.82);
    if (tFrac + bFrac > 0.86) {
      final scale = 0.86 / (tFrac + bFrac);
      tFrac *= scale;
      bFrac *= scale;
    }
    final left = width * lFrac;
    final right = width * rFrac;
    final top = height * tFrac;
    final bottom = height * bFrac;
    final innerW = (width - left - right - stroke).clamp(0.0001, width);
    final innerH = (height - top - bottom - stroke).clamp(0.0001, height);
    return ui.Rect.fromLTWH(
      left + stroke / 2,
      top + stroke / 2,
      innerW.toDouble(),
      innerH.toDouble(),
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
  }) =>
      CustomBubbleStyle(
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
        sliceLeft: sliceLeft ?? this.sliceLeft,
        sliceTop: sliceTop ?? this.sliceTop,
        sliceRight: sliceRight ?? this.sliceRight,
        sliceBottom: sliceBottom ?? this.sliceBottom,
        textInsetLeft: textInsetLeft ?? this.textInsetLeft,
        textInsetTop: textInsetTop ?? this.textInsetTop,
        textInsetRight: textInsetRight ?? this.textInsetRight,
        textInsetBottom: textInsetBottom ?? this.textInsetBottom,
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

  Map<String, Object?> toJson({bool includeBytes = true}) => {
        'id': id,
        'name': name,
        'category': category,
        if (author.isNotEmpty) 'author': author,
        if (description.isNotEmpty) 'description': description,
        if (usageGuide.isNotEmpty) 'usageGuide': usageGuide,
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
      usageGuide: (json['usageGuide'] ?? json['description'])?.toString().trim() ?? '',
      allowAiUse: json['allowAiUse'] != false,
      editorRecipe: json['editorRecipe'] is Map
          ? Map<String, dynamic>.from(json['editorRecipe'] as Map)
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
  if (decoded['bundledTails'] is List) {
    for (final rawTail in (decoded['bundledTails'] as List)) {
      if (rawTail is Map) {
        try {
          bundledTails.add(
            CustomTailStyle.fromJson(Map<String, dynamic>.from(rawTail)),
          );
        } catch (_) {}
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

  CustomBubbleStyle? styleFor(String? id) {
    if (id == null || id.isEmpty) return null;
    return _byId[id] ?? _embedded[id];
  }

  ui.Image? imageFor(String? id) {
    if (id == null || id.isEmpty) return null;
    final cached = _decodedImages[id];
    if (cached != null) return cached;
    final style = styleFor(id);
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
    if (existing != null) return Future<ui.Image?>.value(existing);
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
  Future<T> _runSerialized<T>(Future<T> Function() action) async {
    while (_activeMutation != null) {
      try {
        await _activeMutation;
      } catch (_) {}
    }
    final completer = Completer<void>();
    _activeMutation = completer.future;
    try {
      return await action();
    } finally {
      if (identical(_activeMutation, completer.future)) {
        _activeMutation = null;
      }
      if (!completer.isCompleted) completer.complete();
    }
  }

  Future<void> _persistStyles(List<CustomBubbleStyle> styles) =>
      (debugSaveOverride ?? implementation.saveCustomBubbleLibrary)(styles);

  Future<CustomBubbleStyle> upsert(
    CustomBubbleStyle style, {
    bool persist = true,
    bool notify = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        var normalized = style;
        final decoded = await decodeOriginalImage(style.bytes);
        try {
          if (style.imageWidth <= 0 || style.imageHeight <= 0) {
            normalized = style.copyWith(
              imageWidth: decoded.width,
              imageHeight: decoded.height,
            );
          }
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
            var normalized = style;
            final decoded = await decodeOriginalImage(style.bytes);
            decodedById[style.id] = decoded;
            if (style.imageWidth <= 0 || style.imageHeight <= 0) {
              normalized = style.copyWith(
                imageWidth: decoded.width,
                imageHeight: decoded.height,
              );
            }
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
          final toDispose = <ui.Image>[];
          for (final entry in decodedById.entries) {
            _decodeEpoch[entry.key] = (_decodeEpoch[entry.key] ?? 0) + 1;
            _pendingDecodes.remove(entry.key);
            final oldImg = _decodedImages[entry.key];
            if (oldImg != null) toDispose.add(oldImg);
            _decodedImages[entry.key] = entry.value;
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
        if (persist) {
          await _persistStyles(nextStyles);
        }
        _styles
          ..clear()
          ..addAll(nextStyles);
        _byId.remove(id);
        _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
        _pendingDecodes.remove(id);
        final removedImg = _decodedImages.remove(id);
        revision.value++;
        _disposeBubbleImageDeferred(removedImg);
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
          deduped[s.id] = s;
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
          if (persist) {
            await _persistStyles(nextList);
          }
          final nextIds = {for (final s in nextList) s.id};
          final toDispose = <ui.Image>[];
          for (final id in _decodedImages.keys.toList()) {
            if (!nextIds.contains(id) && !_embedded.containsKey(id)) {
              _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
              _pendingDecodes.remove(id);
              final img = _decodedImages.remove(id);
              if (img != null) toDispose.add(img);
            }
          }
          for (final style in nextList) {
            _decodeEpoch[style.id] = (_decodeEpoch[style.id] ?? 0) + 1;
            _pendingDecodes.remove(style.id);
            final old = _decodedImages.remove(style.id);
            if (old != null) toDispose.add(old);
            final nextImg = decodedNext[style.id];
            if (nextImg != null) {
              _decodedImages[style.id] = nextImg;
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
        } catch (_) {
          for (final img in decodedNext.values) {
            img.dispose();
          }
          rethrow;
        }
      });

  /// Atomically imports a combined custom bubble + bundled tail share bundle.
  /// Rolls back the bundled tail update if bubble persistence fails.
  Future<List<CustomBubbleStyle>> importShareBundleAtomic(
    CustomBubbleImportResult bundle,
  ) async {
    await ensureLoaded();
    await CustomTailLibrary.instance.ensureLoaded();
    final prevTails = List<CustomTailStyle>.of(CustomTailLibrary.instance.styles);
    var tailsCommitted = false;
    try {
      if (bundle.bundledTails.isNotEmpty) {
        await CustomTailLibrary.instance.upsertAll(bundle.bundledTails);
        tailsCommitted = true;
      }
      return await upsertAll(bundle.styles);
    } catch (_) {
      if (tailsCommitted) {
        try {
          await CustomTailLibrary.instance.replaceAll(prevTails);
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Registers custom bubble styles embedded inside an opened project file
  /// without polluting the user's permanent library.
  Future<void> registerEmbeddedStyles(
    Iterable<CustomBubbleStyle> styles,
  ) async {
    final list = styles.toList(growable: false);
    for (final style in list) {
      _embedded[style.id] = style;
    }
    await ensureDecodedAll(list, notify: false);
    revision.value++;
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
    _pendingDecodes.clear();
    _loaded = false;
    revision.value++;
  }
}
