import 'dart:convert' show utf8;

import 'package:flutter/foundation.dart';

import 'exporter.dart';
import 'models.dart';

/// Maximum safe single filename length across Windows/macOS/Linux (keeping
/// headroom below Windows 260-char MAX_PATH when joined with an export folder).
const int maxExportFileNameChars = 160;
const int maxExportFileNameUtf8Bytes = 200;
const int maxExportStartNumber = 999999;

/// User-configurable naming rule for batch-exported PNG images.
@immutable
class ExportNamingRule {
  const ExportNamingRule({
    this.template = '{0001}-captioned-{N}{S}',
    this.findText = '',
    this.replaceText = '',
    this.useRegex = false,
    this.startNumber = 1,
    this.reverseOrder = false,
  });

  final String template;
  final String findText;
  final String replaceText;
  final bool useRegex;
  final int startNumber;
  final bool reverseOrder;

  static const ExportNamingRule defaultNumbered = ExportNamingRule(
    template: '{0001}-captioned-{N}{S}',
  );

  static const ExportNamingRule defaultOriginal = ExportNamingRule(
    template: '{N}{S}',
  );

  ExportNamingRule copyWith({
    String? template,
    String? findText,
    String? replaceText,
    bool? useRegex,
    int? startNumber,
    bool? reverseOrder,
  }) =>
      ExportNamingRule(
        template: template ?? this.template,
        findText: findText ?? this.findText,
        replaceText: replaceText ?? this.replaceText,
        useRegex: useRegex ?? this.useRegex,
        startNumber: startNumber ?? this.startNumber,
        reverseOrder: reverseOrder ?? this.reverseOrder,
      );

  factory ExportNamingRule.fromJson(Map<String, dynamic> json) {
    final rawStart = json['startNumber'];
    final parsedStart = rawStart is num
        ? rawStart.toInt()
        : int.tryParse(rawStart?.toString() ?? '') ?? 1;
    final template = json['template']?.toString() ?? '';
    return ExportNamingRule(
      template: template.isEmpty ? defaultNumbered.template : template,
      findText: json['findText']?.toString() ?? '',
      replaceText: json['replaceText']?.toString() ?? '',
      useRegex: json['useRegex'] == true,
      startNumber: parsedStart.clamp(0, maxExportStartNumber),
      reverseOrder: json['reverseOrder'] == true,
    );
  }

  Map<String, Object?> toJson() => {
        'template': template,
        if (findText.isNotEmpty) 'findText': findText,
        if (replaceText.isNotEmpty) 'replaceText': replaceText,
        if (useRegex) 'useRegex': true,
        'startNumber': startNumber,
        if (reverseOrder) 'reverseOrder': true,
      };

  @override
  bool operator ==(Object other) =>
      other is ExportNamingRule &&
      other.template == template &&
      other.findText == findText &&
      other.replaceText == replaceText &&
      other.useRegex == useRegex &&
      other.startNumber == startNumber &&
      other.reverseOrder == reverseOrder;

  @override
  int get hashCode => Object.hash(
        template,
        findText,
        replaceText,
        useRegex,
        startNumber,
        reverseOrder,
      );
}

/// Named reusable preset for batch export image filenames.
@immutable
class ExportNamingPreset {
  const ExportNamingPreset({
    required this.id,
    required this.name,
    required this.rule,
    this.builtIn = false,
  });

  final String id;
  final String name;
  final ExportNamingRule rule;
  final bool builtIn;

  ExportNamingPreset copyWith({
    String? id,
    String? name,
    ExportNamingRule? rule,
    bool? builtIn,
  }) =>
      ExportNamingPreset(
        id: id ?? this.id,
        name: name ?? this.name,
        rule: rule ?? this.rule,
        builtIn: builtIn ?? this.builtIn,
      );

  factory ExportNamingPreset.fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString().trim() ?? '';
    final name = json['name']?.toString().trim() ?? '';
    final rawRule = json['rule'];
    final ruleMap = rawRule is Map<String, dynamic>
        ? rawRule
        : rawRule is Map
            ? Map<String, dynamic>.from(rawRule)
            : const <String, dynamic>{};
    return ExportNamingPreset(
      id: id.isEmpty
          ? 'user-${DateTime.now().microsecondsSinceEpoch}'
          : id,
      name: name.isEmpty ? '自定义预设' : name,
      rule: ExportNamingRule.fromJson(ruleMap),
      builtIn: false,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'rule': rule.toJson(),
      };
}

/// Built-in naming presets always available in the export dialog.
const List<ExportNamingPreset> builtInExportNamingPresets = <ExportNamingPreset>[
  ExportNamingPreset(
    id: 'builtin-numbered',
    name: '默认带序号 (0001-captioned-原名)',
    rule: ExportNamingRule(template: '{0001}-captioned-{N}{S}'),
    builtIn: true,
  ),
  ExportNamingPreset(
    id: 'builtin-1-n',
    name: '1-n 纯数字 (1.png, 2.png…)',
    rule: ExportNamingRule(template: '{1}{S}'),
    builtIn: true,
  ),
  ExportNamingPreset(
    id: 'builtin-padded',
    name: '自动补零序号 (01.png, 02.png…)',
    rule: ExportNamingRule(template: '{zN}{S}'),
    builtIn: true,
  ),
  ExportNamingPreset(
    id: 'builtin-p-padded',
    name: '漫画页号 (P01.png, P02.png…)',
    rule: ExportNamingRule(template: 'P{01}{S}'),
    builtIn: true,
  ),
  ExportNamingPreset(
    id: 'builtin-project-seq',
    name: '项目名_补零序号',
    rule: ExportNamingRule(template: '{P}_{zN}{S}'),
    builtIn: true,
  ),
  ExportNamingPreset(
    id: 'builtin-original',
    name: '仅保留原文件名',
    rule: ExportNamingRule(template: '{N}{S}'),
    builtIn: true,
  ),
];

/// Persisted user presets and last-used batch export naming rule.
@immutable
class ExportNamingSettings {
  const ExportNamingSettings({
    this.activePresetId,
    this.activeRule,
    this.presets = const <ExportNamingPreset>[],
  });

  final String? activePresetId;
  final ExportNamingRule? activeRule;
  final List<ExportNamingPreset> presets;

  bool get isCustomized =>
      activePresetId != null || activeRule != null || presets.isNotEmpty;

  List<ExportNamingPreset> get allPresets => <ExportNamingPreset>[
        ...builtInExportNamingPresets,
        ...presets,
      ];

  ExportNamingRule effectiveRule({required bool fallbackNumbered}) {
    if (activeRule != null) return activeRule!;
    if (activePresetId != null) {
      for (final preset in allPresets) {
        if (preset.id == activePresetId) return preset.rule;
      }
    }
    return fallbackNumbered
        ? ExportNamingRule.defaultNumbered
        : ExportNamingRule.defaultOriginal;
  }

  String effectivePresetId({required bool fallbackNumbered}) {
    if (activePresetId != null &&
        allPresets.any((p) => p.id == activePresetId)) {
      return activePresetId!;
    }
    final rule = effectiveRule(fallbackNumbered: fallbackNumbered);
    for (final preset in allPresets) {
      if (preset.rule == rule) return preset.id;
    }
    return '';
  }

  ExportNamingSettings copyWith({
    String? activePresetId,
    bool clearActivePresetId = false,
    ExportNamingRule? activeRule,
    bool clearActiveRule = false,
    List<ExportNamingPreset>? presets,
  }) =>
      ExportNamingSettings(
        activePresetId: clearActivePresetId
            ? null
            : (activePresetId ?? this.activePresetId),
        activeRule:
            clearActiveRule ? null : (activeRule ?? this.activeRule),
        presets: presets ?? this.presets,
      );

  factory ExportNamingSettings.fromJson(Map<String, dynamic> json) {
    final presets = <ExportNamingPreset>[];
    final seenIds = <String>{
      for (final p in builtInExportNamingPresets) p.id,
    };
    if (json['presets'] is List) {
      for (final item in json['presets'] as List) {
        if (item is Map) {
          final parsed =
              ExportNamingPreset.fromJson(Map<String, dynamic>.from(item));
          if (seenIds.add(parsed.id)) {
            presets.add(parsed);
          }
        }
      }
    }
    final rawRule = json['activeRule'];
    final activeRule = rawRule is Map
        ? ExportNamingRule.fromJson(Map<String, dynamic>.from(rawRule))
        : null;
    final rawPresetId = json['activePresetId']?.toString().trim();
    return ExportNamingSettings(
      activePresetId:
          (rawPresetId != null && rawPresetId.isNotEmpty) ? rawPresetId : null,
      activeRule: activeRule,
      presets: List<ExportNamingPreset>.unmodifiable(presets),
    );
  }

  Map<String, Object?> toJson() => {
        if (activePresetId != null && activePresetId!.isNotEmpty)
          'activePresetId': activePresetId,
        if (activeRule != null) 'activeRule': activeRule!.toJson(),
        if (presets.isNotEmpty)
          'presets': [for (final p in presets) p.toJson()],
      };
}

/// Interactive placeholder chip metadata for the batch export naming toolbar.
class ExportNamingTokenInfo {
  const ExportNamingTokenInfo({
    required this.token,
    required this.label,
    required this.description,
  });

  final String token;
  final String label;
  final String description;
}

const List<ExportNamingTokenInfo> exportNamingTokens = <ExportNamingTokenInfo>[
  ExportNamingTokenInfo(
    token: '{1}',
    label: '{1}',
    description: '自然序号（1, 2, 3…，按起始序号递增）',
  ),
  ExportNamingTokenInfo(
    token: '{01}',
    label: '{01}',
    description: '两位补零序号（01, 02…）',
  ),
  ExportNamingTokenInfo(
    token: '{001}',
    label: '{001}',
    description: '三位补零序号（001, 002…）',
  ),
  ExportNamingTokenInfo(
    token: '{zN}',
    label: '{zN}',
    description: '按导出总数自动补零序号（28张→01..28，150张→001..150）',
  ),
  ExportNamingTokenInfo(
    token: '{N}',
    label: '{N}',
    description: '原图文件名（不含后缀，支持查找替换）',
  ),
  ExportNamingTokenInfo(
    token: '{P}',
    label: '{P}',
    description: '当前项目名称',
  ),
  ExportNamingTokenInfo(
    token: '{T}',
    label: '{T}',
    description: '当天日期（YYYYMMDD）',
  ),
  ExportNamingTokenInfo(
    token: '{S}',
    label: '{S}',
    description: '文件后缀（.png，未写时自动补全）',
  ),
];

enum ExportNameStatus {
  ready,
  manualOverride,
  duplicateConflict,
  invalid,
}

@immutable
class ExportNamePreviewItem {
  const ExportNamePreviewItem({
    required this.pageIndex,
    required this.originalName,
    required this.outputName,
    required this.selected,
    required this.status,
    this.errorMessage,
  });

  final int pageIndex;
  final String originalName;
  final String outputName;
  final bool selected;
  final ExportNameStatus status;
  final String? errorMessage;

  bool get hasConflictOrError =>
      status == ExportNameStatus.duplicateConflict ||
      status == ExportNameStatus.invalid;
}

@immutable
class ExportNamePlan {
  const ExportNamePlan({
    required this.items,
    this.ruleError,
  });

  final List<ExportNamePreviewItem> items;
  final String? ruleError;

  int get conflictCount => items
      .where((i) => i.selected && i.status == ExportNameStatus.duplicateConflict)
      .length;

  int get invalidCount => items
      .where((i) => i.selected && i.status == ExportNameStatus.invalid)
      .length;

  bool get hasBlockingIssues =>
      ruleError != null || conflictCount > 0 || invalidCount > 0;

  Map<int, String> selectedFileNameMap() => {
        for (final item in items)
          if (item.selected) item.pageIndex: item.outputName,
      };
}

final RegExp _illegalFileNameChars = RegExp(r'[\x00-\x1f<>:"/\\|?*]');
final RegExp _reservedWindowsNames = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\s*\.|$)',
  caseSensitive: false,
);
final RegExp _namingTokenPattern = RegExp(
  r'\{(?:N|原名|原|P|项目|T|日期|zN|补零序号|序号|S|后缀|0*1)\}',
);
final RegExp _regexBackrefPattern = RegExp(r'\$(?:\$|&|\{(\d+)\}|(\d+))');

String _expandRegexReplacement(String replacement, Match match) {
  if (!replacement.contains(r'$')) return replacement;
  return replacement.replaceAllMapped(_regexBackrefPattern, (ref) {
    final token = ref.group(0)!;
    if (token == r'$$') return r'$';
    if (token == r'$&') return match.group(0) ?? '';
    final idxText = ref.group(1) ?? ref.group(2);
    final idx = idxText == null ? null : int.tryParse(idxText);
    if (idx != null && idx >= 0 && idx <= match.groupCount) {
      return match.group(idx) ?? '';
    }
    return token;
  });
}

String sanitizeExportSegment(String raw, {String fallback = ''}) {
  var cleaned = raw.replaceAll(_illegalFileNameChars, '_');
  // R13: Strip ALL leading/trailing Unicode whitespace (including U+3000 full-
  // width spaces) AND dots iteratively so the planned name is idempotent with
  // `.trim()` and never collapses into a duplicate during export rendering.
  while (true) {
    final next = cleaned.trim().replaceAll(RegExp(r'^\.+|\.+$'), '');
    if (next == cleaned) break;
    cleaned = next;
  }
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
    return fallback;
  }
  return cleaned;
}

/// Validates and normalizes a final exported PNG filename across platforms.
({String? fileName, String? error}) validateExportPngFileName(String raw) {
  var trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return (fileName: null, error: '文件名不能为空');
  }
  if (trimmed.toLowerCase().endsWith('.png')) {
    trimmed = trimmed.substring(0, trimmed.length - 4);
  }
  final stem = sanitizeExportSegment(trimmed);
  if (stem.isEmpty) {
    return (fileName: null, error: '文件名仅包含非法字符或为空');
  }
  if (_reservedWindowsNames.hasMatch(stem)) {
    return (fileName: null, error: '文件名为 Windows 系统保留设备名');
  }
  final candidate = '$stem.png';
  if (candidate.length > maxExportFileNameChars ||
      utf8.encode(candidate).length > maxExportFileNameUtf8Bytes) {
    return (
      fileName: null,
      error: '文件名过长（上限 $maxExportFileNameChars 字符 / $maxExportFileNameUtf8Bytes 字节），请精简模板或原名',
    );
  }
  return (fileName: candidate, error: null);
}

/// Ensures a final exported filename is safe on Windows/macOS/Linux and ends
/// with `.png`. Returns `null` if the user-provided name is empty/invalid.
String? normalizeExportPngFileName(String raw) =>
    validateExportPngFileName(raw).fileName;

/// Computes preview filenames and conflict diagnostics for all pages given the
/// current [rule], [selectedIndexes], optional per-page [manualOverrides], and
/// project metadata.
ExportNamePlan buildExportNamePlan({
  required List<ImagePage> pages,
  required Set<int> selectedIndexes,
  required ExportNamingRule rule,
  required String projectName,
  Map<int, String> manualOverrides = const <int, String>{},
  DateTime? now,
}) {
  final ts = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final dateToken = '${ts.year}${two(ts.month)}${two(ts.day)}';
  final safeProject = sanitizeExportSegment(projectName, fallback: 'project');

  RegExp? findRegex;
  String? ruleError;
  if (rule.findText.isNotEmpty && rule.useRegex) {
    try {
      findRegex = RegExp(rule.findText);
    } on FormatException catch (e) {
      ruleError = '正则表达式语法错误：${e.message}';
    }
  }

  final safeStartNumber = rule.startNumber.clamp(0, maxExportStartNumber);
  final orderedSelected = [
    for (var i = 0; i < pages.length; i++)
      if (selectedIndexes.contains(i)) i,
  ];
  final totalSelected = orderedSelected.length;
  final autoPadWidth = totalSelected <= 0
      ? 2
      : (safeStartNumber + totalSelected - 1)
          .toString()
          .length
          .clamp(2, 8);
  final selectedPositionByPage = <int, int>{};
  for (var pos = 0; pos < orderedSelected.length; pos++) {
    final pageIdx = orderedSelected[pos];
    selectedPositionByPage[pageIdx] =
        rule.reverseOrder ? (totalSelected - 1 - pos) : pos;
  }

  final rawOutputs = <int, ({String name, bool manual, String? error})>{};
  for (var i = 0; i < pages.length; i++) {
    final page = pages[i];
    final selected = selectedIndexes.contains(i);
    final override = manualOverrides[i];
    if (override != null && override.trim().isNotEmpty) {
      final checked = validateExportPngFileName(override);
      if (checked.fileName == null) {
        rawOutputs[i] = (
          name: override.trim(),
          manual: true,
          error: checked.error ?? '文件名包含非法字符或为系统保留名',
        );
      } else {
        rawOutputs[i] = (name: checked.fileName!, manual: true, error: null);
      }
      continue;
    }

    if (!selected) {
      rawOutputs[i] = (name: '', manual: false, error: null);
      continue;
    }

    final seqOffset = selectedPositionByPage[i] ?? 0;
    final seqNumber = safeStartNumber + seqOffset;
    var baseName = page.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
    if (rule.findText.isNotEmpty && ruleError == null) {
      if (findRegex != null) {
        baseName = baseName.replaceAllMapped(
          findRegex,
          (m) => _expandRegexReplacement(rule.replaceText, m),
        );
      } else {
        baseName = baseName.replaceAll(rule.findText, rule.replaceText);
      }
    }
    baseName = sanitizeExportSegment(baseName, fallback: 'page');

    final tpl = rule.template.trim();
    if (tpl.isEmpty) {
      rawOutputs[i] = (
        name: exportImageName(page, i),
        manual: false,
        error: '命名格式不能为空',
      );
      continue;
    }

    // Single-pass token replacement so source filenames containing literal
    // placeholders like "{01}" or "{T}" are never expanded a second time.
    final rendered = tpl.replaceAllMapped(_namingTokenPattern, (m) {
      final token = m.group(0)!;
      switch (token) {
        case '{N}':
        case '{原名}':
        case '{原}':
          return baseName;
        case '{P}':
        case '{项目}':
          return safeProject;
        case '{T}':
        case '{日期}':
          return dateToken;
        case '{zN}':
        case '{补零序号}':
          return seqNumber.toString().padLeft(autoPadWidth, '0');
        case '{序号}':
          return seqNumber.toString();
        case '{S}':
        case '{后缀}':
          return '.png';
        default:
          // Matches {1}, {01}, {001}, {0001}, ...
          final body = token.substring(1, token.length - 1);
          if (body.length <= 1) return seqNumber.toString();
          return seqNumber.toString().padLeft(body.length, '0');
      }
    });

    final checked = validateExportPngFileName(rendered);
    if (checked.fileName == null) {
      rawOutputs[i] = (
        name: rendered,
        manual: false,
        error: checked.error ?? '生成的文件名为空或属于系统保留名',
      );
    } else {
      rawOutputs[i] = (name: checked.fileName!, manual: false, error: null);
    }
  }

  // Detect case-insensitive filename collisions across selected pages.
  final nameCounts = <String, int>{};
  for (final idx in orderedSelected) {
    final entry = rawOutputs[idx]!;
    if (entry.error == null) {
      final key = entry.name.toLowerCase();
      nameCounts[key] = (nameCounts[key] ?? 0) + 1;
    }
  }

  final items = <ExportNamePreviewItem>[];
  for (var i = 0; i < pages.length; i++) {
    final page = pages[i];
    final selected = selectedIndexes.contains(i);
    final entry = rawOutputs[i]!;
    ExportNameStatus status;
    String? error = entry.error;
    if (error != null) {
      status = ExportNameStatus.invalid;
    } else if (selected && (nameCounts[entry.name.toLowerCase()] ?? 0) > 1) {
      status = ExportNameStatus.duplicateConflict;
      error = '与其他勾选图片重名（请加入 {1} 或 {zN}，或双击单项修改）';
    } else if (entry.manual) {
      status = ExportNameStatus.manualOverride;
    } else {
      status = ExportNameStatus.ready;
    }
    items.add(ExportNamePreviewItem(
      pageIndex: i,
      originalName: page.name,
      outputName: entry.name,
      selected: selected,
      status: status,
      errorMessage: error,
    ));
  }

  return ExportNamePlan(items: items, ruleError: ruleError);
}
