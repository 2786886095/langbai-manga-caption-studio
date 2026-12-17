import 'package:flutter/foundation.dart';

import 'bcs_script_exporter.dart';
import 'custom_bubble_library.dart';
import 'custom_tail_library.dart';
import 'models.dart';

/// All 11 built-in shapes exposed to the AI bubble allowlist.
const List<BubbleShape> builtInAiBubbleShapes = [
  BubbleShape.ellipse,
  BubbleShape.thought,
  BubbleShape.softGlow,
  BubbleShape.whisper,
  BubbleShape.wavy,
  BubbleShape.shout,
  BubbleShape.flash,
  BubbleShape.gloom,
  BubbleShape.electric,
  BubbleShape.rounded,
  BubbleShape.plainText,
];

/// Default usage guidance for each built-in bubble shape.
String defaultBuiltInBubbleUsageGuide(BubbleShape shape) => switch (shape) {
      BubbleShape.ellipse => '平静、自然、常规的日常口语对话（最常用基底气泡）',
      BubbleShape.thought => '未开口的具象脑内思考、盘算、内心吐槽',
      BubbleShape.softGlow => '回忆杀、温柔深情独白、梦境、失神抒情',
      BubbleShape.whisper => '悄悄话、贴耳低语、气若游丝、自言自语',
      BubbleShape.wavy => '害怕发抖、哭腔哽咽、受惊结巴、心虚慌张',
      BubbleShape.shout => '开口大喊、怒吼、紧急警告、激烈争吵',
      BubbleShape.flash => '瞬间震惊、灵光一闪、真相炸裂、内心巨震',
      BubbleShape.gloom => '杀气、威胁、黑化、冷笑、绝望压迫感',
      BubbleShape.electric => '电话、对讲机、广播、电视、AI/机器人/系统播报',
      BubbleShape.rounded => '镜头外客观解说、时间地点转场、章节旁白叙述',
      BubbleShape.plainText => '拟声词、音效字、画面特效贴字（无底色无框无尾）',
      BubbleShape.custom => '用户自定义气泡样式（需配合 @自定义气泡ID 使用）',
    };

/// User-configurable allowlist controlling which bubble styles AI / external
/// agents are permitted to generate when producing manga captions.
@immutable
class AiBubblePolicy {
  const AiBubblePolicy({
    this.allowedBuiltinShapeNames,
    this.allowedCustomBubbleIds,
    this.enforceStrict = false,
    this.builtInUsageOverrides = const {},
  });

  /// `null` means all 11 built-in shapes are allowed.
  final List<String>? allowedBuiltinShapeNames;

  /// `null` means all installed custom bubbles with `allowAiUse == true` are allowed.
  final List<String>? allowedCustomBubbleIds;

  /// When true, BCS import / MCP bubble mutations reject shapes outside the allowlist.
  final bool enforceStrict;

  /// Optional user-edited usage descriptions for built-in shapes (key = shape.name).
  final Map<String, String> builtInUsageOverrides;

  bool get isCustomized =>
      allowedBuiltinShapeNames != null ||
      allowedCustomBubbleIds != null ||
      enforceStrict ||
      builtInUsageOverrides.isNotEmpty;

  Set<BubbleShape> resolvedAllowedBuiltins() {
    if (allowedBuiltinShapeNames == null) {
      return builtInAiBubbleShapes.toSet();
    }
    final valid = <BubbleShape>{};
    for (final name in allowedBuiltinShapeNames!) {
      for (final shape in builtInAiBubbleShapes) {
        if (shape.name == name) {
          valid.add(shape);
          break;
        }
      }
    }
    return valid;
  }

  bool isBuiltinAllowed(BubbleShape shape) {
    if (shape == BubbleShape.custom) return false;
    return resolvedAllowedBuiltins().contains(shape);
  }

  bool isCustomAllowed(CustomBubbleStyle style) {
    if (allowedCustomBubbleIds == null) return style.allowAiUse;
    return allowedCustomBubbleIds!.contains(style.id);
  }

  List<CustomBubbleStyle> resolvedAllowedCustomStyles(
    Iterable<CustomBubbleStyle> installed,
  ) =>
      [
        for (final style in installed)
          if (isCustomAllowed(style)) style,
      ];

  String usageGuideForBuiltin(BubbleShape shape) {
    final custom = builtInUsageOverrides[shape.name]?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    return defaultBuiltInBubbleUsageGuide(shape);
  }

  bool isPlacementAllowed(
    BubbleShape shape,
    String? customStyleId,
    Iterable<CustomBubbleStyle> installedCustom,
  ) {
    final allowedBuiltins = resolvedAllowedBuiltins();
    final allowedCustom = resolvedAllowedCustomStyles(installedCustom);
    // Match buildPromptSection's documented fallback when the only previously
    // allowed custom bubble was deleted so strict validation never deadlocks.
    if (allowedBuiltins.isEmpty && allowedCustom.isEmpty) {
      return shape == BubbleShape.ellipse;
    }
    if (shape == BubbleShape.custom) {
      if (customStyleId == null || customStyleId.isEmpty) return false;
      final style = installedCustom
          .where((s) => s.id == customStyleId)
          .firstOrNull;
      if (style == null) return false;
      return isCustomAllowed(style);
    }
    return allowedBuiltins.contains(shape);
  }

  AiBubblePolicy copyWith({
    List<String>? allowedBuiltinShapeNames,
    bool clearAllowedBuiltinShapeNames = false,
    List<String>? allowedCustomBubbleIds,
    bool clearAllowedCustomBubbleIds = false,
    bool? enforceStrict,
    Map<String, String>? builtInUsageOverrides,
  }) =>
      AiBubblePolicy(
        allowedBuiltinShapeNames: clearAllowedBuiltinShapeNames
            ? null
            : (allowedBuiltinShapeNames ?? this.allowedBuiltinShapeNames),
        allowedCustomBubbleIds: clearAllowedCustomBubbleIds
            ? null
            : (allowedCustomBubbleIds ?? this.allowedCustomBubbleIds),
        enforceStrict: enforceStrict ?? this.enforceStrict,
        builtInUsageOverrides:
            builtInUsageOverrides ?? this.builtInUsageOverrides,
      );

  factory AiBubblePolicy.fromJson(Map<String, dynamic> json) {
    List<String>? builtins;
    if (json['allowedBuiltinShapeNames'] is List) {
      builtins = (json['allowedBuiltinShapeNames'] as List)
          .map((e) => e.toString())
          .toList(growable: false);
    }
    List<String>? customs;
    if (json['allowedCustomBubbleIds'] is List) {
      customs = (json['allowedCustomBubbleIds'] as List)
          .map((e) => e.toString())
          .toList(growable: false);
    }
    final overrides = <String, String>{};
    if (json['builtInUsageOverrides'] is Map) {
      for (final entry in (json['builtInUsageOverrides'] as Map).entries) {
        final v = entry.value?.toString().trim() ?? '';
        if (v.isNotEmpty) overrides[entry.key.toString()] = v;
      }
    }
    return AiBubblePolicy(
      allowedBuiltinShapeNames: builtins,
      allowedCustomBubbleIds: customs,
      enforceStrict: json['enforceStrict'] == true,
      builtInUsageOverrides: Map.unmodifiable(overrides),
    );
  }

  Map<String, Object?> toJson() => {
        if (allowedBuiltinShapeNames != null)
          'allowedBuiltinShapeNames': allowedBuiltinShapeNames,
        if (allowedCustomBubbleIds != null)
          'allowedCustomBubbleIds': allowedCustomBubbleIds,
        'enforceStrict': enforceStrict,
        if (builtInUsageOverrides.isNotEmpty)
          'builtInUsageOverrides': builtInUsageOverrides,
      };

  /// Builds a dynamic Markdown constraint section injected into AI script
  /// prompts and MCP responses so external AI models strictly obey the user's
  /// allowed bubble selection and custom bubble usage guides.
  String buildPromptSection(List<CustomBubbleStyle> installedCustom) {
    final allowedBuiltins = resolvedAllowedBuiltins();
    final allowedCustom = resolvedAllowedCustomStyles(installedCustom);
    final restricted = allowedBuiltins.length < builtInAiBubbleShapes.length ||
        allowedCustom.isNotEmpty ||
        (installedCustom.isNotEmpty &&
            allowedCustom.length < installedCustom.length) ||
        builtInUsageOverrides.isNotEmpty;
    if (!restricted) return '';

    final buf = StringBuffer()
      ..writeln('## AI 允许生成的气泡白名单与使用场景（用户已定制，必须严格遵守）')
      ..writeln();

    if (allowedBuiltins.isEmpty && allowedCustom.isEmpty) {
      buf.writeln('当前未勾选任何气泡，请至少在软件中启用一种气泡（默认回落 `@气泡=对话气泡`）。');
      return buf.toString();
    }

    buf.writeln(
      '以下为本次用户明确允许使用的气泡清单；**严禁生成清单之外的气泡类型**。请结合下方「什么情况下使用」选择最贴合剧情的气泡：',
    );
    buf.writeln();

    if (allowedBuiltins.isNotEmpty) {
      buf.writeln('### 允许使用的内置气泡（写入 `@气泡=<名称>`）');
      for (final shape in builtInAiBubbleShapes) {
        if (!allowedBuiltins.contains(shape)) continue;
        final name = bcsShapeName(shape);
        final guide = usageGuideForBuiltin(shape);
        buf.writeln('- `@气泡=$name`（英文枚举 `${shape.name}`）：$guide');
      }
      buf.writeln();
    }

    if (allowedCustom.isNotEmpty) {
      buf.writeln(
        '### 允许使用的用户自定义气泡（同时写 `@气泡=自定义气泡` 与 `@自定义气泡ID=<ID>`）',
      );
      for (final style in allowedCustom) {
        final guide = style.effectiveUsageGuide.isEmpty
            ? '用户自定义气泡样式（分类：${style.category}）'
            : style.effectiveUsageGuide;
        final customTailName = style.defaultCustomTailStyleId != null
            ? CustomTailLibrary.instance
                .styleFor(style.defaultCustomTailStyleId)
                ?.name
            : null;
        final tailHint = style.supportsTail
            ? '完整组合【${style.comboSummaryLabel(customTailName: customTailName)}】，直接套用即自动带专属尾巴'
            : '【纯气泡框】无尾巴';
        buf.writeln(
          '- **${style.name}** → `@气泡=自定义气泡` + `@自定义气泡ID=${style.id}`（$tailHint）：$guide',
        );
      }
      buf.writeln();
    }

    final disallowedBuiltins = [
      for (final shape in builtInAiBubbleShapes)
        if (!allowedBuiltins.contains(shape)) bcsShapeName(shape),
    ];
    if (disallowedBuiltins.isNotEmpty) {
      buf.writeln('禁止使用的气泡：${disallowedBuiltins.join('、')}。');
    }
    return buf.toString().trimRight();
  }

  /// Validates that all bubbles in a parsed BCS script obey the strict policy.
  List<String> validateBubbles(
    Iterable<({BubbleShape shape, String? customStyleId, String label})> items,
    List<CustomBubbleStyle> installedCustom,
  ) {
    if (!enforceStrict) return const [];
    final allowedBuiltins = resolvedAllowedBuiltins();
    final allowedCustom = resolvedAllowedCustomStyles(installedCustom);
    final allowedLabels = <String>[
      for (final s in builtInAiBubbleShapes)
        if (allowedBuiltins.contains(s)) bcsShapeName(s),
      for (final c in allowedCustom) '${c.name}(${c.id})',
      if (allowedBuiltins.isEmpty && allowedCustom.isEmpty)
        bcsShapeName(BubbleShape.ellipse),
    ];
    final errors = <String>[];
    for (final item in items) {
      if (!isPlacementAllowed(item.shape, item.customStyleId, installedCustom)) {
        final used = item.shape == BubbleShape.custom
            ? '自定义气泡(${item.customStyleId ?? '未指定ID'})'
            : bcsShapeName(item.shape);
        errors.add(
          '${item.label} 使用了未允许的气泡「$used」；当前 AI 白名单仅允许：${allowedLabels.join('、')}',
        );
      }
    }
    return errors;
  }
}
