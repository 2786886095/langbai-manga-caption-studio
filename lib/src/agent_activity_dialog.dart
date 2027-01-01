import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ai_bubble_policy.dart';
import 'ai_bubble_policy_dialog.dart';
import 'app_localization.dart';
import 'app_settings.dart';
import 'app_theme.dart';
import 'custom_bubble_library.dart';
import 'file_gateway.dart';
import 'mcp_bridge.dart';
import 'models.dart';
import 'text_context_menu.dart';

/// Builds a ready-to-paste onboarding prompt + MCP connection protocol
/// snippet that users can hand directly to any external AI Agent.
String buildAgentMcpOnboardingPrompt(
  McpServerStatus status, {
  AiBubblePolicy? policy,
}) {
  final styles = CustomBubbleLibrary.instance.styles;
  final effectivePolicy = policy ?? const AiBubblePolicy();
  final policySummary = effectivePolicy.buildPromptSection(styles);
  final effectivePolicyText = policySummary.trim().isEmpty
      ? '当前未限制内置气泡类型，可按剧情自由选择 11 种内置气泡及已安装的自定义气泡（也可先调用 `get_ai_bubble_policy` 获取实时白名单）。'
      : policySummary.trim();
  final buf = StringBuffer()
    ..writeln('你可以通过本地 MCP 服务直接操控「浪白漫画字幕工坊」桌面客户端，执行导入/替换/排序图片、导入 BCS v3 字幕脚本、创建与微调气泡（含 360° 自由尾尖/弯度/尾根粗细与自定义塑形/符号串/图片尾巴）、将任意原始气泡图片一键抠底裁边处理为可用气泡框、撤销重做和导出成图等操作。')
    ..writeln()
    ..writeln('## 1. MCP 连接方式（二选一）')
    ..writeln('- Streamable HTTP 端点：`${status.url}`（已开放 ${status.toolCount} 项工具）');
  if (status.stdioScriptPath.isNotEmpty) {
    buf.writeln('- Stdio 入口脚本：`${status.stdioScriptPath}`');
  }
  if (status.httpConfigSnippet.isNotEmpty) {
    buf
      ..writeln()
      ..writeln('### Streamable HTTP MCP 配置')
      ..writeln('```json')
      ..writeln(status.httpConfigSnippet.trim())
      ..writeln('```');
  }
  if (status.stdioConfigSnippet.isNotEmpty) {
    buf
      ..writeln()
      ..writeln('### Stdio MCP 配置（Claude / Cursor / Antigravity / Codex 等）')
      ..writeln('```json')
      ..writeln(status.stdioConfigSnippet.trim())
      ..writeln('```');
  }
  buf
    ..writeln()
    ..writeln('## 2. 推荐操作步骤')
    ..writeln('1. 先调用 `get_app_state` 查看当前已打开工程、页数和选中气泡，必要时调用 `list_projects` / `open_project`。')
    ..writeln('2. 调用 `get_ai_bubble_policy`、`list_custom_bubbles` 与 `list_custom_tails` 获取用户允许使用的气泡白名单、适用场景与自定义尾巴列表。')
    ..writeln('3. 常规排版：可调用 `import_bcs_script` / `add_bubble` / `update_bubble` / `batch_update_bubbles` / `import_images` / `replace_page_image` / `reorder_pages` / `export_bcs_script` / `export_rendered_pages` 等工具。')
    ..writeln('4. **把任意气泡原图处理成「气泡框+尾巴」或「纯气泡框」完整组合**：先调用 `import_custom_bubble_image`（纯色底图传 `removeBackground: true, trimTransparent: true, autoDetectGuides: true`；纯框传 `supportsTail: false`，框+尾传 `supportsTail: true` 与 `defaultTailStyle` / `defaultCustomTailStyleId` 或直接内联 `customTail` 配方），再调用 `preview_custom_bubble` 查看「框+尾+安全区」完整效果图，需要微调则调用 `update_custom_bubble` 精调至满意。')
    ..writeln('5. **自定义尾巴（自绘 / 任意图片导入 / 视觉精调）**：需要自定义尾巴时，可调用 `import_custom_tail_image`（纯色底图传 `removeBackground: true, trimTransparent: true, autoDetectAnchors: true`，会自动抠底裁边并识别尾根/尾尖锚点）或 `create_custom_tail`；随后调用 `preview_custom_tail` 查看真实挂接气泡效果图，若锚点或形状需微调则调用 `update_custom_tail` 精调至满意；再通过 `update_bubble`（`tailStyle: "custom"`, `customTailStyleId`）或 `update_custom_bubble` 绑定到气泡组合。')
    ..writeln('6. **画布单格精调**：调用 `update_bubble` 可精准调整 `tailStyle`、`customTailStyleId`、`tailDirection`、`tailLength`、`tailTipOffsetX`、`tailTipOffsetY`、`tailBaseAngle`、`tailBend`、`tailWidth`、`resetTail` 等，也可以配合 `render_page_preview` 边看效果图边微调。')
    ..writeln('7. 每次修改均自动进入软件撤销栈，并实时记录在「AI / 外部 Agent 操作记录」中。')
    ..writeln()
    ..writeln('## 3. 当前气泡风格白名单约束')
    ..writeln(effectivePolicyText);
  return buf.toString();
}

class AgentActivityButton extends StatelessWidget {
  const AgentActivityButton({
    super.key,
    required this.onPressed,
    this.compact = false,
  });

  final VoidCallback onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final controller = McpBridgeController.instance;
    return ValueListenableBuilder<McpServerStatus>(
      valueListenable: controller.status,
      builder: (context, status, _) {
        return ValueListenableBuilder<int>(
          valueListenable: controller.unreadMutationCount,
          builder: (context, unread, _) {
            final running = status.supported && status.running;
            final badgeText = unread > 99 ? '99+' : '$unread';
            return Tooltip(
              message: running
                  ? tr('AI / MCP 操作记录（服务运行中）')
                  : tr('AI / MCP 操作记录'),
              child: IconButton(
                key: const ValueKey('agent-activity-button'),
                onPressed: onPressed,
                icon: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      Icons.smart_toy_outlined,
                      size: compact ? 20 : 22,
                      color: running ? AppColors.pink : AppColors.ink,
                    ),
                    if (running)
                      Positioned(
                        right: -2,
                        bottom: -1,
                        child: Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: AppColors.success,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 1.5),
                          ),
                        ),
                      ),
                    if (unread > 0)
                      Positioned(
                        right: -8,
                        top: -6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.pink,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            badgeText,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

Future<void> showAgentActivityDialog(
  BuildContext context, {
  VoidCallback? onUndo,
  VoidCallback? onRedo,
  VoidCallback? onOpenSettings,
}) async {
  final controller = McpBridgeController.instance;
  controller.markAllRead();
  unawaited(Future.wait([
    controller.refreshStatus(),
    controller.refreshActivities(),
  ]));
  if (!context.mounted) return;

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => _AgentActivityDialog(
      onUndo: onUndo,
      onRedo: onRedo,
      onOpenSettings: onOpenSettings,
    ),
  );
}

class _AgentActivityDialog extends StatefulWidget {
  const _AgentActivityDialog({
    this.onUndo,
    this.onRedo,
    this.onOpenSettings,
  });

  final VoidCallback? onUndo;
  final VoidCallback? onRedo;
  final VoidCallback? onOpenSettings;

  @override
  State<_AgentActivityDialog> createState() => _AgentActivityDialogState();
}

class _AgentActivityDialogState extends State<_AgentActivityDialog> {
  String _filter = 'all'; // all | mutations | errors
  String _query = '';
  final Set<String> _expanded = {};
  bool _showAdvancedMcp = false;
  String _protocolTab = 'stdio'; // stdio | http | prompt
  AiBubblePolicy _policy = const AiBubblePolicy();
  String? _actionBanner;
  bool _actionBannerError = false;
  bool _actionBusy = false;

  Future<void> _runTimelineAction(
    Future<String?> Function({bool forceOverwrite}) action,
  ) async {
    if (_actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      String? msg;
      AgentTimelineConflictException? pendingConflict;
      try {
        msg = await action(forceOverwrite: false);
      } on AgentTimelineConflictException catch (conflict) {
        pendingConflict = conflict;
      }
      while (pendingConflict != null && mounted) {
        final conflict = pendingConflict;
        pendingConflict = null;
        if (!mounted) return;
        final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: LText('检测到后续人工修改'),
            content: SingleChildScrollView(
              child: Text(
                '${conflict.message}\n\n继续覆盖会恢复到该 AI 操作节点的整份快照（覆盖后仍可用 Ctrl+Z 撤销）。是否继续？',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: LText('取消'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppColors.warning),
                onPressed: () => Navigator.pop(ctx, true),
                child: LText('仍要覆盖恢复'),
              ),
            ],
          ),
        );
        if (confirm != true || !mounted) return;
        final lockedId = conflict.activityId;
        try {
          if (lockedId != null && lockedId.isNotEmpty) {
            final controller = McpBridgeController.instance;
            msg = conflict.isRevert
                ? await controller.revertActivity(
                    lockedId,
                    forceOverwrite: true,
                    expectedConflictToken: conflict.conflictToken,
                  )
                : await controller.restoreActivity(
                    lockedId,
                    forceOverwrite: true,
                    expectedConflictToken: conflict.conflictToken,
                  );
          } else {
            msg = await action(forceOverwrite: true);
          }
        } on AgentTimelineConflictException catch (updatedConflict) {
          // R17: Document or timeline changed while confirmation dialog was open;
          // re-confirm with refreshed conflicts instead of blindly clobbering.
          pendingConflict = updatedConflict;
        }
      }
      if (mounted && msg != null && msg.isNotEmpty) {
        setState(() {
          _actionBanner = msg;
          _actionBannerError = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _actionBanner = error.toString().replaceFirst('Bad state: ', '');
          _actionBannerError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  void _onPolicyRevisionChanged() {
    final latest = McpBridgeController.instance.latestPolicy;
    if (latest != null && mounted) {
      setState(() => _policy = latest);
      return;
    }
    loadAppSettings().then((settings) {
      if (mounted) {
        setState(() => _policy = settings.aiBubblePolicy);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    McpBridgeController.instance.policyRevision
        .addListener(_onPolicyRevisionChanged);
    final cached = McpBridgeController.instance.latestPolicy;
    if (cached != null) {
      _policy = cached;
    }
    loadAppSettings().then((settings) {
      if (mounted) {
        setState(() => _policy = settings.aiBubblePolicy);
      }
    });
  }

  @override
  void dispose() {
    McpBridgeController.instance.policyRevision
        .removeListener(_onPolicyRevisionChanged);
    super.dispose();
  }

  Future<void> _copyText(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已复制$label'),
        duration: const Duration(milliseconds: 1200),
      ),
    );
  }

  String _formatTime(DateTime dt) {
    final local = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  String _categoryLabel(String category) => switch (category) {
        'project' => '工程',
        'page' => '图片页',
        'script' => '字幕脚本',
        'bubble' => '气泡',
        'sticker' => '贴图',
        'custom_bubble' => '自定义气泡',
        'custom_tail' => '自定义尾巴',
        'history' => '撤销重做',
        'export' => '导出',
        'app' => '状态',
        _ => '操作',
      };

  Future<void> _exportLog(List<AgentActivityEntry> entries) async {
    final jsonText = const JsonEncoder.withIndent('  ').convert({
      'format': 'langbai-agent-activity-log',
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'count': entries.length,
      'entries': [for (final e in entries) e.toJson()],
    });
    final saved = await saveBinaryFile(
      title: tr('导出 AI 操作记录'),
      fileName: '浪白漫画字幕工坊-AI操作记录.json',
      bytes: Uint8List.fromList(utf8.encode(jsonText)),
      kind: 'text',
    );
    if (!mounted || saved == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: LText('已导出 AI 操作记录'),
        duration: const Duration(milliseconds: 1200),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = McpBridgeController.instance;
    final viewport = MediaQuery.sizeOf(context);
    final isNarrow = viewport.width < 600;
    final width = (viewport.width - (isNarrow ? 24 : 48)).clamp(280.0, 820.0);
    final height = (viewport.height - (isNarrow ? 150 : 140)).clamp(280.0, 660.0);

    return AlertDialog(
      insetPadding: isNarrow
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 16)
          : const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      title: Row(
        children: [
          const Icon(Icons.smart_toy_outlined, color: AppColors.pink),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LText(
                  'AI / 外部 Agent 操作记录',
                  style: TextStyle(
                    fontSize: isNarrow ? 15.5 : 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                ValueListenableBuilder<McpServerStatus>(
                  valueListenable: controller.status,
                  builder: (context, status, _) {
                    final subtitle = !status.supported
                        ? '当前为非桌面环境，MCP 服务仅在桌面端自动启用'
                        : status.running
                            ? 'MCP 运行中 · ${status.url} · 已开放 ${status.toolCount} 项工具'
                            : status.enabled
                                ? 'MCP 未运行：${status.lastError}'
                                : 'MCP 服务已关闭（可在设置中开启）';
                    return Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: status.running
                            ? AppColors.success
                            : AppColors.muted,
                        fontWeight: FontWeight.w600,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          if (widget.onOpenSettings != null)
            isNarrow
                ? IconButton(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onOpenSettings!();
                    },
                    tooltip: tr('MCP 配置'),
                    icon: const Icon(Icons.hub_outlined, size: 18),
                  )
                : TextButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onOpenSettings!();
                    },
                    icon: const Icon(Icons.hub_outlined, size: 16),
                    label: LText('MCP 配置'),
                  ),
          IconButton(
            onPressed: () => Navigator.pop(context),
            tooltip: tr('关闭'),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      content: SizedBox(
        width: width,
        height: height,
        child: ValueListenableBuilder<List<AgentActivityEntry>>(
          valueListenable: controller.activities,
          builder: (context, allEntries, _) {
            final filtered = allEntries.where((entry) {
              if (_filter == 'mutations' && !entry.isMutation) return false;
              if (_filter == 'errors' && entry.isOk) return false;
              if (_query.isNotEmpty) {
                final q = _query.toLowerCase();
                final hit = entry.summary.toLowerCase().contains(q) ||
                    entry.tool.toLowerCase().contains(q) ||
                    entry.client.toLowerCase().contains(q) ||
                    (entry.projectName?.toLowerCase().contains(q) ?? false);
                if (!hit) return false;
              }
              return true;
            }).toList();

            return ValueListenableBuilder<int>(
              valueListenable: controller.checkpointRevision,
              builder: (context, _, __) => CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                ValueListenableBuilder<McpServerStatus>(
                  valueListenable: controller.status,
                  builder: (context, status, _) {
                    if (!status.supported) return const SizedBox.shrink();
                    final promptText = buildAgentMcpOnboardingPrompt(
                      status,
                      policy: _policy,
                    );
                    final previewText = switch (_protocolTab) {
                      'http' => status.httpConfigSnippet,
                      'prompt' => promptText,
                      _ => status.stdioConfigSnippet,
                    };
                    return Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppColors.line),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.smart_toy_outlined,
                                size: 16,
                                color: AppColors.pink,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: LText(
                                  '让 AI 连接并操作本软件',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                key: const ValueKey('agent-toggle-advanced-mcp'),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                ),
                                onPressed: () => setState(
                                  () => _showAdvancedMcp = !_showAdvancedMcp,
                                ),
                                icon: Icon(
                                  _showAdvancedMcp
                                      ? Icons.expand_less
                                      : Icons.tune,
                                  size: 14,
                                ),
                                label: Text(
                                  _showAdvancedMcp ? '收起高级配置' : '高级连接配置',
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 10,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilledButton.icon(
                                key: const ValueKey(
                                  'agent-copy-onboarding-prompt',
                                ),
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 8,
                                  ),
                                ),
                                onPressed: () => _copyText(
                                  promptText,
                                  '给 AI 的完整连接说明（直接粘贴到聊天框发送即可）',
                                ),
                                icon: const Icon(Icons.auto_awesome, size: 15),
                                label: LText(
                                  '一键复制给 AI（粘贴到 AI 聊天框即可）',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const Text(
                                '新手只点这一个就行：发给 Antigravity / Claude / Cursor / Codex，AI 会自动接入。',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: AppColors.muted,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ),
                          SmoothCollapse(
                            expanded: _showAdvancedMcp,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const SizedBox(height: 8),
                                const Divider(height: 1),
                                const SizedBox(height: 8),
                                const Text(
                                  '手动配置客户端 mcp.json 或发专项任务时可按需复制：',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: AppColors.muted,
                                    fontWeight: FontWeight.w400,
                                    fontVariations: [FontVariation('wght', 600)],
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    Tooltip(
                                      message:
                                          tr('适合手动贴入本地客户端 mcp.json（推荐本地使用）'),
                                      child: OutlinedButton.icon(
                                        key: const ValueKey(
                                          'agent-copy-stdio-json',
                                        ),
                                        style: OutlinedButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 9,
                                            vertical: 5,
                                          ),
                                        ),
                                        onPressed: status
                                                .stdioConfigSnippet.isEmpty
                                            ? null
                                            : () => _copyText(
                                                  status.stdioConfigSnippet,
                                                  ' Stdio MCP JSON（用于 mcp.json）',
                                                ),
                                        icon: const Icon(
                                          Icons.terminal,
                                          size: 13.5,
                                        ),
                                        label: LText(
                                          'Stdio JSON（本地配置）',
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                      ),
                                    ),
                                    Tooltip(
                                      message:
                                          tr('适合支持 Streamable HTTP MCP 的客户端'),
                                      child: OutlinedButton.icon(
                                        key: const ValueKey(
                                          'agent-copy-http-json',
                                        ),
                                        style: OutlinedButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 9,
                                            vertical: 5,
                                          ),
                                        ),
                                        onPressed:
                                            status.httpConfigSnippet.isEmpty
                                                ? null
                                                : () => _copyText(
                                                      status.httpConfigSnippet,
                                                      ' HTTP MCP JSON',
                                                    ),
                                        icon:
                                            const Icon(Icons.link, size: 13.5),
                                        label: LText(
                                          'HTTP JSON（地址配置）',
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                      ),
                                    ),
                                    OutlinedButton.icon(
                                      key: const ValueKey('agent-copy-http-url'),
                                      style: OutlinedButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 5,
                                        ),
                                      ),
                                      onPressed: () =>
                                          _copyText(status.url, ' MCP 地址'),
                                      icon: const Icon(Icons.http, size: 13.5),
                                      label: Text(
                                        status.url,
                                        style: const TextStyle(fontSize: 11),
                                      ),
                                    ),
                                    OutlinedButton.icon(
                                      key: const ValueKey(
                                        'agent-copy-tail-bubble-task-prompt',
                                      ),
                                      style: OutlinedButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                          vertical: 5,
                                        ),
                                      ),
                                      onPressed: () => _copyText(
                                        '请通过已连接的「浪白漫画字幕工坊」MCP 服务帮我处理气泡/尾巴素材：\n'
                                        '1. 如果我给了你气泡图片路径，请调用 `import_custom_bubble_image`（开启 `removeBackground: true, trimTransparent: true, autoDetectGuides: true`），再用 `preview_custom_bubble` 检查并用 `update_custom_bubble` 调好文字安全区与绑定尾巴。\n'
                                        '2. 如果我给了你尾巴图片路径，请调用 `import_custom_tail_image`（开启 `removeBackground: true, trimTransparent: true, autoDetectAnchors: true`），再用 `preview_custom_tail` 检查挂接效果，必要时用 `update_custom_tail` 微调尾根/尾尖锚点。\n'
                                        '3. 完成后告诉我新样式名称与 ID，并帮我直接应用到当前选中的气泡上。\n\n'
                                        '（以下是我的图片路径与需求：）\n',
                                        '「让 AI 导入并调好气泡/尾巴」专项指令',
                                      ),
                                      icon: const Icon(
                                        Icons.auto_fix_high_outlined,
                                        size: 13.5,
                                      ),
                                      label: LText(
                                        '复制「导入气泡/尾巴」专项指令',
                                        style: const TextStyle(fontSize: 11),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: SegmentedButton<String>(
                                    showSelectedIcon: false,
                                    style: const ButtonStyle(
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    segments: const [
                                      ButtonSegment(
                                        value: 'stdio',
                                        label: Text('Stdio JSON'),
                                      ),
                                      ButtonSegment(
                                        value: 'http',
                                        label: Text('HTTP JSON'),
                                      ),
                                      ButtonSegment(
                                        value: 'prompt',
                                        label: Text('完整提示词'),
                                      ),
                                    ],
                                    selected: {_protocolTab},
                                    onSelectionChanged: (v) =>
                                        setState(() => _protocolTab = v.single),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Container(
                                  width: double.infinity,
                                  constraints:
                                      const BoxConstraints(maxHeight: 130),
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: AppColors.paper,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: AppColors.line),
                                  ),
                                  child: SingleChildScrollView(
                                    child: SelectableText(
                                      previewText,
                                      contextMenuBuilder:
                                          buildAppTextContextMenu,
                                      style: const TextStyle(
                                        fontFamily: 'monospace',
                                        fontFamilyFallback:
                                            appUiFontFamilyFallback,
                                        fontSize: 11,
                                        height: 1.35,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ChoiceChip(
                      label: Text('全部 (${allEntries.length})'),
                      selected: _filter == 'all',
                      onSelected: (_) => setState(() => _filter = 'all'),
                    ),
                    ChoiceChip(
                      label: Text(
                        '修改类 (${allEntries.where((e) => e.isMutation).length})',
                      ),
                      selected: _filter == 'mutations',
                      onSelected: (_) => setState(() => _filter = 'mutations'),
                    ),
                    ChoiceChip(
                      label: Text(
                        '失败 (${allEntries.where((e) => !e.isOk).length})',
                      ),
                      selected: _filter == 'errors',
                      onSelected: (_) => setState(() => _filter = 'errors'),
                    ),
                    SizedBox(
                      width: 210,
                      height: 36,
                      child: TextField(
                        onChanged: (v) => setState(() => _query = v.trim()),
                        contextMenuBuilder: buildAppTextContextMenu,
                        style: const TextStyle(fontSize: 12),
                        decoration: InputDecoration(
                          isDense: true,
                          prefixIcon: const Icon(Icons.search, size: 16),
                          hintText: tr('搜索工具、摘要或客户端'),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (_actionBanner != null) ...[
                  Container(
                    key: const ValueKey('agent-timeline-banner'),
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: _actionBannerError
                          ? const Color(0xfffff7ed)
                          : const Color(0xfff0f9ff),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: _actionBannerError
                            ? const Color(0xfffdba74)
                            : const Color(0xffbae6fd),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _actionBannerError
                              ? Icons.info_outline
                              : Icons.history_rounded,
                          size: 15,
                          color: _actionBannerError
                              ? AppColors.warning
                              : const Color(0xff0284c7),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _actionBanner!,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: _actionBannerError
                                  ? AppColors.warning
                                  : const Color(0xff0369a1),
                            ),
                          ),
                        ),
                        InkWell(
                          onTap: () => setState(() => _actionBanner = null),
                          child: const Icon(
                            Icons.close,
                            size: 14,
                            color: AppColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const Divider(height: 1),
                const SizedBox(height: 8),
                      ],
                    ),
                  ),
                  if (filtered.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 20),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.history_toggle_off,
                                size: 42,
                                color: AppColors.muted,
                              ),
                              const SizedBox(height: 10),
                              LText(
                                allEntries.isEmpty
                                    ? '暂无外部 Agent 操作记录'
                                    : '没有符合筛选条件的记录',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.muted,
                                ),
                              ),
                              const SizedBox(height: 6),
                              LText(
                                '外部 Agent 通过 MCP 导入脚本、改图、排序或调整气泡时，所有步骤都会实时记录在这里，并支持随时撤回与回调。',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppColors.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    SliverList.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                              final entry = filtered[index];
                              final expanded = _expanded.contains(entry.id);
                              final cp = controller.checkpointFor(entry.id);
                              final hasSnapshot = cp != null && entry.isOk;
                              final isReverted = cp?.reverted == true;
                              return Material(
                                color: isReverted
                                    ? const Color(0xfffffbf0)
                                    : Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  side: BorderSide(
                                    color: !entry.isOk
                                        ? AppColors.warning.withValues(alpha: .55)
                                        : isReverted
                                            ? const Color(0xfff59e0b)
                                                .withValues(alpha: .6)
                                            : AppColors.line,
                                  ),
                                ),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: () => setState(() {
                                    if (expanded) {
                                      _expanded.remove(entry.id);
                                    } else {
                                      _expanded.add(entry.id);
                                    }
                                  }),
                                  child: Padding(
                                    padding: const EdgeInsets.all(11),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Icon(
                                              entry.isOk
                                                  ? (entry.isMutation
                                                      ? Icons.auto_fix_high
                                                      : Icons
                                                          .visibility_outlined)
                                                  : Icons.error_outline,
                                              size: 16,
                                              color: entry.isOk
                                                  ? (entry.isMutation
                                                      ? AppColors.pink
                                                      : AppColors.muted)
                                                  : AppColors.warning,
                                            ),
                                            const SizedBox(width: 7),
                                            Expanded(
                                              child: Text(
                                                entry.summary.isEmpty
                                                    ? entry.tool
                                                    : entry.summary,
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w800,
                                                  color: isReverted
                                                      ? AppColors.muted
                                                      : AppColors.ink,
                                                  decoration: isReverted
                                                      ? TextDecoration
                                                          .lineThrough
                                                      : null,
                                                ),
                                              ),
                                            ),
                                            if (isReverted) ...[
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color:
                                                      const Color(0xfffef3c7),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: const Text(
                                                  '已撤回',
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w800,
                                                    color: Color(0xffb45309),
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                            ],
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 6,
                                                vertical: 2,
                                              ),
                                              decoration: BoxDecoration(
                                                color: AppColors.blush,
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                _categoryLabel(entry.category),
                                                style: const TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w700,
                                                  color: AppColors.pink,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              '${entry.durationMs}ms',
                                              style: const TextStyle(
                                                fontSize: 10,
                                                color: AppColors.muted,
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            Icon(
                                              expanded
                                                  ? Icons.expand_less
                                                  : Icons.expand_more,
                                              size: 18,
                                              color: AppColors.muted,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          spacing: 10,
                                          runSpacing: 2,
                                          children: [
                                            Text(
                                              _formatTime(entry.timestamp),
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: AppColors.muted,
                                              ),
                                            ),
                                            Text(
                                              '工具：${entry.tool}',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: AppColors.muted,
                                              ),
                                            ),
                                            Text(
                                              '来源：${entry.client}',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: AppColors.muted,
                                              ),
                                            ),
                                            if (entry.projectName?.isNotEmpty ==
                                                true)
                                              Text(
                                                '工程：${entry.projectName}',
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  color: AppColors.muted,
                                                ),
                                              ),
                                          ],
                                        ),
                                        if (hasSnapshot) ...[
                                          const SizedBox(height: 7),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 6,
                                            children: [
                                              OutlinedButton.icon(
                                                key: ValueKey(
                                                  'activity-revert-${entry.id}',
                                                ),
                                                style: OutlinedButton.styleFrom(
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 8,
                                                    vertical: 4,
                                                  ),
                                                ),
                                                onPressed: _actionBusy
                                                    ? null
                                                    : () => _runTimelineAction(
                                                          ({bool forceOverwrite = false}) =>
                                                              controller
                                                                  .revertActivity(
                                                            entry.id,
                                                            forceOverwrite:
                                                                forceOverwrite,
                                                          ),
                                                        ),
                                                icon: const Icon(
                                                  Icons.undo,
                                                  size: 13.5,
                                                ),
                                                label: LText(
                                                  '撤回到此步前',
                                                  style: const TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                              ),
                                              if (isReverted)
                                                FilledButton.tonalIcon(
                                                  key: ValueKey(
                                                    'activity-restore-${entry.id}',
                                                  ),
                                                  style:
                                                      FilledButton.styleFrom(
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 8,
                                                      vertical: 4,
                                                    ),
                                                  ),
                                                  onPressed: _actionBusy
                                                      ? null
                                                      : () => _runTimelineAction(
                                                            ({bool forceOverwrite = false}) =>
                                                                controller
                                                                    .restoreActivity(
                                                              entry.id,
                                                              forceOverwrite:
                                                                  forceOverwrite,
                                                            ),
                                                          ),
                                                  icon: const Icon(
                                                    Icons.redo,
                                                    size: 13.5,
                                                  ),
                                                  label: LText(
                                                    '回调到此步后',
                                                    style: const TextStyle(
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                    ),
                                                  ),
                                                )
                                              else
                                                OutlinedButton.icon(
                                                  key: ValueKey(
                                                    'activity-restore-${entry.id}',
                                                  ),
                                                  style:
                                                      OutlinedButton.styleFrom(
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 8,
                                                      vertical: 4,
                                                    ),
                                                  ),
                                                  onPressed: _actionBusy
                                                      ? null
                                                      : () => _runTimelineAction(
                                                            ({bool forceOverwrite = false}) =>
                                                                controller
                                                                    .restoreActivity(
                                                              entry.id,
                                                              forceOverwrite:
                                                                  forceOverwrite,
                                                            ),
                                                          ),
                                                  icon: const Icon(
                                                    Icons.redo,
                                                    size: 13.5,
                                                  ),
                                                  label: LText(
                                                    '回调到此步后',
                                                    style: const TextStyle(
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ],
                                        if (entry.error?.isNotEmpty == true) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            '错误：${entry.error}',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: AppColors.warning,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                        if (expanded) ...[
                                          const SizedBox(height: 8),
                                          Container(
                                            width: double.infinity,
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color: AppColors.paper,
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                              border: Border.all(
                                                color: AppColors.line,
                                              ),
                                            ),
                                            child: SelectableText(
                                              const JsonEncoder.withIndent('  ')
                                                  .convert(entry.args),
                                              contextMenuBuilder:
                                                  buildAppTextContextMenu,
                                              style: const TextStyle(
                                                fontFamily: 'monospace',
                                                fontFamilyFallback:
                                                    appUiFontFamilyFallback,
                                                fontSize: 11,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        ValueListenableBuilder<int>(
          valueListenable: controller.checkpointRevision,
          builder: (context, _, __) {
            final undoCount = controller.aiUndoCount;
            final redoCount = controller.aiRedoCount;
            final canUndo = undoCount > 0;
            final canRedo = redoCount > 0;
            final lastUndoLabel = canUndo ? controller.lastAiUndoLabel : null;
            final lastRedoLabel = canRedo ? controller.lastAiRedoLabel : null;
            final undoTip = lastUndoLabel == null
                ? tr('当前没有可撤回的 AI 修改')
                : '撤回 AI 修改：$lastUndoLabel';
            final redoTip = lastRedoLabel == null
                ? tr('当前没有可回调的 AI 修改')
                : '回调刚撤回的 AI 修改：$lastRedoLabel';
            return Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Tooltip(
                  message: undoTip,
                  child: OutlinedButton.icon(
                    key: const ValueKey('agent-dialog-undo'),
                    onPressed: !canUndo || _actionBusy
                        ? null
                        : () => _runTimelineAction(
                              ({bool forceOverwrite = false}) =>
                                  controller.performAiUndo(
                                forceOverwrite: forceOverwrite,
                              ),
                            ),
                    icon: const Icon(Icons.undo, size: 16),
                    label: LText(
                      undoCount > 0 ? '撤回 AI 修改 ($undoCount)' : '撤回 AI 修改',
                    ),
                  ),
                ),
                Tooltip(
                  message: redoTip,
                  child: OutlinedButton.icon(
                    key: const ValueKey('agent-dialog-redo'),
                    onPressed: !canRedo || _actionBusy
                        ? null
                        : () => _runTimelineAction(
                              ({bool forceOverwrite = false}) =>
                                  controller.performAiRedo(
                                forceOverwrite: forceOverwrite,
                              ),
                            ),
                    icon: const Icon(Icons.redo, size: 16),
                    label: LText(
                      redoCount > 0 ? '回调 AI 修改 ($redoCount)' : '回调 AI 修改',
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        TextButton.icon(
          onPressed: () => controller.refreshActivities(),
          icon: const Icon(Icons.refresh, size: 16),
          label: LText('刷新'),
        ),
        ValueListenableBuilder<List<AgentActivityEntry>>(
          valueListenable: controller.activities,
          builder: (context, entries, _) => Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              TextButton.icon(
                onPressed: entries.isEmpty ? null : () => _exportLog(entries),
                icon: const Icon(Icons.file_download_outlined, size: 16),
                label: LText('导出日志'),
              ),
              TextButton.icon(
                onPressed: entries.isEmpty
                    ? null
                    : () async {
                        final confirm = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: LText('清空 AI 操作记录？'),
                            content: LText('清空后将同时清除可撤回/回调的 AI 修改历史记录，无法恢复。'),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: LText('取消'),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppColors.pink,
                                ),
                                onPressed: () => Navigator.pop(ctx, true),
                                child: LText('确认清空'),
                              ),
                            ],
                          ),
                        );
                        if (confirm == true) {
                          await controller.clearActivities();
                        }
                      },
                icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                label: LText('清空记录'),
              ),
            ],
          ),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: LText('关闭'),
        ),
      ],
    );
  }
}

/// Reusable MCP settings & one-click config copy section inside SettingsDialog.
class McpSettingsSection extends StatefulWidget {
  const McpSettingsSection({
    super.key,
    this.onAiBubblePolicyChanged,
  });

  final ValueChanged<AiBubblePolicy>? onAiBubblePolicyChanged;

  @override
  State<McpSettingsSection> createState() => _McpSettingsSectionState();
}

class _McpSettingsSectionState extends State<McpSettingsSection> {
  final _portController = TextEditingController();
  bool _busy = false;
  bool _showHttpSnippet = false;

  @override
  void initState() {
    super.initState();
    final status = McpBridgeController.instance.status.value;
    _portController.text = status.port.toString();
    McpBridgeController.instance.refreshStatus().then((updated) {
      if (mounted) _portController.text = updated.port.toString();
    });
  }

  @override
  void dispose() {
    _portController.dispose();
    super.dispose();
  }

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已复制$label'),
        duration: const Duration(milliseconds: 1100),
      ),
    );
  }

  Future<void> _applyConfig({bool? enabled, int? port}) async {
    setState(() => _busy = true);
    try {
      final updated =
          await McpBridgeController.instance.setConfig(enabled: enabled, port: port);
      if (mounted) _portController.text = updated.port.toString();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<McpServerStatus>(
      valueListenable: McpBridgeController.instance.status,
      builder: (context, status, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.hub_outlined,
                      size: 18,
                      color: AppColors.pink,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: LText(
                        'AI / MCP 外部 Agent 接入',
                        style: const TextStyle(fontWeight: FontWeight.w900),
                      ),
                    ),
                  ],
                ),
                TextButton.icon(
                  onPressed: () async {
                    final current = await loadAppSettings();
                    if (!context.mounted) return;
                    final updated =
                        await showAiBubblePolicyDialog(context, current);
                    if (updated != null && mounted) {
                      widget.onAiBubblePolicyChanged
                          ?.call(updated.aiBubblePolicy);
                    }
                  },
                  icon: const Icon(Icons.checklist_rtl, size: 15),
                  label: LText('AI 可选气泡'),
                ),
                TextButton.icon(
                  onPressed: () => showAgentActivityDialog(context),
                  icon: const Icon(Icons.history, size: 15),
                  label: LText('操作记录'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (!status.supported)
              LText(
                'MCP 本地控制服务在 Windows / macOS / Linux 桌面版自动启用，可让外部 AI Agent 直接操控工程、导入字幕、替换与排序图片、修改气泡尾巴与自定义样式。',
                style: const TextStyle(color: Colors.black54, fontSize: 12),
              )
            else ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: LText('启用本地 MCP 服务（127.0.0.1）'),
                subtitle: Text(
                  status.running
                      ? (status.lastError.isNotEmpty
                          ? '运行中 · ${status.url}（注意：${status.lastError}）'
                          : '运行中 · ${status.url} · 已开放 ${status.toolCount} 项高权限工具')
                      : status.lastError.isNotEmpty
                          ? '未运行：${status.lastError}'
                          : '服务已关闭',
                  style: TextStyle(
                    fontSize: 12,
                    color: status.running
                        ? (status.lastError.isNotEmpty
                            ? Colors.orange.shade800
                            : AppColors.success)
                        : Colors.black54,
                  ),
                ),
                value: status.enabled,
                onChanged: _busy ? null : (v) => _applyConfig(enabled: v),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 132,
                    child: TextField(
                      controller: _portController,
                      enabled: !_busy,
                      contextMenuBuilder: buildAppTextContextMenu,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: tr('监听端口'),
                      ),
                    ),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () {
                            final port = int.tryParse(_portController.text.trim());
                            if (port == null || port < 1024 || port > 65535) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('请输入 1024–65535 之间的有效端口号'),
                                ),
                              );
                              return;
                            }
                            _applyConfig(port: port);
                          },
                    child: LText('应用端口'),
                  ),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                    ),
                    segments: const [
                      ButtonSegment(value: false, label: Text('Stdio')),
                      ButtonSegment(value: true, label: Text('HTTP')),
                    ],
                    selected: {_showHttpSnippet},
                    onSelectionChanged: (v) =>
                        setState(() => _showHttpSnippet = v.single),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.paper,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.line),
                ),
                child: SelectableText(
                  _showHttpSnippet
                      ? status.httpConfigSnippet
                      : status.stdioConfigSnippet,
                  contextMenuBuilder: buildAppTextContextMenu,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontFamilyFallback: appUiFontFamilyFallback,
                    fontSize: 11,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilledButton.icon(
                    onPressed: () async {
                      final settings = await loadAppSettings();
                      if (!mounted) return;
                      await _copy(
                        buildAgentMcpOnboardingPrompt(
                          status,
                          policy: settings.aiBubblePolicy,
                        ),
                        ' Agent 完整 MCP 接入提示词',
                      );
                    },
                    icon: const Icon(Icons.auto_awesome, size: 15),
                    label: LText('复制 Agent 接入提示词'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => _copy(
                      _showHttpSnippet
                          ? status.httpConfigSnippet
                          : status.stdioConfigSnippet,
                      _showHttpSnippet ? ' HTTP MCP 配置' : ' Stdio MCP 配置',
                    ),
                    icon: const Icon(Icons.copy, size: 15),
                    label: LText('复制 MCP 配置 JSON'),
                  ),
                  if (status.stdioScriptPath.isNotEmpty)
                    OutlinedButton.icon(
                      onPressed: () => _copy(status.stdioScriptPath, '脚本路径'),
                      icon: const Icon(Icons.terminal, size: 15),
                      label: LText('复制 server.js 路径'),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              LText(
                '支持 Claude Desktop、Antigravity、Cursor、Codex 等所有兼容 MCP 的客户端。外部 Agent 的所有编辑均自动进入撤销栈并实时记入「AI 操作记录」。',
                style: const TextStyle(color: Colors.black54, fontSize: 11),
              ),
            ],
          ],
        );
      },
    );
  }
}
