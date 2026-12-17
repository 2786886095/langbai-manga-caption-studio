import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'sticker_library.dart' show StickerAsset;

final Expando<String> _cachedStickerBase64 = Expando<String>();

String encodeStickerBytes(Uint8List bytes) =>
    _cachedStickerBase64[bytes] ??= base64Encode(bytes);
Uint8List decodeStickerBytes(String? value) =>
    value == null ? Uint8List(0) : base64Decode(value);

JSObject? get _bridge => globalContext.has('desktopBridge')
    ? globalContext['desktopBridge'] as JSObject?
    : null;
JSObject? get _storage {
  try {
    return globalContext['localStorage'] as JSObject?;
  } catch (_) {
    return null;
  }
}

Future<List<StickerAsset>> loadStickerLibrary() async {
  String? raw;
  final bridge = _bridge;
  try {
    if (bridge != null && bridge.has('loadStickerLibrary')) {
      final value = await bridge
          .callMethod<JSPromise<JSAny?>>('loadStickerLibrary'.toJS)
          .toDart;
      raw = (value as JSString?)?.toDart;
    } else {
      raw = (_storage?.callMethod<JSAny?>(
        'getItem'.toJS,
        'langbai-sticker-library'.toJS,
      ) as JSString?)
          ?.toDart;
    }
  } catch (_) {
    return const [];
  }
  if (raw == null || raw.isEmpty) return const [];
  try {
    final root = jsonDecode(raw);
    if (root is! Map<String, dynamic> ||
        root['format'] != 'langbai-sticker-library') return const [];
    final loaded = <StickerAsset>[];
    for (final item in (root['assets'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()) {
      try {
        loaded.add(StickerAsset.fromJson(item));
      } catch (_) {
        // Skip corrupt individual sticker rather than discarding the library.
      }
    }
    return loaded;
  } catch (_) {
    return const [];
  }
}

Future<void> saveStickerLibrary(List<StickerAsset> assets) async {
  final raw = jsonEncode({
    'format': 'langbai-sticker-library',
    'schemaVersion': 1,
    'assets': [for (final asset in assets) asset.toJson()],
  });
  final bridge = _bridge;
  if (bridge != null && bridge.has('saveStickerLibrary')) {
    await bridge
        .callMethod<JSPromise<JSAny?>>(
          'saveStickerLibrary'.toJS,
          {'json': raw}.jsify(),
        )
        .toDart;
  } else {
    try {
      _storage?.callMethod<JSAny?>(
        'setItem'.toJS,
        'langbai-sticker-library'.toJS,
        raw.toJS,
      );
    } catch (_) {
      // Ignore quota/private-mode storage failure in pure browser mode.
    }
  }
}
