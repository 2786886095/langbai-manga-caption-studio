import 'dart:js_interop';
import 'dart:js_interop_unsafe';

JSObject? get _desktopBridge {
  if (!globalContext.has('desktopBridge')) return null;
  final bridge = globalContext['desktopBridge'] as JSObject?;
  if (bridge == null || !bridge.has('getMcpStatus')) return null;
  return bridge;
}

bool get isMcpBridgeSupported => _desktopBridge != null;

Future<String?> getMcpStatusJson() async {
  final bridge = _desktopBridge;
  if (bridge == null) return null;
  final promise = bridge.callMethod<JSPromise<JSAny?>>('getMcpStatus'.toJS);
  final value = await promise.toDart;
  return (value as JSString?)?.toDart;
}

Future<String?> setMcpConfigJson({bool? enabled, int? port}) async {
  final bridge = _desktopBridge;
  if (bridge == null) return null;
  final request = <String, Object>{
    if (enabled != null) 'enabled': enabled,
    if (port != null) 'port': port,
  }.jsify()!;
  final promise =
      bridge.callMethod<JSPromise<JSAny?>>('setMcpConfig'.toJS, request);
  final value = await promise.toDart;
  return (value as JSString?)?.toDart;
}

Future<String?> getAgentActivityJson({int limit = 200}) async {
  final bridge = _desktopBridge;
  if (bridge == null) return null;
  final request = <String, Object>{'limit': limit}.jsify()!;
  final promise =
      bridge.callMethod<JSPromise<JSAny?>>('getAgentActivity'.toJS, request);
  final value = await promise.toDart;
  return (value as JSString?)?.toDart;
}

Future<void> clearAgentActivity() async {
  final bridge = _desktopBridge;
  if (bridge == null) return;
  final promise =
      bridge.callMethod<JSPromise<JSAny?>>('clearAgentActivity'.toJS);
  await promise.toDart;
}

JSFunction? _unsubscribeCommands;
JSFunction? _unsubscribeActivities;
JSFunction? _unsubscribeStatus;
JSFunction? _unsubscribeBeforeClose;
JSFunction? _unsubscribeCloseCancelled;

void subscribeBeforeClose(void Function(String requestId) listener) {
  final bridge = _desktopBridge;
  if (bridge == null || !bridge.has('onBeforeClose')) return;
  _unsubscribeBeforeClose?.callAsFunction();
  final jsCallback = ((JSString reqId) {
    listener(reqId.toDart);
  }).toJS;
  final unsub = bridge.callMethod<JSAny?>('onBeforeClose'.toJS, jsCallback);
  _unsubscribeBeforeClose =
      unsub.isA<JSFunction>() ? unsub as JSFunction : null;
}

void subscribeCloseCancelled(void Function(String requestId) listener) {
  final bridge = _desktopBridge;
  if (bridge == null || !bridge.has('onCloseCancelled')) return;
  _unsubscribeCloseCancelled?.callAsFunction();
  final jsCallback = ((JSString reqId) {
    listener(reqId.toDart);
  }).toJS;
  final unsub =
      bridge.callMethod<JSAny?>('onCloseCancelled'.toJS, jsCallback);
  _unsubscribeCloseCancelled =
      unsub.isA<JSFunction>() ? unsub as JSFunction : null;
}

void sendBeforeCloseAck(
  String requestId, {
  bool ok = true,
  String? error,
}) {
  final bridge = _desktopBridge;
  if (bridge == null || !bridge.has('sendBeforeCloseAck')) return;
  bridge.callMethod<JSAny?>(
    'sendBeforeCloseAck'.toJS,
    requestId.toJS,
    ok.toJS,
    (error ?? '').toJS,
  );
}

void subscribeMcpCommands(void Function(String rawJson) listener) {
  final bridge = _desktopBridge;
  if (bridge == null || !bridge.has('onMcpCommand')) return;
  _unsubscribeCommands?.callAsFunction();
  final jsCallback = ((JSString payload) {
    listener(payload.toDart);
  }).toJS;
  final unsub = bridge.callMethod<JSAny?>('onMcpCommand'.toJS, jsCallback);
  _unsubscribeCommands = unsub.isA<JSFunction>() ? unsub as JSFunction : null;
}

void sendMcpCommandResult(String id, String payloadJson) {
  final bridge = _desktopBridge;
  if (bridge == null || !bridge.has('sendMcpCommandResult')) return;
  bridge.callMethod<JSAny?>(
    'sendMcpCommandResult'.toJS,
    id.toJS,
    payloadJson.toJS,
  );
}

void subscribeMcpActivities(void Function(String rawJson) listener) {
  final bridge = _desktopBridge;
  if (bridge == null || !bridge.has('onMcpActivity')) return;
  _unsubscribeActivities?.callAsFunction();
  final jsCallback = ((JSString payload) {
    listener(payload.toDart);
  }).toJS;
  final unsub = bridge.callMethod<JSAny?>('onMcpActivity'.toJS, jsCallback);
  _unsubscribeActivities =
      unsub.isA<JSFunction>() ? unsub as JSFunction : null;
}

void subscribeMcpStatus(void Function(String rawJson) listener) {
  final bridge = _desktopBridge;
  if (bridge == null || !bridge.has('onMcpStatus')) return;
  _unsubscribeStatus?.callAsFunction();
  final jsCallback = ((JSString payload) {
    listener(payload.toDart);
  }).toJS;
  final unsub = bridge.callMethod<JSAny?>('onMcpStatus'.toJS, jsCallback);
  _unsubscribeStatus = unsub.isA<JSFunction>() ? unsub as JSFunction : null;
}

void notifyMcpReady() {
  final bridge = _desktopBridge;
  if (bridge == null || !bridge.has('notifyMcpReady')) return;
  bridge.callMethod<JSAny?>('notifyMcpReady'.toJS);
}
