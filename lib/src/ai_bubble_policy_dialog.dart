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
import 'custom_tail_library.dart';
import 'mcp_bridge.dart';
import 'models.dart';
import 'text_context_menu.dart';

/// Lets the user choose which built-in and custom bubbles AI / MCP agents are
/// allowed to generate, and edit the "什么情况下使用" usage guide for any bubble.
Future<AppSettings?> showAiBubblePolicyDialog(
  BuildContext context,
  AppSettings currentSettings,
) async {
  await Future.wait([
    CustomBubbleLibrary.instance.ensureLoaded(),
    CustomTailLibrary.instance.ensureLoaded(),
  ]);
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
  late final Listenable _libraryRevisions = Listenable.merge([
    CustomBubbleLibrary.instance.revision,
    CustomTailLibrary.instance.revision,
  ]);
  late Set<BubbleShape> _allowedBuiltins;
  late Set<String> _allowedCustomIds;
  late bool _customFollowDefault;
  late bool _enforceStrict;
  late Map<String, String> _builtInUsageOverrides;
  // F22 & M11: Track exact per-item add/remove deltas so saving merges only
  // the individual checkboxes/fields toggled by the user into the latest policy.
  final Set<BubbleShape> _addedBuiltins = <BubbleShape>{};
  final Set<BubbleShape> _removedBuiltins = <BubbleShape>{};
  final Set<String> _addedCustomIds = <String>{};
  final Set<String> _removedCustomIds = <String>{};
  bool _customModeExplicitlySet = false;
  bool _enforceStrictChanged = false;
  final Set<String> _editedBuiltInUsageShapes = <String>{};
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
      _editedBuiltInUsageShapes.add(shape.name);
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
    setState(() => _saving = true);
    try {
      late AiBubblePolicy mergedPolicy;
      final updatedSettings = await updateAppSettings((latest) {
        final base = latest.aiBubblePolicy;
        // M11 & R3-L02: Merge per-item add/remove deltas onto the LIVE persisted
        // sets inside the serialized settings lock. Validate non-empty strictly
        // against the merged live policy (never rejecting early on stale UI),
        // and preserve uninstalled IDs in an explicit custom allowlist.
        final liveInstalled = CustomBubbleLibrary.instance.styles;
        final liveInstalledIds = {for (final s in liveInstalled) s.id};
        final liveBuiltins =
            Set<BubbleShape>.of(base.resolvedAllowedBuiltins())
              ..addAll(_addedBuiltins)
              ..removeAll(_removedBuiltins);
        final builtinsTouched =
            _addedBuiltins.isNotEmpty || _removedBuiltins.isNotEmpty;
        final nextBuiltins = builtinsTouched
            ? (liveBuiltins.length == builtInAiBubbleShapes.length
                ? null
                : [
                    for (final s in builtInAiBubbleShapes)
                      if (liveBuiltins.contains(s)) s.name,
                  ])
            : base.allowedBuiltinShapeNames;

        final liveCustomIds = (base.allowedCustomBubbleIds != null
            ? Set<String>.of(base.allowedCustomBubbleIds!)
            : {
                for (final s in liveInstalled)
                  if (base.isCustomAllowed(s)) s.id,
              })
          ..addAll(_addedCustomIds)
          ..removeAll(_removedCustomIds);
        final customTouched = _customModeExplicitlySet ||
            _addedCustomIds.isNotEmpty ||
            _removedCustomIds.isNotEmpty;
        final List<String>? nextCustomIds;
        if (!customTouched) {
          nextCustomIds = base.allowedCustomBubbleIds;
        } else if (_customFollowDefault && base.allowedCustomBubbleIds == null) {
          // R4-L05: Only keep follow-default (`null`) when live policy was also
          // in follow-default mode; never clobber an explicit allowlist (which
          // may retain temporarily uninstalled custom bubble IDs).
          nextCustomIds = null;
        } else {
          nextCustomIds = liveCustomIds.toList(growable: false);
        }

        // Authoritative non-empty check against merged live policy + installed styles.
        final finalCustomAllowedCount = nextCustomIds == null
            ? liveInstalled.where((s) => s.allowAiUse).length
            : liveCustomIds.intersection(liveInstalledIds).length;
        if (liveBuiltins.isEmpty && finalCustomAllowedCount == 0) {
          throw StateError('请至少勾选 1 种允许 AI 使用的气泡');
        }

        final nextStrict =
            _enforceStrictChanged ? _enforceStrict : base.enforceStrict;
        final nextOverrides =
            Map<String, String>.of(base.builtInUsageOverrides);
        for (final shapeName in _editedBuiltInUsageShapes) {
          final edited = _builtInUsageOverrides[shapeName];
          if (edited == null || edited.trim().isEmpty) {
            nextOverrides.remove(shapeName);
          } else {
            nextOverrides[shapeName] = edited;
          }
        }
        mergedPolicy = AiBubblePolicy(
          allowedBuiltinShapeNames: nextBuiltins,
          allowedCustomBubbleIds: nextCustomIds,
          enforceStrict: nextStrict,
          builtInUsageOverrides: Map.unmodifiable(nextOverrides),
        );
        return latest.copyWith(aiBubblePolicy: mergedPolicy);
      });
      McpBridgeController.instance.notifyPolicyChanged(mergedPolicy);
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
        child: ListenableBuilder(
          listenable: _libraryRevisions,
          builder: (context, _) {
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
                      key: const ValueKey('ai-policy-preset-select-all'),
                      label: LText('全选 ($totalCount)'),
                      onPressed: () => setState(() {
                        _addedBuiltins.addAll(builtInAiBubbleShapes);
                        _removedBuiltins.clear();
                        _allowedBuiltins = builtInAiBubbleShapes.toSet();
                        _customModeExplicitlySet = true;
                        // R4-L05: If already in explicit allowlist mode, keep
                        // explicit mode and add all installed IDs without
                        // switching to `null` (which would drop uninstalled IDs).
                        _customFollowDefault = _customFollowDefault &&
                            customStyles.every((s) => s.allowAiUse);
                        _addedCustomIds.addAll(customStyles.map((s) => s.id));
                        _removedCustomIds.clear();
                        _allowedCustomIds.addAll(customStyles.map((s) => s.id));
                      }),
                    ),
                    ActionChip(
                      key: const ValueKey('ai-policy-preset-basic3'),
                      label: LText('仅常用 3 款（对话+心理+旁白）'),
                      onPressed: () => setState(() {
                        const basic3 = {
                          BubbleShape.ellipse,
                          BubbleShape.thought,
                          BubbleShape.rounded,
                        };
                        _allowedBuiltins = Set<BubbleShape>.of(basic3);
                        _addedBuiltins
                          ..clear()
                          ..addAll(basic3);
                        _removedBuiltins
                          ..clear()
                          ..addAll(builtInAiBubbleShapes
                              .where((s) => !basic3.contains(s)));
                        _customModeExplicitlySet = true;
                        _customFollowDefault = false;
                        _addedCustomIds.clear();
                        _removedCustomIds
                          ..clear()
                          ..addAll(customStyles.map((s) => s.id));
                        _allowedCustomIds.clear();
                      }),
                    ),
                    ActionChip(
                      label: LText('仅清空内置'),
                      onPressed: () => setState(() {
                        _addedBuiltins.clear();
                        _removedBuiltins.addAll(builtInAiBubbleShapes);
                        _allowedBuiltins.clear();
                      }),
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
                                _customModeExplicitlySet = true;
                                _customFollowDefault = false;
                                if (v == true) {
                                  _allowedCustomIds.add(style.id);
                                  _addedCustomIds.add(style.id);
                                  _removedCustomIds.remove(style.id);
                                } else {
                                  _allowedCustomIds.remove(style.id);
                                  _removedCustomIds.add(style.id);
                                  _addedCustomIds.remove(style.id);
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
                                style: normalizeAppFontStyle(const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                )),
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
                                _addedBuiltins.add(shape);
                                _removedBuiltins.remove(shape);
                              } else {
                                _allowedBuiltins.remove(shape);
                                _removedBuiltins.add(shape);
                                _addedBuiltins.remove(shape);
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
                  onChanged: (v) => setState(() {
                    _enforceStrictChanged = true;
                    _enforceStrict = v;
                  }),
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
