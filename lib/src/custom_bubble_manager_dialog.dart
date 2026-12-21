import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_localization.dart';
import 'app_theme.dart';
import 'bubble_combo_tail_section.dart';
import 'bubble_frame_editor_dialog.dart';
import 'bubble_painter.dart';
import 'custom_bubble_library.dart';
import 'custom_tail_library.dart';
import 'file_gateway.dart';
import 'image_decoder.dart';
import 'interactive_bubble_guide.dart';
import 'models.dart';
import 'text_context_menu.dart';

/// Full management dialog for user-imported custom bubble styles:
/// - Import transparent PNG/WebP with live 9-slice + text safe area configurator
/// - Import shared `.bcs-bubble.json` / `.bcs-bubbles.json` packs
/// - Export single style or multi-style packs to share with other users
/// - View & copy the official import specification and JSON template
Future<CustomBubbleStyle?> showCustomBubbleManagerDialog(
  BuildContext context, {
  String? activeStyleId,
}) async {
  await CustomBubbleLibrary.instance.ensureLoaded();
  await CustomTailLibrary.instance.ensureLoaded();
  if (!context.mounted) return null;
  return showDialog<CustomBubbleStyle>(
    context: context,
    builder: (dialogContext) => _CustomBubbleManagerDialog(
      activeStyleId: activeStyleId,
    ),
  );
}

class _CustomBubbleManagerDialog extends StatefulWidget {
  const _CustomBubbleManagerDialog({this.activeStyleId});

  final String? activeStyleId;

  @override
  State<_CustomBubbleManagerDialog> createState() =>
      _CustomBubbleManagerDialogState();
}

class _CustomBubbleManagerDialogState
    extends State<_CustomBubbleManagerDialog> {
  bool _busy = false;
  String? _statusMessage;

  void _toast(String message) {
    if (!mounted) return;
    setState(() => _statusMessage = message);
  }

  Future<void> _importFromImage() async {
    final files = await pickImageFiles(allowMultiple: false);
    if (files == null || files.isEmpty || !mounted) return;
    final file = files.first;
    final baseName = file.name.replaceFirst(RegExp(r'\.[^.]+$'), '').trim();
    final configured = await _showBubbleConfiguratorDialog(
      context,
      initialName: baseName.isEmpty ? '我的自定义气泡' : baseName,
      imageBytes: file.bytes,
    );
    if (configured == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await CustomBubbleLibrary.instance.upsert(configured);
      _toast('已导入自定义气泡「${configured.name}」');
    } catch (error) {
      _toast('导入失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openFrameEditor({CustomBubbleStyle? existing}) async {
    final saved = await showBubbleFrameEditorDialog(
      context,
      existing: existing,
    );
    if (saved == null || !mounted) return;
    _toast(existing == null
        ? '已用气泡框编辑器创建「${saved.name}」'
        : '已更新「${saved.name}」');
  }

  Future<void> _editExisting(CustomBubbleStyle style) async {
    if (style.editorRecipe != null) {
      await _openFrameEditor(existing: style);
      return;
    }
    final updated = await _showBubbleConfiguratorDialog(
      context,
      existing: style,
      initialName: style.name,
      imageBytes: style.bytes,
    );
    if (updated == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await CustomBubbleLibrary.instance.upsert(updated);
      _toast('已更新「${updated.name}」配置');
    } catch (error) {
      _toast('更新失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importPack() async {
    final opened = await openCustomBubblePackFile();
    if (opened == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final raw = utf8.decode(opened.bytes);
      final bundle = decodeCustomBubbleShareBundle(raw);
      final saved =
          await CustomBubbleLibrary.instance.importShareBundleAtomic(bundle);
      final tailNote = bundle.bundledTails.isNotEmpty
          ? '（含 ${bundle.bundledTails.length} 款配套自定义尾巴）'
          : '';
      _toast('已从分享包导入 ${saved.length} 款自定义气泡组合$tailNote');
    } catch (error) {
      _toast('分享包导入失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportStyles(List<CustomBubbleStyle> styles) async {
    if (styles.isEmpty) return;
    final packName = styles.length == 1
        ? styles.first.name
        : '浪白自定义气泡包（${styles.length}款）';
    final jsonText = encodeCustomBubbleShareBundle(
      styles,
      bundleName: styles.length == 1 ? null : packName,
      author: styles.length == 1 ? styles.first.author : '',
    );
    final saved = await saveBinaryFile(
      title: tr('导出自定义气泡分享包'),
      fileName: customBubbleShareFileName(styles),
      bytes: Uint8List.fromList(utf8.encode(jsonText)),
      kind: 'bubble-pack',
    );
    if (saved != null && mounted) {
      _toast('已导出分享包（共 ${styles.length} 款），可直接发给其他用户导入');
    }
  }

  Future<void> _deleteStyle(CustomBubbleStyle style) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: LText('删除自定义气泡？'),
        content: Text('确定删除「${style.name}」吗？（已保存的工程仍内嵌备份副本，不会损坏旧工程）'),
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
    await CustomBubbleLibrary.instance.remove(style.id);
    _toast('已删除「${style.name}」');
  }

  Future<void> _showImportSpecDialog() async {
    final spec = customBubbleImportSpecMarkdown();
    final template = const JsonEncoder.withIndent('  ').convert({
      'format': customBubblePackFormat,
      'schemaVersion': customBubbleSchemaVersion,
      'packName': '示例自定义气泡包',
      'author': '你的署名',
      'styles': [
        {
          'id': 'cb_example_01',
          'name': '示例花边气泡',
          'category': '自定义',
          'author': '你的署名',
          'description': '透明背景 PNG，推荐九宫格缩放',
          'imageMime': 'image/png',
          'imageBase64': '<此处填写透明 PNG 的 Base64>',
          'imageWidth': 640,
          'imageHeight': 360,
          'scaleMode': 'nineSlice',
          'sliceLeft': 0.25,
          'sliceRight': 0.25,
          'sliceTop': 0.25,
          'sliceBottom': 0.25,
          'textInsetLeft': 0.14,
          'textInsetRight': 0.14,
          'textInsetTop': 0.16,
          'textInsetBottom': 0.16,
          'supportsTail': true,
        },
      ],
    });
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.menu_book_outlined, color: AppColors.pink),
            const SizedBox(width: 8),
            Expanded(child: LText('自定义气泡导入与分享规范')),
          ],
        ),
        content: SizedBox(
          width: (MediaQuery.sizeOf(c).width - 64).clamp(280.0, 620.0),
          height: (MediaQuery.sizeOf(c).height - 200).clamp(220.0, 460.0),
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
              await Clipboard.setData(ClipboardData(text: template));
              if (c.mounted) {
                ScaffoldMessenger.of(c).showSnackBar(
                  const SnackBar(
                    content: Text('已复制标准 JSON 分享包模板'),
                    duration: Duration(milliseconds: 1100),
                  ),
                );
              }
            },
            icon: const Icon(Icons.code, size: 16),
            label: LText('复制 JSON 模板'),
          ),
          OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: spec));
              if (c.mounted) {
                ScaffoldMessenger.of(c).showSnackBar(
                  const SnackBar(
                    content: Text('已复制完整导入规范'),
                    duration: Duration(milliseconds: 1100),
                  ),
                );
              }
            },
            icon: const Icon(Icons.copy, size: 16),
            label: LText('复制规范全文'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c),
            child: LText('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    final width = (viewport.width - 48).clamp(340.0, 820.0);
    final height = (viewport.height - 140).clamp(360.0, 640.0);

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      title: Row(
        children: [
          const Icon(Icons.auto_awesome_mosaic_outlined, color: AppColors.pink),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LText(
                  '气泡样式工作室',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                ),
                LText(
                  '可视化画框 · 透明图直拖安全区 · 打包分享给其他用户',
                  style: const TextStyle(fontSize: 11, color: AppColors.muted),
                ),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: _showImportSpecDialog,
            icon: const Icon(Icons.help_outline, size: 16),
            label: LText('导入规范'),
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
        child: ValueListenableBuilder<int>(
          valueListenable: CustomBubbleLibrary.instance.revision,
          builder: (context, _, __) {
            final styles = CustomBubbleLibrary.instance.styles;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('custom-bubble-open-frame-editor'),
                      onPressed: _busy ? null : () => _openFrameEditor(),
                      icon: const Icon(Icons.draw_outlined, size: 18),
                      label: LText('气泡组合编辑器（新建）'),
                    ),
                    FilledButton.tonalIcon(
                      key: const ValueKey('custom-bubble-import-image'),
                      onPressed: _busy ? null : _importFromImage,
                      icon: const Icon(Icons.add_photo_alternate_outlined,
                          size: 18),
                      label: LText('导入透明图片'),
                    ),
                    FilledButton.tonalIcon(
                      key: const ValueKey('custom-bubble-import-pack'),
                      onPressed: _busy ? null : _importPack,
                      icon: const Icon(Icons.file_upload_outlined, size: 18),
                      label: LText('导入分享包 (.json)'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('custom-bubble-export-all'),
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
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
                                  Icons.bubble_chart_outlined,
                                  size: 46,
                                  color: AppColors.pink,
                                ),
                                const SizedBox(height: 10),
                                LText(
                                  '还没有自定义气泡样式',
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                LText(
                                  '导入任意透明背景 PNG/WebP 即可用九宫格可视化配置文字安全区；也可导入他人分享的 .bcs-bubble.json 气泡包。',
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
                              SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 288,
                            mainAxisExtent: 242,
                            crossAxisSpacing: 12,
                            mainAxisSpacing: 12,
                          ),
                          itemCount: styles.length,
                          itemBuilder: (context, index) {
                            final style = styles[index];
                            final selected = style.id == widget.activeStyleId;
                            final boundTailName =
                                style.defaultCustomTailStyleId != null
                                    ? CustomTailLibrary.instance
                                        .styleFor(
                                          style.defaultCustomTailStyleId,
                                        )
                                        ?.name
                                    : null;
                            final comboBadge = style.comboSummaryLabel(
                              customTailName: boundTailName,
                            );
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
                                                color: AppColors.line),
                                          ),
                                          padding: const EdgeInsets.all(6),
                                          child: ValueListenableBuilder<int>(
                                            valueListenable: CustomTailLibrary
                                                .instance.revision,
                                            builder: (context, _, __) =>
                                                CustomPaint(
                                              painter:
                                                  BubbleShapePreviewPainter(
                                                shape: BubbleShape.custom,
                                                customBubbleStyleId: style.id,
                                                strokeColor: AppColors.ink,
                                                fillColor: Colors.white,
                                              ),
                                              child: const SizedBox.expand(),
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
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
                                          ),
                                          const SizedBox(width: 4),
                                          Flexible(
                                            flex: 0,
                                            child: ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                maxWidth: 92,
                                              ),
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 6,
                                                  vertical: 1.5,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: style.supportsTail
                                                      ? AppColors.blush
                                                      : const Color(0xfff1f5f9),
                                                  borderRadius:
                                                      BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  comboBadge,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 9.5,
                                                    fontWeight: FontWeight.w700,
                                                    color: style.supportsTail
                                                        ? AppColors.pink
                                                        : AppColors.muted,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${style.scaleMode == CustomBubbleScaleMode.nineSlice ? '九宫格' : '拉伸'} · '
                                        '${style.category}${style.author.isNotEmpty ? ' · ${style.author}' : ''}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: AppColors.muted,
                                        ),
                                      ),
                                      if (style.effectiveUsageGuide.isNotEmpty) ...[
                                        const SizedBox(height: 3),
                                        Text(
                                          style.effectiveUsageGuide,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 10.5,
                                            color: AppColors.ink,
                                            height: 1.25,
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 4),
                                      Row(
                                        children: [
                                          TextButton(
                                            style: TextButton.styleFrom(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 6),
                                            ),
                                            onPressed: () =>
                                                Navigator.pop(context, style),
                                            child: LText('应用'),
                                          ),
                                          const Spacer(),
                                          IconButton(
                                            visualDensity:
                                                VisualDensity.compact,
                                            tooltip: tr('调整九宫格与安全区'),
                                            onPressed: () =>
                                                _editExisting(style),
                                            icon: const Icon(Icons.tune,
                                                size: 16),
                                          ),
                                          IconButton(
                                            visualDensity:
                                                VisualDensity.compact,
                                            tooltip: tr('导出此样式分享'),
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

/// Public entrypoint to edit an existing imported-image custom bubble without
/// overwriting its PNG artwork via the vector BubbleFrameEditorDialog.
Future<CustomBubbleStyle?> showEditCustomBubbleImageDialog(
  BuildContext context,
  CustomBubbleStyle existing,
) async {
  final updated = await _showBubbleConfiguratorDialog(
    context,
    existing: existing,
    initialName: existing.name,
    imageBytes: existing.bytes,
  );
  if (updated == null) return null;
  return CustomBubbleLibrary.instance.upsert(updated);
}

Future<CustomBubbleStyle?> _showBubbleConfiguratorDialog(
  BuildContext context, {
  CustomBubbleStyle? existing,
  required String initialName,
  required Uint8List imageBytes,
}) async {
  await CustomTailLibrary.instance.ensureLoaded();
  if (!context.mounted) return null;
  ui.Image? rawDecoded;
  try {
    rawDecoded = await decodeOriginalImage(imageBytes);
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('图片无法解析，请确认是有效的 PNG/WebP：$error')),
      );
    }
    return null;
  }
  final ui.Image originalDecoded = rawDecoded;
  if (!context.mounted) {
    originalDecoded.dispose();
    return null;
  }
  var currentBytes = imageBytes;
  var currentDecoded = originalDecoded;
  var imgWidth = originalDecoded.width;
  var imgHeight = originalDecoded.height;
  final autoMetrics = existing == null
      ? await detectAutoBubbleGuideMetrics(originalDecoded)
      : BubbleGuideMetrics(
          sliceLeft: existing.sliceLeft,
          sliceRight: existing.sliceRight,
          sliceTop: existing.sliceTop,
          sliceBottom: existing.sliceBottom,
          insetLeft: existing.textInsetLeft,
          insetRight: existing.textInsetRight,
          insetTop: existing.textInsetTop,
          insetBottom: existing.textInsetBottom,
        );
  if (!context.mounted) {
    originalDecoded.dispose();
    return null;
  }
  final nameCtrl = TextEditingController(text: initialName);
  final categoryCtrl =
      TextEditingController(text: existing?.category ?? '自定义');
  final authorCtrl = TextEditingController(text: existing?.author ?? '');
  final initialGuideText = existing?.effectiveUsageGuide ?? '';
  final descCtrl = TextEditingController(text: initialGuideText);

  var scaleMode = existing?.scaleMode ?? CustomBubbleScaleMode.nineSlice;
  var metrics = autoMetrics;
  var tailCombo = BubbleTailComboConfig(
    supportsTail: existing?.supportsTail ?? false,
    tailStyle: existing?.defaultTailStyle ?? TailStyle.curved,
    customTailStyleId: existing?.defaultCustomTailStyleId,
    tailLength: existing?.defaultTailLength ?? TextStyleLimits.defaultTailLength,
    tailBend: existing?.defaultTailBend ?? TextStyleLimits.defaultTailBend,
    tailWidth: existing?.defaultTailWidth ?? TextStyleLimits.defaultTailWidth,
  );
  var allowAiUse = existing?.allowAiUse ?? true;
  var showGuides = true;
  var processingImg = false;
  var disposed = false;

  void scheduleDisposeImage(ui.Image img) {
    if (identical(img, originalDecoded)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        img.dispose();
      } catch (_) {}
    });
  }

  final route = DialogRoute<CustomBubbleStyle>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) {
        Widget miniSlider(
          String label,
          double value,
          double min,
          double max,
          ValueChanged<double> changed,
        ) =>
            Row(
              children: [
                SizedBox(
                  width: 68,
                  child: Text(label, style: const TextStyle(fontSize: 11.5)),
                ),
                Expanded(
                  child: Slider(
                    value: value.clamp(min, max),
                    min: min,
                    max: max,
                    onChanged: changed,
                  ),
                ),
                SizedBox(
                  width: 38,
                  child: Text(
                    '${(value * 100).round()}%',
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            );

        final viewport = MediaQuery.sizeOf(context);
        final isNarrow = viewport.width < 720;
        final dialogW =
            (viewport.width - (isNarrow ? 24 : 48)).clamp(280.0, 820.0);
        final dialogH =
            (viewport.height - (isNarrow ? 150 : 130)).clamp(320.0, 580.0);

        return PopScope(
          canPop: !processingImg,
          child: AlertDialog(
          insetPadding: isNarrow
              ? const EdgeInsets.symmetric(horizontal: 12, vertical: 16)
              : const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
          title: Row(
            children: [
              const Icon(
                Icons.crop_free_outlined,
                color: AppColors.pink,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: LText(
                  existing == null ? '导入透明图片气泡（直拖配置）' : '编辑自定义气泡参数',
                  style: TextStyle(
                    fontSize: isNarrow ? 15 : 17,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              IconButton(
                onPressed: processingImg
                    ? null
                    : () => Navigator.pop(dialogContext),
                tooltip: tr('关闭'),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          content: SizedBox(
            width: dialogW,
            height: dialogH,
            child: Builder(
              builder: (context) {
                final leftPane = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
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
                            '直接拖拽：蓝框8点/内部移动文字区 · 粉线拖九宫格',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: Color(0xff0369a1),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Tooltip(
                          message: tr('自动抠除外部纯色底并紧裁透明边距、重新贴合文字安全区'),
                          child: OutlinedButton.icon(
                            key: const ValueKey('custom-bubble-smart-cutout'),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                            ),
                            onPressed: processingImg
                                ? null
                                : () async {
                                    setDialogState(() => processingImg = true);
                                    try {
                                      final res =
                                          await processImportedBubbleImage(
                                        originalDecoded,
                                        removeBackground: true,
                                        trimTransparent: true,
                                      );
                                      final nextImg = await decodeOriginalImage(
                                        res.pngBytes,
                                      );
                                      if (!dialogContext.mounted || disposed) {
                                        nextImg.dispose();
                                        return;
                                      }
                                      final old = currentDecoded;
                                      setDialogState(() {
                                        currentDecoded = nextImg;
                                        currentBytes = res.pngBytes;
                                        imgWidth = res.width;
                                        imgHeight = res.height;
                                        metrics = res.metrics;
                                        processingImg = false;
                                      });
                                      scheduleDisposeImage(old);
                                    } catch (_) {
                                      if (dialogContext.mounted && !disposed) {
                                        setDialogState(
                                            () => processingImg = false);
                                      }
                                    }
                                  },
                            icon: const Icon(
                              Icons.content_cut_outlined,
                              size: 13.5,
                            ),
                            label: LText(
                              '抠底裁边',
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                        if (!identical(currentDecoded, originalDecoded))
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                            ),
                            onPressed: processingImg
                                ? null
                                : () async {
                                    if (processingImg ||
                                        identical(
                                            currentDecoded, originalDecoded)) {
                                      return;
                                    }
                                    setDialogState(() => processingImg = true);
                                    try {
                                      final old = currentDecoded;
                                      final restoredMetrics =
                                          await detectAutoBubbleGuideMetrics(
                                        originalDecoded,
                                      );
                                      if (!dialogContext.mounted || disposed) {
                                        return;
                                      }
                                      setDialogState(() {
                                        currentDecoded = originalDecoded;
                                        currentBytes = imageBytes;
                                        imgWidth = originalDecoded.width;
                                        imgHeight = originalDecoded.height;
                                        metrics = restoredMetrics;
                                      });
                                      scheduleDisposeImage(old);
                                    } finally {
                                      if (dialogContext.mounted && !disposed) {
                                        setDialogState(
                                            () => processingImg = false);
                                      }
                                    }
                                  },
                            icon: const Icon(Icons.restore, size: 13.5),
                            label: LText(
                              '还原原图',
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        Tooltip(
                          message: tr('自动分析透明边缘与留白内腔，一键贴合安全区'),
                          child: OutlinedButton.icon(
                            key: const ValueKey('custom-bubble-auto-detect'),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                            ),
                            onPressed: processingImg
                                ? null
                                : () async {
                                    setDialogState(() => processingImg = true);
                                    try {
                                      final detected =
                                          await detectAutoBubbleGuideMetrics(
                                        currentDecoded,
                                      );
                                      if (!dialogContext.mounted || disposed) {
                                        return;
                                      }
                                      setDialogState(() {
                                        metrics = detected;
                                        processingImg = false;
                                      });
                                    } catch (_) {
                                      if (dialogContext.mounted && !disposed) {
                                        setDialogState(
                                            () => processingImg = false);
                                      }
                                    }
                                  },
                            icon: const Icon(Icons.auto_fix_high, size: 14),
                            label: LText(
                              '自动贴合',
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                      ],
                    ),
                        const SizedBox(height: 8),
                        Expanded(
                          child: Container(
                            decoration: BoxDecoration(
                              color: AppColors.canvas,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: AppColors.line),
                            ),
                            padding: const EdgeInsets.all(14),
                            child: LayoutBuilder(
                              builder: (context, box) {
                                final ratio = currentDecoded.width /
                                    math.max(1, currentDecoded.height);
                                final bottomReserve =
                                    tailCombo.supportsTail ? 56.0 : 0.0;
                                final availH = math.max(
                                  40.0,
                                  box.maxHeight - bottomReserve,
                                );
                                var drawW = box.maxWidth;
                                var drawH = drawW / ratio;
                                if (drawH > availH) {
                                  drawH = availH;
                                  drawW = drawH * ratio;
                                }
                                final dst = Rect.fromCenter(
                                  center: Offset(
                                    box.maxWidth / 2,
                                    availH / 2,
                                  ),
                                  width: drawW,
                                  height: drawH,
                                );
                                return Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    CustomPaint(
                                      painter: _CheckerboardImagePainter(
                                        image: currentDecoded,
                                        destination: dst,
                                        tailCombo: tailCombo,
                                      ),
                                      child: const SizedBox.expand(),
                                    ),
                                    InteractiveBubbleGuideOverlay(
                                      contentRect: dst,
                                      metrics: metrics,
                                      showGuides: showGuides,
                                      showNineSlice: scaleMode ==
                                          CustomBubbleScaleMode.nineSlice,
                                      showSampleText: true,
                                      sampleText:
                                          '${nameCtrl.text.trim().isEmpty ? '文字安全区预览' : nameCtrl.text.trim()}\n直接拖蓝框调大小',
                                      onChanged: (next) => setDialogState(
                                        () => metrics = next,
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '原图：$imgWidth × $imgHeight px · ${(currentBytes.length / 1024).toStringAsFixed(1)} KB',
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppColors.muted,
                              ),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 6),
                              ),
                              onPressed: () => setDialogState(
                                () => showGuides = !showGuides,
                              ),
                              child: Text(
                                showGuides ? '隐藏参考线' : '显示参考线',
                                style: const TextStyle(fontSize: 11),
                              ),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 6),
                              ),
                              onPressed: () => setDialogState(
                                () => metrics = const BubbleGuideMetrics(),
                              ),
                              child: LText(
                                '重置框线',
                                style: const TextStyle(fontSize: 11),
                              ),
                            ),
                          ],
                        ),
                      ],
                    );
                final rightPane = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                          TextField(
                            controller: nameCtrl,
                            contextMenuBuilder: buildAppTextContextMenu,
                            onChanged: (_) => setDialogState(() {}),
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: tr('气泡名称（必填）'),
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
                            controller: descCtrl,
                            maxLines: 2,
                            contextMenuBuilder: buildAppTextContextMenu,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: tr('什么情况下使用（简介，会同步给 AI）'),
                              hintText: tr('例如：角色收到系统提示或内心吐槽时使用'),
                            ),
                          ),
                          const SizedBox(height: 6),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: LText('允许 AI 生成字幕时选用此气泡'),
                            value: allowAiUse,
                            onChanged: (v) =>
                                setDialogState(() => allowAiUse = v),
                          ),
                          const Divider(height: 14),
                          LText(
                            '缩放模式',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 6),
                          SizedBox(
                            width: double.infinity,
                            child: SegmentedButton<CustomBubbleScaleMode>(
                              showSelectedIcon: false,
                              style: const ButtonStyle(
                                visualDensity: VisualDensity.compact,
                              ),
                              segments: [
                                ButtonSegment(
                                  value: CustomBubbleScaleMode.nineSlice,
                                  label: LText('九宫格不畸变'),
                                ),
                                ButtonSegment(
                                  value: CustomBubbleScaleMode.stretch,
                                  label: LText('整体拉伸'),
                                ),
                              ],
                              selected: {scaleMode},
                              onSelectionChanged: (v) =>
                                  setDialogState(() => scaleMode = v.single),
                            ),
                          ),
                          const SizedBox(height: 8),
                          BubbleComboTailSection(
                            value: tailCombo,
                            onChanged: (next) =>
                                setDialogState(() => tailCombo = next),
                          ),
                          const SizedBox(height: 8),
                          Material(
                            color: AppColors.paper,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                              side: const BorderSide(color: AppColors.line),
                            ),
                            child: ExpansionTile(
                              tilePadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              childrenPadding: const EdgeInsets.fromLTRB(
                                10,
                                0,
                                10,
                                8,
                              ),
                              dense: true,
                              shape: const Border(),
                              title: LText(
                                '精确数值微调（可选，左图已支持直接拖拽）',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              subtitle: Text(
                                '文字区 L${(metrics.insetLeft * 100).round()}% R${(metrics.insetRight * 100).round()}% T${(metrics.insetTop * 100).round()}% B${(metrics.insetBottom * 100).round()}%',
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  color: AppColors.muted,
                                ),
                              ),
                              children: [
                                if (scaleMode ==
                                    CustomBubbleScaleMode.nineSlice) ...[
                                  miniSlider(
                                    '左九宫格',
                                    metrics.sliceLeft,
                                    0.06,
                                    0.45,
                                    (v) => setDialogState(
                                      () => metrics =
                                          metrics.copyWith(sliceLeft: v),
                                    ),
                                  ),
                                  miniSlider(
                                    '右九宫格',
                                    metrics.sliceRight,
                                    0.06,
                                    0.45,
                                    (v) => setDialogState(
                                      () => metrics =
                                          metrics.copyWith(sliceRight: v),
                                    ),
                                  ),
                                  miniSlider(
                                    '上九宫格',
                                    metrics.sliceTop,
                                    0.06,
                                    0.45,
                                    (v) => setDialogState(
                                      () => metrics =
                                          metrics.copyWith(sliceTop: v),
                                    ),
                                  ),
                                  miniSlider(
                                    '下九宫格',
                                    metrics.sliceBottom,
                                    0.06,
                                    0.45,
                                    (v) => setDialogState(
                                      () => metrics =
                                          metrics.copyWith(sliceBottom: v),
                                    ),
                                  ),
                                  const Divider(height: 10),
                                ],
                                Builder(
                                  builder: (_) {
                                    final maxLeft = math.max(
                                      0.02,
                                      math.min(0.44, 0.84 - metrics.insetRight),
                                    );
                                    final maxRight = math.max(
                                      0.02,
                                      math.min(0.44, 0.84 - metrics.insetLeft),
                                    );
                                    final maxTop = math.max(
                                      0.02,
                                      math.min(
                                          0.44, 0.84 - metrics.insetBottom),
                                    );
                                    final maxBottom = math.max(
                                      0.02,
                                      math.min(0.44, 0.84 - metrics.insetTop),
                                    );
                                    return Column(
                                      children: [
                                        miniSlider(
                                          '文字左距',
                                          metrics.insetLeft
                                              .clamp(0.02, maxLeft),
                                          0.02,
                                          maxLeft,
                                          (v) => setDialogState(
                                            () => metrics = metrics.copyWith(
                                                insetLeft: v),
                                          ),
                                        ),
                                        miniSlider(
                                          '文字右距',
                                          metrics.insetRight
                                              .clamp(0.02, maxRight),
                                          0.02,
                                          maxRight,
                                          (v) => setDialogState(
                                            () => metrics = metrics.copyWith(
                                                insetRight: v),
                                          ),
                                        ),
                                        miniSlider(
                                          '文字上距',
                                          metrics.insetTop.clamp(0.02, maxTop),
                                          0.02,
                                          maxTop,
                                          (v) => setDialogState(
                                            () => metrics = metrics.copyWith(
                                                insetTop: v),
                                          ),
                                        ),
                                        miniSlider(
                                          '文字下距',
                                          metrics.insetBottom
                                              .clamp(0.02, maxBottom),
                                          0.02,
                                          maxBottom,
                                          (v) => setDialogState(
                                            () => metrics = metrics.copyWith(
                                                insetBottom: v),
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                              ],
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
                      flex: 10,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.only(top: 6, right: 2),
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
                          SnackBar(content: LText('请先填写气泡名称')),
                        );
                        return;
                      }
                      final nextUsage = descCtrl.text.trim();
                      final usageEdited = nextUsage != initialGuideText.trim();
                      // R4-L04: Preserve an independent `description` created by
                      // MCP/import when the user edits unrelated fields (or only
                      // edits usageGuide). Legacy styles with empty usageGuide
                      // still mirror edits into description so clearing works.
                      final String resolvedDescription;
                      final String resolvedUsageGuide;
                      if (existing == null) {
                        resolvedDescription = nextUsage;
                        resolvedUsageGuide = nextUsage;
                      } else if (!usageEdited) {
                        resolvedDescription = existing.description;
                        resolvedUsageGuide = existing.usageGuide;
                      } else if (existing.description.trim().isNotEmpty &&
                          existing.usageGuide.trim().isNotEmpty &&
                          existing.description.trim() !=
                              existing.usageGuide.trim()) {
                        resolvedDescription = existing.description;
                        resolvedUsageGuide = nextUsage;
                      } else {
                        resolvedDescription = nextUsage;
                        resolvedUsageGuide = nextUsage;
                      }
                      final id = existing?.id ?? newCustomBubbleStyleId(name);
                      final style = CustomBubbleStyle(
                        id: id,
                        name: name,
                        bytes: currentBytes,
                        imageWidth: imgWidth,
                        imageHeight: imgHeight,
                        category: categoryCtrl.text.trim().isEmpty
                            ? '自定义'
                            : categoryCtrl.text.trim(),
                        author: authorCtrl.text.trim(),
                        description: resolvedDescription,
                        usageGuide: resolvedUsageGuide,
                        allowAiUse: allowAiUse,
                        scaleMode: scaleMode,
                        sliceLeft: metrics.sliceLeft,
                        sliceRight: metrics.sliceRight,
                        sliceTop: metrics.sliceTop,
                        sliceBottom: metrics.sliceBottom,
                        textInsetLeft: metrics.insetLeft,
                        textInsetRight: metrics.insetRight,
                        textInsetTop: metrics.insetTop,
                        textInsetBottom: metrics.insetBottom,
                        supportsTail: tailCombo.supportsTail,
                        defaultTailStyle: tailCombo.resolvedTailStyle,
                        defaultCustomTailStyleId:
                            tailCombo.supportsTail &&
                                    tailCombo.resolvedTailStyle ==
                                        TailStyle.custom
                                ? tailCombo.customTailStyleId
                                : null,
                        defaultTailLength: tailCombo.tailLength,
                        defaultTailBend: tailCombo.tailBend,
                        defaultTailWidth: tailCombo.tailWidth,
                        recommendedFont: existing?.recommendedFont,
                        recommendedTextColorValue:
                            existing?.recommendedTextColorValue,
                        createdAt:
                            existing?.createdAt ?? DateTime.now().toUtc(),
                      );
                      Navigator.pop(dialogContext, style);
                    },
              child: LText(existing == null ? '保存并导入' : '保存修改'),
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
    authorCtrl.dispose();
    descCtrl.dispose();
  }));
  return Navigator.of(context, rootNavigator: true)
      .push<CustomBubbleStyle>(route);
}

class _CheckerboardImagePainter extends CustomPainter {
  _CheckerboardImagePainter({
    required this.image,
    required this.destination,
    required this.tailCombo,
  }) : super(repaint: CustomTailLibrary.instance.revision);

  final ui.Image image;
  final Rect destination;
  final BubbleTailComboConfig tailCombo;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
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
    paintCustomBubbleWithBoundTail(
      canvas,
      destination,
      supportsTail: tailCombo.supportsTail,
      tailStyle: tailCombo.resolvedTailStyle,
      customTailStyleId: tailCombo.customTailStyleId,
      tailLength: tailCombo.tailLength,
      tailBend: tailCombo.tailBend,
      tailWidth: tailCombo.tailWidth,
      paintFrame: () {
        canvas.drawImageRect(
          image,
          Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
          Rect.fromLTWH(0, 0, destination.width, destination.height),
          Paint()..filterQuality = FilterQuality.medium,
        );
      },
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CheckerboardImagePainter oldDelegate) =>
      !identical(image, oldDelegate.image) ||
      destination != oldDelegate.destination ||
      tailCombo != oldDelegate.tailCombo;
}
