import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';

import 'app_localization.dart';
import 'app_theme.dart';
import 'bubble_painter.dart';
import 'custom_tail_library.dart';
import 'custom_tail_manager_dialog.dart';
import 'models.dart';
import 'text_context_menu.dart';

/// Interactive visual Tail Editor allowing creators to sculpt custom vector
/// speech-bubble tails (direct-drag profile nodes, symmetry toggle, smooth vs
/// angular corners, bead/heart/star chains, tip ornaments, freehand doodles,
/// custom colors or host-bubble color inheritance), name them, and write usage
/// guidance for AI/MCP.
Future<CustomTailStyle?> showTailEditorDialog(
  BuildContext context, {
  CustomTailStyle? existing,
}) async {
  return showDialog<CustomTailStyle>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => _TailEditorDialog(existing: existing),
  );
}

class _TailEditorDialog extends StatefulWidget {
  const _TailEditorDialog({this.existing});

  final CustomTailStyle? existing;

  @override
  State<_TailEditorDialog> createState() => _TailEditorDialogState();
}

class _TailEditorDialogState extends State<_TailEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _usageCtrl;
  late final TextEditingController _categoryCtrl;
  late final TextEditingController _authorCtrl;

  late CustomTailRecipe _recipe;
  bool _symmetric = true;
  bool _drawMode = false;
  int _brushColorValue = 0xffe94d72;
  double _brushWidth = 3.2;
  double _previewBend = 0.0;
  List<Offset>? _activeStrokePoints;

  /// Currently selected node for editing / deletion (`isLeft`, `index`).
  (bool, int)? _selectedNode;
  (bool, int)? _draggingNode;
  (bool, int)? _hoverNode;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final ex = widget.existing;
    _nameCtrl = TextEditingController(text: ex?.name ?? '我的专属尾巴');
    _usageCtrl = TextEditingController(text: ex?.usageGuide ?? '');
    _categoryCtrl = TextEditingController(text: ex?.category ?? '自定义');
    _authorCtrl = TextEditingController(text: ex?.author ?? '');
    _recipe = ex?.recipe ?? const CustomTailRecipe();
    // Auto-detect whether existing profile is asymmetric so editing preserves it.
    if (ex != null &&
        _recipe.leftPoints.length == _recipe.rightPoints.length) {
      var sym = true;
      for (var i = 0; i < _recipe.leftPoints.length; i++) {
        final l = _recipe.leftPoints[i];
        final r = _recipe.rightPoints[i];
        if ((l.dx - r.dx).abs() > 0.02 || (l.dy + r.dy).abs() > 0.04) {
          sym = false;
          break;
        }
      }
      _symmetric = sym;
    } else if (ex != null) {
      _symmetric = false;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _usageCtrl.dispose();
    _categoryCtrl.dispose();
    _authorCtrl.dispose();
    super.dispose();
  }

  /// Computes preview bubble rect & live control geometry inside editor canvas.
  ({Rect bubbleRect, BubbleTailControlGeometry ctrl}) _editorGeometry(
    Size size,
  ) {
    final safeW = math.max(120.0, size.width);
    final safeH = math.max(120.0, size.height);
    final bw = math.max(48.0, math.min(safeW * 0.72, 310.0));
    final bh = math.max(36.0, math.min(safeH * 0.30, 96.0));
    final bubbleRect = Rect.fromLTWH(
      (safeW - bw) * 0.5,
      18.0,
      bw,
      bh,
    );
    final minTipY = math.min(
      safeH - 16.0,
      bubbleRect.bottom +
          math.min(
              70.0, math.max(24.0, (safeH - bubbleRect.bottom) * 0.45)),
    );
    final maxTipY = math.max(minTipY, math.min(380.0, safeH - 16.0));
    final tipY = (safeH - 26.0).clamp(minTipY, maxTipY);
    final tipOffsetY = (tipY - bubbleRect.center.dy) / math.max(1.0, bubbleRect.height);
    final previewBubble = BubblePlacement(
      caption: const CaptionLine(speaker: '', text: ''),
      x: bubbleRect.left,
      y: bubbleRect.top,
      width: bubbleRect.width,
      height: bubbleRect.height,
      shape: BubbleShape.ellipse,
      tailStyle: TailStyle.custom,
      tailTipOffsetX: 0.0,
      tailTipOffsetY: tipOffsetY,
      tailBaseAngle: math.pi / 2,
      tailBend: _previewBend,
      tailWidth: 1.55,
      strokeWidth: 3.5,
    );
    final ctrl = bubbleTailControlGeometry(
      bubbleRect,
      previewBubble,
      resolvedTail: TailStyle.custom,
    );
    return (bubbleRect: bubbleRect, ctrl: ctrl);
  }

  Offset _canonicalToCanvas(BubbleTailControlGeometry ctrl, Offset canonical) {
    final t = canonical.dx.clamp(0.0, 1.0);
    final pt = ctrl.spinePoint(t);
    final dir = ctrl.spineTangent(t);
    final leftN = Offset(-dir.dy, dir.dx);
    return pt + leftN * (canonical.dy * ctrl.halfBaseWidth);
  }

  /// Projects a canvas point back into canonical `(t, lateral)` space.
  Offset _canvasToCanonical(
    BubbleTailControlGeometry ctrl,
    Offset local, {
    bool clampNodeBounds = true,
  }) {
    var bestT = 0.5;
    var bestDistSq = double.infinity;
    const probes = 64;
    for (var i = 0; i <= probes; i++) {
      final t = i / probes;
      final pt = ctrl.spinePoint(t);
      final dSq = (local - pt).distanceSquared;
      if (dSq < bestDistSq) {
        bestDistSq = dSq;
        bestT = t;
      }
    }
    final pt = ctrl.spinePoint(bestT);
    final dir = ctrl.spineTangent(bestT);
    final leftN = Offset(-dir.dy, dir.dx);
    final delta = local - pt;
    final lateral = (delta.dx * leftN.dx + delta.dy * leftN.dy) /
        math.max(6.0, ctrl.halfBaseWidth);
    if (clampNodeBounds) {
      return Offset(bestT.clamp(0.05, 0.95), lateral.clamp(-3.0, 3.0));
    }
    return Offset(bestT.clamp(-0.15, 1.15), lateral.clamp(-3.5, 3.5));
  }

  (bool, int)? _hitNode(Size size, Offset local) {
    if (_drawMode || _recipe.mode != CustomTailMode.vectorOutline) return null;
    final geom = _editorGeometry(size);
    (bool, int)? best;
    var bestDist = 15.0;
    for (var i = 0; i < _recipe.leftPoints.length; i++) {
      final pt = _canonicalToCanvas(geom.ctrl, _recipe.leftPoints[i]);
      final d = (local - pt).distance;
      if (d <= bestDist) {
        bestDist = d;
        best = (true, i);
      }
    }
    for (var i = 0; i < _recipe.rightPoints.length; i++) {
      final pt = _canonicalToCanvas(geom.ctrl, _recipe.rightPoints[i]);
      final d = (local - pt).distance;
      if (d <= bestDist) {
        bestDist = d;
        best = (false, i);
      }
    }
    return best;
  }

  void _updateNode(bool isLeft, int index, Offset nextCanonical) {
    final left = List<Offset>.of(_recipe.leftPoints);
    final right = List<Offset>.of(_recipe.rightPoints);
    if (isLeft) {
      if (index < 0 || index >= left.length) return;
      left[index] = nextCanonical;
      if (_symmetric) {
        if (index < right.length) {
          right[index] = Offset(nextCanonical.dx, -nextCanonical.dy);
        }
      }
    } else {
      if (index < 0 || index >= right.length) return;
      right[index] = nextCanonical;
      if (_symmetric) {
        if (index < left.length) {
          left[index] = Offset(nextCanonical.dx, -nextCanonical.dy);
        }
      }
    }
    setState(() {
      _recipe = _recipe.copyWith(leftPoints: left, rightPoints: right);
    });
  }

  void _addNode() {
    if (_recipe.mode != CustomTailMode.vectorOutline) return;
    final left = List<Offset>.of(_recipe.leftPoints);
    final right = List<Offset>.of(_recipe.rightPoints);
    if (left.length >= 10 || right.length >= 10) return;

    Offset insertOn(List<Offset> list, double defaultLat) {
      if (list.isEmpty) {
        list.add(Offset(0.5, defaultLat * 0.5));
        return list.first;
      }
      // Insert in the widest gap along t between [0..points..1]
      var bestIdx = list.length;
      var bestGap = 1.0 - list.last.dx;
      var prevT = 0.0;
      for (var i = 0; i < list.length; i++) {
        final gap = list[i].dx - prevT;
        if (gap > bestGap) {
          bestGap = gap;
          bestIdx = i;
        }
        prevT = list[i].dx;
      }
      final prev = bestIdx == 0 ? Offset(0.0, defaultLat) : list[bestIdx - 1];
      final next =
          bestIdx == list.length ? const Offset(1.0, 0.0) : list[bestIdx];
      final mid = Offset(
        ((prev.dx + next.dx) * 0.5).clamp(0.06, 0.94),
        ((prev.dy + next.dy) * 0.5).clamp(-2.8, 2.8),
      );
      list.insert(bestIdx, mid);
      return mid;
    }

    if (_symmetric || _selectedNode == null) {
      final added = insertOn(left, 1.0);
      if (_symmetric) {
        final mirrored = [for (final p in left) Offset(p.dx, -p.dy)];
        setState(() {
          _recipe = _recipe.copyWith(leftPoints: left, rightPoints: mirrored);
          _selectedNode = (true, left.indexOf(added));
        });
      } else {
        insertOn(right, -1.0);
        setState(() {
          _recipe = _recipe.copyWith(leftPoints: left, rightPoints: right);
          _selectedNode = (true, left.indexOf(added));
        });
      }
    } else {
      final isLeft = _selectedNode!.$1;
      final list = isLeft ? left : right;
      final added = insertOn(list, isLeft ? 1.0 : -1.0);
      setState(() {
        _recipe = _recipe.copyWith(leftPoints: left, rightPoints: right);
        _selectedNode = (isLeft, list.indexOf(added));
      });
    }
  }

  void _deleteSelectedNode() {
    final sel = _selectedNode;
    if (sel == null) return;
    final left = List<Offset>.of(_recipe.leftPoints);
    final right = List<Offset>.of(_recipe.rightPoints);
    if (_symmetric) {
      if (left.length <= 1) return;
      final idx = sel.$2.clamp(0, left.length - 1);
      left.removeAt(idx);
      final mirrored = [for (final p in left) Offset(p.dx, -p.dy)];
      setState(() {
        _recipe = _recipe.copyWith(leftPoints: left, rightPoints: mirrored);
        _selectedNode = null;
      });
      return;
    }
    final list = sel.$1 ? left : right;
    if (list.length <= 1 || sel.$2 >= list.length) return;
    list.removeAt(sel.$2);
    setState(() {
      _recipe = _recipe.copyWith(leftPoints: left, rightPoints: right);
      _selectedNode = null;
    });
  }

  Future<void> _pickColor(
    String title,
    int initialValue,
    ValueChanged<int> onSelected,
  ) async {
    var current = Color(initialValue);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: LText(title),
        content: SingleChildScrollView(
          child: ColorPicker(
            pickerColor: current,
            onColorChanged: (v) => current = v,
            enableAlpha: false,
            portraitOnly: true,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: LText('确定'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      setState(() => onSelected(current.toARGB32()));
    }
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先给这个气泡尾巴起个名字')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final style = CustomTailStyle(
        id: widget.existing?.id ?? newCustomTailStyleId(name),
        name: name,
        kind: CustomTailKind.vector,
        category: _categoryCtrl.text.trim().isEmpty
            ? '自定义'
            : _categoryCtrl.text.trim(),
        author: _authorCtrl.text.trim(),
        usageGuide: _usageCtrl.text.trim(),
        recipe: _recipe,
        createdAt: widget.existing?.createdAt ?? DateTime.now().toUtc(),
      );
      final saved = await CustomTailLibrary.instance.upsert(style);
      if (mounted) Navigator.pop(context, saved);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存尾巴失败：$error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _colorRow(
    String label,
    int currentValue,
    List<Color> presets,
    ValueChanged<int> onPick,
  ) =>
      Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 52,
            child: LText(
              label,
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
            ),
          ),
          for (final c in presets)
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => setState(() => onPick(c.toARGB32())),
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: c,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: currentValue == c.toARGB32()
                        ? AppColors.pink
                        : AppColors.line,
                    width: currentValue == c.toARGB32() ? 2.4 : 1,
                  ),
                ),
              ),
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: tr('自定义颜色'),
            onPressed: () => _pickColor(label, currentValue, onPick),
            icon: const Icon(Icons.colorize, size: 16),
          ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    final isNarrow = viewport.width < 720;
    final width =
        math.max(260.0, math.min(960.0, viewport.width - (isNarrow ? 24.0 : 40.0)));
    final height = math.max(220.0, math.min(660.0, viewport.height - 160.0));
    final isOutline = _recipe.mode == CustomTailMode.vectorOutline;

    return AlertDialog(
      insetPadding: isNarrow
          ? const EdgeInsets.symmetric(horizontal: 12, vertical: 16)
          : const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      titlePadding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
      title: Row(
        children: [
          const Icon(Icons.gesture_outlined, color: AppColors.pink),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LText(
                  widget.existing == null ? '气泡尾巴编辑器（新建）' : '气泡尾巴编辑器（编辑）',
                  style: TextStyle(
                    fontSize: isNarrow ? 15.5 : 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                LText(
                  '拖拽轮廓节点自由塑形 · 支持符号串尾与画笔装饰 · 保存后支持画布 360° 拖拽与 MCP 调用',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: AppColors.muted),
                ),
              ],
            ),
          ),
          if (widget.existing == null)
            isNarrow
                ? IconButton(
                    key: const ValueKey('tail-editor-switch-import-image'),
                    tooltip: tr('改用导入图片尾巴'),
                    onPressed: _saving
                        ? null
                        : () async {
                            final navigator = Navigator.of(context);
                            final imported =
                                await showImportCustomTailImageFlow(context);
                            if (imported != null && mounted) {
                              navigator.pop(imported);
                            }
                          },
                    icon: const Icon(
                      Icons.add_photo_alternate_outlined,
                      size: 18,
                    ),
                  )
                : TextButton.icon(
                    key: const ValueKey('tail-editor-switch-import-image'),
                    onPressed: _saving
                        ? null
                        : () async {
                            final navigator = Navigator.of(context);
                            final imported =
                                await showImportCustomTailImageFlow(context);
                            if (imported != null && mounted) {
                              navigator.pop(imported);
                            }
                          },
                    icon: const Icon(
                      Icons.add_photo_alternate_outlined,
                      size: 16,
                    ),
                    label: LText('改用导入图片尾巴'),
                  ),
          IconButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            tooltip: tr('关闭'),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      content: SizedBox(
        width: width,
        height: height,
        child: Builder(
          builder: (context) {
            final leftPane = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (isOutline) ...[
                        OutlinedButton.icon(
                          key: const ValueKey('tail-editor-add-node'),
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                          ),
                          onPressed: _drawMode ? null : _addNode,
                          icon: const Icon(Icons.add_circle_outline, size: 15),
                          label: LText(
                            '加节点',
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('tail-editor-del-node'),
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                          ),
                          onPressed: _drawMode || _selectedNode == null
                              ? null
                              : _deleteSelectedNode,
                          icon:
                              const Icon(Icons.remove_circle_outline, size: 15),
                          label: LText(
                            '删选中点',
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                      ],
                      FilterChip(
                        visualDensity: VisualDensity.compact,
                        label: LText('画笔添绘'),
                        avatar: Icon(
                          Icons.brush,
                          size: 14,
                          color: _drawMode ? AppColors.pink : AppColors.muted,
                        ),
                        selected: _drawMode,
                        onSelected: (v) => setState(() => _drawMode = v),
                      ),
                      if (_recipe.freehandStrokes.isNotEmpty) ...[
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: tr('撤销上一笔'),
                          onPressed: () => setState(() {
                            final next = List<CustomTailFreehandStroke>.of(
                              _recipe.freehandStrokes,
                            )..removeLast();
                            _recipe = _recipe.copyWith(freehandStrokes: next);
                          }),
                          icon: const Icon(Icons.undo, size: 16),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: tr('清空装饰笔触'),
                          onPressed: () => setState(() {
                            _recipe =
                                _recipe.copyWith(freehandStrokes: const []);
                          }),
                          icon:
                              const Icon(Icons.layers_clear_outlined, size: 16),
                        ),
                      ],
                    ],
                  ),
                  if (_drawMode) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Flexible(
                          flex: 3,
                          child: _colorRow(
                            '画笔色',
                            _brushColorValue,
                            const [
                              Color(0xff17181b),
                              Color(0xffe94d72),
                              Color(0xff2563eb),
                              Color(0xfff59e0b),
                              Color(0xffffffff),
                            ],
                            (v) => _brushColorValue = v,
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Slider(
                            value: _brushWidth,
                            min: 1.2,
                            max: 10.0,
                            onChanged: (v) => setState(() => _brushWidth = v),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 6),
                  (() {
                    final canvasBox = LayoutBuilder(
                      builder: (context, box) {
                        final size = Size(box.maxWidth, box.maxHeight);
                        final geom = _editorGeometry(size);
                        final effectiveRecipe = _activeStrokePoints == null
                            ? _recipe
                            : _recipe.copyWith(
                                freehandStrokes: [
                                  ..._recipe.freehandStrokes,
                                  CustomTailFreehandStroke(
                                    points: _activeStrokePoints!,
                                    colorValue: _brushColorValue,
                                    width: _brushWidth,
                                  ),
                                ],
                              );
                        return MouseRegion(
                          cursor: _drawMode
                              ? SystemMouseCursors.precise
                              : (_draggingNode != null || _hoverNode != null)
                                  ? SystemMouseCursors.grab
                                  : SystemMouseCursors.basic,
                          onHover: (e) {
                            if (_drawMode || _draggingNode != null) return;
                            final hit = _hitNode(size, e.localPosition);
                            if (hit != _hoverNode) {
                              setState(() => _hoverNode = hit);
                            }
                          },
                          onExit: (_) {
                            if (_draggingNode == null && _hoverNode != null) {
                              setState(() => _hoverNode = null);
                            }
                          },
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapDown: (d) {
                              if (_drawMode) return;
                              final hit = _hitNode(size, d.localPosition);
                              setState(() => _selectedNode = hit);
                            },
                            onPanStart: (d) {
                              if (_drawMode) {
                                setState(() {
                                  _activeStrokePoints = [
                                    _canvasToCanonical(
                                      geom.ctrl,
                                      d.localPosition,
                                      clampNodeBounds: false,
                                    ),
                                  ];
                                });
                                return;
                              }
                              final hit = _hitNode(size, d.localPosition);
                              if (hit != null) {
                                setState(() {
                                  _selectedNode = hit;
                                  _draggingNode = hit;
                                });
                              }
                            },
                            onPanUpdate: (d) {
                              if (_drawMode) {
                                final pt = _canvasToCanonical(
                                  geom.ctrl,
                                  d.localPosition,
                                  clampNodeBounds: false,
                                );
                                final pts = _activeStrokePoints;
                                if (pts == null) return;
                                if (pts.isNotEmpty &&
                                    (pts.last - pt).distance < 0.012) {
                                  return;
                                }
                                setState(() => pts.add(pt));
                                return;
                              }
                              final drag = _draggingNode;
                              if (drag == null) return;
                              final next = _canvasToCanonical(
                                geom.ctrl,
                                d.localPosition,
                              );
                              _updateNode(drag.$1, drag.$2, next);
                            },
                            onPanCancel: () => setState(() {
                              _activeStrokePoints = null;
                              _draggingNode = null;
                            }),
                            onPanEnd: (_) {
                              if (_drawMode) {
                                final pts = _activeStrokePoints;
                                if (pts != null && pts.isNotEmpty) {
                                  setState(() {
                                    _recipe = _recipe.copyWith(
                                      freehandStrokes: [
                                        ..._recipe.freehandStrokes,
                                        CustomTailFreehandStroke(
                                          points: List.unmodifiable(pts),
                                          colorValue: _brushColorValue,
                                          width: _brushWidth,
                                        ),
                                      ],
                                    );
                                    _activeStrokePoints = null;
                                  });
                                }
                                return;
                              }
                              setState(() => _draggingNode = null);
                            },
                            child: Container(
                              clipBehavior: Clip.antiAlias,
                              decoration: BoxDecoration(
                                color: AppColors.canvas,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: _drawMode
                                      ? AppColors.pink
                                      : AppColors.line,
                                  width: _drawMode ? 1.6 : 1,
                                ),
                              ),
                              child: CustomPaint(
                                painter: _TailEditorCanvasPainter(
                                  bubbleRect: geom.bubbleRect,
                                  ctrl: geom.ctrl,
                                  recipe: effectiveRecipe,
                                  showNodes: isOutline && !_drawMode,
                                  selectedNode: _selectedNode,
                                  hoverNode: _draggingNode ?? _hoverNode,
                                  canonicalToCanvas: (p) =>
                                      _canonicalToCanvas(geom.ctrl, p),
                                ),
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ),
                        );
                      },
                    );
                    return isNarrow
                        ? SizedBox(height: 240, child: canvasBox)
                        : Expanded(child: canvasBox);
                  })(),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Text(
                        '试弯预览',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.muted,
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          value: _previewBend,
                          min: -1.0,
                          max: 1.0,
                          onChanged: (v) => setState(
                            () => _previewBend = v.abs() < 0.05 ? 0.0 : v,
                          ),
                        ),
                      ),
                      if (_previewBend != 0.0)
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          onPressed: () => setState(() => _previewBend = 0.0),
                          child: const Text('拉直', style: TextStyle(fontSize: 11)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Material(
                    color: AppColors.paper,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: const BorderSide(color: AppColors.line),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: TextField(
                                  key: const ValueKey('tail-editor-name'),
                                  controller: _nameCtrl,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: tr('给尾巴起个名字 *'),
                                    hintText: tr('例如：爱心串尾、猫耳折尾、手绘闪电'),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                flex: 2,
                                child: TextField(
                                  controller: _categoryCtrl,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: tr('分类'),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: TextField(
                                  key: const ValueKey('tail-editor-usage'),
                                  controller: _usageCtrl,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: tr('什么情况下使用（会同步给 AI/MCP）'),
                                    hintText: tr('例如：角色撒娇卖萌或恋爱幻想时使用'),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                flex: 2,
                                child: TextField(
                                  controller: _authorCtrl,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: tr('作者署名（可选）'),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            final rightPane = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                    LText(
                      '1. 一键模板起步（点选后直接拖节点改造）',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final preset in customTailStarterPresets)
                          ActionChip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              preset.name,
                              style: const TextStyle(fontSize: 11),
                            ),
                            onPressed: () => setState(() {
                              _recipe = preset.recipe;
                              _selectedNode = null;
                              if (widget.existing == null &&
                                  (_nameCtrl.text.trim() == '我的专属尾巴' ||
                                      _nameCtrl.text.trim().isEmpty)) {
                                _nameCtrl.text = preset.name;
                              }
                              if (widget.existing == null &&
                                  _usageCtrl.text.trim().isEmpty) {
                                _usageCtrl.text = preset.usageGuide;
                              }
                              _symmetric = preset.key == 'curved' ||
                                  preset.key == 'arrow' ||
                                  preset.key == 'forked';
                            }),
                          ),
                      ],
                    ),
                    const Divider(height: 18),
                    LText(
                      '2. 尾巴形态模式',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SegmentedButton<CustomTailMode>(
                        showSelectedIcon: false,
                        style: const ButtonStyle(
                          visualDensity: VisualDensity.compact,
                        ),
                        segments: [
                          ButtonSegment(
                            value: CustomTailMode.vectorOutline,
                            label: LText('矢量塑形（无缝融合）'),
                          ),
                          ButtonSegment(
                            value: CustomTailMode.beadChain,
                            label: LText('符号串尾（爱心/星芒等）'),
                          ),
                        ],
                        selected: {_recipe.mode},
                        onSelectionChanged: (v) => setState(() {
                          _recipe = _recipe.copyWith(mode: v.single);
                          _selectedNode = null;
                        }),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (isOutline) ...[
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: LText('左右对称塑形'),
                        subtitle: LText(
                          '关闭后可独立拖左侧（蓝点）与右侧（粉点）做出闪电、丝带等不对称造型',
                          style: const TextStyle(fontSize: 10.5),
                        ),
                        value: _symmetric,
                        onChanged: (v) {
                          setState(() {
                            _symmetric = v;
                            if (v) {
                              final mirrored = [
                                for (final p in _recipe.leftPoints)
                                  Offset(p.dx, -p.dy),
                              ];
                              _recipe = _recipe.copyWith(rightPoints: mirrored);
                            }
                          });
                        },
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: LText('圆滑曲线轮廓'),
                        subtitle: LText(
                          '关闭则变为锐利折线（适合闪电、锯齿、箭头）',
                          style: const TextStyle(fontSize: 10.5),
                        ),
                        value: _recipe.smoothCurve,
                        onChanged: (v) => setState(
                          () => _recipe = _recipe.copyWith(smoothCurve: v),
                        ),
                      ),
                      const SizedBox(height: 6),
                      LText(
                        '尾尖点缀',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final item in const [
                            (CustomTailTipOrnament.none, '无'),
                            (CustomTailTipOrnament.arrow, '箭头'),
                            (CustomTailTipOrnament.heart, '爱心'),
                            (CustomTailTipOrnament.star, '星芒'),
                            (CustomTailTipOrnament.dot, '圆点'),
                          ])
                            ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                item.$2,
                                style: const TextStyle(fontSize: 11),
                              ),
                              selected: _recipe.tipOrnament == item.$1,
                              onSelected: (_) => setState(
                                () => _recipe =
                                    _recipe.copyWith(tipOrnament: item.$1),
                              ),
                            ),
                        ],
                      ),
                    ] else ...[
                      LText(
                        '串珠符号形状',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final item in const [
                            (CustomTailBeadShape.heart, '爱心'),
                            (CustomTailBeadShape.star, '星芒'),
                            (CustomTailBeadShape.circle, '圆珠'),
                            (CustomTailBeadShape.diamond, '菱形'),
                            (CustomTailBeadShape.roundedSquare, '方块'),
                            (CustomTailBeadShape.cloudPuff, '小云团'),
                          ])
                            ChoiceChip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                item.$2,
                                style: const TextStyle(fontSize: 11),
                              ),
                              selected: _recipe.beadShape == item.$1,
                              onSelected: (_) => setState(
                                () => _recipe =
                                    _recipe.copyWith(beadShape: item.$1),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const SizedBox(
                            width: 64,
                            child: Text('数量', style: TextStyle(fontSize: 12)),
                          ),
                          Expanded(
                            child: Slider(
                              value: _recipe.beadCount.toDouble(),
                              min: 2,
                              max: 7,
                              divisions: 5,
                              onChanged: (v) => setState(
                                () => _recipe =
                                    _recipe.copyWith(beadCount: v.round()),
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 34,
                            child: Text(
                              '${_recipe.beadCount}颗',
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          const SizedBox(
                            width: 64,
                            child: Text('大小', style: TextStyle(fontSize: 12)),
                          ),
                          Expanded(
                            child: Slider(
                              value: _recipe.beadScale,
                              min: 0.5,
                              max: 1.8,
                              onChanged: (v) => setState(
                                () => _recipe = _recipe.copyWith(beadScale: v),
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 34,
                            child: Text(
                              '${_recipe.beadScale.toStringAsFixed(1)}x',
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const Divider(height: 18),
                    LText(
                      '3. 配色与边框线型',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: LText('自动跟随气泡配色'),
                      subtitle: LText(
                        '开启后自动适配白底对话、黑底暗黑等任意气泡并与边框无缝融合',
                        style: const TextStyle(fontSize: 10.5),
                      ),
                      value: _recipe.followBubbleColors,
                      onChanged: (v) => setState(
                        () => _recipe = _recipe.copyWith(followBubbleColors: v),
                      ),
                    ),
                    if (!_recipe.followBubbleColors) ...[
                      _colorRow(
                        '填充色',
                        _recipe.fillColorValue,
                        const [
                          Color(0xffffffff),
                          Color(0xffffe4ec),
                          Color(0xffeef6ff),
                          Color(0xfffff7d6),
                          Color(0xff17181b),
                        ],
                        (v) => _recipe = _recipe.copyWith(fillColorValue: v),
                      ),
                      const SizedBox(height: 4),
                      _colorRow(
                        '描边色',
                        _recipe.strokeColorValue,
                        const [
                          Color(0xff17181b),
                          Color(0xffe94d72),
                          Color(0xff2563eb),
                          Color(0xffd97706),
                          Color(0xffffffff),
                        ],
                        (v) => _recipe = _recipe.copyWith(strokeColorValue: v),
                      ),
                      const SizedBox(height: 6),
                    ],
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SegmentedButton<CustomTailStrokeStyle>(
                        showSelectedIcon: false,
                        style: const ButtonStyle(
                          visualDensity: VisualDensity.compact,
                        ),
                        segments: [
                          ButtonSegment(
                            value: CustomTailStrokeStyle.solid,
                            label: LText('实线描边'),
                          ),
                          ButtonSegment(
                            value: CustomTailStrokeStyle.dashed,
                            label: LText('虚线'),
                          ),
                          ButtonSegment(
                            value: CustomTailStrokeStyle.none,
                            label: LText('无描边'),
                          ),
                        ],
                        selected: {_recipe.strokeStyle},
                        onSelectionChanged: (v) => setState(
                          () => _recipe = _recipe.copyWith(strokeStyle: v.single),
                        ),
                      ),
                    ),
                  ],
                );
            if (isNarrow) {
              return SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    leftPane,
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
                    padding: const EdgeInsets.only(top: 4, right: 2),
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
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: LText('取消'),
        ),
        FilledButton.icon(
          key: const ValueKey('tail-editor-save'),
          onPressed: _saving ? null : _save,
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check, size: 18),
          label: LText(widget.existing == null ? '保存并应用尾巴' : '保存修改'),
        ),
      ],
    );
  }
}

class _TailEditorCanvasPainter extends CustomPainter {
  const _TailEditorCanvasPainter({
    required this.bubbleRect,
    required this.ctrl,
    required this.recipe,
    required this.showNodes,
    required this.selectedNode,
    required this.hoverNode,
    required this.canonicalToCanvas,
  });

  final Rect bubbleRect;
  final BubbleTailControlGeometry ctrl;
  final CustomTailRecipe recipe;
  final bool showNodes;
  final (bool, int)? selectedNode;
  final (bool, int)? hoverNode;
  final Offset Function(Offset) canonicalToCanvas;

  @override
  void paint(Canvas canvas, Size size) {
    // Subtle checkerboard background
    const cell = 14.0;
    final light = Paint()..color = const Color(0xfff5f6f8);
    final dark = Paint()..color = const Color(0xffe8ebf0);
    canvas.drawRect(Offset.zero & size, light);
    final checkerPath = Path();
    for (var y = 0.0; y < size.height; y += cell) {
      for (var x = 0.0; x < size.width; x += cell) {
        if (((x ~/ cell) + (y ~/ cell)).isOdd) {
          checkerPath.addRect(
            Rect.fromLTWH(
              x,
              y,
              math.min(cell, size.width - x),
              math.min(cell, size.height - y),
            ),
          );
        }
      }
    }
    canvas.drawPath(checkerPath, dark);

    // Draw subtle center spine reference line
    final spinePath = Path()
      ..moveTo(ctrl.baseEdgePoint.dx, ctrl.baseEdgePoint.dy)
      ..quadraticBezierTo(
        ctrl.bendControl.dx,
        ctrl.bendControl.dy,
        ctrl.tip.dx,
        ctrl.tip.dy,
      );
    final guidePaint = Paint()
      ..color = const Color(0xff38bdf8).withValues(alpha: 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    for (final metric in spinePath.computeMetrics()) {
      var d = 0.0;
      while (d < metric.length) {
        canvas.drawPath(
          metric.extractPath(d, math.min(metric.length, d + 5.0)),
          guidePaint,
        );
        d += 9.0;
      }
    }

    // Build live preview bubble + tail directly using the exact same geometry!
    final bodyPath = Path()..addOval(bubbleRect);
    final fillColor = recipe.followBubbleColors
        ? Colors.white
        : Color(recipe.fillColorValue);
    final strokeColor = recipe.followBubbleColors
        ? const Color(0xff17181b)
        : Color(recipe.strokeColorValue);
    final bodyFill = Paint()
      ..color = Colors.white
      ..isAntiAlias = true;
    final bodyStroke = Paint()
      ..color = const Color(0xff17181b)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    if (recipe.mode == CustomTailMode.vectorOutline) {
      final tailPath = _buildEditorTailPath();
      if (recipe.canUnionWithBody) {
        Path combined;
        try {
          combined = Path.combine(PathOperation.union, bodyPath, tailPath);
        } catch (_) {
          combined = Path()
            ..addPath(bodyPath, Offset.zero)
            ..addPath(tailPath, Offset.zero);
        }
        canvas.drawPath(combined, bodyFill);
        canvas.drawPath(combined, bodyStroke);
      } else {
        canvas.drawPath(
          tailPath,
          Paint()
            ..color = fillColor
            ..isAntiAlias = true,
        );
        if (recipe.strokeStyle != CustomTailStrokeStyle.none) {
          final sp = Paint()
            ..color = strokeColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.5
            ..strokeJoin =
                recipe.smoothCurve ? StrokeJoin.round : StrokeJoin.miter
            ..isAntiAlias = true;
          if (recipe.strokeStyle == CustomTailStrokeStyle.dashed) {
            for (final metric in tailPath.computeMetrics()) {
              var d = 0.0;
              while (d < metric.length) {
                canvas.drawPath(
                  metric.extractPath(d, math.min(metric.length, d + 8.0)),
                  sp,
                );
                d += 14.0;
              }
            }
          } else {
            canvas.drawPath(tailPath, sp);
          }
        }
        canvas.drawPath(bodyPath, bodyFill);
        canvas.drawPath(bodyPath, bodyStroke);
      }
    } else {
      canvas.drawPath(bodyPath, bodyFill);
      canvas.drawPath(bodyPath, bodyStroke);
      final count = recipe.beadCount.clamp(2, 7);
      const previewStrokeW = 2.8;
      final shapeFactor =
          recipe.beadShape == CustomTailBeadShape.cloudPuff ? 1.24 : 1.06;
      // Approximate visible spine arc length from t=0.20..1.0 so bead preview
      // matches canvas non-overlapping layout and dashed stroke rendering.
      const samples = 24;
      final pts = <Offset>[
        for (var i = 0; i <= samples; i++)
          ctrl.spinePoint(0.20 + 0.80 * (i / samples)),
      ];
      final cum = List<double>.filled(samples + 1, 0.0);
      for (var i = 1; i <= samples; i++) {
        cum[i] = cum[i - 1] + (pts[i] - pts[i - 1]).distance;
      }
      final totalLen = cum.last;
      Offset pointAtDist(double d) {
        final target = d.clamp(0.0, totalLen);
        var lo = 0;
        var hi = samples;
        while (lo + 1 < hi) {
          final mid = (lo + hi) >> 1;
          if (cum[mid] < target) {
            lo = mid;
          } else {
            hi = mid;
          }
        }
        final seg = math.max(1e-4, cum[hi] - cum[lo]);
        final frac = ((target - cum[lo]) / seg).clamp(0.0, 1.0);
        return Offset.lerp(pts[lo], pts[hi], frac)!;
      }

      if (totalLen > 4.0) {
        final rMax = 16.0 * recipe.beadScale;
        final rMin = 6.5 * math.sqrt(recipe.beadScale);
        var effCount = count;
        final minGap = previewStrokeW * 1.15 + 1.5;
        while (effCount > 1) {
          final minSpan = effCount * (2.0 * 2.5 * shapeFactor) +
              (effCount - 1) * minGap;
          if (minSpan <= totalLen * 0.94) break;
          effCount--;
        }
        final rawRadii = <double>[
          for (var i = 0; i < effCount; i++)
            ui.lerpDouble(
              rMax,
              rMin,
              math.pow(effCount == 1 ? 1.0 : i / (effCount - 1), 0.82)
                  .toDouble(),
            )!,
        ];
        final rawDiamSum =
            rawRadii.fold<double>(0.0, (s, r) => s + r * 2.0 * shapeFactor);
        final availDiam = math.max(
          2.0,
          totalLen * 0.92 - (effCount - 1) * minGap,
        );
        final scale = rawDiamSum > 0
            ? math.min(1.0, availDiam / rawDiamSum)
            : 1.0;
        final radii = [
          for (final r in rawRadii) math.max(1.8, r * scale),
        ];
        final usedSpan = radii.fold<double>(
              0.0,
              (s, r) => s + r * 2.0 * shapeFactor,
            ) +
            (effCount - 1) * minGap;
        final extraGap = effCount > 1
            ? math.max(0.0, (totalLen * 0.94 - usedSpan) / (effCount - 1))
            : 0.0;
        var cursor = math.min(
          totalLen * 0.16,
          radii.first * shapeFactor + 2.0,
        );
        for (var i = 0; i < effCount; i++) {
          final r = radii[i];
          final centerDist =
              effCount == 1 ? totalLen * 0.6 : cursor + r * shapeFactor;
          final c = pointAtDist(centerDist);
          cursor = centerDist + r * shapeFactor + minGap + extraGap;
          final bp = customTailBeadPath(recipe.beadShape, c, r);
          canvas.drawPath(
            bp,
            Paint()
              ..color = fillColor
              ..isAntiAlias = true,
          );
          if (recipe.strokeStyle != CustomTailStrokeStyle.none) {
            final sp = Paint()
              ..color = strokeColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = previewStrokeW
              ..strokeJoin = StrokeJoin.round
              ..strokeCap = StrokeCap.round
              ..isAntiAlias = true;
            if (recipe.strokeStyle == CustomTailStrokeStyle.dashed) {
              for (final metric in bp.computeMetrics()) {
                var d = 0.0;
                while (d < metric.length) {
                  canvas.drawPath(
                    metric.extractPath(d, math.min(metric.length, d + 5.5)),
                    sp,
                  );
                  d += 10.0;
                }
              }
            } else {
              canvas.drawPath(bp, sp);
            }
          }
        }
      }
    }

    // Tip ornament preview (only in vectorOutline mode where UI exposes it)
    if (recipe.mode == CustomTailMode.vectorOutline &&
        recipe.tipOrnament != CustomTailTipOrnament.none) {
      final ornR = math.max(7.0, ctrl.halfBaseWidth * 0.62);
      Path? orn;
      switch (recipe.tipOrnament) {
        case CustomTailTipOrnament.none:
          break;
        case CustomTailTipOrnament.dot:
          orn = Path()
            ..addOval(Rect.fromCircle(center: ctrl.tip, radius: ornR * 0.75));
        case CustomTailTipOrnament.heart:
          orn = customTailBeadPath(CustomTailBeadShape.heart, ctrl.tip, ornR);
        case CustomTailTipOrnament.star:
          orn = customTailBeadPath(
            CustomTailBeadShape.star,
            ctrl.tip,
            ornR * 1.08,
          );
        case CustomTailTipOrnament.arrow:
          final dir = ctrl.spineTangent(1.0);
          final leftN = Offset(-dir.dy, dir.dx);
          final back = ctrl.tip - dir * (ornR * 1.9);
          orn = Path()
            ..moveTo(
              ctrl.tip.dx + dir.dx * ornR * 0.6,
              ctrl.tip.dy + dir.dy * ornR * 0.6,
            )
            ..lineTo(
              back.dx + leftN.dx * ornR * 1.15,
              back.dy + leftN.dy * ornR * 1.15,
            )
            ..lineTo(
              back.dx + dir.dx * ornR * 0.45,
              back.dy + dir.dy * ornR * 0.45,
            )
            ..lineTo(
              back.dx - leftN.dx * ornR * 1.15,
              back.dy - leftN.dy * ornR * 1.15,
            )
            ..close();
      }
      if (orn != null) {
        canvas.drawPath(
          orn,
          Paint()
            ..color = fillColor
            ..isAntiAlias = true,
        );
        if (recipe.strokeStyle != CustomTailStrokeStyle.none) {
          canvas.drawPath(
            orn,
            Paint()
              ..color = strokeColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.6
              ..strokeJoin = StrokeJoin.round
              ..isAntiAlias = true,
          );
        }
      }
    }

    // Freehand decorative strokes preview
    final strokeScale = math.max(0.6, ctrl.halfBaseWidth / 12.0);
    for (final s in recipe.freehandStrokes) {
      if (s.points.isEmpty) continue;
      final pPaint = Paint()
        ..color = Color(s.colorValue)
        ..style = PaintingStyle.stroke
        ..strokeWidth = s.width * strokeScale
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;
      if (s.points.length == 1) {
        canvas.drawCircle(
          canonicalToCanvas(s.points.first),
          pPaint.strokeWidth * 0.5,
          Paint()..color = Color(s.colorValue),
        );
        continue;
      }
      final path = Path();
      for (var i = 0; i < s.points.length; i++) {
        final pt = canonicalToCanvas(s.points[i]);
        if (i == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      canvas.drawPath(path, pPaint);
    }

    // Sample text inside preview bubble
    final tp = TextPainter(
      text: TextSpan(
        text: '拖动下方蓝/粉节点\n自由塑形气泡尾巴',
        style: normalizeAppFontStyle(const TextStyle(
          color: Color(0xff475569),
          fontFamily: defaultBubbleFontFamily,
          fontFamilyFallback: symbolFallbackFontFamilies,
          fontSize: 13,
          fontWeight: FontWeight.w700,
          height: 1.35,
        )),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: math.max(1.0, bubbleRect.width - 24));
    tp.paint(
      canvas,
      Offset(
        bubbleRect.center.dx - tp.width / 2,
        bubbleRect.center.dy - tp.height / 2,
      ),
    );
    tp.dispose();

    // Draw draggable sculpting nodes on left & right tail profiles
    if (showNodes) {
      void drawNode(Offset pt, bool isLeft, int idx) {
        final isSel = selectedNode == (isLeft, idx);
        final isHot = hoverNode == (isLeft, idx);
        final color = isLeft ? const Color(0xff0284c7) : AppColors.pink;
        final r = isSel || isHot ? 7.5 : 6.0;
        if (isSel) {
          canvas.drawCircle(
            pt,
            r + 4.0,
            Paint()..color = color.withValues(alpha: 0.22),
          );
        }
        canvas.drawCircle(
          pt,
          r,
          Paint()
            ..color = isSel ? color : Colors.white
            ..isAntiAlias = true,
        );
        canvas.drawCircle(
          pt,
          r,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2
            ..isAntiAlias = true,
        );
      }

      for (var i = 0; i < recipe.leftPoints.length; i++) {
        drawNode(canonicalToCanvas(recipe.leftPoints[i]), true, i);
      }
      for (var i = 0; i < recipe.rightPoints.length; i++) {
        drawNode(canonicalToCanvas(recipe.rightPoints[i]), false, i);
      }

      // Tip anchor indicator diamond (fixed at t=1.0, movable 360° on main canvas)
      const d = 5.5;
      final tipDiamond = Path()
        ..moveTo(ctrl.tip.dx, ctrl.tip.dy - d)
        ..lineTo(ctrl.tip.dx + d, ctrl.tip.dy)
        ..lineTo(ctrl.tip.dx, ctrl.tip.dy + d)
        ..lineTo(ctrl.tip.dx - d, ctrl.tip.dy)
        ..close();
      canvas.drawPath(
        tipDiamond,
        Paint()..color = const Color(0xff0284c7),
      );
    }
  }

  Path _buildEditorTailPath() {
    final rootDir = ctrl.spineTangent(0.0);
    final rootLeft = Offset(-rootDir.dy, rootDir.dx);
    final startRel = ctrl.baseStart - ctrl.baseCenter;
    final startIsLeft =
        startRel.dx * rootLeft.dx + startRel.dy * rootLeft.dy >= 0;
    final leftBase = startIsLeft ? ctrl.baseStart : ctrl.baseEnd;
    final rightBase = startIsLeft ? ctrl.baseEnd : ctrl.baseStart;

    final leftPts = <Offset>[
      leftBase,
      for (final p in recipe.leftPoints) canonicalToCanvas(p),
    ];
    final rightPts = <Offset>[
      rightBase,
      for (final p in recipe.rightPoints) canonicalToCanvas(p),
    ];

    if (!recipe.smoothCurve) {
      final path = Path()..moveTo(leftPts.first.dx, leftPts.first.dy);
      for (var i = 1; i < leftPts.length; i++) {
        path.lineTo(leftPts[i].dx, leftPts[i].dy);
      }
      path.lineTo(ctrl.tip.dx, ctrl.tip.dy);
      for (var i = rightPts.length - 1; i >= 0; i--) {
        path.lineTo(rightPts[i].dx, rightPts[i].dy);
      }
      return path..close();
    }

    return buildTaperedTailRibbonPath(leftPts, rightPts, ctrl.tip);
  }

  @override
  bool shouldRepaint(covariant _TailEditorCanvasPainter oldDelegate) =>
      !identical(recipe, oldDelegate.recipe) ||
      bubbleRect != oldDelegate.bubbleRect ||
      ctrl.tip != oldDelegate.ctrl.tip ||
      ctrl.bendHandle != oldDelegate.ctrl.bendHandle ||
      ctrl.baseEdgePoint != oldDelegate.ctrl.baseEdgePoint ||
      selectedNode != oldDelegate.selectedNode ||
      hoverNode != oldDelegate.hoverNode ||
      showNodes != oldDelegate.showNodes;
}
