import 'dart:typed_data';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'dart:ui' as ui;

import 'bubble_painter.dart';
import 'custom_bubble_library.dart';
import 'custom_tail_library.dart';
import 'font_library.dart';
import 'image_decoder.dart';
import 'models.dart';

class RenderedExportImage {
  const RenderedExportImage({
    required this.fileName,
    required this.bytes,
    this.fontWarnings = const [],
  });

  final String fileName;
  final Uint8List bytes;
  final List<String> fontWarnings;
}

final RegExp _legacyReservedWinName = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\s*\.|$)',
  caseSensitive: false,
);

String exportImageName(ImagePage page, int index, {bool numbered = true}) {
  var baseName = page.name
      .replaceFirst(RegExp(r'\.[^.]+$'), '')
      .replaceAll(RegExp(r'[\x00-\x1f<>:"/\\|?*]'), '_')
      .replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  if (baseName.isEmpty || baseName == '.' || baseName == '..') {
    baseName = 'page';
  }
  if (!numbered && _legacyReservedWinName.hasMatch(baseName)) {
    baseName = '_$baseName';
  }
  final sequence = (index + 1).toString().padLeft(4, '0');
  final shortId =
      sha256.convert(utf8.encode(page.pageId)).toString().substring(0, 16);
  final prefix = numbered ? '$sequence-captioned-' : '';
  final suffix = numbered ? '.png' : '-captioned-$shortId.png';
  // Truncate the base stem BEFORE joining the unique prefix/hash suffix so
  // Web/Electron filename length limits (180 chars) never strip uniqueness.
  const maxChars = 160;
  const maxUtf8Bytes = 200;
  final fixedChars = prefix.length + suffix.length;
  final maxBaseChars = maxChars - fixedChars;
  if (baseName.length > maxBaseChars && maxBaseChars > 0) {
    baseName = baseName.substring(0, maxBaseChars);
  }
  while (baseName.isNotEmpty &&
      utf8.encode('$prefix$baseName$suffix').length > maxUtf8Bytes) {
    baseName = baseName.substring(0, baseName.length - 1);
  }
  baseName = baseName.replaceAll(RegExp(r'[. ]+$'), '');
  if (baseName.isEmpty || baseName == '.' || baseName == '..') {
    baseName = 'page';
  }
  return '$prefix$baseName$suffix';
}

/// Immutable snapshot of every custom bubble & tail definition plus cloned
/// `ui.Image` handles needed by an export job so concurrent library edits
/// cannot mix two versions across pages of one export (R22).
class FrozenCustomStyleSnapshot {
  FrozenCustomStyleSnapshot._({
    required this.bubbleScopeId,
    required this.tailScopeId,
    required this.bubbles,
    required this.bubbleImages,
    required this.tails,
    required this.tailImages,
  });

  final int bubbleScopeId;
  final int tailScopeId;
  final Map<String, CustomBubbleStyle> bubbles;
  final Map<String, ui.Image> bubbleImages;
  final Map<String, CustomTailStyle> tails;
  final Map<String, ui.Image> tailImages;
  bool _disposed = false;

  static Future<FrozenCustomStyleSnapshot> capture(
    Iterable<ImagePage> pages, {
    Map<String, CustomBubbleStyle>? fallbackBubbles,
    Map<String, CustomTailStyle>? fallbackTails,
  }) async {
    final bubbleIds = <String>{};
    final tailIds = <String>{};
    for (final page in pages) {
      for (final bubble in page.placements) {
        if (bubble.customBubbleStyleId?.isNotEmpty == true) {
          bubbleIds.add(bubble.customBubbleStyleId!);
        }
        if (bubble.customTailStyleId?.isNotEmpty == true) {
          tailIds.add(bubble.customTailStyleId!);
        }
      }
    }
    if (bubbleIds.isNotEmpty) {
      await CustomBubbleLibrary.instance.ensureLoaded();
      await CustomBubbleLibrary.instance.ensureDecodedIds(bubbleIds);
    }
    final frozenBubbles = <String, CustomBubbleStyle>{};
    final frozenBubbleImages = <String, ui.Image>{};
    final frozenTails = <String, CustomTailStyle>{};
    final frozenTailImages = <String, ui.Image>{};
    try {
      for (final id in bubbleIds) {
        final style =
            CustomBubbleLibrary.instance.styleFor(id) ?? fallbackBubbles?[id];
        if (style != null) {
          frozenBubbles[id] = style;
          final img = CustomBubbleLibrary.instance.imageFor(id);
          if (img != null) {
            frozenBubbleImages[id] = img.clone();
          } else {
            try {
              frozenBubbleImages[id] = await decodeOriginalImage(style.bytes);
            } catch (_) {}
          }
          if (style.supportsTail &&
              style.resolvedDefaultTailStyle == TailStyle.custom &&
              style.defaultCustomTailStyleId?.isNotEmpty == true) {
            tailIds.add(style.defaultCustomTailStyleId!);
          }
        }
      }
      if (tailIds.isNotEmpty) {
        await CustomTailLibrary.instance.ensureLoaded();
        await CustomTailLibrary.instance.ensureDecodedIds(tailIds);
      }
      for (final id in tailIds) {
        final tail =
            CustomTailLibrary.instance.styleFor(id) ?? fallbackTails?[id];
        if (tail != null) {
          frozenTails[id] = tail;
          if (tail.isImage) {
            final img = CustomTailLibrary.instance.imageFor(id);
            if (img != null) {
              frozenTailImages[id] = img.clone();
            } else if (tail.imageBytes != null) {
              try {
                frozenTailImages[id] =
                    await decodeOriginalImage(tail.imageBytes!);
              } catch (_) {}
            }
          }
        }
      }
      // M8-09: Allocate scope IDs from CustomBubbleLibrary / CustomTailLibrary's
      // unified monotonic counters so export scopes can never collide with
      // preview scopes on negative `activeRevision` cache keys.
      return FrozenCustomStyleSnapshot._(
        bubbleScopeId: CustomBubbleLibrary.nextFrozenScopeId(),
        tailScopeId: CustomTailLibrary.nextFrozenScopeId(),
        bubbles: Map.unmodifiable(frozenBubbles),
        bubbleImages: Map.unmodifiable(frozenBubbleImages),
        tails: Map.unmodifiable(frozenTails),
        tailImages: Map.unmodifiable(frozenTailImages),
      );
    } catch (_) {
      for (final img in frozenBubbleImages.values) {
        img.dispose();
      }
      for (final img in frozenTailImages.values) {
        img.dispose();
      }
      rethrow;
    }
  }

  int _activeLeases = 0;
  bool _disposeRequested = false;

  bool get isDisposed => _disposed;

  /// R3-M08: Acquire a reference-counted lease around async page rendering so
  /// closing the manual download dialog while a single-page render is awaiting
  /// image decode defers actual `ui.Image` disposal until all renders finish.
  Future<T> withLease<T>(Future<T> Function() action) async {
    if (_disposed || _disposeRequested) {
      throw StateError('FrozenCustomStyleSnapshot has already been disposed');
    }
    _activeLeases++;
    try {
      return await action();
    } finally {
      _activeLeases--;
      if (_disposeRequested && _activeLeases == 0) {
        _disposeNow();
      }
    }
  }

  T run<T>(T Function() action) {
    if (_disposed) {
      throw StateError('FrozenCustomStyleSnapshot has already been disposed');
    }
    return CustomBubbleLibrary.runWithFrozenStyles(
      styles: bubbles,
      images: bubbleImages,
      scopeId: bubbleScopeId,
      action: () => CustomTailLibrary.runWithFrozenStyles(
        styles: tails,
        images: tailImages,
        scopeId: tailScopeId,
        action: action,
      ),
    );
  }

  void dispose() {
    if (_disposed || _disposeRequested) return;
    _disposeRequested = true;
    if (_activeLeases == 0) {
      _disposeNow();
    }
  }

  void _disposeNow() {
    if (_disposed) return;
    _disposed = true;
    for (final img in bubbleImages.values) {
      img.dispose();
    }
    for (final img in tailImages.values) {
      img.dispose();
    }
  }
}

Future<RenderedExportImage> renderPageForExport(
  ImagePage page,
  int index, {
  bool numbered = true,
  String? fileNameOverride,
  FrozenCustomStyleSnapshot? frozenStyles,
  bool strictFonts = false,
  FontLibrary? fontLibrary,
}) async {
  Future<RenderedExportImage> renderBody() async {
    ui.Image? originalImage;
    ui.Picture? picture;
    ui.Image? image;
    PagePainter? painter;
    final fontWarnings = <String>[];
    final fonts = fontLibrary ?? FontLibrary.instance;
    try {
      if (page.placements.isNotEmpty) {
        try {
          await fonts.ensureFallbackFontsLoaded();
          // Aggregate text from ALL bubbles sharing each font key so defective
          // glyphs or Korean/CJK characters in later bubbles are never skipped.
          final combinedByFont = <(String, String?), StringBuffer>{};
          for (final bubble in page.placements) {
            final fontKey = (bubble.fontFamily, bubble.fontAssetId);
            final buf = combinedByFont.putIfAbsent(fontKey, StringBuffer.new);
            buf.write(bubble.caption.text);
          }
          for (final entry in combinedByFont.entries) {
            final res = await fonts.resolve(
              entry.key.$1,
              assetId: entry.key.$2,
              text: entry.value.toString(),
            );
            if (res.missingFont || res.error != null) {
              final detail = res.error != null
                  ? '字体「${entry.key.$1}」注册/加载失败：${res.error}'
                  : '字体「${entry.key.$1}」缺失，将临时使用兜底字体';
              fontWarnings.add(detail);
              if (strictFonts) {
                throw StateError('第 ${index + 1} 页导出中止：$detail');
              }
            } else if (res.missingGlyphs.isNotEmpty) {
              fontWarnings.add(
                '字体「${entry.key.$1}」缺少 ${res.missingGlyphs.length} 个字形',
              );
            }
          }
        } catch (error) {
          if (strictFonts) rethrow;
          // Font preloading is best-effort in stripped test environments.
        }
      }
      if (frozenStyles == null) {
        final customStyleIds = <String>{
          for (final bubble in page.placements)
            if (bubble.customBubbleStyleId?.isNotEmpty == true)
              bubble.customBubbleStyleId!,
        };
        if (customStyleIds.isNotEmpty) {
          await CustomBubbleLibrary.instance.ensureLoaded();
          await CustomBubbleLibrary.instance.ensureDecodedIds(customStyleIds);
        }
        final customTailIds = <String>{
          for (final bubble in page.placements) ...[
            if (bubble.customTailStyleId?.isNotEmpty == true)
              bubble.customTailStyleId!,
            if (bubble.shape == BubbleShape.custom &&
                bubble.customBubbleStyleId?.isNotEmpty == true)
              if (CustomBubbleLibrary.instance
                      .styleFor(bubble.customBubbleStyleId)
                      ?.defaultCustomTailStyleId
                  case final tid?)
                if (tid.isNotEmpty) tid,
          ],
        };
        if (customTailIds.isNotEmpty) {
          await CustomTailLibrary.instance.ensureLoaded();
          await CustomTailLibrary.instance.ensureDecodedIds(customTailIds);
        }
      }
      originalImage = await decodeOriginalImage(page.bytes);
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      final size = ui.Size(
          page.originalWidth.toDouble(), page.originalHeight.toDouble());
      void paintPage() {
        painter = PagePainter(page: page, sourceImage: originalImage);
        painter!.paint(canvas, size);
      }

      if (frozenStyles != null) {
        frozenStyles.run(paintPage);
      } else {
        paintPage();
      }
      picture = recorder.endRecording();
      image = await picture.toImage(page.originalWidth, page.originalHeight);
      // Release source & recording before PNG encoding to halve peak GPU VRAM.
      picture.dispose();
      picture = null;
      originalImage.dispose();
      originalImage = null;
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('无法编码图片');
      // R13: Preserve pre-validated fileNameOverride verbatim (no secondary
      // trim divergence between planning/dedupe and writing to disk).
      final resolvedName =
          (fileNameOverride != null && fileNameOverride.isNotEmpty)
              ? fileNameOverride
              : exportImageName(page, index, numbered: numbered);
      return RenderedExportImage(
        fileName: resolvedName,
        bytes: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        fontWarnings: List<String>.unmodifiable(fontWarnings),
      );
    } finally {
      painter?.releaseLayouts();
      image?.dispose();
      picture?.dispose();
      originalImage?.dispose();
    }
  }

  if (frozenStyles != null) {
    return frozenStyles.withLease(renderBody);
  }
  return renderBody();
}
