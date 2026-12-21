import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'custom_tail_library_io.dart'
    if (dart.library.js_interop) 'custom_tail_library_web.dart' as storage;
import 'image_decoder.dart';

final Expando<String> _cachedTailBase64 = Expando<String>();

String _encodeTailBase64(Uint8List bytes) =>
    _cachedTailBase64[bytes] ??= base64Encode(bytes);

void _disposeTailImageDeferred(ui.Image? image) {
  if (image == null) return;
  try {
    SchedulerBinding.instance.addPostFrameCallback((_) => image.dispose());
  } catch (_) {
    image.dispose();
  }
}

const String customTailLibraryFormat = 'langbai-custom-tail-library';
const String customTailPackFormat = 'langbai-custom-tail-pack';
const int customTailSchemaVersion = 1;

enum CustomTailKind { vector, image }

enum CustomTailMode { vectorOutline, beadChain }

enum CustomTailBeadShape {
  circle,
  heart,
  star,
  diamond,
  roundedSquare,
  cloudPuff,
}

enum CustomTailTipOrnament { none, arrow, heart, star, dot }

enum CustomTailStrokeStyle { solid, dashed, none }

/// Freehand decorative stroke inside canonical tail space:
/// `dx` = spine progress t in [-0.2, 1.25],
/// `dy` = lateral offset in units of `halfBaseWidth` (approx [-3.0, 3.0]).
@immutable
class CustomTailFreehandStroke {
  const CustomTailFreehandStroke({
    required this.points,
    required this.colorValue,
    required this.width,
  });

  final List<ui.Offset> points;
  final int colorValue;
  final double width;

  Map<String, Object?> toJson() => {
        'colorValue': colorValue,
        'width': double.parse(width.toStringAsFixed(2)),
        'points': [
          for (final p in points)
            [
              double.parse(p.dx.toStringAsFixed(4)),
              double.parse(p.dy.toStringAsFixed(4)),
            ],
        ],
      };

  factory CustomTailFreehandStroke.fromJson(Map<String, dynamic> json) {
    final pts = <ui.Offset>[];
    for (final item in (json['points'] as List? ?? const [])) {
      if (item is List && item.length >= 2) {
        final x = (item[0] as num?)?.toDouble();
        final y = (item[1] as num?)?.toDouble();
        if (x != null && y != null && x.isFinite && y.isFinite) {
          pts.add(ui.Offset(x.clamp(-0.3, 1.4), y.clamp(-4.0, 4.0)));
        }
      }
    }
    return CustomTailFreehandStroke(
      points: pts,
      colorValue: (json['colorValue'] as num?)?.toInt() ?? 0xff17181b,
      width: ((json['width'] as num?)?.toDouble() ?? 2.8).clamp(0.8, 16.0),
    );
  }
}

int _parseTailColor(Object? raw, int fallback) {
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

List<ui.Offset> _parsePointList(Object? raw, List<ui.Offset> fallback) {
  if (raw is! List) return fallback;
  final result = <ui.Offset>[];
  for (final item in raw) {
    if (item is List && item.length >= 2) {
      final x = (item[0] as num?)?.toDouble();
      final y = (item[1] as num?)?.toDouble();
      if (x != null && y != null && x.isFinite && y.isFinite) {
        result.add(ui.Offset(x.clamp(0.03, 0.97), y.clamp(-3.2, 3.2)));
      }
    } else if (item is Map) {
      final x = (item['t'] ?? item['x']) as num?;
      final y = (item['s'] ?? item['y']) as num?;
      if (x != null && y != null) {
        result.add(
          ui.Offset(
            x.toDouble().clamp(0.03, 0.97),
            y.toDouble().clamp(-3.2, 3.2),
          ),
        );
      }
    }
  }
  return result.isEmpty ? fallback : result;
}

/// Fully editable vector recipe for a custom speech-bubble tail.
/// Coordinates are normalized along any 360° bent tail spine:
/// - root spans `(0.0, +1.0)` (left) to `(0.0, -1.0)` (right)
/// - tip sits at `(1.0, 0.0)`
/// - `leftPoints` / `rightPoints` define the intermediate sculpting nodes.
@immutable
class CustomTailRecipe {
  const CustomTailRecipe({
    this.mode = CustomTailMode.vectorOutline,
    this.leftPoints = const [
      ui.Offset(0.32, 0.62),
      ui.Offset(0.68, 0.24),
    ],
    this.rightPoints = const [
      ui.Offset(0.32, -0.62),
      ui.Offset(0.68, -0.24),
    ],
    this.smoothCurve = true,
    this.beadShape = CustomTailBeadShape.heart,
    this.beadCount = 4,
    this.beadScale = 1.0,
    this.followBubbleColors = true,
    this.fillColorValue = 0xffffffff,
    this.strokeColorValue = 0xff17181b,
    this.strokeStyle = CustomTailStrokeStyle.solid,
    this.tipOrnament = CustomTailTipOrnament.none,
    this.freehandStrokes = const [],
  });

  final CustomTailMode mode;
  final List<ui.Offset> leftPoints;
  final List<ui.Offset> rightPoints;
  final bool smoothCurve;
  final CustomTailBeadShape beadShape;
  final int beadCount;
  final double beadScale;
  final bool followBubbleColors;
  final int fillColorValue;
  final int strokeColorValue;
  final CustomTailStrokeStyle strokeStyle;
  final CustomTailTipOrnament tipOrnament;
  final List<CustomTailFreehandStroke> freehandStrokes;

  bool get canUnionWithBody =>
      mode == CustomTailMode.vectorOutline &&
      followBubbleColors &&
      strokeStyle == CustomTailStrokeStyle.solid;

  CustomTailRecipe copyWith({
    CustomTailMode? mode,
    List<ui.Offset>? leftPoints,
    List<ui.Offset>? rightPoints,
    bool? smoothCurve,
    CustomTailBeadShape? beadShape,
    int? beadCount,
    double? beadScale,
    bool? followBubbleColors,
    int? fillColorValue,
    int? strokeColorValue,
    CustomTailStrokeStyle? strokeStyle,
    CustomTailTipOrnament? tipOrnament,
    List<CustomTailFreehandStroke>? freehandStrokes,
  }) =>
      CustomTailRecipe(
        mode: mode ?? this.mode,
        leftPoints: leftPoints ?? this.leftPoints,
        rightPoints: rightPoints ?? this.rightPoints,
        smoothCurve: smoothCurve ?? this.smoothCurve,
        beadShape: beadShape ?? this.beadShape,
        beadCount: beadCount ?? this.beadCount,
        beadScale: beadScale ?? this.beadScale,
        followBubbleColors: followBubbleColors ?? this.followBubbleColors,
        fillColorValue: fillColorValue ?? this.fillColorValue,
        strokeColorValue: strokeColorValue ?? this.strokeColorValue,
        strokeStyle: strokeStyle ?? this.strokeStyle,
        tipOrnament: tipOrnament ?? this.tipOrnament,
        freehandStrokes: freehandStrokes ?? this.freehandStrokes,
      );

  Map<String, Object?> toJson() => {
        'mode': mode.name,
        'leftPoints': [
          for (final p in leftPoints)
            [
              double.parse(p.dx.toStringAsFixed(4)),
              double.parse(p.dy.toStringAsFixed(4)),
            ],
        ],
        'rightPoints': [
          for (final p in rightPoints)
            [
              double.parse(p.dx.toStringAsFixed(4)),
              double.parse(p.dy.toStringAsFixed(4)),
            ],
        ],
        'smoothCurve': smoothCurve,
        'beadShape': beadShape.name,
        'beadCount': beadCount,
        'beadScale': double.parse(beadScale.toStringAsFixed(3)),
        'followBubbleColors': followBubbleColors,
        'fillColorValue': fillColorValue,
        'strokeColorValue': strokeColorValue,
        'strokeStyle': strokeStyle.name,
        'tipOrnament': tipOrnament.name,
        if (freehandStrokes.isNotEmpty)
          'freehandStrokes': [for (final s in freehandStrokes) s.toJson()],
      };

  factory CustomTailRecipe.fromJson(Map<String, dynamic> json) {
    final presetKey = json['preset']?.toString().trim();
    final base = presetKey != null && presetKey.isNotEmpty
        ? customTailRecipeForPreset(presetKey)
        : const CustomTailRecipe();

    CustomTailMode parseMode(Object? raw) => CustomTailMode.values.firstWhere(
          (v) => v.name == raw?.toString(),
          orElse: () => base.mode,
        );
    CustomTailBeadShape parseBead(Object? raw) =>
        CustomTailBeadShape.values.firstWhere(
          (v) => v.name == raw?.toString(),
          orElse: () => base.beadShape,
        );
    CustomTailStrokeStyle parseStroke(Object? raw) =>
        CustomTailStrokeStyle.values.firstWhere(
          (v) => v.name == raw?.toString(),
          orElse: () => base.strokeStyle,
        );
    CustomTailTipOrnament parseTip(Object? raw) =>
        CustomTailTipOrnament.values.firstWhere(
          (v) => v.name == raw?.toString(),
          orElse: () => base.tipOrnament,
        );

    final strokes = <CustomTailFreehandStroke>[];
    if (json['freehandStrokes'] is List) {
      for (final item in (json['freehandStrokes'] as List)) {
        if (item is Map) {
          strokes.add(
            CustomTailFreehandStroke.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }

    return CustomTailRecipe(
      mode: json.containsKey('mode') ? parseMode(json['mode']) : base.mode,
      leftPoints: json.containsKey('leftPoints')
          ? _parsePointList(json['leftPoints'], base.leftPoints)
          : base.leftPoints,
      rightPoints: json.containsKey('rightPoints')
          ? _parsePointList(json['rightPoints'], base.rightPoints)
          : base.rightPoints,
      smoothCurve: json['smoothCurve'] is bool
          ? json['smoothCurve'] as bool
          : base.smoothCurve,
      beadShape: json.containsKey('beadShape')
          ? parseBead(json['beadShape'])
          : base.beadShape,
      beadCount: ((json['beadCount'] as num?)?.toInt() ?? base.beadCount)
          .clamp(2, 7),
      beadScale: ((json['beadScale'] as num?)?.toDouble() ?? base.beadScale)
          .clamp(0.5, 1.8),
      followBubbleColors: json['followBubbleColors'] is bool
          ? json['followBubbleColors'] as bool
          : base.followBubbleColors,
      fillColorValue: _parseTailColor(
        json['fillColor'] ?? json['fillColorValue'],
        base.fillColorValue,
      ),
      strokeColorValue: _parseTailColor(
        json['strokeColor'] ?? json['strokeColorValue'],
        base.strokeColorValue,
      ),
      strokeStyle: json.containsKey('strokeStyle')
          ? parseStroke(json['strokeStyle'])
          : base.strokeStyle,
      tipOrnament: json.containsKey('tipOrnament')
          ? parseTip(json['tipOrnament'])
          : base.tipOrnament,
      freehandStrokes: strokes,
    );
  }
}

class CustomTailStarterPreset {
  const CustomTailStarterPreset({
    required this.key,
    required this.name,
    required this.usageGuide,
    required this.recipe,
  });

  final String key;
  final String name;
  final String usageGuide;
  final CustomTailRecipe recipe;
}

const List<CustomTailStarterPreset> customTailStarterPresets = [
  CustomTailStarterPreset(
    key: 'curved',
    name: '经典弯尾',
    usageGuide: '日常柔和对话，可自由拖动节点改胖瘦与曲度',
    recipe: CustomTailRecipe(
      mode: CustomTailMode.vectorOutline,
      leftPoints: [ui.Offset(0.32, 0.62), ui.Offset(0.68, 0.24)],
      rightPoints: [ui.Offset(0.32, -0.62), ui.Offset(0.68, -0.24)],
      smoothCurve: true,
    ),
  ),
  CustomTailStarterPreset(
    key: 'electric',
    name: '双折闪电',
    usageGuide: '电话、电波、系统广播或高能吐槽',
    recipe: CustomTailRecipe(
      mode: CustomTailMode.vectorOutline,
      leftPoints: [
        ui.Offset(0.40, 1.15),
        ui.Offset(0.45, -0.05),
      ],
      rightPoints: [
        ui.Offset(0.36, -0.15),
        ui.Offset(0.54, -1.15),
      ],
      smoothCurve: false,
    ),
  ),
  CustomTailStarterPreset(
    key: 'ribbon',
    name: '丝带波浪',
    usageGuide: '撒娇、拖长音、飘忽虚弱或微醺语气',
    recipe: CustomTailRecipe(
      mode: CustomTailMode.vectorOutline,
      leftPoints: [
        ui.Offset(0.24, 1.05),
        ui.Offset(0.52, -0.15),
        ui.Offset(0.76, 0.58),
      ],
      rightPoints: [
        ui.Offset(0.24, -0.25),
        ui.Offset(0.52, -1.02),
        ui.Offset(0.76, -0.10),
      ],
      smoothCurve: true,
    ),
  ),
  CustomTailStarterPreset(
    key: 'jagged',
    name: '锯齿惊吓',
    usageGuide: '极度震惊、发抖哭腔或炸毛吐槽',
    recipe: CustomTailRecipe(
      mode: CustomTailMode.vectorOutline,
      leftPoints: [
        ui.Offset(0.25, 1.12),
        ui.Offset(0.42, 0.26),
        ui.Offset(0.62, 0.82),
        ui.Offset(0.78, 0.14),
      ],
      rightPoints: [
        ui.Offset(0.25, -0.34),
        ui.Offset(0.42, -0.96),
        ui.Offset(0.62, -0.20),
        ui.Offset(0.78, -0.62),
      ],
      smoothCurve: false,
    ),
  ),
  CustomTailStarterPreset(
    key: 'arrow',
    name: '箭头指示',
    usageGuide: '解说标注、人物吐槽或明确指向画面细节',
    recipe: CustomTailRecipe(
      mode: CustomTailMode.vectorOutline,
      leftPoints: [
        ui.Offset(0.64, 0.36),
        ui.Offset(0.64, 0.96),
      ],
      rightPoints: [
        ui.Offset(0.64, -0.36),
        ui.Offset(0.64, -0.96),
      ],
      smoothCurve: false,
    ),
  ),
  CustomTailStarterPreset(
    key: 'forked',
    name: '宽颈尖刃',
    usageGuide: '霸气宣言、强势压迫或漫画大喊强调',
    recipe: CustomTailRecipe(
      mode: CustomTailMode.vectorOutline,
      leftPoints: [
        ui.Offset(0.26, 1.32),
        ui.Offset(0.62, 0.42),
      ],
      rightPoints: [
        ui.Offset(0.26, -1.32),
        ui.Offset(0.62, -0.42),
      ],
      smoothCurve: true,
    ),
  ),
  CustomTailStarterPreset(
    key: 'heartChain',
    name: '爱心串尾',
    usageGuide: '心动、表白、卖萌、花痴或恋爱脑内心戏',
    recipe: CustomTailRecipe(
      mode: CustomTailMode.beadChain,
      beadShape: CustomTailBeadShape.heart,
      beadCount: 4,
      beadScale: 1.15,
      followBubbleColors: false,
      fillColorValue: 0xffffe4ec,
      strokeColorValue: 0xffe94d72,
    ),
  ),
  CustomTailStarterPreset(
    key: 'starChain',
    name: '星芒串尾',
    usageGuide: '闪亮登场、灵感顿悟、魔法幻想或得意炫耀',
    recipe: CustomTailRecipe(
      mode: CustomTailMode.beadChain,
      beadShape: CustomTailBeadShape.star,
      beadCount: 4,
      beadScale: 1.15,
      followBubbleColors: false,
      fillColorValue: 0xfffff7d6,
      strokeColorValue: 0xffd97706,
    ),
  ),
];

CustomTailRecipe customTailRecipeForPreset(String key) {
  final lower = key.trim().toLowerCase();
  for (final p in customTailStarterPresets) {
    if (p.key.toLowerCase() == lower || p.name == key.trim()) {
      return p.recipe;
    }
  }
  return const CustomTailRecipe();
}

@immutable
class CustomTailStyle {
  const CustomTailStyle({
    required this.id,
    required this.name,
    this.kind = CustomTailKind.vector,
    this.category = '自定义',
    this.author = '',
    this.usageGuide = '',
    this.recipe = const CustomTailRecipe(),
    this.imageBytes,
    this.imageWidth = 0,
    this.imageHeight = 0,
    this.rootAnchorX = 0.5,
    this.rootAnchorY = 0.12,
    this.tipAnchorX = 0.5,
    this.tipAnchorY = 0.92,
    this.createdAt,
  });

  final String id;
  final String name;
  final CustomTailKind kind;
  final String category;
  final String author;
  final String usageGuide;
  final CustomTailRecipe recipe;
  final Uint8List? imageBytes;
  final int imageWidth;
  final int imageHeight;
  final double rootAnchorX;
  final double rootAnchorY;
  final double tipAnchorX;
  final double tipAnchorY;
  final DateTime? createdAt;

  bool get isImage =>
      kind == CustomTailKind.image &&
      imageBytes != null &&
      imageBytes!.isNotEmpty;

  CustomTailStyle copyWith({
    String? id,
    String? name,
    CustomTailKind? kind,
    String? category,
    String? author,
    String? usageGuide,
    CustomTailRecipe? recipe,
    Uint8List? imageBytes,
    int? imageWidth,
    int? imageHeight,
    double? rootAnchorX,
    double? rootAnchorY,
    double? tipAnchorX,
    double? tipAnchorY,
    DateTime? createdAt,
  }) =>
      CustomTailStyle(
        id: id ?? this.id,
        name: name ?? this.name,
        kind: kind ?? this.kind,
        category: category ?? this.category,
        author: author ?? this.author,
        usageGuide: usageGuide ?? this.usageGuide,
        recipe: recipe ?? this.recipe,
        imageBytes: imageBytes ?? this.imageBytes,
        imageWidth: imageWidth ?? this.imageWidth,
        imageHeight: imageHeight ?? this.imageHeight,
        rootAnchorX: rootAnchorX ?? this.rootAnchorX,
        rootAnchorY: rootAnchorY ?? this.rootAnchorY,
        tipAnchorX: tipAnchorX ?? this.tipAnchorX,
        tipAnchorY: tipAnchorY ?? this.tipAnchorY,
        createdAt: createdAt ?? this.createdAt,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        'category': category,
        if (author.isNotEmpty) 'author': author,
        if (usageGuide.isNotEmpty) 'usageGuide': usageGuide,
        if (kind == CustomTailKind.vector) 'recipe': recipe.toJson(),
        if (isImage) ...{
          'imageBase64': _encodeTailBase64(imageBytes!),
          'imageWidth': imageWidth,
          'imageHeight': imageHeight,
          'rootAnchorX': double.parse(rootAnchorX.toStringAsFixed(4)),
          'rootAnchorY': double.parse(rootAnchorY.toStringAsFixed(4)),
          'tipAnchorX': double.parse(tipAnchorX.toStringAsFixed(4)),
          'tipAnchorY': double.parse(tipAnchorY.toStringAsFixed(4)),
        },
        if (createdAt != null) 'createdAt': createdAt!.toUtc().toIso8601String(),
      };

  Map<String, Object?> toSummaryJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        'category': category,
        'author': author,
        'usageGuide': usageGuide,
        if (kind == CustomTailKind.vector) 'recipe': recipe.toJson(),
        if (isImage) ...{
          'imageWidth': imageWidth,
          'imageHeight': imageHeight,
          'rootAnchorX': rootAnchorX,
          'rootAnchorY': rootAnchorY,
          'tipAnchorX': tipAnchorX,
          'tipAnchorY': tipAnchorY,
        },
      };

  factory CustomTailStyle.fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString().trim() ?? '';
    final name = json['name']?.toString().trim() ?? '';
    if (id.isEmpty || name.isEmpty) {
      throw const FormatException('自定义尾巴缺少 id 或 name');
    }
    final kind = CustomTailKind.values.firstWhere(
      (k) => k.name == json['kind']?.toString(),
      orElse: () => json['imageBase64'] != null
          ? CustomTailKind.image
          : CustomTailKind.vector,
    );
    Uint8List? bytes;
    if (kind == CustomTailKind.image) {
      final rawB64 = json['imageBase64']?.toString() ?? '';
      final cleaned =
          rawB64.contains(',') ? rawB64.split(',').last.trim() : rawB64.trim();
      if (cleaned.isEmpty) {
        throw const FormatException('图片型自定义尾巴缺少有效 imageBase64');
      }
      bytes = base64Decode(cleaned);
      if (bytes.isEmpty) {
        throw const FormatException('图片型自定义尾巴图片数据为空');
      }
    }
    final rawRecipe = json['recipe'];
    final recipe = rawRecipe is Map
        ? CustomTailRecipe.fromJson(Map<String, dynamic>.from(rawRecipe))
        : const CustomTailRecipe();
    return CustomTailStyle(
      id: id,
      name: name,
      kind: kind,
      category: json['category']?.toString().trim().isEmpty ?? true
          ? '自定义'
          : json['category'].toString().trim(),
      author: json['author']?.toString().trim() ?? '',
      usageGuide: (json['usageGuide'] ?? json['description'])?.toString().trim() ?? '',
      recipe: recipe,
      imageBytes: bytes,
      imageWidth: (json['imageWidth'] as num?)?.toInt() ?? 0,
      imageHeight: (json['imageHeight'] as num?)?.toInt() ?? 0,
      rootAnchorX:
          ((json['rootAnchorX'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
      rootAnchorY:
          ((json['rootAnchorY'] as num?)?.toDouble() ?? 0.12).clamp(0.0, 1.0),
      tipAnchorX:
          ((json['tipAnchorX'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
      tipAnchorY:
          ((json['tipAnchorY'] as num?)?.toDouble() ?? 0.92).clamp(0.0, 1.0),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? ''),
    );
  }
}

int _tailIdCounter = 0;

String newCustomTailStyleId(String name) {
  _tailIdCounter++;
  final stamp = '${DateTime.now().microsecondsSinceEpoch}-$_tailIdCounter';
  final digest =
      sha256.convert(utf8.encode('$name|$stamp')).toString().substring(0, 10);
  return 'ct_$digest';
}

class CustomTailShareBundle {
  const CustomTailShareBundle({
    required this.styles,
    this.packName = '',
    this.author = '',
  });

  final List<CustomTailStyle> styles;
  final String packName;
  final String author;
}

String encodeCustomTailShareBundle(
  List<CustomTailStyle> styles, {
  String? bundleName,
  String author = '',
}) {
  return const JsonEncoder.withIndent('  ').convert({
    'format': customTailPackFormat,
    'schemaVersion': customTailSchemaVersion,
    'packName': bundleName ??
        (styles.length == 1
            ? styles.first.name
            : '浪白自定义尾巴包（${styles.length}款）'),
    if (author.isNotEmpty) 'author': author,
    'exportedAt': DateTime.now().toUtc().toIso8601String(),
    'styles': [for (final s in styles) s.toJson()],
  });
}

CustomTailShareBundle decodeCustomTailShareBundle(String raw) {
  final root = jsonDecode(raw);
  if (root is! Map<String, dynamic>) {
    throw const FormatException('尾巴分享包不是有效的 JSON 对象');
  }
  final format = root['format']?.toString();
  final styles = <CustomTailStyle>[];
  if (format == customTailPackFormat || format == customTailLibraryFormat) {
    final rawList = root['styles'];
    if (rawList is! List) {
      throw const FormatException('尾巴分享包缺少有效的 styles 数组');
    }
    for (var i = 0; i < rawList.length; i++) {
      final item = rawList[i];
      if (item is! Map) {
        throw FormatException('第 ${i + 1} 款自定义尾巴格式无效');
      }
      try {
        styles.add(CustomTailStyle.fromJson(Map<String, dynamic>.from(item)));
      } catch (error) {
        // R3-M05: Never silently discard corrupted entries in a share pack.
        throw FormatException('第 ${i + 1} 款自定义尾巴解析失败：$error');
      }
    }
  } else if (root.containsKey('bundledTails')) {
    final rawBundled = root['bundledTails'];
    if (rawBundled is! List) {
      throw const FormatException('分享包的 bundledTails 字段必须是数组');
    }
    for (var i = 0; i < rawBundled.length; i++) {
      final item = rawBundled[i];
      if (item is! Map) {
        throw FormatException('第 ${i + 1} 款配套尾巴格式无效');
      }
      try {
        styles.add(CustomTailStyle.fromJson(Map<String, dynamic>.from(item)));
      } catch (error) {
        throw FormatException('第 ${i + 1} 款配套尾巴解析失败：$error');
      }
    }
  } else {
    throw FormatException('不是受支持的浪白自定义尾巴分享包（format=$format）');
  }
  if (styles.isEmpty) {
    throw const FormatException('尾巴分享包内没有有效的尾巴样式');
  }
  return CustomTailShareBundle(
    styles: styles,
    packName: root['packName']?.toString() ?? '',
    author: root['author']?.toString() ?? '',
  );
}

String customTailShareFileName(List<CustomTailStyle> styles) {
  if (styles.length == 1) {
    final safe = styles.first.name
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceFirst(RegExp(r'[. ]+$'), '');
    return '${safe.isEmpty ? '自定义尾巴' : safe}.bcs-tail.json';
  }
  return '浪白自定义尾巴包-${styles.length}款.bcs-tails.json';
}

/// Human- and AI-readable import specification for custom speech-bubble tails.
String customTailImportSpecMarkdown() => '''
# 浪白漫画字幕工坊 · 自定义气泡尾巴导入与分享规范

支持两种方式导入你想要的尾巴样式：

## 方式一：直接导入图片尾巴（推荐，支持 PNG / JPG / WebP）
1. 点击右侧「尾巴微调 → 导入图片尾巴」或「尾巴库 → 导入图片尾巴」。
2. **透明底 PNG/WebP** 会直接保留透明通道并自动裁去多余留白；**白底/纯色底 JPG/PNG** 默认启用「一键智能抠底裁边」，自动透明化外围纯色背景并保留封闭线框内的白色填充。
3. 在预览图上拖拽两个锚点即可精确对齐：
   - **绿圆点（根部锚点）**：紧贴气泡边缘的接口位置
   - **青菱形（尖端锚点）**：尾巴最终指向说话人的尖端位置
4. 保存后即可挂到任意气泡框上，在画布「调尾巴模式」中 360° 自由旋转、拉长与调宽。

## 方式二：导入 / 导出分享包（`.bcs-tail.json` / `.bcs-tails.json`）
- 单个或批量导出均会内嵌矢量轮廓、符号串尾配置或图片尾巴（Base64），其他用户一键导入即可使用。
- 也可以直接导入包含 `bundledTails` 的自定义气泡组合包（`.bcs-bubble.json`），软件会自动提取其中的专属尾巴。
''';

/// Singleton runtime registry + local store for user-created custom tails.
/// Staged two-phase commit handle for [CustomTailLibrary] so cross-library
/// transactions never publish in-memory definitions or bump revisions before
/// BOTH tail and bubble persistence succeed (F04).
class StagedCustomTailCommit {
  StagedCustomTailCommit._({
    required this.saved,
    required this.previousById,
    required this.targetById,
    required this.decodedById,
    required this.decodedSourceBytesById,
    required this.persist,
  });

  final List<CustomTailStyle> saved;
  final Map<String, CustomTailStyle?> previousById;
  final Map<String, CustomTailStyle?> targetById;
  final Map<String, ui.Image> decodedById;
  /// R3-M06: Exact image bytes decoded for each staged image so synchronous
  /// publish can detect any `_embedded` change during partner-library writes.
  final Map<String, Uint8List> decodedSourceBytesById;
  final bool persist;
}

class CustomTailLibrary {
  CustomTailLibrary._();
  static final CustomTailLibrary instance = CustomTailLibrary._();

  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  final Map<String, CustomTailStyle> _byId = {};
  final Map<String, CustomTailStyle> _embedded = {};
  final Map<String, ui.Image> _decodedImages = {};
  /// R3-M07: Exact bytes that produced each cached `ui.Image` in `_decodedImages`.
  final Map<String, Uint8List> _decodedImageSourceBytes = {};
  final Map<String, Future<ui.Image?>> _decoding = {};
  final Map<String, int> _decodeEpoch = {};
  bool _loaded = false;
  Future<void>? _loadFuture;

  List<CustomTailStyle> get styles => List.unmodifiable(_byId.values);

  static const Object _frozenScopeZoneKey = #_bcsFrozenCustomTailScope;
  static int _frozenScopeSeq = 0;

  /// M8-09: Allocates a process-wide unique frozen scope ID shared by both
  /// preview and export scopes so negative geometry cache revisions never collide.
  static int nextFrozenScopeId() => ++_frozenScopeSeq;

  /// Runs [action] in a Zone where [styleFor], [imageFor], and [activeRevision]
  /// resolve ONLY from the frozen export snapshot maps (R22).
  static T runWithFrozenStyles<T>({
    required Map<String, CustomTailStyle> styles,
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

  ({int id, Map<String, CustomTailStyle> styles, Map<String, ui.Image> images})?
      get _frozenScope => Zone.current[_frozenScopeZoneKey] as ({
            int id,
            Map<String, CustomTailStyle> styles,
            Map<String, ui.Image> images,
          })?;

  int get activeRevision {
    final frozen = _frozenScope;
    return frozen != null ? -frozen.id : revision.value;
  }

  CustomTailStyle? styleFor(String? id) {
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
      if (style.isImage &&
          style.imageBytes != null &&
          cachedBytes != null &&
          (identical(cachedBytes, style.imageBytes) ||
              listEquals(cachedBytes, style.imageBytes))) {
        if (!identical(cachedBytes, style.imageBytes)) {
          _decodedImageSourceBytes[id] = style.imageBytes!;
        }
        return cached;
      }
      // R4-M07: Evict stale decoded texture if effective style bytes changed.
      _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
      _decoding.remove(id);
      _decodedImageSourceBytes.remove(id);
      _disposeTailImageDeferred(_decodedImages.remove(id));
    }
    if (style != null && style.isImage && !_decoding.containsKey(id)) {
      ensureDecoded(style);
    }
    return null;
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loadFuture ??= _loadInternal();
  }

  Future<void> _loadInternal() async {
    try {
      final loaded = await storage.loadCustomTailLibrary();
      for (final style in loaded) {
        _byId.putIfAbsent(style.id, () => style);
      }
      // R4-M07: Evict any decoded texture whose bytes no longer match `styleFor(id)`.
      for (final id in _decodedImages.keys.toList()) {
        final effective = styleFor(id);
        final cachedBytes = _decodedImageSourceBytes[id];
        final matches = effective != null &&
            effective.isImage &&
            effective.imageBytes != null &&
            cachedBytes != null &&
            (identical(cachedBytes, effective.imageBytes) ||
                listEquals(cachedBytes, effective.imageBytes));
        if (!matches) {
          _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
          _decoding.remove(id);
          _decodedImageSourceBytes.remove(id);
          _disposeTailImageDeferred(_decodedImages.remove(id));
        }
      }
      _loaded = true;
      revision.value++;
    } finally {
      _loadFuture = null;
    }
  }

  Future<ui.Image?> ensureDecoded(
    CustomTailStyle style, {
    bool notify = true,
  }) async {
    if (!style.isImage || style.imageBytes == null) return null;
    final existing = _decodedImages[style.id];
    final existingBytes = _decodedImageSourceBytes[style.id];
    if (existing != null &&
        existingBytes != null &&
        (identical(existingBytes, style.imageBytes) ||
            listEquals(existingBytes, style.imageBytes))) {
      return existing;
    }
    if (existing != null) {
      _decodeEpoch[style.id] = (_decodeEpoch[style.id] ?? 0) + 1;
      _decoding.remove(style.id);
      _decodedImageSourceBytes.remove(style.id);
      _disposeTailImageDeferred(_decodedImages.remove(style.id));
    }
    final epoch = _decodeEpoch[style.id] ?? 0;
    return _decoding.putIfAbsent(style.id, () async {
      try {
        final decoded = await decodeOriginalImage(style.imageBytes!);
        final latest = styleFor(style.id);
        if ((_decodeEpoch[style.id] ?? 0) != epoch ||
            latest == null ||
            !identical(latest.imageBytes, style.imageBytes)) {
          decoded.dispose();
          return _decodedImages[style.id];
        }
        final prev = _decodedImages[style.id];
        _decodedImages[style.id] = decoded;
        _decodedImageSourceBytes[style.id] = style.imageBytes!;
        if (notify) revision.value++;
        _disposeTailImageDeferred(prev);
        return decoded;
      } catch (_) {
        return null;
      } finally {
        _decoding.remove(style.id);
      }
    });
  }

  Future<ui.Image?> ensureDecodedById(String? id, {bool notify = true}) async {
    final style = styleFor(id);
    if (style == null) return null;
    return ensureDecoded(style, notify: notify);
  }

  Future<void> ensureDecodedIds(Iterable<String?> ids) async {
    await ensureLoaded();
    final pending = <String>[
      for (final id in ids)
        if (id != null && id.isNotEmpty && !_decodedImages.containsKey(id)) id,
    ];
    if (pending.isEmpty) return;
    await Future.wait([
      for (final id in pending) ensureDecodedById(id, notify: false),
    ]);
    revision.value++;
  }

  @visibleForTesting
  Future<void> Function(List<CustomTailStyle> styles)? debugSaveOverride;

  Future<void>? _activeMutation;
  final List<({Future<void> done, Object? Function() error})> _activeJobs = [];
  bool _rejectNewWritesForClose = false;

  void setRejectNewWritesForClose(bool reject) {
    _rejectNewWritesForClose = reject;
  }

  bool get hasPendingMutations =>
      _activeJobs.isNotEmpty || _activeMutation != null;

  Future<T> _runSerialized<T>(Future<T> Function() action) async {
    if (_rejectNewWritesForClose) {
      throw StateError('窗口正在保存并关闭，已拒绝新的自定义尾巴库写入');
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

  Future<void> _persistStyles(
    List<CustomTailStyle> styles, {
    bool isRollback = false,
  }) async {
    if (debugSaveOverride != null) {
      await debugSaveOverride!(styles);
      return;
    }
    await storage.saveCustomTailLibrary(styles, isRollback: isRollback);
  }

  /// Waits for any in-flight tail library mutation transaction to settle (H09/R3-M10).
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
      throw StateError('自定义尾巴库保存事务失败：$firstError');
    }
  }

  /// Runs [action] while holding this library's exclusive mutation lock so
  /// cross-library transactions (Tail -> Bubble fixed lock order) cannot
  /// interleave with concurrent user edits or swallow rollback errors (R03).
  Future<T> runWithLock<T>(Future<T> Function() action) =>
      _runSerialized(() async {
        await ensureLoaded();
        return action();
      });

  /// Unlocked two-phase stage for upserting tails — MUST ONLY be called from
  /// inside [runWithLock]. Strictly validates/decodes all image tails (F14) and
  /// writes disk WITHOUT publishing `_byId` / `_decodedImages` / `revision` yet (F04).
  Future<StagedCustomTailCommit> stageUpsertAllUnlocked(
    Iterable<CustomTailStyle> items, {
    bool persist = true,
  }) async {
    final dedupedById = <String, CustomTailStyle>{};
    for (final style in items) {
      dedupedById[style.id] = style;
    }
    final saved = dedupedById.values.toList(growable: false);
    final previousById = <String, CustomTailStyle?>{
      for (final style in saved) style.id: _byId[style.id],
    };
    final targetById = <String, CustomTailStyle?>{
      for (final style in saved) style.id: style,
    };
    final decodedById = <String, ui.Image>{};
    final decodedSourceBytesById = <String, Uint8List>{};
    try {
      for (final style in saved) {
        // H10: Always validate kind == image (never bypass via isImage when bytes empty).
        if (style.kind == CustomTailKind.image) {
          final bytes = style.imageBytes;
          if (bytes == null || bytes.isEmpty) {
            throw FormatException('自定义尾巴「${style.name}」缺少有效图片数据');
          }
          try {
            final decodedImg = await decodeOriginalImage(bytes);
            final anchorPx = imageTailAnchorPixelDistance(
              imageWidth: decodedImg.width,
              imageHeight: decodedImg.height,
              rootX: style.rootAnchorX,
              rootY: style.rootAnchorY,
              tipX: style.tipAnchorX,
              tipY: style.tipAnchorY,
            );
            if (anchorPx < kMinImageTailAnchorPixels) {
              decodedImg.dispose();
              throw FormatException(
                '自定义尾巴「${style.name}」的尾根与尾尖锚点距离仅 ${anchorPx.toStringAsFixed(1)}px（需至少 ${kMinImageTailAnchorPixels.toStringAsFixed(0)}px）',
              );
            }
            decodedById[style.id] = decodedImg;
            decodedSourceBytesById[style.id] = bytes;
          } catch (error) {
            if (error is FormatException) rethrow;
            throw FormatException('自定义尾巴「${style.name}」图片数据损坏，无法解析：$error');
          }
        }
      }
      final candidateMap = Map<String, CustomTailStyle>.of(_byId);
      for (final style in saved) {
        candidateMap[style.id] = style;
      }
      if (persist) {
        await _persistStyles(candidateMap.values.toList(growable: false));
      }
      return StagedCustomTailCommit._(
        saved: saved,
        previousById: previousById,
        targetById: targetById,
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

  /// Unlocked two-phase stage for applying a per-ID delta (`null` = delete)
  /// against LIVE `_byId` INSIDE [runWithLock] (F03/F04/F24).
  Future<StagedCustomTailCommit> stageDeltaUnlocked(
    Map<String, CustomTailStyle?> targetById, {
    bool persist = true,
  }) async {
    final previousById = <String, CustomTailStyle?>{
      for (final id in targetById.keys) id: _byId[id],
    };
    final saved = <CustomTailStyle>[
      for (final v in targetById.values)
        if (v != null) v,
    ];
    final previousEmbeddedById = <String, CustomTailStyle?>{
      for (final id in targetById.keys) id: _embedded[id],
    };
    final candidateMap = Map<String, CustomTailStyle>.of(_byId);
    final decodedById = <String, ui.Image>{};
    final decodedSourceBytesById = <String, Uint8List>{};
    try {
      for (final entry in targetById.entries) {
        final style = entry.value;
        if (style == null) {
          candidateMap.remove(entry.key);
          final embedded = previousEmbeddedById[entry.key];
          if (embedded != null &&
              embedded.isImage &&
              embedded.imageBytes != null) {
            try {
              decodedById[entry.key] =
                  await decodeOriginalImage(embedded.imageBytes!);
              decodedSourceBytesById[entry.key] = embedded.imageBytes!;
            } catch (_) {}
          }
        } else {
          candidateMap[entry.key] = style;
          if (style.kind == CustomTailKind.image) {
            final bytes = style.imageBytes;
            if (bytes != null && bytes.isNotEmpty) {
              try {
                decodedById[entry.key] = await decodeOriginalImage(bytes);
                decodedSourceBytesById[entry.key] = bytes;
              } catch (_) {}
            }
          }
        }
      }
      if (persist) {
        await _persistStyles(candidateMap.values.toList(growable: false));
      }
      // M08: Re-check if `_embedded[id]` changed while persisting disk; if so,
      // discard stale decoded fallback and decode the latest embedded bytes.
      for (final entry in targetById.entries) {
        if (entry.value == null &&
            !identical(_embedded[entry.key], previousEmbeddedById[entry.key])) {
          decodedById.remove(entry.key)?.dispose();
          decodedSourceBytesById.remove(entry.key);
          final latestEmbedded = _embedded[entry.key];
          if (latestEmbedded != null &&
              latestEmbedded.isImage &&
              latestEmbedded.imageBytes != null) {
            try {
              decodedById[entry.key] =
                  await decodeOriginalImage(latestEmbedded.imageBytes!);
              decodedSourceBytesById[entry.key] = latestEmbedded.imageBytes!;
            } catch (_) {}
          }
        }
      }
      return StagedCustomTailCommit._(
        saved: saved,
        previousById: previousById,
        targetById: Map<String, CustomTailStyle?>.of(targetById),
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

  /// Synchronously publishes a staged commit into memory after all participating
  /// libraries have persisted cleanly (zero `await`, F04 / R3-M06).
  void publishStagedCommitUnlocked(StagedCustomTailCommit staged) {
    if (staged.targetById.isEmpty) return;
    final toDispose = <ui.Image>[];
    final staleEmbeddedToDecode = <String>[];
    for (final entry in staged.targetById.entries) {
      final id = entry.key;
      if (entry.value == null) {
        _byId.remove(id);
      } else {
        _byId[id] = entry.value!;
      }
      _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
      _decoding.remove(id);
      final oldImg = _decodedImages.remove(id);
      _decodedImageSourceBytes.remove(id);
      if (oldImg != null) toDispose.add(oldImg);
      final nextImg = staged.decodedById[id];
      final stagedBytes = staged.decodedSourceBytesById[id];
      if (entry.value == null) {
        // R3-M06: Re-verify synchronously at publish time that `_embedded[id]`
        // STILL matches the bytes we decoded during stage; if embedded changed
        // during partner-library disk I/O, discard stale image & re-decode live.
        final liveEmb = _embedded[id];
        if (liveEmb != null && liveEmb.isImage && liveEmb.imageBytes != null) {
          if (nextImg != null &&
              stagedBytes != null &&
              listEquals(liveEmb.imageBytes, stagedBytes)) {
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
    revision.value++;
    for (final img in toDispose) {
      _disposeTailImageDeferred(img);
    }
    for (final id in staleEmbeddedToDecode) {
      unawaited(ensureDecodedById(id));
    }
  }

  /// Reverts disk persistence for a staged commit whose partner library failed
  /// BEFORE publish (in-memory `_byId` was never modified, F04).
  Future<void> rollbackStagedCommitUnlocked(
      StagedCustomTailCommit staged) async {
    for (final img in staged.decodedById.values) {
      img.dispose();
    }
    if (staged.persist && staged.targetById.isNotEmpty) {
      // M01: Use isRollback so failed candidate never rotates into `.bak`.
      await _persistStyles(
        _byId.values.toList(growable: false),
        isRollback: true,
      );
    }
  }

  /// R3-H08: Runs existence/kind validation + creation INSIDE the exclusive tail
  /// lock so concurrent image tail creation can never be clobbered by a vector tail.
  Future<({CustomTailStyle saved, CustomTailStyle? previous})>
      createOrUpdateVectorInLock({
    String? id,
    required CustomTailStyle Function(CustomTailStyle? liveExisting) build,
    bool persist = true,
  }) =>
      runWithLock(() async {
        final live = (id != null && id.isNotEmpty)
            ? (_byId[id] ?? _embedded[id])
            : null;
        final built = build(live);
        final res = await upsertAllUnlocked([built], persist: persist);
        return (saved: res.saved.first, previous: res.previousById[built.id]);
      });

  /// H02: Reads live `existing` and commits an updated tail atomically INSIDE
  /// the library lock so concurrent manual edits are never overwritten.
  Future<({CustomTailStyle saved, CustomTailStyle? previous})>
      updateByIdWithDelta(
    String tailStyleId,
    Future<CustomTailStyle> Function(CustomTailStyle liveExisting) transform, {
    bool persist = true,
  }) =>
      runWithLock(() async {
        final live = _byId[tailStyleId] ?? _embedded[tailStyleId];
        if (live == null) {
          throw StateError('未找到自定义尾巴：$tailStyleId');
        }
        final updated = await transform(live);
        final res = await upsertAllUnlocked([updated], persist: persist);
        return (saved: res.saved.first, previous: res.previousById[updated.id]);
      });

  /// Snapshot of live global tails — MUST ONLY be inspected inside [runWithLock].
  Map<String, CustomTailStyle> snapshotByIdUnlocked() =>
      Map<String, CustomTailStyle>.unmodifiable(_byId);

  /// Unlocked upsertAll — MUST ONLY be called from inside [runWithLock].
  /// Returns a per-ID map of previous values (`null` = did not exist before)
  /// so cross-library rollback restores ONLY the IDs written by this transaction.
  Future<({List<CustomTailStyle> saved, Map<String, CustomTailStyle?> previousById})>
      upsertAllUnlocked(
    Iterable<CustomTailStyle> items, {
    bool persist = true,
  }) async {
    final staged = await stageUpsertAllUnlocked(items, persist: persist);
    publishStagedCommitUnlocked(staged);
    return (saved: staged.saved, previousById: staged.previousById);
  }

  /// Unlocked scoped rollback — MUST ONLY be called from inside [runWithLock].
  /// Restores ONLY the keys in [targetById] without touching unrelated tails.
  Future<void> applyDeltaUnlocked(
    Map<String, CustomTailStyle?> targetById, {
    bool persist = true,
  }) async {
    if (targetById.isEmpty) return;
    final staged = await stageDeltaUnlocked(targetById, persist: persist);
    publishStagedCommitUnlocked(staged);
  }

  /// Serialized scoped per-ID delta apply (F03).
  Future<void> applyDelta(
    Map<String, CustomTailStyle?> targetById, {
    bool persist = true,
  }) =>
      runWithLock(() => applyDeltaUnlocked(targetById, persist: persist));

  /// Serialized upsert that also returns the previous value of [style.id] for
  /// exact scoped AI checkpoints (R02).
  Future<({CustomTailStyle saved, CustomTailStyle? previous})> upsertWithDelta(
    CustomTailStyle style, {
    bool persist = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        final res = await upsertAllUnlocked([style], persist: persist);
        return (saved: res.saved.first, previous: res.previousById[style.id]);
      });

  /// Serialized upsertAll that also returns per-ID previous values for exact
  /// scoped AI checkpoints (R02).
  Future<({List<CustomTailStyle> saved, Map<String, CustomTailStyle?> previousById})>
      upsertAllWithDelta(
    Iterable<CustomTailStyle> items, {
    bool persist = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        return upsertAllUnlocked(items, persist: persist);
      });

  /// Serialized remove that returns the removed style (or null if absent) for
  /// exact scoped AI checkpoints (R02).
  Future<CustomTailStyle?> removeWithDelta(String id) => _runSerialized(() async {
        await ensureLoaded();
        final existing = _byId[id];
        if (existing == null) return null;
        await applyDeltaUnlocked({id: null}, persist: true);
        return existing;
      });

  Future<CustomTailStyle> upsert(
    CustomTailStyle style, {
    bool persist = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        final res = await upsertAllUnlocked([style], persist: persist);
        return res.saved.first;
      });

  Future<List<CustomTailStyle>> upsertAll(
    Iterable<CustomTailStyle> items, {
    bool persist = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        final res = await upsertAllUnlocked(items, persist: persist);
        return res.saved;
      });

  /// Registers embedded custom tails from a loaded project without polluting
  /// the user's permanent global library.
  /// F20 & M09: Deduplicates duplicate IDs (last wins) before parallel decode
  /// so a live handle is never disposed and re-installed.
  Future<void> registerEmbedded(Iterable<CustomTailStyle> items) async {
    await ensureLoaded();
    final dedupedById = <String, CustomTailStyle>{};
    for (final s in items) {
      dedupedById[s.id] = s;
    }
    final list = dedupedById.values.toList(growable: false);
    if (list.isEmpty) return;
    final toReplaceImage = <CustomTailStyle>[];
    final toEvictImageIds = <String>[];
    var changed = false;
    for (final style in list) {
      _embedded[style.id] = style;
      if (_byId.containsKey(style.id)) continue;
      changed = true;
      if (style.isImage && style.imageBytes != null) {
        // R3-M07: Compare against the ACTUAL bytes currently cached in
        // `_decodedImages[id]`, not previous `_embedded` metadata, so
        // overlapping async registrations never leave stale texture A cached.
        final cachedBytes = _decodedImageSourceBytes[style.id];
        final cacheMatches = _decodedImages.containsKey(style.id) &&
            cachedBytes != null &&
            listEquals(cachedBytes, style.imageBytes);
        if (!cacheMatches) {
          toReplaceImage.add(style);
        }
      } else if (_decodedImages.containsKey(style.id)) {
        toEvictImageIds.add(style.id);
      }
    }
    final decodedNext = <String, ui.Image?>{};
    if (toReplaceImage.isNotEmpty) {
      await Future.wait([
        for (final s in toReplaceImage)
          () async {
            try {
              decodedNext[s.id] = await decodeOriginalImage(s.imageBytes!);
            } catch (_) {
              decodedNext[s.id] = null;
            }
          }(),
      ]);
    }
    final toDispose = <ui.Image>[];
    for (final id in toEvictImageIds) {
      if (_byId.containsKey(id)) continue;
      _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
      _decoding.remove(id);
      final old = _decodedImages.remove(id);
      _decodedImageSourceBytes.remove(id);
      if (old != null) toDispose.add(old);
    }
    for (final style in toReplaceImage) {
      final nextImg = decodedNext[style.id];
      if (_byId.containsKey(style.id) ||
          !identical(_embedded[style.id], style)) {
        nextImg?.dispose();
        continue;
      }
      _decodeEpoch[style.id] = (_decodeEpoch[style.id] ?? 0) + 1;
      _decoding.remove(style.id);
      final old = _decodedImages.remove(style.id);
      _decodedImageSourceBytes.remove(style.id);
      if (old != null) toDispose.add(old);
      if (nextImg != null && style.imageBytes != null) {
        _decodedImages[style.id] = nextImg;
        _decodedImageSourceBytes[style.id] = style.imageBytes!;
      } else if (nextImg != null) {
        toDispose.add(nextImg);
      }
    }
    if (changed) revision.value++;
    for (final img in toDispose) {
      _disposeTailImageDeferred(img);
    }
  }

  void clearEmbedded() {
    final removedIds = _embedded.keys.toList(growable: false);
    _embedded.clear();
    final toDispose = <ui.Image>[];
    for (final id in removedIds) {
      if (!_byId.containsKey(id)) {
        _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
        _decoding.remove(id);
        final img = _decodedImages.remove(id);
        _decodedImageSourceBytes.remove(id);
        if (img != null) toDispose.add(img);
      }
    }
    revision.value++;
    for (final img in toDispose) {
      _disposeTailImageDeferred(img);
    }
  }

  Future<bool> remove(String id) => _runSerialized(() async {
        await ensureLoaded();
        if (!_byId.containsKey(id)) return false;
        ui.Image? embeddedDecoded;
        final embeddedFallback = _embedded[id];
        if (embeddedFallback != null &&
            embeddedFallback.isImage &&
            embeddedFallback.imageBytes != null) {
          try {
            embeddedDecoded =
                await decodeOriginalImage(embeddedFallback.imageBytes!);
          } catch (_) {
            embeddedDecoded = null;
          }
        }
        try {
          final candidateMap = Map<String, CustomTailStyle>.of(_byId)
            ..remove(id);
          await _persistStyles(candidateMap.values.toList(growable: false));
          // M08 & R3-M06: Re-verify embedded fallback didn't change during disk persist
          // or during re-decode before synchronously publishing into `_decodedImages`.
          var expectedEmbedded = embeddedFallback;
          if (!identical(_embedded[id], expectedEmbedded)) {
            embeddedDecoded?.dispose();
            embeddedDecoded = null;
            expectedEmbedded = _embedded[id];
            if (expectedEmbedded != null &&
                expectedEmbedded.isImage &&
                expectedEmbedded.imageBytes != null) {
              try {
                embeddedDecoded =
                    await decodeOriginalImage(expectedEmbedded.imageBytes!);
              } catch (_) {}
            }
          }
          _byId.remove(id);
          _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
          _decoding.remove(id);
          final oldImg = _decodedImages.remove(id);
          _decodedImageSourceBytes.remove(id);
          var needsLiveDecode = false;
          final liveEmb = _embedded[id];
          if (liveEmb != null && liveEmb.isImage && liveEmb.imageBytes != null) {
            if (embeddedDecoded != null &&
                expectedEmbedded != null &&
                expectedEmbedded.imageBytes != null &&
                listEquals(liveEmb.imageBytes, expectedEmbedded.imageBytes)) {
              _decodedImages[id] = embeddedDecoded;
              _decodedImageSourceBytes[id] = liveEmb.imageBytes!;
            } else {
              embeddedDecoded?.dispose();
              needsLiveDecode = true;
            }
          } else {
            embeddedDecoded?.dispose();
          }
          revision.value++;
          _disposeTailImageDeferred(oldImg);
          if (needsLiveDecode) {
            unawaited(ensureDecodedById(id));
          }
          return true;
        } catch (_) {
          embeddedDecoded?.dispose();
          rethrow;
        }
      });

  /// Atomically replaces the custom tail library with [snapshot]
  /// (used for Agent timeline rollback / restore).
  Future<void> replaceAll(
    Iterable<CustomTailStyle> snapshot, {
    bool persist = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        final deduped = <String, CustomTailStyle>{};
        for (final s in snapshot) {
          deduped[s.id] = s;
        }
        final nextList = deduped.values.toList(growable: false);
        final decodedNext = <String, ui.Image>{};
        try {
          for (final style in nextList) {
            if (style.isImage && style.imageBytes != null) {
              try {
                final decoded = await decodeOriginalImage(style.imageBytes!);
                decodedNext[style.id] = decoded;
              } catch (_) {
                // Keep non-decodable entry without breaking restore.
              }
            }
          }
          final nextIds = {for (final s in nextList) s.id};
          // R21: Pre-decode embedded fallback image tails for IDs leaving the
          // global library so imageFor(id) never serves stale deleted global pixels.
          final embeddedFallbackImages = <String, ui.Image>{};
          final embeddedFallbackBytes = <String, Uint8List>{};
          for (final id in _embedded.keys) {
            if (!nextIds.contains(id)) {
              final embedded = _embedded[id]!;
              if (embedded.isImage && embedded.imageBytes != null) {
                try {
                  embeddedFallbackImages[id] =
                      await decodeOriginalImage(embedded.imageBytes!);
                  embeddedFallbackBytes[id] = embedded.imageBytes!;
                } catch (_) {}
              }
            }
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
              _decoding.remove(id);
              final img = _decodedImages.remove(id);
              _decodedImageSourceBytes.remove(id);
              if (img != null) toDispose.add(img);
            }
          }
          for (final entry in embeddedFallbackImages.entries) {
            final liveEmb = _embedded[entry.key];
            final expectedBytes = embeddedFallbackBytes[entry.key];
            if (liveEmb != null &&
                liveEmb.isImage &&
                liveEmb.imageBytes != null &&
                expectedBytes != null &&
                listEquals(liveEmb.imageBytes, expectedBytes)) {
              _decodedImages[entry.key] = entry.value;
              _decodedImageSourceBytes[entry.key] = expectedBytes;
            } else {
              toDispose.add(entry.value);
              if (liveEmb != null && liveEmb.isImage) {
                staleEmbeddedToDecode.add(entry.key);
              }
            }
          }
          _byId.clear();
          for (final style in nextList) {
            _byId[style.id] = style;
            _decodeEpoch[style.id] = (_decodeEpoch[style.id] ?? 0) + 1;
            _decoding.remove(style.id);
            final old = _decodedImages.remove(style.id);
            _decodedImageSourceBytes.remove(style.id);
            if (old != null) toDispose.add(old);
            final nextImg = decodedNext[style.id];
            if (nextImg != null && style.imageBytes != null) {
              _decodedImages[style.id] = nextImg;
              _decodedImageSourceBytes[style.id] = style.imageBytes!;
            } else if (nextImg != null) {
              toDispose.add(nextImg);
            }
          }
          revision.value++;
          for (final img in toDispose) {
            _disposeTailImageDeferred(img);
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

  @visibleForTesting
  void debugClear() {
    for (final id in _decodedImages.keys.toList()) {
      _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
      _decoding.remove(id);
      _decodedImages.remove(id)?.dispose();
    }
    _decodedImageSourceBytes.clear();
    _byId.clear();
    _embedded.clear();
    _rejectNewWritesForClose = false;
    _loaded = true;
    revision.value++;
  }
}

/// Helper to build a decorative shape path (heart / star / diamond / cloudPuff)
/// centered at [center] with nominal [radius].
ui.Path customTailBeadPath(
  CustomTailBeadShape shape,
  ui.Offset center,
  double radius,
) {
  final r = math.max(1.0, radius);
  switch (shape) {
    case CustomTailBeadShape.circle:
      return ui.Path()..addOval(ui.Rect.fromCircle(center: center, radius: r));
    case CustomTailBeadShape.diamond:
      return ui.Path()
        ..moveTo(center.dx, center.dy - r * 1.15)
        ..lineTo(center.dx + r * 0.92, center.dy)
        ..lineTo(center.dx, center.dy + r * 1.15)
        ..lineTo(center.dx - r * 0.92, center.dy)
        ..close();
    case CustomTailBeadShape.roundedSquare:
      return ui.Path()
        ..addRRect(
          ui.RRect.fromRectAndRadius(
            ui.Rect.fromCircle(center: center, radius: r * 0.92),
            ui.Radius.circular(r * 0.36),
          ),
        );
    case CustomTailBeadShape.star:
      final inner = r * 0.34;
      final p = ui.Path()..moveTo(center.dx, center.dy - r * 1.15);
      p.quadraticBezierTo(
        center.dx + inner * 0.55,
        center.dy - inner * 0.55,
        center.dx + r * 1.15,
        center.dy,
      );
      p.quadraticBezierTo(
        center.dx + inner * 0.55,
        center.dy + inner * 0.55,
        center.dx,
        center.dy + r * 1.15,
      );
      p.quadraticBezierTo(
        center.dx - inner * 0.55,
        center.dy + inner * 0.55,
        center.dx - r * 1.15,
        center.dy,
      );
      p.quadraticBezierTo(
        center.dx - inner * 0.55,
        center.dy - inner * 0.55,
        center.dx,
        center.dy - r * 1.15,
      );
      return p..close();
    case CustomTailBeadShape.heart:
      final w = r * 1.15;
      final h = r * 1.1;
      return ui.Path()
        ..moveTo(center.dx, center.dy + h * 0.85)
        ..cubicTo(
          center.dx - w * 1.35,
          center.dy + h * 0.08,
          center.dx - w * 0.95,
          center.dy - h * 1.05,
          center.dx,
          center.dy - h * 0.30,
        )
        ..cubicTo(
          center.dx + w * 0.95,
          center.dy - h * 1.05,
          center.dx + w * 1.35,
          center.dy + h * 0.08,
          center.dx,
          center.dy + h * 0.85,
        )
        ..close();
    case CustomTailBeadShape.cloudPuff:
      return _unitCloudPuffPath.transform(Float64List.fromList([
        r, 0, 0, 0,
        0, r, 0, 0,
        0, 0, 1, 0,
        center.dx, center.dy, 0, 1,
      ]));
  }
}

final ui.Path _unitCloudPuffPath = () {
  var merged = ui.Path()
    ..addOval(ui.Rect.fromCircle(center: ui.Offset.zero, radius: 0.65));
  const lobes = 6;
  for (var i = 0; i < lobes; i++) {
    final a = i * math.pi * 2 / lobes;
    final c = ui.Offset(math.cos(a) * 0.52, math.sin(a) * 0.44);
    final lobe = ui.Path()
      ..addOval(ui.Rect.fromCircle(center: c, radius: 0.58));
    merged = ui.Path.combine(ui.PathOperation.union, merged, lobe);
  }
  return merged;
}();

/// Minimum valid anchor distance in actual source image pixels shared across
/// manager validation, live preview, and canvas/export painting.
const double kMinImageTailAnchorPixels = 4.0;
const double kMaxImageTailLengthScale = 12.0;
const double kMaxImageTailWidthScale = 16.0;

double imageTailAnchorPixelDistance({
  required int imageWidth,
  required int imageHeight,
  required double rootX,
  required double rootY,
  required double tipX,
  required double tipY,
}) {
  final dx = (tipX - rootX) * imageWidth;
  final dy = (tipY - rootY) * imageHeight;
  return math.sqrt(dx * dx + dy * dy);
}

/// Shared transform + mirror + clamp painter for image-based custom tails so
/// manager live preview, canvas, and PNG export are 100% consistent.
bool paintTransformedImageTail(
  ui.Canvas canvas,
  ui.Image img, {
  required double rootAnchorX,
  required double rootAnchorY,
  required double tipAnchorX,
  required double tipAnchorY,
  required ui.Offset anchorOrigin,
  required ui.Offset tipPoint,
  double widthScaleMultiplier = 1.0,
  double opacity = 1.0,
  ui.FilterQuality filterQuality = ui.FilterQuality.medium,
}) {
  final srcRoot = ui.Offset(img.width * rootAnchorX, img.height * rootAnchorY);
  final srcTip = ui.Offset(img.width * tipAnchorX, img.height * tipAnchorY);
  final srcVec = srcTip - srcRoot;
  final srcLen = srcVec.distance;
  if (srcLen < kMinImageTailAnchorPixels) return false;
  final srcAngle = math.atan2(srcVec.dy, srcVec.dx);
  final dstVec = tipPoint - anchorOrigin;
  final dstLen = math.max(6.0, dstVec.distance);
  final dstAngle = math.atan2(dstVec.dy, dstVec.dx);
  final scaleLen = (dstLen / srcLen).clamp(0.02, kMaxImageTailLengthScale);
  final rawScaleW =
      (scaleLen * widthScaleMultiplier).clamp(0.02, kMaxImageTailWidthScale);
  final mirrorAcrossSpine = dstVec.dx.abs() > 1e-3 &&
      ((srcVec.dx >= -1e-3) != (dstVec.dx >= 0));
  final scaleW = mirrorAcrossSpine ? -rawScaleW : rawScaleW;

  canvas.save();
  canvas.translate(anchorOrigin.dx, anchorOrigin.dy);
  canvas.rotate(dstAngle);
  canvas.scale(scaleLen, scaleW);
  canvas.rotate(-srcAngle);
  canvas.translate(-srcRoot.dx, -srcRoot.dy);
  canvas.drawImage(
    img,
    ui.Offset.zero,
    ui.Paint()
      ..filterQuality = filterQuality
      ..isAntiAlias = true
      ..color = ui.Color.fromARGB(
        (opacity.clamp(0.0, 1.0) * 255).round(),
        255,
        255,
        255,
      ),
  );
  canvas.restore();
  return true;
}
