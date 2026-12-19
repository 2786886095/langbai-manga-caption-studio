bool get isMcpBridgeSupported => false;

Future<String?> getMcpStatusJson() async => null;

Future<String?> setMcpConfigJson({bool? enabled, int? port}) async => null;

Future<String?> getAgentActivityJson({int limit = 200}) async => null;

Future<void> clearAgentActivity() async {}

void subscribeMcpCommands(void Function(String rawJson) listener) {}

void sendMcpCommandResult(String id, String payloadJson) {}

void subscribeMcpActivities(void Function(String rawJson) listener) {}

void subscribeMcpStatus(void Function(String rawJson) listener) {}

void notifyMcpReady() {}

void subscribeBeforeClose(void Function(String requestId) listener) {}

void subscribeCloseCancelled(void Function(String requestId) listener) {}

void sendBeforeCloseAck(
  String requestId, {
  bool ok = true,
  String? error,
}) {}
