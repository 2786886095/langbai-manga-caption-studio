import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_localization.dart';
import 'app_settings.dart';
import 'app_theme.dart';
import 'export_naming.dart';
import 'file_gateway.dart';
import 'models.dart';
import 'text_context_menu.dart';

class BatchExportSelection {
  const BatchExportSelection({
    required this.selectedIndexes,
    required this.fileNamesByIndex,
    required this.useBrowserDownloads,
    required this.updatedNamingSettings,
  });

  final List<int> selectedIndexes;
  final Map<int, String> fileNamesByIndex;
  final bool useBrowserDownloads;
  final ExportNamingSettings updatedNamingSettings;
}

/// Interactive batch export dialog with reusable filename naming presets,
/// placeholder insertion chips, find/replace (including regex), start sequence
/// control, reverse numbering, live per-item preview, collision detection, and
/// double-click single-item override.
Future<BatchExportSelection?> showBatchExportDialog({
  required BuildContext context,
  required List<ImagePage> pages,
  required int currentPageIndex,
  required String projectName,
  required AppSettings settings,
  required Future<void> Function(ExportNamingSettings updated)
      onPersistNamingSettings,
  Future<void> Function(String? activePresetId, ExportNamingRule activeRule)?
      onPersistActiveRule,
}) async {
  return showDialog<BatchExportSelection>(
    context: context,
    builder: (dialogContext) => _BatchExportDialog(
      pages: pages,
      currentPageIndex: currentPageIndex,
      projectName: projectName,
      initialSettings: settings,
      onPersistNamingSettings: onPersistNamingSettings,
      onPersistActiveRule: onPersistActiveRule,
    ),
  );
}

class _BatchExportDialog extends StatefulWidget {
  const _BatchExportDialog({
    required this.pages,
    required this.currentPageIndex,
    required this.projectName,
    required this.initialSettings,
    required this.onPersistNamingSettings,
    this.onPersistActiveRule,
  });

  final List<ImagePage> pages;
  final int currentPageIndex;
  final String projectName;
  final AppSettings initialSettings;
  final Future<void> Function(ExportNamingSettings updated)
      onPersistNamingSettings;
  final Future<void> Function(
    String? activePresetId,
    ExportNamingRule activeRule,
  )? onPersistActiveRule;

  @override
  State<_BatchExportDialog> createState() => _BatchExportDialogState();
}

class _BatchExportDialogState extends State<_BatchExportDialog> {
  late final Set<int> _selected = <int>{
    for (var i = 0; i < widget.pages.length; i++) i,
  };
  late ExportNamingSettings _namingSettings =
      widget.initialSettings.exportNaming;
  late ExportNamingRule _rule = _namingSettings.effectiveRule(
    fallbackNumbered: widget.initialSettings.numberedExportNames,
  );
  late String _selectedPresetId = _namingSettings.effectivePresetId(
    fallbackNumbered: widget.initialSettings.numberedExportNames,
  );
  final Map<int, String> _manualOverrides = <int, String>{};
  late final TextEditingController _templateController =
      TextEditingController(text: _rule.template);
  late final TextEditingController _findController =
      TextEditingController(text: _rule.findText);
  late final TextEditingController _replaceController =
      TextEditingController(text: _rule.replaceText);
  late final TextEditingController _startController =
      TextEditingController(text: _rule.startNumber.toString());
  bool _showFindReplace = false;
  bool _submitting = false;
  bool _persistingPreset = false;
  bool get _busy => _submitting || _persistingPreset;
  String? _statusMessage;
  bool _statusIsError = false;
  String? _startNumberError;

  @override
  void initState() {
    super.initState();
    _showFindReplace =
        _rule.findText.isNotEmpty || _rule.replaceText.isNotEmpty;
  }

  @override
  void dispose() {
    _templateController.dispose();
    _findController.dispose();
    _replaceController.dispose();
    _startController.dispose();
    super.dispose();
  }

  List<ExportNamingPreset> get _allPresets => _namingSettings.allPresets;

  ExportNamingPreset? get _currentPreset {
    for (final p in _allPresets) {
      if (p.id == _selectedPresetId) return p;
    }
    return null;
  }

  void _syncRuleFromInputs({bool clearPresetIfDiverged = true}) {
    final startText = _startController.text.trim();
    final parsedStart = int.tryParse(startText);
    String? startErr;
    var nextStart = _rule.startNumber;
    if (startText.isEmpty) {
      startErr = tr('请输入起始序号');
    } else if (parsedStart == null ||
        parsedStart < 0 ||
        parsedStart > maxExportStartNumber) {
      startErr = trArgs('需为 0–{max} 的整数', {'max': maxExportStartNumber});
    } else {
      nextStart = parsedStart;
    }
    final nextRule = _rule.copyWith(
      template: _templateController.text,
      findText: _findController.text,
      replaceText: _replaceController.text,
      startNumber: nextStart,
    );
    var nextPresetId = _selectedPresetId;
    if (clearPresetIfDiverged) {
      final matched = _allPresets.where((p) => p.rule == nextRule).firstOrNull;
      nextPresetId = matched?.id ?? '';
    }
    setState(() {
      _startNumberError = startErr;
      _rule = nextRule;
      _selectedPresetId = nextPresetId;
    });
  }

  void _applyPreset(ExportNamingPreset preset) {
    _templateController.text = preset.rule.template;
    _findController.text = preset.rule.findText;
    _replaceController.text = preset.rule.replaceText;
    _startController.text = preset.rule.startNumber.toString();
    setState(() {
      _startNumberError = null;
      _rule = preset.rule;
      _selectedPresetId = preset.id;
      if (preset.rule.findText.isNotEmpty ||
          preset.rule.replaceText.isNotEmpty) {
        _showFindReplace = true;
      }
      _statusIsError = false;
      _statusMessage = _manualOverrides.isEmpty
          ? trArgs('已载入方案「{name}」', {'name': preset.name})
          : trArgs(
              '已载入方案「{name}」（保留了 {count} 项手改名，可点右侧清空）',
              {'name': preset.name, 'count': _manualOverrides.length},
            );
    });
  }

  void _insertToken(String token) {
    final value = _templateController.value;
    final text = value.text;
    final sel = value.selection;
    final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final end = sel.isValid ? sel.end.clamp(0, text.length) : text.length;
    final nextText = text.replaceRange(start, end, token);
    _templateController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + token.length),
    );
    _syncRuleFromInputs();
  }

  Future<void> _persistCurrentChoice() async {
    final activeId = _selectedPresetId.isEmpty ? null : _selectedPresetId;
    final nextSettings = _namingSettings.copyWith(
      activePresetId: activeId,
      clearActivePresetId: activeId == null,
      activeRule: _rule,
    );
    _namingSettings = nextSettings;
    try {
      if (widget.onPersistActiveRule != null) {
        // R26: Only update activePresetId/activeRule onto latest persisted
        // presets so an in-flight preset save/delete can never be clobbered.
        await widget.onPersistActiveRule!(activeId, _rule);
      } else {
        await widget.onPersistNamingSettings(nextSettings);
      }
    } catch (_) {
      // Best-effort persistence; export still succeeds with active rule.
    }
  }

  Future<void> _saveCurrentAsPreset() async {
    if (_busy) return;
    final existingCustom = _currentPreset != null && !_currentPreset!.builtIn
        ? _currentPreset!
        : null;
    final nameController =
        TextEditingController(text: existingCustom?.name ?? '');
    final route = DialogRoute<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: LText('保存为导出命名预设'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '当前格式：${_rule.template.trim().isEmpty ? '(空)' : _rule.template.trim()}',
                style: const TextStyle(fontSize: 12, color: AppColors.muted),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: nameController,
                autofocus: true,
                maxLength: 32,
                contextMenuBuilder: buildAppTextContextMenu,
                decoration: InputDecoration(
                  labelText: tr('预设名称'),
                  hintText: tr('例如：1-n、B站连载编号、第01话'),
                  helperText: tr('输入同名预设会直接覆盖更新'),
                ),
                onSubmitted: (v) {
                  if (v.trim().isNotEmpty) Navigator.pop(c, v.trim());
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: LText('取消'),
          ),
          FilledButton(
            onPressed: () {
              final trimmed = nameController.text.trim();
              if (trimmed.isNotEmpty) Navigator.pop(c, trimmed);
            },
            child: LText('保存预设'),
          ),
        ],
      ),
    );
    unawaited(route.completed.whenComplete(nameController.dispose));
    final chosenName = await Navigator.of(context, rootNavigator: true).push(route);
    if (chosenName == null || chosenName.isEmpty || !mounted) return;

    final builtInConflict = _namingSettings.allPresets
        .where((p) => p.builtIn)
        .any((p) => p.name.toLowerCase() == chosenName.toLowerCase());
    if (builtInConflict) {
      setState(() {
        _statusIsError = true;
        _statusMessage = trArgs(
          '预设名称「{name}」与内置预设重名，请换一个名称',
          {'name': chosenName},
        );
      });
      return;
    }

    final existingList = List<ExportNamingPreset>.of(_namingSettings.presets);
    final matchIndex = existingList.indexWhere(
      (p) => p.name.toLowerCase() == chosenName.toLowerCase(),
    );
    final savedPreset = ExportNamingPreset(
      id: matchIndex >= 0
          ? existingList[matchIndex].id
          : 'user-${DateTime.now().microsecondsSinceEpoch}',
      name: chosenName,
      rule: _rule,
      builtIn: false,
    );
    if (matchIndex >= 0) {
      existingList[matchIndex] = savedPreset;
    } else {
      existingList.add(savedPreset);
    }
    final updatedSettings = _namingSettings.copyWith(
      presets: List<ExportNamingPreset>.unmodifiable(existingList),
      activePresetId: savedPreset.id,
      activeRule: _rule,
    );
    setState(() => _persistingPreset = true);
    try {
      await widget.onPersistNamingSettings(updatedSettings);
      if (!mounted) return;
      setState(() {
        _namingSettings = updatedSettings;
        _selectedPresetId = savedPreset.id;
        _statusIsError = false;
        _statusMessage = trArgs('已保存本机预设「{name}」', {'name': savedPreset.name});
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _statusIsError = true;
        _statusMessage = trArgs('保存预设失败：{error}', {'error': error});
      });
    } finally {
      if (mounted) setState(() => _persistingPreset = false);
    }
  }

  Future<void> _deleteCurrentPreset() async {
    if (_busy) return;
    final preset = _currentPreset;
    if (preset == null || preset.builtIn) return;
    final nextPresets = _namingSettings.presets
        .where((p) => p.id != preset.id)
        .toList(growable: false);
    final updatedSettings = _namingSettings.copyWith(
      presets: List<ExportNamingPreset>.unmodifiable(nextPresets),
      clearActivePresetId: true,
      activeRule: _rule,
    );
    setState(() => _persistingPreset = true);
    try {
      await widget.onPersistNamingSettings(updatedSettings);
      if (!mounted) return;
      setState(() {
        _namingSettings = updatedSettings;
        _selectedPresetId = '';
        _statusIsError = false;
        _statusMessage = trArgs('已删除预设「{name}」', {'name': preset.name});
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _statusIsError = true;
        _statusMessage = trArgs('删除预设失败：{error}', {'error': error});
      });
    } finally {
      if (mounted) setState(() => _persistingPreset = false);
    }
  }

  Future<void> _editSingleFileName(ExportNamePreviewItem item) async {
    final initialText = item.outputName.isNotEmpty
        ? item.outputName
        : (_manualOverrides[item.pageIndex] ?? item.originalName);
    final controller = TextEditingController(text: initialText);
    final route = DialogRoute<String?>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          trArgs('修改第 {index} 张导出文件名', {'index': item.pageIndex + 1}),
        ),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                trArgs('原名称：{name}', {'name': item.originalName}),
                style: const TextStyle(fontSize: 12, color: AppColors.muted),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: controller,
                autofocus: true,
                contextMenuBuilder: buildAppTextContextMenu,
                decoration: InputDecoration(
                  labelText: tr('新名称（自动保持 .png 后缀）'),
                  helperText: tr('留空并确定可恢复跟随左侧命名规则'),
                ),
                onSubmitted: (v) => Navigator.pop(c, v.trim()),
              ),
            ],
          ),
        ),
        actions: [
          if (_manualOverrides.containsKey(item.pageIndex))
            TextButton(
              onPressed: () => Navigator.pop(c, ''),
              child: LText('恢复规则生成'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, controller.text.trim()),
            child: LText('应用'),
          ),
        ],
      ),
    );
    unawaited(route.completed.whenComplete(controller.dispose));
    final result = await Navigator.of(context, rootNavigator: true).push(route);
    if (result == null || !mounted) return;
    // Do not freeze an untouched item as a manual override when user clicks Apply without edits.
    if (!_manualOverrides.containsKey(item.pageIndex) &&
        result == initialText.trim()) {
      return;
    }
    setState(() {
      if (result.isEmpty) {
        _manualOverrides.remove(item.pageIndex);
      } else {
        _manualOverrides[item.pageIndex] = result;
      }
    });
  }

  Widget _buildRulesPanel(ExportNamePlan plan) {
    final preset = _currentPreset;
    final canDelete = !_busy && preset != null && !preset.builtIn;
    final canSavePreset = !_busy &&
        _rule.template.trim().isNotEmpty &&
        plan.ruleError == null &&
        _startNumberError == null;
    return Material(
      color: AppColors.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.drive_file_rename_outline,
                    size: 18, color: AppColors.pink),
                const SizedBox(width: 6),
                Expanded(
                  child: LText(
                    '命名规则与预设',
                    style: const TextStyle(
                        fontSize: 14.5, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            LText(
              '规则会立即生成右侧预览；预设保存在本机，下次导出可直接复用。',
              style: const TextStyle(fontSize: 11.5, color: AppColors.muted),
            ),
            const SizedBox(height: 12),
            // Preset picker + Save / Delete
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    key: ValueKey('export-preset-dropdown-$_selectedPresetId'),
                    initialValue: _selectedPresetId.isEmpty
                        ? null
                        : _selectedPresetId,
                    isExpanded: true,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: tr('命名预设'),
                      hintText: tr('自定义规则（未保存）'),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 10),
                    ),
                    items: [
                      for (final p in _allPresets)
                        DropdownMenuItem<String>(
                          value: p.id,
                          child: Text(
                            p.builtIn ? p.name : '★ ${p.name}',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                    ],
                    onChanged: (id) {
                      if (id == null) return;
                      final chosen =
                          _allPresets.where((p) => p.id == id).firstOrNull;
                      if (chosen != null) _applyPreset(chosen);
                    },
                  ),
                ),
                const SizedBox(width: 6),
                OutlinedButton(
                  onPressed: canSavePreset ? _saveCurrentAsPreset : null,
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 40),
                  ),
                  child: LText('保存'),
                ),
                if (canDelete) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: tr('删除当前自定义预设'),
                    onPressed: _deleteCurrentPreset,
                    icon: const Icon(Icons.delete_outline,
                        size: 18, color: AppColors.warning),
                  ),
                ],
              ],
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 5),
              Text(
                _statusMessage!,
                style: TextStyle(
                  fontSize: 11,
                  color: _statusIsError ? AppColors.warning : AppColors.pink,
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('export-naming-template-field'),
              controller: _templateController,
              contextMenuBuilder: buildAppTextContextMenu,
              decoration: InputDecoration(
                isDense: true,
                labelText: tr('命名格式'),
                hintText: tr('例如：{1}{S}、P{01}{S}、{P}_{zN}{S}'),
              ),
              style: const TextStyle(
                fontFamily: 'monospace',
                fontFamilyFallback: appUiFontFamilyFallback,
                fontSize: 13.5,
              ),
              onChanged: (_) => _syncRuleFromInputs(),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final token in exportNamingTokens)
                  Tooltip(
                    message: token.description,
                    child: ActionChip(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      label: Text(
                        token.label,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontFamilyFallback: appUiFontFamilyFallback,
                          fontSize: 12,
                          fontWeight: FontWeight.w400,
                          fontVariations: <FontVariation>[
                            FontVariation('wght', 660),
                          ],
                        ),
                      ),
                      onPressed: () => _insertToken(token.token),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                SizedBox(
                  width: 112,
                  child: TextField(
                    key: const ValueKey('export-naming-start-field'),
                    controller: _startController,
                    contextMenuBuilder: buildAppTextContextMenu,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6),
                    ],
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: tr('起始序号'),
                      errorText: _startNumberError,
                    ),
                    onChanged: (_) => _syncRuleFromInputs(),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: LText('倒序编号', style: const TextStyle(fontSize: 12.5)),
                    value: _rule.reverseOrder,
                    onChanged: (v) {
                      setState(() {
                        _rule = _rule.copyWith(reverseOrder: v == true);
                        final matched = _allPresets
                            .where((p) => p.rule == _rule)
                            .firstOrNull;
                        _selectedPresetId = matched?.id ?? '';
                      });
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _showFindReplace = !_showFindReplace),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                child: Row(
                  children: [
                    Icon(
                      _showFindReplace
                          ? Icons.expand_less
                          : Icons.expand_more,
                      size: 18,
                      color: AppColors.muted,
                    ),
                    const SizedBox(width: 4),
                    LText(
                      '查找替换原名称（可选）',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SmoothCollapse(
              expanded: _showFindReplace,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: _findController,
                      contextMenuBuilder: buildAppTextContextMenu,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: tr('查找内容（作用于 {N}）'),
                      ),
                      onChanged: (_) => _syncRuleFromInputs(),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _replaceController,
                      contextMenuBuilder: buildAppTextContextMenu,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: tr('替换为'),
                      ),
                      onChanged: (_) => _syncRuleFromInputs(),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: LText(
                        '使用正则表达式查找替换',
                        style: const TextStyle(fontSize: 12),
                      ),
                      value: _rule.useRegex,
                      onChanged: (v) {
                        setState(() {
                          _rule = _rule.copyWith(useRegex: v == true);
                          final matched = _allPresets
                              .where((p) => p.rule == _rule)
                              .firstOrNull;
                          _selectedPresetId = matched?.id ?? '';
                        });
                      },
                    ),
                  ],
                ),
              ),
            ),
            if (plan.ruleError != null) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.warning.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                      color: AppColors.warning.withValues(alpha: 0.4)),
                ),
                child: Text(
                  plan.ruleError!,
                  style:
                      const TextStyle(fontSize: 11.5, color: AppColors.warning),
                ),
              ),
            ],
          ],
        ),
      ),
      ),
    );
  }

  String _blockingIssueBannerText(ExportNamePlan plan) {
    final parts = <String>[];
    if (plan.conflictCount > 0) {
      parts.add(trArgs('{count} 项重名冲突', {'count': plan.conflictCount}));
    }
    if (plan.invalidCount > 0) {
      parts.add(trArgs('{count} 项非法文件名', {'count': plan.invalidCount}));
    }
    if (parts.isEmpty) {
      return plan.ruleError ?? tr('存在命名错误，请先修正');
    }
    return trArgs(
      '存在 {issues}，请调整左侧命名格式（如加入 {1} 或 {zN}）或双击单项重命名。',
      {'issues': parts.join('、')},
    );
  }

  Widget _buildPreviewPanel(ExportNamePlan plan, {required bool compact}) {
    return Material(
      color: AppColors.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    LText(
                      '导出预览',
                      style: const TextStyle(
                          fontSize: 14.5, fontWeight: FontWeight.w800),
                    ),
                    TextButton(
                      onPressed: () => setState(() {
                        _selected
                          ..clear()
                          ..addAll(List.generate(widget.pages.length, (i) => i));
                      }),
                      child: LText('全选'),
                    ),
                    TextButton(
                      onPressed: () => setState(_selected.clear),
                      child: LText('清空'),
                    ),
                    TextButton(
                      onPressed: widget.pages.isEmpty
                          ? null
                          : () => setState(() {
                                final clamped = widget.currentPageIndex
                                    .clamp(0, widget.pages.length - 1);
                                _selected
                                  ..clear()
                                  ..add(clamped);
                              }),
                      child: LText('仅当前图片'),
                    ),
                    if (_manualOverrides.isNotEmpty)
                      TextButton(
                        onPressed: () => setState(_manualOverrides.clear),
                        child: LText('清空手改名'),
                      ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.blush,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: LText(
                        '已选 ${_selected.length} / ${widget.pages.length}',
                        style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.pink,
                            fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                LText(
                  '双击右侧「新名称」或点击编辑按钮即可逐项微调；红色冲突项需先处理后导出。',
                  style:
                      const TextStyle(fontSize: 11.5, color: AppColors.muted),
                ),
                if (plan.conflictCount > 0 || plan.invalidCount > 0) ...[
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppColors.warning.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                          color: AppColors.warning.withValues(alpha: 0.4)),
                    ),
                    child: Text(
                      _blockingIssueBannerText(plan),
                      style: const TextStyle(
                          fontSize: 11.5, color: AppColors.warning),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              itemCount: plan.items.length,
              separatorBuilder: (_, __) =>
                  const Divider(height: 1, indent: 12, endIndent: 12),
              itemBuilder: (context, index) {
                final item = plan.items[index];
                final page = widget.pages[item.pageIndex];
                final isBad = item.selected && item.hasConflictOrError;
                final isManual = item.status == ExportNameStatus.manualOverride;
                final statusColor = isBad
                    ? AppColors.warning
                    : !item.selected
                        ? AppColors.muted
                        : isManual
                            ? AppColors.pink
                            : AppColors.success;
                final statusLabel = isBad
                    ? (item.status == ExportNameStatus.duplicateConflict
                        ? tr('重名冲突')
                        : tr('非法名称'))
                    : !item.selected
                        ? tr('未勾选')
                        : isManual
                            ? tr('已手改')
                            : tr('就绪');
                final displayOutput = item.outputName.isEmpty
                    ? tr('—（未勾选，将跳过）')
                    : item.outputName;
                final outputStyle = normalizeAppFontStyle(TextStyle(
                  fontSize: compact ? 12.5 : 13,
                  fontWeight:
                      item.outputName.isEmpty ? FontWeight.w400 : FontWeight.w700,
                  fontStyle: item.outputName.isEmpty
                      ? FontStyle.italic
                      : FontStyle.normal,
                  color: isBad
                      ? AppColors.warning
                      : item.selected
                          ? AppColors.ink
                          : AppColors.muted,
                ));
                return Container(
                  color: isBad
                      ? AppColors.warning.withValues(alpha: 0.06)
                      : null,
                  padding: EdgeInsets.symmetric(
                      horizontal: compact ? 4 : 8, vertical: 6),
                  child: Row(
                    children: [
                      Checkbox(
                        visualDensity: compact
                            ? VisualDensity.compact
                            : VisualDensity.standard,
                        value: item.selected,
                        onChanged: (checked) => setState(() {
                          if (checked == true) {
                            _selected.add(item.pageIndex);
                          } else {
                            _selected.remove(item.pageIndex);
                          }
                        }),
                      ),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(5),
                        child: SizedBox(
                          width: compact ? 32 : 38,
                          height: compact ? 32 : 38,
                          child: RawImage(
                            image: page.image,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                      SizedBox(width: compact ? 6 : 10),
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onDoubleTap: () => _editSingleFileName(item),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                vertical: 2, horizontal: 2),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (compact) ...[
                                  Text(
                                    displayOutput,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: outputStyle,
                                  ),
                                  Text(
                                    item.originalName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: AppColors.muted,
                                    ),
                                  ),
                                ] else
                                  Row(
                                    children: [
                                      Flexible(
                                        flex: 4,
                                        child: Text(
                                          item.originalName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppColors.muted,
                                          ),
                                        ),
                                      ),
                                      const Padding(
                                        padding:
                                            EdgeInsets.symmetric(horizontal: 6),
                                        child: Icon(Icons.arrow_forward,
                                            size: 13, color: AppColors.muted),
                                      ),
                                      Flexible(
                                        flex: 6,
                                        child: Text(
                                          displayOutput,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: outputStyle,
                                        ),
                                      ),
                                    ],
                                  ),
                                const SizedBox(height: 2),
                                Text(
                                  isBad && item.errorMessage != null
                                      ? item.errorMessage!
                                      : '${page.originalWidth} × ${page.originalHeight} · ${trArgs('{count} 个气泡', {'count': page.placements.length})}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: isBad
                                        ? AppColors.warning
                                        : AppColors.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          statusLabel,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: statusColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: tr('单独修改此图导出文件名'),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                            minWidth: 30, minHeight: 30),
                        onPressed: () => _editSingleFileName(item),
                        icon: const Icon(Icons.edit_outlined, size: 16),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submit({required bool browserDownload}) async {
    if (_busy) return;
    final frozenSelected = _selected.toList()..sort();
    final plan = buildExportNamePlan(
      pages: widget.pages,
      selectedIndexes: frozenSelected.toSet(),
      rule: _rule,
      projectName: widget.projectName,
      manualOverrides: Map<int, String>.of(_manualOverrides),
    );
    if (frozenSelected.isEmpty ||
        plan.hasBlockingIssues ||
        _startNumberError != null) {
      return;
    }
    final frozenFileNames = Map<int, String>.unmodifiable(
      plan.selectedFileNameMap(),
    );
    setState(() => _submitting = true);
    try {
      await _persistCurrentChoice();
      if (!mounted) return;
      Navigator.pop(
        context,
        BatchExportSelection(
          selectedIndexes: List<int>.unmodifiable(frozenSelected),
          fileNamesByIndex: frozenFileNames,
          useBrowserDownloads: browserDownload,
          updatedNamingSettings: _namingSettings,
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = buildExportNamePlan(
      pages: widget.pages,
      selectedIndexes: _selected,
      rule: _rule,
      projectName: widget.projectName,
      manualOverrides: _manualOverrides,
    );
    final media = MediaQuery.of(context);
    final screen = media.size;
    final availableHeight =
        math.max(180.0, screen.height - media.viewInsets.bottom);
    final wide = screen.width >= 820;
    final dialogWidth = wide
        ? math.min(1040.0, screen.width - 48)
        : math.min(600.0, screen.width - 24);
    final dialogHeight = math.min(
      640.0,
      math.max(140.0, availableHeight * 0.78),
    );
    final canExport = !_busy &&
        _selected.isNotEmpty &&
        !plan.hasBlockingIssues &&
        _startNumberError == null;

    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        insetPadding: wide
            ? const EdgeInsets.symmetric(horizontal: 24, vertical: 24)
            : const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
        contentPadding: wide
            ? const EdgeInsets.fromLTRB(24, 16, 24, 16)
            : const EdgeInsets.fromLTRB(12, 12, 12, 12),
        title: Row(
          children: [
            const Icon(Icons.download_outlined, color: AppColors.pink),
            const SizedBox(width: 8),
            Expanded(child: LText('选择要导出的图片与自定义命名')),
          ],
        ),
        content: AbsorbPointer(
          absorbing: _busy,
          child: SizedBox(
            width: dialogWidth,
            height: dialogHeight,
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (wide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(width: 340, child: _buildRulesPanel(plan)),
                      const SizedBox(width: 14),
                      Expanded(child: _buildPreviewPanel(plan, compact: false)),
                    ],
                  );
                }
                final availH = constraints.maxHeight;
                if (availH < 320) {
                  // Under a soft keyboard or tiny viewport, let both sections
                  // scroll smoothly instead of overflowing fixed heights.
                  return SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          height: math.max(160.0, availH * 0.65),
                          child: _buildRulesPanel(plan),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: math.max(180.0, availH * 0.75),
                          child: _buildPreviewPanel(plan, compact: true),
                        ),
                      ],
                    ),
                  );
                }
                return Column(
                  children: [
                    SizedBox(
                      height: math.min(270.0, availH * 0.46),
                      child: _buildRulesPanel(plan),
                    ),
                    const SizedBox(height: 10),
                    Expanded(child: _buildPreviewPanel(plan, compact: true)),
                  ],
                );
              },
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: LText('取消'),
          ),
          if (supportsIndividualBrowserDownloads)
            TextButton(
              onPressed: canExport ? () => _submit(browserDownload: true) : null,
              child: Text(
                trArgs('直接逐图下载 {count} 张', {'count': _selected.length}),
              ),
            ),
          FilledButton.icon(
            onPressed: canExport ? () => _submit(browserDownload: false) : null,
            icon: const Icon(Icons.folder_open_outlined),
            label: LText('选择目录并导出 ${_selected.length} 张'),
          ),
        ],
      ),
    );
  }
}
