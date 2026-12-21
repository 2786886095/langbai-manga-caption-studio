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
  String buildPromptSection(
    List<CustomBubbleStyle> installedCustom, {
    String languageCode = 'zh',
  }) {
    final allowedBuiltins = resolvedAllowedBuiltins();
    final allowedCustom = resolvedAllowedCustomStyles(installedCustom);
    final restricted = allowedBuiltins.length < builtInAiBubbleShapes.length ||
        allowedCustom.isNotEmpty ||
        (installedCustom.isNotEmpty &&
            allowedCustom.length < installedCustom.length) ||
        builtInUsageOverrides.isNotEmpty ||
        enforceStrict;
    if (!restricted) return '';

    final effectiveBuiltins = (allowedBuiltins.isEmpty && allowedCustom.isEmpty)
        ? <BubbleShape>{BubbleShape.ellipse}
        : allowedBuiltins;
    final fellBackToEllipse = allowedBuiltins.isEmpty && allowedCustom.isEmpty;

    final isEn = languageCode == 'en';
    final isJa = languageCode == 'ja';
    final isKo = languageCode == 'ko';
    final isTw = languageCode == 'zh_TW';

    final heading = isEn
        ? '## Allowed AI Bubble Allowlist & Usage Rules (User-Customized, Mandatory)'
        : isJa
            ? '## AI 使用許可フキダシ一覧と用途ルール（ユーザー設定・厳守）'
            : isKo
                ? '## AI 허용 말풍선 목록 및 사용 규칙 (사용자 맞춤 설정 · 필수 준수)'
                : isTw
                    ? '## AI 允許生成的氣泡白名單與使用場景（使用者已自訂，必須嚴格遵守）'
                    : '## AI 允许生成的气泡白名单与使用场景（用户已定制，必须严格遵守）';

    final buf = StringBuffer()
      ..writeln(heading)
      ..writeln();

    if (fellBackToEllipse) {
      buf.writeln(
        isEn
            ? 'No bubble styles are currently checked; falling back strictly to `@气泡=对话气泡` only.'
            : isJa
                ? '現在チェック済みのフキダシがないため、既定で `@气泡=对话气泡` のみにフォールバックします。'
                : isKo
                    ? '현재 선택된 말풍선이 없어 기본값 `@气泡=对话气泡`만 허용됩니다.'
                    : isTw
                        ? '目前未勾選任何氣泡，預設僅回落 `@气泡=对话气泡`。'
                        : '当前未勾选任何气泡，请至少在软件中启用一种气泡（默认回落 `@气泡=对话气泡`）。',
      );
      return buf.toString().trimRight();
    }

    buf.writeln(
      isEn
          ? 'Only the bubble styles listed below are permitted; **never output any bubble type outside this allowlist**. Choose the best match based on each usage rule:'
          : isJa
              ? '以下はユーザーが許可したフキダシ一覧です。**一覧外のフキダシ種類は絶対に出力しないでください**。用途ルールに沿って選択してください：'
              : isKo
                  ? '아래 목록은 사용자가 허용한 말풍선입니다. **목록 외의 말풍선 유형은 절대 출력하지 마세요**. 각 사용 상황에 맞춰 선택하세요:'
                  : isTw
                      ? '以下為本次使用者明確允許使用的氣泡清單；**嚴禁生成清單之外的氣泡類型**。請結合下方「什麼情況下使用」選擇最貼合劇情的氣泡：'
                      : '以下为本次用户明确允许使用的气泡清单；**严禁生成清单之外的气泡类型**。请结合下方「什么情况下使用」选择最贴合剧情的气泡：',
    );
    buf.writeln();

    if (effectiveBuiltins.isNotEmpty) {
      buf.writeln(
        isEn
            ? '### Allowed Built-in Bubbles (write exact protocol token `@气泡=<name>`)'
            : isJa
                ? '### 許可された内蔵フキダシ（プロトコル値 `@气泡=<名称>` をそのまま記述）'
                : isKo
                    ? '### 허용된 기본 말풍선 (프로토콜 값 `@气泡=<이름>` 그대로 사용)'
                    : isTw
                        ? '### 允許使用的內建氣泡（寫入 `@气泡=<名称>`）'
                        : '### 允许使用的内置气泡（写入 `@气泡=<名称>`）',
      );
      for (final shape in builtInAiBubbleShapes) {
        if (!effectiveBuiltins.contains(shape)) continue;
        final name = bcsShapeName(shape);
        final guide = _localizedBuiltinGuide(shape, languageCode);
        buf.writeln('- `@气泡=$name` (`${shape.name}`): $guide');
      }
      buf.writeln();
    }

    if (allowedCustom.isNotEmpty) {
      buf.writeln(
        isEn
            ? '### Allowed Custom Bubbles (write both `@气泡=自定义气泡` and `@自定义气泡ID=<ID>`)'
            : isJa
                ? '### 許可されたカスタムフキダシ（`@气泡=自定义气泡` と `@自定义气泡ID=<ID>` を併記）'
                : isKo
                    ? '### 허용된 사용자 지정 말풍선 (`@气泡=自定义气泡` + `@自定义气泡ID=<ID>` 함께 지정)'
                    : isTw
                        ? '### 允許使用的自訂氣泡（同時寫 `@气泡=自定义气泡` 與 `@自定义气泡ID=<ID>`）'
                        : '### 允许使用的用户自定义气泡（同时写 `@气泡=自定义气泡` 与 `@自定义气泡ID=<ID>`）',
      );
      for (final style in allowedCustom) {
        final guide = style.effectiveUsageGuide.isEmpty
            ? (isEn
                ? 'Custom bubble style (category: ${style.category})'
                : '用户自定义气泡样式（分类：${style.category}）')
            : style.effectiveUsageGuide;
        final customTailName = style.defaultCustomTailStyleId != null
            ? CustomTailLibrary.instance
                .styleFor(style.defaultCustomTailStyleId)
                ?.name
            : null;
        final tailHint = style.supportsTail
            ? (isEn
                ? 'combo [${style.comboSummaryLabel(customTailName: customTailName)}]'
                : '完整组合【${style.comboSummaryLabel(customTailName: customTailName)}】，直接套用即自动带专属尾巴')
            : (isEn ? 'frame only, no tail' : '【纯气泡框】无尾巴');
        buf.writeln(
          '- **${style.name}** -> `@气泡=自定义气泡` + `@自定义气泡ID=${style.id}` ($tailHint): $guide',
        );
      }
      buf.writeln();
    }

    final disallowedBuiltins = [
      for (final shape in builtInAiBubbleShapes)
        if (!effectiveBuiltins.contains(shape)) bcsShapeName(shape),
    ];
    if (disallowedBuiltins.isNotEmpty) {
      buf.writeln(
        isEn
            ? 'Forbidden bubble types: ${disallowedBuiltins.join(', ')}.'
            : isJa
                ? '使用禁止フキダシ：${disallowedBuiltins.join('、')}。'
                : isKo
                    ? '사용 금지 말풍선: ${disallowedBuiltins.join(', ')}.'
                    : isTw
                        ? '禁止使用的氣泡：${disallowedBuiltins.join('、')}。'
                        : '禁止使用的气泡：${disallowedBuiltins.join('、')}。',
      );
    }
    if (enforceStrict) {
      buf.writeln(
        isEn
            ? 'Strict enforcement is ON: scripts containing disallowed bubble types will be rejected on import.'
            : isJa
                ? '厳格ブロックが有効です：許可外のフキダシを含むスクリプトは読み込み時に拒否されます。'
                : isKo
                    ? '엄격 차단이 활성화되었습니다: 허용되지 않은 말풍선이 포함된 스크립트는 가져오기 시 거부됩니다.'
                    : isTw
                        ? '已開啟嚴格攔截：腳本若包含清單之外的氣泡，匯入時將直接攔截報錯。'
                        : '【严格拦截已开启】若脚本包含清单之外的气泡，软件导入时将直接拦截报错。',
      );
    }
    return buf.toString().trimRight();
  }

  String _localizedBuiltinGuide(BubbleShape shape, String languageCode) {
    final custom = builtInUsageOverrides[shape.name]?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    if (languageCode == 'en') {
      return switch (shape) {
        BubbleShape.ellipse => 'Calm, natural routine spoken dialogue (default)',
        BubbleShape.thought => 'Concrete unspoken thought / internal aside',
        BubbleShape.softGlow => 'Memory / tender monologue / dream (no tail)',
        BubbleShape.whisper => 'Whisper / secret / weak fading voice',
        BubbleShape.wavy => 'Fear / sobbing / stuttering / guilt',
        BubbleShape.shout => 'Shouting / yelling / urgent warning',
        BubbleShape.flash => 'Sudden shock / epiphany / intense jolt (no tail)',
        BubbleShape.gloom => 'Menace / killing intent / despair (black fill)',
        BubbleShape.electric => 'Phone / radio / broadcast / AI / system voice',
        BubbleShape.rounded => 'Objective narration / time-place caption (no tail)',
        BubbleShape.plainText => 'SFX / borderless floating text (no frame/tail)',
        BubbleShape.custom => 'Custom bubble style (requires @自定义气泡ID)',
      };
    }
    if (languageCode == 'ja') {
      return switch (shape) {
        BubbleShape.ellipse => '平常の通常会話（基本デフォルト）',
        BubbleShape.thought => '心の声・思考・ツッコミ（雲形＋丸点しっぽ）',
        BubbleShape.softGlow => '回想・優しい独白・夢（しっぽなし）',
        BubbleShape.whisper => 'ささやき・小声・弱気（細破線）',
        BubbleShape.wavy => '恐怖・泣き声・震え・動揺（大波線）',
        BubbleShape.shout => '大声・怒鳴り・緊急警告（爆発トゲ）',
        BubbleShape.flash => '瞬間衝撃・ひらめき・心の絶叫（しっぽなし）',
        BubbleShape.gloom => '殺気・闇落ち・脅し・絶望（黒ベタ反転）',
        BubbleShape.electric => '電話・無線・放送・システム音（稲妻しっぽ）',
        BubbleShape.rounded => '客観ナレーション・場面転換（しっぽなし）',
        BubbleShape.plainText => '擬音・画面直接重ね文字（枠・背景・しっぽなし）',
        BubbleShape.custom => 'カスタムフキダシ（@自定义气泡ID 必須）',
      };
    }
    if (languageCode == 'ko') {
      return switch (shape) {
        BubbleShape.ellipse => '평온한 일상 대화 (기본값)',
        BubbleShape.thought => '속마음·계산·내적 딴지 (구름+점 꼬리)',
        BubbleShape.softGlow => '회상·부드러운 독백·꿈 (꼬리 없음)',
        BubbleShape.whisper => '귓속말·속삭임·약한 목소리 (가는 점선)',
        BubbleShape.wavy => '공포·울먹임·말더듬·추위 (물결선)',
        BubbleShape.shout => '고함·분노·긴급 경고 (폭발 가시)',
        BubbleShape.flash => '순간 충격·깨달음·강렬한 속마음 (꼬리 없음)',
        BubbleShape.gloom => '살기·흑화·협박·절망 (검은 배경 반전)',
        BubbleShape.electric => '전화·무전·방송·시스템 음성 (번개 꼬리)',
        BubbleShape.rounded => '객관적 내레이션·장면 전환 (꼬리 없음)',
        BubbleShape.plainText => '효과음·무테 자유 텍스트 (배경·테두리·꼬리 없음)',
        BubbleShape.custom => '사용자 지정 말풍선 (@自定义气泡ID 필수)',
      };
    }
    return defaultBuiltInBubbleUsageGuide(shape);
  }

  static ({String font, String strokeOpacity, String sample})
      _builtInTableDefaults(BubbleShape shape) => switch (shape) {
            BubbleShape.electric => (
                font: 'Noto Sans SC',
                strokeOpacity: '`2.5` / `100`',
                sample: '滋滋——别吃了，目标已经现身！',
              ),
            BubbleShape.shout => (
                font: 'ZCOOL QingKe HuangYou',
                strokeOpacity: '`3.2` / `100`',
                sample: '你说什么？！就在楼下？！',
              ),
            BubbleShape.flash => (
                font: 'Ma Shan Zheng',
                strokeOpacity: '`3` / `100`',
                sample: '等等——真相竟然是他？！',
              ),
            BubbleShape.whisper => (
                font: 'LXGW WenKai',
                strokeOpacity: '`2.2` / `96`',
                sample: '嘘……小声点，门外有人。',
              ),
            BubbleShape.wavy => (
                font: 'LXGW WenKai',
                strokeOpacity: '`2.5` / `100`',
                sample: '不、不要过来……',
              ),
            BubbleShape.gloom => (
                font: 'Noto Serif SC',
                strokeOpacity: '`2.8` / `100`',
                sample: '呵呵……你以为逃得掉吗？',
              ),
            BubbleShape.softGlow => (
                font: 'LXGW WenKai',
                strokeOpacity: '`0` / `100`',
                sample: '那一天的樱花，好像格外温柔。',
              ),
            BubbleShape.thought => (
                font: 'LXGW WenKai',
                strokeOpacity: '`2.5` / `100`',
                sample: '糟糕，他该不会发现了吧？',
              ),
            BubbleShape.rounded => (
                font: 'Noto Serif SC',
                strokeOpacity: '`2` / `100`',
                sample: '十分钟前，城门外。',
              ),
            BubbleShape.plainText => (
                font: 'Ma Shan Zheng',
                strokeOpacity: '`0` / `100`',
                sample: '轰隆——！',
              ),
            BubbleShape.ellipse => (
                font: 'Noto Sans SC',
                strokeOpacity: '`2` / `100`',
                sample: '你终于来了，先坐下说吧。',
              ),
            BubbleShape.custom => (
                font: 'Noto Sans SC',
                strokeOpacity: '`2` / `100`',
                sample: '按自定义气泡场景填入台词。',
              ),
          };

  static String _builtInVisualHint(BubbleShape shape) => switch (shape) {
        BubbleShape.plainText => '无底色无框无尾',
        BubbleShape.rounded => '无尾巴，纯黑直角框，默认紧靠画面四个角落（左上/右上/左下/右下贴边），推荐字体 Noto Serif SC',
        BubbleShape.electric => '切角框+闪电尾，推荐字体 Noto Sans SC',
        BubbleShape.flash =>
          '高密度海胆放射针，无尾巴，推荐字体 Ma Shan Zheng / ZCOOL QingKe HuangYou',
        BubbleShape.softGlow => '纯净无框羽化柔光，无尾巴，推荐字体 LXGW WenKai',
        BubbleShape.thought => '蓬松云团+气泡珠尾，推荐字体 LXGW WenKai',
        BubbleShape.shout =>
          '紧绷锐利爆发刺+修长利刃指向尾，推荐字体 ZCOOL QingKe HuangYou，@描边=3.2',
        BubbleShape.gloom => '纯黑实底反白压迫框+外白描边，深色字自动反白，推荐字体 Noto Serif SC',
        BubbleShape.wavy => '舒展大波浪轮廓+抖动尾，推荐字体 LXGW WenKai',
        BubbleShape.whisper => '清晰细虚线+柔和弯尾，推荐字体 LXGW WenKai，@描边=2.2',
        BubbleShape.ellipse => '经典椭圆+弯尾，推荐字体 Noto Sans SC',
        BubbleShape.custom => '自定义气泡样式',
      };

  /// Priority order used in the inline BCS v3 selection tree (most specific
  /// channels first, falling back to dialogue ellipse last).
  static const List<BubbleShape> _decisionTreeOrder = <BubbleShape>[
    BubbleShape.plainText,
    BubbleShape.rounded,
    BubbleShape.electric,
    BubbleShape.flash,
    BubbleShape.softGlow,
    BubbleShape.thought,
    BubbleShape.shout,
    BubbleShape.gloom,
    BubbleShape.wavy,
    BubbleShape.whisper,
    BubbleShape.ellipse,
  ];

  /// Returns a compact list of human-readable labels for every bubble style
  /// currently synced into the AI prompt (both built-in and custom styles).
  List<String> syncedBubbleLabels(List<CustomBubbleStyle> installedCustom) {
    final allowedBuiltins = resolvedAllowedBuiltins();
    final allowedCustom = resolvedAllowedCustomStyles(installedCustom);
    final labels = <String>[
      for (final shape in builtInAiBubbleShapes)
        if (allowedBuiltins.contains(shape)) bcsShapeName(shape),
      for (final style in allowedCustom) '${style.name}（自定义）',
    ];
    if (labels.isEmpty) {
      return <String>[bcsShapeName(BubbleShape.ellipse)];
    }
    return labels;
  }

  /// Builds the live synchronized inline bubble selection rules injected
  /// directly inside the copyable BCS v3 prompt block.
  String buildInlineV3BubbleRules(List<CustomBubbleStyle> installedCustom) {
    final allowedBuiltins = resolvedAllowedBuiltins();
    final allowedCustom = resolvedAllowedCustomStyles(installedCustom);
    final totalAllowed = allowedBuiltins.length + allowedCustom.length;
    final restrictedBuiltins =
        allowedBuiltins.length < builtInAiBubbleShapes.length;
    final buf = StringBuffer();

    if (totalAllowed == 0) {
      buf.writeln('【当前已同步的 AI 可用气泡清单（未勾选任何气泡，默认仅回落对话气泡）】');
      buf.writeln(
        '1. ${usageGuideForBuiltin(BubbleShape.ellipse)} -> @气泡=${bcsShapeName(BubbleShape.ellipse)}（${_builtInVisualHint(BubbleShape.ellipse)}）',
      );
      buf.write('【选框节制铁律】请仅使用上述允许的气泡类型，严禁输出未授权气泡。');
      return buf.toString();
    }

    final strictHint = restrictedBuiltins || enforceStrict
        ? '严禁使用清单之外的气泡；按以下顺序首次命中即选定'
        : '禁止所有台词无脑填对话气泡；按以下顺序首次命中即选定，仅平静日常口语回落对话气泡';
    buf.writeln(
      '【当前已同步的 AI 可用气泡清单（共 $totalAllowed 种；$strictHint）】',
    );
    var step = 1;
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
      final fontHint = style.recommendedFont != null &&
              style.recommendedFont!.trim().isNotEmpty
          ? '，推荐字体 ${style.recommendedFont}'
          : '';
      buf.writeln(
        '${step++}. $guide -> @气泡=自定义气泡 + @自定义气泡ID=${style.id}（自定义「${style.name}」，$tailHint$fontHint）',
      );
    }
    for (final shape in _decisionTreeOrder) {
      if (!allowedBuiltins.contains(shape)) continue;
      final name = bcsShapeName(shape);
      final guide = usageGuideForBuiltin(shape);
      buf.writeln(
        '${step++}. $guide -> @气泡=$name（${_builtInVisualHint(shape)}）',
      );
    }

    final disallowedBuiltins = [
      for (final shape in builtInAiBubbleShapes)
        if (!allowedBuiltins.contains(shape)) bcsShapeName(shape),
    ];
    if (disallowedBuiltins.isNotEmpty) {
      buf.writeln('【禁止使用的气泡】${disallowedBuiltins.join('、')}。');
    }
    if (enforceStrict) {
      buf.writeln('【严格拦截已开启】若脚本包含清单之外的气泡，软件导入时将直接拦截报错。');
    }
    final allowNarration = allowedBuiltins.contains(BubbleShape.rounded);
    final narrationRule = allowNarration
        ? '；旁白框默认紧靠画面四个角落之一（左上/右上/左下/右下贴边安全区，不悬空遮挡主体）'
        : '';
    buf.write(
      restrictedBuiltins
          ? '【选框节制铁律】同一画面不要全部堆满高强度特效框，请仅在上方已同步的 $totalAllowed 种允许气泡内按剧情语气精准切换$narrationRule。'
          : '【选框节制铁律】同一画面不要全部堆满高强度特效框，应以对话气泡为呼吸基底，但在人物表情/动作/语气出现明确拐点时必须切换到对应情绪频道$narrationRule。',
    );
    return buf.toString();
  }

  String _buildSyncedZhReferenceTable(
    Set<BubbleShape> effectiveBuiltins,
    List<CustomBubbleStyle> allowedCustom,
  ) {
    final buf = StringBuffer()
      ..writeln('| 剧情瞬间 / 适用场景 | `@气泡` | 推荐 `@字体` | 推荐 `@描边` / `@白底透明度` | 台词语气示范 |')
      ..writeln('|---|---|---|---|---|');
    for (final style in allowedCustom) {
      final guide = style.effectiveUsageGuide.isEmpty
          ? '自定义气泡（${style.category}）'
          : style.effectiveUsageGuide.replaceAll('|', '／');
      final font = (style.recommendedFont != null &&
              style.recommendedFont!.trim().isNotEmpty)
          ? style.recommendedFont!.trim()
          : 'Noto Sans SC';
      buf.writeln(
        '| $guide | `自定义气泡` + `@自定义气泡ID=${style.id}` | `$font` | `2` / `100` | 自定义「${style.name.replaceAll('|', '／')}」台词示例 |',
      );
    }
    for (final shape in _decisionTreeOrder) {
      if (!effectiveBuiltins.contains(shape)) continue;
      final d = _builtInTableDefaults(shape);
      final guide = usageGuideForBuiltin(shape).replaceAll('|', '／');
      buf.writeln(
        '| $guide | `${bcsShapeName(shape)}` | `${d.font}` | ${d.strokeOpacity} | ${d.sample} |',
      );
    }
    return buf.toString().trimRight();
  }

  String _buildSyncedFastProdBubbleSection(
    Set<BubbleShape> effectiveBuiltins,
    List<CustomBubbleStyle> allowedCustom,
  ) {
    final total = effectiveBuiltins.length + allowedCustom.length;
    final buf = StringBuffer()
      ..writeln('【气泡类型】')
      ..writeln('@气泡严格仅限使用以下已同步的 $total 种允许类型（严禁输出清单之外的气泡）：');
    for (final style in allowedCustom) {
      buf.writeln('自定义气泡（配合 @自定义气泡ID=${style.id}，自定义「${style.name}」）');
    }
    for (final shape in builtInAiBubbleShapes) {
      if (!effectiveBuiltins.contains(shape)) continue;
      buf.writeln(bcsShapeName(shape));
    }
    buf.writeln();
    for (final style in allowedCustom) {
      final guide = style.effectiveUsageGuide.isEmpty
          ? '用户自定义气泡样式（分类：${style.category}）'
          : style.effectiveUsageGuide;
      buf.writeln('“自定义气泡 + @自定义气泡ID=${style.id}”（${style.name}）：$guide。');
    }
    for (final shape in builtInAiBubbleShapes) {
      if (!effectiveBuiltins.contains(shape)) continue;
      buf.writeln(
        '${usageGuideForBuiltin(shape)}使用“${bcsShapeName(shape)}”（${_builtInVisualHint(shape)}）。',
      );
    }
    final disallowed = [
      for (final shape in builtInAiBubbleShapes)
        if (!effectiveBuiltins.contains(shape)) bcsShapeName(shape),
    ];
    if (disallowed.isNotEmpty) {
      buf.writeln('禁止使用：${disallowed.join('、')}。');
    }
    return buf.toString().trimRight();
  }

  static BubbleShape? _builtInShapeFromProtocolName(String name) {
    for (final shape in builtInAiBubbleShapes) {
      if (bcsShapeName(shape) == name) return shape;
    }
    return null;
  }

  /// Replaces disallowed `@气泡=<type>` lines ONLY inside fenced ````text`
  /// BCS script blocks (never corrupting prose explanations outside code blocks).
  String _syncFencedBcsBubbleLines(
    String text,
    Set<BubbleShape> effectiveBuiltins,
    List<CustomBubbleStyle> allowedCustom,
  ) {
    final fallbackChoices = <String>[
      for (final style in allowedCustom)
        '@气泡=自定义气泡\n@自定义气泡ID=${style.id}',
      for (final shape in _decisionTreeOrder)
        if (effectiveBuiltins.contains(shape)) '@气泡=${bcsShapeName(shape)}',
    ];
    if (fallbackChoices.isEmpty) return text;
    var choiceIdx = 0;
    var inTextFence = false;
    final out = <String>[];
    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (!inTextFence && trimmed.startsWith('```text')) {
        inTextFence = true;
        out.add(line);
        continue;
      }
      if (inTextFence && trimmed == '```') {
        inTextFence = false;
        out.add(line);
        continue;
      }
      if (inTextFence && trimmed.startsWith('@气泡=')) {
        final rawName = trimmed.substring(4).trim();
        final shape = _builtInShapeFromProtocolName(rawName);
        if (shape != null && !effectiveBuiltins.contains(shape)) {
          final replacement = fallbackChoices[choiceIdx % fallbackChoices.length];
          choiceIdx++;
          out.add(replacement);
          continue;
        }
      }
      out.add(line);
    }
    return out.join('\n');
  }

  /// Dynamically rebuilds the localized vocabulary bullet list (`- Bubble types`
  /// / `- 氣泡類型` / `- 種類` / `- 종류` up to the tail-values bullet) so the
  /// count and every line match the active allowlist without stale "11" counts
  /// or combined `纯文字`/`旁白框` lines.
  String _replaceLocalizedVocabBullets(
    String text,
    Set<BubbleShape> effectiveBuiltins,
    List<CustomBubbleStyle> allowedCustom,
    String languageCode,
  ) {
    final lines = text.split('\n');
    final headerPrefixes = const [
      '- Bubble types (',
      '- 氣泡類型（',
      '- 種類（',
      '- 종류 (',
    ];
    final headerIdx = lines.indexWhere(
      (line) => headerPrefixes.any((prefix) => line.startsWith(prefix)),
    );
    if (headerIdx < 0) return text;
    var endIdx = headerIdx + 1;
    while (endIdx < lines.length && lines[endIdx].startsWith('  - ')) {
      endIdx++;
    }
    final total = effectiveBuiltins.length + allowedCustom.length;
    final header = switch (languageCode) {
      'en' =>
        '- Bubble types ($total allowed channels — strictly use ONLY the channels listed below):',
      'ja' =>
        '- 種類（現在許可されている $total 種のみ。一覧外の吹き出しは使用禁止）：',
      'ko' =>
        '- 종류 (현재 허용된 $total가지만 사용 — 목록 외 말풍선 사용 금지):',
      _ => '- 氣泡類型（目前已同步 $total 種允許頻道，嚴禁使用清單外的氣泡）：',
    };
    final replacement = <String>[
      header,
      for (final style in allowedCustom)
        '  - `自定义气泡` + `@自定义气泡ID=${style.id}` (${style.name}) = ${style.effectiveUsageGuide.isEmpty ? style.category : style.effectiveUsageGuide}',
      for (final shape in _decisionTreeOrder)
        if (effectiveBuiltins.contains(shape))
          '  - `${bcsShapeName(shape)}` = ${_localizedBuiltinGuide(shape, languageCode)}',
    ];
    return [
      ...lines.sublist(0, headerIdx),
      ...replacement,
      ...lines.sublist(endIdx),
    ].join('\n');
  }

  String _replaceLocalizedBubbleBlock(
    String text,
    String startMarker,
    String endMarker,
    Set<BubbleShape> effectiveBuiltins,
    List<CustomBubbleStyle> allowedCustom,
    String languageCode,
  ) {
    final s = text.indexOf(startMarker);
    if (s < 0) return text;
    final e = text.indexOf(endMarker, s + startMarker.length);
    if (e <= s) return text;
    final total = effectiveBuiltins.length + allowedCustom.length;
    final buf = StringBuffer()..writeln(startMarker);
    final intro = switch (languageCode) {
      'en' =>
        'Use ONLY the following $total allowed protocol values after `@气泡=` (never use bubble types outside this allowlist):',
      'ja' =>
        '`@气泡=` の後には現在許可されている次の $total 種のみを使用してください（一覧外は使用禁止）：',
      'ko' =>
        '`@气泡=` 뒤에는 현재 허용된 아래 $total가지 값만 사용하세요(목록 외 사용 금지):',
      _ => '`@气泡=` 後僅限使用以下已同步的 $total 種允許類型（嚴禁輸出清單之外的氣泡）：',
    };
    buf.writeln(intro);
    for (final style in allowedCustom) {
      final guide = style.effectiveUsageGuide.isEmpty
          ? style.category
          : style.effectiveUsageGuide;
      buf.writeln('自定义气泡 (+ @自定义气泡ID=${style.id}, ${style.name}) = $guide');
    }
    for (final shape in builtInAiBubbleShapes) {
      if (!effectiveBuiltins.contains(shape)) continue;
      buf.writeln(
        '${bcsShapeName(shape)} = ${_localizedBuiltinGuide(shape, languageCode)}',
      );
    }
    return '${text.substring(0, s)}${buf.toString().trimRight()}\n\n${text.substring(e)}';
  }

  /// Synchronizes the user's selected AI bubbles directly into the static guide
  /// markdown (both Simplified Chinese v3/v2 sections and localized guides) so
  /// copying any section immediately reflects the active bubble allowlist.
  String applyToAiScriptGuide(
    String rawGuide,
    List<CustomBubbleStyle> installedCustom, {
    String languageCode = 'zh',
  }) {
    final normalized = rawGuide.replaceAll('\r\n', '\n');
    final allowedBuiltins = resolvedAllowedBuiltins();
    final allowedCustom = resolvedAllowedCustomStyles(installedCustom);
    final needsSync = allowedBuiltins.length < builtInAiBubbleShapes.length ||
        allowedCustom.isNotEmpty ||
        (installedCustom.isNotEmpty &&
            allowedCustom.length < installedCustom.length) ||
        builtInUsageOverrides.isNotEmpty ||
        enforceStrict;
    if (!needsSync) return normalized;

    final effectiveBuiltins = (allowedBuiltins.isEmpty && allowedCustom.isEmpty)
        ? <BubbleShape>{BubbleShape.ellipse}
        : allowedBuiltins;

    const v3StartMarker = '【11频道互斥选框决策树';
    const v3EndMarker = '【内置离线可用字体';
    final startIdx = normalized.indexOf(v3StartMarker);
    final endIdx =
        startIdx >= 0 ? normalized.indexOf(v3EndMarker, startIdx) : -1;

    if (startIdx >= 0 && endIdx > startIdx) {
      final inlineBlock = buildInlineV3BubbleRules(installedCustom);
      var updated =
          '${normalized.substring(0, startIdx)}$inlineBlock\n${normalized.substring(endIdx)}';

      // Keep all fenced BCS script examples aligned with the active allowlist.
      updated = _syncFencedBcsBubbleLines(
        updated,
        effectiveBuiltins,
        allowedCustom,
      );

      // Rebuild the quick reference table from the active allowlist (including
      // custom bubbles and custom usage descriptions) so it never leaves an
      // empty header-only table or contradicts the allowlist.
      const tableHeading = '### 多情绪气泡 × 内置字体联动示范（AI 选框参考）';
      final tableHeadingIdx = updated.indexOf(tableHeading);
      if (tableHeadingIdx >= 0) {
        final tableStart = updated.indexOf('\n|', tableHeadingIdx);
        if (tableStart >= 0) {
          final lines = updated.substring(tableStart + 1).split('\n');
          var tableLineCount = 0;
          while (tableLineCount < lines.length &&
              lines[tableLineCount].startsWith('|')) {
            tableLineCount++;
          }
          if (tableLineCount > 0) {
            final tableEndOffset = tableStart +
                1 +
                lines.take(tableLineCount).join('\n').length;
            final rebuiltTable = _buildSyncedZhReferenceTable(
              effectiveBuiltins,
              allowedCustom,
            );
            updated =
                '${updated.substring(0, tableStart + 1)}$rebuiltTable${updated.substring(tableEndOffset)}';
          }
        }
      }

      // Keep the legacy v2 channel bullet and channel description line aligned.
      final v2AllowedLabels = <String>[
        for (final shape in builtInAiBubbleShapes)
          if (effectiveBuiltins.contains(shape)) '`${bcsShapeName(shape)}`',
        if (allowedCustom.isNotEmpty)
          '`自定义气泡`（配合 `@自定义气泡ID`：${allowedCustom.map((s) => '${s.name}=${s.id}').join('、')}）',
      ];
      final v2Regex =
          RegExp(r'^- `@气泡` 可使用 11 种互斥漫画频道：.*$', multiLine: true);
      updated = updated.replaceFirst(
        v2Regex,
        '- `@气泡` 当前允许使用（已自动同步）：${v2AllowedLabels.join('、')}。',
      );

      final v2DescParts = <String>[
        for (final shape in builtInAiBubbleShapes)
          if (effectiveBuiltins.contains(shape))
            '${bcsShapeName(shape)}用于${usageGuideForBuiltin(shape)}',
        for (final style in allowedCustom)
          '自定义气泡(${style.id}/${style.name})用于${style.effectiveUsageGuide.isEmpty ? style.category : style.effectiveUsageGuide}',
      ];
      final v2DescRegex =
          RegExp(r'^- 对话气泡用于平静日常对白；.*$', multiLine: true);
      updated = updated.replaceFirst(
        v2DescRegex,
        '- 已同步气泡用途说明：${v2DescParts.join('；')}。',
      );

      // Keep the "AI 快速生产版" fixed prompt's 【气泡类型】 section aligned too.
      const fastStart = '【气泡类型】';
      const fastEnd = '【字体颜色】';
      final fastStartIdx = updated.indexOf(fastStart);
      final fastEndIdx =
          fastStartIdx >= 0 ? updated.indexOf(fastEnd, fastStartIdx) : -1;
      if (fastStartIdx >= 0 && fastEndIdx > fastStartIdx) {
        final fastBlock = _buildSyncedFastProdBubbleSection(
          effectiveBuiltins,
          allowedCustom,
        );
        updated =
            '${updated.substring(0, fastStartIdx)}$fastBlock\n\n${updated.substring(fastEndIdx)}';
      }

      // Annotate the plain-text appendix if plainText is currently disabled.
      if (!effectiveBuiltins.contains(BubbleShape.plainText)) {
        const plainSection = '## 无框纯文字的使用与示例';
        updated = updated.replaceFirst(
          plainSection,
          '$plainSection\n\n> 注意：你当前在「AI 可选气泡」中未启用 `纯文字`，AI 严禁输出 `@气泡=纯文字`；如需使用请先在软件中勾选启用。',
        );
      }

      return updated;
    }

    // Localized guides (zh_TW / en / ja / ko): inject localized allowlist near
    // top AND synchronize fenced BCS examples, vocabulary list, and v2 prompt.
    var updated = _syncFencedBcsBubbleLines(
      normalized,
      effectiveBuiltins,
      allowedCustom,
    );
    final section = buildPromptSection(
      installedCustom,
      languageCode: languageCode,
    );
    if (section.isNotEmpty) {
      final firstFence = updated.indexOf('```text');
      if (firstFence > 0) {
        updated =
            '${updated.substring(0, firstFence)}$section\n\n${updated.substring(firstFence)}';
      } else {
        updated = '$section\n\n$updated';
      }
    }

    // Dynamically rebuild the localized vocabulary list (removes stale "11"
    // count and handles combined `纯文字`/`旁白框` lines cleanly).
    updated = _replaceLocalizedVocabBullets(
      updated,
      effectiveBuiltins,
      allowedCustom,
      languageCode,
    );

    // Sync the fixed production prompt's bubble types block for each locale.
    updated = _replaceLocalizedBubbleBlock(
      updated,
      '[BUBBLE TYPES]',
      '[TEXT COLORS]',
      effectiveBuiltins,
      allowedCustom,
      'en',
    );
    updated = _replaceLocalizedBubbleBlock(
      updated,
      '【氣泡類型】',
      '【字體顏色】',
      effectiveBuiltins,
      allowedCustom,
      'zh_TW',
    );
    updated = _replaceLocalizedBubbleBlock(
      updated,
      '【吹き出し種類】',
      '【文字色】',
      effectiveBuiltins,
      allowedCustom,
      'ja',
    );
    updated = _replaceLocalizedBubbleBlock(
      updated,
      '[말풍선 종류]',
      '[글자 색상]',
      effectiveBuiltins,
      allowedCustom,
      'ko',
    );
    return updated;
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
