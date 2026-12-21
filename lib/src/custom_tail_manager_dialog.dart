import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'agent_activity_dialog.dart';
import 'app_localization.dart';
import 'app_settings.dart';
import 'app_theme.dart';
import 'bubble_painter.dart';
import 'custom_bubble_library.dart';
import 'custom_tail_library.dart';
import 'file_gateway.dart';
import 'image_decoder.dart';
import 'interactive_bubble_guide.dart';
import 'mcp_bridge.dart';
import 'tail_editor_dialog.dart';
import 'text_context_menu.dart';

/// Directly picks a tail image (PNG / JPG / WebP), runs optional smart
/// exterior-background cutout & trim, opens the interactive Root/Tip anchor +
/// live bubble-preview configurator, saves to [CustomTailLibrary], and returns
/// the ready-to-use [CustomTailStyle].
Future<CustomTailStyle?> showImportCustomTailImageFlow(
  BuildContext context,
) async {
  await CustomTailLibrary.instance.ensureLoaded();
  if (!context.mounted) return null;
  final files = await pickImageFiles(allowMultiple: false);
  if (files == null || files.isEmpty || !context.mounted) return null;
  final file = files.first;
  final baseName = file.name.replaceFirst(RegExp(r'\.[^.]+$'), '').trim();
  final configured = await _showTailImageConfiguratorDialog(
    context,
    initialName: baseName.isEmpty ? '自定义图片尾巴' : baseName,
    imageBytes: file.bytes,
  );
  if (configured == null || !context.mounted) return null;
  final saved = await CustomTailLibrary.instance.upsert(configured);
  await CustomTailLibrary.instance.ensureDecoded(saved);
  return saved;
}

/// Re-opens the interactive anchor & smart-cutout configurator for an existing
/// imported image tail and persists any changes.
Future<CustomTailStyle?> showEditCustomTailImageDialog(
  BuildContext context,
  CustomTailStyle existing,
) async {
  if (!existing.isImage || existing.imageBytes == null) return null;
  await CustomTailLibrary.instance.ensureLoaded();
  if (!context.mounted) return null;
  final updated = await _showTailImageConfiguratorDialog(
    context,
    existing: existing,
    initialName: existing.name,
    imageBytes: existing.imageBytes!,
  );
  if (updated == null || !context.mounted) return null;
  final saved = await CustomTailLibrary.instance.upsert(updated);
  await CustomTailLibrary.instance.ensureDecoded(saved);
  return saved;
}

/// Directly imports a `.bcs-tail.json` / `.bcs-tails.json` share pack (or
/// bundled tails inside a `.bcs-bubble.json` pack) into [CustomTailLibrary].
Future<List<CustomTailStyle>?> showImportCustomTailPackFlow(
  BuildContext context,
) async {
  await CustomTailLibrary.instance.ensureLoaded();
  if (!context.mounted) return null;
  final opened = await openCustomBubblePackFile();
  if (opened == null || !context.mounted) return null;
  final raw = utf8.decode(opened.bytes);
  final bundle = decodeCustomTailShareBundle(raw);
  return CustomTailLibrary.instance.upsertAll(bundle.styles);
}

/// Unified Custom Tail Studio & Manager:
/// - Launch interactive visual Tail Editor (vector sculpting / bead chains / doodles)
/// - Import transparent PNG/WebP tail images with direct-drag Root & Tip anchors
/// - Import/Export `.bcs-tail.json` / `.bcs-tails.json` share packs
Future<CustomTailStyle?> showCustomTailManagerDialog(
  BuildContext context, {
  String? activeTailId,
}) async {
  await CustomTailLibrary.instance.ensureLoaded();
  if (!context.mounted) return null;
  return showDialog<CustomTailStyle>(
    context: context,
    builder: (dialogContext) =>
        _CustomTailManagerDialog(activeTailId: activeTailId),
  );
}

class _CustomTailManagerDialog extends StatefulWidget {
  const _CustomTailManagerDialog({this.activeTailId});

  final String? activeTailId;

  @override
  State<_CustomTailManagerDialog> createState() =>
      _CustomTailManagerDialogState();
}

class _CustomTailManagerDialogState extends State<_CustomTailManagerDialog> {
  bool _busy = false;
  String? _statusMessage;

  void _toast(String msg) {
    if (mounted) setState(() => _statusMessage = msg);
  }

  Future<void> _openTailEditor({CustomTailStyle? existing}) async {
    final saved = await showTailEditorDialog(context, existing: existing);
    if (saved == null || !mounted) return;
    _toast(
      existing == null ? '已创建自定义尾巴「${saved.name}」' : '已更新「${saved.name}」',
    );
  }

  Future<void> _importTailImage() async {
    setState(() => _busy = true);
    try {
      final saved = await showImportCustomTailImageFlow(context);
      if (saved != null && mounted) {
        _toast('已导入图片尾巴「${saved.name}」');
      }
    } catch (error) {
      _toast('导入失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editExisting(CustomTailStyle style) async {
    if (style.isImage) {
      setState(() => _busy = true);
      try {
        final updated = await showEditCustomTailImageDialog(context, style);
        if (updated != null && mounted) {
          _toast('已更新「${updated.name}」锚点配置');
        }
      } catch (error) {
        _toast('更新失败：$error');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    await _openTailEditor(existing: style);
  }

  Future<void> _showImportSpecDialog() async {
    final spec = customTailImportSpecMarkdown();
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.menu_book_outlined, color: AppColors.pink),
            const SizedBox(width: 8),
            Expanded(child: LText('自定义尾巴导入与分享规范')),
          ],
        ),
        content: SizedBox(
          width: (MediaQuery.sizeOf(c).width - 64).clamp(280.0, 560.0),
          height: (MediaQuery.sizeOf(c).height - 200).clamp(220.0, 360.0),
          child: SingleChildScrollView(
            child: SelectableText(
              spec,
              contextMenuBuilder: buildAppTextContextMenu,
              style: const TextStyle(fontSize: 12.5, height: 1.55),
            ),
          ),
        ),
        actions: [
          OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: spec));
              if (c.mounted) {
                ScaffoldMessenger.of(c).showSnackBar(
                  const SnackBar(
                    content: Text('已复制尾巴导入规范'),
                    duration: Duration(milliseconds: 1100),
                  ),
                );
              }
            },
            icon: const Icon(Icons.copy, size: 16),
            label: LText('复制规范'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c),
            child: LText('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _importPack() async {
    final opened = await openCustomBubblePackFile();
    if (opened == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final raw = utf8.decode(opened.bytes);
      final bundle = decodeCustomTailShareBundle(raw);
      final saved = await CustomTailLibrary.instance.upsertAll(bundle.styles);
      _toast('已从分享包导入 ${saved.length} 款自定义尾巴');
    } catch (error) {
      _toast('尾巴分享包导入失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportStyles(List<CustomTailStyle> styles) async {
    if (styles.isEmpty) return;
    final jsonText = encodeCustomTailShareBundle(
      styles,
      bundleName: styles.length == 1
          ? styles.first.name
          : '浪白自定义尾巴包（${styles.length}款）',
      author: styles.length == 1 ? styles.first.author : '',
    );
    final saved = await saveBinaryFile(
      title: tr('导出自定义尾巴分享包'),
      fileName: customTailShareFileName(styles),
      bytes: Uint8List.fromList(utf8.encode(jsonText)),
      kind: 'bubble-pack',
    );
    if (saved != null && mounted) {
      _toast('已导出尾巴分享包（共 ${styles.length} 款）');
    }
  }

  Future<void> _deleteStyle(CustomTailStyle style) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: LText('删除自定义尾巴？'),
        content: Text('确定删除「${style.name}」吗？（已保存的工程内嵌备份副本，不会损坏旧工程）'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: LText('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await CustomTailLibrary.instance.remove(style.id);
    _toast('已删除「${style.name}」');
  }

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    final isNarrow = viewport.width < 600;
    final width = (viewport.width - (isNarrow ? 24 : 48)).clamp(280.0, 820.0);
    final height = (viewport.height - (isNarrow ? 150 : 140)).clamp(300.0, 620.0);

    return AlertDialog(
      insetPadding: isNarrow
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 16)
          : const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      title: Row(
        children: [
          const Icon(Icons.gesture_outlined, color: AppColors.pink),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LText(
                  '自定义尾巴工作室',
                  style: TextStyle(
                    fontSize: isNarrow ? 15.5 : 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                LText(
                  '自由塑形矢量尾巴 · 导入任意图片尾巴（自动去底） · 导出分享包 · MCP Agent 可调用',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: AppColors.muted),
                ),
              ],
            ),
          ),
          if (isNarrow) ...[
            IconButton(
              key: const ValueKey('custom-tail-copy-mcp-tip'),
              tooltip: tr('让 AI(MCP) 帮忙'),
              onPressed: () async {
                final status = McpBridgeController.instance.status.value;
                await CustomBubbleLibrary.instance.ensureLoaded();
                final settings = await loadAppSettings();
                final prompt = buildAgentMcpOnboardingPrompt(
                  status,
                  policy: settings.aiBubblePolicy,
                );
                await Clipboard.setData(ClipboardData(text: prompt));
                if (mounted) {
                  _toast('已复制 MCP 接入提示词，可直接发给外部 AI Agent 帮你导入并精调尾巴！');
                }
              },
              icon: const Icon(Icons.smart_toy_outlined, size: 18),
            ),
            IconButton(
              tooltip: tr('导入规范'),
              onPressed: _showImportSpecDialog,
              icon: const Icon(Icons.help_outline, size: 18),
            ),
          ] else ...[
            TextButton.icon(
              key: const ValueKey('custom-tail-copy-mcp-tip'),
              onPressed: () async {
                final status = McpBridgeController.instance.status.value;
                await CustomBubbleLibrary.instance.ensureLoaded();
                final settings = await loadAppSettings();
                final prompt = buildAgentMcpOnboardingPrompt(
                  status,
                  policy: settings.aiBubblePolicy,
                );
                await Clipboard.setData(ClipboardData(text: prompt));
                if (mounted) {
                  _toast('已复制 MCP 接入提示词，可直接发给外部 AI Agent 帮你导入并精调尾巴！');
                }
              },
              icon: const Icon(Icons.smart_toy_outlined, size: 16),
              label: LText('让 AI(MCP) 帮忙'),
            ),
            TextButton.icon(
              onPressed: _showImportSpecDialog,
              icon: const Icon(Icons.help_outline, size: 16),
              label: LText('导入规范'),
            ),
          ],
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
        child: ValueListenableBuilder<int>(
          valueListenable: CustomTailLibrary.instance.revision,
          builder: (context, _, __) {
            final styles = CustomTailLibrary.instance.styles;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('custom-tail-open-editor'),
                      onPressed: _busy ? null : () => _openTailEditor(),
                      icon: const Icon(Icons.gesture, size: 18),
                      label: LText('尾巴编辑器（新建）'),
                    ),
                    FilledButton.tonalIcon(
                      key: const ValueKey('custom-tail-import-image'),
                      onPressed: _busy ? null : _importTailImage,
                      icon: const Icon(
                        Icons.add_photo_alternate_outlined,
                        size: 18,
                      ),
                      label: LText('导入图片尾巴（支持去底）'),
                    ),
                    FilledButton.tonalIcon(
                      key: const ValueKey('custom-tail-import-pack'),
                      onPressed: _busy ? null : _importPack,
                      icon: const Icon(Icons.file_upload_outlined, size: 18),
                      label: LText('导入尾巴分享包 (.json)'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('custom-tail-export-all'),
                      onPressed: _busy || styles.isEmpty
                          ? null
                          : () => _exportStyles(styles),
                      icon: const Icon(Icons.share_outlined, size: 18),
                      label: LText('打包导出全部分享'),
                    ),
                  ],
                ),
                if (_statusMessage != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.blush,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _statusMessage!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.pink,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                const Divider(height: 1),
                const SizedBox(height: 10),
                Expanded(
                  child: styles.isEmpty
                      ? Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 440),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.near_me_outlined,
                                  size: 46,
                                  color: AppColors.pink,
                                ),
                                const SizedBox(height: 10),
                                LText(
                                  '还没有自定义尾巴样式',
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                LText(
                                  '点击上方「尾巴编辑器」拖拽节点塑形矢量尾巴或制作爱心/星芒串尾，也可以直接导入手绘透明 PNG 尾巴，保存后就能在画布 360° 自由拖拽！',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.muted,
                                    height: 1.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : GridView.builder(
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 288,
                            mainAxisExtent: 228,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 12,
                          ),
                          itemCount: styles.length,
                          itemBuilder: (context, index) {
                            final style = styles[index];
                            final selected = style.id == widget.activeTailId;
                            return Material(
                              color: selected ? AppColors.blush : Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                                side: BorderSide(
                                  color: selected
                                      ? AppColors.pink
                                      : AppColors.line,
                                  width: selected ? 1.8 : 1,
                                ),
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () => Navigator.pop(context, style),
                                child: Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Container(
                                          width: double.infinity,
                                          clipBehavior: Clip.antiAlias,
                                          decoration: BoxDecoration(
                                            color: AppColors.paper,
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color: AppColors.line,
                                            ),
                                          ),
                                          padding: const EdgeInsets.all(6),
                                          child: CustomPaint(
                                            painter: CustomTailPreviewPainter(
                                              tailStyle: style,
                                              strokeColor: AppColors.ink,
                                              fillColor: Colors.white,
                                            ),
                                            child: const SizedBox.expand(),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        style.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: normalizeAppFontStyle(
                                          const TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${style.isImage ? '图片尾巴' : (style.recipe.mode == CustomTailMode.beadChain ? '符号串尾' : '矢量塑形')} · ${style.category}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: AppColors.muted,
                                        ),
                                      ),
                                      if (style.usageGuide.isNotEmpty) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          style.usageGuide,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 10.5,
                                            color: AppColors.ink,
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 2),
                                      Row(
                                        children: [
                                          TextButton(
                                            style: TextButton.styleFrom(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 6,
                                              ),
                                            ),
                                            onPressed: () =>
                                                Navigator.pop(context, style),
                                            child: LText('应用'),
                                          ),
                                          const Spacer(),
                                          IconButton(
                                            visualDensity:
                                                VisualDensity.compact,
                                            tooltip: tr('编辑此尾巴'),
                                            onPressed: () =>
                                                _editExisting(style),
                                            icon: const Icon(
                                              Icons.edit_outlined,
                                              size: 16,
                                            ),
                                          ),
                                          IconButton(
                                            visualDensity:
                                                VisualDensity.compact,
                                            tooltip: tr('导出此尾巴分享'),
                                            onPressed: () =>
                                                _exportStyles([style]),
                                            icon: const Icon(
                                              Icons.ios_share,
                                              size: 16,
                                            ),
                                          ),
                                          IconButton(
                                            visualDensity:
                                                VisualDensity.compact,
                                            tooltip: tr('删除'),
                                            onPressed: () =>
                                                _deleteStyle(style),
                                            icon: const Icon(
                                              Icons.delete_outline,
                                              size: 16,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: LText('完成'),
        ),
      ],
    );
  }
}

Future<CustomTailStyle?> _showTailImageConfiguratorDialog(
  BuildContext context, {
  CustomTailStyle? existing,
  required String initialName,
  required Uint8List imageBytes,
}) async {
  ui.Image? rawDecoded;
  try {
    rawDecoded = await decodeOriginalImage(imageBytes);
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('图片无法解析：$error')),
      );
    }
    return null;
  }
  if (!context.mounted) {
    rawDecoded.dispose();
    return null;
  }

  final ui.Image originalDecoded = rawDecoded;
  var currentDecoded = originalDecoded;
  var currentBytes = imageBytes;
  var imgW = originalDecoded.width;
  var imgH = originalDecoded.height;
  var cutoutApplied = false;
  var bgTolerance = 32;
  var processingImg = false;

  // On brand-new import, automatically remove any solid exterior backdrop +
  // tightly trim excess transparent margins, then suggest Root/Tip anchors!
  ({double rootX, double rootY, double tipX, double tipY})? detectedAnchors;
  if (existing == null) {
    try {
      final processed = await processImportedBubbleImage(
        originalDecoded,
        removeBackground: true,
        bgTolerance: bgTolerance,
        trimTransparent: true,
        trimPadding: 4,
        computeBubbleMetrics: false,
        computeTailAnchors: true,
      );
      detectedAnchors = processed.tailAnchors;
      if (processed.backgroundRemoved || processed.trimmed) {
        final nextImg = await decodeOriginalImage(processed.pngBytes);
        currentDecoded = nextImg;
        currentBytes = processed.pngBytes;
        imgW = processed.width;
        imgH = processed.height;
        cutoutApplied = true;
      }
    } catch (_) {
      // Keep original image gracefully if preprocessing fails.
    }
  }
  if (!context.mounted) {
    if (!identical(currentDecoded, originalDecoded)) currentDecoded.dispose();
    originalDecoded.dispose();
    return null;
  }

  var rootX = existing?.rootAnchorX ?? 0.5;
  var rootY = existing?.rootAnchorY ?? 0.12;
  var tipX = existing?.tipAnchorX ?? 0.5;
  var tipY = existing?.tipAnchorY ?? 0.90;
  if (existing == null) {
    final guess =
        detectedAnchors ?? await detectTailImageAnchors(currentDecoded);
    rootX = guess.rootX;
    rootY = guess.rootY;
    tipX = guess.tipX;
    tipY = guess.tipY;
  }
  if (!context.mounted) {
    if (!identical(currentDecoded, originalDecoded)) currentDecoded.dispose();
    originalDecoded.dispose();
    return null;
  }

  final nameCtrl = TextEditingController(text: initialName);
  final categoryCtrl = TextEditingController(text: existing?.category ?? '自定义');
  final usageCtrl = TextEditingController(text: existing?.usageGuide ?? '');
  final authorCtrl = TextEditingController(text: existing?.author ?? '');
  String? dragging; // 'root' | 'tip'
  var disposed = false;

  void scheduleDisposeImage(ui.Image img) {
    if (identical(img, originalDecoded)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        img.dispose();
      } catch (_) {}
    });
  }

  final route = DialogRoute<CustomTailStyle>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) {
        final viewport = MediaQuery.sizeOf(context);
        final isNarrow = viewport.width < 720;
        final dialogW =
            (viewport.width - (isNarrow ? 24 : 48)).clamp(280.0, 740.0);
        final dialogH =
            (viewport.height - (isNarrow ? 150 : 150)).clamp(300.0, 510.0);

        Future<void> runSmartCutout({int? tolerance}) async {
          if (processingImg) return;
          final tol = tolerance ?? bgTolerance;
          setDialogState(() {
            processingImg = true;
            bgTolerance = tol;
          });
          try {
            final res = await processImportedBubbleImage(
              originalDecoded,
              removeBackground: true,
              bgTolerance: tol,
              trimTransparent: true,
              trimPadding: 4,
              computeBubbleMetrics: false,
              computeTailAnchors: true,
            );
            final nextImg = await decodeOriginalImage(res.pngBytes);
            final guess =
                res.tailAnchors ?? await detectTailImageAnchors(nextImg);
            if (!dialogContext.mounted || disposed) {
              nextImg.dispose();
              return;
            }
            final prev = currentDecoded;
            setDialogState(() {
              currentDecoded = nextImg;
              currentBytes = res.pngBytes;
              imgW = res.width;
              imgH = res.height;
              cutoutApplied = true;
              rootX = guess.rootX;
              rootY = guess.rootY;
              tipX = guess.tipX;
              tipY = guess.tipY;
              processingImg = false;
            });
            scheduleDisposeImage(prev);
          } catch (_) {
            if (dialogContext.mounted && !disposed) {
              setDialogState(() => processingImg = false);
            }
          }
        }

        Future<void> restoreOriginal() async {
          if (processingImg || identical(currentDecoded, originalDecoded)) {
            return;
          }
          setDialogState(() => processingImg = true);
          try {
            final prev = currentDecoded;
            final guess = await detectTailImageAnchors(originalDecoded);
            if (!dialogContext.mounted || disposed) return;
            setDialogState(() {
              currentDecoded = originalDecoded;
              currentBytes = imageBytes;
              imgW = originalDecoded.width;
              imgH = originalDecoded.height;
              rootX = guess.rootX;
              rootY = guess.rootY;
              tipX = guess.tipX;
              tipY = guess.tipY;
              cutoutApplied = false;
            });
            scheduleDisposeImage(prev);
          } finally {
            if (dialogContext.mounted && !disposed) {
              setDialogState(() => processingImg = false);
            }
          }
        }

        return PopScope(
          canPop: !processingImg,
          child: AlertDialog(
          insetPadding: isNarrow
              ? const EdgeInsets.symmetric(horizontal: 12, vertical: 16)
              : const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          title: LText(
            existing == null ? '导入图片尾巴（自动去底 · 直拖定锚点）' : '编辑图片尾巴锚点',
          ),
          content: SizedBox(
            width: dialogW,
            height: dialogH,
            child: Builder(
              builder: (context) {
                final leftPane = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                        Row(
                          children: [
                            Expanded(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xfff0f9ff),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: const Color(0xffbae6fd),
                                  ),
                                ),
                                child: const Text(
                                  '拖拽锚点：绿点 = 接气泡根部 · 青菱形 = 尾巴尖端',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: Color(0xff0369a1),
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Tooltip(
                              message: tr('将根部绿点与尖端青菱形互换方向'),
                              child: OutlinedButton.icon(
                                key: const ValueKey('custom-tail-swap-anchors'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 4,
                                  ),
                                ),
                                onPressed: () => setDialogState(() {
                                  final tx = rootX;
                                  final ty = rootY;
                                  rootX = tipX;
                                  rootY = tipY;
                                  tipX = tx;
                                  tipY = ty;
                                }),
                                icon: const Icon(Icons.swap_vert, size: 14),
                                label: LText(
                                  '互换根尖',
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Tooltip(
                              message: tr('自动抠除外部白底/纯色背景并裁掉多余透明边距'),
                              child: FilledButton.tonalIcon(
                                key: const ValueKey('custom-tail-smart-cutout'),
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                ),
                                onPressed: processingImg
                                    ? null
                                    : () => runSmartCutout(),
                                icon: const Icon(
                                  Icons.content_cut_outlined,
                                  size: 14,
                                ),
                                label: LText(
                                  processingImg ? '处理中…' : '一键抠底裁边',
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                            ),
                            if (cutoutApplied)
                              OutlinedButton.icon(
                                key: const ValueKey(
                                  'custom-tail-restore-original',
                                ),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                ),
                                onPressed:
                                    processingImg ? null : restoreOriginal,
                                icon: const Icon(Icons.undo, size: 14),
                                label: LText(
                                  '还原原图',
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                            SizedBox(
                              width: 155,
                              child: Row(
                                children: [
                                  const Text(
                                    '容差',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: AppColors.muted,
                                    ),
                                  ),
                                  Expanded(
                                    child: SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        trackHeight: 2.5,
                                        thumbShape: const RoundSliderThumbShape(
                                          enabledThumbRadius: 5.5,
                                        ),
                                      ),
                                      child: Slider(
                                        value: bgTolerance.toDouble(),
                                        min: 8,
                                        max: 96,
                                        onChanged: processingImg
                                            ? null
                                            : (v) => setDialogState(
                                                  () => bgTolerance = v.round(),
                                                ),
                                        onChangeEnd: processingImg
                                            ? null
                                            : (v) => runSmartCutout(
                                                  tolerance: v.round(),
                                                ),
                                      ),
                                    ),
                                  ),
                                  Text(
                                    '$bgTolerance',
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      color: AppColors.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Expanded(
                          child: Container(
                            decoration: BoxDecoration(
                              color: AppColors.canvas,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: AppColors.line),
                            ),
                            padding: const EdgeInsets.all(12),
                            child: LayoutBuilder(
                              builder: (context, box) {
                                final ratio = imgW / math.max(1, imgH);
                                var drawW = box.maxWidth;
                                var drawH = drawW / ratio;
                                if (drawH > box.maxHeight) {
                                  drawH = box.maxHeight;
                                  drawW = drawH * ratio;
                                }
                                final dst = Rect.fromCenter(
                                  center: Offset(
                                    box.maxWidth / 2,
                                    box.maxHeight / 2,
                                  ),
                                  width: drawW,
                                  height: drawH,
                                );
                                Offset anchorPos(double nx, double ny) =>
                                    Offset(
                                      dst.left + dst.width * nx,
                                      dst.top + dst.height * ny,
                                    );
                                return MouseRegion(
                                  cursor: dragging != null
                                      ? SystemMouseCursors.grabbing
                                      : SystemMouseCursors.grab,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onPanStart: (d) {
                                      final rPt = anchorPos(rootX, rootY);
                                      final tPt = anchorPos(tipX, tipY);
                                      final dr =
                                          (d.localPosition - rPt).distance;
                                      final dt =
                                          (d.localPosition - tPt).distance;
                                      if (dr <= 24 || dt <= 24) {
                                        setDialogState(
                                          () =>
                                              dragging = dr <= dt ? 'root' : 'tip',
                                        );
                                      }
                                    },
                                    onPanUpdate: (d) {
                                      if (dragging == null) return;
                                      final nx =
                                          ((d.localPosition.dx - dst.left) /
                                                  math.max(1.0, dst.width))
                                              .clamp(0.0, 1.0);
                                      final ny =
                                          ((d.localPosition.dy - dst.top) /
                                                  math.max(1.0, dst.height))
                                              .clamp(0.0, 1.0);
                                      setDialogState(() {
                                        if (dragging == 'root') {
                                          rootX = nx;
                                          rootY = ny;
                                        } else {
                                          tipX = nx;
                                          tipY = ny;
                                        }
                                      });
                                    },
                                    onPanEnd: (_) =>
                                        setDialogState(() => dragging = null),
                                    onPanCancel: () =>
                                        setDialogState(() => dragging = null),
                                    child: CustomPaint(
                                      painter: _TailImageAnchorPainter(
                                        image: currentDecoded,
                                        dst: dst,
                                        rootPos: anchorPos(rootX, rootY),
                                        tipPos: anchorPos(tipX, tipY),
                                      ),
                                      child: const SizedBox.expand(),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    );
                final rightPane = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                          LText(
                            '实时挂接气泡效果',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: AppColors.muted,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Container(
                            width: double.infinity,
                            height: 118,
                            decoration: BoxDecoration(
                              color: AppColors.paper,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: AppColors.line),
                            ),
                            child: CustomPaint(
                              painter: _TailBubbleLivePreviewPainter(
                                image: currentDecoded,
                                rootX: rootX,
                                rootY: rootY,
                                tipX: tipX,
                                tipY: tipY,
                              ),
                              child: const SizedBox.expand(),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: nameCtrl,
                            contextMenuBuilder: buildAppTextContextMenu,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: tr('尾巴名称（必填）'),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: categoryCtrl,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: tr('分类'),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: authorCtrl,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: tr('作者（可选）'),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: usageCtrl,
                            maxLines: 2,
                            contextMenuBuilder: buildAppTextContextMenu,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: tr('什么情况下使用（会同步给 AI/MCP）'),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '尺寸：$imgW × $imgH px · ${(currentBytes.length / 1024).toStringAsFixed(1)} KB'
                            '${cutoutApplied ? '（已智能去底裁边）' : ''}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.muted,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            '根部：(${(rootX * 100).round()}%, ${(rootY * 100).round()}%)  ·  '
                            '尖端：(${(tipX * 100).round()}%, ${(tipY * 100).round()}%)',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.ink,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            '保存后可应用到任意内置或自定义气泡框，支持画布「调尾巴模式」360° 自由旋转、拉长和调宽。',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: AppColors.muted,
                              height: 1.4,
                            ),
                          ),
                        ],
                      );
                if (isNarrow) {
                  return SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(height: 290, child: leftPane),
                        const Divider(height: 20),
                        rightPane,
                      ],
                    ),
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 11, child: leftPane),
                    const SizedBox(width: 16),
                    Expanded(
                      flex: 9,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.only(top: 2),
                        child: rightPane,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: processingImg
                  ? null
                  : () => Navigator.pop(dialogContext),
              child: LText('取消'),
            ),
            FilledButton(
              onPressed: processingImg
                  ? null
                  : () {
                      final name = nameCtrl.text.trim();
                      if (name.isEmpty) {
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          SnackBar(content: LText('请先填写尾巴名称')),
                        );
                        return;
                      }
                      final dx = tipX - rootX;
                      final dy = tipY - rootY;
                      final sep = math.sqrt(dx * dx + dy * dy);
                      final anchorPx = imageTailAnchorPixelDistance(
                        imageWidth: imgW,
                        imageHeight: imgH,
                        rootX: rootX,
                        rootY: rootY,
                        tipX: tipX,
                        tipY: tipY,
                      );
                      if (sep < 0.05 || anchorPx < kMinImageTailAnchorPixels) {
                        ScaffoldMessenger.of(dialogContext).showSnackBar(
                          SnackBar(
                            content: Text(
                              '尾根与尾尖锚点距离过近（当前 ${anchorPx.toStringAsFixed(1)}px，需至少 ${kMinImageTailAnchorPixels.toStringAsFixed(0)}px），请拉开距离再保存',
                            ),
                          ),
                        );
                        return;
                      }
                      Navigator.pop(
                        dialogContext,
                        CustomTailStyle(
                          id: existing?.id ?? newCustomTailStyleId(name),
                          name: name,
                          kind: CustomTailKind.image,
                          category: categoryCtrl.text.trim().isEmpty
                              ? '自定义'
                              : categoryCtrl.text.trim(),
                          author: authorCtrl.text.trim(),
                          usageGuide: usageCtrl.text.trim(),
                          imageBytes: currentBytes,
                          imageWidth: imgW,
                          imageHeight: imgH,
                          rootAnchorX: rootX,
                          rootAnchorY: rootY,
                          tipAnchorX: tipX,
                          tipAnchorY: tipY,
                          createdAt:
                              existing?.createdAt ?? DateTime.now().toUtc(),
                        ),
                      );
                    },
              child: LText(existing == null ? '保存并应用' : '保存修改'),
            ),
          ],
        ),
        );
      },
    ),
  );
  unawaited(route.completed.then((_) {
    disposed = true;
    if (!identical(currentDecoded, originalDecoded)) {
      currentDecoded.dispose();
    }
    originalDecoded.dispose();
    nameCtrl.dispose();
    categoryCtrl.dispose();
    usageCtrl.dispose();
    authorCtrl.dispose();
  }));
  return Navigator.of(context, rootNavigator: true).push<CustomTailStyle>(route);
}

class _TailBubbleLivePreviewPainter extends CustomPainter {
  const _TailBubbleLivePreviewPainter({
    required this.image,
    required this.rootX,
    required this.rootY,
    required this.tipX,
    required this.tipY,
  });

  final ui.Image image;
  final double rootX;
  final double rootY;
  final double tipX;
  final double tipY;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final bubbleRect = Rect.fromCenter(
      center: Offset(size.width * 0.48, size.height * 0.34),
      width: math.min(size.width * 0.66, 156.0),
      height: math.min(size.height * 0.42, 48.0),
    );
    final basePt = Offset(
      bubbleRect.center.dx + bubbleRect.width * 0.16,
      bubbleRect.bottom - 2.0,
    );
    final tipPt = Offset(
      bubbleRect.center.dx + bubbleRect.width * 0.34,
      math.min(size.height - 10.0, bubbleRect.bottom + 42.0),
    );

    paintTransformedImageTail(
      canvas,
      image,
      rootAnchorX: rootX,
      rootAnchorY: rootY,
      tipAnchorX: tipX,
      tipAnchorY: tipY,
      anchorOrigin: basePt,
      tipPoint: tipPt,
      filterQuality: FilterQuality.medium,
    );

    canvas.drawOval(
      bubbleRect,
      Paint()
        ..color = Colors.white
        ..isAntiAlias = true,
    );
    canvas.drawOval(
      bubbleRect,
      Paint()
        ..color = const Color(0xff17181b)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..isAntiAlias = true,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TailBubbleLivePreviewPainter oldDelegate) =>
      !identical(image, oldDelegate.image) ||
      rootX != oldDelegate.rootX ||
      rootY != oldDelegate.rootY ||
      tipX != oldDelegate.tipX ||
      tipY != oldDelegate.tipY;
}

class _TailImageAnchorPainter extends CustomPainter {
  const _TailImageAnchorPainter({
    required this.image,
    required this.dst,
    required this.rootPos,
    required this.tipPos,
  });

  final ui.Image image;
  final Rect dst;
  final Offset rootPos;
  final Offset tipPos;

  @override
  void paint(Canvas canvas, Size size) {
    const cell = 12.0;
    final light = Paint()..color = const Color(0xfff5f6f8);
    final dark = Paint()..color = const Color(0xffe4e7ec);
    canvas.drawRect(Offset.zero & size, light);
    final checker = Path();
    for (var y = 0.0; y < size.height; y += cell) {
      final rowOdd = (y ~/ cell).isOdd;
      final rh = math.min(cell, size.height - y);
      for (var x = rowOdd ? 0.0 : cell; x < size.width; x += cell * 2) {
        checker.addRect(Rect.fromLTWH(x, y, math.min(cell, size.width - x), rh));
      }
    }
    canvas.drawPath(checker, dark);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      dst,
      Paint()..filterQuality = FilterQuality.medium,
    );

    // Connect root -> tip with dashed direction line
    final vec = tipPos - rootPos;
    final len = vec.distance;
    if (len > 2) {
      final u = vec / len;
      final linePaint = Paint()
        ..color = const Color(0xff0284c7).withValues(alpha: 0.75)
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round;
      var d = 0.0;
      while (d < len) {
        canvas.drawLine(
          rootPos + u * d,
          rootPos + u * math.min(len, d + 6),
          linePaint,
        );
        d += 10;
      }
    }

    // Green root circle
    canvas.drawCircle(rootPos, 8.0, Paint()..color = Colors.white);
    canvas.drawCircle(
      rootPos,
      8.0,
      Paint()
        ..color = const Color(0xff16a34a)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6,
    );
    canvas.drawCircle(rootPos, 3.2, Paint()..color = const Color(0xff16a34a));

    // Cyan tip diamond
    const s = 8.5;
    final diamond = Path()
      ..moveTo(tipPos.dx, tipPos.dy - s)
      ..lineTo(tipPos.dx + s, tipPos.dy)
      ..lineTo(tipPos.dx, tipPos.dy + s)
      ..lineTo(tipPos.dx - s, tipPos.dy)
      ..close();
    canvas.drawPath(diamond, Paint()..color = const Color(0xff0284c7));
    canvas.drawPath(
      diamond,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );
  }

  @override
  bool shouldRepaint(covariant _TailImageAnchorPainter oldDelegate) =>
      !identical(image, oldDelegate.image) ||
      dst != oldDelegate.dst ||
      rootPos != oldDelegate.rootPos ||
      tipPos != oldDelegate.tipPos;
}
