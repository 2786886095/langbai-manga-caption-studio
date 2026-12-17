import 'package:flutter/material.dart';

import 'app_localization.dart';
import 'app_theme.dart';
import 'bubble_painter.dart';
import 'custom_tail_library.dart';
import 'custom_tail_manager_dialog.dart';
import 'models.dart';
import 'tail_editor_dialog.dart';

/// Immutable configuration for the tail half of a unified Bubble Combo
/// (`[气泡框 + 尾巴]` or `[纯气泡框]`).
@immutable
class BubbleTailComboConfig {
  const BubbleTailComboConfig({
    this.supportsTail = false,
    this.tailStyle = TailStyle.curved,
    this.customTailStyleId,
    this.tailLength = TextStyleLimits.defaultTailLength,
    this.tailBend = TextStyleLimits.defaultTailBend,
    this.tailWidth = TextStyleLimits.defaultTailWidth,
  });

  final bool supportsTail;
  final TailStyle tailStyle;
  final String? customTailStyleId;
  final double tailLength;
  final double tailBend;
  final double tailWidth;

  TailStyle get resolvedTailStyle {
    if (!supportsTail) return TailStyle.none;
    if (tailStyle == TailStyle.auto || tailStyle == TailStyle.none) {
      return TailStyle.curved;
    }
    return tailStyle;
  }

  BubbleTailComboConfig copyWith({
    bool? supportsTail,
    TailStyle? tailStyle,
    String? customTailStyleId,
    bool clearCustomTailStyleId = false,
    double? tailLength,
    double? tailBend,
    double? tailWidth,
  }) =>
      BubbleTailComboConfig(
        supportsTail: supportsTail ?? this.supportsTail,
        tailStyle: tailStyle ?? this.tailStyle,
        customTailStyleId: clearCustomTailStyleId
            ? null
            : (customTailStyleId ?? this.customTailStyleId),
        tailLength: tailLength ?? this.tailLength,
        tailBend: tailBend ?? this.tailBend,
        tailWidth: tailWidth ?? this.tailWidth,
      );
}

/// Shared UI section used inside both the Bubble Frame Editor and the Image
/// Bubble Configurator so users always design a complete, ready-to-use combo:
/// either `[纯气泡框]` or `[气泡框 + 专属尾巴]`.
class BubbleComboTailSection extends StatelessWidget {
  const BubbleComboTailSection({
    super.key,
    required this.value,
    required this.onChanged,
    this.sectionTitle = '组合形态：气泡框 + 尾巴 / 纯气泡框',
  });

  final BubbleTailComboConfig value;
  final ValueChanged<BubbleTailComboConfig> onChanged;
  final String sectionTitle;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.paper,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.workspaces_outline,
                size: 15,
                color: AppColors.pink,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: LText(
                  sectionTitle,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<bool>(
              key: const ValueKey('combo-tail-mode-toggle'),
              showSelectedIcon: false,
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
              ),
              segments: [
                ButtonSegment<bool>(
                  value: false,
                  icon: const Icon(Icons.crop_square_outlined, size: 15),
                  label: LText('纯气泡框'),
                ),
                ButtonSegment<bool>(
                  value: true,
                  icon: const Icon(Icons.chat_bubble_outline, size: 15),
                  label: LText('气泡框 + 尾巴'),
                ),
              ],
              selected: {value.supportsTail},
              onSelectionChanged: (s) {
                final enable = s.single;
                final restoredStyle = (value.tailStyle == TailStyle.auto ||
                        value.tailStyle == TailStyle.none)
                    ? TailStyle.curved
                    : value.tailStyle;
                onChanged(
                  value.copyWith(
                    supportsTail: enable,
                    tailStyle: enable ? restoredStyle : value.tailStyle,
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 6),
          LText(
            value.supportsTail
                ? '使用此气泡时自动附带所选默认尾巴，画布上仍可 360° 自由拖拽指向；导出分享会自动打包绑定的自定义尾巴。'
                : '使用此气泡时仅展示纯气泡框（适合旁白框、系统提示框或原图自带固定尖角）；画布上如需临时加尾可随时开启。',
            style: const TextStyle(
              fontSize: 10.5,
              color: AppColors.muted,
              height: 1.35,
            ),
          ),
          if (value.supportsTail) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final item in const [
                  (TailStyle.curved, '弯尾'),
                  (TailStyle.sharp, '尖尾'),
                  (TailStyle.wavy, '波浪尾'),
                  (TailStyle.electric, '闪电尾'),
                  (TailStyle.thought, '圆珠尾'),
                ])
                  _builtInChip(item.$1, item.$2),
              ],
            ),
            const SizedBox(height: 8),
            ValueListenableBuilder<int>(
              valueListenable: CustomTailLibrary.instance.revision,
              builder: (context, _, __) {
                final customTails = CustomTailLibrary.instance.styles;
                final activeCustom = value.resolvedTailStyle == TailStyle.custom
                    ? CustomTailLibrary.instance.styleFor(
                        value.customTailStyleId,
                      )
                    : null;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 4,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        LText(
                          customTails.isEmpty
                              ? '绑定自定义尾巴（可选）'
                              : '自定义尾巴（${customTails.length} 款）',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.muted,
                          ),
                        ),
                        TextButton.icon(
                          key: const ValueKey('combo-import-tail-image'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                          ),
                          onPressed: () async {
                            final saved =
                                await showImportCustomTailImageFlow(context);
                            if (saved == null || !context.mounted) return;
                            onChanged(
                              value.copyWith(
                                supportsTail: true,
                                tailStyle: TailStyle.custom,
                                customTailStyleId: saved.id,
                              ),
                            );
                          },
                          icon: const Icon(
                            Icons.add_photo_alternate_outlined,
                            size: 14,
                          ),
                          label: LText(
                            '导入图片',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          key: const ValueKey('combo-open-tail-editor'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                          ),
                          onPressed: () async {
                            final saved = activeCustom != null &&
                                    activeCustom.isImage
                                ? await showEditCustomTailImageDialog(
                                    context,
                                    activeCustom,
                                  )
                                : await showTailEditorDialog(
                                    context,
                                    existing: activeCustom,
                                  );
                            if (saved == null || !context.mounted) return;
                            await CustomTailLibrary.instance
                                .ensureDecoded(saved);
                            if (!context.mounted) return;
                            onChanged(
                              value.copyWith(
                                supportsTail: true,
                                tailStyle: TailStyle.custom,
                                customTailStyleId: saved.id,
                              ),
                            );
                          },
                          icon: const Icon(Icons.gesture_rounded, size: 14),
                          label: LText(
                            activeCustom == null ? '画新尾巴' : '编辑尾巴',
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (customTails.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final ct in customTails)
                              _customChip(context, ct),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 6),
            _miniSlider(
              '默认长度',
              value.tailLength,
              0.45,
              2.20,
              (v) => onChanged(value.copyWith(tailLength: v)),
              fmt: (v) => '${v.toStringAsFixed(2)}x',
            ),
            _miniSlider(
              '默认弯度',
              value.tailBend,
              -1.0,
              1.0,
              (v) => onChanged(value.copyWith(tailBend: v)),
              fmt: (v) =>
                  v.abs() < 0.04 ? '直' : (v > 0 ? '+${v.toStringAsFixed(2)}' : v.toStringAsFixed(2)),
            ),
            _miniSlider(
              '默认粗细',
              value.tailWidth,
              0.55,
              2.0,
              (v) => onChanged(value.copyWith(tailWidth: v)),
              fmt: (v) => '${v.toStringAsFixed(2)}x',
            ),
          ],
        ],
      ),
    );
  }

  Widget _builtInChip(TailStyle style, String label) {
    final selected = value.resolvedTailStyle == style;
    return Material(
      key: ValueKey('combo-tail-${style.name}'),
      color: selected ? AppColors.blush : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: selected ? AppColors.pink : AppColors.line,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => onChanged(
          value.copyWith(
            supportsTail: true,
            tailStyle: style,
            clearCustomTailStyleId: true,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 20,
                height: 16,
                child: CustomPaint(
                  painter: TailStylePreviewPainter(
                    tailStyle: style,
                    strokeColor: selected ? AppColors.pink : AppColors.ink,
                    fillColor: selected ? AppColors.blush : Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: selected ? AppColors.pink : AppColors.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _customChip(BuildContext context, CustomTailStyle ct) {
    final selected = value.resolvedTailStyle == TailStyle.custom &&
        value.customTailStyleId == ct.id;
    return Material(
      key: ValueKey('combo-custom-tail-${ct.id}'),
      color: selected ? AppColors.blush : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: selected ? AppColors.pink : AppColors.line,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () async {
          await CustomTailLibrary.instance.ensureDecoded(ct);
          if (!context.mounted) return;
          onChanged(
            value.copyWith(
              supportsTail: true,
              tailStyle: TailStyle.custom,
              customTailStyleId: ct.id,
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 22,
                height: 16,
                child: CustomPaint(
                  painter: CustomTailPreviewPainter(
                    tailStyle: ct,
                    strokeColor: selected ? AppColors.pink : AppColors.ink,
                    fillColor: selected ? AppColors.blush : Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 72),
                child: Text(
                  ct.name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: selected ? AppColors.pink : AppColors.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _miniSlider(
    String label,
    double v,
    double min,
    double max,
    ValueChanged<double> changed, {
    required String Function(double) fmt,
  }) =>
      Row(
        children: [
          SizedBox(
            width: 58,
            child: Text(label, style: const TextStyle(fontSize: 11)),
          ),
          Expanded(
            child: Slider(
              value: v.clamp(min, max),
              min: min,
              max: max,
              onChanged: changed,
            ),
          ),
          SizedBox(
            width: 38,
            child: Text(
              fmt(v),
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      );
}
