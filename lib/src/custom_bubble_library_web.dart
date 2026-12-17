import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'custom_bubble_library.dart'
    show
        CustomBubbleStyle,
        customBubbleLibraryFormat,
        customBubbleSchemaVersion;

JSObject? get _bridge => globalContext.has('desktopBridge')
    ? globalContext['desktopBridge'] as JSObject?
    : null;
JSObject get _storage => globalContext['localStorage'] as JSObject;

Future<List<CustomBubbleStyle>> loadCustomBubbleLibrary() async {
  String? raw;
  final bridge = _bridge;
  if (bridge != null && bridge.has('loadCustomBubbleLibrary')) {
    final value = await bridge
        .callMethod<JSPromise<JSAny?>>('loadCustomBubbleLibrary'.toJS)
        .toDart;
    raw = (value as JSString?)?.toDart;
  } else {
    raw = (_storage.callMethod<JSAny?>(
      'getItem'.toJS,
      customBubbleLibraryFormat.toJS,
    ) as JSString?)
        ?.toDart;
  }
  if (raw == null || raw.isEmpty) return const [];
  try {
    final root = jsonDecode(raw);
    if (root is! Map<String, dynamic> ||
        root['format'] != customBubbleLibraryFormat) {
      return const [];
    }
    final result = <CustomBubbleStyle>[];
    for (final item in (root['styles'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()) {
      try {
        result.add(CustomBubbleStyle.fromJson(item));
      } catch (_) {
        // Ignore single broken entry.
      }
    }
    return result;
  } catch (_) {
    return const [];
  }
}

Future<void> saveCustomBubbleLibrary(List<CustomBubbleStyle> styles) async {
  final raw = jsonEncode({
    'format': customBubbleLibraryFormat,
    'schemaVersion': customBubbleSchemaVersion,
    'styles': [for (final style in styles) style.toJson()],
  });
  final bridge = _bridge;
  if (bridge != null && bridge.has('saveCustomBubbleLibrary')) {
    await bridge
        .callMethod<JSPromise<JSAny?>>(
          'saveCustomBubbleLibrary'.toJS,
          {'json': raw}.jsify(),
        )
        .toDart;
  } else {
    _storage.callMethod<JSAny?>(
      'setItem'.toJS,
      customBubbleLibraryFormat.toJS,
      raw.toJS,
    );
  }
}
