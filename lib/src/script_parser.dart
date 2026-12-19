import 'dart:math' as math;
import 'dart:ui' as ui;

import 'models.dart';
import 'app_localization.dart';

class ScriptImageSection {
  ScriptImageSection({
    required this.number,
    required this.legacyHeader,
    this.originalName,
  });

  final int number;
  final bool legacyHeader;
  String? originalName;
  int? declaredWidth;
  int? declaredHeight;
  final List<CaptionLine> captions = [];
}

class ScriptParseResult {
  const ScriptParseResult(
    this.byFile,
    this.unassigned, [
    this.warnings = const [],
    this.sections = const [],
    this.version = 2,
    this.errors = const [],
  ]);
  final Map<String, List<CaptionLine>> byFile;
  final List<CaptionLine> unassigned;
  final List<String> warnings;
  final List<ScriptImageSection> sections;
  final int version;
  final List<String> errors;

  bool get usesSequentialFormat =>
      sections.any((section) => !section.legacyHeader);
}

ScriptParseResult parseCaptionScript(String source) {
  final byFile = <String, List<CaptionLine>>{};
  final unassigned = <CaptionLine>[];
  final warnings = <String>[];
  final errors = <String>[];
  final sections = <ScriptImageSection>[];
  final directives = <String, String>{};
  final textBuffer = <String>[];
  String? currentFile;
  ScriptImageSection? currentSection;
  var usesBcsFormat = false;
  var scriptVersion = 2;
  var blockLine = 1;
  var literalBody = false;
  var literalLinesRemaining = 0;

  void addCaption(CaptionLine caption) {
    currentSection?.captions.add(caption);
    if (currentFile == null) {
      unassigned.add(caption);
    } else {
      byFile.putIfAbsent(currentFile, () => []).add(caption);
    }
  }

  void flushBlock() {
    final rawText =
        literalBody ? textBuffer.join('\n') : textBuffer.join('\n').trim();
    if (rawText.isEmpty && !literalBody) {
      // R28: Even if a trailing or empty block has no caption text, never drop
      // explicit blocking errors on declared key directives like `@矩形=`.
      if (directives.containsKey('矩形')) {
        _parsePixelRect(directives['矩形'], blockLine, errors);
      }
      directives.clear();
      textBuffer.clear();
      return;
    }
    // Directive blocks contain literal caption text. A colon may be narration,
    // a time, or a URL; only legacy line input infers a speaker from it.
    final speaker = directives['角色']?.trim() ?? '';
    final text = rawText;
    if (text.isEmpty && !literalBody) {
      warnings.add('第 $blockLine 行：字幕正文为空，已忽略。');
    } else {
      addCaption(
        CaptionLine(
          speaker: speaker,
          text: text,
          layout: directives.isEmpty
              ? null
              : _buildLayoutSpec(directives, blockLine, warnings, errors,
                  version: scriptVersion),
          bubbleId: directives['气泡ID']?.trim() ?? '',
        ),
      );
    }
    directives.clear();
    textBuffer.clear();
    literalBody = false;
    literalLinesRemaining = 0;
  }

  final normalizedSource =
      source.startsWith('\ufeff') ? source.substring(1) : source;
  final lines = normalizedSource.split(RegExp(r'\r?\n'));
  for (var index = 0; index < lines.length; index++) {
    if (literalLinesRemaining > 0) {
      // BCS 3 counted bodies are literal, including blank lines, whitespace,
      // comments and strings that look like image headers or directives.
      textBuffer.add(lines[index]);
      literalLinesRemaining--;
      if (literalLinesRemaining == 0) flushBlock();
      continue;
    }
    final lineNumber = index + 1;
    final line = lines[index].trim();
    if (line.startsWith('#')) continue;
    if (line.isEmpty) {
      if (textBuffer.isNotEmpty) flushBlock();
      continue;
    }
    final sequentialHeader = RegExp(r'^\[图片\s*(\d+)\]$').firstMatch(line);
    if (sequentialHeader != null) {
      flushBlock();
      final number = int.tryParse(sequentialHeader.group(1)!);
      if (number == null || number <= 0) {
        warnings.add('第 $lineNumber 行：图片段编号无效，已忽略。');
        continue;
      }
      currentFile = null;
      currentSection = ScriptImageSection(number: number, legacyHeader: false);
      sections.add(currentSection);
      blockLine = lineNumber + 1;
      continue;
    }
    final header = RegExp(r'^\[(.+?)\]$').firstMatch(line);
    if (header != null) {
      flushBlock();
      currentFile = header.group(1)!.trim();
      byFile.putIfAbsent(currentFile, () => []);
      currentSection = ScriptImageSection(
        number: sections.length + 1,
        legacyHeader: true,
        originalName: currentFile,
      );
      sections.add(currentSection);
      blockLine = lineNumber + 1;
      continue;
    }
    if (line.startsWith('@')) {
      if (textBuffer.isNotEmpty) flushBlock();
      final match = RegExp(r'^@([^=＝]+)[=＝](.*)$').firstMatch(line);
      if (match == null) {
        if (line == '@矩形' || line.startsWith('@矩形 ')) {
          errors.add('第 $lineNumber 行：@矩形 指令缺少 =x,y,宽,高 四个像素数值。');
        } else {
          warnings.add('第 $lineNumber 行：指令必须使用 @名称=值。');
        }
        continue;
      }
      final key = match.group(1)!.trim();
      final value = match.group(2)!.trim();
      if (key == '正文行数') {
        final count = int.tryParse(value);
        if (scriptVersion < 3 ||
            currentSection == null ||
            count == null ||
            count < 0 ||
            count > 100000) {
          errors.add('第 $lineNumber 行：@正文行数 仅适用于 BCS v3 图片段，必须是 0–100000 的整数。');
          continue;
        }
        blockLine = lineNumber;
        literalBody = true;
        literalLinesRemaining = count;
        if (count == 0) flushBlock();
        continue;
      }
      if (currentSection == null && const {'格式', '版本', '坐标单位'}.contains(key)) {
        if (key == '格式' && value == 'BCS顺序字幕脚本') {
          usesBcsFormat = true;
        }
        if (key == '版本') {
          scriptVersion = int.tryParse(value) ?? 0;
          if (!const {1, 2, 3}.contains(scriptVersion)) {
            warnings.add('第 $lineNumber 行：仅支持 BCS 版本 1、2、3。');
          }
        }
        continue;
      }
      if (currentSection != null && key == '原文件名') {
        currentSection.originalName = value;
        continue;
      }
      if (currentSection != null && key == '原图尺寸') {
        final size = _parsePixelSize(value);
        if (size == null) {
          warnings.add('第 $lineNumber 行：@原图尺寸 必须是正整数宽x高，例如 1080x1920。');
        } else {
          currentSection
            ..declaredWidth = size.$1
            ..declaredHeight = size.$2;
        }
        continue;
      }
      const bubbleDirectiveKeys = {
        '气泡ID',
        '角色',
        '矩形',
        '坐标',
        '尺寸',
        '位置',
        '尾巴',
        '尾巴位置',
        '尾巴样式',
        '自定义尾巴',
        '自定义尾巴ID',
        '尾巴长度',
        '尾尖偏移',
        '尾根角度',
        '尾巴弯度',
        '尾巴宽度',
        '气泡',
        '自定义气泡',
        '自定义气泡ID',
        '字体',
        '字号',
        '颜色',
        '行距',
        '描边',
        '白底透明度',
        '字号模式',
        '文字描边',
        '文字描边颜色',
        '字距',
        '对齐',
        '字体素材ID',
        '样式ID',
      };
      if (!bubbleDirectiveKeys.contains(key)) {
        warnings.add('第 $lineNumber 行：未知指令 @$key，请检查拼写。');
      }
      if (key == '气泡ID' && directives.containsKey('气泡ID')) flushBlock();
      if (key == '角色' && directives.containsKey('角色')) flushBlock();
      // R28: Validate `@矩形` immediately when parsed so a subsequent valid
      // `@矩形=...` cannot overwrite and mask an earlier invalid declaration.
      if (key == '矩形') {
        if (directives.containsKey('矩形')) {
          errors.add('第 $lineNumber 行：同一气泡重复声明了 @矩形 指令。');
        } else if (_parsePixelRect(value, lineNumber, errors) == null) {
          // Error already recorded immediately; avoid duplicate error in _buildLayoutSpec.
          blockLine = lineNumber;
          continue;
        }
      }
      directives[key] = value;
      blockLine = lineNumber;
      continue;
    }
    final legacyLine = directives.isEmpty &&
        !usesBcsFormat &&
        (currentSection == null || currentSection.legacyHeader);
    if (legacyLine) {
      final separator = line.indexOf(RegExp(r'[:：]'));
      final caption = separator > 0
          ? CaptionLine(
              speaker: line.substring(0, separator).trim(),
              text: line.substring(separator + 1).trim(),
            )
          : CaptionLine(speaker: '', text: line);
      if (caption.text.isNotEmpty) addCaption(caption);
    } else {
      textBuffer.add(line);
    }
  }
  if (literalLinesRemaining > 0) {
    errors.add('第 $blockLine 行：正文行数不足，还缺 $literalLinesRemaining 行；脚本不能应用。');
    directives.clear();
    textBuffer.clear();
    literalBody = false;
    literalLinesRemaining = 0;
  } else {
    flushBlock();
  }
  for (var i = 0; i < sections.length; i++) {
    final section = sections[i];
    if (!section.legacyHeader && section.number != i + 1) {
      warnings.add('图片段顺序错误：第 ${i + 1} 段应写为 [图片 ${i + 1}]。');
    }
    if (!section.legacyHeader &&
        (section.declaredWidth == null || section.declaredHeight == null)) {
      warnings.add('第 ${section.number} 张缺少有效的 @原图尺寸。');
    }
  }
  return ScriptParseResult(
    byFile,
    unassigned,
    warnings.map(tr).toList(growable: false),
    sections,
    scriptVersion,
    errors.map(tr).toList(growable: false),
  );
}

List<String> validateScriptForPages(
  ScriptParseResult parsed,
  List<ImagePage> pages,
) {
  final errors = <String>[];
  if (!const {1, 2, 3}.contains(parsed.version)) {
    errors.add('仅支持 BCS 版本 1、2、3，不能应用未知版本的脚本。');
  }
  if (parsed.sections.length != pages.length) {
    errors.add(
      '图片共 ${pages.length} 张，但脚本有 ${parsed.sections.length} 个图片段。两者必须完全一致。',
    );
  }
  final bubbleIds = <String>{};
  for (var i = 0; i < parsed.sections.length && i < pages.length; i++) {
    final section = parsed.sections[i];
    final page = pages[i];
    if (!section.legacyHeader) {
      if (section.number != i + 1) {
        errors.add('第 ${i + 1} 个图片段必须写为 [图片 ${i + 1}]。');
      }
      if (section.declaredWidth == null || section.declaredHeight == null) {
        errors.add('第 ${i + 1} 张缺少 @原图尺寸。');
      } else if (section.declaredWidth != page.originalWidth ||
          section.declaredHeight != page.originalHeight) {
        errors.add(
          '第 ${i + 1} 张尺寸不一致：脚本 ${section.declaredWidth}x${section.declaredHeight}，实际 ${page.originalWidth}x${page.originalHeight}。',
        );
      }
    }
    for (var bubbleIndex = 0;
        bubbleIndex < section.captions.length;
        bubbleIndex++) {
      final caption = section.captions[bubbleIndex];
      final bubbleId = caption.bubbleId;
      if (!section.legacyHeader && bubbleId.isEmpty) {
        errors.add('第 ${i + 1} 张 / 气泡 ${bubbleIndex + 1} 缺少 @气泡ID。');
      } else if (bubbleId.isNotEmpty && !bubbleIds.add(bubbleId)) {
        errors.add('气泡 ID“$bubbleId”重复；每个气泡必须使用唯一 ID。');
      }
      final spec = caption.layout;
      if (spec?.x != null &&
          spec?.y != null &&
          spec?.width != null &&
          spec?.height != null &&
          (!spec!.x!.isFinite ||
              !spec.y!.isFinite ||
              !spec.width!.isFinite ||
              !spec.height!.isFinite ||
              spec.x! + spec.width! > page.originalWidth + 0.01 ||
              spec.y! + spec.height! > page.originalHeight + 0.01)) {
        errors.add('第 ${i + 1} 张 / 气泡 ${bubbleIndex + 1} 的 @矩形 超出原图。');
      }
    }
  }
  return [...parsed.errors, ...errors.map(tr)];
}

CaptionLayoutSpec _buildLayoutSpec(
    Map<String, String> values, int line, List<String> warnings, List<String> errors,
    {int version = 2}) {
  final rect = _parsePixelRect(values['矩形'], line, errors);
  final coordinate = _parsePercentPair(values['坐标'], '坐标', line, warnings);
  final size = _parsePercentPair(
    values['尺寸'],
    '尺寸',
    line,
    warnings,
    requirePositive: true,
  );
  final preset = values['位置']?.trim();
  const validPresets = {'左上', '中上', '右上', '左中', '居中', '右中', '左下', '中下', '右下'};
  if (preset != null && !validPresets.contains(preset)) {
    warnings.add('第 $line 行：位置“$preset”无效，请使用左上、中上、右上、左中、居中、右中、左下、中下或右下。');
  }
  final BubbleShape? shape = switch (values['气泡']?.trim()) {
    null => null,
    '椭圆' ||
    '对话' ||
    '对话气泡' ||
    '普通' ||
    '正常' ||
    'ellipse' ||
    'dialogue' ||
    'speech' =>
      BubbleShape.ellipse,
    '圆角' ||
    '旁白' ||
    '旁白框' ||
    '双框旁白' ||
    '标题框' ||
    '解说' ||
    '叙述' ||
    '转场' ||
    'rounded' ||
    'narration' ||
    'caption' =>
      BubbleShape.rounded,
    '思考' ||
    '心理' ||
    '心理气泡' ||
    '心声' ||
    '内心' ||
    '独白' ||
    '吐槽' ||
    'thought' ||
    'think' =>
      BubbleShape.thought,
    '惊喊' ||
    '震惊' ||
    '爆炸' ||
    '惊喊气泡' ||
    '震惊气泡' ||
    '怒吼' ||
    '怒吼气泡' ||
    '大喊' ||
    '咆哮' ||
    '尖叫' ||
    '喊叫' ||
    '吵架' ||
    '警告' ||
    'shout' ||
    'scream' ||
    'yell' ||
    'roar' ||
    'burst' =>
      BubbleShape.shout,
    '耳语' ||
    '低语' ||
    '耳语气泡' ||
    '低语气泡' ||
    '轻声' ||
    '悄悄话' ||
    '小声' ||
    '虚弱' ||
    '自言自语' ||
    'whisper' ||
    'murmur' =>
      BubbleShape.whisper,
    '纯文字' ||
    '无框文字' ||
    '拟声词' ||
    '音效' ||
    '特效字' ||
    'sfx' ||
    'text' ||
    'plainText' =>
      BubbleShape.plainText,
    '柔雾' ||
    '柔光' ||
    '梦幻' ||
    '柔雾气泡' ||
    '柔光气泡' ||
    '梦幻气泡' ||
    '回忆' ||
    '回忆气泡' ||
    '温柔' ||
    '深情' ||
    '梦境' ||
    '抒情' ||
    'softGlow' ||
    'soft' ||
    'dream' ||
    'memory' =>
      BubbleShape.softGlow,
    '颤抖' ||
    '波浪' ||
    '颤抖气泡' ||
    '波浪气泡' ||
    '害怕' ||
    '恐惧' ||
    '哭腔' ||
    '哽咽' ||
    '发抖' ||
    '结巴' ||
    '心虚' ||
    '慌张' ||
    'wavy' ||
    'shiver' ||
    'tremble' ||
    'fear' =>
      BubbleShape.wavy,
    '闪光' ||
    '海胆' ||
    '闪光气泡' ||
    '海胆气泡' ||
    '放射' ||
    '放射气泡' ||
    '顿悟' ||
    '冲击' ||
    '惊愕' ||
    '炸裂' ||
    'flash' ||
    'uniflash' ||
    'shock' =>
      BubbleShape.flash,
    '暗黑' ||
    '暗黑气泡' ||
    '黑底' ||
    '黑底气泡' ||
    '阴沉' ||
    '压迫' ||
    '阴沉气泡' ||
    '压迫气泡' ||
    '黑化' ||
    '杀气' ||
    '威胁' ||
    '冷笑' ||
    '诡异' ||
    '绝望' ||
    '低气压' ||
    '冷汗' ||
    'gloom' ||
    'dark' ||
    'menace' ||
    'dread' =>
      BubbleShape.gloom,
    '电波' ||
    '电话' ||
    '闪电' ||
    '电波气泡' ||
    '通讯' ||
    '通讯气泡' ||
    '广播' ||
    '对讲机' ||
    '系统' ||
    '系统音' ||
    '机械音' ||
    '机器人' ||
    '电子音' ||
    '电视' ||
    'electric' ||
    'radio' ||
    'phone' ||
    'comms' ||
    'system' =>
      BubbleShape.electric,
    '自定义' || '自定义气泡' || 'custom' => BubbleShape.custom,
    final value => _warnValue<BubbleShape>(
        warnings,
        line,
        '气泡',
        value,
        BubbleShape.ellipse,
      ),
  };
  final TailDirection? tail = switch (values['尾巴']?.trim()) {
    null => null,
    '左上' => TailDirection.upLeft,
    '右上' => TailDirection.upRight,
    '左下' => TailDirection.downLeft,
    '右下' => TailDirection.downRight,
    '上' => TailDirection.upRight,
    '下' => TailDirection.downRight,
    '左' => TailDirection.downLeft,
    '右' => TailDirection.downRight,
    final value => _warnValue<TailDirection>(
        warnings,
        line,
        '尾巴',
        value,
        TailDirection.downRight,
      ),
  };
  final TailStyle? tailStyle = switch (values['尾巴样式']?.trim()) {
    null || '' => null,
    '默认' || '自动' || '跟随气泡' || 'auto' => TailStyle.auto,
    '无' || '无尾' || '无尾巴' || '隐藏' || '关闭' || 'none' => TailStyle.none,
    '弯尾' || '经典' || '经典弯尾' || '常规' || '弧形' || 'curved' => TailStyle.curved,
    '尖尾' || '直尾' || '尖锐' || '尖锐直尾' || '三角' || 'sharp' => TailStyle.sharp,
    '波浪' || '波浪尾' || '颤抖' || '颤抖尾' || '颤抖波浪尾' || 'wavy' => TailStyle.wavy,
    '闪电' || '闪电尾' || '电波' || '电波尾' || '折线' || 'electric' => TailStyle.electric,
    '圆珠' || '圆珠尾' || '云珠' || '云泡' || '思考' || '心理' || '思考尾' || 'thought' =>
      TailStyle.thought,
    '自定义' || '自定义尾' || '自定义尾巴' || 'custom' => TailStyle.custom,
    final value => _warnValue<TailStyle>(
        warnings,
        line,
        '尾巴样式',
        value,
        TailStyle.auto,
      ),
  };
  final rawCustomTailId =
      (values['自定义尾巴ID'] ?? values['自定义尾巴'])?.trim();
  final customTailStyleId =
      rawCustomTailId != null && rawCustomTailId.isNotEmpty
          ? rawCustomTailId
          : null;
  final resolvedTailStyle =
      tailStyle ?? (customTailStyleId != null ? TailStyle.custom : null);
  final tailLength = _parseTailLength(values['尾巴长度'], line, warnings);
  final tailTipOffset = _parseSignedPair(
    values['尾尖偏移'],
    '尾尖偏移',
    line,
    warnings,
    -TextStyleLimits.maxTailTipOffset,
    TextStyleLimits.maxTailTipOffset,
  );
  final tailBaseAngleDeg = _parseNumber(
    values['尾根角度'],
    '尾根角度',
    line,
    warnings,
    -360,
    360,
  );
  final tailBaseAngle =
      tailBaseAngleDeg != null ? tailBaseAngleDeg * math.pi / 180.0 : null;
  final tailBend = _parseNumber(
    values['尾巴弯度'],
    '尾巴弯度',
    line,
    warnings,
    TextStyleLimits.minTailBend,
    TextStyleLimits.maxTailBend,
  );
  final tailWidth = _parseNumber(
    values['尾巴宽度'],
    '尾巴宽度',
    line,
    warnings,
    TextStyleLimits.minTailWidth,
    TextStyleLimits.maxTailWidth,
  );
  final rawCustomStyleId =
      (values['自定义气泡ID'] ?? values['自定义气泡'])?.trim();
  final customBubbleStyleId =
      rawCustomStyleId != null && rawCustomStyleId.isNotEmpty
          ? rawCustomStyleId
          : null;
  final resolvedShape =
      shape ?? (customBubbleStyleId != null ? BubbleShape.custom : null);
  final font = switch (values['字体']?.trim()) {
    null || '' => null,
    final value => normalizeBubbleFontFamily(value),
  };
  final sizeMode = switch (values['字号模式']?.trim()) {
    // Absent directives stay absent for partial updates of existing objects.
    // LayoutEngine supplies the global 200/auto defaults to genuinely new ones.
    null || '' => null,
    '固定' || '手动挡' || '手动' || 'fixed' => TextSizeMode.fixed,
    '自动适配' || '自动挡' || '自动' || '适配' || 'fit' => TextSizeMode.fit,
    final value =>
      _warnValue<TextSizeMode>(warnings, line, '字号模式', value, TextSizeMode.fit),
  };
  final textAlign = switch (values['对齐']?.trim()) {
    null || '' => null,
    '居中' || 'center' => ui.TextAlign.center,
    '左对齐' || '左' || 'left' => ui.TextAlign.left,
    '右对齐' || '右' || 'right' => ui.TextAlign.right,
    final value => _warnValue<ui.TextAlign>(
        warnings, line, '对齐', value, ui.TextAlign.center),
  };
  if (values.containsKey('尾巴位置')) {
    warnings.add('第 $line 行：@尾巴位置 已停用；尾部固定在气泡边缘，只需设置四向 @尾巴。');
  }
  final fillOpacityPercent = _parseNumber(
    values['白底透明度'],
    '白底透明度',
    line,
    warnings,
    0,
    100,
  );
  return CaptionLayoutSpec(
    x: rect?.$1,
    y: rect?.$2,
    width: rect?.$3,
    height: rect?.$4,
    xPercent: coordinate?.$1,
    yPercent: coordinate?.$2,
    widthPercent: size?.$1,
    heightPercent: size?.$2,
    positionPreset: validPresets.contains(preset) ? preset : null,
    shape: resolvedShape,
    tailDirection: tail,
    tailStyle: resolvedTailStyle,
    customTailStyleId: customTailStyleId,
    tailLength: tailLength,
    tailTipOffsetX: tailTipOffset?.$1,
    tailTipOffsetY: tailTipOffset?.$2,
    tailBaseAngle: tailBaseAngle,
    tailBend: tailBend,
    tailWidth: tailWidth,
    customBubbleStyleId: customBubbleStyleId,
    tailPosition: null,
    fontFamily: font,
    fontDisplayName: _nonEmptyTrimmed(values['字体']),
    fontAssetId: _nonEmptyTrimmed(values['字体素材ID']),
    styleId: _nonEmptyTrimmed(values['样式ID']),
    fontColorValue: _parseColor(values['颜色'], line, warnings),
    fontSize: _parseNumber(values['字号'], '字号', line, warnings,
        TextStyleLimits.minFontSize, TextStyleLimits.maxFontSize),
    textSizeMode: sizeMode,
    textStrokeWidth: _parseNumber(values['文字描边'], '文字描边', line, warnings,
        TextStyleLimits.minStrokeWidth, TextStyleLimits.maxStrokeWidth),
    textStrokeColorValue:
        _parseColor(values['文字描边颜色'], line, warnings, '文字描边颜色'),
    letterSpacing: _parseNumber(values['字距'], '字距', line, warnings,
        TextStyleLimits.minLetterSpacing, TextStyleLimits.maxLetterSpacing),
    textAlign: textAlign,
    lineHeight: _parseNumber(values['行距'], '行距', line, warnings,
        TextStyleLimits.minLineHeight, TextStyleLimits.maxLineHeight),
    strokeWidth: _parseNumber(values['描边'], '描边', line, warnings,
        TextStyleLimits.minStrokeWidth, TextStyleLimits.maxStrokeWidth),
    fillOpacity: fillOpacityPercent == null ? null : fillOpacityPercent / 100,
  );
}

(int, int)? _parsePixelSize(String raw) {
  final match = RegExp(r'^(\d+)\s*[xX×]\s*(\d+)$').firstMatch(raw.trim());
  if (match == null) return null;
  final width = int.tryParse(match.group(1)!);
  final height = int.tryParse(match.group(2)!);
  if (width == null || height == null || width <= 0 || height <= 0) return null;
  return (width, height);
}

(double, double, double, double)? _parsePixelRect(
  String? raw,
  int line,
  List<String> errors,
) {
  if (raw == null) return null;
  if (raw.trim().isEmpty) {
    errors.add('第 $line 行：@矩形 不能为空，必须是 x,y,宽,高 四个像素数值。');
    return null;
  }
  final parts = raw.split(RegExp(r'[,，]'));
  if (parts.length != 4) {
    errors.add('第 $line 行：@矩形 必须是 x,y,宽,高 四个像素数值。');
    return null;
  }
  final values = parts.map((part) => double.tryParse(part.trim())).toList();
  if (values.any((value) => value == null || !value.isFinite) ||
      values[0]! < 0 ||
      values[1]! < 0 ||
      values[2]! <= 0 ||
      values[3]! <= 0) {
    errors.add('第 $line 行：@矩形 坐标不能为负，宽高必须大于 0。');
    return null;
  }
  return (values[0]!, values[1]!, values[2]!, values[3]!);
}

(double, double)? _parsePercentPair(
  String? raw,
  String name,
  int line,
  List<String> warnings, {
  bool requirePositive = false,
}) {
  if (raw == null || raw.trim().isEmpty) return null;
  final parts = raw.split(RegExp(r'[,，]'));
  if (parts.length != 2) {
    warnings.add('第 $line 行：@$name 必须包含两个百分比，例如 68%,12%。');
    return null;
  }
  final first = double.tryParse(parts[0].replaceAll('%', '').trim());
  final second = double.tryParse(parts[1].replaceAll('%', '').trim());
  if (first == null ||
      second == null ||
      !first.isFinite ||
      !second.isFinite ||
      first < 0 ||
      first > 100 ||
      second < 0 ||
      second > 100 ||
      (requirePositive && (first == 0 || second == 0))) {
    warnings.add('第 $line 行：@$name 的数值必须在 0% 到 100% 之间。');
    return null;
  }
  return (first, second);
}

(double, double)? _parseSignedPair(
  String? raw,
  String name,
  int line,
  List<String> warnings,
  double min,
  double max,
) {
  if (raw == null || raw.trim().isEmpty) return null;
  final parts = raw.split(RegExp(r'[,，]'));
  if (parts.length != 2) {
    warnings.add('第 $line 行：@$name 必须包含两个数值，例如 0.45,0.85。');
    return null;
  }
  final first = double.tryParse(parts[0].trim());
  final second = double.tryParse(parts[1].trim());
  if (first == null ||
      second == null ||
      !first.isFinite ||
      !second.isFinite ||
      first < min ||
      first > max ||
      second < min ||
      second > max) {
    warnings.add('第 $line 行：@$name 的数值必须在 $min 到 $max 之间。');
    return null;
  }
  return (first, second);
}

double? _parseTailLength(
  String? raw,
  int line,
  List<String> warnings,
) {
  if (raw == null || raw.trim().isEmpty) return null;
  final trimmed = raw.trim();
  final isPercent = trimmed.endsWith('%');
  final cleaned = trimmed.replaceAll(RegExp(r'[%xX倍\s]'), '');
  var value = double.tryParse(cleaned);
  if (value != null && isPercent) value /= 100.0;
  if (value == null ||
      !value.isFinite ||
      value < TextStyleLimits.minTailLength ||
      value > TextStyleLimits.maxTailLength) {
    warnings.add(
      '第 $line 行：@尾巴长度 必须在 ${TextStyleLimits.minTailLength} 到 ${TextStyleLimits.maxTailLength} 之间（或 35%–280%）。',
    );
    return null;
  }
  return value;
}

String? _nonEmptyTrimmed(String? raw) {
  final trimmed = raw?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

final RegExp _strictNumberPattern = RegExp(
  r'^([+-]?(?:\d+(?:\.\d*)?|\.\d+))\s*(?:px|%|°|度|x|×|倍)?$',
  caseSensitive: false,
);

double? _parseNumber(
  String? raw,
  String name,
  int line,
  List<String> warnings,
  double min,
  double max,
) {
  if (raw == null || raw.trim().isEmpty) return null;
  final normalized = raw
      .trim()
      .replaceAll('\uFF0D', '-') // fullwidth minus －
      .replaceAll('\u2212', '-') // Unicode minus −
      .replaceAll('\u2013', '-') // en-dash –
      .replaceAll('\uFF0B', '+'); // fullwidth plus ＋
  final match = _strictNumberPattern.firstMatch(normalized);
  final value = match == null ? null : double.tryParse(match.group(1)!);
  if (value == null || !value.isFinite || value < min || value > max) {
    warnings.add('第 $line 行：@$name 必须在 $min 到 $max 之间。');
    return null;
  }
  return value;
}

int? _parseColor(String? raw, int line, List<String> warnings,
    [String name = '颜色']) {
  if (raw == null || raw.trim().isEmpty) return null;
  final hex = raw.trim().replaceFirst('#', '');
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(hex)) {
    warnings.add('第 $line 行：@$name 必须是六位十六进制颜色，例如 #141518。');
    return null;
  }
  return int.parse('ff$hex', radix: 16);
}

T _warnValue<T>(
  List<String> warnings,
  int line,
  String name,
  String value,
  T fallback,
) {
  warnings.add('第 $line 行：@$name 的值“$value”无效，已使用默认值。');
  return fallback;
}

List<String> naturalSort(List<String> values) {
  return [...values]..sort(compareNaturalNames);
}

final RegExp _naturalNameTokenPattern = RegExp(r'(\d+|\D+)');

int compareNaturalNames(String a, String b) {
  final aa = _naturalNameTokenPattern
      .allMatches(a.toLowerCase())
      .map((m) => m.group(0)!)
      .toList();
  final bb = _naturalNameTokenPattern
      .allMatches(b.toLowerCase())
      .map((m) => m.group(0)!)
      .toList();
  for (var i = 0; i < aa.length && i < bb.length; i++) {
    final an = int.tryParse(aa[i]);
    final bn = int.tryParse(bb[i]);
    final result =
        an != null && bn != null ? an.compareTo(bn) : aa[i].compareTo(bb[i]);
    if (result != 0) return result;
  }
  return aa.length.compareTo(bb.length);
}
