import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'custom_tail_library.dart'
    show CustomTailStyle, customTailLibraryFormat, customTailSchemaVersion;

JSObject? get _bridge => globalContext.has('desktopBridge')
    ? globalContext['desktopBridge'] as JSObject?
    : null;
JSObject get _storage => globalContext['localStorage'] as JSObject;

Future<List<CustomTailStyle>> loadCustomTailLibrary() async {
  String? raw;
  final bridge = _bridge;
  if (bridge != null && bridge.has('loadCustomTailLibrary')) {
    final value = await bridge
        .callMethod<JSPromise<JSAny?>>('loadCustomTailLibrary'.toJS)
        .toDart;
    raw = (value as JSString?)?.toDart;
  } else {
    try {
      raw = (_storage.callMethod<JSAny?>(
        'getItem'.toJS,
        customTailLibraryFormat.toJS,
      ) as JSString?)
          ?.toDart;
    } catch (_) {
      return const [];
    }
  }
  if (raw == null || raw.isEmpty) return const [];
  try {
    final root = jsonDecode(raw);
    if (root is! Map<String, dynamic> ||
        root['format'] != customTailLibraryFormat) {
      return const [];
    }
    final result = <CustomTailStyle>[];
    for (final item in (root['styles'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()) {
      try {
        result.add(CustomTailStyle.fromJson(item));
      } catch (_) {
        // Ignore single damaged entry.
      }
    }
    return result;
  } catch (_) {
    return const [];
  }
}

Future<void> saveCustomTailLibrary(
  List<CustomTailStyle> styles, {
  bool isRollback = false,
}) async {
  final raw = jsonEncode({
    'format': customTailLibraryFormat,
    'schemaVersion': customTailSchemaVersion,
    'styles': [for (final style in styles) style.toJson()],
  });
  final bridge = _bridge;
  if (bridge != null && bridge.has('saveCustomTailLibrary')) {
    await bridge
        .callMethod<JSPromise<JSAny?>>(
          'saveCustomTailLibrary'.toJS,
          {'json': raw, if (isRollback) 'isRollback': true}.jsify(),
        )
        .toDart;
  } else {
    try {
      _storage.callMethod<JSAny?>(
        'setItem'.toJS,
        customTailLibraryFormat.toJS,
        raw.toJS,
      );
    } catch (error) {
      throw StateError('浏览器本地存储空间不足或已禁用，自定义尾巴库未能保存（建议减少图片体积或改用桌面版）：$error');
    }
  }
}
