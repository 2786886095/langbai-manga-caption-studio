import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'sticker_library.dart' show StickerAsset;

final Expando<String> _cachedStickerBase64Io = Expando<String>();
int _stickerWriteSeq = 0;

String encodeStickerBytes(Uint8List bytes) =>
    _cachedStickerBase64Io[bytes] ??= base64Encode(bytes);
Uint8List decodeStickerBytes(String? value) =>
    value == null ? Uint8List(0) : base64Decode(value);

Future<File> _libraryFile() async => File(
      '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}sticker-library.json',
    );

List<StickerAsset>? _parseStrictStickerLibrary(Object? root) {
  if (root is! Map<String, dynamic> ||
      root['format'] != 'langbai-sticker-library' ||
      root['assets'] is! List) {
    return null;
  }
  final loaded = <StickerAsset>[];
  for (final item in root['assets'] as List) {
    if (item is! Map<String, dynamic>) return null;
    // M7-08: Require non-empty string `id` and non-empty valid Base64 `bytes`
    // matching Electron's `isValidStickerLibraryJson` so corrupt primaries like
    // `{"format":"langbai-sticker-library","assets":[{}]}` fall back to `.bak`
    // instead of overwriting a healthy backup on the next save.
    final rawId = item['id'];
    final rawBytes = item['bytes'];
    if (rawId is! String ||
        rawId.trim().isEmpty ||
        rawBytes is! String ||
        rawBytes.isEmpty) {
      return null;
    }
    try {
      final decodedBytes = base64Decode(rawBytes);
      if (decodedBytes.isEmpty) return null;
      loaded.add(StickerAsset.fromJson(item));
    } catch (_) {
      return null;
    }
  }
  return loaded;
}

Future<List<StickerAsset>> loadStickerLibrary() async {
  final file = await _libraryFile();
  final candidates = [file, File('${file.path}.bak')];
  for (final candidate in candidates) {
    try {
      if (!await candidate.exists()) continue;
      final root = jsonDecode(await candidate.readAsString());
      final strict = _parseStrictStickerLibrary(root);
      if (strict != null) return strict;
    } catch (_) {
      // Try the previous complete library generation.
    }
  }
  for (final candidate in candidates) {
    try {
      if (!await candidate.exists()) continue;
      final root = jsonDecode(await candidate.readAsString());
      if (root is! Map<String, dynamic> ||
          root['format'] != 'langbai-sticker-library' ||
          root['assets'] is! List) {
        continue;
      }
      final loaded = <StickerAsset>[];
      for (final item in (root['assets'] as List)
          .whereType<Map<String, dynamic>>()) {
        try {
          loaded.add(StickerAsset.fromJson(item));
        } catch (_) {
          // Skip corrupt individual sticker rather than discarding the library.
        }
      }
      return loaded;
    } catch (_) {
      // Try the previous complete library generation.
    }
  }
  return const [];
}

Future<void> saveStickerLibrary(List<StickerAsset> assets) async {
  // M8-06: Reject invalid incoming candidates (empty ID or empty bytes) BEFORE
  // writing temp files or rotating `.bak` so a zero-byte file can never poison
  // the primary library and trigger fallback loss on next startup.
  for (final asset in assets) {
    if (asset.id.trim().isEmpty || asset.bytes.isEmpty) {
      throw const FormatException('贴纸素材数据无效（缺少标识或图片字节为空），已中止保存');
    }
  }
  final file = await _libraryFile();
  await file.parent.create(recursive: true);
  _stickerWriteSeq = (_stickerWriteSeq + 1) % 1000000;
  final temporary = File(
    '${file.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}-$_stickerWriteSeq',
  );
  await temporary.writeAsString(
    jsonEncode({
      'format': 'langbai-sticker-library',
      'schemaVersion': 1,
      'assets': [for (final asset in assets) asset.toJson()],
    }),
    flush: true,
  );
  final backup = File('${file.path}.bak');
  try {
    if (await file.exists()) {
      var primaryValid = false;
      try {
        final existingRoot = jsonDecode(await file.readAsString());
        primaryValid = _parseStrictStickerLibrary(existingRoot) != null;
      } catch (_) {
        primaryValid = false;
      }
      if (primaryValid) {
        await file.copy(backup.path);
      }
    }
    try {
      await temporary.rename(file.path);
    } on FileSystemException {
      if (await file.exists()) await file.delete();
      await temporary.rename(file.path);
    }
  } catch (_) {
    if (!await file.exists() && await backup.exists()) {
      try {
        await backup.copy(file.path);
      } catch (_) {}
    }
    if (await temporary.exists()) {
      try {
        await temporary.delete();
      } catch (_) {}
    }
    rethrow;
  }
}
