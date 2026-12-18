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
      if (rawB64.isEmpty) {
        throw const FormatException('图片型自定义尾巴缺少 imageBase64');
      }
      final cleaned =
          rawB64.contains(',') ? rawB64.split(',').last.trim() : rawB64.trim();
      bytes = base64Decode(cleaned);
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
    for (final item in (root['styles'] as List? ?? const [])) {
      if (item is Map) {
        try {
          styles.add(CustomTailStyle.fromJson(Map<String, dynamic>.from(item)));
        } catch (_) {
          // Skip one corrupt item rather than rejecting the whole share pack.
        }
      }
    }
  } else if (root['bundledTails'] is List) {
    // Also gracefully import bundled custom tails from a `.bcs-bubble.json` pack!
    for (final item in (root['bundledTails'] as List)) {
      if (item is Map) {
        try {
          styles.add(CustomTailStyle.fromJson(Map<String, dynamic>.from(item)));
        } catch (_) {
          // Skip corrupt bundled tail entry.
        }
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
class CustomTailLibrary {
  CustomTailLibrary._();
  static final CustomTailLibrary instance = CustomTailLibrary._();

  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  final Map<String, CustomTailStyle> _byId = {};
  final Map<String, CustomTailStyle> _embedded = {};
  final Map<String, ui.Image> _decodedImages = {};
  final Map<String, Future<ui.Image?>> _decoding = {};
  final Map<String, int> _decodeEpoch = {};
  bool _loaded = false;
  Future<void>? _loadFuture;

  List<CustomTailStyle> get styles => List.unmodifiable(_byId.values);

  CustomTailStyle? styleFor(String? id) =>
      id == null || id.isEmpty ? null : (_byId[id] ?? _embedded[id]);

  ui.Image? imageFor(String? id) {
    if (id == null || id.isEmpty) return null;
    final cached = _decodedImages[id];
    if (cached != null) return cached;
    final style = styleFor(id);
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
    if (!style.isImage) return null;
    final existing = _decodedImages[style.id];
    if (existing != null) return existing;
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

  Future<void> _persistStyles(List<CustomTailStyle> styles) =>
      (debugSaveOverride ?? storage.saveCustomTailLibrary)(styles);

  Future<CustomTailStyle> upsert(
    CustomTailStyle style, {
    bool persist = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        ui.Image? decoded;
        if (style.isImage && style.imageBytes != null) {
          try {
            decoded = await decodeOriginalImage(style.imageBytes!);
          } catch (_) {
            decoded = null;
          }
        }
        try {
          final candidateMap = Map<String, CustomTailStyle>.of(_byId)
            ..[style.id] = style;
          if (persist) {
            await _persistStyles(candidateMap.values.toList(growable: false));
          }
          _byId[style.id] = style;
          _decodeEpoch[style.id] = (_decodeEpoch[style.id] ?? 0) + 1;
          _decoding.remove(style.id);
          final oldImg = _decodedImages.remove(style.id);
          if (decoded != null) {
            _decodedImages[style.id] = decoded;
          }
          revision.value++;
          _disposeTailImageDeferred(oldImg);
          return style;
        } catch (_) {
          decoded?.dispose();
          rethrow;
        }
      });

  Future<List<CustomTailStyle>> upsertAll(
    Iterable<CustomTailStyle> items, {
    bool persist = true,
  }) =>
      _runSerialized(() async {
        await ensureLoaded();
        // Deduplicate by ID (last wins) so repeated IDs in a share pack never
        // dispose the freshly installed ui.Image handle.
        final dedupedById = <String, CustomTailStyle>{};
        for (final style in items) {
          dedupedById[style.id] = style;
        }
        final saved = dedupedById.values.toList(growable: false);
        final decodedById = <String, ui.Image>{};
        try {
          for (final style in saved) {
            if (style.isImage && style.imageBytes != null) {
              try {
                final decoded = await decodeOriginalImage(style.imageBytes!);
                decodedById[style.id] = decoded;
              } catch (_) {
                // Keep non-decodable entry without aborting the batch.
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
          final toDispose = <ui.Image>[];
          for (final style in saved) {
            _byId[style.id] = style;
            _decodeEpoch[style.id] = (_decodeEpoch[style.id] ?? 0) + 1;
            _decoding.remove(style.id);
            final oldImg = _decodedImages.remove(style.id);
            if (oldImg != null) toDispose.add(oldImg);
            final nextImg = decodedById[style.id];
            if (nextImg != null) {
              _decodedImages[style.id] = nextImg;
            }
          }
          revision.value++;
          for (final img in toDispose) {
            _disposeTailImageDeferred(img);
          }
          return saved;
        } catch (_) {
          for (final img in decodedById.values) {
            img.dispose();
          }
          rethrow;
        }
      });

  /// Registers embedded custom tails from a loaded project without polluting
  /// the user's permanent global library.
  Future<void> registerEmbedded(Iterable<CustomTailStyle> items) async {
    await ensureLoaded();
    final toDecode = <CustomTailStyle>[];
    var changed = false;
    for (final style in items) {
      _embedded[style.id] = style;
      if (!_byId.containsKey(style.id)) {
        if (style.isImage) toDecode.add(style);
        changed = true;
      }
    }
    if (toDecode.isNotEmpty) {
      await Future.wait([
        for (final s in toDecode) ensureDecoded(s, notify: false),
      ]);
    }
    if (changed) revision.value++;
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
        final candidateMap = Map<String, CustomTailStyle>.of(_byId)..remove(id);
        await _persistStyles(candidateMap.values.toList(growable: false));
        _byId.remove(id);
        _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
        _decoding.remove(id);
        final oldImg = _decodedImages.remove(id);
        revision.value++;
        _disposeTailImageDeferred(oldImg);
        return true;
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
          if (persist) {
            await _persistStyles(nextList);
          }
          final nextIds = {for (final s in nextList) s.id};
          final toDispose = <ui.Image>[];
          for (final id in _decodedImages.keys.toList()) {
            if (!nextIds.contains(id) && !_embedded.containsKey(id)) {
              _decodeEpoch[id] = (_decodeEpoch[id] ?? 0) + 1;
              _decoding.remove(id);
              final img = _decodedImages.remove(id);
              if (img != null) toDispose.add(img);
            }
          }
          _byId.clear();
          for (final style in nextList) {
            _byId[style.id] = style;
            _decodeEpoch[style.id] = (_decodeEpoch[style.id] ?? 0) + 1;
            _decoding.remove(style.id);
            final old = _decodedImages.remove(style.id);
            if (old != null) toDispose.add(old);
            final nextImg = decodedNext[style.id];
            if (nextImg != null) {
              _decodedImages[style.id] = nextImg;
            }
          }
          revision.value++;
          for (final img in toDispose) {
            _disposeTailImageDeferred(img);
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
    _byId.clear();
    _embedded.clear();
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
      final p = ui.Path();
      const lobes = 6;
      for (var i = 0; i < lobes; i++) {
        final a = i * math.pi * 2 / lobes;
        final c = ui.Offset(
          center.dx + math.cos(a) * r * 0.52,
          center.dy + math.sin(a) * r * 0.44,
        );
        p.addOval(ui.Rect.fromCircle(center: c, radius: r * 0.58));
      }
      p.addOval(ui.Rect.fromCircle(center: center, radius: r * 0.65));
      return p;
  }
}
