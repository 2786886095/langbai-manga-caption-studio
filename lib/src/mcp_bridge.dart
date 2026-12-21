import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import 'ai_bubble_policy.dart';
import 'app_settings.dart';
import 'bcs_script_exporter.dart';
import 'bubble_frame_editor_dialog.dart';
import 'bubble_painter.dart';
import 'custom_bubble_library.dart';
import 'custom_tail_library.dart';
import 'font_library.dart';
import 'image_decoder.dart';
import 'interactive_bubble_guide.dart';
import 'models.dart';
import 'project_document.dart';
import 'sticker_library.dart';
import 'text_layout_service.dart';
import 'mcp_bridge_stub.dart'
    if (dart.library.js_interop) 'mcp_bridge_web.dart' as platform_mcp;

@immutable
class McpServerStatus {
  const McpServerStatus({
    required this.supported,
    required this.enabled,
    required this.running,
    this.host = '127.0.0.1',
    this.port = 41835,
    this.url = 'http://127.0.0.1:41835/mcp',
    this.stdioScriptPath = '',
    this.bridgeMetaPath = '',
    this.activityLogPath = '',
    this.toolCount = 0,
    this.activityCount = 0,
    this.lastError = '',
    this.stdioConfigSnippet = '',
    this.httpConfigSnippet = '',
  });

  final bool supported;
  final bool enabled;
  final bool running;
  final String host;
  final int port;
  final String url;
  final String stdioScriptPath;
  final String bridgeMetaPath;
  final String activityLogPath;
  final int toolCount;
  final int activityCount;
  final String lastError;
  final String stdioConfigSnippet;
  final String httpConfigSnippet;

  static const unsupported = McpServerStatus(
    supported: false,
    enabled: false,
    running: false,
  );

  factory McpServerStatus.fromJson(Map<String, dynamic> json) =>
      McpServerStatus(
        supported: true,
        enabled: json['enabled'] == true,
        running: json['running'] == true,
        host: json['host']?.toString() ?? '127.0.0.1',
        port: (json['port'] as num?)?.toInt() ?? 41835,
        url: json['url']?.toString() ?? 'http://127.0.0.1:41835/mcp',
        stdioScriptPath: json['stdioScriptPath']?.toString() ?? '',
        bridgeMetaPath: json['bridgeMetaPath']?.toString() ?? '',
        activityLogPath: json['activityLogPath']?.toString() ?? '',
        toolCount: (json['toolCount'] as num?)?.toInt() ?? 0,
        activityCount: (json['activityCount'] as num?)?.toInt() ?? 0,
        lastError: json['lastError']?.toString() ?? '',
        stdioConfigSnippet: json['stdioConfigSnippet']?.toString() ?? '',
        httpConfigSnippet: json['httpConfigSnippet']?.toString() ?? '',
      );
}

@immutable
class AgentActivityEntry {
  const AgentActivityEntry({
    required this.id,
    required this.timestamp,
    required this.client,
    required this.tool,
    required this.category,
    required this.isMutation,
    required this.summary,
    required this.status,
    required this.durationMs,
    this.projectId,
    this.projectName,
    this.args = const {},
    this.resultSummary,
    this.error,
  });

  final String id;
  final DateTime timestamp;
  final String client;
  final String tool;
  final String category;
  final bool isMutation;
  final String summary;
  final String status;
  final int durationMs;
  final String? projectId;
  final String? projectName;
  final Map<String, dynamic> args;
  final String? resultSummary;
  final String? error;

  bool get isOk => status == 'ok';

  factory AgentActivityEntry.fromJson(Map<String, dynamic> json) {
    final rawArgs = json['args'];
    return AgentActivityEntry(
      id: json['id']?.toString() ?? '',
      timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ??
          DateTime.now(),
      client: json['client']?.toString() ?? 'external-agent',
      tool: json['tool']?.toString() ?? '',
      category: json['category']?.toString() ?? 'other',
      isMutation: json['isMutation'] == true,
      summary: json['summary']?.toString() ?? '',
      status: json['status']?.toString() ?? 'ok',
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      projectId: json['projectId']?.toString(),
      projectName: json['projectName']?.toString(),
      args: rawArgs is Map<String, dynamic>
          ? rawArgs
          : rawArgs is Map
              ? Map<String, dynamic>.from(rawArgs)
              : const {},
      resultSummary: json['resultSummary']?.toString(),
      error: json['error']?.toString(),
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'timestamp': timestamp.toUtc().toIso8601String(),
        'client': client,
        'tool': tool,
        'category': category,
        'isMutation': isMutation,
        'summary': summary,
        'status': status,
        'durationMs': durationMs,
        if (projectId != null) 'projectId': projectId,
        if (projectName != null) 'projectName': projectName,
        'args': args,
        if (resultSummary != null) 'resultSummary': resultSummary,
        if (error != null) 'error': error,
      };
}

typedef McpCommandHandler = Future<Map<String, dynamic>> Function(
  String tool,
  Map<String, dynamic> args,
);

enum AgentCheckpointScope { workspace, customBubbles, customTails, aiPolicy }

/// Live bridge between the currently open [WorkspaceScreen] undo/redo history
/// and the [AgentActivityDialog] timeline rollback/restore UI.
class AgentWorkspaceHistoryDelegate {
  const AgentWorkspaceHistoryDelegate({
    required this.projectId,
    required this.captureSnapshot,
    required this.restoreSnapshot,
    required this.canUndo,
    required this.canRedo,
    required this.undoCount,
    required this.redoCount,
    required this.lastUndoLabel,
    required this.lastRedoLabel,
    required this.undo,
    required this.redo,
    this.ensureReady,
    this.consumeLastCommitPair,
    this.syncLastCommandAfterAiStates,
    this.bindCheckpointToLastCommit,
    this.documentRevision,
  });

  final String Function() projectId;
  final ProjectDocument? Function() captureSnapshot;
  final void Function(ProjectDocument snapshot, {required String label})
      restoreSnapshot;
  final bool Function() canUndo;
  final bool Function() canRedo;
  final int Function() undoCount;
  final int Function() redoCount;
  final String? Function() lastUndoLabel;
  final String? Function() lastRedoLabel;
  final void Function() undo;
  final void Function() redo;
  final FutureOr<void> Function()? ensureReady;
  final ({ProjectDocument before, ProjectDocument after})? Function()?
      consumeLastCommitPair;
  final void Function()? syncLastCommandAfterAiStates;
  /// F17: Binds [activityId] to the exact DocumentCommand produced by this MCP
  /// commit and returns `true` if the user ALREADY undid that command before
  /// the async tool call returned.
  final bool Function(String activityId)? bindCheckpointToLastCommit;
  final int Function()? documentRevision;
}

class AgentTimelineConflictException implements Exception {
  const AgentTimelineConflictException(
    this.message, {
    this.conflicts = const [],
    this.activityId,
    this.isRevert = true,
    this.conflictToken,
  });

  final String message;
  final List<String> conflicts;
  final String? activityId;
  final bool isRevert;
  final String? conflictToken;

  @override
  String toString() => message;
}

/// Immutable before/after checkpoint captured automatically for a mutating MCP
/// tool execution so the user can both revert ("撤回") to before this step and
/// restore ("回调") to after this step at any point during the session.
@immutable
class AgentMutationCheckpoint {
  const AgentMutationCheckpoint({
    required this.activityId,
    required this.tool,
    required this.scope,
    this.summary = '',
    this.projectId,
    this.beforeWorkspace,
    this.afterWorkspace,
    this.beforeBubbles,
    this.afterBubbles,
    this.beforeTails,
    this.afterTails,
    this.bubbleBeforeById,
    this.bubbleAfterById,
    this.tailBeforeById,
    this.tailAfterById,
    this.beforePolicy,
    this.afterPolicy,
    this.reverted = false,
  });

  final String activityId;
  final String tool;
  final AgentCheckpointScope scope;
  final String summary;
  final String? projectId;
  final ProjectDocument? beforeWorkspace;
  final ProjectDocument? afterWorkspace;
  final List<CustomBubbleStyle>? beforeBubbles;
  final List<CustomBubbleStyle>? afterBubbles;
  final List<CustomTailStyle>? beforeTails;
  final List<CustomTailStyle>? afterTails;
  /// Scoped per-ID deltas actually written by this AI tool (R02):
  /// `null` value means the ID did not exist in that state.
  final Map<String, CustomBubbleStyle?>? bubbleBeforeById;
  final Map<String, CustomBubbleStyle?>? bubbleAfterById;
  final Map<String, CustomTailStyle?>? tailBeforeById;
  final Map<String, CustomTailStyle?>? tailAfterById;
  final AiBubblePolicy? beforePolicy;
  final AiBubblePolicy? afterPolicy;
  final bool reverted;

  String get displayLabel => summary.isNotEmpty ? summary : tool;

  AgentMutationCheckpoint copyWith({bool? reverted}) => AgentMutationCheckpoint(
        activityId: activityId,
        tool: tool,
        scope: scope,
        summary: summary,
        projectId: projectId,
        beforeWorkspace: beforeWorkspace,
        afterWorkspace: afterWorkspace,
        beforeBubbles: beforeBubbles,
        afterBubbles: afterBubbles,
        beforeTails: beforeTails,
        afterTails: afterTails,
        bubbleBeforeById: bubbleBeforeById,
        bubbleAfterById: bubbleAfterById,
        tailBeforeById: tailBeforeById,
        tailAfterById: tailAfterById,
        beforePolicy: beforePolicy,
        afterPolicy: afterPolicy,
        reverted: reverted ?? this.reverted,
      );
}

class _LibraryToolDelta {
  final Map<String, CustomBubbleStyle?> bubbleBeforeById = {};
  final Map<String, CustomBubbleStyle?> bubbleAfterById = {};
  final Map<String, CustomTailStyle?> tailBeforeById = {};
  final Map<String, CustomTailStyle?> tailAfterById = {};
  AiBubblePolicy? beforePolicy;
  AiBubblePolicy? afterPolicy;
}

/// Global live coordinator between the Electron MCP server and the active
/// Flutter screens (ProjectHubScreen + WorkspaceScreen).
class McpBridgeController {
  McpBridgeController._();
  static final McpBridgeController instance = McpBridgeController._();

  static const int _maxCheckpoints = 80;

  static const Set<String> _mutatingWorkspaceTools = {
    'import_images',
    'insert_images',
    'replace_page_image',
    'reorder_pages',
    'delete_page',
    'set_page_approved',
    'import_bcs_script',
    'add_bubble',
    'update_bubble',
    'batch_update_bubbles',
    'delete_bubble',
    'duplicate_bubble',
    'reorder_bubbles',
    'auto_relayout',
    'add_sticker_from_file',
    'update_sticker',
    'delete_sticker',
  };

  static const Set<String> _mutatingBubbleLibraryTools = {
    'import_custom_bubble_image',
    'update_custom_bubble',
    'create_custom_bubble_from_recipe',
    'import_custom_bubble_pack',
    'delete_custom_bubble',
  };

  static const Set<String> _mutatingTailLibraryTools = {
    'create_custom_tail',
    'import_custom_tail_image',
    'update_custom_tail',
    'import_custom_tail_pack',
    'delete_custom_tail',
  };

  final ValueNotifier<McpServerStatus> status =
      ValueNotifier<McpServerStatus>(McpServerStatus.unsupported);
  final ValueNotifier<List<AgentActivityEntry>> activities =
      ValueNotifier<List<AgentActivityEntry>>(const []);
  final ValueNotifier<int> unreadMutationCount = ValueNotifier<int>(0);
  final ValueNotifier<AgentActivityEntry?> latestActivity =
      ValueNotifier<AgentActivityEntry?>(null);
  final ValueNotifier<int> checkpointRevision = ValueNotifier<int>(0);
  final ValueNotifier<int> policyRevision = ValueNotifier<int>(0);
  AiBubblePolicy? _latestPolicy;
  AiBubblePolicy? get latestPolicy => _latestPolicy;

  bool _initialized = false;
  bool _closingWindow = false;
  String? _activeCloseRequestId;
  McpCommandHandler? _hubHandler;
  Object? _hubHandlerToken;
  McpCommandHandler? _workspaceHandler;
  Object? _workspaceHandlerToken;
  AgentWorkspaceHistoryDelegate? _workspaceHistory;
  Object? _workspaceLifecycleToken;
  Future<void> Function()? _closeActiveWorkspaceSilently;
  Future<void> Function({bool lockAfterFlush, String? lockOwner})?
      _flushActiveWorkspaceBeforeSwitch;
  void Function({String? lockOwner})? _unlockActiveWorkspaceSwitch;
  Future<bool> Function({String? targetProjectId})?
      _suspendActiveWorkspaceForDelete;
  void Function()? _resumeActiveWorkspaceAfterDeleteFailed;
  String? _readyWorkspaceProjectId;
  final List<({String projectId, Completer<void> completer})>
      _workspaceReadyWaiters = [];
  Future<void>? _commandQueue;
  final Map<String, AgentMutationCheckpoint> _checkpoints = {};
  final List<String> _checkpointOrder = [];

  bool get isSupported => platform_mcp.isMcpBridgeSupported;

  String? get activeWorkspaceProjectId => _workspaceHistory?.projectId();

  Iterable<ProjectDocument> checkpointDocumentsForProject(
    String projectId,
  ) sync* {
    for (final cp in _checkpoints.values) {
      if (cp.projectId != projectId) continue;
      if (cp.beforeWorkspace != null) yield cp.beforeWorkspace!;
      if (cp.afterWorkspace != null) yield cp.afterWorkspace!;
    }
  }

  void registerWorkspaceLifecycle({
    required Future<void> Function() closeSilently,
    Future<void> Function({bool lockAfterFlush, String? lockOwner})?
        flushBeforeSwitch,
    void Function({String? lockOwner})? unlockSwitch,
    Future<bool> Function({String? targetProjectId})? suspendForDelete,
    void Function()? resumeAfterDeleteFailed,
    Object? token,
  }) {
    _workspaceLifecycleToken = token;
    _closeActiveWorkspaceSilently = closeSilently;
    _flushActiveWorkspaceBeforeSwitch = flushBeforeSwitch;
    _unlockActiveWorkspaceSwitch = unlockSwitch;
    _suspendActiveWorkspaceForDelete = suspendForDelete;
    _resumeActiveWorkspaceAfterDeleteFailed = resumeAfterDeleteFailed;
  }

  void unregisterWorkspaceLifecycle(
    Future<void> Function() closeSilently, {
    Future<void> Function({bool lockAfterFlush, String? lockOwner})?
        flushBeforeSwitch,
    void Function({String? lockOwner})? unlockSwitch,
    Future<bool> Function({String? targetProjectId})? suspendForDelete,
    void Function()? resumeAfterDeleteFailed,
    Object? token,
  }) {
    // M-04: Never rely on `identical()` between Dart instance-method tear-offs
    // because dart2js allocates a fresh closure object per tear-off getter!
    if (token != null) {
      if (identical(_workspaceLifecycleToken, token)) {
        _workspaceLifecycleToken = null;
        _closeActiveWorkspaceSilently = null;
        _flushActiveWorkspaceBeforeSwitch = null;
        _unlockActiveWorkspaceSwitch = null;
        _suspendActiveWorkspaceForDelete = null;
        _resumeActiveWorkspaceAfterDeleteFailed = null;
      }
      return;
    }
    if (_closeActiveWorkspaceSilently == closeSilently) {
      _closeActiveWorkspaceSilently = null;
    }
    if (flushBeforeSwitch != null &&
        _flushActiveWorkspaceBeforeSwitch == flushBeforeSwitch) {
      _flushActiveWorkspaceBeforeSwitch = null;
    }
    if (unlockSwitch != null &&
        _unlockActiveWorkspaceSwitch == unlockSwitch) {
      _unlockActiveWorkspaceSwitch = null;
    }
    if (suspendForDelete != null &&
        _suspendActiveWorkspaceForDelete == suspendForDelete) {
      _suspendActiveWorkspaceForDelete = null;
    }
    if (resumeAfterDeleteFailed != null &&
        _resumeActiveWorkspaceAfterDeleteFailed == resumeAfterDeleteFailed) {
      _resumeActiveWorkspaceAfterDeleteFailed = null;
    }
  }

  Future<void> flushActiveWorkspaceBeforeSwitch({
    bool lockAfterFlush = false,
    String? lockOwner,
  }) async {
    final flusher = _flushActiveWorkspaceBeforeSwitch;
    if (flusher != null) {
      await flusher(lockAfterFlush: lockAfterFlush, lockOwner: lockOwner);
    }
  }

  void unlockActiveWorkspaceSwitch({String? lockOwner}) {
    _unlockActiveWorkspaceSwitch?.call(lockOwner: lockOwner);
  }

  Object? get activeWorkspaceLifecycleToken => _workspaceLifecycleToken;

  Future<bool> suspendActiveWorkspaceForDelete({String? targetProjectId}) async {
    final suspender = _suspendActiveWorkspaceForDelete;
    if (suspender != null) {
      return await suspender(targetProjectId: targetProjectId);
    }
    return false;
  }

  void resumeActiveWorkspaceAfterDeleteFailed() {
    _resumeActiveWorkspaceAfterDeleteFailed?.call();
  }

  Completer<void>? _workspaceDisposeWaiter;

  Future<void> waitForWorkspaceDisposed({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (_workspaceHandler == null && _workspaceHistory == null) return;
    final waiter = _workspaceDisposeWaiter ??= Completer<void>();
    try {
      await waiter.future.timeout(timeout);
    } catch (_) {
      // Proceed defensively if route exit took abnormally long.
    }
  }

  void notifyWorkspaceReady(String projectId) {
    _readyWorkspaceProjectId = projectId;
    final matched = _workspaceReadyWaiters
        .where((w) => w.projectId == projectId)
        .toList();
    _workspaceReadyWaiters.removeWhere((w) => w.projectId == projectId);
    for (final waiter in matched) {
      if (!waiter.completer.isCompleted) waiter.completer.complete();
    }
  }

  void notifyWorkspaceLoadFailed(String projectId, Object error) {
    if (_readyWorkspaceProjectId == projectId) {
      _readyWorkspaceProjectId = null;
    }
    final matched = _workspaceReadyWaiters
        .where((w) => w.projectId == projectId)
        .toList();
    _workspaceReadyWaiters.removeWhere((w) => w.projectId == projectId);
    for (final waiter in matched) {
      if (!waiter.completer.isCompleted) {
        waiter.completer.completeError(StateError('工程加载失败：$error'));
      }
    }
  }

  Future<void> waitForWorkspaceReady(
    String projectId, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_readyWorkspaceProjectId == projectId &&
        _workspaceHistory?.projectId() == projectId &&
        _workspaceHandler != null) {
      return;
    }
    final completer = Completer<void>();
    final entry = (projectId: projectId, completer: completer);
    _workspaceReadyWaiters.add(entry);
    try {
      await completer.future.timeout(timeout);
    } catch (_) {
      _workspaceReadyWaiters.remove(entry);
      rethrow;
    }
  }

  Future<void> closeActiveWorkspaceWithoutSaving({
    String? expectedProjectId,
    Object? expectedToken,
  }) async {
    if (expectedToken != null &&
        !identical(_workspaceLifecycleToken, expectedToken)) {
      return;
    }
    if (expectedProjectId != null &&
        activeWorkspaceProjectId != expectedProjectId) {
      return;
    }
    final closer = _closeActiveWorkspaceSilently;
    if (closer != null) {
      await closer();
    }
  }

  void registerHubHandler(McpCommandHandler handler, {Object? token}) {
    _hubHandler = handler;
    _hubHandlerToken = token;
  }

  void unregisterHubHandler(McpCommandHandler handler, {Object? token}) {
    final matches = token != null
        ? identical(_hubHandlerToken, token)
        : _hubHandler == handler;
    if (matches) {
      _hubHandler = null;
      _hubHandlerToken = null;
    }
  }

  void registerWorkspaceHandler(McpCommandHandler handler, {Object? token}) {
    _workspaceHandler = handler;
    _workspaceHandlerToken = token;
  }

  void unregisterWorkspaceHandler(McpCommandHandler handler, {Object? token}) {
    // M-04: Match by explicit registration token (or `==`, never tear-off `identical`).
    final matches = token != null
        ? identical(_workspaceHandlerToken, token)
        : _workspaceHandler == handler;
    if (matches) {
      _workspaceHandler = null;
      _workspaceHandlerToken = null;
      _readyWorkspaceProjectId = null;
      final waiter = _workspaceDisposeWaiter;
      _workspaceDisposeWaiter = null;
      if (waiter != null && !waiter.isCompleted) {
        waiter.complete();
      }
    }
  }

  void registerWorkspaceHistoryDelegate(
    AgentWorkspaceHistoryDelegate delegate,
  ) {
    _workspaceHistory = delegate;
    checkpointRevision.value++;
  }

  void unregisterWorkspaceHistoryDelegate(
    AgentWorkspaceHistoryDelegate delegate, {
    String? clearProjectId,
  }) {
    if (identical(_workspaceHistory, delegate)) {
      _workspaceHistory = null;
    }
    if (clearProjectId != null &&
        clearProjectId != _workspaceHistory?.projectId()) {
      clearWorkspaceCheckpoints(clearProjectId);
      return;
    }
    checkpointRevision.value++;
  }

  /// Drops in-memory workspace [ProjectDocument] checkpoints belonging to a
  /// closed workspace so disposed image pools are never referenced again.
  void clearWorkspaceCheckpoints(String projectId) {
    final toRemove = <String>[];
    for (final entry in _checkpoints.entries) {
      if (entry.value.scope == AgentCheckpointScope.workspace &&
          entry.value.projectId == projectId) {
        toRemove.add(entry.key);
      }
    }
    for (final id in toRemove) {
      _checkpoints.remove(id);
      _checkpointOrder.remove(id);
    }
    checkpointRevision.value++;
  }

  void notifyHistoryChanged() {
    checkpointRevision.value++;
  }

  AgentMutationCheckpoint? checkpointFor(String activityId) =>
      _checkpoints[activityId];

  bool _isCheckpointApplicable(AgentMutationCheckpoint cp) {
    if (cp.scope != AgentCheckpointScope.workspace) return true;
    final ws = _workspaceHistory;
    if (ws == null) return false;
    return cp.projectId == null || ws.projectId() == cp.projectId;
  }

  /// Active (non-reverted) AI mutation checkpoints applicable in current context,
  /// ordered oldest -> newest. Strictly excludes user's manual edits.
  List<AgentMutationCheckpoint> get _activeAiCheckpoints => [
        for (final id in _checkpointOrder)
          if (_checkpoints[id] case final cp?
              when !cp.reverted && _isCheckpointApplicable(cp))
            cp,
      ];

  /// Reverted AI mutation checkpoints that sit ahead of the latest active AI
  /// step in their scope, ordered oldest -> newest for chronological redo.
  List<AgentMutationCheckpoint> get _redoableAiCheckpoints {
    final lastActiveIdxByKey = <String, int>{};
    String scopeKey(AgentMutationCheckpoint cp) =>
        '${cp.scope.name}:${cp.projectId ?? ''}';
    for (var i = 0; i < _checkpointOrder.length; i++) {
      final cp = _checkpoints[_checkpointOrder[i]];
      if (cp != null && !cp.reverted && _isCheckpointApplicable(cp)) {
        lastActiveIdxByKey[scopeKey(cp)] = i;
      }
    }
    return [
      for (var i = 0; i < _checkpointOrder.length; i++)
        if (_checkpoints[_checkpointOrder[i]] case final cp?
            when cp.reverted &&
                _isCheckpointApplicable(cp) &&
                i > (lastActiveIdxByKey[scopeKey(cp)] ?? -1))
          cp,
    ];
  }

  bool get hasActiveWorkspaceHistory => _workspaceHistory != null;

  /// Strictly tracks AI/Agent mutations only (never user's manual edits).
  bool get canAiUndo => _activeAiCheckpoints.isNotEmpty;

  /// Strictly tracks reverted AI/Agent mutations only.
  bool get canAiRedo => _redoableAiCheckpoints.isNotEmpty;

  int get aiUndoCount => _activeAiCheckpoints.length;

  int get aiRedoCount => _redoableAiCheckpoints.length;

  String? get lastAiUndoLabel =>
      _activeAiCheckpoints.isEmpty ? null : _activeAiCheckpoints.last.displayLabel;

  String? get lastAiRedoLabel => _redoableAiCheckpoints.isEmpty
      ? null
      : _redoableAiCheckpoints.first.displayLabel;

  /// Reverts ONLY the most recent active AI mutation (preserving unrelated
  /// manual user edits via three-way merge; throws
  /// [AgentTimelineConflictException] if the same field/page was manually edited
  /// afterwards unless [forceOverwrite] is true).
  Future<String?> performAiUndo({bool forceOverwrite = false}) async {
    final active = _activeAiCheckpoints;
    if (active.isEmpty) return null;
    final target = active.last;
    await revertActivity(target.activityId, forceOverwrite: forceOverwrite);
    return '已撤回 AI 操作：${target.displayLabel}';
  }

  /// Restores ONLY the next reverted AI mutation in chronological order.
  Future<String?> performAiRedo({bool forceOverwrite = false}) async {
    final redoable = _redoableAiCheckpoints;
    if (redoable.isEmpty) return null;
    final target = redoable.first;
    await restoreActivity(target.activityId, forceOverwrite: forceOverwrite);
    return '已回调 AI 操作：${target.displayLabel}';
  }

  static bool _isSameTimelineFamily(
    AgentCheckpointScope a,
    AgentCheckpointScope b,
  ) {
    if (a == b) return true;
    // M9-01: Custom bubbles and custom tails share one coupled dual-library
    // timeline (combo packs & tail references span both scopes), so starting a
    // new active branch in either library MUST prune abandoned reverted redo
    // steps across BOTH scopes!
    final aDual = a == AgentCheckpointScope.customBubbles ||
        a == AgentCheckpointScope.customTails;
    final bDual = b == AgentCheckpointScope.customBubbles ||
        b == AgentCheckpointScope.customTails;
    return aDual && bDual;
  }

  void _storeCheckpoint(AgentMutationCheckpoint checkpoint) {
    // M06 & M9-01: Only prune an abandoned reverted redo branch when recording
    // an active new branch — NEVER when a late-returning async tool records an
    // already-reverted checkpoint (after user pressed Ctrl+Z before return).
    if (!checkpoint.reverted) {
      final obsoleteIds = <String>[];
      for (final id in _checkpointOrder) {
        final existing = _checkpoints[id];
        if (existing != null &&
            existing.reverted &&
            _isSameTimelineFamily(existing.scope, checkpoint.scope) &&
            existing.projectId == checkpoint.projectId) {
          obsoleteIds.add(id);
        }
      }
      for (final id in obsoleteIds) {
        _checkpoints.remove(id);
        _checkpointOrder.remove(id);
      }
    }
    _checkpoints[checkpoint.activityId] = checkpoint;
    _checkpointOrder.remove(checkpoint.activityId);
    _checkpointOrder.add(checkpoint.activityId);
    while (_checkpointOrder.length > _maxCheckpoints) {
      final oldest = _checkpointOrder.removeAt(0);
      _checkpoints.remove(oldest);
    }
    checkpointRevision.value++;
  }

  Map<String, bool> captureWorkspaceCheckpointStates(String projectId) => {
        for (final id in _checkpointOrder)
          if (_checkpoints[id] case final cp?
              when cp.scope == AgentCheckpointScope.workspace &&
                  cp.projectId == projectId)
            id: cp.reverted,
      };

  void restoreWorkspaceCheckpointStates(
    String projectId,
    Map<String, bool> states,
  ) {
    var changed = false;
    for (final id in _checkpointOrder) {
      final cp = _checkpoints[id];
      if (cp == null ||
          cp.scope != AgentCheckpointScope.workspace ||
          cp.projectId != projectId) {
        continue;
      }
      final desired = states[id];
      if (desired != null && cp.reverted != desired) {
        _checkpoints[id] = cp.copyWith(reverted: desired);
        changed = true;
      }
    }
    if (changed) {
      checkpointRevision.value++;
    }
  }

  /// Applies a scoped per-ID AI delta (`baseById -> targetById`) onto [current]
  /// without ever touching or deleting unrelated IDs added concurrently by the
  /// user (R02).
  static ({List<T>? items, List<String> conflicts}) _mergeScopedDeltaMap<T>({
    required Map<String, T?> baseById,
    required Map<String, T?> targetById,
    required List<T> current,
    required String Function(T) idOf,
    required bool Function(T, T) same,
    required String Function(T) labelOf,
  }) {
    final keys = <String>{...baseById.keys, ...targetById.keys};
    if (keys.isEmpty) return (items: current, conflicts: const []);
    final nextById = <String, T>{for (final c in current) idOf(c): c};
    final conflicts = <String>[];
    for (final id in keys) {
      final b = baseById[id];
      final t = targetById[id];
      final c = nextById[id];
      final sameBT = (b == null && t == null) ||
          (b != null && t != null && same(b, t));
      if (sameBT) continue;
      if (b != null && t == null) {
        // Reverting an AI-created item: only delete if user left it untouched.
        if (c == null) {
          continue;
        } else if (same(c, b)) {
          nextById.remove(id);
        } else {
          conflicts.add('「${labelOf(c)}」在 AI 操作后被人工修改过');
        }
      } else if (b == null && t != null) {
        // Restoring an AI-deleted or AI-created item.
        if (c == null || same(c, t)) {
          nextById[id] = t;
        } else {
          conflicts.add('「${labelOf(c)}」与人工新建素材冲突');
        }
      } else if (b != null && t != null) {
        if (c == null) {
          conflicts.add('「${labelOf(b)}」在 AI 操作后已被人工删除');
        } else if (same(c, b) || same(c, t)) {
          nextById[id] = t;
        } else {
          conflicts.add('「${labelOf(c)}」同时被 AI 与人工修改');
        }
      }
    }
    if (conflicts.isNotEmpty) return (items: null, conflicts: conflicts);
    final ordered = <T>[];
    final emitted = <String>{};
    for (final c in current) {
      final id = idOf(c);
      if (nextById.containsKey(id) && emitted.add(id)) {
        ordered.add(nextById[id] as T);
      }
    }
    for (final id in keys) {
      if (nextById.containsKey(id) && emitted.add(id)) {
        ordered.add(nextById[id] as T);
      }
    }
    return (items: ordered, conflicts: const []);
  }

  String _computeConflictToken(
    AgentMutationCheckpoint cp, {
    AiBubblePolicy? livePolicy,
  }) {
    final cpRev = '${checkpointRevision.value}:${_checkpointOrder.length}';
    return switch (cp.scope) {
      AgentCheckpointScope.workspace =>
        'ws:${_workspaceHistory?.projectId() ?? ''}:${_workspaceHistory?.documentRevision?.call() ?? -1}:$cpRev',
      AgentCheckpointScope.customBubbles =>
        'cb:${CustomBubbleLibrary.instance.revision.value}:${CustomTailLibrary.instance.revision.value}:$cpRev',
      AgentCheckpointScope.customTails =>
        'ct:${CustomTailLibrary.instance.revision.value}:${CustomBubbleLibrary.instance.revision.value}:$cpRev',
      AgentCheckpointScope.aiPolicy => livePolicy != null
          ? 'pol:${jsonEncode(livePolicy.toJson())}:$cpRev'
          : 'pol:${policyRevision.value}:$cpRev',
    };
  }

  /// R4-M05: Strip unchanged no-op entries (`before == after`) from recorded
  /// checkpoint deltas so force-revert/restore never overwrites an item that
  /// a share pack touched without actually modifying.
  static ({Map<String, T?> before, Map<String, T?> after})
      _stripNoOpDeltaEntries<T>({
    required Map<String, T?> before,
    required Map<String, T?> after,
    required bool Function(T, T) same,
  }) {
    final outBefore = <String, T?>{};
    final outAfter = <String, T?>{};
    final keys = <String>{...before.keys, ...after.keys};
    for (final id in keys) {
      final b = before[id];
      final a = after[id];
      if ((b == null && a == null) || (b != null && a != null && same(b, a))) {
        continue;
      }
      outBefore[id] = b;
      outAfter[id] = a;
    }
    return (before: outBefore, after: outAfter);
  }

  /// R4-M05: Apply one step's per-ID delta during `inLockForce`, skipping any
  /// entry whose before/after states are identical.
  static void _applyForceStepDelta<T>({
    required Map<String, T> working,
    required Map<String, T?>? targetById,
    required Map<String, T?>? oppositeById,
    required bool Function(T, T) same,
  }) {
    if (targetById == null) return;
    for (final entry in targetById.entries) {
      if (oppositeById != null && oppositeById.containsKey(entry.key)) {
        final opp = oppositeById[entry.key];
        final tgt = entry.value;
        if ((opp == null && tgt == null) ||
            (opp != null && tgt != null && same(opp, tgt))) {
          continue;
        }
      }
      final value = entry.value;
      if (value == null) {
        working.remove(entry.key);
      } else {
        working[entry.key] = value;
      }
    }
  }

  static Map<String, T?> _computeDeltaFromLive<T>({
    required Map<String, T> liveById,
    required List<T> desired,
    required String Function(T) idOf,
    required bool Function(T, T) same,
  }) {
    final desiredById = <String, T>{for (final item in desired) idOf(item): item};
    final delta = <String, T?>{};
    for (final id in liveById.keys) {
      if (!desiredById.containsKey(id)) {
        delta[id] = null;
      }
    }
    for (final entry in desiredById.entries) {
      final prev = liveById[entry.key];
      if (prev == null || !same(prev, entry.value)) {
        delta[entry.key] = entry.value;
      }
    }
    return delta;
  }

  static ({List<T>? items, List<String> conflicts}) _mergeKeyedList<T>({
    required List<T> base,
    required List<T> target,
    required List<T> current,
    required String Function(T) idOf,
    required bool Function(T, T) same,
    required String Function(T) labelOf,
  }) {
    bool listSame(List<T> a, List<T> b) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (idOf(a[i]) != idOf(b[i]) || !same(a[i], b[i])) return false;
      }
      return true;
    }

    if (listSame(current, base)) return (items: target, conflicts: const []);
    if (listSame(base, target)) return (items: current, conflicts: const []);

    final baseById = {for (final x in base) idOf(x): x};
    final targetById = {for (final x in target) idOf(x): x};
    final currById = {for (final x in current) idOf(x): x};
    final conflicts = <String>[];
    final nextById = <String, T>{};

    for (final c in current) {
      final id = idOf(c);
      final b = baseById[id];
      final t = targetById[id];
      if (b == null && t == null) {
        // User manually added this item after AI step -> preserve!
        nextById[id] = c;
      } else if (b != null && t == null) {
        // AI added it (reverting deletes it). Only delete if untouched by user.
        if (!same(c, b)) {
          conflicts.add('「${labelOf(c)}」在 AI 操作后被人工修改过');
          nextById[id] = c;
        }
      } else if (b == null && t != null) {
        if (same(c, t)) {
          nextById[id] = t;
        } else {
          conflicts.add('「${labelOf(c)}」与人工新建素材冲突');
          nextById[id] = c;
        }
      } else {
        if (same(b as T, t as T)) {
          nextById[id] = c;
        } else if (same(c, b) || same(c, t)) {
          nextById[id] = t;
        } else {
          conflicts.add('「${labelOf(c)}」同时被 AI 与人工修改');
          nextById[id] = c;
        }
      }
    }
    for (final b in base) {
      final id = idOf(b);
      if (currById.containsKey(id)) continue;
      final t = targetById[id];
      if (t != null && !same(b, t)) {
        conflicts.add('「${labelOf(b)}」在 AI 操作后已被人工删除');
      }
    }
    for (final t in target) {
      final id = idOf(t);
      if (baseById.containsKey(id) || currById.containsKey(id)) continue;
      nextById[id] = t;
    }
    if (conflicts.isNotEmpty) return (items: null, conflicts: conflicts);

    final ordered = <T>[];
    final emitted = <String>{};
    for (final c in current) {
      final id = idOf(c);
      if (nextById.containsKey(id) && emitted.add(id)) {
        ordered.add(nextById[id] as T);
      }
    }
    for (final t in target) {
      final id = idOf(t);
      if (nextById.containsKey(id) && emitted.add(id)) {
        ordered.add(nextById[id] as T);
      }
    }
    return (items: ordered, conflicts: const []);
  }

  /// M-08: Recursively sort Map keys so semantic JSON comparison is invariant
  /// to Map key ordering (e.g. `editorRecipe` keys reordered in a share pack).
  static Object? _canonicalizeJsonValue(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      return <String, Object?>{
        for (final k in keys) k: _canonicalizeJsonValue(value[k]),
      };
    }
    if (value is List) {
      return [for (final item in value) _canonicalizeJsonValue(item)];
    }
    return value;
  }

  static bool _sameBubbleStyle(CustomBubbleStyle a, CustomBubbleStyle b) =>
      identical(a, b) ||
      (a.id == b.id &&
          jsonEncode(_canonicalizeJsonValue(a.toJson())) ==
              jsonEncode(_canonicalizeJsonValue(b.toJson())));

  static bool _sameTailStyle(CustomTailStyle a, CustomTailStyle b) =>
      identical(a, b) ||
      (a.id == b.id &&
          jsonEncode(_canonicalizeJsonValue(a.toJson())) ==
              jsonEncode(_canonicalizeJsonValue(b.toJson())));

  static bool _samePolicy(AiBubblePolicy a, AiBubblePolicy b) =>
      identical(a, b) ||
      jsonEncode(_canonicalizeJsonValue(a.toJson())) ==
          jsonEncode(_canonicalizeJsonValue(b.toJson()));

  static ({AiBubblePolicy? policy, List<String> conflicts}) _mergePolicyThreeWay({
    required AiBubblePolicy base,
    required AiBubblePolicy target,
    required AiBubblePolicy current,
  }) {
    if (_samePolicy(current, base)) {
      return (policy: target, conflicts: const []);
    }
    if (_samePolicy(base, target)) {
      return (policy: current, conflicts: const []);
    }
    final conflicts = <String>[];
    bool sameStrList(List<String>? a, List<String>? b) {
      if (a == null && b == null) return true;
      if (a == null || b == null || a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (a[i] != b[i]) return false;
      }
      return true;
    }

    List<String>? pickList(
      List<String>? b,
      List<String>? t,
      List<String>? c,
      String label,
    ) {
      if (sameStrList(b, t)) return c;
      if (sameStrList(c, b) || sameStrList(c, t)) return t;
      conflicts.add('$label同时被 AI 与人工修改');
      return c;
    }

    final nextBuiltins = pickList(
      base.allowedBuiltinShapeNames,
      target.allowedBuiltinShapeNames,
      current.allowedBuiltinShapeNames,
      '内置气泡白名单',
    );
    final nextCustom = pickList(
      base.allowedCustomBubbleIds,
      target.allowedCustomBubbleIds,
      current.allowedCustomBubbleIds,
      '自定义气泡白名单',
    );
    var nextStrict = current.enforceStrict;
    if (base.enforceStrict != target.enforceStrict) {
      if (current.enforceStrict == base.enforceStrict ||
          current.enforceStrict == target.enforceStrict) {
        nextStrict = target.enforceStrict;
      } else {
        conflicts.add('严格校验开关同时被 AI 与人工修改');
      }
    }
    final nextOverrides = Map<String, String>.of(current.builtInUsageOverrides);
    final keys = <String>{
      ...base.builtInUsageOverrides.keys,
      ...target.builtInUsageOverrides.keys,
    };
    for (final k in keys) {
      final bv = base.builtInUsageOverrides[k];
      final tv = target.builtInUsageOverrides[k];
      if (bv == tv) continue;
      final cv = current.builtInUsageOverrides[k];
      if (cv == bv || cv == tv) {
        if (tv == null) {
          nextOverrides.remove(k);
        } else {
          nextOverrides[k] = tv;
        }
      } else {
        conflicts.add('气泡「$k」使用说明同时被 AI 与人工修改');
      }
    }
    if (conflicts.isNotEmpty) return (policy: null, conflicts: conflicts);
    return (
      policy: AiBubblePolicy(
        allowedBuiltinShapeNames: nextBuiltins,
        allowedCustomBubbleIds: nextCustom,
        enforceStrict: nextStrict,
        builtInUsageOverrides: Map.unmodifiable(nextOverrides),
      ),
      conflicts: const [],
    );
  }

  ({
    Map<String, CustomBubbleStyle?> bubbleDelta,
    Map<String, CustomTailStyle?> tailDelta,
  }) _validateDualLibraryPlan({
    required Map<String, CustomBubbleStyle> liveBubbles,
    required Map<String, CustomTailStyle> liveTails,
    required Map<String, CustomBubbleStyle?> bubbleDelta,
    required Map<String, CustomTailStyle?> tailDelta,
    required String actionLabel,
  }) {
    // M6-07: Enforce final two-library referential integrity inside the
    // Tail -> Bubble exclusive lock so neither normal merge, forceOverwrite,
    // post-step tail deletion, nor pruned history branches can ever introduce
    // or resurrect a custom bubble referencing a missing custom tail.
    final finalBubbles = Map<String, CustomBubbleStyle>.of(liveBubbles);
    for (final entry in bubbleDelta.entries) {
      if (entry.value == null) {
        finalBubbles.remove(entry.key);
      } else {
        finalBubbles[entry.key] = entry.value!;
      }
    }
    final finalTails = Map<String, CustomTailStyle>.of(liveTails);
    for (final entry in tailDelta.entries) {
      if (entry.value == null) {
        finalTails.remove(entry.key);
      } else {
        finalTails[entry.key] = entry.value!;
      }
    }
    final dangling = <String>[];
    for (final bubble in finalBubbles.values) {
      if (!bubble.supportsTail ||
          bubble.resolvedDefaultTailStyle != TailStyle.custom) {
        continue;
      }
      final tid = bubble.defaultCustomTailStyleId?.trim();
      if (tid == null || tid.isEmpty) continue;
      if (finalTails.containsKey(tid)) continue;
      final prevBubble = liveBubbles[bubble.id];
      final alreadyDanglingBefore = prevBubble != null &&
          prevBubble.supportsTail &&
          prevBubble.resolvedDefaultTailStyle == TailStyle.custom &&
          prevBubble.defaultCustomTailStyleId?.trim() == tid &&
          !liveTails.containsKey(tid);
      if (!alreadyDanglingBefore) {
        dangling.add('气泡「${bubble.name}」(${bubble.id}) → 缺失尾巴 $tid');
      }
    }
    if (dangling.isNotEmpty) {
      throw StateError(
        '$actionLabel已中止：目标状态会导致自定义气泡引用不存在的尾巴（可能已被后续分支覆盖或删除）：${dangling.take(3).join('；')}',
      );
    }
    return (bubbleDelta: bubbleDelta, tailDelta: tailDelta);
  }

  /// Reverts the state to right BEFORE the recorded MCP activity [activityId]
  /// ran ("撤回到此步前"). Preserves subsequent unrelated manual edits via
  /// step-by-step three-way reverse merge across workspace, custom bubble/tail
  /// libraries, and AI policy; throws [AgentTimelineConflictException] on
  /// overlapping manual edits unless [forceOverwrite] is true.
  Future<String> revertActivity(
    String activityId, {
    bool forceOverwrite = false,
    String? expectedConflictToken,
  }) async {
    final cp = _checkpoints[activityId];
    if (cp == null) {
      throw StateError('该记录缺少本次会话的快照，无法单独撤回');
    }
    // R17: If the workspace/library/timeline changed while the conflict dialog
    // was open, refuse stale forceOverwrite and recompute conflicts cleanly.
    final currentToken = _computeConflictToken(cp);
    final effectiveForce = forceOverwrite &&
        (expectedConflictToken == null ||
            expectedConflictToken == currentToken);
    var preservedManualEdits = false;
    bool stepTouchesTails(AgentMutationCheckpoint item) =>
        item.scope == AgentCheckpointScope.customTails ||
        item.beforeTails != null ||
        (item.tailBeforeById != null && item.tailBeforeById!.isNotEmpty);
    ({bool touchedTails, Set<String> linkedTailIds}) computeBubbleRevertLinkage(
      int idx,
    ) {
      var touches = cp.scope == AgentCheckpointScope.customBubbles &&
          stepTouchesTails(cp);
      final linkedTails = <String>{};
      if (cp.scope != AgentCheckpointScope.customBubbles || idx < 0) {
        return (touchedTails: touches, linkedTailIds: linkedTails);
      }
      final neededTailIds = <String>{};
      void collectBubbleTailRefs(Iterable<CustomBubbleStyle?> bubbles) {
        for (final b in bubbles) {
          if (b != null &&
              b.supportsTail &&
              b.resolvedDefaultTailStyle == TailStyle.custom &&
              b.defaultCustomTailStyleId != null &&
              b.defaultCustomTailStyleId!.isNotEmpty) {
            neededTailIds.add(b.defaultCustomTailStyleId!);
          }
        }
      }

      for (var i = idx; i < _checkpointOrder.length; i++) {
        final item = _checkpoints[_checkpointOrder[i]];
        if (item == null ||
            item.scope != AgentCheckpointScope.customBubbles ||
            (item.reverted && item.activityId != activityId)) {
          continue;
        }
        if (stepTouchesTails(item)) {
          touches = true;
        }
        if (item.bubbleBeforeById != null) {
          collectBubbleTailRefs(item.bubbleBeforeById!.values);
        } else if (item.beforeBubbles != null) {
          collectBubbleTailRefs(item.beforeBubbles!);
        }
      }
      // M6-07: If reverting a bubble deletion/rebind restores a bubble that
      // references a tail deleted by a later active `customTails` step, pull
      // the active tail steps touching that deleted tail into the reverse chain!
      if (!touches && neededTailIds.isNotEmpty) {
        final deletedTailIds = <String>{};
        for (var i = idx; i < _checkpointOrder.length; i++) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item == null ||
              item.reverted ||
              item.scope != AgentCheckpointScope.customTails) {
            continue;
          }
          final afterMap = item.tailAfterById;
          final beforeMap = item.tailBeforeById;
          if (afterMap != null) {
            for (final tid in neededTailIds) {
              if (afterMap.containsKey(tid) &&
                  afterMap[tid] == null &&
                  beforeMap?[tid] != null) {
                deletedTailIds.add(tid);
              }
            }
          }
        }
        if (deletedTailIds.isNotEmpty) {
          for (var i = idx; i < _checkpointOrder.length; i++) {
            final item = _checkpoints[_checkpointOrder[i]];
            if (item == null ||
                item.reverted ||
                item.scope != AgentCheckpointScope.customTails) {
              continue;
            }
            final touchesDeleted =
                (item.tailBeforeById?.keys.any(deletedTailIds.contains) ??
                        false) ||
                    (item.tailAfterById?.keys.any(deletedTailIds.contains) ??
                        false);
            if (touchesDeleted) {
              linkedTails.add(item.activityId);
            }
          }
        }
      }
      return (touchedTails: touches, linkedTailIds: linkedTails);
    }

    Set<String> computeTailRevertLinkedBubbles(int idx) {
      final linked = <String>{};
      if (cp.scope != AgentCheckpointScope.customTails || idx < 0) {
        return linked;
      }
      // R3-M09, R4-M06 & M-09(③): Computed INSIDE the dual-library lock so any
      // concurrent MCP combo checkpoint added while waiting for the lock is seen!
      final affectedTailIds = <String>{};
      final affectedBubbleIds = <String>{};
      for (var i = idx; i < _checkpointOrder.length; i++) {
        final item = _checkpoints[_checkpointOrder[i]];
        if (item == null || (item.reverted && item.activityId != activityId)) {
          continue;
        }
        if (item.scope == AgentCheckpointScope.customTails) {
          if (item.tailBeforeById != null) {
            affectedTailIds.addAll(item.tailBeforeById!.keys);
          }
          if (item.tailAfterById != null) {
            affectedTailIds.addAll(item.tailAfterById!.keys);
          }
        }
      }
      var expanded = true;
      while (expanded) {
        expanded = false;
        for (var i = idx + 1; i < _checkpointOrder.length; i++) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item == null ||
              item.reverted ||
              item.scope != AgentCheckpointScope.customBubbles ||
              linked.contains(item.activityId)) {
            continue;
          }
          final touchedSameTail = (item.tailBeforeById?.keys
                      .any(affectedTailIds.contains) ??
                  false) ||
              (item.tailAfterById?.keys.any(affectedTailIds.contains) ?? false);
          final referencesSameTail = (item.bubbleAfterById?.values.any(
                    (b) =>
                        b != null &&
                        b.supportsTail &&
                        b.defaultCustomTailStyleId != null &&
                        affectedTailIds.contains(b.defaultCustomTailStyleId),
                  ) ??
                  false) ||
              (item.bubbleBeforeById?.values.any(
                    (b) =>
                        b != null &&
                        b.supportsTail &&
                        b.defaultCustomTailStyleId != null &&
                        affectedTailIds.contains(b.defaultCustomTailStyleId),
                  ) ??
                  false);
          final touchedSameBubble = (item.bubbleBeforeById?.keys
                      .any(affectedBubbleIds.contains) ??
                  false) ||
              (item.bubbleAfterById?.keys.any(affectedBubbleIds.contains) ??
                  false);
          if (touchedSameTail || referencesSameTail || touchedSameBubble) {
            linked.add(item.activityId);
            if (item.tailBeforeById != null) {
              affectedTailIds.addAll(item.tailBeforeById!.keys);
            }
            if (item.tailAfterById != null) {
              affectedTailIds.addAll(item.tailAfterById!.keys);
            }
            if (item.bubbleBeforeById != null) {
              affectedBubbleIds.addAll(item.bubbleBeforeById!.keys);
            }
            if (item.bubbleAfterById != null) {
              affectedBubbleIds.addAll(item.bubbleAfterById!.keys);
            }
            expanded = true;
          }
        }
      }
      return linked;
    }

    List<AgentMutationCheckpoint> collectReverseChain(
      int idx,
      bool Function(AgentMutationCheckpoint item) matches,
    ) {
      final chain = <AgentMutationCheckpoint>[];
      if (idx >= 0) {
        for (var i = _checkpointOrder.length - 1; i >= idx; i--) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item != null &&
              matches(item) &&
              (!item.reverted || item.activityId == activityId)) {
            chain.add(item);
          }
        }
      }
      if (chain.isEmpty) chain.add(cp);
      return chain;
    }

    var touchedTails = false;
    var linkedTailIdsForBubbleRevert = <String>{};
    var linkedComboBubbleIdsForTailRevert = <String>{};

    switch (cp.scope) {
      case AgentCheckpointScope.workspace:
        final ws = _workspaceHistory;
        if (ws == null) {
          throw StateError('请先打开对应工程后再撤回此工作区操作');
        }
        // M-03: Enforce workspace read-only/load-failed gate on AI timeline revert!
        final readyCheck = ws.ensureReady?.call();
        if (readyCheck is Future<void>) {
          await readyCheck;
        }
        if (cp.projectId != null && ws.projectId() != cp.projectId) {
          throw StateError('当前已切换到其他工程，请先切回原工程后再撤回');
        }
        final before = cp.beforeWorkspace;
        if (before == null) {
          throw StateError('该操作缺少执行前快照');
        }
        final wsIdx = _checkpointOrder.indexOf(activityId);
        if (wsIdx < 0 || _checkpoints[activityId] == null) {
          throw StateError('该操作记录已被清空或已失效，已取消撤回');
        }
        if (effectiveForce) {
          ws.restoreSnapshot(before, label: '撤回 AI：${cp.displayLabel}');
        } else {
          final current = ws.captureSnapshot();
          if (current == null) {
            ws.restoreSnapshot(before, label: '撤回 AI：${cp.displayLabel}');
          } else {
            final chain = collectReverseChain(
              wsIdx,
              (item) =>
                  item.scope == AgentCheckpointScope.workspace &&
                  item.projectId == cp.projectId,
            );
            var working = current;
            final allConflicts = <String>[];
            for (final step in chain) {
              final stepBefore = step.beforeWorkspace;
              final stepAfter = step.afterWorkspace;
              if (stepBefore == null || stepAfter == null) {
                allConflicts.add('「${step.displayLabel}」缺少完整前后快照');
                break;
              }
              final merged = ProjectDocument.mergeThreeWay(
                base: stepAfter,
                target: stepBefore,
                current: working,
              );
              if (merged.hasConflict) {
                allConflicts.addAll(merged.conflicts);
                break;
              }
              working = merged.document!;
            }
            if (allConflicts.isNotEmpty) {
              throw AgentTimelineConflictException(
                '检测到在 AI 修改之后存在重叠的人工编辑，直接覆盖会丢失这些人工改动：\n• ${allConflicts.take(4).join('\n• ')}',
                conflicts: allConflicts,
                activityId: activityId,
                isRevert: true,
                conflictToken: _computeConflictToken(cp),
              );
            }
            preservedManualEdits = !working.sameSemanticContent(before);
            ws.restoreSnapshot(working, label: '撤回 AI：${cp.displayLabel}');
          }
        }
      case AgentCheckpointScope.customBubbles:
        // F03, F18, F24: Validate conflict token, merge per-ID deltas against
        // LIVE libraries, and commit BOTH libraries atomically INSIDE the
        // Tail -> Bubble two-library lock.
        await CustomBubbleLibrary.instance.runCombinedDeltaTransaction<void>(
          validateInLock: null,
          prepareInLock: (liveBubbles, liveTails) {
            final inLockIdx = _checkpointOrder.indexOf(activityId);
            if (inLockIdx < 0 || _checkpoints[activityId] == null) {
              throw StateError('该操作记录已被清空或已失效，已取消撤回');
            }
            final linkage = computeBubbleRevertLinkage(inLockIdx);
            touchedTails = linkage.touchedTails;
            linkedTailIdsForBubbleRevert = linkage.linkedTailIds;
            final shouldTouchTails =
                touchedTails || linkedTailIdsForBubbleRevert.isNotEmpty;
            final liveToken = _computeConflictToken(cp);
            final inLockForce = forceOverwrite &&
                (expectedConflictToken == null ||
                    expectedConflictToken == liveToken);
            final chain = collectReverseChain(
              inLockIdx,
              (item) =>
                  item.scope == AgentCheckpointScope.customBubbles ||
                  (touchedTails &&
                      item.scope == AgentCheckpointScope.customTails) ||
                  linkedTailIdsForBubbleRevert.contains(item.activityId),
            );
            if (inLockForce) {
              // R3-H07: Prefer exact in-lock per-ID deltas folded across `chain`
              // so pre-lock concurrent manual edits are NEVER reverted by a stale
              // pre-lock full-library snapshot!
              final hasPerIdBubbles =
                  chain.any((s) => s.bubbleBeforeById != null);
              final Map<String, CustomBubbleStyle?> bubbleDelta;
              if (hasPerIdBubbles) {
                final working = Map<String, CustomBubbleStyle>.of(liveBubbles);
                for (final step in chain) {
                  if (step.bubbleBeforeById != null) {
                    _applyForceStepDelta<CustomBubbleStyle>(
                      working: working,
                      targetById: step.bubbleBeforeById,
                      oppositeById: step.bubbleAfterById,
                      same: _sameBubbleStyle,
                    );
                  } else if (step.beforeBubbles != null) {
                    working
                      ..clear()
                      ..addEntries(
                          step.beforeBubbles!.map((b) => MapEntry(b.id, b)));
                  }
                }
                bubbleDelta = _computeDeltaFromLive<CustomBubbleStyle>(
                  liveById: liveBubbles,
                  desired: working.values.toList(growable: false),
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                );
              } else if (cp.beforeBubbles != null) {
                bubbleDelta = _computeDeltaFromLive<CustomBubbleStyle>(
                  liveById: liveBubbles,
                  desired: cp.beforeBubbles!,
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                );
              } else {
                bubbleDelta = const <String, CustomBubbleStyle?>{};
              }
              // M12, R3-H07 & R4-M05: Fold per-ID tail deltas across all steps in `chain`
              // touching tails, skipping unchanged no-op IDs so unrelated concurrent
              // manual edits are preserved even under force-overwrite.
              final Map<String, CustomTailStyle?> tailDelta;
              if (shouldTouchTails) {
                final hasPerIdTails =
                    chain.any((s) => s.tailBeforeById != null);
                if (hasPerIdTails) {
                  final working = Map<String, CustomTailStyle>.of(liveTails);
                  for (final step in chain) {
                    if (step.tailBeforeById != null) {
                      _applyForceStepDelta<CustomTailStyle>(
                        working: working,
                        targetById: step.tailBeforeById,
                        oppositeById: step.tailAfterById,
                        same: _sameTailStyle,
                      );
                    } else if (step.beforeTails != null) {
                      working
                        ..clear()
                        ..addEntries(
                            step.beforeTails!.map((t) => MapEntry(t.id, t)));
                    }
                  }
                  tailDelta = _computeDeltaFromLive<CustomTailStyle>(
                    liveById: liveTails,
                    desired: working.values.toList(growable: false),
                    idOf: (s) => s.id,
                    same: _sameTailStyle,
                  );
                } else if (cp.beforeTails != null) {
                  tailDelta = _computeDeltaFromLive<CustomTailStyle>(
                    liveById: liveTails,
                    desired: cp.beforeTails!,
                    idOf: (s) => s.id,
                    same: _sameTailStyle,
                  );
                } else {
                  tailDelta = const <String, CustomTailStyle?>{};
                }
              } else {
                tailDelta = const <String, CustomTailStyle?>{};
              }
              return _validateDualLibraryPlan(
                liveBubbles: liveBubbles,
                liveTails: liveTails,
                bubbleDelta: bubbleDelta,
                tailDelta: tailDelta,
                actionLabel: '撤回操作',
              );
            }
            var workingBubbles = List<CustomBubbleStyle>.of(liveBubbles.values);
            var workingTails = List<CustomTailStyle>.of(liveTails.values);
            var bubblesTouched = false;
            var tailsTouched = false;
            final conflicts = <String>[];
            for (final step in chain) {
              if (step.bubbleBeforeById != null &&
                  step.bubbleAfterById != null) {
                final m = _mergeScopedDeltaMap<CustomBubbleStyle>(
                  baseById: step.bubbleAfterById!,
                  targetById: step.bubbleBeforeById!,
                  current: workingBubbles,
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                  labelOf: (s) => '自定义气泡「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  break;
                }
                workingBubbles = m.items!;
                bubblesTouched = true;
              } else if (step.beforeBubbles != null &&
                  step.afterBubbles != null) {
                final m = _mergeKeyedList<CustomBubbleStyle>(
                  base: step.afterBubbles!,
                  target: step.beforeBubbles!,
                  current: workingBubbles,
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                  labelOf: (s) => '自定义气泡「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  break;
                }
                workingBubbles = m.items!;
                bubblesTouched = true;
              }
              if (step.tailBeforeById != null && step.tailAfterById != null) {
                final m = _mergeScopedDeltaMap<CustomTailStyle>(
                  baseById: step.tailAfterById!,
                  targetById: step.tailBeforeById!,
                  current: workingTails,
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                  labelOf: (s) => '自定义尾巴「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  break;
                }
                workingTails = m.items!;
                tailsTouched = true;
              } else if (step.beforeTails != null && step.afterTails != null) {
                final m = _mergeKeyedList<CustomTailStyle>(
                  base: step.afterTails!,
                  target: step.beforeTails!,
                  current: workingTails,
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                  labelOf: (s) => '自定义尾巴「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  break;
                }
                workingTails = m.items!;
                tailsTouched = true;
              }
            }
            if (conflicts.isNotEmpty) {
              throw AgentTimelineConflictException(
                '检测到素材库在 AI 修改之后存在重叠的人工改动：\n• ${conflicts.take(4).join('\n• ')}',
                conflicts: conflicts,
                activityId: activityId,
                isRevert: true,
                conflictToken: liveToken,
              );
            }
            if (bubblesTouched &&
                cp.beforeBubbles != null &&
                workingBubbles.length != cp.beforeBubbles!.length) {
              preservedManualEdits = true;
            }
            return _validateDualLibraryPlan(
              liveBubbles: liveBubbles,
              liveTails: liveTails,
              bubbleDelta: bubblesTouched
                  ? _computeDeltaFromLive<CustomBubbleStyle>(
                      liveById: liveBubbles,
                      desired: workingBubbles,
                      idOf: (s) => s.id,
                      same: _sameBubbleStyle,
                    )
                  : const <String, CustomBubbleStyle?>{},
              tailDelta: tailsTouched
                  ? _computeDeltaFromLive<CustomTailStyle>(
                      liveById: liveTails,
                      desired: workingTails,
                      idOf: (s) => s.id,
                      same: _sameTailStyle,
                    )
                  : const <String, CustomTailStyle?>{},
              actionLabel: '撤回操作',
            );
          },
          onCommitted: () {},
        );
      case AgentCheckpointScope.customTails:
        await CustomBubbleLibrary.instance.runCombinedDeltaTransaction<void>(
          validateInLock: null,
          prepareInLock: (liveBubbles, liveTails) {
            final inLockIdx = _checkpointOrder.indexOf(activityId);
            if (inLockIdx < 0 || _checkpoints[activityId] == null) {
              throw StateError('该操作记录已被清空或已失效，已取消撤回');
            }
            linkedComboBubbleIdsForTailRevert =
                computeTailRevertLinkedBubbles(inLockIdx);
            final liveToken = _computeConflictToken(cp);
            final inLockForce = forceOverwrite &&
                (expectedConflictToken == null ||
                    expectedConflictToken == liveToken);
            final chain = collectReverseChain(
              inLockIdx,
              (item) =>
                  item.scope == AgentCheckpointScope.customTails ||
                  linkedComboBubbleIdsForTailRevert.contains(item.activityId),
            );
            if (inLockForce) {
              // R3-H07 & R3-M09: Fold per-ID deltas across `chain` (never wiping
              // unrelated later combo tails or pre-lock manual edits with a stale
              // full-library snapshot!), and revert linked dependent combo bubbles
              // atomically when their referenced tail is being removed.
              final hasPerIdTails = chain.any((s) => s.tailBeforeById != null);
              final Map<String, CustomTailStyle?> tailDelta;
              if (hasPerIdTails) {
                final workingTails = Map<String, CustomTailStyle>.of(liveTails);
                for (final step in chain) {
                  if (step.tailBeforeById != null) {
                    _applyForceStepDelta<CustomTailStyle>(
                      working: workingTails,
                      targetById: step.tailBeforeById,
                      oppositeById: step.tailAfterById,
                      same: _sameTailStyle,
                    );
                  } else if (step.beforeTails != null) {
                    workingTails
                      ..clear()
                      ..addEntries(
                          step.beforeTails!.map((t) => MapEntry(t.id, t)));
                  }
                }
                tailDelta = _computeDeltaFromLive<CustomTailStyle>(
                  liveById: liveTails,
                  desired: workingTails.values.toList(growable: false),
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                );
              } else if (cp.beforeTails != null) {
                tailDelta = _computeDeltaFromLive<CustomTailStyle>(
                  liveById: liveTails,
                  desired: cp.beforeTails!,
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                );
              } else {
                tailDelta = const <String, CustomTailStyle?>{};
              }
              final Map<String, CustomBubbleStyle?> bubbleDelta;
              if (linkedComboBubbleIdsForTailRevert.isNotEmpty) {
                final workingBubbles =
                    Map<String, CustomBubbleStyle>.of(liveBubbles);
                for (final step in chain) {
                  if (step.bubbleBeforeById != null) {
                    _applyForceStepDelta<CustomBubbleStyle>(
                      working: workingBubbles,
                      targetById: step.bubbleBeforeById,
                      oppositeById: step.bubbleAfterById,
                      same: _sameBubbleStyle,
                    );
                  }
                }
                bubbleDelta = _computeDeltaFromLive<CustomBubbleStyle>(
                  liveById: liveBubbles,
                  desired: workingBubbles.values.toList(growable: false),
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                );
              } else {
                bubbleDelta = const <String, CustomBubbleStyle?>{};
              }
              return _validateDualLibraryPlan(
                liveBubbles: liveBubbles,
                liveTails: liveTails,
                bubbleDelta: bubbleDelta,
                tailDelta: tailDelta,
                actionLabel: '撤回操作',
              );
            }
            var workingBubbles = List<CustomBubbleStyle>.of(liveBubbles.values);
            var workingTails = List<CustomTailStyle>.of(liveTails.values);
            var bubblesTouched = false;
            final conflicts = <String>[];
            for (final step in chain) {
              if (step.bubbleBeforeById != null &&
                  step.bubbleAfterById != null) {
                final mb = _mergeScopedDeltaMap<CustomBubbleStyle>(
                  baseById: step.bubbleAfterById!,
                  targetById: step.bubbleBeforeById!,
                  current: workingBubbles,
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                  labelOf: (s) => '自定义气泡「${s.name}」',
                );
                if (mb.conflicts.isNotEmpty) {
                  conflicts.addAll(mb.conflicts);
                  break;
                }
                workingBubbles = mb.items!;
                bubblesTouched = true;
              }
              if (step.tailBeforeById != null && step.tailAfterById != null) {
                final m = _mergeScopedDeltaMap<CustomTailStyle>(
                  baseById: step.tailAfterById!,
                  targetById: step.tailBeforeById!,
                  current: workingTails,
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                  labelOf: (s) => '自定义尾巴「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  break;
                }
                workingTails = m.items!;
              } else if (step.beforeTails != null && step.afterTails != null) {
                final m = _mergeKeyedList<CustomTailStyle>(
                  base: step.afterTails!,
                  target: step.beforeTails!,
                  current: workingTails,
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                  labelOf: (s) => '自定义尾巴「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  break;
                }
                workingTails = m.items!;
              }
            }
            if (conflicts.isNotEmpty) {
              throw AgentTimelineConflictException(
                '检测到尾巴库在 AI 修改之后存在重叠的人工改动：\n• ${conflicts.take(4).join('\n• ')}',
                conflicts: conflicts,
                activityId: activityId,
                isRevert: true,
                conflictToken: liveToken,
              );
            }
            if (cp.beforeTails != null &&
                workingTails.length != cp.beforeTails!.length) {
              preservedManualEdits = true;
            }
            return _validateDualLibraryPlan(
              liveBubbles: liveBubbles,
              liveTails: liveTails,
              bubbleDelta: bubblesTouched
                  ? _computeDeltaFromLive<CustomBubbleStyle>(
                      liveById: liveBubbles,
                      desired: workingBubbles,
                      idOf: (s) => s.id,
                      same: _sameBubbleStyle,
                    )
                  : const <String, CustomBubbleStyle?>{},
              tailDelta: _computeDeltaFromLive<CustomTailStyle>(
                liveById: liveTails,
                desired: workingTails,
                idOf: (s) => s.id,
                same: _sameTailStyle,
              ),
              actionLabel: '撤回操作',
            );
          },
          onCommitted: () {},
        );
      case AgentCheckpointScope.aiPolicy:
        if (cp.beforePolicy != null) {
          late AiBubblePolicy nextPolicy;
          await updateAppSettings((currentSettings) {
            final polIdx = _checkpointOrder.indexOf(activityId);
            if (polIdx < 0 || _checkpoints[activityId] == null) {
              throw StateError('该操作记录已被清空或已失效，已取消撤回');
            }
            // F18: Recompute conflict token from LIVE persisted policy INSIDE
            // the serialized settings transaction so concurrent policy commits
            // invalidate any stale forceOverwrite confirmation.
            final livePolicyToken = _computeConflictToken(
              cp,
              livePolicy: currentSettings.aiBubblePolicy,
            );
            final inLockForce = forceOverwrite &&
                (expectedConflictToken == null ||
                    expectedConflictToken == livePolicyToken);
            nextPolicy = cp.beforePolicy!;
            if (!inLockForce && cp.afterPolicy != null) {
              final chain = collectReverseChain(
                polIdx,
                (item) => item.scope == AgentCheckpointScope.aiPolicy,
              );
              var workingPolicy = currentSettings.aiBubblePolicy;
              final conflicts = <String>[];
              for (final step in chain) {
                if (step.beforePolicy == null || step.afterPolicy == null) {
                  continue;
                }
                final m = _mergePolicyThreeWay(
                  base: step.afterPolicy!,
                  target: step.beforePolicy!,
                  current: workingPolicy,
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  break;
                }
                workingPolicy = m.policy!;
              }
              if (conflicts.isNotEmpty) {
                throw AgentTimelineConflictException(
                  '检测到 AI 气泡白名单在 AI 修改之后存在重叠的人工改动：\n• ${conflicts.take(4).join('\n• ')}',
                  conflicts: conflicts,
                  activityId: activityId,
                  isRevert: true,
                  conflictToken: livePolicyToken,
                );
              }
              preservedManualEdits =
                  !_samePolicy(workingPolicy, cp.beforePolicy!);
              nextPolicy = workingPolicy;
            }
            return currentSettings.copyWith(aiBubblePolicy: nextPolicy);
          });
          notifyPolicyChanged(nextPolicy);
        }
    }
    final finalTargetIdx = _checkpointOrder.indexOf(activityId);
    if (finalTargetIdx >= 0 && _checkpoints.containsKey(activityId)) {
      for (var i = finalTargetIdx; i < _checkpointOrder.length; i++) {
        final id = _checkpointOrder[i];
        final item = _checkpoints[id];
        if (item == null) continue;
        final sameScope =
            item.scope == cp.scope && item.projectId == cp.projectId;
        final linkedTail =
            (touchedTails && item.scope == AgentCheckpointScope.customTails) ||
                linkedTailIdsForBubbleRevert.contains(id);
        final linkedComboBubble =
            linkedComboBubbleIdsForTailRevert.contains(id);
        if (sameScope || linkedTail || linkedComboBubble) {
          _checkpoints[id] = item.copyWith(reverted: true);
        }
      }
    }
    if (cp.scope == AgentCheckpointScope.workspace) {
      _workspaceHistory?.syncLastCommandAfterAiStates?.call();
    }
    checkpointRevision.value++;
    return preservedManualEdits
        ? '已仅撤回 AI 修改「${cp.displayLabel}」，并保留了之后的人工编辑'
        : '已撤回到「${cp.displayLabel}」执行前（随时可点击「回调到此步后」恢复）';
  }

  /// Restores the state to right AFTER the recorded MCP activity [activityId]
  /// finished ("回调到此步后"). First reverse-merges any active steps AFTER
  /// [activityId], then forward-merges any reverted steps up through
  /// [activityId] so timeline flags and document state always match (D12).
  Future<String> restoreActivity(
    String activityId, {
    bool forceOverwrite = false,
    String? expectedConflictToken,
  }) async {
    final cp = _checkpoints[activityId];
    if (cp == null) {
      throw StateError('该记录缺少本次会话的快照，无法回调');
    }
    final currentToken = _computeConflictToken(cp);
    final effectiveForce = forceOverwrite &&
        (expectedConflictToken == null ||
            expectedConflictToken == currentToken);
    var preservedManualEdits = false;
    bool stepTouchesTails(AgentMutationCheckpoint item) =>
        item.scope == AgentCheckpointScope.customTails ||
        item.beforeTails != null ||
        item.afterTails != null ||
        (item.tailBeforeById != null && item.tailBeforeById!.isNotEmpty) ||
        (item.tailAfterById != null && item.tailAfterById!.isNotEmpty);

    ({bool touchedTails, Set<String> linkedTailIds}) computeBubbleRestoreLinkage(
      int idx,
    ) {
      var touches = cp.scope == AgentCheckpointScope.customBubbles &&
          stepTouchesTails(cp);
      final linkedTails = <String>{};
      if (cp.scope != AgentCheckpointScope.customBubbles || idx < 0) {
        return (touchedTails: touches, linkedTailIds: linkedTails);
      }
      final neededTailIds = <String>{};
      void collectBubbleTailRefs(Iterable<CustomBubbleStyle?> bubbles) {
        for (final b in bubbles) {
          if (b != null &&
              b.supportsTail &&
              b.resolvedDefaultTailStyle == TailStyle.custom &&
              b.defaultCustomTailStyleId != null &&
              b.defaultCustomTailStyleId!.isNotEmpty) {
            neededTailIds.add(b.defaultCustomTailStyleId!);
          }
        }
      }

      for (var i = 0; i < _checkpointOrder.length; i++) {
        final item = _checkpoints[_checkpointOrder[i]];
        if (item == null || item.scope != AgentCheckpointScope.customBubbles) {
          continue;
        }
        final activeAfter = i > idx && !item.reverted;
        final revertedBefore =
            i <= idx && (item.reverted || item.activityId == activityId);
        if ((activeAfter || revertedBefore) && stepTouchesTails(item)) {
          touches = true;
        }
        // M-09(②) & M6-07: Collect custom tail IDs referenced by bubbles that
        // will be restored either by replaying `revertedBefore` steps (after)
        // OR by undoing `activeAfter` bubble deletions/rebinds (before).
        if (revertedBefore) {
          if (item.bubbleAfterById != null) {
            collectBubbleTailRefs(item.bubbleAfterById!.values);
          } else if (item.afterBubbles != null) {
            collectBubbleTailRefs(item.afterBubbles!);
          }
        }
        if (activeAfter) {
          if (item.bubbleBeforeById != null) {
            collectBubbleTailRefs(item.bubbleBeforeById!.values);
          } else if (item.beforeBubbles != null) {
            collectBubbleTailRefs(item.beforeBubbles!);
          }
        }
      }
      if (!touches && neededTailIds.isNotEmpty) {
        // 1. Pull in reverted `customTails` steps up through `idx` that supply
        // any needed tail ID.
        for (var i = 0; i <= idx; i++) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item == null ||
              !item.reverted ||
              item.scope != AgentCheckpointScope.customTails) {
            continue;
          }
          final suppliesTail = (item.tailAfterById?.keys
                      .any(neededTailIds.contains) ??
                  false) ||
              (item.tailBeforeById?.keys.any(neededTailIds.contains) ?? false);
          if (suppliesTail) {
            linkedTails.add(item.activityId);
          }
        }
        // 2. M6-07 (Counterexample A): Pull in active `customTails` steps AFTER
        // `idx` that deleted any needed tail ID (and any active post-idx tail
        // steps touching that deleted tail so the reverse chain cleanly unwinds).
        final deletedAfterTailIds = <String>{};
        for (var i = idx + 1; i < _checkpointOrder.length; i++) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item == null ||
              item.reverted ||
              item.scope != AgentCheckpointScope.customTails) {
            continue;
          }
          final afterMap = item.tailAfterById;
          final beforeMap = item.tailBeforeById;
          if (afterMap != null) {
            for (final tid in neededTailIds) {
              if (afterMap.containsKey(tid) &&
                  afterMap[tid] == null &&
                  beforeMap?[tid] != null) {
                deletedAfterTailIds.add(tid);
              }
            }
          }
        }
        if (deletedAfterTailIds.isNotEmpty) {
          for (var i = idx + 1; i < _checkpointOrder.length; i++) {
            final item = _checkpoints[_checkpointOrder[i]];
            if (item == null ||
                item.reverted ||
                item.scope != AgentCheckpointScope.customTails) {
              continue;
            }
            final touchesDeleted =
                (item.tailBeforeById?.keys.any(deletedAfterTailIds.contains) ??
                        false) ||
                    (item.tailAfterById?.keys
                            .any(deletedAfterTailIds.contains) ??
                        false);
            if (touchesDeleted) {
              linkedTails.add(item.activityId);
            }
          }
        }
      }
      return (touchedTails: touches, linkedTailIds: linkedTails);
    }

    Set<String> computeTailRestoreLinkedBubbles(int idx) {
      final linked = <String>{};
      if (cp.scope != AgentCheckpointScope.customTails || idx < 0) {
        return linked;
      }
      // R4-M06, M-09 & M9-01: Computed INSIDE the dual-library lock!
      // Maintain `reverseTouchedTailIds` (tails mutated by active post-idx steps
      // being reversed) and dynamically recompute `0..idx` final tail liveness
      // (`targetAliveTailIds` vs `targetDeletedTailIds`) as forward combo-pack
      // checkpoints join `linked`, so multi-tail combo packs AND cascade-reverted
      // bubble deletes/rebinds replay symmetrically without dropping or resurrecting
      // independent bubbles!
      final reverseTouchedTailIds = <String>{};
      final affectedBubbleIds = <String>{};
      for (var i = idx + 1; i < _checkpointOrder.length; i++) {
        final item = _checkpoints[_checkpointOrder[i]];
        if (item == null ||
            item.reverted ||
            item.scope != AgentCheckpointScope.customTails) {
          continue;
        }
        if (item.tailBeforeById != null) {
          reverseTouchedTailIds.addAll(item.tailBeforeById!.keys);
        }
        if (item.tailAfterById != null) {
          reverseTouchedTailIds.addAll(item.tailAfterById!.keys);
        }
      }
      ({Set<String> alive, Set<String> deleted}) recomputeTargetTailStates() {
        // M9-01 (Round 11): Compute target-time (`<= idx`) tail liveness across
        // BOTH reverted checkpoints being replayed AND already-active (`!reverted`)
        // combo-pack / tail checkpoints transitively connected to this restore
        // chain (e.g. `X1 -> combo(B->X2, C->Y) -> delete/edit/unbind C -> X3`,
        // restoring to `combo` and then back to `X3` keeps `combo` active, so
        // its bundled tail `Y` MUST join `targetAliveTailIds` so `change` on `C`
        // replays symmetrically!).
        final seedTailIds = <String>{...reverseTouchedTailIds};
        final participatingIds = <String>{};
        for (var i = 0; i <= idx; i++) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item == null) continue;
          final isBase = i == idx ||
              (item.reverted &&
                  item.scope == AgentCheckpointScope.customTails) ||
              (item.reverted &&
                  item.scope == AgentCheckpointScope.customBubbles &&
                  linked.contains(item.activityId));
          if (!isBase) continue;
          participatingIds.add(item.activityId);
          if (item.tailBeforeById != null) {
            seedTailIds.addAll(item.tailBeforeById!.keys);
          }
          if (item.tailAfterById != null) {
            seedTailIds.addAll(item.tailAfterById!.keys);
          }
        }
        String? customTailIdOf(CustomBubbleStyle? b) => (b != null &&
                b.supportsTail &&
                b.resolvedDefaultTailStyle == TailStyle.custom &&
                (b.defaultCustomTailStyleId?.isNotEmpty ?? false))
            ? b.defaultCustomTailStyleId
            : null;
        // Fixed-point expansion over already-active pre-idx checkpoints that
        // share any tail with `seedTailIds`, reference a tail in `seedTailIds`,
        // or touch a bubble in `affectedBubbleIds`.
        // M9-01-A & R13-08/09: Participating active combo packs AND active
        // rebind/independent bubble checkpoints propagate BOTH their bubble IDs
        // AND their referenced/bundled custom tail IDs so forward, reverse,
        // independent-bubble, and active cross-combo chains stay 100% symmetric!
        var grew = true;
        while (grew) {
          grew = false;
          for (var i = 0; i <= idx; i++) {
            final item = _checkpoints[_checkpointOrder[i]];
            if (item == null ||
                item.reverted ||
                participatingIds.contains(item.activityId)) {
              continue;
            }
            if (item.scope != AgentCheckpointScope.customBubbles &&
                item.scope != AgentCheckpointScope.customTails) {
              continue;
            }
            final touchesSeedTail = (item.tailBeforeById?.keys
                        .any(seedTailIds.contains) ??
                    false) ||
                (item.tailAfterById?.keys.any(seedTailIds.contains) ?? false);
            final referencesSeedTail =
                item.scope == AgentCheckpointScope.customBubbles &&
                    ((item.bubbleBeforeById?.values.any((b) {
                              final tid = customTailIdOf(b);
                              return tid != null && seedTailIds.contains(tid);
                            }) ??
                            false) ||
                        (item.bubbleAfterById?.values.any((b) {
                              final tid = customTailIdOf(b);
                              return tid != null && seedTailIds.contains(tid);
                            }) ??
                            false));
            final touchesSeedBubble =
                item.scope == AgentCheckpointScope.customBubbles &&
                    ((item.bubbleBeforeById?.keys
                                .any(affectedBubbleIds.contains) ??
                            false) ||
                        (item.bubbleAfterById?.keys
                                .any(affectedBubbleIds.contains) ??
                            false));
            if (!touchesSeedTail && !referencesSeedTail && !touchesSeedBubble) {
              continue;
            }
            participatingIds.add(item.activityId);
            final beforeTailLen = seedTailIds.length;
            final beforeBubbleLen = affectedBubbleIds.length;
            if (item.tailBeforeById != null) {
              seedTailIds.addAll(item.tailBeforeById!.keys);
            }
            if (item.tailAfterById != null) {
              seedTailIds.addAll(item.tailAfterById!.keys);
            }
            if (item.scope == AgentCheckpointScope.customBubbles) {
              if (item.bubbleBeforeById != null) {
                affectedBubbleIds.addAll(item.bubbleBeforeById!.keys);
              }
              if (item.bubbleAfterById != null) {
                affectedBubbleIds.addAll(item.bubbleAfterById!.keys);
                for (final b in item.bubbleAfterById!.values) {
                  final tid = customTailIdOf(b);
                  if (tid != null) seedTailIds.add(tid);
                }
              }
            }
            if (seedTailIds.length > beforeTailLen ||
                affectedBubbleIds.length > beforeBubbleLen) {
              grew = true;
            }
          }
        }
        final finalAlive = <String, bool>{};
        for (var i = 0; i <= idx; i++) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item == null || !participatingIds.contains(item.activityId)) {
            continue;
          }
          if (item.tailBeforeById != null) {
            for (final entry in item.tailBeforeById!.entries) {
              finalAlive.putIfAbsent(entry.key, () => entry.value != null);
            }
          }
          if (item.tailAfterById != null) {
            for (final entry in item.tailAfterById!.entries) {
              finalAlive[entry.key] = entry.value != null;
            }
          }
        }
        final alive = <String>{};
        final deleted = <String>{};
        for (final entry in finalAlive.entries) {
          if (entry.value) {
            alive.add(entry.key);
          } else {
            deleted.add(entry.key);
          }
        }
        return (alive: alive, deleted: deleted);
      }

      var expanded = true;
      while (expanded) {
        expanded = false;
        final bubblesBeforeRecompute = affectedBubbleIds.length;
        final targetState = recomputeTargetTailStates();
        if (affectedBubbleIds.length > bubblesBeforeRecompute) {
          expanded = true;
        }
        final targetAliveTailIds = targetState.alive;
        final targetDeletedTailIds = targetState.deleted;
        final effectiveRemovedTailIds = <String>{
          ...reverseTouchedTailIds,
          ...targetDeletedTailIds,
        };
        // 1. Reverse active post-idx `customBubbles` steps that touched or
        // referenced any tail in the connected closure (`effectiveRemovedTailIds`
        // OR `targetAliveTailIds` — fixing R13-08 independent sibling bubbles
        // bound to alive combo-pack tails!) or any affected bubble.
        for (var i = idx + 1; i < _checkpointOrder.length; i++) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item == null ||
              item.reverted ||
              item.scope != AgentCheckpointScope.customBubbles ||
              linked.contains(item.activityId)) {
            continue;
          }
          final touchedSameTail = (item.tailBeforeById?.keys.any(
                      (k) =>
                          effectiveRemovedTailIds.contains(k) ||
                          targetAliveTailIds.contains(k),
                    ) ??
                  false) ||
              (item.tailAfterById?.keys.any(
                    (k) =>
                        effectiveRemovedTailIds.contains(k) ||
                        targetAliveTailIds.contains(k),
                  ) ??
                  false);
          final referencesConnectedTail = (item.bubbleAfterById?.values.any(
                    (b) =>
                        b != null &&
                        b.supportsTail &&
                        b.defaultCustomTailStyleId != null &&
                        (effectiveRemovedTailIds
                                .contains(b.defaultCustomTailStyleId) ||
                            targetAliveTailIds
                                .contains(b.defaultCustomTailStyleId)),
                  ) ??
                  false) ||
              (item.bubbleBeforeById?.values.any(
                    (b) =>
                        b != null &&
                        b.supportsTail &&
                        b.defaultCustomTailStyleId != null &&
                        (effectiveRemovedTailIds
                                .contains(b.defaultCustomTailStyleId) ||
                            targetAliveTailIds
                                .contains(b.defaultCustomTailStyleId)),
                  ) ??
                  false);
          final touchedSameBubble = (item.bubbleBeforeById?.keys
                      .any(affectedBubbleIds.contains) ??
                  false) ||
              (item.bubbleAfterById?.keys.any(affectedBubbleIds.contains) ??
                  false);
          if (touchedSameTail ||
              referencesConnectedTail ||
              touchedSameBubble) {
            linked.add(item.activityId);
            if (item.tailBeforeById != null) {
              reverseTouchedTailIds.addAll(item.tailBeforeById!.keys);
            }
            if (item.tailAfterById != null) {
              reverseTouchedTailIds.addAll(item.tailAfterById!.keys);
            }
            if (item.bubbleBeforeById != null) {
              affectedBubbleIds.addAll(item.bubbleBeforeById!.keys);
            }
            if (item.bubbleAfterById != null) {
              affectedBubbleIds.addAll(item.bubbleAfterById!.keys);
            }
            expanded = true;
          }
        }
        // 2. M7-03, M8-02 & M9-01: Replay reverted pre-idx `customBubbles`
        // steps symmetrically — including multi-tail combo packs (whose
        // non-null `tailAfterById` feeds `targetAliveTailIds` on the next
        // fixed-point pass) and independent bubble creates/deletes/rebinds
        // whose `beforeTid` or `afterTid` references an alive target tail.
        for (var i = 0; i <= idx; i++) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item == null ||
              !item.reverted ||
              item.scope != AgentCheckpointScope.customBubbles ||
              linked.contains(item.activityId)) {
            continue;
          }
          final touchedSameTailForward = (item.tailBeforeById?.keys.any(
                      (k) =>
                          effectiveRemovedTailIds.contains(k) ||
                          targetAliveTailIds.contains(k),
                    ) ??
                  false) ||
              (item.tailAfterById?.keys.any(
                    (k) =>
                        effectiveRemovedTailIds.contains(k) ||
                        targetAliveTailIds.contains(k),
                  ) ??
                  false);
          var resolvesRemovedTailRef = false;
          var replaysAliveTailRef = false;
          if (item.bubbleBeforeById != null) {
            for (final entry in item.bubbleBeforeById!.entries) {
              final beforeB = entry.value;
              final afterB = item.bubbleAfterById?[entry.key];
              final beforeTid = (beforeB != null &&
                      beforeB.supportsTail &&
                      beforeB.resolvedDefaultTailStyle == TailStyle.custom)
                  ? beforeB.defaultCustomTailStyleId
                  : null;
              final afterTid = (afterB != null &&
                      afterB.supportsTail &&
                      afterB.resolvedDefaultTailStyle == TailStyle.custom)
                  ? afterB.defaultCustomTailStyleId
                  : null;
              if (beforeTid != null &&
                  effectiveRemovedTailIds.contains(beforeTid) &&
                  afterTid != beforeTid) {
                resolvesRemovedTailRef = true;
                break;
              }
              if ((beforeTid != null &&
                      targetAliveTailIds.contains(beforeTid)) ||
                  (afterTid != null &&
                      targetAliveTailIds.contains(afterTid) &&
                      !targetDeletedTailIds.contains(afterTid))) {
                replaysAliveTailRef = true;
              }
            }
          }
          if (!replaysAliveTailRef && item.bubbleAfterById != null) {
            for (final afterB in item.bubbleAfterById!.values) {
              final afterTid = (afterB != null &&
                      afterB.supportsTail &&
                      afterB.resolvedDefaultTailStyle == TailStyle.custom)
                  ? afterB.defaultCustomTailStyleId
                  : null;
              if (afterTid != null &&
                  targetAliveTailIds.contains(afterTid) &&
                  !targetDeletedTailIds.contains(afterTid)) {
                replaysAliveTailRef = true;
                break;
              }
            }
          }
          final touchedAffectedBubble = (item.bubbleBeforeById?.keys
                      .any(affectedBubbleIds.contains) ??
                  false) ||
              (item.bubbleAfterById?.keys.any(affectedBubbleIds.contains) ??
                  false);
          if (touchedSameTailForward ||
              resolvesRemovedTailRef ||
              replaysAliveTailRef ||
              touchedAffectedBubble) {
            linked.add(item.activityId);
            if (item.bubbleBeforeById != null) {
              affectedBubbleIds.addAll(item.bubbleBeforeById!.keys);
            }
            if (item.bubbleAfterById != null) {
              affectedBubbleIds.addAll(item.bubbleAfterById!.keys);
            }
            expanded = true;
          }
        }
        // 3. M9-01-B & R13-09: Reverse-trace the FINAL custom tail reference of
        // every affected bubble at `<= idx` to ALL reverted pre-idx
        // `customBubbles` checkpoints that provided or updated that tail ID
        // (regardless of embedded tails or older global versions `Z0` vs `Z1`!).
        if (affectedBubbleIds.isNotEmpty) {
          final finalBubbleAtIdx = <String, CustomBubbleStyle?>{};
          for (var i = 0; i <= idx; i++) {
            final item = _checkpoints[_checkpointOrder[i]];
            if (item == null ||
                item.scope != AgentCheckpointScope.customBubbles) {
              continue;
            }
            final activeAtIdx =
                !item.reverted || linked.contains(item.activityId);
            if (!activeAtIdx) continue;
            if (item.bubbleAfterById != null) {
              for (final entry in item.bubbleAfterById!.entries) {
                if (affectedBubbleIds.contains(entry.key)) {
                  finalBubbleAtIdx[entry.key] = entry.value;
                }
              }
            }
          }
          final referencedTargetTailIds = <String>{};
          for (final bubble in finalBubbleAtIdx.values) {
            if (bubble == null ||
                !bubble.supportsTail ||
                bubble.resolvedDefaultTailStyle != TailStyle.custom) {
              continue;
            }
            final tid = bubble.defaultCustomTailStyleId;
            if (tid != null && tid.isNotEmpty) {
              referencedTargetTailIds.add(tid);
            }
          }
          if (referencedTargetTailIds.isNotEmpty) {
            for (var i = 0; i <= idx; i++) {
              final item = _checkpoints[_checkpointOrder[i]];
              if (item == null ||
                  !item.reverted ||
                  item.scope != AgentCheckpointScope.customBubbles ||
                  linked.contains(item.activityId)) {
                continue;
              }
              final providesOrUpdatesTail = item.tailAfterById?.entries.any(
                    (e) =>
                        referencedTargetTailIds.contains(e.key) &&
                        e.value != null,
                  ) ??
                  false;
              if (!providesOrUpdatesTail) continue;
              linked.add(item.activityId);
              if (item.bubbleBeforeById != null) {
                affectedBubbleIds.addAll(item.bubbleBeforeById!.keys);
              }
              if (item.bubbleAfterById != null) {
                affectedBubbleIds.addAll(item.bubbleAfterById!.keys);
              }
              expanded = true;
            }
          }
        }
      }
      return linked;
    }

    ({
      List<AgentMutationCheckpoint> reverseAfter,
      List<AgentMutationCheckpoint> forwardThrough,
    }) collectRestoreChains(
      int idx,
      bool Function(AgentMutationCheckpoint item) matches,
    ) {
      final reverseAfter = <AgentMutationCheckpoint>[];
      final forwardThrough = <AgentMutationCheckpoint>[];
      if (idx >= 0) {
        // Active steps AFTER idx must be undone first so state matches
        // right AFTER idx (fixing D12).
        for (var i = _checkpointOrder.length - 1; i > idx; i--) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item != null && matches(item) && !item.reverted) {
            reverseAfter.add(item);
          }
        }
        // Reverted steps up through idx are re-applied chronologically.
        for (var i = 0; i <= idx; i++) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item != null && matches(item) && item.reverted) {
            forwardThrough.add(item);
          }
        }
      }
      if (reverseAfter.isEmpty && forwardThrough.isEmpty && cp.reverted) {
        forwardThrough.add(cp);
      }
      return (reverseAfter: reverseAfter, forwardThrough: forwardThrough);
    }

    var touchedTails = false;
    var linkedTailIdsForBubbleRestore = <String>{};
    var linkedComboBubbleIdsForTailRestore = <String>{};

    switch (cp.scope) {
      case AgentCheckpointScope.workspace:
        final ws = _workspaceHistory;
        if (ws == null) {
          throw StateError('请先打开对应工程后再回调此工作区操作');
        }
        // M-03: Enforce workspace read-only/load-failed gate on AI timeline restore!
        final readyCheck = ws.ensureReady?.call();
        if (readyCheck is Future<void>) {
          await readyCheck;
        }
        if (cp.projectId != null && ws.projectId() != cp.projectId) {
          throw StateError('当前已切换到其他工程，请先切回原工程后再回调');
        }
        final after = cp.afterWorkspace;
        if (after == null) {
          throw StateError('该操作缺少执行后快照');
        }
        final wsIdx = _checkpointOrder.indexOf(activityId);
        if (wsIdx < 0 || _checkpoints[activityId] == null) {
          throw StateError('该操作记录已被清空或已失效，已取消回调');
        }
        if (effectiveForce) {
          ws.restoreSnapshot(after, label: '回调 AI：${cp.displayLabel}');
        } else {
          final current = ws.captureSnapshot();
          if (current == null) {
            ws.restoreSnapshot(after, label: '回调 AI：${cp.displayLabel}');
          } else {
            final chains = collectRestoreChains(
              wsIdx,
              (item) =>
                  item.scope == AgentCheckpointScope.workspace &&
                  item.projectId == cp.projectId,
            );
            var working = current;
            final allConflicts = <String>[];
            for (final step in chains.reverseAfter) {
              final stepBefore = step.beforeWorkspace;
              final stepAfter = step.afterWorkspace;
              if (stepBefore == null || stepAfter == null) {
                allConflicts.add('「${step.displayLabel}」缺少完整前后快照');
                break;
              }
              final merged = ProjectDocument.mergeThreeWay(
                base: stepAfter,
                target: stepBefore,
                current: working,
              );
              if (merged.hasConflict) {
                allConflicts.addAll(merged.conflicts);
                break;
              }
              working = merged.document!;
            }
            if (allConflicts.isEmpty) {
              for (final step in chains.forwardThrough) {
                final stepBefore = step.beforeWorkspace;
                final stepAfter = step.afterWorkspace;
                if (stepBefore == null || stepAfter == null) {
                  allConflicts.add('「${step.displayLabel}」缺少完整前后快照');
                  break;
                }
                final merged = ProjectDocument.mergeThreeWay(
                  base: stepBefore,
                  target: stepAfter,
                  current: working,
                );
                if (merged.hasConflict) {
                  allConflicts.addAll(merged.conflicts);
                  break;
                }
                working = merged.document!;
              }
            }
            if (allConflicts.isNotEmpty) {
              throw AgentTimelineConflictException(
                '检测到后续存在重叠的人工编辑，直接回调覆盖会丢失这些人工改动：\n• ${allConflicts.take(4).join('\n• ')}',
                conflicts: allConflicts,
                activityId: activityId,
                isRevert: false,
                conflictToken: _computeConflictToken(cp),
              );
            }
            preservedManualEdits = !working.sameSemanticContent(after);
            if (!working.sameSemanticContent(current)) {
              ws.restoreSnapshot(working, label: '回调 AI：${cp.displayLabel}');
            }
          }
        }
      case AgentCheckpointScope.customBubbles:
        // F03, F18, F24: Run conflict-token validation, delta merge, and
        // two-library commit atomically INSIDE the Tail -> Bubble lock.
        await CustomBubbleLibrary.instance.runCombinedDeltaTransaction<void>(
          validateInLock: null,
          prepareInLock: (liveBubbles, liveTails) {
            final inLockIdx = _checkpointOrder.indexOf(activityId);
            if (inLockIdx < 0 || _checkpoints[activityId] == null) {
              throw StateError('该操作记录已被清空或已失效，已取消回调');
            }
            final linkage = computeBubbleRestoreLinkage(inLockIdx);
            touchedTails = linkage.touchedTails;
            linkedTailIdsForBubbleRestore = linkage.linkedTailIds;
            final shouldTouchTails =
                touchedTails || linkedTailIdsForBubbleRestore.isNotEmpty;
            final liveToken = _computeConflictToken(cp);
            final inLockForce = forceOverwrite &&
                (expectedConflictToken == null ||
                    expectedConflictToken == liveToken);
            final chains = collectRestoreChains(
              inLockIdx,
              (item) =>
                  item.scope == AgentCheckpointScope.customBubbles ||
                  (touchedTails &&
                      item.scope == AgentCheckpointScope.customTails) ||
                  linkedTailIdsForBubbleRestore.contains(item.activityId),
            );
            if (inLockForce) {
              // R3-H07: Always fold in-lock per-ID deltas across `reverseAfter`
              // + `forwardThrough` rather than clobbering with pre-lock snapshots.
              final allSteps = [...chains.reverseAfter, ...chains.forwardThrough];
              final hasPerIdBubbles = allSteps.any(
                (s) => s.bubbleBeforeById != null || s.bubbleAfterById != null,
              );
              final Map<String, CustomBubbleStyle?> bubbleDelta;
              if (hasPerIdBubbles) {
                final working = Map<String, CustomBubbleStyle>.of(liveBubbles);
                for (final step in chains.reverseAfter) {
                  if (step.bubbleBeforeById != null) {
                    _applyForceStepDelta<CustomBubbleStyle>(
                      working: working,
                      targetById: step.bubbleBeforeById,
                      oppositeById: step.bubbleAfterById,
                      same: _sameBubbleStyle,
                    );
                  } else if (step.beforeBubbles != null) {
                    working
                      ..clear()
                      ..addEntries(
                          step.beforeBubbles!.map((b) => MapEntry(b.id, b)));
                  }
                }
                for (final step in chains.forwardThrough) {
                  if (step.bubbleAfterById != null) {
                    _applyForceStepDelta<CustomBubbleStyle>(
                      working: working,
                      targetById: step.bubbleAfterById,
                      oppositeById: step.bubbleBeforeById,
                      same: _sameBubbleStyle,
                    );
                  } else if (step.afterBubbles != null) {
                    working
                      ..clear()
                      ..addEntries(
                          step.afterBubbles!.map((b) => MapEntry(b.id, b)));
                  }
                }
                bubbleDelta = _computeDeltaFromLive<CustomBubbleStyle>(
                  liveById: liveBubbles,
                  desired: working.values.toList(growable: false),
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                );
              } else if (cp.afterBubbles != null) {
                bubbleDelta = _computeDeltaFromLive<CustomBubbleStyle>(
                  liveById: liveBubbles,
                  desired: cp.afterBubbles!,
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                );
              } else {
                bubbleDelta = const <String, CustomBubbleStyle?>{};
              }
              final Map<String, CustomTailStyle?> tailDelta;
              if (shouldTouchTails) {
                final hasPerIdTails = allSteps.any(
                  (s) => s.tailBeforeById != null || s.tailAfterById != null,
                );
                if (hasPerIdTails) {
                  final working = Map<String, CustomTailStyle>.of(liveTails);
                  for (final step in chains.reverseAfter) {
                    if (step.tailBeforeById != null) {
                      _applyForceStepDelta<CustomTailStyle>(
                        working: working,
                        targetById: step.tailBeforeById,
                        oppositeById: step.tailAfterById,
                        same: _sameTailStyle,
                      );
                    } else if (step.beforeTails != null) {
                      working
                        ..clear()
                        ..addEntries(
                            step.beforeTails!.map((t) => MapEntry(t.id, t)));
                    }
                  }
                  for (final step in chains.forwardThrough) {
                    if (step.tailAfterById != null) {
                      _applyForceStepDelta<CustomTailStyle>(
                        working: working,
                        targetById: step.tailAfterById,
                        oppositeById: step.tailBeforeById,
                        same: _sameTailStyle,
                      );
                    } else if (step.afterTails != null) {
                      working
                        ..clear()
                        ..addEntries(
                            step.afterTails!.map((t) => MapEntry(t.id, t)));
                    }
                  }
                  tailDelta = _computeDeltaFromLive<CustomTailStyle>(
                    liveById: liveTails,
                    desired: working.values.toList(growable: false),
                    idOf: (s) => s.id,
                    same: _sameTailStyle,
                  );
                } else if (cp.afterTails != null) {
                  tailDelta = _computeDeltaFromLive<CustomTailStyle>(
                    liveById: liveTails,
                    desired: cp.afterTails!,
                    idOf: (s) => s.id,
                    same: _sameTailStyle,
                  );
                } else {
                  tailDelta = const <String, CustomTailStyle?>{};
                }
              } else {
                tailDelta = const <String, CustomTailStyle?>{};
              }
              return _validateDualLibraryPlan(
                liveBubbles: liveBubbles,
                liveTails: liveTails,
                bubbleDelta: bubbleDelta,
                tailDelta: tailDelta,
                actionLabel: '回调操作',
              );
            }
            var workingBubbles = List<CustomBubbleStyle>.of(liveBubbles.values);
            var workingTails = List<CustomTailStyle>.of(liveTails.values);
            var bubblesTouched = false;
            var tailsTouched = false;
            final conflicts = <String>[];
            void applyStep(
              AgentMutationCheckpoint step, {
              required bool reverse,
            }) {
              if (conflicts.isNotEmpty) return;
              if (step.bubbleBeforeById != null &&
                  step.bubbleAfterById != null) {
                final m = _mergeScopedDeltaMap<CustomBubbleStyle>(
                  baseById:
                      reverse ? step.bubbleAfterById! : step.bubbleBeforeById!,
                  targetById:
                      reverse ? step.bubbleBeforeById! : step.bubbleAfterById!,
                  current: workingBubbles,
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                  labelOf: (s) => '自定义气泡「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  return;
                }
                workingBubbles = m.items!;
                bubblesTouched = true;
              } else if (step.beforeBubbles != null &&
                  step.afterBubbles != null) {
                final m = _mergeKeyedList<CustomBubbleStyle>(
                  base: reverse ? step.afterBubbles! : step.beforeBubbles!,
                  target: reverse ? step.beforeBubbles! : step.afterBubbles!,
                  current: workingBubbles,
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                  labelOf: (s) => '自定义气泡「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  return;
                }
                workingBubbles = m.items!;
                bubblesTouched = true;
              }
              if (step.tailBeforeById != null && step.tailAfterById != null) {
                final m = _mergeScopedDeltaMap<CustomTailStyle>(
                  baseById:
                      reverse ? step.tailAfterById! : step.tailBeforeById!,
                  targetById:
                      reverse ? step.tailBeforeById! : step.tailAfterById!,
                  current: workingTails,
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                  labelOf: (s) => '自定义尾巴「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  return;
                }
                workingTails = m.items!;
                tailsTouched = true;
              } else if (step.beforeTails != null && step.afterTails != null) {
                final m = _mergeKeyedList<CustomTailStyle>(
                  base: reverse ? step.afterTails! : step.beforeTails!,
                  target: reverse ? step.beforeTails! : step.afterTails!,
                  current: workingTails,
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                  labelOf: (s) => '自定义尾巴「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  return;
                }
                workingTails = m.items!;
                tailsTouched = true;
              }
            }

            for (final step in chains.reverseAfter) {
              applyStep(step, reverse: true);
            }
            for (final step in chains.forwardThrough) {
              applyStep(step, reverse: false);
            }
            if (conflicts.isNotEmpty) {
              throw AgentTimelineConflictException(
                '检测到素材库存在重叠的人工改动：\n• ${conflicts.take(4).join('\n• ')}',
                conflicts: conflicts,
                activityId: activityId,
                isRevert: false,
                conflictToken: liveToken,
              );
            }
            if (bubblesTouched &&
                cp.afterBubbles != null &&
                workingBubbles.length != cp.afterBubbles!.length) {
              preservedManualEdits = true;
            }
            return _validateDualLibraryPlan(
              liveBubbles: liveBubbles,
              liveTails: liveTails,
              bubbleDelta: bubblesTouched
                  ? _computeDeltaFromLive<CustomBubbleStyle>(
                      liveById: liveBubbles,
                      desired: workingBubbles,
                      idOf: (s) => s.id,
                      same: _sameBubbleStyle,
                    )
                  : const <String, CustomBubbleStyle?>{},
              tailDelta: tailsTouched
                  ? _computeDeltaFromLive<CustomTailStyle>(
                      liveById: liveTails,
                      desired: workingTails,
                      idOf: (s) => s.id,
                      same: _sameTailStyle,
                    )
                  : const <String, CustomTailStyle?>{},
              actionLabel: '回调操作',
            );
          },
          onCommitted: () {},
        );
      case AgentCheckpointScope.customTails:
        await CustomBubbleLibrary.instance.runCombinedDeltaTransaction<void>(
          validateInLock: null,
          prepareInLock: (liveBubbles, liveTails) {
            final inLockIdx = _checkpointOrder.indexOf(activityId);
            if (inLockIdx < 0 || _checkpoints[activityId] == null) {
              throw StateError('该操作记录已被清空或已失效，已取消回调');
            }
            linkedComboBubbleIdsForTailRestore =
                computeTailRestoreLinkedBubbles(inLockIdx);
            final liveToken = _computeConflictToken(cp);
            final inLockForce = forceOverwrite &&
                (expectedConflictToken == null ||
                    expectedConflictToken == liveToken);
            final chains = collectRestoreChains(
              inLockIdx,
              (item) =>
                  item.scope == AgentCheckpointScope.customTails ||
                  linkedComboBubbleIdsForTailRestore.contains(item.activityId),
            );
            if (inLockForce) {
              // R3-H07, R4-M05 & R4-M06: Fold per-ID tail deltas AND any linked
              // combo-bubble reverse deltas atomically, skipping unchanged no-op IDs.
              final allSteps = [...chains.reverseAfter, ...chains.forwardThrough];
              final hasPerIdTails = allSteps.any(
                (s) => s.tailBeforeById != null || s.tailAfterById != null,
              );
              final Map<String, CustomTailStyle?> tailDelta;
              if (hasPerIdTails) {
                final working = Map<String, CustomTailStyle>.of(liveTails);
                for (final step in chains.reverseAfter) {
                  if (step.tailBeforeById != null) {
                    _applyForceStepDelta<CustomTailStyle>(
                      working: working,
                      targetById: step.tailBeforeById,
                      oppositeById: step.tailAfterById,
                      same: _sameTailStyle,
                    );
                  } else if (step.beforeTails != null) {
                    working
                      ..clear()
                      ..addEntries(
                          step.beforeTails!.map((t) => MapEntry(t.id, t)));
                  }
                }
                for (final step in chains.forwardThrough) {
                  if (step.tailAfterById != null) {
                    _applyForceStepDelta<CustomTailStyle>(
                      working: working,
                      targetById: step.tailAfterById,
                      oppositeById: step.tailBeforeById,
                      same: _sameTailStyle,
                    );
                  } else if (step.afterTails != null) {
                    working
                      ..clear()
                      ..addEntries(
                          step.afterTails!.map((t) => MapEntry(t.id, t)));
                  }
                }
                tailDelta = _computeDeltaFromLive<CustomTailStyle>(
                  liveById: liveTails,
                  desired: working.values.toList(growable: false),
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                );
              } else if (cp.afterTails != null) {
                tailDelta = _computeDeltaFromLive<CustomTailStyle>(
                  liveById: liveTails,
                  desired: cp.afterTails!,
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                );
              } else {
                tailDelta = const <String, CustomTailStyle?>{};
              }
              final Map<String, CustomBubbleStyle?> bubbleDelta;
              if (linkedComboBubbleIdsForTailRestore.isNotEmpty) {
                final workingBubbles =
                    Map<String, CustomBubbleStyle>.of(liveBubbles);
                for (final step in chains.reverseAfter) {
                  if (step.bubbleBeforeById != null) {
                    _applyForceStepDelta<CustomBubbleStyle>(
                      working: workingBubbles,
                      targetById: step.bubbleBeforeById,
                      oppositeById: step.bubbleAfterById,
                      same: _sameBubbleStyle,
                    );
                  }
                }
                // M8-01: Also fold forward-replayed linked `customBubbles` steps
                // in the force-override branch so `restore(delete T, force: true)`
                // cascades `delete B` instead of aborting with dangling-tail error!
                for (final step in chains.forwardThrough) {
                  if (step.bubbleAfterById != null) {
                    _applyForceStepDelta<CustomBubbleStyle>(
                      working: workingBubbles,
                      targetById: step.bubbleAfterById,
                      oppositeById: step.bubbleBeforeById,
                      same: _sameBubbleStyle,
                    );
                  }
                }
                bubbleDelta = _computeDeltaFromLive<CustomBubbleStyle>(
                  liveById: liveBubbles,
                  desired: workingBubbles.values.toList(growable: false),
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                );
              } else {
                bubbleDelta = const <String, CustomBubbleStyle?>{};
              }
              return _validateDualLibraryPlan(
                liveBubbles: liveBubbles,
                liveTails: liveTails,
                bubbleDelta: bubbleDelta,
                tailDelta: tailDelta,
                actionLabel: '回调操作',
              );
            }
            var workingBubbles = List<CustomBubbleStyle>.of(liveBubbles.values);
            var workingTails = List<CustomTailStyle>.of(liveTails.values);
            var bubblesTouched = false;
            final conflicts = <String>[];
            void applyTailStep(
              AgentMutationCheckpoint step, {
              required bool reverse,
            }) {
              if (conflicts.isNotEmpty) return;
              if (step.bubbleBeforeById != null &&
                  step.bubbleAfterById != null) {
                final mb = _mergeScopedDeltaMap<CustomBubbleStyle>(
                  baseById:
                      reverse ? step.bubbleAfterById! : step.bubbleBeforeById!,
                  targetById:
                      reverse ? step.bubbleBeforeById! : step.bubbleAfterById!,
                  current: workingBubbles,
                  idOf: (s) => s.id,
                  same: _sameBubbleStyle,
                  labelOf: (s) => '自定义气泡「${s.name}」',
                );
                if (mb.conflicts.isNotEmpty) {
                  conflicts.addAll(mb.conflicts);
                  return;
                }
                workingBubbles = mb.items!;
                bubblesTouched = true;
              }
              if (step.tailBeforeById != null && step.tailAfterById != null) {
                final m = _mergeScopedDeltaMap<CustomTailStyle>(
                  baseById:
                      reverse ? step.tailAfterById! : step.tailBeforeById!,
                  targetById:
                      reverse ? step.tailBeforeById! : step.tailAfterById!,
                  current: workingTails,
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                  labelOf: (s) => '自定义尾巴「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  return;
                }
                workingTails = m.items!;
              } else if (step.beforeTails != null && step.afterTails != null) {
                final m = _mergeKeyedList<CustomTailStyle>(
                  base: reverse ? step.afterTails! : step.beforeTails!,
                  target: reverse ? step.beforeTails! : step.afterTails!,
                  current: workingTails,
                  idOf: (s) => s.id,
                  same: _sameTailStyle,
                  labelOf: (s) => '自定义尾巴「${s.name}」',
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  return;
                }
                workingTails = m.items!;
              }
            }

            for (final step in chains.reverseAfter) {
              applyTailStep(step, reverse: true);
            }
            for (final step in chains.forwardThrough) {
              applyTailStep(step, reverse: false);
            }
            if (conflicts.isNotEmpty) {
              throw AgentTimelineConflictException(
                '检测到尾巴库存在重叠的人工改动：\n• ${conflicts.take(4).join('\n• ')}',
                conflicts: conflicts,
                activityId: activityId,
                isRevert: false,
                conflictToken: liveToken,
              );
            }
            if (cp.afterTails != null &&
                workingTails.length != cp.afterTails!.length) {
              preservedManualEdits = true;
            }
            return _validateDualLibraryPlan(
              liveBubbles: liveBubbles,
              liveTails: liveTails,
              bubbleDelta: bubblesTouched
                  ? _computeDeltaFromLive<CustomBubbleStyle>(
                      liveById: liveBubbles,
                      desired: workingBubbles,
                      idOf: (s) => s.id,
                      same: _sameBubbleStyle,
                    )
                  : const <String, CustomBubbleStyle?>{},
              tailDelta: _computeDeltaFromLive<CustomTailStyle>(
                liveById: liveTails,
                desired: workingTails,
                idOf: (s) => s.id,
                same: _sameTailStyle,
              ),
              actionLabel: '回调操作',
            );
          },
          onCommitted: () {},
        );
      case AgentCheckpointScope.aiPolicy:
        if (cp.afterPolicy != null) {
          late AiBubblePolicy nextPolicy;
          await updateAppSettings((currentSettings) {
            final polIdx = _checkpointOrder.indexOf(activityId);
            if (polIdx < 0 || _checkpoints[activityId] == null) {
              throw StateError('该操作记录已被清空或已失效，已取消回调');
            }
            final livePolicyToken = _computeConflictToken(
              cp,
              livePolicy: currentSettings.aiBubblePolicy,
            );
            final inLockForce = forceOverwrite &&
                (expectedConflictToken == null ||
                    expectedConflictToken == livePolicyToken);
            nextPolicy = cp.afterPolicy!;
            if (!inLockForce && cp.beforePolicy != null) {
              final chains = collectRestoreChains(
                polIdx,
                (item) => item.scope == AgentCheckpointScope.aiPolicy,
              );
              var workingPolicy = currentSettings.aiBubblePolicy;
              final conflicts = <String>[];
              for (final step in chains.reverseAfter) {
                if (step.beforePolicy == null || step.afterPolicy == null) {
                  continue;
                }
                final m = _mergePolicyThreeWay(
                  base: step.afterPolicy!,
                  target: step.beforePolicy!,
                  current: workingPolicy,
                );
                if (m.conflicts.isNotEmpty) {
                  conflicts.addAll(m.conflicts);
                  break;
                }
                workingPolicy = m.policy!;
              }
              if (conflicts.isEmpty) {
                for (final step in chains.forwardThrough) {
                  if (step.beforePolicy == null || step.afterPolicy == null) {
                    continue;
                  }
                  final m = _mergePolicyThreeWay(
                    base: step.beforePolicy!,
                    target: step.afterPolicy!,
                    current: workingPolicy,
                  );
                  if (m.conflicts.isNotEmpty) {
                    conflicts.addAll(m.conflicts);
                    break;
                  }
                  workingPolicy = m.policy!;
                }
              }
              if (conflicts.isNotEmpty) {
                throw AgentTimelineConflictException(
                  '检测到 AI 气泡白名单存在重叠的人工改动：\n• ${conflicts.take(4).join('\n• ')}',
                  conflicts: conflicts,
                  activityId: activityId,
                  isRevert: false,
                  conflictToken: livePolicyToken,
                );
              }
              preservedManualEdits =
                  !_samePolicy(workingPolicy, cp.afterPolicy!);
              nextPolicy = workingPolicy;
            }
            return currentSettings.copyWith(aiBubblePolicy: nextPolicy);
          });
          notifyPolicyChanged(nextPolicy);
        }
    }
    final finalTargetIdx = _checkpointOrder.indexOf(activityId);
    if (finalTargetIdx >= 0 && _checkpoints.containsKey(activityId)) {
      for (var i = 0; i < _checkpointOrder.length; i++) {
        final id = _checkpointOrder[i];
        final item = _checkpoints[id];
        if (item == null) continue;
        final sameScope =
            item.scope == cp.scope && item.projectId == cp.projectId;
        final linkedTail =
            (touchedTails && item.scope == AgentCheckpointScope.customTails) ||
                linkedTailIdsForBubbleRestore.contains(id);
        final linkedComboBubble =
            linkedComboBubbleIdsForTailRestore.contains(id);
        if (sameScope || linkedTail || linkedComboBubble) {
          _checkpoints[id] = item.copyWith(reverted: i > finalTargetIdx);
        }
      }
    }
    if (cp.scope == AgentCheckpointScope.workspace) {
      _workspaceHistory?.syncLastCommandAfterAiStates?.call();
    }
    checkpointRevision.value++;
    return preservedManualEdits
        ? '已回调 AI 修改「${cp.displayLabel}」，并保留了人工编辑'
        : '已回调到「${cp.displayLabel}」执行后的状态';
  }

  @visibleForTesting
  void debugClearCheckpoints() {
    _checkpoints.clear();
    _checkpointOrder.clear();
    checkpointRevision.value++;
  }

  void markAllRead() {
    unreadMutationCount.value = 0;
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    if (!platform_mcp.isMcpBridgeSupported) {
      status.value = McpServerStatus.unsupported;
      await Future.wait([
        CustomBubbleLibrary.instance.ensureLoaded(),
        CustomTailLibrary.instance.ensureLoaded(),
      ]);
      return;
    }
    // Subscribe immediately and notify main process so startup MCP requests
    // never black-hole while libraries load asynchronously.
    platform_mcp.subscribeMcpCommands(_handleIncomingCommand);
    platform_mcp.subscribeMcpActivities(_handleIncomingActivity);
    platform_mcp.subscribeMcpStatus(_handleIncomingStatus);
    platform_mcp.subscribeBeforeClose((reqId) {
      unawaited(_handleBeforeCloseRequest(reqId));
    });
    platform_mcp.subscribeCloseCancelled((cancelledReqId) {
      _handleCloseCancelledNotification(cancelledReqId);
    });
    platform_mcp.notifyMcpReady();
    await Future.wait([
      CustomBubbleLibrary.instance.ensureLoaded(),
      CustomTailLibrary.instance.ensureLoaded(),
      refreshStatus(),
      refreshActivities(),
    ]);
  }

  bool get isClosingWindow => _closingWindow;

  void _setCloseWriteGates(bool rejectNewWrites) {
    CustomBubbleLibrary.instance.setRejectNewWritesForClose(rejectNewWrites);
    CustomTailLibrary.instance.setRejectNewWritesForClose(rejectNewWrites);
    setRejectStickerWritesForClose(rejectNewWrites);
    setRejectAppSettingsWritesForClose(rejectNewWrites);
  }

  Future<({bool sentAck, bool ok, String? error})> _handleBeforeCloseRequest(
    String reqId, {
    bool sendPlatformAck = true,
  }) async {
    // H09, R3-H06, R3-M10, R4-H03, R4-M09A & M6-13:
    // Bind each close handshake to its unique `reqId` AND distinct lock owner
    // `close:$reqId`, close write gates across all global stores so open dialogs
    // cannot enqueue brand-new writes during close, and drain already-in-flight
    // writes + workspace flushes to a verified fixed point before ACK.
    final owner = 'close:$reqId';
    _activeCloseRequestId = reqId;
    _closingWindow = true;
    _setCloseWriteGates(true);
    bool isStillActive() => _closingWindow && _activeCloseRequestId == reqId;
    var ok = true;
    String? errorMessage;
    try {
      if (_commandQueue != null) {
        await _commandQueue!.catchError((_) {});
      }
      if (!isStillActive()) {
        return (sentAck: false, ok: false, error: null);
      }
      Future<void> waitAllStores() => Future.wait([
            CustomTailLibrary.instance
                .waitForPendingMutations(propagateError: true),
            CustomBubbleLibrary.instance
                .waitForPendingMutations(propagateError: true),
            waitForPendingAppSettingsTransactions(propagateError: true),
            waitForPendingStickerMutations(propagateError: true),
          ]);
      var converged = false;
      for (var pass = 0; pass < 6; pass++) {
        final beforeSig = (
          CustomBubbleLibrary.instance.revision.value,
          CustomTailLibrary.instance.revision.value,
          stickerLibraryMutationSeq,
          appSettingsMutationSeq,
        );
        await waitAllStores();
        if (!isStillActive()) {
          unlockActiveWorkspaceSwitch(lockOwner: owner);
          return (sentAck: false, ok: false, error: null);
        }
        await flushActiveWorkspaceBeforeSwitch(
          lockAfterFlush: true,
          lockOwner: owner,
        );
        if (!isStillActive()) {
          unlockActiveWorkspaceSwitch(lockOwner: owner);
          return (sentAck: false, ok: false, error: null);
        }
        final afterSig = (
          CustomBubbleLibrary.instance.revision.value,
          CustomTailLibrary.instance.revision.value,
          stickerLibraryMutationSeq,
          appSettingsMutationSeq,
        );
        final allIdle = !CustomBubbleLibrary.instance.hasPendingMutations &&
            !CustomTailLibrary.instance.hasPendingMutations &&
            !hasPendingStickerMutations &&
            !hasPendingAppSettingsTransactions;
        if (beforeSig == afterSig && allIdle) {
          converged = true;
          break;
        }
      }
      // M7-07: Never report successful close ACK when the fixed-point drain
      // loop exhausts its pass limit without reaching a quiescent state!
      if (!converged) {
        throw StateError('关闭前保存排空未能在限定轮次内收敛，已取消关闭以防丢失未落盘修改');
      }
    } catch (error) {
      if (!isStillActive()) {
        unlockActiveWorkspaceSwitch(lockOwner: owner);
        return (sentAck: false, ok: false, error: null);
      }
      ok = false;
      errorMessage = error.toString();
      _closingWindow = false;
      _activeCloseRequestId = null;
      _setCloseWriteGates(false);
      unlockActiveWorkspaceSwitch(lockOwner: owner);
    }
    if (ok && !isStillActive()) {
      unlockActiveWorkspaceSwitch(lockOwner: owner);
      return (sentAck: false, ok: false, error: null);
    }
    if (sendPlatformAck) {
      platform_mcp.sendBeforeCloseAck(
        reqId,
        ok: ok,
        error: errorMessage,
      );
    }
    return (sentAck: true, ok: ok, error: errorMessage);
  }

  void _handleCloseCancelledNotification(String cancelledReqId) {
    // R3-H06, R4-H03 & M6-13: Release strictly the cancelled request's own lock
    // owner and only re-open global write gates when closing actually ends.
    if (cancelledReqId.isNotEmpty) {
      unlockActiveWorkspaceSwitch(lockOwner: 'close:$cancelledReqId');
      if (_activeCloseRequestId == cancelledReqId) {
        _closingWindow = false;
        _activeCloseRequestId = null;
        _setCloseWriteGates(false);
      }
    } else {
      final currentId = _activeCloseRequestId;
      _closingWindow = false;
      _activeCloseRequestId = null;
      _setCloseWriteGates(false);
      if (currentId != null && currentId.isNotEmpty) {
        unlockActiveWorkspaceSwitch(lockOwner: 'close:$currentId');
      }
    }
  }

  @visibleForTesting
  Future<({bool sentAck, bool ok, String? error})> debugRunBeforeClose(
    String reqId,
  ) =>
      _handleBeforeCloseRequest(reqId, sendPlatformAck: false);

  @visibleForTesting
  void debugNotifyCloseCancelled(String cancelledReqId) =>
      _handleCloseCancelledNotification(cancelledReqId);

  void _handleIncomingStatus(String rawJson) {
    try {
      final parsed = jsonDecode(rawJson);
      if (parsed is Map<String, dynamic>) {
        status.value = McpServerStatus.fromJson(parsed);
      }
    } catch (_) {
      // Ignore malformed status push.
    }
  }

  Future<McpServerStatus> refreshStatus() async {
    final raw = await platform_mcp.getMcpStatusJson();
    if (raw == null || raw.isEmpty) {
      status.value = McpServerStatus.unsupported;
      return status.value;
    }
    try {
      final parsed = jsonDecode(raw);
      if (parsed is Map<String, dynamic>) {
        status.value = McpServerStatus.fromJson(parsed);
      }
    } catch (_) {
      // Keep last known status.
    }
    return status.value;
  }

  Future<McpServerStatus> setConfig({bool? enabled, int? port}) async {
    final raw = await platform_mcp.setMcpConfigJson(enabled: enabled, port: port);
    if (raw != null && raw.isNotEmpty) {
      try {
        final parsed = jsonDecode(raw);
        if (parsed is Map<String, dynamic>) {
          status.value = McpServerStatus.fromJson(parsed);
        }
      } catch (_) {}
    }
    return status.value;
  }

  Future<List<AgentActivityEntry>> refreshActivities({int limit = 200}) async {
    final raw = await platform_mcp.getAgentActivityJson(limit: limit);
    if (raw == null || raw.isEmpty) return activities.value;
    try {
      final parsed = jsonDecode(raw);
      if (parsed is List) {
        final list = [
          for (final item in parsed.whereType<Map<String, dynamic>>())
            AgentActivityEntry.fromJson(item),
        ];
        activities.value = List.unmodifiable(list);
      }
    } catch (_) {}
    return activities.value;
  }

  Future<void> clearActivities() async {
    await platform_mcp.clearAgentActivity();
    activities.value = const [];
    unreadMutationCount.value = 0;
    latestActivity.value = null;
    _checkpoints.clear();
    _checkpointOrder.clear();
    checkpointRevision.value++;
  }

  void _handleIncomingActivity(String rawJson) {
    try {
      final parsed = jsonDecode(rawJson);
      if (parsed is! Map<String, dynamic>) return;
      if (parsed['type'] == 'cleared') {
        activities.value = const [];
        unreadMutationCount.value = 0;
        latestActivity.value = null;
        return;
      }
      final entry = AgentActivityEntry.fromJson(parsed);
      final next = [
        entry,
        ...activities.value.where((item) => item.id != entry.id),
      ];
      if (next.length > 500) next.removeRange(500, next.length);
      activities.value = List.unmodifiable(next);
      latestActivity.value = entry;
      if (entry.isMutation) {
        unreadMutationCount.value = unreadMutationCount.value + 1;
      }
    } catch (_) {
      // Ignore malformed push payloads.
    }
  }

  Future<void> _handleIncomingCommand(String rawJson) {
    if (_closingWindow) {
      try {
        final parsed = jsonDecode(rawJson);
        final id = parsed is Map ? parsed['id']?.toString() : null;
        if (id != null && id.isNotEmpty) {
          platform_mcp.sendMcpCommandResult(
            id,
            jsonEncode({'ok': false, 'error': '软件正在保存并关闭窗口，已拒绝新的 MCP 指令'}),
          );
        }
      } catch (_) {}
      return Future<void>.value();
    }
    final previous = _commandQueue;
    final next = previous == null
        ? _processIncomingCommand(rawJson)
        : previous.then((_) => _processIncomingCommand(rawJson));
    late final Future<void> tail;
    tail = next.catchError((_) {}).whenComplete(() {
      if (identical(_commandQueue, tail)) {
        _commandQueue = null;
      }
    });
    _commandQueue = tail;
    return next;
  }

  Future<void> _processIncomingCommand(String rawJson) async {
    String? id;
    try {
      final parsed = jsonDecode(rawJson);
      if (parsed is! Map<String, dynamic>) return;
      id = parsed['id']?.toString();
      final deadlineMs = (parsed['deadlineMs'] as num?)?.toInt();
      if (deadlineMs != null &&
          DateTime.now().millisecondsSinceEpoch > deadlineMs) {
        return;
      }
      final activityId = parsed['activityId']?.toString();
      final tool = parsed['tool']?.toString() ?? '';
      final args = parsed['args'] is Map<String, dynamic>
          ? parsed['args'] as Map<String, dynamic>
          : parsed['args'] is Map
              ? Map<String, dynamic>.from(parsed['args'] as Map)
              : <String, dynamic>{};
      final data = await executeCommand(tool, args, activityId: activityId);
      if (id != null) {
        platform_mcp.sendMcpCommandResult(
          id,
          jsonEncode({'ok': true, 'data': data}),
        );
      }
    } catch (error) {
      if (id != null) {
        platform_mcp.sendMcpCommandResult(
          id,
          jsonEncode({'ok': false, 'error': error.toString()}),
        );
      }
    }
  }

  /// Dispatches an MCP command directly in Dart (used both by Electron IPC and
  /// by unit/widget tests). When [activityId] is provided, mutating commands
  /// automatically capture before/after snapshots for timeline rollback/restore.
  Future<Map<String, dynamic>> executeCommand(
    String tool,
    Map<String, dynamic> args, {
    String? activityId,
  }) async {
    // Global custom bubble & custom tail library commands work from any screen!
    if (_isGlobalCustomBubbleTool(tool)) {
      final isBubbleMutation = _mutatingBubbleLibraryTools.contains(tool);
      final isPolicyMutation = tool == 'set_ai_bubble_policy';
      final delta = _LibraryToolDelta();
      final result = await _executeCustomBubbleTool(tool, args, delta: delta);
      if (activityId != null && activityId.isNotEmpty) {
        if (isBubbleMutation &&
            (delta.bubbleBeforeById.isNotEmpty ||
                delta.tailBeforeById.isNotEmpty)) {
          // R3-H07 & R4-M05: Rely strictly on in-lock per-ID deltas AND strip
          // unchanged no-op IDs so force-revert never clobbers an untouched ID.
          final cleanedBubbles = _stripNoOpDeltaEntries<CustomBubbleStyle>(
            before: delta.bubbleBeforeById,
            after: delta.bubbleAfterById,
            same: _sameBubbleStyle,
          );
          final cleanedTails = _stripNoOpDeltaEntries<CustomTailStyle>(
            before: delta.tailBeforeById,
            after: delta.tailAfterById,
            same: _sameTailStyle,
          );
          final tailsTouched = cleanedTails.before.isNotEmpty;
          if (cleanedBubbles.before.isNotEmpty || tailsTouched) {
            _storeCheckpoint(
              AgentMutationCheckpoint(
                activityId: activityId,
                tool: tool,
                scope: AgentCheckpointScope.customBubbles,
                summary: result['summary']?.toString() ?? tool,
                bubbleBeforeById: Map.unmodifiable(cleanedBubbles.before),
                bubbleAfterById: Map.unmodifiable(cleanedBubbles.after),
                tailBeforeById: tailsTouched
                    ? Map.unmodifiable(cleanedTails.before)
                    : null,
                tailAfterById: tailsTouched
                    ? Map.unmodifiable(cleanedTails.after)
                    : null,
              ),
            );
          }
        } else if (isPolicyMutation &&
            delta.beforePolicy != null &&
            delta.afterPolicy != null) {
          _storeCheckpoint(
            AgentMutationCheckpoint(
              activityId: activityId,
              tool: tool,
              scope: AgentCheckpointScope.aiPolicy,
              summary: result['summary']?.toString() ?? '修改 AI 气泡白名单',
              beforePolicy: delta.beforePolicy,
              afterPolicy: delta.afterPolicy,
            ),
          );
        }
      }
      return result;
    }
    if (_isGlobalCustomTailTool(tool)) {
      final isTailMutation = _mutatingTailLibraryTools.contains(tool);
      final delta = _LibraryToolDelta();
      final result = await _executeCustomTailTool(tool, args, delta: delta);
      if (activityId != null &&
          activityId.isNotEmpty &&
          isTailMutation &&
          delta.tailBeforeById.isNotEmpty) {
        final cleanedTails = _stripNoOpDeltaEntries<CustomTailStyle>(
          before: delta.tailBeforeById,
          after: delta.tailAfterById,
          same: _sameTailStyle,
        );
        if (cleanedTails.before.isNotEmpty) {
          _storeCheckpoint(
            AgentMutationCheckpoint(
              activityId: activityId,
              tool: tool,
              scope: AgentCheckpointScope.customTails,
              summary: result['summary']?.toString() ?? tool,
              tailBeforeById: Map.unmodifiable(cleanedTails.before),
              tailAfterById: Map.unmodifiable(cleanedTails.after),
            ),
          );
        }
      }
      return result;
    }

    // Project hub level tools:
    const hubTools = {
      'list_projects',
      'create_project',
      'open_project',
      'delete_project',
    };

    if (tool == 'get_app_state') {
      if (_workspaceHandler != null) {
        return _workspaceHandler!(tool, args);
      }
      if (_hubHandler != null) {
        return _hubHandler!(tool, args);
      }
      return {
        'screen': 'initializing',
        'customBubbleCount': CustomBubbleLibrary.instance.styles.length,
        'summary': '软件正在初始化',
      };
    }

    if (hubTools.contains(tool)) {
      if (tool == 'open_project' && _workspaceHandler != null) {
        // Close current workspace first via hub or workspace if needed.
        if (_hubHandler != null) return _hubHandler!(tool, args);
      }
      if (_hubHandler != null) {
        return _hubHandler!(tool, args);
      }
      throw StateError('项目中心尚未就绪，无法执行 $tool');
    }

    if (tool == 'rename_project') {
      final targetPid = args['projectId']?.toString().trim();
      final matchesActiveWorkspace = _workspaceHandler != null &&
          (targetPid == null ||
              targetPid.isEmpty ||
              targetPid == _workspaceHistory?.projectId());
      if (matchesActiveWorkspace) {
        return _executeWorkspaceWithCheckpoint(
          tool,
          args,
          activityId: activityId,
        );
      }
      if (_hubHandler != null) {
        return _hubHandler!(tool, args);
      }
      throw StateError('未找到可重命名的工程上下文');
    }

    if (_workspaceHandler != null) {
      return _executeWorkspaceWithCheckpoint(
        tool,
        args,
        activityId: activityId,
      );
    }
    throw StateError(
      '当前位于「项目中心」，尚未打开任何工程。请先调用 open_project 或 create_project 打开一个工程后再执行 $tool。',
    );
  }

  Future<Map<String, dynamic>> _executeWorkspaceWithCheckpoint(
    String tool,
    Map<String, dynamic> args, {
    String? activityId,
  }) async {
    final ws = _workspaceHistory;
    final readyCheck = ws?.ensureReady?.call();
    if (readyCheck is Future<void>) {
      await readyCheck;
    }
    final handler = _workspaceHandler;
    if (handler == null || (ws != null && !identical(_workspaceHistory, ws))) {
      throw StateError('工作区已关闭或切换，指令 $tool 已取消');
    }
    final capture = activityId != null &&
        activityId.isNotEmpty &&
        ws != null &&
        _mutatingWorkspaceTools.contains(tool);
    final supportsCommitBoundary = ws?.consumeLastCommitPair != null;
    final fallbackBeforeDoc =
        (capture && !supportsCommitBoundary) ? ws.captureSnapshot() : null;
    final beforeProjectId = capture ? ws.projectId() : null;
    final result = await handler(tool, args);
    if (capture && identical(_workspaceHistory, ws)) {
      // F01: When the workspace supports synchronous commit boundaries, NEVER
      // fall back to cross-async before/after snapshots (so a zero-match tool
      // like batch_update_bubbles can never absorb concurrent manual edits).
      final commitPair = ws.consumeLastCommitPair?.call();
      final beforeDoc =
          supportsCommitBoundary ? commitPair?.before : fallbackBeforeDoc;
      final afterDoc =
          supportsCommitBoundary ? commitPair?.after : ws.captureSnapshot();
      if (beforeDoc != null &&
          afterDoc != null &&
          !beforeDoc.sameSemanticContent(afterDoc)) {
        // R16 & F17: Bind activityId to the exact DocumentCommand produced by
        // this commit and check whether the user already hit Ctrl+Z before this
        // async tool returned.
        final alreadyReverted =
            ws.bindCheckpointToLastCommit?.call(activityId) ?? false;
        _storeCheckpoint(
          AgentMutationCheckpoint(
            activityId: activityId,
            tool: tool,
            scope: AgentCheckpointScope.workspace,
            summary: result['summary']?.toString() ?? tool,
            projectId: beforeProjectId,
            beforeWorkspace: beforeDoc,
            afterWorkspace: afterDoc,
            reverted: alreadyReverted,
          ),
        );
        ws.syncLastCommandAfterAiStates?.call();
      }
    } else if (tool == 'undo' || tool == 'redo') {
      checkpointRevision.value++;
    }
    return result;
  }

  bool _isGlobalCustomBubbleTool(String tool) => const {
        'list_custom_bubbles',
        'import_custom_bubble_image',
        'update_custom_bubble',
        'preview_custom_bubble',
        'create_custom_bubble_from_recipe',
        'import_custom_bubble_pack',
        'export_custom_bubble_pack',
        'delete_custom_bubble',
        'get_ai_bubble_policy',
        'set_ai_bubble_policy',
      }.contains(tool);

  bool _isGlobalCustomTailTool(String tool) => const {
        'list_custom_tails',
        'create_custom_tail',
        'import_custom_tail_image',
        'update_custom_tail',
        'preview_custom_tail',
        'import_custom_tail_pack',
        'export_custom_tail_pack',
        'delete_custom_tail',
      }.contains(tool);

  ValueChanged<AiBubblePolicy>? _onPolicyChanged;
  Object? _onPolicyChangedToken;
  void registerPolicyChangedListener(
    ValueChanged<AiBubblePolicy> listener, {
    Object? token,
  }) {
    _onPolicyChanged = listener;
    _onPolicyChangedToken = token;
  }

  void unregisterPolicyChangedListener(
    ValueChanged<AiBubblePolicy> listener, {
    Object? token,
  }) {
    final matches = token != null
        ? identical(_onPolicyChangedToken, token)
        : _onPolicyChanged == listener;
    if (matches) {
      _onPolicyChanged = null;
      _onPolicyChangedToken = null;
    }
  }

  void notifyPolicyChanged(AiBubblePolicy policy) {
    _latestPolicy = policy;
    _onPolicyChanged?.call(policy);
    policyRevision.value++;
  }

  Future<
      ({
        bool supportsTail,
        TailStyle defaultTailStyle,
        String? defaultCustomTailStyleId,
        double defaultTailLength,
        double defaultTailBend,
        double defaultTailWidth,
        CustomTailStyle? inlineTail,
      })> _resolveComboTailArgs(
    Map<String, dynamic> args, {
    CustomBubbleStyle? existing,
    required bool defaultSupportsTail,
    required String bubbleNameHint,
  }) async {
    await CustomTailLibrary.instance.ensureLoaded();
    TailStyle? parsedTail;
    final rawStyle = args['defaultTailStyle']?.toString().trim();
    if (rawStyle != null && rawStyle.isNotEmpty) {
      for (final s in TailStyle.values) {
        if (s.name.toLowerCase() == rawStyle.toLowerCase()) {
          parsedTail = s;
          break;
        }
      }
      parsedTail ??= switch (rawStyle) {
        '无' || '无尾' => TailStyle.none,
        '弯尾' => TailStyle.curved,
        '尖尾' => TailStyle.sharp,
        '波浪' || '波浪尾' => TailStyle.wavy,
        '闪电' || '闪电尾' => TailStyle.electric,
        '圆珠' || '圆珠尾' => TailStyle.thought,
        '自定义' || '自定义尾' || '自定义尾巴' => TailStyle.custom,
        _ => null,
      };
    }

    String? customTailId = existing?.defaultCustomTailStyleId;
    var hasInlineCustomTail = false;
    CustomTailStyle? inlineTail;
    if (args['customTail'] is Map) {
      final map = Map<String, dynamic>.from(args['customTail'] as Map);
      final tailName = (map['name']?.toString().trim().isNotEmpty == true)
          ? map['name'].toString().trim()
          : '$bubbleNameHint·专属尾巴';
      final tailIdRaw = map['id']?.toString().trim();
      final recipe = CustomTailRecipe.fromJson(map);
      inlineTail = CustomTailStyle(
        id: tailIdRaw != null && tailIdRaw.isNotEmpty
            ? tailIdRaw
            : newCustomTailStyleId(tailName),
        name: tailName,
        kind: CustomTailKind.vector,
        usageGuide: map['usageGuide']?.toString().trim() ?? '',
        recipe: recipe,
        createdAt: DateTime.now().toUtc(),
      );
      customTailId = inlineTail.id;
      parsedTail = TailStyle.custom;
      hasInlineCustomTail = true;
    } else if (args.containsKey('defaultCustomTailStyleId')) {
      final rawId = args['defaultCustomTailStyleId']?.toString().trim() ?? '';
      customTailId = rawId.isEmpty ? null : rawId;
      if (customTailId != null) {
        parsedTail ??= TailStyle.custom;
        await CustomTailLibrary.instance.ensureDecodedById(customTailId);
      }
    }

    final bool supportsTail;
    if (args['supportsTail'] is bool) {
      supportsTail = args['supportsTail'] == true;
    } else if (parsedTail == TailStyle.none) {
      supportsTail = false;
    } else if (hasInlineCustomTail ||
        (customTailId != null && args.containsKey('defaultCustomTailStyleId')) ||
        (parsedTail != null && parsedTail != TailStyle.auto)) {
      supportsTail = true;
    } else {
      supportsTail = existing?.supportsTail ?? defaultSupportsTail;
    }

    final nextStyle = !supportsTail
        ? TailStyle.curved
        : (parsedTail != null &&
                parsedTail != TailStyle.auto &&
                parsedTail != TailStyle.none)
            ? parsedTail
            : (existing?.resolvedDefaultTailStyle ?? TailStyle.curved);
    final nextCustomId =
        supportsTail && nextStyle == TailStyle.custom ? customTailId : null;
    final nextLen = ((args['defaultTailLength'] as num?)?.toDouble() ??
            existing?.defaultTailLength ??
            TextStyleLimits.defaultTailLength)
        .clamp(TextStyleLimits.minTailLength, TextStyleLimits.maxTailLength);
    final nextBend = ((args['defaultTailBend'] as num?)?.toDouble() ??
            existing?.defaultTailBend ??
            TextStyleLimits.defaultTailBend)
        .clamp(TextStyleLimits.minTailBend, TextStyleLimits.maxTailBend);
    final nextWidth = ((args['defaultTailWidth'] as num?)?.toDouble() ??
            existing?.defaultTailWidth ??
            TextStyleLimits.defaultTailWidth)
        .clamp(TextStyleLimits.minTailWidth, TextStyleLimits.maxTailWidth);
    return (
      supportsTail: supportsTail,
      defaultTailStyle: nextStyle,
      defaultCustomTailStyleId: nextCustomId,
      defaultTailLength: nextLen,
      defaultTailBend: nextBend,
      defaultTailWidth: nextWidth,
      inlineTail: nextCustomId != null ? inlineTail : null,
    );
  }

  Map<String, Object?> _comboTailMeta(
    CustomBubbleStyle s, {
    CustomTailStyle? frozenTailStyleOverride,
    bool useFrozenTailStyle = false,
  }) {
    final tailName = useFrozenTailStyle
        ? frozenTailStyleOverride?.name
        : (s.defaultCustomTailStyleId != null
            ? CustomTailLibrary.instance
                .styleFor(s.defaultCustomTailStyleId)
                ?.name
            : null);
    return {
      'comboType': s.supportsTail ? 'frame_with_tail' : 'frame_only',
      'comboLabel': s.comboSummaryLabel(customTailName: tailName),
      'supportsTail': s.supportsTail,
      if (s.supportsTail) ...{
        'defaultTailStyle': s.resolvedDefaultTailStyle.name,
        if (s.defaultCustomTailStyleId != null)
          'defaultCustomTailStyleId': s.defaultCustomTailStyleId,
        'defaultTailLength': s.defaultTailLength,
        'defaultTailBend': s.defaultTailBend,
        'defaultTailWidth': s.defaultTailWidth,
      },
    };
  }

  Future<Map<String, dynamic>> _executeCustomBubbleTool(
    String tool,
    Map<String, dynamic> args, {
    _LibraryToolDelta? delta,
  }) async {
    final library = CustomBubbleLibrary.instance;
    await library.ensureLoaded();
    await CustomTailLibrary.instance.ensureLoaded();

    switch (tool) {
      case 'list_custom_bubbles':
        final list = library.styles;
        return {
          'count': list.length,
          'styles': [
            for (final s in list)
              {
                'id': s.id,
                'name': s.name,
                'category': s.category,
                'author': s.author,
                'description': s.description,
                'usageGuide': s.effectiveUsageGuide,
                'allowAiUse': s.allowAiUse,
                'hasEditorRecipe': s.editorRecipe != null,
                'imageWidth': s.imageWidth,
                'imageHeight': s.imageHeight,
                'scaleMode': s.scaleMode.name,
                'sliceLeft': s.sliceLeft,
                'sliceRight': s.sliceRight,
                'sliceTop': s.sliceTop,
                'sliceBottom': s.sliceBottom,
                'textInsetLeft': s.textInsetLeft,
                'textInsetRight': s.textInsetRight,
                'textInsetTop': s.textInsetTop,
                'textInsetBottom': s.textInsetBottom,
                ..._comboTailMeta(s),
                if (s.recommendedTextColorValue != null)
                  'recommendedFontColor':
                      '#${s.recommendedTextColorValue!.toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}',
                if (s.recommendedFont != null)
                  'recommendedFontFamily': s.recommendedFont,
              },
          ],
          'summary': '已列出 ${list.length} 款自定义气泡组合',
        };

      case 'import_custom_bubble_image':
        final file = args['file'];
        if (file is! Map) throw ArgumentError('缺少图片文件载荷');
        final b64 = file['base64']?.toString() ?? '';
        var bytes = base64Decode(b64);
        final name = args['name']?.toString().trim();
        if (name == null || name.isEmpty) {
          throw ArgumentError('自定义气泡名称不能为空');
        }
        int? recommendedColor;
        final rawRecColor = args['recommendedFontColor']?.toString().trim();
        if (rawRecColor != null && rawRecColor.isNotEmpty) {
          final hex = rawRecColor.replaceFirst('#', '');
          if (hex.length == 6) {
            final v = int.tryParse(hex, radix: 16);
            if (v != null) recommendedColor = 0xff000000 | v;
          }
        }
        final removeBg = args['removeBackground'] == true;
        final trimTrans = args['trimTransparent'] == true;
        final bgTolerance = (args['bgTolerance'] as num?)?.toInt() ?? 32;
        final explicitGuides = args['sliceLeft'] is num ||
            args['sliceRight'] is num ||
            args['sliceTop'] is num ||
            args['sliceBottom'] is num ||
            args['textInsetLeft'] is num ||
            args['textInsetRight'] is num ||
            args['textInsetTop'] is num ||
            args['textInsetBottom'] is num;
        final autoDetect = args['autoDetectGuides'] is bool
            ? args['autoDetectGuides'] == true
            : !explicitGuides;
        var bgRemoved = false;
        var wasTrimmed = false;
        BubbleGuideMetrics? autoMetrics;
        if (removeBg || trimTrans || autoDetect) {
          final rawImg = await decodeOriginalImage(bytes);
          try {
            if (removeBg || trimTrans) {
              final processed = await processImportedBubbleImage(
                rawImg,
                removeBackground: removeBg,
                bgTolerance: bgTolerance,
                trimTransparent: trimTrans,
              );
              bytes = processed.pngBytes;
              autoMetrics = processed.metrics;
              bgRemoved = processed.backgroundRemoved;
              wasTrimmed = processed.trimmed;
            } else if (autoDetect) {
              autoMetrics = await detectAutoBubbleGuideMetrics(rawImg);
            }
          } finally {
            rawImg.dispose();
          }
        }
        final comboTail = await _resolveComboTailArgs(
          args,
          defaultSupportsTail: false,
          bubbleNameHint: name,
        );
        // F26: Preserve independent description while falling back usageGuide -> description.
        final descriptionText = args['description']?.toString().trim() ?? '';
        final rawUsageGuide = args['usageGuide']?.toString().trim() ?? '';
        final usageText =
            rawUsageGuide.isNotEmpty ? rawUsageGuide : descriptionText;
        // F25: Apply unified pairwise safe-inset normalization (0.84).
        final (safeInsetLeft, safeInsetRight) = normalizeBubbleInsetPair(
          ((args['textInsetLeft'] as num?)?.toDouble() ??
                  autoMetrics?.insetLeft ??
                  0.14)
              .clamp(0.02, 0.45),
          ((args['textInsetRight'] as num?)?.toDouble() ??
                  autoMetrics?.insetRight ??
                  0.14)
              .clamp(0.02, 0.45),
        );
        final (safeInsetTop, safeInsetBottom) = normalizeBubbleInsetPair(
          ((args['textInsetTop'] as num?)?.toDouble() ??
                  autoMetrics?.insetTop ??
                  0.16)
              .clamp(0.02, 0.45),
          ((args['textInsetBottom'] as num?)?.toDouble() ??
                  autoMetrics?.insetBottom ??
                  0.16)
              .clamp(0.02, 0.45),
        );
        final candidateBubble = CustomBubbleStyle(
          id: args['id']?.toString().trim().isNotEmpty == true
              ? args['id'].toString().trim()
              : newCustomBubbleStyleId(name),
          name: name,
          bytes: bytes,
          imageWidth: 0,
          imageHeight: 0,
          createdAt: DateTime.now().toUtc(),
          category: args['category']?.toString().trim().isNotEmpty == true
              ? args['category'].toString().trim()
              : '自定义',
          author: args['author']?.toString().trim() ?? '',
          description: descriptionText,
          usageGuide: usageText,
          allowAiUse: args['allowAiUse'] != false,
          scaleMode: args['scaleMode']?.toString() == 'stretch'
              ? CustomBubbleScaleMode.stretch
              : CustomBubbleScaleMode.nineSlice,
          sliceLeft: ((args['sliceLeft'] as num?)?.toDouble() ??
                  autoMetrics?.sliceLeft ??
                  0.25)
              .clamp(0.05, 0.45),
          sliceRight: ((args['sliceRight'] as num?)?.toDouble() ??
                  autoMetrics?.sliceRight ??
                  0.25)
              .clamp(0.05, 0.45),
          sliceTop: ((args['sliceTop'] as num?)?.toDouble() ??
                  autoMetrics?.sliceTop ??
                  0.25)
              .clamp(0.05, 0.45),
          sliceBottom: ((args['sliceBottom'] as num?)?.toDouble() ??
                  autoMetrics?.sliceBottom ??
                  0.25)
              .clamp(0.05, 0.45),
          textInsetLeft: safeInsetLeft,
          textInsetRight: safeInsetRight,
          textInsetTop: safeInsetTop,
          textInsetBottom: safeInsetBottom,
          supportsTail: comboTail.supportsTail,
          defaultTailStyle: comboTail.defaultTailStyle,
          defaultCustomTailStyleId: comboTail.defaultCustomTailStyleId,
          defaultTailLength: comboTail.defaultTailLength,
          defaultTailBend: comboTail.defaultTailBend,
          defaultTailWidth: comboTail.defaultTailWidth,
          recommendedTextColorValue: recommendedColor,
          recommendedFont: args['recommendedFontFamily']?.toString(),
        );
        final tx = await library.upsertWithOptionalTailAtomic(
          style: candidateBubble,
          inlineTail: comboTail.inlineTail,
        );
        final style = tx.savedBubble;
        if (delta != null) {
          delta.bubbleBeforeById[style.id] = tx.previousBubble;
          delta.bubbleAfterById[style.id] = style;
          if (tx.savedTail != null) {
            delta.tailBeforeById[tx.savedTail!.id] = tx.previousTail;
            delta.tailAfterById[tx.savedTail!.id] = tx.savedTail;
          }
        }
        return {
          'styleId': style.id,
          'name': style.name,
          'imageWidth': style.imageWidth,
          'imageHeight': style.imageHeight,
          'scaleMode': style.scaleMode.name,
          'sliceLeft': style.sliceLeft,
          'sliceRight': style.sliceRight,
          'sliceTop': style.sliceTop,
          'sliceBottom': style.sliceBottom,
          'textInsetLeft': style.textInsetLeft,
          'textInsetRight': style.textInsetRight,
          'textInsetTop': style.textInsetTop,
          'textInsetBottom': style.textInsetBottom,
          ..._comboTailMeta(style),
          'backgroundRemoved': bgRemoved,
          'trimmed': wasTrimmed,
          'autoDetectedGuides': autoMetrics != null,
          'summary':
              '已将图片处理为可用气泡组合「${style.name}」（${_comboTailMeta(style)['comboLabel']}${bgRemoved ? '，已自动抠底' : ''}${wasTrimmed ? '，已裁边' : ''}）',
        };

      case 'update_custom_bubble':
        final styleId =
            (args['styleId'] ?? args['id'])?.toString().trim() ?? '';
        if (styleId.isEmpty) throw ArgumentError('缺少 styleId');
        // H02 & Low: Read LIVE `existing`, merge fields (preserving independent
        // description vs usageGuide), and persist INSIDE the two-library lock.
        final tx = await library.updateByIdWithOptionalTailAtomic(
          styleId: styleId,
          transform: (existing) async {
            var bytes = existing.bytes;
            var imgW = existing.imageWidth;
            var imgH = existing.imageHeight;
            BubbleGuideMetrics? autoMetrics;
            final removeBg = args['removeBackground'] == true;
            final trimTrans = args['trimTransparent'] == true;
            final autoDetect = args['autoDetectGuides'] == true;
            if (removeBg || trimTrans || autoDetect) {
              final rawImg = await decodeOriginalImage(bytes);
              try {
                if (removeBg || trimTrans) {
                  final processed = await processImportedBubbleImage(
                    rawImg,
                    removeBackground: removeBg,
                    bgTolerance: (args['bgTolerance'] as num?)?.toInt() ?? 32,
                    trimTransparent: trimTrans,
                  );
                  bytes = processed.pngBytes;
                  imgW = processed.width;
                  imgH = processed.height;
                  autoMetrics = processed.metrics;
                } else {
                  autoMetrics = await detectAutoBubbleGuideMetrics(rawImg);
                }
              } finally {
                rawImg.dispose();
              }
            }
            int? recommendedColor = existing.recommendedTextColorValue;
            if (args.containsKey('recommendedFontColor')) {
              final rawC =
                  args['recommendedFontColor']?.toString().trim() ?? '';
              if (rawC.isEmpty) {
                recommendedColor = null;
              } else {
                final hex = rawC.replaceFirst('#', '');
                if (hex.length == 6) {
                  final v = int.tryParse(hex, radix: 16);
                  if (v != null) recommendedColor = 0xff000000 | v;
                }
              }
            }
            // R3-L01: Keep `description` and `usageGuide` strictly independent!
            final nextDescription = args.containsKey('description')
                ? (args['description']?.toString().trim() ?? '')
                : existing.description;
            final nextUsage = args.containsKey('usageGuide')
                ? (args['usageGuide']?.toString().trim() ?? '')
                : existing.usageGuide;
            final comboTail = await _resolveComboTailArgs(
              args,
              existing: existing,
              defaultSupportsTail: existing.supportsTail,
              bubbleNameHint:
                  args['name']?.toString().trim().isNotEmpty == true
                      ? args['name'].toString().trim()
                      : existing.name,
            );
            final (safeL, safeR) = normalizeBubbleInsetPair(
              ((args['textInsetLeft'] as num?)?.toDouble() ??
                      autoMetrics?.insetLeft ??
                      existing.textInsetLeft)
                  .clamp(0.02, 0.45),
              ((args['textInsetRight'] as num?)?.toDouble() ??
                      autoMetrics?.insetRight ??
                      existing.textInsetRight)
                  .clamp(0.02, 0.45),
            );
            final (safeT, safeB) = normalizeBubbleInsetPair(
              ((args['textInsetTop'] as num?)?.toDouble() ??
                      autoMetrics?.insetTop ??
                      existing.textInsetTop)
                  .clamp(0.02, 0.45),
              ((args['textInsetBottom'] as num?)?.toDouble() ??
                      autoMetrics?.insetBottom ??
                      existing.textInsetBottom)
                  .clamp(0.02, 0.45),
            );
            final candidateUpdated = CustomBubbleStyle(
              id: existing.id,
              name: args['name']?.toString().trim().isNotEmpty == true
                  ? args['name'].toString().trim()
                  : existing.name,
              bytes: bytes,
              imageWidth: imgW,
              imageHeight: imgH,
              category: args['category']?.toString().trim().isNotEmpty == true
                  ? args['category'].toString().trim()
                  : existing.category,
              author: args['author'] != null
                  ? args['author'].toString().trim()
                  : existing.author,
              description: nextDescription,
              usageGuide: nextUsage,
              allowAiUse: args['allowAiUse'] is bool
                  ? args['allowAiUse'] == true
                  : existing.allowAiUse,
              editorRecipe: existing.editorRecipe,
              scaleMode: args['scaleMode'] != null
                  ? (args['scaleMode'].toString() == 'stretch'
                      ? CustomBubbleScaleMode.stretch
                      : CustomBubbleScaleMode.nineSlice)
                  : existing.scaleMode,
              sliceLeft: ((args['sliceLeft'] as num?)?.toDouble() ??
                      autoMetrics?.sliceLeft ??
                      existing.sliceLeft)
                  .clamp(0.05, 0.45),
              sliceRight: ((args['sliceRight'] as num?)?.toDouble() ??
                      autoMetrics?.sliceRight ??
                      existing.sliceRight)
                  .clamp(0.05, 0.45),
              sliceTop: ((args['sliceTop'] as num?)?.toDouble() ??
                      autoMetrics?.sliceTop ??
                      existing.sliceTop)
                  .clamp(0.05, 0.45),
              sliceBottom: ((args['sliceBottom'] as num?)?.toDouble() ??
                      autoMetrics?.sliceBottom ??
                      existing.sliceBottom)
                  .clamp(0.05, 0.45),
              textInsetLeft: safeL,
              textInsetRight: safeR,
              textInsetTop: safeT,
              textInsetBottom: safeB,
              supportsTail: comboTail.supportsTail,
              defaultTailStyle: comboTail.defaultTailStyle,
              defaultCustomTailStyleId: comboTail.defaultCustomTailStyleId,
              defaultTailLength: comboTail.defaultTailLength,
              defaultTailBend: comboTail.defaultTailBend,
              defaultTailWidth: comboTail.defaultTailWidth,
              recommendedTextColorValue: recommendedColor,
              recommendedFont: args.containsKey('recommendedFontFamily')
                  ? args['recommendedFontFamily']?.toString()
                  : existing.recommendedFont,
              createdAt: existing.createdAt,
            );
            return (style: candidateUpdated, inlineTail: comboTail.inlineTail);
          },
        );
        final updated = tx.savedBubble;
        if (delta != null) {
          delta.bubbleBeforeById[updated.id] = tx.previousBubble;
          delta.bubbleAfterById[updated.id] = updated;
          if (tx.savedTail != null) {
            delta.tailBeforeById[tx.savedTail!.id] = tx.previousTail;
            delta.tailAfterById[tx.savedTail!.id] = tx.savedTail;
          }
        }
        return {
          'styleId': updated.id,
          'name': updated.name,
          'scaleMode': updated.scaleMode.name,
          'sliceLeft': updated.sliceLeft,
          'sliceRight': updated.sliceRight,
          'sliceTop': updated.sliceTop,
          'sliceBottom': updated.sliceBottom,
          'textInsetLeft': updated.textInsetLeft,
          'textInsetRight': updated.textInsetRight,
          'textInsetTop': updated.textInsetTop,
          'textInsetBottom': updated.textInsetBottom,
          ..._comboTailMeta(updated),
          'allowAiUse': updated.allowAiUse,
          'usageGuide': updated.effectiveUsageGuide,
          'summary':
              '已调整自定义气泡组合「${updated.name}」（${_comboTailMeta(updated)['comboLabel']}）',
        };

      case 'preview_custom_bubble':
        final styleId = args['styleId']?.toString().trim() ?? '';
        if (styleId.isEmpty) throw ArgumentError('缺少 styleId');
        final style = library.styleFor(styleId);
        if (style == null) throw StateError('未找到自定义气泡：$styleId');
        // L6-02, L7-02 & L7-03: Freeze BOTH `(style, frozenTailStyle)` AND
        // `frozenComboMeta` synchronously BEFORE any `await`, and decode fresh
        // owned `ui.Image` handles directly from the frozen bytes so concurrent
        // replacements/additions can never cause cross-generation texture or
        // metadata drift!
        CustomTailStyle? frozenTailStyle;
        if (style.supportsTail &&
            style.resolvedDefaultTailStyle == TailStyle.custom &&
            style.defaultCustomTailStyleId != null) {
          frozenTailStyle =
              CustomTailLibrary.instance.styleFor(style.defaultCustomTailStyleId!);
        }
        final frozenComboMeta = _comboTailMeta(
          style,
          frozenTailStyleOverride: frozenTailStyle,
          useFrozenTailStyle: true,
        );
        final decoded = await decodeOriginalImage(style.bytes);
        ui.Image? frozenTailImage;
        try {
          if (frozenTailStyle != null &&
              frozenTailStyle.isImage &&
              frozenTailStyle.imageBytes != null) {
            frozenTailImage =
                await decodeOriginalImage(frozenTailStyle.imageBytes!);
          }
          final pw =
              ((args['width'] as num?)?.toInt() ?? 640).clamp(240, 1200);
          final ph = ((args['height'] as num?)?.toInt() ??
                  (style.supportsTail ? 440 : 380))
              .clamp(160, 1000);
          final showGuides = args['showGuides'] != false;
          final sampleText =
              args['sampleText']?.toString().trim().isNotEmpty == true
                  ? args['sampleText'].toString()
                  : '${style.name}\n这是文字安全区居中效果预览';
          try {
            await FontLibrary.instance.ensureFallbackFontsLoaded();
          } catch (_) {
            // Best-effort in stripped test environments.
          }
          final rec = ui.PictureRecorder();
          final canvas = Canvas(rec);
          // Checkerboard background batched into a single Path.
          const cell = 14.0;
          canvas.drawRect(
            Rect.fromLTWH(0, 0, pw.toDouble(), ph.toDouble()),
            Paint()..color = const Color(0xfff1f5f9),
          );
          final darkCell = Paint()..color = const Color(0xffe2e8f0);
          final checker = Path();
          for (var y = 0.0; y < ph; y += cell) {
            final rowOdd = (y ~/ cell).isOdd;
            for (var x = rowOdd ? 0.0 : cell; x < pw; x += cell * 2) {
              checker.addRect(Rect.fromLTWH(x, y, cell, cell));
            }
          }
          canvas.drawPath(checker, darkCell);
          final bottomMargin = style.supportsTail
              ? math.max(76.0, ph * 0.24)
              : 24.0;
          final dst = Rect.fromLTWH(
            28,
            24,
            pw - 56.0,
            math.max(80.0, ph - 24.0 - bottomMargin),
          );
          final slice = style.centerSliceFor(decoded.width, decoded.height);
          final imgPaint = Paint()..filterQuality = FilterQuality.high;
          final recipeFillInt = style.recipeFillColorValue;
          final recipeStrokeInt = style.recipeStrokeColorValue;
          final recipeFillOpacity = style.recipeFillOpacity ?? 1.0;
          var nineSliceUniformScale = 1.0;
          if (slice != null) {
            final fixedW = slice.left + (decoded.width - slice.right);
            final fixedH = slice.top + (decoded.height - slice.bottom);
            final maxBorderW = math.max(1.0, dst.width * 0.84);
            final maxBorderH = math.max(1.0, dst.height * 0.84);
            final scaleW = fixedW > maxBorderW ? maxBorderW / fixedW : 1.0;
            final scaleH = fixedH > maxBorderH ? maxBorderH / fixedH : 1.0;
            nineSliceUniformScale = math.min(scaleW, scaleH).clamp(0.005, 1.0);
          }
          void paintPreviewBubble() {
            paintCustomBubbleWithBoundTail(
              canvas,
              dst,
              supportsTail: style.supportsTail,
              tailStyle: style.resolvedDefaultTailStyle,
              customTailStyleId: style.defaultCustomTailStyleId,
              tailLength: style.defaultTailLength,
              tailBend: style.defaultTailBend,
              tailWidth: style.defaultTailWidth,
              fillColor: (recipeFillInt != null
                      ? Color(recipeFillInt)
                      : Colors.white)
                  .withValues(alpha: recipeFillOpacity),
              strokeColor: recipeStrokeInt != null
                  ? Color(recipeStrokeInt)
                  : const Color(0xff17181b),
              paintFrame: () {
                final localDst = Rect.fromLTWH(0, 0, dst.width, dst.height);
                if (slice != null) {
                  if (nineSliceUniformScale < 0.999) {
                    canvas.save();
                    canvas.scale(nineSliceUniformScale, nineSliceUniformScale);
                    canvas.drawImageNine(
                      decoded,
                      slice,
                      Rect.fromLTWH(
                        0,
                        0,
                        localDst.width / nineSliceUniformScale,
                        localDst.height / nineSliceUniformScale,
                      ),
                      imgPaint,
                    );
                    canvas.restore();
                  } else {
                    canvas.drawImageNine(decoded, slice, localDst, imgPaint);
                  }
                } else {
                  canvas.drawImageRect(
                    decoded,
                    Rect.fromLTWH(
                      0,
                      0,
                      decoded.width.toDouble(),
                      decoded.height.toDouble(),
                    ),
                    localDst,
                    imgPaint,
                  );
                }
              },
            );
          }

          // L7-02: Always execute inside a frozen CustomTailLibrary scope (even
          // when `frozenTailStyle == null`) so a tail added concurrently during
          // font loading can never appear in the rendered image while absent
          // from `frozenComboMeta`.
          CustomTailLibrary.runWithFrozenStyles(
            styles: frozenTailStyle != null
                ? {frozenTailStyle.id: frozenTailStyle}
                : const <String, CustomTailStyle>{},
            images: frozenTailStyle != null && frozenTailImage != null
                ? {frozenTailStyle.id: frozenTailImage}
                : const <String, ui.Image>{},
            action: paintPreviewBubble,
          );
          final safe = Rect.fromLTRB(
            dst.left + dst.width * style.textInsetLeft,
            dst.top + dst.height * style.textInsetTop,
            dst.right - dst.width * style.textInsetRight,
            dst.bottom - dst.height * style.textInsetBottom,
          );
          if (showGuides) {
            if (slice != null) {
              final sp = Paint()
                ..color = const Color(0xffe94d72).withValues(alpha: 0.85)
                ..strokeWidth = 1.6;
              final lx = dst.left + slice.left * nineSliceUniformScale;
              final rx = dst.right -
                  (decoded.width - slice.right) * nineSliceUniformScale;
              final ty = dst.top + slice.top * nineSliceUniformScale;
              final by = dst.bottom -
                  (decoded.height - slice.bottom) * nineSliceUniformScale;
              canvas
                ..drawLine(Offset(lx, dst.top), Offset(lx, dst.bottom), sp)
                ..drawLine(Offset(rx, dst.top), Offset(rx, dst.bottom), sp)
                ..drawLine(Offset(dst.left, ty), Offset(dst.right, ty), sp)
                ..drawLine(Offset(dst.left, by), Offset(dst.right, by), sp);
            }
            canvas.drawRect(
              safe,
              Paint()..color = const Color(0x222563eb),
            );
            canvas.drawRect(
              safe,
              Paint()
                ..color = const Color(0xff2563eb)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2.0,
            );
          }
          final previewTextColor =
              TextLayoutService.resolveCustomBubbleContrastTextColor(
            requestedColor:
                Color(style.recommendedTextColorValue ?? 0xff141518),
            customStyle: style,
          );
          final tp = TextPainter(
            text: TextSpan(
              text: sampleText,
              style: TextStyle(
                color: previewTextColor,
                fontFamily: defaultBubbleFontFamily,
                fontFamilyFallback: symbolFallbackFontFamilies,
                fontSize: math.max(14.0, math.min(28.0, safe.height * 0.22)),
                fontWeight: FontWeight.w400,
                fontVariations: const [FontVariation('wght', 660)],
                height: 1.3,
              ),
            ),
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: math.max(20, safe.width - 8));
          try {
            tp.paint(
              canvas,
              Offset(safe.center.dx - tp.width / 2, safe.center.dy - tp.height / 2),
            );
          } finally {
            tp.dispose();
          }
          final pic = rec.endRecording();
          ui.Image? outImg;
          Uint8List png;
          try {
            outImg = await pic.toImage(pw, ph);
            final data = await outImg.toByteData(format: ui.ImageByteFormat.png);
            if (data == null) throw StateError('渲染自定义气泡预览图失败');
            png = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
          } finally {
            outImg?.dispose();
            pic.dispose();
          }
          return {
            'styleId': style.id,
            'name': style.name,
            ...frozenComboMeta,
            'width': pw,
            'height': ph,
            'pngBase64': base64Encode(png),
            'summary':
                '已渲染自定义气泡组合「${style.name}」（${frozenComboMeta['comboLabel']}）预览图（$pw×$ph）',
          };
        } finally {
          decoded.dispose();
          frozenTailImage?.dispose();
        }

      case 'import_custom_bubble_pack':
        final rawJson = args['packJson']?.toString() ?? '';
        if (rawJson.trim().isEmpty) throw ArgumentError('气泡分享包内容为空');
        final bundle = decodeCustomBubbleShareBundle(rawJson);
        final tx = await library.importShareBundleAtomicWithDelta(bundle);
        final saved = tx.savedBubbles;
        if (delta != null) {
          delta.bubbleBeforeById.addAll(tx.previousBubblesById);
          for (final s in tx.savedBubbles) {
            delta.bubbleAfterById[s.id] = s;
          }
          delta.tailBeforeById.addAll(tx.previousTailsById);
          for (final t in tx.savedTails) {
            delta.tailAfterById[t.id] = t;
          }
        }
        return {
          'packName': bundle.bundleName,
          'author': bundle.author,
          'importedCount': saved.length,
          'bundledTailCount': bundle.bundledTails.length,
          'styleIds': [for (final s in saved) s.id],
          'names': [for (final s in saved) s.name],
          'summary':
              '已从分享包导入 ${saved.length} 款自定义气泡组合${bundle.bundledTails.isNotEmpty ? '（含 ${bundle.bundledTails.length} 款配套尾巴）' : ''}',
        };

      case 'export_custom_bubble_pack':
        final requestedIds = args['styleIds'] is List
            ? (args['styleIds'] as List).map((e) => e.toString()).toSet()
            : null;
        final selected = requestedIds == null || requestedIds.isEmpty
            ? library.styles
            : [
                for (final id in requestedIds)
                  if (library.styleFor(id) case final s?) s,
              ];
        if (selected.isEmpty) {
          throw StateError('没有可导出的自定义气泡样式');
        }
        final packJson = encodeCustomBubbleShareBundle(
          selected,
          bundleName: args['packName']?.toString(),
          author: args['author']?.toString(),
        );
        return {
          'exportedCount': selected.length,
          'styleIds': [for (final s in selected) s.id],
          'packJson': packJson,
          'summary': '已导出 ${selected.length} 款自定义气泡分享包',
        };

      case 'create_custom_bubble_from_recipe':
        final name = args['name']?.toString().trim() ?? '';
        if (name.isEmpty) throw ArgumentError('气泡名称不能为空');
        final recipeMap = args['recipe'] is Map
            ? Map<String, dynamic>.from(args['recipe'] as Map)
            : args;
        final recipe = BubbleFrameRecipe.fromJson(recipeMap);
        final pngBytes = await renderBubbleFrameRecipeToPng(recipe);
        // F26 & F25: Preserve independent description and apply unified pairwise insets.
        final recipeDesc = args['description']?.toString().trim() ?? '';
        final rawRecipeUsage = args['usageGuide']?.toString().trim() ?? '';
        final usage =
            rawRecipeUsage.isNotEmpty ? rawRecipeUsage : recipeDesc;
        final (safeRecipeLeft, safeRecipeRight) = normalizeBubbleInsetPair(
          ((args['textInsetLeft'] as num?)?.toDouble() ?? 0.14)
              .clamp(0.02, 0.45),
          ((args['textInsetRight'] as num?)?.toDouble() ?? 0.14)
              .clamp(0.02, 0.45),
        );
        final (safeRecipeTop, safeRecipeBottom) = normalizeBubbleInsetPair(
          ((args['textInsetTop'] as num?)?.toDouble() ?? 0.18)
              .clamp(0.02, 0.45),
          ((args['textInsetBottom'] as num?)?.toDouble() ?? 0.18)
              .clamp(0.02, 0.45),
        );
        final comboTail = await _resolveComboTailArgs(
          args,
          defaultSupportsTail: true,
          bubbleNameHint: name,
        );
        final candidateRecipeStyle = CustomBubbleStyle(
          id: args['id']?.toString().trim().isNotEmpty == true
              ? args['id'].toString().trim()
              : newCustomBubbleStyleId(name),
          name: name,
          bytes: pngBytes,
          imageWidth: 0,
          imageHeight: 0,
          createdAt: DateTime.now().toUtc(),
          category: args['category']?.toString().trim().isNotEmpty == true
              ? args['category'].toString().trim()
              : '自定义',
          author: args['author']?.toString().trim() ?? '',
          description: recipeDesc,
          usageGuide: usage,
          allowAiUse: args['allowAiUse'] != false,
          editorRecipe: recipe.toJson(),
          scaleMode: args['scaleMode'] != null
              ? (args['scaleMode'].toString() == 'stretch'
                  ? CustomBubbleScaleMode.stretch
                  : CustomBubbleScaleMode.nineSlice)
              : (recipe.baseShape == BubbleFrameBaseShape.cloud ||
                      recipe.baseShape == BubbleFrameBaseShape.burst ||
                      recipe.baseShape == BubbleFrameBaseShape.wavy ||
                      recipe.baseShape == BubbleFrameBaseShape.oval ||
                      recipe.baseShape == BubbleFrameBaseShape.softGlow
                  ? CustomBubbleScaleMode.stretch
                  : CustomBubbleScaleMode.nineSlice),
          sliceLeft:
              ((args['sliceLeft'] as num?)?.toDouble() ?? 0.24).clamp(0.05, 0.45),
          sliceRight: ((args['sliceRight'] as num?)?.toDouble() ?? 0.24)
              .clamp(0.05, 0.45),
          sliceTop:
              ((args['sliceTop'] as num?)?.toDouble() ?? 0.24).clamp(0.05, 0.45),
          sliceBottom: ((args['sliceBottom'] as num?)?.toDouble() ?? 0.24)
              .clamp(0.05, 0.45),
          textInsetLeft: safeRecipeLeft,
          textInsetRight: safeRecipeRight,
          textInsetTop: safeRecipeTop,
          textInsetBottom: safeRecipeBottom,
          supportsTail: comboTail.supportsTail,
          defaultTailStyle: comboTail.defaultTailStyle,
          defaultCustomTailStyleId: comboTail.defaultCustomTailStyleId,
          defaultTailLength: comboTail.defaultTailLength,
          defaultTailBend: comboTail.defaultTailBend,
          defaultTailWidth: comboTail.defaultTailWidth,
        );
        final tx = await library.upsertWithOptionalTailAtomic(
          style: candidateRecipeStyle,
          inlineTail: comboTail.inlineTail,
        );
        final style = tx.savedBubble;
        if (delta != null) {
          delta.bubbleBeforeById[style.id] = tx.previousBubble;
          delta.bubbleAfterById[style.id] = style;
          if (tx.savedTail != null) {
            delta.tailBeforeById[tx.savedTail!.id] = tx.previousTail;
            delta.tailAfterById[tx.savedTail!.id] = tx.savedTail;
          }
        }
        return {
          'styleId': style.id,
          'name': style.name,
          'usageGuide': style.effectiveUsageGuide,
          'allowAiUse': style.allowAiUse,
          ..._comboTailMeta(style),
          'summary':
              '已创建自定义气泡组合「${style.name}」（${_comboTailMeta(style)['comboLabel']}，ID: ${style.id}）',
        };

      case 'get_ai_bubble_policy':
        final settings = await loadAppSettings();
        final policy = settings.aiBubblePolicy;
        final installed = library.styles;
        final allowedBuiltins = policy.resolvedAllowedBuiltins();
        final allowedCustom = policy.resolvedAllowedCustomStyles(installed);
        return {
          'enforceStrict': policy.enforceStrict,
          'allowedBuiltinBubbles': [
            for (final shape in builtInAiBubbleShapes)
              if (allowedBuiltins.contains(shape))
                {
                  'shape': shape.name,
                  'label': bcsShapeName(shape),
                  'usageGuide': policy.usageGuideForBuiltin(shape),
                },
          ],
          'allowedCustomBubbles': [
            for (final s in allowedCustom)
              {
                'id': s.id,
                'name': s.name,
                'category': s.category,
                'usageGuide': s.effectiveUsageGuide,
                ..._comboTailMeta(s),
              },
          ],
          'promptRuleMarkdown': policy.buildPromptSection(installed),
          'summary':
              '当前允许 AI 使用 ${allowedBuiltins.length} 款内置气泡与 ${allowedCustom.length} 款自定义气泡${policy.enforceStrict ? '（严格拦截已开启）' : ''}',
        };

      case 'set_ai_bubble_policy':
        late AiBubblePolicy policy;
        await updateAppSettings((settings) {
          delta?.beforePolicy = settings.aiBubblePolicy;
          var nextPolicy = settings.aiBubblePolicy;
          if (args.containsKey('allowedBuiltinShapes')) {
            final raw = args['allowedBuiltinShapes'];
            if (raw == null) {
              nextPolicy =
                  nextPolicy.copyWith(clearAllowedBuiltinShapeNames: true);
            } else if (raw is List) {
              final resolved = <String>[];
              final invalid = <String>[];
              for (final item in raw) {
                final token = item.toString().trim();
                BubbleShape? matched;
                for (final s in builtInAiBubbleShapes) {
                  if (s.name.toLowerCase() == token.toLowerCase() ||
                      bcsShapeName(s) == token) {
                    matched = s;
                    break;
                  }
                }
                if (matched != null) {
                  if (!resolved.contains(matched.name)) {
                    resolved.add(matched.name);
                  }
                } else {
                  invalid.add(token);
                }
              }
              if (invalid.isNotEmpty) {
                throw ArgumentError(
                  '包含未知的内置气泡类型：${invalid.join('、')}（有效值：${builtInAiBubbleShapes.map((s) => '${s.name}/${bcsShapeName(s)}').join('、')}）',
                );
              }
              nextPolicy = nextPolicy.copyWith(
                allowedBuiltinShapeNames: List<String>.unmodifiable(resolved),
              );
            }
          }
          if (args.containsKey('allowedCustomBubbleIds')) {
            final raw = args['allowedCustomBubbleIds'];
            if (raw == null) {
              nextPolicy =
                  nextPolicy.copyWith(clearAllowedCustomBubbleIds: true);
            } else if (raw is List) {
              nextPolicy = nextPolicy.copyWith(
                allowedCustomBubbleIds:
                    raw.map((e) => e.toString()).toList(growable: false),
              );
            }
          }
          if (args.containsKey('enforceStrict')) {
            nextPolicy =
                nextPolicy.copyWith(enforceStrict: args['enforceStrict'] == true);
          }
          if (args['builtInUsageOverrides'] is Map) {
            final merged =
                Map<String, String>.of(nextPolicy.builtInUsageOverrides);
            for (final entry
                in (args['builtInUsageOverrides'] as Map).entries) {
              final v = entry.value?.toString().trim() ?? '';
              if (v.isEmpty) {
                merged.remove(entry.key.toString());
              } else {
                merged[entry.key.toString()] = v;
              }
            }
            nextPolicy = nextPolicy.copyWith(
              builtInUsageOverrides: Map.unmodifiable(merged),
            );
          }
          policy = nextPolicy;
          delta?.afterPolicy = nextPolicy;
          return settings.copyWith(aiBubblePolicy: nextPolicy);
        });
        notifyPolicyChanged(policy);
        final installed = library.styles;
        final allowedB = policy.resolvedAllowedBuiltins().length;
        final allowedC = policy.resolvedAllowedCustomStyles(installed).length;
        return {
          'enforceStrict': policy.enforceStrict,
          'allowedBuiltinCount': allowedB,
          'allowedCustomCount': allowedC,
          'summary':
              '已更新 AI 气泡白名单（允许 $allowedB 款内置 + $allowedC 款自定义${policy.enforceStrict ? '，严格拦截已开启' : ''}）',
        };

      case 'delete_custom_bubble':
        final styleId = args['styleId']?.toString().trim() ?? '';
        if (styleId.isEmpty) throw ArgumentError('缺少 styleId');
        final removed = await library.removeWithDelta(styleId);
        if (removed == null) throw StateError('未找到自定义气泡：$styleId');
        if (delta != null) {
          delta.bubbleBeforeById[styleId] = removed;
          delta.bubbleAfterById[styleId] = null;
        }
        return {
          'deletedId': styleId,
          'name': removed.name,
          'summary': '已删除自定义气泡「${removed.name}」',
        };

      default:
        throw UnsupportedError('未知自定义气泡指令：$tool');
    }
  }

  Future<Map<String, dynamic>> _executeCustomTailTool(
    String tool,
    Map<String, dynamic> args, {
    _LibraryToolDelta? delta,
  }) async {
    final library = CustomTailLibrary.instance;
    await library.ensureLoaded();

    switch (tool) {
      case 'list_custom_tails':
        final list = library.styles;
        return {
          'count': list.length,
          'presets': [
            for (final p in customTailStarterPresets)
              {'key': p.key, 'name': p.name, 'usageGuide': p.usageGuide},
          ],
          'styles': [for (final s in list) s.toSummaryJson()],
          'summary': '已列出 ${list.length} 款自定义尾巴样式',
        };

      case 'create_custom_tail':
        final name = args['name']?.toString().trim() ?? '';
        if (name.isEmpty) throw ArgumentError('自定义尾巴名称不能为空');
        final existingId = args['id']?.toString().trim();
        final recipeMap = args['recipe'] is Map
            ? Map<String, dynamic>.from(args['recipe'] as Map)
            : args;
        final recipe = CustomTailRecipe.fromJson(recipeMap);
        // R3-H08: Check existence & image-kind protection INSIDE the tail lock!
        final tx = await library.createOrUpdateVectorInLock(
          id: existingId,
          build: (existing) {
            if (existing != null && existing.kind == CustomTailKind.image) {
              throw StateError(
                  '自定义尾巴「${existing.name}」为图片尾巴，请使用 update_custom_tail 或 import_custom_tail_image 更新，避免误覆盖图片像素');
            }
            return CustomTailStyle(
              id: existing?.id ??
                  (existingId != null && existingId.isNotEmpty
                      ? existingId
                      : newCustomTailStyleId(name)),
              name: name,
              kind: CustomTailKind.vector,
              category: args['category']?.toString().trim().isNotEmpty == true
                  ? args['category'].toString().trim()
                  : (existing?.category ?? '自定义'),
              author:
                  args['author']?.toString().trim() ?? existing?.author ?? '',
              usageGuide: (args['usageGuide'] ?? args['description'])
                      ?.toString()
                      .trim() ??
                  existing?.usageGuide ??
                  '',
              recipe: recipe,
              createdAt: existing?.createdAt ?? DateTime.now().toUtc(),
            );
          },
        );
        final style = tx.saved;
        if (delta != null) {
          delta.tailBeforeById[style.id] = tx.previous;
          delta.tailAfterById[style.id] = tx.saved;
        }
        return {
          'tailStyleId': style.id,
          'name': style.name,
          'kind': style.kind.name,
          'mode': style.recipe.mode.name,
          'usageGuide': style.usageGuide,
          'recipe': style.recipe.toJson(),
          'summary':
              '已${tx.previous == null ? '创建' : '更新'}自定义尾巴「${style.name}」（ID: ${style.id}）',
        };

      case 'import_custom_tail_image':
        final file = args['file'];
        if (file is! Map) throw ArgumentError('缺少尾巴图片文件载荷');
        var bytes = base64Decode(file['base64']?.toString() ?? '');
        final name = args['name']?.toString().trim() ?? '';
        if (name.isEmpty) throw ArgumentError('自定义尾巴名称不能为空');
        final removeBg = args['removeBackground'] == true;
        final trimTrans = args['trimTransparent'] == true;
        final hasExplicitAnchors = args['rootAnchorX'] != null ||
            args['rootAnchorY'] != null ||
            args['tipAnchorX'] != null ||
            args['tipAnchorY'] != null;
        final autoDetectAnchors =
            args['autoDetectAnchors'] == true ||
            (args['autoDetectAnchors'] != false && !hasExplicitAnchors);
        final rawImg = await decodeOriginalImage(bytes);
        var imgW = rawImg.width;
        var imgH = rawImg.height;
        var bgRemoved = false;
        var trimmed = false;
        var rootX = 0.5;
        var rootY = 0.12;
        var tipX = 0.5;
        var tipY = 0.90;
        ui.Image? processedImg;
        try {
          if (removeBg || trimTrans) {
            final processed = await processImportedBubbleImage(
              rawImg,
              removeBackground: removeBg,
              bgTolerance: (args['bgTolerance'] as num?)?.toInt() ?? 32,
              trimTransparent: trimTrans,
              trimPadding: 4,
            );
            bytes = processed.pngBytes;
            imgW = processed.width;
            imgH = processed.height;
            bgRemoved = processed.backgroundRemoved;
            trimmed = processed.trimmed;
            if (autoDetectAnchors) {
              processedImg = await decodeOriginalImage(bytes);
            }
          }
          if (autoDetectAnchors) {
            final guess = await detectTailImageAnchors(processedImg ?? rawImg);
            rootX = guess.rootX;
            rootY = guess.rootY;
            tipX = guess.tipX;
            tipY = guess.tipY;
          }
        } finally {
          processedImg?.dispose();
          rawImg.dispose();
        }
        rootX =
            ((args['rootAnchorX'] as num?)?.toDouble() ?? rootX).clamp(0.0, 1.0);
        rootY =
            ((args['rootAnchorY'] as num?)?.toDouble() ?? rootY).clamp(0.0, 1.0);
        tipX =
            ((args['tipAnchorX'] as num?)?.toDouble() ?? tipX).clamp(0.0, 1.0);
        tipY =
            ((args['tipAnchorY'] as num?)?.toDouble() ?? tipY).clamp(0.0, 1.0);
        final style = CustomTailStyle(
          id: args['id']?.toString().trim().isNotEmpty == true
              ? args['id'].toString().trim()
              : newCustomTailStyleId(name),
          name: name,
          kind: CustomTailKind.image,
          category: args['category']?.toString().trim().isNotEmpty == true
              ? args['category'].toString().trim()
              : '自定义',
          author: args['author']?.toString().trim() ?? '',
          usageGuide:
              (args['usageGuide'] ?? args['description'])?.toString().trim() ??
                  '',
          imageBytes: bytes,
          imageWidth: imgW,
          imageHeight: imgH,
          rootAnchorX: rootX,
          rootAnchorY: rootY,
          tipAnchorX: tipX,
          tipAnchorY: tipY,
          createdAt: DateTime.now().toUtc(),
        );
        final tx = await library.upsertWithDelta(style);
        if (delta != null) {
          delta.tailBeforeById[style.id] = tx.previous;
          delta.tailAfterById[style.id] = tx.saved;
        }
        return {
          'tailStyleId': style.id,
          'name': style.name,
          'imageWidth': imgW,
          'imageHeight': imgH,
          'backgroundRemoved': bgRemoved,
          'trimmed': trimmed,
          'rootAnchorX': double.parse(rootX.toStringAsFixed(4)),
          'rootAnchorY': double.parse(rootY.toStringAsFixed(4)),
          'tipAnchorX': double.parse(tipX.toStringAsFixed(4)),
          'tipAnchorY': double.parse(tipY.toStringAsFixed(4)),
          'summary': '已导入自定义图片尾巴「${style.name}」（ID: ${style.id}）',
        };

      case 'update_custom_tail':
        final tailStyleId =
            (args['tailStyleId'] ?? args['id'])?.toString().trim() ?? '';
        if (tailStyleId.isEmpty) throw ArgumentError('缺少 tailStyleId');
        var bgRemoved = false;
        var trimmed = false;
        // H02: Read LIVE `existing`, merge fields, and persist INSIDE tail lock.
        final tx = await library.updateByIdWithDelta(
          tailStyleId,
          (existing) async {
            var nextBytes = existing.imageBytes;
            var nextW = existing.imageWidth;
            var nextH = existing.imageHeight;
            var nextRootX = existing.rootAnchorX;
            var nextRootY = existing.rootAnchorY;
            var nextTipX = existing.tipAnchorX;
            var nextTipY = existing.tipAnchorY;

            if (existing.isImage && nextBytes != null) {
              final wantCutout = args['removeBackground'] == true ||
                  args['trimTransparent'] == true;
              final wantAutoAnchors = args['autoDetectAnchors'] == true;
              if (wantCutout || wantAutoAnchors) {
                final srcImg = await decodeOriginalImage(nextBytes);
                ui.Image? processedImg;
                try {
                  if (wantCutout) {
                    final processed = await processImportedBubbleImage(
                      srcImg,
                      removeBackground: args['removeBackground'] == true,
                      bgTolerance: (args['bgTolerance'] as num?)?.toInt() ?? 32,
                      trimTransparent: args['trimTransparent'] == true,
                      trimPadding: 4,
                    );
                    nextBytes = processed.pngBytes;
                    nextW = processed.width;
                    nextH = processed.height;
                    bgRemoved = processed.backgroundRemoved;
                    trimmed = processed.trimmed;
                    if (wantAutoAnchors) {
                      processedImg = await decodeOriginalImage(nextBytes);
                    }
                  }
                  if (wantAutoAnchors) {
                    final guess =
                        await detectTailImageAnchors(processedImg ?? srcImg);
                    nextRootX = guess.rootX;
                    nextRootY = guess.rootY;
                    nextTipX = guess.tipX;
                    nextTipY = guess.tipY;
                  }
                } finally {
                  processedImg?.dispose();
                  srcImg.dispose();
                }
              }
              if (args['rootAnchorX'] is num) {
                nextRootX =
                    (args['rootAnchorX'] as num).toDouble().clamp(0.0, 1.0);
              }
              if (args['rootAnchorY'] is num) {
                nextRootY =
                    (args['rootAnchorY'] as num).toDouble().clamp(0.0, 1.0);
              }
              if (args['tipAnchorX'] is num) {
                nextTipX =
                    (args['tipAnchorX'] as num).toDouble().clamp(0.0, 1.0);
              }
              if (args['tipAnchorY'] is num) {
                nextTipY =
                    (args['tipAnchorY'] as num).toDouble().clamp(0.0, 1.0);
              }
            }

            var nextRecipe = existing.recipe;
            if (!existing.isImage) {
              final rawPatch = args['recipe'] is Map
                  ? Map<String, dynamic>.from(args['recipe'] as Map)
                  : <String, dynamic>{
                      for (final key in const [
                        'preset',
                        'mode',
                        'leftPoints',
                        'rightPoints',
                        'smoothCurve',
                        'beadShape',
                        'beadCount',
                        'beadScale',
                        'tipOrnament',
                        'followBubbleColors',
                        'fillColor',
                        'fillColorValue',
                        'strokeColor',
                        'strokeColorValue',
                        'strokeStyle',
                        'freehandStrokes',
                      ])
                        if (args[key] != null) key: args[key],
                    };
              final patch = <String, dynamic>{
                for (final e in rawPatch.entries)
                  if (e.value != null) e.key: e.value,
              };
              if (patch.isNotEmpty) {
                final presetVal = patch['preset'];
                final hasPreset =
                    presetVal is String && presetVal.trim().isNotEmpty;
                final merged = hasPreset
                    ? patch
                    : <String, dynamic>{...existing.recipe.toJson(), ...patch};
                nextRecipe = CustomTailRecipe.fromJson(merged);
              }
            }

            return existing.copyWith(
              name: args['name']?.toString().trim().isNotEmpty == true
                  ? args['name'].toString().trim()
                  : existing.name,
              category: args['category']?.toString().trim().isNotEmpty == true
                  ? args['category'].toString().trim()
                  : existing.category,
              author: args['author']?.toString().trim() ?? existing.author,
              usageGuide: (args['usageGuide'] ?? args['description'])
                      ?.toString()
                      .trim() ??
                  existing.usageGuide,
              recipe: nextRecipe,
              imageBytes: nextBytes,
              imageWidth: nextW,
              imageHeight: nextH,
              rootAnchorX: nextRootX,
              rootAnchorY: nextRootY,
              tipAnchorX: nextTipX,
              tipAnchorY: nextTipY,
            );
          },
        );
        final updated = tx.saved;
        if (delta != null) {
          delta.tailBeforeById[updated.id] = tx.previous;
          delta.tailAfterById[updated.id] = tx.saved;
        }
        return {
          'tailStyleId': updated.id,
          'name': updated.name,
          'kind': updated.kind.name,
          'usageGuide': updated.usageGuide,
          if (updated.isImage) ...{
            'imageWidth': updated.imageWidth,
            'imageHeight': updated.imageHeight,
            'backgroundRemoved': bgRemoved,
            'trimmed': trimmed,
            'rootAnchorX': double.parse(updated.rootAnchorX.toStringAsFixed(4)),
            'rootAnchorY': double.parse(updated.rootAnchorY.toStringAsFixed(4)),
            'tipAnchorX': double.parse(updated.tipAnchorX.toStringAsFixed(4)),
            'tipAnchorY': double.parse(updated.tipAnchorY.toStringAsFixed(4)),
          },
          'summary': '已更新自定义尾巴「${updated.name}」',
        };

      case 'preview_custom_tail':
        final tailStyleId =
            (args['tailStyleId'] ?? args['id'])?.toString().trim() ?? '';
        if (tailStyleId.isEmpty) throw ArgumentError('缺少 tailStyleId');
        final style = library.styleFor(tailStyleId);
        if (style == null) throw StateError('未找到自定义尾巴：$tailStyleId');
        // M-17 & L7-03: Decode an owned `ui.Image` directly from `style.imageBytes`
        // so concurrent same-ID library replacement during cold decode can never
        // pair old metadata with newer-generation texture bytes.
        ui.Image? clonedTailImg;
        if (style.isImage && style.imageBytes != null) {
          clonedTailImg = await decodeOriginalImage(style.imageBytes!);
        }
        try {
          final pw = ((args['width'] as num?)?.toInt() ?? 520).clamp(240, 1000);
          final ph = ((args['height'] as num?)?.toInt() ?? 420).clamp(200, 1000);
          final showAnchors = args['showAnchors'] != false;
          final tailLength = ((args['tailLength'] as num?)?.toDouble() ?? 1.25)
              .clamp(
                TextStyleLimits.minTailLength,
                TextStyleLimits.maxTailLength,
              );
          final tailBend = ((args['tailBend'] as num?)?.toDouble() ?? 0.0).clamp(
            TextStyleLimits.minTailBend,
            TextStyleLimits.maxTailBend,
          );
          final tailWidth = ((args['tailWidth'] as num?)?.toDouble() ?? 1.0)
              .clamp(
                TextStyleLimits.minTailWidth,
                TextStyleLimits.maxTailWidth,
              );
          final rawDir = args['tailDirection']?.toString().trim().toLowerCase();
          final tailDir = TailDirection.values.firstWhere(
            (d) => d.name.toLowerCase() == rawDir,
            orElse: () => TailDirection.downRight,
          );

          final recorder = ui.PictureRecorder();
          final canvas = Canvas(
            recorder,
            Rect.fromLTWH(0, 0, pw.toDouble(), ph.toDouble()),
          );
          // Soft checkerboard background so transparent edges are crystal clear.
          const cell = 16.0;
          final light = Paint()..color = const Color(0xfff1f5f9);
          final dark = Paint()..color = const Color(0xffe2e8f0);
          canvas.drawRect(
            Rect.fromLTWH(0, 0, pw.toDouble(), ph.toDouble()),
            light,
          );
          for (var y = 0.0; y < ph; y += cell) {
            for (var x = 0.0; x < pw; x += cell) {
              if (((x ~/ cell) + (y ~/ cell)).isOdd) {
                canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), dark);
              }
            }
          }
          final bw = pw * 0.58;
          final bh = ph * 0.34;
          final pointsUp = tailDir == TailDirection.upLeft ||
              tailDir == TailDirection.upRight;
          final rect = Rect.fromLTWH(
            (pw - bw) * 0.5,
            pointsUp ? ph * 0.52 : ph * 0.14,
            bw,
            bh,
          );
          final previewBubble = BubblePlacement(
            caption: CaptionLine(
              speaker: '',
              text: style.name,
              bubbleId: 'tail-preview',
            ),
            x: rect.left,
            y: rect.top,
            width: rect.width,
            height: rect.height,
            shape: BubbleShape.ellipse,
            tailDirection: tailDir,
            tailStyle: TailStyle.custom,
            customTailStyleId: style.id,
            tailLength: tailLength,
            tailBend: tailBend,
            tailWidth: tailWidth,
            strokeWidth: 4.0,
          );
          CustomTailLibrary.runWithFrozenStyles(
            styles: {style.id: style},
            images: {
              if (clonedTailImg != null) style.id: clonedTailImg,
            },
            action: () {
              paintBubblePreviewOnCanvas(
                canvas,
                rect,
                previewBubble,
                strokeColorOverride: const Color(0xff17181b),
                fillColorOverride: Colors.white,
              );
            },
          );
          if (showAnchors) {
            final ctrl = bubbleTailControlGeometry(
              rect,
              previewBubble,
              resolvedTail: TailStyle.custom,
            );
            canvas.drawCircle(
              ctrl.baseEdgePoint,
              6.0,
              Paint()..color = const Color(0xff16a34a),
            );
            canvas.drawCircle(
              ctrl.baseEdgePoint,
              6.0,
              Paint()
                ..color = Colors.white
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2.0,
            );
            const s = 7.5;
            final diamond = Path()
              ..moveTo(ctrl.tip.dx, ctrl.tip.dy - s)
              ..lineTo(ctrl.tip.dx + s, ctrl.tip.dy)
              ..lineTo(ctrl.tip.dx, ctrl.tip.dy + s)
              ..lineTo(ctrl.tip.dx - s, ctrl.tip.dy)
              ..close();
            canvas.drawPath(diamond, Paint()..color = const Color(0xff0284c7));
            canvas.drawPath(
              diamond,
              Paint()
                ..color = Colors.white
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2.0,
            );
          }
          final picture = recorder.endRecording();
          ui.Image? img;
          try {
            img = await picture.toImage(pw, ph);
            final png = await img.toByteData(format: ui.ImageByteFormat.png);
            if (png == null) throw StateError('无法编码自定义尾巴预览 PNG');
            return {
              'tailStyleId': style.id,
              'name': style.name,
              'kind': style.kind.name,
              'width': pw,
              'height': ph,
              if (style.isImage) ...{
                'rootAnchorX': double.parse(style.rootAnchorX.toStringAsFixed(4)),
                'rootAnchorY': double.parse(style.rootAnchorY.toStringAsFixed(4)),
                'tipAnchorX': double.parse(style.tipAnchorX.toStringAsFixed(4)),
                'tipAnchorY': double.parse(style.tipAnchorY.toStringAsFixed(4)),
              },
              'pngBase64': base64Encode(png.buffer.asUint8List()),
              'summary': '已生成自定义尾巴「${style.name}」实装效果图（$pw×$ph）',
            };
          } finally {
            img?.dispose();
            picture.dispose();
          }
        } finally {
          clonedTailImg?.dispose();
        }

      case 'import_custom_tail_pack':
        final rawJson = args['packJson']?.toString() ?? '';
        if (rawJson.trim().isEmpty) throw ArgumentError('尾巴分享包内容为空');
        final bundle = decodeCustomTailShareBundle(rawJson);
        final tx = await library.upsertAllWithDelta(bundle.styles);
        final saved = tx.saved;
        if (delta != null) {
          delta.tailBeforeById.addAll(tx.previousById);
          for (final t in saved) {
            delta.tailAfterById[t.id] = t;
          }
        }
        return {
          'packName': bundle.packName,
          'importedCount': saved.length,
          'tailStyleIds': [for (final s in saved) s.id],
          'names': [for (final s in saved) s.name],
          'summary': '已导入 ${saved.length} 款自定义尾巴',
        };

      case 'export_custom_tail_pack':
        final requestedIds = args['tailStyleIds'] is List
            ? (args['tailStyleIds'] as List).map((e) => e.toString()).toSet()
            : null;
        final selected = requestedIds == null || requestedIds.isEmpty
            ? library.styles
            : [
                for (final id in requestedIds)
                  if (library.styleFor(id) case final s?) s,
              ];
        if (selected.isEmpty) throw StateError('没有可导出的自定义尾巴');
        final packJson = encodeCustomTailShareBundle(
          selected,
          bundleName: args['packName']?.toString(),
          author: args['author']?.toString() ?? '',
        );
        return {
          'exportedCount': selected.length,
          'tailStyleIds': [for (final s in selected) s.id],
          'packJson': packJson,
          'summary': '已导出 ${selected.length} 款自定义尾巴分享包',
        };

      case 'delete_custom_tail':
        final id = args['tailStyleId']?.toString().trim() ?? '';
        if (id.isEmpty) throw ArgumentError('缺少 tailStyleId');
        final removed = await library.removeWithDelta(id);
        if (removed == null) throw StateError('未找到自定义尾巴：$id');
        if (delta != null) {
          delta.tailBeforeById[id] = removed;
          delta.tailAfterById[id] = null;
        }
        return {
          'deletedId': id,
          'name': removed.name,
          'summary': '已删除自定义尾巴「${removed.name}」',
        };

      default:
        throw UnsupportedError('未知自定义尾巴指令：$tool');
    }
  }
}
