import 'dart:async';

import 'package:flutter/material.dart';

import 'ai_bubble_policy.dart';
import 'app_localization.dart';
import 'app_settings.dart';
import 'app_theme.dart';
import 'bcs_script_exporter.dart';
import 'bubble_frame_editor_dialog.dart';
import 'bubble_painter.dart';
import 'custom_bubble_library.dart';
import 'custom_bubble_manager_dialog.dart';
import 'mcp_bridge.dart';
import 'models.dart';
import 'text_context_menu.dart';

/// Lets the user choose which built-in and custom bubbles AI / MCP agents are
/// allowed to generate, and edit the "什么情况下使用" usage guide for any bubble.
Future<AppSettings?> showAiBubblePolicyDialog(
  BuildContext context,
  AppSettings currentSettings,
) async {
  await CustomBubbleLibrary.instance.ensureLoaded();
  if (!context.mounted) return null;
  return showDialog<AppSettings>(
    context: context,
    builder: (dialogContext) => _AiBubblePolicyDialog(
      initialSettings: currentSettings,
    ),
  );
}

class _AiBubblePolicyDialog extends StatefulWidget {
  const _AiBubblePolicyDialog({required this.initialSettings});

  final AppSettings initialSettings;

  @override
  State<_AiBubblePolicyDialog> createState() => _AiBubblePolicyDialogState();
}

class _AiBubblePolicyDialogState extends State<_AiBubblePolicyDialog> {
  late Set<BubbleShape> _allowedBuiltins;
  late Set<String> _allowedCustomIds;
  late bool _customFollowDefault;
  late bool _enforceStrict;
  late Map<String, String> _builtInUsageOverrides;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final policy = widget.initialSettings.aiBubblePolicy;
    _allowedBuiltins = Set<BubbleShape>.of(policy.resolvedAllowedBuiltins());
    _customFollowDefault = policy.allowedCustomBubbleIds == null;
    _allowedCustomIds = {
      for (final style in CustomBubbleLibrary.instance.styles)
        if (policy.isCustomAllowed(style)) style.id,
    };
    _enforceStrict = policy.enforceStrict;
    _builtInUsageOverrides = Map<String, String>.of(
      policy.builtInUsageOverrides,
    );
  }

  Future<void> _editBuiltInUsage(BubbleShape shape) async {
    final current = _builtInUsageOverrides[shape.name]?.trim().isNotEmpty == true
        ? _builtInUsageOverrides[shape.name]!
        : defaultBuiltInBubbleUsageGuide(shape);
    final ctrl = TextEditingController(text: current);
    final route = DialogRoute<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('编辑「${bcsShapeName(shape)}」使用场景说明'),
        content: SizedBox(
          width: 440,
          child: TextField(
            controller: ctrl,
            maxLines: 3,
            autofocus: true,
            contextMenuBuilder: buildAppTextContextMenu,
            decoration: InputDecoration(
              labelText: tr('什么情况下使用（会同步给 AI）'),
              helperText: tr('留空将恢复系统默认说明'),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: LText('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, ''),
            child: LText('恢复默认'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, ctrl.text.trim()),
            child: LText('保存说明'),
          ),
        ],
      ),
    );
    unawaited(route.completed.then((_) => ctrl.dispose()));
    final result =
        await Navigator.of(context, rootNavigator: true).push<String>(route);
    if (result == null || !mounted) return;
    setState(() {
      if (result.isEmpty || result == defaultBuiltInBubbleUsageGuide(shape)) {
        _builtInUsageOverrides.remove(shape.name);
      } else {
        _builtInUsageOverrides[shape.name] = result;
      }
    });
  }

  Future<void> _editCustomBubble(CustomBubbleStyle style) async {
    final previousAllowAi = style.allowAiUse;
    final updated = style.editorRecipe != null
        ? await showBubbleFrameEditorDialog(context, existing: style)
        : await showEditCustomBubbleImageDialog(context, style);
    if (updated != null && mounted) {
      setState(() {
        // Only sync allowlist membership when the asset's own allowAiUse flag
        // actually changed (and in follow-default mode), never when renaming.
        if (updated.allowAiUse != previousAllowAi && _customFollowDefault) {
          if (updated.allowAiUse) {
            _allowedCustomIds.add(updated.id);
          } else {
            _allowedCustomIds.remove(updated.id);
          }
        }
      });
    }
  }

  Future<void> _createNewCustomBubble() async {
    final created = await showBubbleFrameEditorDialog(context);
    if (created != null && mounted) {
      setState(() {
        if (created.allowAiUse && _customFollowDefault) {
          _allowedCustomIds.add(created.id);
        }
      });
    }
  }

  Future<void> _save() async {
    final installedStyles = CustomBubbleLibrary.instance.styles;
    final installedIds = {for (final s in installedStyles) s.id};
    final validAllowedCustomIds =
        _allowedCustomIds.intersection(installedIds);
    if (_allowedBuiltins.isEmpty && validAllowedCustomIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请至少勾选 1 种允许 AI 使用的气泡')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final allBuiltinsSelected =
          _allowedBuiltins.length == builtInAiBubbleShapes.length;
      final policy = AiBubblePolicy(
        allowedBuiltinShapeNames: allBuiltinsSelected
            ? null
            : [
                for (final s in builtInAiBubbleShapes)
                  if (_allowedBuiltins.contains(s)) s.name,
              ],
        allowedCustomBubbleIds: _customFollowDefault
            ? null
            : validAllowedCustomIds.toList(growable: false),
        enforceStrict: _enforceStrict,
        builtInUsageOverrides: Map.unmodifiable(_builtInUsageOverrides),
      );
      final latest = await loadAppSettings();
      final updatedSettings = latest.copyWith(
        aiBubblePolicy: policy,
      );
      await saveAppSettings(updatedSettings);
      McpBridgeController.instance.notifyPolicyChanged(policy);
      if (mounted) Navigator.pop(context, updatedSettings);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存 AI 气泡白名单失败：$error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    final width = (viewport.width - 48).clamp(260.0, 740.0);
    final height = (viewport.height - 170).clamp(240.0, 620.0);

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      title: Row(
        children: [
          const Icon(Icons.checklist_rtl, color: AppColors.pink),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LText(
                  'AI 生成字幕允许使用的气泡',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                LText(
                  '勾选后，导出给 AI 的指南提示词和 MCP 接口将只允许 AI 生成已选气泡，并附上每个气泡的使用场景说明',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.muted,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      content: SizedBox(
        width: width,
        height: height,
        child: ValueListenableBuilder<int>(
          valueListenable: CustomBubbleLibrary.instance.revision,
          builder: (context, _, __) {
            final customStyles = CustomBubbleLibrary.instance.styles;
            final installedIds = {for (final s in customStyles) s.id};
            final totalAllowed = _allowedBuiltins.length +
                _allowedCustomIds.intersection(installedIds).length;
            final totalCount =
                builtInAiBubbleShapes.length + customStyles.length;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ActionChip(
                      label: LText('全选 ($totalCount)'),
                      onPressed: () => setState(() {
                        _allowedBuiltins = builtInAiBubbleShapes.toSet();
                        _customFollowDefault =
                            customStyles.every((s) => s.allowAiUse);
                        _allowedCustomIds = {for (final s in customStyles) s.id};
                      }),
                    ),
                    ActionChip(
                      key: const ValueKey('ai-policy-preset-basic3'),
                      label: LText('仅常用 3 款（对话+心理+旁白）'),
                      onPressed: () => setState(() {
                        _allowedBuiltins = {
                          BubbleShape.ellipse,
                          BubbleShape.thought,
                          BubbleShape.rounded,
                        };
                        _customFollowDefault = false;
                        _allowedCustomIds.clear();
                      }),
                    ),
                    ActionChip(
                      label: LText('仅清空内置'),
                      onPressed: () => setState(() => _allowedBuiltins.clear()),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _createNewCustomBubble,
                      icon: const Icon(Icons.draw_outlined, size: 15),
                      label: LText('用气泡框编辑器新建'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '已勾选 $totalAllowed / $totalCount 款气泡',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.pink,
                  ),
                ),
                const SizedBox(height: 6),
                const Divider(height: 1),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    children: [
                      if (customStyles.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: LText(
                            '用户自定义气泡（${customStyles.length} 款）',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: AppColors.pink,
                            ),
                          ),
                        ),
                        for (final style in customStyles)
                          Card(
                            elevation: 0,
                            margin: const EdgeInsets.only(bottom: 6),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(
                                color: _allowedCustomIds.contains(style.id)
                                    ? AppColors.pink
                                    : AppColors.line,
                              ),
                            ),
                            child: CheckboxListTile(
                              key: ValueKey('ai-policy-custom-${style.id}'),
                              value: _allowedCustomIds.contains(style.id),
                              controlAffinity: ListTileControlAffinity.leading,
                              onChanged: (v) => setState(() {
                                _customFollowDefault = false;
                                if (v == true) {
                                  _allowedCustomIds.add(style.id);
                                } else {
                                  _allowedCustomIds.remove(style.id);
                                }
                              }),
                              secondary: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 48,
                                    height: 34,
                                    padding: const EdgeInsets.all(2),
                                    decoration: BoxDecoration(
                                      color: AppColors.paper,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(color: AppColors.line),
                                    ),
                                    child: CustomPaint(
                                      painter: BubbleShapePreviewPainter(
                                        shape: BubbleShape.custom,
                                        customBubbleStyleId: style.id,
                                        strokeColor: AppColors.ink,
                                        fillColor: Colors.white,
                                      ),
                                      size: const Size(44, 30),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: tr('在气泡框编辑器中修改名称与使用说明'),
                                    onPressed: () => _editCustomBubble(style),
                                    icon: const Icon(Icons.edit_outlined,
                                        size: 17),
                                  ),
                                ],
                              ),
                              title: Text(
                                '${style.name}（${style.category}）',
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              subtitle: Text(
                                style.effectiveUsageGuide.isEmpty
                                    ? '尚未填写使用场景说明，点击右侧铅笔图标可补充「什么情况下使用」'
                                    : style.effectiveUsageGuide,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: AppColors.muted,
                                ),
                              ),
                            ),
                          ),
                        const SizedBox(height: 8),
                      ],
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: LText(
                          '内置 11 款漫画气泡',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      for (final shape in builtInAiBubbleShapes)
                        Card(
                          elevation: 0,
                          margin: const EdgeInsets.only(bottom: 6),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: BorderSide(
                              color: _allowedBuiltins.contains(shape)
                                  ? AppColors.pink
                                  : AppColors.line,
                            ),
                          ),
                          child: CheckboxListTile(
                            key: ValueKey('ai-policy-builtin-${shape.name}'),
                            value: _allowedBuiltins.contains(shape),
                            controlAffinity: ListTileControlAffinity.leading,
                            onChanged: (v) => setState(() {
                              if (v == true) {
                                _allowedBuiltins.add(shape);
                              } else {
                                _allowedBuiltins.remove(shape);
                              }
                            }),
                            secondary: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 44,
                                  height: 30,
                                  child: CustomPaint(
                                    painter: BubbleShapePreviewPainter(
                                      shape: shape,
                                      strokeColor:
                                          _allowedBuiltins.contains(shape)
                                              ? AppColors.pink
                                              : AppColors.ink,
                                      fillColor: Colors.white,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: tr('自定义使用场景说明'),
                                  onPressed: () => _editBuiltInUsage(shape),
                                  icon:
                                      const Icon(Icons.edit_outlined, size: 17),
                                ),
                              ],
                            ),
                            title: Text(
                              bcsShapeName(shape),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            subtitle: Text(
                              _builtInUsageOverrides[shape.name]
                                          ?.trim()
                                          .isNotEmpty ==
                                      true
                                  ? _builtInUsageOverrides[shape.name]!
                                  : defaultBuiltInBubbleUsageGuide(shape),
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: AppColors.muted,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  key: const ValueKey('ai-policy-strict-switch'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: LText('导入脚本 / MCP 时严格拦截未勾选气泡'),
                  subtitle: LText(
                    '开启后，外部 AI 或脚本如果使用了未勾选的气泡，软件会直接报错提示 AI 改用允许清单里的气泡',
                    style: const TextStyle(fontSize: 11),
                  ),
                  value: _enforceStrict,
                  onChanged: (v) => setState(() => _enforceStrict = v),
                ),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: LText('取消'),
        ),
        FilledButton(
          key: const ValueKey('ai-policy-save'),
          onPressed: _saving ? null : _save,
          child: LText('保存 AI 气泡策略'),
        ),
      ],
    );
  }
}
