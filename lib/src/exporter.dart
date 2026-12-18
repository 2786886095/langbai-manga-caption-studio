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
  const RenderedExportImage({required this.fileName, required this.bytes});

  final String fileName;
  final Uint8List bytes;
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

Future<RenderedExportImage> renderPageForExport(
  ImagePage page,
  int index, {
  bool numbered = true,
  String? fileNameOverride,
}) async {
  ui.Image? originalImage;
  ui.Picture? picture;
  ui.Image? image;
  PagePainter? painter;
  try {
    if (page.placements.isNotEmpty) {
      try {
        await FontLibrary.instance.ensureFallbackFontsLoaded();
      } catch (_) {
        // Fallback preloading is best-effort in stripped test environments.
      }
    }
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
      await CustomTailLibrary.instance.ensureDecodedIds(customTailIds);
    }
    originalImage = await decodeOriginalImage(page.bytes);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final size =
        ui.Size(page.originalWidth.toDouble(), page.originalHeight.toDouble());
    painter = PagePainter(page: page, sourceImage: originalImage);
    painter.paint(canvas, size);
    picture = recorder.endRecording();
    image = await picture.toImage(page.originalWidth, page.originalHeight);
    // Release source & recording before PNG encoding to halve peak GPU VRAM.
    picture.dispose();
    picture = null;
    originalImage.dispose();
    originalImage = null;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('无法编码图片');
    final resolvedName =
        (fileNameOverride != null && fileNameOverride.trim().isNotEmpty)
            ? fileNameOverride.trim()
            : exportImageName(page, index, numbered: numbered);
    return RenderedExportImage(
      fileName: resolvedName,
      bytes: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  } finally {
    painter?.releaseLayouts();
    image?.dispose();
    picture?.dispose();
    originalImage?.dispose();
  }
}
