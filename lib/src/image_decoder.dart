import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

class DecodedPreview {
  const DecodedPreview(this.image, this.originalWidth, this.originalHeight);

  final ui.Image image;
  final int originalWidth;
  final int originalHeight;
}

int previewDimensionForPageCount(int pageCount) {
  if (pageCount >= 80) return 384;
  if (pageCount >= 40) return 512;
  if (pageCount >= 20) return 640;
  return 768;
}

/// Reads original pixel dimensions directly from PNG/WebP/GIF headers (and
/// non-EXIF JPEGs) in O(1) without decoding the full raster. Returns `null`
/// for unknown formats or EXIF-rotated JPEGs so callers fall back safely.
({int width, int height})? _probeImageHeaderDimensions(Uint8List bytes) {
  final len = bytes.length;
  if (len < 16) return null;
  final data = ByteData.sublistView(bytes);

  // PNG: 8-byte signature + IHDR chunk (width @ 16, height @ 20, big-endian)
  if (len >= 24 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A &&
      bytes[12] == 0x49 &&
      bytes[13] == 0x48 &&
      bytes[14] == 0x44 &&
      bytes[15] == 0x52) {
    final w = data.getUint32(16, Endian.big);
    final h = data.getUint32(20, Endian.big);
    if (w > 0 && h > 0 && w <= 65535 && h <= 65535) {
      return (width: w, height: h);
    }
    return null;
  }

  // GIF87a / GIF89a
  if (len >= 10 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38) {
    final w = data.getUint16(6, Endian.little);
    final h = data.getUint16(8, Endian.little);
    if (w > 0 && h > 0) return (width: w, height: h);
    return null;
  }

  // WebP (RIFF .... WEBP)
  if (len >= 30 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    // VP8X extended header (may carry EXIF orientation; skip if EXIF flag 0x08 set)
    if (bytes[12] == 0x56 &&
        bytes[13] == 0x50 &&
        bytes[14] == 0x38 &&
        bytes[15] == 0x58) {
      if ((bytes[20] & 0x08) != 0) return null;
      final w = 1 + (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16));
      final h = 1 + (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16));
      if (w > 0 && h > 0) return (width: w, height: h);
    } else if (bytes[12] == 0x56 &&
        bytes[13] == 0x50 &&
        bytes[14] == 0x38 &&
        bytes[15] == 0x20 &&
        bytes[23] == 0x9D &&
        bytes[24] == 0x01 &&
        bytes[25] == 0x2A) {
      final w = data.getUint16(26, Endian.little) & 0x3FFF;
      final h = data.getUint16(28, Endian.little) & 0x3FFF;
      if (w > 0 && h > 0) return (width: w, height: h);
    } else if (bytes[12] == 0x56 &&
        bytes[13] == 0x50 &&
        bytes[14] == 0x38 &&
        bytes[15] == 0x4C &&
        bytes[20] == 0x2F) {
      final bits = data.getUint32(21, Endian.little);
      final w = (bits & 0x3FFF) + 1;
      final h = ((bits >> 14) & 0x3FFF) + 1;
      if (w > 0 && h > 0) return (width: w, height: h);
    }
    return null;
  }

  // JPEG (skip fast path if EXIF APP1 is present so auto-orientation stays exact)
  if (bytes[0] == 0xFF && bytes[1] == 0xD8) {
    var offset = 2;
    while (offset + 4 < len) {
      if (bytes[offset] != 0xFF) return null;
      while (offset < len && bytes[offset] == 0xFF) {
        offset++;
      }
      if (offset >= len) return null;
      final marker = bytes[offset++];
      if (marker == 0xD9 || marker == 0xDA) return null; // EOI / SOS
      if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) continue;
      if (offset + 2 > len) return null;
      final segLen = data.getUint16(offset, Endian.big);
      if (segLen < 2 || offset + segLen > len) return null;
      if (marker == 0xE1) {
        // APP1 (potential EXIF orientation) -> let full decoder handle orientation.
        return null;
      }
      if (marker == 0xC0 ||
          marker == 0xC1 ||
          marker == 0xC2 ||
          marker == 0xC3) {
        if (segLen < 7) return null;
        final h = data.getUint16(offset + 3, Endian.big);
        final w = data.getUint16(offset + 5, Endian.big);
        if (w > 0 && h > 0) return (width: w, height: h);
        return null;
      }
      offset += segLen;
    }
  }
  return null;
}

/// Decodes a memory-friendly editing preview while preserving source dimensions.
/// Works identically across CanvasKit Web (where `ImageDescriptor.encoded` is
/// unavailable) and native Dart VM.
Future<DecodedPreview> decodeImagePreview(
  Uint8List bytes, {
  int maxDimension = 768,
}) async {
  final headerDims = _probeImageHeaderDimensions(bytes);
  if (headerDims != null) {
    final originalWidth = headerDims.width;
    final originalHeight = headerDims.height;
    final longest =
        originalWidth > originalHeight ? originalWidth : originalHeight;
    ui.Codec? codec;
    try {
      if (longest <= maxDimension || longest <= 0) {
        codec = await ui.instantiateImageCodec(bytes);
      } else {
        final scale = maxDimension / longest;
        final targetWidth =
            (originalWidth * scale).round().clamp(1, originalWidth);
        final targetHeight =
            (originalHeight * scale).round().clamp(1, originalHeight);
        codec = await ui.instantiateImageCodec(
          bytes,
          targetWidth: targetWidth,
          targetHeight: targetHeight,
        );
      }
      final frame = await codec.getNextFrame();
      return DecodedPreview(frame.image, originalWidth, originalHeight);
    } finally {
      codec?.dispose();
    }
  }

  // Fallback for EXIF-oriented JPEGs or exotic image formats: decode original
  // and downsample cleanly without leaking codec or picture handles.
  final original = await decodeOriginalImage(bytes);
  final originalWidth = original.width;
  final originalHeight = original.height;
  final longest =
      originalWidth > originalHeight ? originalWidth : originalHeight;
  if (longest <= maxDimension || longest <= 0) {
    return DecodedPreview(original, originalWidth, originalHeight);
  }
  final scale = maxDimension / longest;
  final targetWidth = (originalWidth * scale).round().clamp(1, originalWidth);
  final targetHeight =
      (originalHeight * scale).round().clamp(1, originalHeight);
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawImageRect(
    original,
    ui.Rect.fromLTWH(
      0,
      0,
      originalWidth.toDouble(),
      originalHeight.toDouble(),
    ),
    ui.Rect.fromLTWH(0, 0, targetWidth.toDouble(), targetHeight.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  try {
    final preview = await picture.toImage(targetWidth, targetHeight);
    return DecodedPreview(preview, originalWidth, originalHeight);
  } finally {
    picture.dispose();
    original.dispose();
  }
}

Future<ui.Image> decodeOriginalImage(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final frame = await codec.getNextFrame();
    return frame.image;
  } finally {
    codec.dispose();
  }
}

Future<String> encodeThumbnailBase64(
  ui.Image source, {
  int maxDimension = 220,
}) async {
  final longest = source.width > source.height ? source.width : source.height;
  final scale = longest > maxDimension ? maxDimension / longest : 1.0;
  final width = (source.width * scale).round().clamp(1, source.width);
  final height = (source.height * scale).round().clamp(1, source.height);
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawImageRect(
    source,
    ui.Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble()),
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  late final ui.Image thumbnail;
  try {
    thumbnail = await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
  try {
    final data = await thumbnail.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('Unable to encode project thumbnail');
    return base64Encode(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  } finally {
    thumbnail.dispose();
  }
}
