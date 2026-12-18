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
  final Future<void> Function()? ensureReady;
  final ({ProjectDocument before, ProjectDocument after})? Function()?
      consumeLastCommitPair;
  final void Function()? syncLastCommandAfterAiStates;
}

class AgentTimelineConflictException implements Exception {
  const AgentTimelineConflictException(
    this.message, {
    this.conflicts = const [],
    this.activityId,
    this.isRevert = true,
  });

  final String message;
  final List<String> conflicts;
  final String? activityId;
  final bool isRevert;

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
        beforePolicy: beforePolicy,
        afterPolicy: afterPolicy,
        reverted: reverted ?? this.reverted,
      );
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
  McpCommandHandler? _hubHandler;
  McpCommandHandler? _workspaceHandler;
  AgentWorkspaceHistoryDelegate? _workspaceHistory;
  Future<void> Function()? _closeActiveWorkspaceSilently;
  Future<void> Function()? _flushActiveWorkspaceBeforeSwitch;
  String? _readyWorkspaceProjectId;
  final List<({String projectId, Completer<void> completer})>
      _workspaceReadyWaiters = [];
  Future<void> _commandQueue = Future<void>.value();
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
    Future<void> Function()? flushBeforeSwitch,
  }) {
    _closeActiveWorkspaceSilently = closeSilently;
    _flushActiveWorkspaceBeforeSwitch = flushBeforeSwitch;
  }

  void unregisterWorkspaceLifecycle(
    Future<void> Function() closeSilently, {
    Future<void> Function()? flushBeforeSwitch,
  }) {
    if (identical(_closeActiveWorkspaceSilently, closeSilently)) {
      _closeActiveWorkspaceSilently = null;
    }
    if (flushBeforeSwitch != null &&
        identical(_flushActiveWorkspaceBeforeSwitch, flushBeforeSwitch)) {
      _flushActiveWorkspaceBeforeSwitch = null;
    }
  }

  Future<void> flushActiveWorkspaceBeforeSwitch() async {
    final flusher = _flushActiveWorkspaceBeforeSwitch;
    if (flusher != null) {
      await flusher();
    }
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

  Future<void> closeActiveWorkspaceWithoutSaving() async {
    final closer = _closeActiveWorkspaceSilently;
    if (closer != null) {
      await closer();
    }
  }

  void registerHubHandler(McpCommandHandler handler) {
    _hubHandler = handler;
  }

  void unregisterHubHandler(McpCommandHandler handler) {
    if (identical(_hubHandler, handler)) _hubHandler = null;
  }

  void registerWorkspaceHandler(McpCommandHandler handler) {
    _workspaceHandler = handler;
  }

  void unregisterWorkspaceHandler(McpCommandHandler handler) {
    if (identical(_workspaceHandler, handler)) {
      _workspaceHandler = null;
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

  void _storeCheckpoint(AgentMutationCheckpoint checkpoint) {
    // Prune abandoned reverted redo branch for the same (scope, projectId)
    // so subsequent performAiRedo() never revives an obsolete branch.
    final obsoleteIds = <String>[];
    for (final id in _checkpointOrder) {
      final existing = _checkpoints[id];
      if (existing != null &&
          existing.reverted &&
          existing.scope == checkpoint.scope &&
          existing.projectId == checkpoint.projectId) {
        obsoleteIds.add(id);
      }
    }
    for (final id in obsoleteIds) {
      _checkpoints.remove(id);
      _checkpointOrder.remove(id);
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

  static bool _sameBubbleStyle(CustomBubbleStyle a, CustomBubbleStyle b) =>
      identical(a, b) ||
      (a.id == b.id && jsonEncode(a.toJson()) == jsonEncode(b.toJson()));

  static bool _sameTailStyle(CustomTailStyle a, CustomTailStyle b) =>
      identical(a, b) ||
      (a.id == b.id && jsonEncode(a.toJson()) == jsonEncode(b.toJson()));

  static bool _samePolicy(AiBubblePolicy a, AiBubblePolicy b) =>
      identical(a, b) || jsonEncode(a.toJson()) == jsonEncode(b.toJson());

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

  /// Reverts the state to right BEFORE the recorded MCP activity [activityId]
  /// ran ("撤回到此步前"). Preserves subsequent unrelated manual edits via
  /// step-by-step three-way reverse merge across workspace, custom bubble/tail
  /// libraries, and AI policy; throws [AgentTimelineConflictException] on
  /// overlapping manual edits unless [forceOverwrite] is true.
  Future<String> revertActivity(
    String activityId, {
    bool forceOverwrite = false,
  }) async {
    final cp = _checkpoints[activityId];
    if (cp == null) {
      throw StateError('该记录缺少本次会话的快照，无法单独撤回');
    }
    var preservedManualEdits = false;
    final targetIdx = _checkpointOrder.indexOf(activityId);
    final touchedTails = cp.scope == AgentCheckpointScope.customBubbles &&
        cp.beforeTails != null;
    List<AgentMutationCheckpoint> collectReverseChain(
      bool Function(AgentMutationCheckpoint item) matches,
    ) {
      final chain = <AgentMutationCheckpoint>[];
      if (targetIdx >= 0) {
        for (var i = _checkpointOrder.length - 1; i >= targetIdx; i--) {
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

    switch (cp.scope) {
      case AgentCheckpointScope.workspace:
        final ws = _workspaceHistory;
        if (ws == null) {
          throw StateError('请先打开对应工程后再撤回此工作区操作');
        }
        if (cp.projectId != null && ws.projectId() != cp.projectId) {
          throw StateError('当前已切换到其他工程，请先切回原工程后再撤回');
        }
        final before = cp.beforeWorkspace;
        if (before == null) {
          throw StateError('该操作缺少执行前快照');
        }
        if (forceOverwrite) {
          ws.restoreSnapshot(before, label: '撤回 AI：${cp.displayLabel}');
        } else {
          final current = ws.captureSnapshot();
          if (current == null) {
            ws.restoreSnapshot(before, label: '撤回 AI：${cp.displayLabel}');
          } else {
            final chain = collectReverseChain(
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
              );
            }
            preservedManualEdits = !working.sameSemanticContent(before);
            ws.restoreSnapshot(working, label: '撤回 AI：${cp.displayLabel}');
          }
        }
      case AgentCheckpointScope.customBubbles:
        await CustomBubbleLibrary.instance.ensureLoaded();
        await CustomTailLibrary.instance.ensureLoaded();
        if (forceOverwrite) {
          if (cp.beforeBubbles != null) {
            await CustomBubbleLibrary.instance.replaceAll(cp.beforeBubbles!);
          }
          if (cp.beforeTails != null) {
            await CustomTailLibrary.instance.replaceAll(cp.beforeTails!);
          }
        } else {
          final chain = collectReverseChain(
            (item) =>
                item.scope == AgentCheckpointScope.customBubbles ||
                (touchedTails && item.scope == AgentCheckpointScope.customTails),
          );
          var workingBubbles =
              List<CustomBubbleStyle>.of(CustomBubbleLibrary.instance.styles);
          var workingTails =
              List<CustomTailStyle>.of(CustomTailLibrary.instance.styles);
          var bubblesTouched = false;
          var tailsTouched = false;
          final conflicts = <String>[];
          for (final step in chain) {
            if (step.beforeBubbles != null && step.afterBubbles != null) {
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
            if (step.beforeTails != null && step.afterTails != null) {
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
            );
          }
          if (bubblesTouched) {
            if (cp.beforeBubbles != null &&
                workingBubbles.length != cp.beforeBubbles!.length) {
              preservedManualEdits = true;
            }
            await CustomBubbleLibrary.instance.replaceAll(workingBubbles);
          }
          if (tailsTouched) {
            await CustomTailLibrary.instance.replaceAll(workingTails);
          }
        }
      case AgentCheckpointScope.customTails:
        await CustomTailLibrary.instance.ensureLoaded();
        if (forceOverwrite) {
          if (cp.beforeTails != null) {
            await CustomTailLibrary.instance.replaceAll(cp.beforeTails!);
          }
        } else {
          final chain = collectReverseChain(
            (item) => item.scope == AgentCheckpointScope.customTails,
          );
          var workingTails =
              List<CustomTailStyle>.of(CustomTailLibrary.instance.styles);
          final conflicts = <String>[];
          for (final step in chain) {
            if (step.beforeTails == null || step.afterTails == null) continue;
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
          if (conflicts.isNotEmpty) {
            throw AgentTimelineConflictException(
              '检测到尾巴库在 AI 修改之后存在重叠的人工改动：\n• ${conflicts.take(4).join('\n• ')}',
              conflicts: conflicts,
              activityId: activityId,
              isRevert: true,
            );
          }
          if (cp.beforeTails != null &&
              workingTails.length != cp.beforeTails!.length) {
            preservedManualEdits = true;
          }
          await CustomTailLibrary.instance.replaceAll(workingTails);
        }
      case AgentCheckpointScope.aiPolicy:
        if (cp.beforePolicy != null) {
          final currentSettings = await loadAppSettings();
          AiBubblePolicy nextPolicy = cp.beforePolicy!;
          if (!forceOverwrite && cp.afterPolicy != null) {
            final chain = collectReverseChain(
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
              );
            }
            preservedManualEdits = !_samePolicy(workingPolicy, cp.beforePolicy!);
            nextPolicy = workingPolicy;
          }
          await saveAppSettings(
            currentSettings.copyWith(aiBubblePolicy: nextPolicy),
          );
          notifyPolicyChanged(nextPolicy);
        }
    }
    if (targetIdx >= 0) {
      for (var i = targetIdx; i < _checkpointOrder.length; i++) {
        final id = _checkpointOrder[i];
        final item = _checkpoints[id];
        if (item == null) continue;
        final sameScope =
            item.scope == cp.scope && item.projectId == cp.projectId;
        final linkedTail =
            touchedTails && item.scope == AgentCheckpointScope.customTails;
        if (sameScope || linkedTail) {
          _checkpoints[id] = item.copyWith(reverted: true);
        }
      }
    } else {
      _checkpoints[activityId] = cp.copyWith(reverted: true);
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
  }) async {
    final cp = _checkpoints[activityId];
    if (cp == null) {
      throw StateError('该记录缺少本次会话的快照，无法回调');
    }
    var preservedManualEdits = false;
    final targetIdx = _checkpointOrder.indexOf(activityId);
    final touchedTails = cp.scope == AgentCheckpointScope.customBubbles &&
        cp.afterTails != null;

    ({
      List<AgentMutationCheckpoint> reverseAfter,
      List<AgentMutationCheckpoint> forwardThrough,
    }) collectRestoreChains(
      bool Function(AgentMutationCheckpoint item) matches,
    ) {
      final reverseAfter = <AgentMutationCheckpoint>[];
      final forwardThrough = <AgentMutationCheckpoint>[];
      if (targetIdx >= 0) {
        // Active steps AFTER targetIdx must be undone first so state matches
        // right AFTER targetIdx (fixing D12).
        for (var i = _checkpointOrder.length - 1; i > targetIdx; i--) {
          final item = _checkpoints[_checkpointOrder[i]];
          if (item != null && matches(item) && !item.reverted) {
            reverseAfter.add(item);
          }
        }
        // Reverted steps up through targetIdx are re-applied chronologically.
        for (var i = 0; i <= targetIdx; i++) {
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

    switch (cp.scope) {
      case AgentCheckpointScope.workspace:
        final ws = _workspaceHistory;
        if (ws == null) {
          throw StateError('请先打开对应工程后再回调此工作区操作');
        }
        if (cp.projectId != null && ws.projectId() != cp.projectId) {
          throw StateError('当前已切换到其他工程，请先切回原工程后再回调');
        }
        final after = cp.afterWorkspace;
        if (after == null) {
          throw StateError('该操作缺少执行后快照');
        }
        if (forceOverwrite) {
          ws.restoreSnapshot(after, label: '回调 AI：${cp.displayLabel}');
        } else {
          final current = ws.captureSnapshot();
          if (current == null) {
            ws.restoreSnapshot(after, label: '回调 AI：${cp.displayLabel}');
          } else {
            final chains = collectRestoreChains(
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
              );
            }
            preservedManualEdits = !working.sameSemanticContent(after);
            if (!working.sameSemanticContent(current)) {
              ws.restoreSnapshot(working, label: '回调 AI：${cp.displayLabel}');
            }
          }
        }
      case AgentCheckpointScope.customBubbles:
        await CustomBubbleLibrary.instance.ensureLoaded();
        await CustomTailLibrary.instance.ensureLoaded();
        if (forceOverwrite) {
          if (cp.afterBubbles != null) {
            await CustomBubbleLibrary.instance.replaceAll(cp.afterBubbles!);
          }
          if (cp.afterTails != null) {
            await CustomTailLibrary.instance.replaceAll(cp.afterTails!);
          }
        } else {
          final chains = collectRestoreChains(
            (item) =>
                item.scope == AgentCheckpointScope.customBubbles ||
                (touchedTails && item.scope == AgentCheckpointScope.customTails),
          );
          var workingBubbles =
              List<CustomBubbleStyle>.of(CustomBubbleLibrary.instance.styles);
          var workingTails =
              List<CustomTailStyle>.of(CustomTailLibrary.instance.styles);
          var bubblesTouched = false;
          var tailsTouched = false;
          final conflicts = <String>[];
          void applyStep(AgentMutationCheckpoint step, {required bool reverse}) {
            if (conflicts.isNotEmpty) return;
            if (step.beforeBubbles != null && step.afterBubbles != null) {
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
            if (step.beforeTails != null && step.afterTails != null) {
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
            );
          }
          if (bubblesTouched) {
            if (cp.afterBubbles != null &&
                workingBubbles.length != cp.afterBubbles!.length) {
              preservedManualEdits = true;
            }
            await CustomBubbleLibrary.instance.replaceAll(workingBubbles);
          }
          if (tailsTouched) {
            await CustomTailLibrary.instance.replaceAll(workingTails);
          }
        }
      case AgentCheckpointScope.customTails:
        await CustomTailLibrary.instance.ensureLoaded();
        if (forceOverwrite) {
          if (cp.afterTails != null) {
            await CustomTailLibrary.instance.replaceAll(cp.afterTails!);
          }
        } else {
          final chains = collectRestoreChains(
            (item) => item.scope == AgentCheckpointScope.customTails,
          );
          var workingTails =
              List<CustomTailStyle>.of(CustomTailLibrary.instance.styles);
          final conflicts = <String>[];
          for (final step in chains.reverseAfter) {
            if (step.beforeTails == null || step.afterTails == null) continue;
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
          if (conflicts.isEmpty) {
            for (final step in chains.forwardThrough) {
              if (step.beforeTails == null || step.afterTails == null) continue;
              final m = _mergeKeyedList<CustomTailStyle>(
                base: step.beforeTails!,
                target: step.afterTails!,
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
              '检测到尾巴库存在重叠的人工改动：\n• ${conflicts.take(4).join('\n• ')}',
              conflicts: conflicts,
              activityId: activityId,
              isRevert: false,
            );
          }
          if (cp.afterTails != null &&
              workingTails.length != cp.afterTails!.length) {
            preservedManualEdits = true;
          }
          await CustomTailLibrary.instance.replaceAll(workingTails);
        }
      case AgentCheckpointScope.aiPolicy:
        if (cp.afterPolicy != null) {
          final currentSettings = await loadAppSettings();
          AiBubblePolicy nextPolicy = cp.afterPolicy!;
          if (!forceOverwrite && cp.beforePolicy != null) {
            final chains = collectRestoreChains(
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
              );
            }
            preservedManualEdits = !_samePolicy(workingPolicy, cp.afterPolicy!);
            nextPolicy = workingPolicy;
          }
          await saveAppSettings(
            currentSettings.copyWith(aiBubblePolicy: nextPolicy),
          );
          notifyPolicyChanged(nextPolicy);
        }
    }
    if (targetIdx >= 0) {
      for (var i = 0; i < _checkpointOrder.length; i++) {
        final id = _checkpointOrder[i];
        final item = _checkpoints[id];
        if (item == null) continue;
        final sameScope =
            item.scope == cp.scope && item.projectId == cp.projectId;
        final linkedTail =
            touchedTails && item.scope == AgentCheckpointScope.customTails;
        if (sameScope || linkedTail) {
          _checkpoints[id] = item.copyWith(reverted: i > targetIdx);
        }
      }
    } else {
      _checkpoints[activityId] = cp.copyWith(reverted: false);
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
    platform_mcp.notifyMcpReady();
    await Future.wait([
      CustomBubbleLibrary.instance.ensureLoaded(),
      CustomTailLibrary.instance.ensureLoaded(),
      refreshStatus(),
      refreshActivities(),
    ]);
  }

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

  static bool _sameTailSnapshots(
    List<CustomTailStyle> a,
    List<CustomTailStyle> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) {
        if (a[i].id != b[i].id ||
            jsonEncode(a[i].toJson()) != jsonEncode(b[i].toJson())) {
          return false;
        }
      }
    }
    return true;
  }

  Future<void> _handleIncomingCommand(String rawJson) {
    final next = _commandQueue.then((_) => _processIncomingCommand(rawJson));
    _commandQueue = next.catchError((_) {});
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
      List<CustomBubbleStyle>? beforeBubbles;
      List<CustomTailStyle>? beforeTails;
      AiBubblePolicy? beforePolicy;
      if (activityId != null && activityId.isNotEmpty) {
        if (isBubbleMutation) {
          await CustomBubbleLibrary.instance.ensureLoaded();
          await CustomTailLibrary.instance.ensureLoaded();
          beforeBubbles = List<CustomBubbleStyle>.of(
            CustomBubbleLibrary.instance.styles,
          );
          beforeTails = List<CustomTailStyle>.of(
            CustomTailLibrary.instance.styles,
          );
        } else if (isPolicyMutation) {
          beforePolicy = (await loadAppSettings()).aiBubblePolicy;
        }
      }
      final result = await _executeCustomBubbleTool(tool, args);
      if (activityId != null && activityId.isNotEmpty) {
        if (isBubbleMutation && beforeBubbles != null) {
          final afterTails = List<CustomTailStyle>.of(
            CustomTailLibrary.instance.styles,
          );
          final tailsChanged = beforeTails != null &&
              !_sameTailSnapshots(beforeTails, afterTails);
          _storeCheckpoint(
            AgentMutationCheckpoint(
              activityId: activityId,
              tool: tool,
              scope: AgentCheckpointScope.customBubbles,
              summary: result['summary']?.toString() ?? tool,
              beforeBubbles: beforeBubbles,
              afterBubbles: List<CustomBubbleStyle>.of(
                CustomBubbleLibrary.instance.styles,
              ),
              beforeTails: tailsChanged ? beforeTails : null,
              afterTails: tailsChanged ? afterTails : null,
            ),
          );
        } else if (isPolicyMutation && beforePolicy != null) {
          final afterPolicy = (await loadAppSettings()).aiBubblePolicy;
          _storeCheckpoint(
            AgentMutationCheckpoint(
              activityId: activityId,
              tool: tool,
              scope: AgentCheckpointScope.aiPolicy,
              summary: result['summary']?.toString() ?? '修改 AI 气泡白名单',
              beforePolicy: beforePolicy,
              afterPolicy: afterPolicy,
            ),
          );
        }
      }
      return result;
    }
    if (_isGlobalCustomTailTool(tool)) {
      final isTailMutation = _mutatingTailLibraryTools.contains(tool);
      List<CustomTailStyle>? beforeTails;
      if (activityId != null && activityId.isNotEmpty && isTailMutation) {
        await CustomTailLibrary.instance.ensureLoaded();
        beforeTails = List<CustomTailStyle>.of(
          CustomTailLibrary.instance.styles,
        );
      }
      final result = await _executeCustomTailTool(tool, args);
      if (activityId != null &&
          activityId.isNotEmpty &&
          isTailMutation &&
          beforeTails != null) {
        _storeCheckpoint(
          AgentMutationCheckpoint(
            activityId: activityId,
            tool: tool,
            scope: AgentCheckpointScope.customTails,
            summary: result['summary']?.toString() ?? tool,
            beforeTails: beforeTails,
            afterTails: List<CustomTailStyle>.of(
              CustomTailLibrary.instance.styles,
            ),
          ),
        );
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
    if (ws?.ensureReady != null) {
      await ws!.ensureReady!();
    }
    final handler = _workspaceHandler;
    if (handler == null || (ws != null && !identical(_workspaceHistory, ws))) {
      throw StateError('工作区已关闭或切换，指令 $tool 已取消');
    }
    final capture = activityId != null &&
        activityId.isNotEmpty &&
        ws != null &&
        _mutatingWorkspaceTools.contains(tool);
    final fallbackBeforeDoc = capture ? ws.captureSnapshot() : null;
    final beforeProjectId = capture ? ws.projectId() : null;
    final result = await handler(tool, args);
    if (capture && identical(_workspaceHistory, ws)) {
      // Prefer the synchronous commit-boundary (before, after) pair recorded
      // inside _markDirty() so manual edits made during async preparation
      // (e.g. image decoding / font lookup) are never swallowed into the AI
      // checkpoint diff (fixing D09).
      final commitPair = ws.consumeLastCommitPair?.call();
      final beforeDoc = commitPair?.before ?? fallbackBeforeDoc;
      final afterDoc = commitPair?.after ?? ws.captureSnapshot();
      if (beforeDoc != null &&
          afterDoc != null &&
          !beforeDoc.sameSemanticContent(afterDoc)) {
        _storeCheckpoint(
          AgentMutationCheckpoint(
            activityId: activityId,
            tool: tool,
            scope: AgentCheckpointScope.workspace,
            summary: result['summary']?.toString() ?? tool,
            projectId: beforeProjectId,
            beforeWorkspace: beforeDoc,
            afterWorkspace: afterDoc,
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
  void registerPolicyChangedListener(ValueChanged<AiBubblePolicy> listener) {
    _onPolicyChanged = listener;
  }

  void unregisterPolicyChangedListener(ValueChanged<AiBubblePolicy> listener) {
    if (identical(_onPolicyChanged, listener)) _onPolicyChanged = null;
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
    if (args['customTail'] is Map) {
      final map = Map<String, dynamic>.from(args['customTail'] as Map);
      final tailName = (map['name']?.toString().trim().isNotEmpty == true)
          ? map['name'].toString().trim()
          : '$bubbleNameHint·专属尾巴';
      final tailIdRaw = map['id']?.toString().trim();
      final recipe = CustomTailRecipe.fromJson(map);
      final createdTail = CustomTailStyle(
        id: tailIdRaw != null && tailIdRaw.isNotEmpty
            ? tailIdRaw
            : newCustomTailStyleId(tailName),
        name: tailName,
        kind: CustomTailKind.vector,
        usageGuide: map['usageGuide']?.toString().trim() ?? '',
        recipe: recipe,
        createdAt: DateTime.now().toUtc(),
      );
      await CustomTailLibrary.instance.upsert(createdTail);
      customTailId = createdTail.id;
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
    );
  }

  Map<String, Object?> _comboTailMeta(CustomBubbleStyle s) {
    final tailName = s.defaultCustomTailStyleId != null
        ? CustomTailLibrary.instance.styleFor(s.defaultCustomTailStyleId)?.name
        : null;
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
    Map<String, dynamic> args,
  ) async {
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
        final beforeTailsSnapshot =
            List<CustomTailStyle>.of(CustomTailLibrary.instance.styles);
        final comboTail = await _resolveComboTailArgs(
          args,
          defaultSupportsTail: false,
          bubbleNameHint: name,
        );
        final CustomBubbleStyle style;
        try {
          style = await library.createFromImageBytes(
            id: args['id']?.toString().trim().isNotEmpty == true
                ? args['id'].toString().trim()
                : null,
            name: name,
            bytes: bytes,
            category: args['category']?.toString().trim().isNotEmpty == true
                ? args['category'].toString().trim()
                : '自定义',
            author: args['author']?.toString() ?? '',
            description: args['description']?.toString() ?? '',
            usageGuide:
                (args['usageGuide'] ?? args['description'])?.toString() ?? '',
            allowAiUse: args['allowAiUse'] != false,
            scaleMode: args['scaleMode']?.toString() == 'stretch'
                ? CustomBubbleScaleMode.stretch
                : CustomBubbleScaleMode.nineSlice,
            sliceLeft: (args['sliceLeft'] as num?)?.toDouble() ??
                autoMetrics?.sliceLeft ??
                0.25,
            sliceRight: (args['sliceRight'] as num?)?.toDouble() ??
                autoMetrics?.sliceRight ??
                0.25,
            sliceTop: (args['sliceTop'] as num?)?.toDouble() ??
                autoMetrics?.sliceTop ??
                0.25,
            sliceBottom: (args['sliceBottom'] as num?)?.toDouble() ??
                autoMetrics?.sliceBottom ??
                0.25,
            textInsetLeft: (args['textInsetLeft'] as num?)?.toDouble() ??
                autoMetrics?.insetLeft ??
                0.14,
            textInsetRight: (args['textInsetRight'] as num?)?.toDouble() ??
                autoMetrics?.insetRight ??
                0.14,
            textInsetTop: (args['textInsetTop'] as num?)?.toDouble() ??
                autoMetrics?.insetTop ??
                0.16,
            textInsetBottom: (args['textInsetBottom'] as num?)?.toDouble() ??
                autoMetrics?.insetBottom ??
                0.16,
            supportsTail: comboTail.supportsTail,
            defaultTailStyle: comboTail.defaultTailStyle,
            defaultCustomTailStyleId: comboTail.defaultCustomTailStyleId,
            defaultTailLength: comboTail.defaultTailLength,
            defaultTailBend: comboTail.defaultTailBend,
            defaultTailWidth: comboTail.defaultTailWidth,
            recommendedTextColorValue: recommendedColor,
            recommendedFont: args['recommendedFontFamily']?.toString(),
          );
        } catch (_) {
          if (!_sameTailSnapshots(
              beforeTailsSnapshot, CustomTailLibrary.instance.styles)) {
            await CustomTailLibrary.instance.replaceAll(beforeTailsSnapshot);
          }
          rethrow;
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
        final styleId = args['styleId']?.toString().trim() ?? '';
        if (styleId.isEmpty) throw ArgumentError('缺少 styleId');
        final existing = library.styleFor(styleId);
        if (existing == null) throw StateError('未找到自定义气泡：$styleId');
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
          final rawC = args['recommendedFontColor']?.toString().trim() ?? '';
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
        final nextUsage = args['usageGuide'] != null
            ? args['usageGuide'].toString().trim()
            : (args['description'] != null
                ? args['description'].toString().trim()
                : existing.effectiveUsageGuide);
        final beforeTailsSnapshot =
            List<CustomTailStyle>.of(CustomTailLibrary.instance.styles);
        late final CustomBubbleStyle updated;
        try {
          final comboTail = await _resolveComboTailArgs(
            args,
            existing: existing,
            defaultSupportsTail: existing.supportsTail,
            bubbleNameHint:
                args['name']?.toString().trim().isNotEmpty == true
                    ? args['name'].toString().trim()
                    : existing.name,
          );
          updated = CustomBubbleStyle(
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
            description: nextUsage,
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
                .clamp(0.04, 0.45),
            sliceRight: ((args['sliceRight'] as num?)?.toDouble() ??
                    autoMetrics?.sliceRight ??
                    existing.sliceRight)
                .clamp(0.04, 0.45),
            sliceTop: ((args['sliceTop'] as num?)?.toDouble() ??
                    autoMetrics?.sliceTop ??
                    existing.sliceTop)
                .clamp(0.04, 0.45),
            sliceBottom: ((args['sliceBottom'] as num?)?.toDouble() ??
                    autoMetrics?.sliceBottom ??
                    existing.sliceBottom)
                .clamp(0.04, 0.45),
            textInsetLeft: ((args['textInsetLeft'] as num?)?.toDouble() ??
                    autoMetrics?.insetLeft ??
                    existing.textInsetLeft)
                .clamp(0.02, 0.45),
            textInsetRight: ((args['textInsetRight'] as num?)?.toDouble() ??
                    autoMetrics?.insetRight ??
                    existing.textInsetRight)
                .clamp(0.02, 0.45),
            textInsetTop: ((args['textInsetTop'] as num?)?.toDouble() ??
                    autoMetrics?.insetTop ??
                    existing.textInsetTop)
                .clamp(0.02, 0.45),
            textInsetBottom: ((args['textInsetBottom'] as num?)?.toDouble() ??
                    autoMetrics?.insetBottom ??
                    existing.textInsetBottom)
                .clamp(0.02, 0.45),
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
          await library.upsert(updated);
        } catch (_) {
          if (!_sameTailSnapshots(
              beforeTailsSnapshot, CustomTailLibrary.instance.styles)) {
            await CustomTailLibrary.instance.replaceAll(beforeTailsSnapshot);
          }
          rethrow;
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
        final decoded = await library.ensureDecoded(style);
        if (decoded == null) throw StateError('无法解码自定义气泡图片：$styleId');
        if (style.supportsTail &&
            style.resolvedDefaultTailStyle == TailStyle.custom &&
            style.defaultCustomTailStyleId != null) {
          await CustomTailLibrary.instance
              .ensureDecodedById(style.defaultCustomTailStyleId);
        }
        final pw = ((args['width'] as num?)?.toInt() ?? 640).clamp(240, 1200);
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
        final recipeFillInt =
            (style.editorRecipe?['fillColorValue'] as num?)?.toInt();
        final recipeStrokeInt =
            (style.editorRecipe?['strokeColorValue'] as num?)?.toInt();
        paintCustomBubbleWithBoundTail(
          canvas,
          dst,
          supportsTail: style.supportsTail,
          tailStyle: style.resolvedDefaultTailStyle,
          customTailStyleId: style.defaultCustomTailStyleId,
          tailLength: style.defaultTailLength,
          tailBend: style.defaultTailBend,
          tailWidth: style.defaultTailWidth,
          fillColor: recipeFillInt != null ? Color(recipeFillInt) : Colors.white,
          strokeColor: recipeStrokeInt != null
              ? Color(recipeStrokeInt)
              : const Color(0xff17181b),
          paintFrame: () {
            final localDst = Rect.fromLTWH(0, 0, dst.width, dst.height);
            if (slice != null) {
              canvas.drawImageNine(decoded, slice, localDst, imgPaint);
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
        final safe = Rect.fromLTRB(
          dst.left + dst.width * style.textInsetLeft,
          dst.top + dst.height * style.textInsetTop,
          dst.right - dst.width * style.textInsetRight,
          dst.bottom - dst.height * style.textInsetBottom,
        );
        if (showGuides) {
          if (style.scaleMode == CustomBubbleScaleMode.nineSlice) {
            final sp = Paint()
              ..color = const Color(0xffe94d72).withValues(alpha: 0.85)
              ..strokeWidth = 1.6;
            final lx = dst.left + dst.width * style.sliceLeft;
            final rx = dst.right - dst.width * style.sliceRight;
            final ty = dst.top + dst.height * style.sliceTop;
            final by = dst.bottom - dst.height * style.sliceBottom;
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
        final tp = TextPainter(
          text: TextSpan(
            text: sampleText,
            style: TextStyle(
              color: Color(style.recommendedTextColorValue ?? 0xff141518),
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
          ..._comboTailMeta(style),
          'width': pw,
          'height': ph,
          'pngBase64': base64Encode(png),
          'summary':
              '已渲染自定义气泡组合「${style.name}」（${_comboTailMeta(style)['comboLabel']}）预览图（$pw×$ph）',
        };

      case 'import_custom_bubble_pack':
        final rawJson = args['packJson']?.toString() ?? '';
        if (rawJson.trim().isEmpty) throw ArgumentError('气泡分享包内容为空');
        final bundle = decodeCustomBubbleShareBundle(rawJson);
        final saved = await library.importShareBundleAtomic(bundle);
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
        final usage =
            (args['usageGuide'] ?? args['description'])?.toString().trim() ?? '';
        final beforeTailsSnapshot =
            List<CustomTailStyle>.of(CustomTailLibrary.instance.styles);
        late final CustomBubbleStyle style;
        try {
          final comboTail = await _resolveComboTailArgs(
            args,
            defaultSupportsTail: true,
            bubbleNameHint: name,
          );
          style = await library.createFromImageBytes(
            id: args['id']?.toString().trim().isNotEmpty == true
                ? args['id'].toString().trim()
                : null,
            name: name,
            bytes: pngBytes,
            category: args['category']?.toString().trim().isNotEmpty == true
                ? args['category'].toString().trim()
                : '自定义',
            author: args['author']?.toString() ?? '',
            description: usage,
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
            sliceLeft: (args['sliceLeft'] as num?)?.toDouble() ?? 0.24,
            sliceRight: (args['sliceRight'] as num?)?.toDouble() ?? 0.24,
            sliceTop: (args['sliceTop'] as num?)?.toDouble() ?? 0.24,
            sliceBottom: (args['sliceBottom'] as num?)?.toDouble() ?? 0.24,
            textInsetLeft: (args['textInsetLeft'] as num?)?.toDouble() ?? 0.14,
            textInsetRight: (args['textInsetRight'] as num?)?.toDouble() ?? 0.14,
            textInsetTop: (args['textInsetTop'] as num?)?.toDouble() ?? 0.18,
            textInsetBottom:
                (args['textInsetBottom'] as num?)?.toDouble() ?? 0.18,
            supportsTail: comboTail.supportsTail,
            defaultTailStyle: comboTail.defaultTailStyle,
            defaultCustomTailStyleId: comboTail.defaultCustomTailStyleId,
            defaultTailLength: comboTail.defaultTailLength,
            defaultTailBend: comboTail.defaultTailBend,
            defaultTailWidth: comboTail.defaultTailWidth,
          );
        } catch (_) {
          if (!_sameTailSnapshots(
              beforeTailsSnapshot, CustomTailLibrary.instance.styles)) {
            await CustomTailLibrary.instance.replaceAll(beforeTailsSnapshot);
          }
          rethrow;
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
        final settings = await loadAppSettings();
        var policy = settings.aiBubblePolicy;
        if (args.containsKey('allowedBuiltinShapes')) {
          final raw = args['allowedBuiltinShapes'];
          if (raw == null) {
            policy = policy.copyWith(clearAllowedBuiltinShapeNames: true);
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
            policy = policy.copyWith(
              allowedBuiltinShapeNames: List<String>.unmodifiable(resolved),
            );
          }
        }
        if (args.containsKey('allowedCustomBubbleIds')) {
          final raw = args['allowedCustomBubbleIds'];
          if (raw == null) {
            policy = policy.copyWith(clearAllowedCustomBubbleIds: true);
          } else if (raw is List) {
            policy = policy.copyWith(
              allowedCustomBubbleIds:
                  raw.map((e) => e.toString()).toList(growable: false),
            );
          }
        }
        if (args.containsKey('enforceStrict')) {
          policy = policy.copyWith(enforceStrict: args['enforceStrict'] == true);
        }
        if (args['builtInUsageOverrides'] is Map) {
          final merged =
              Map<String, String>.of(policy.builtInUsageOverrides);
          for (final entry
              in (args['builtInUsageOverrides'] as Map).entries) {
            final v = entry.value?.toString().trim() ?? '';
            if (v.isEmpty) {
              merged.remove(entry.key.toString());
            } else {
              merged[entry.key.toString()] = v;
            }
          }
          policy = policy.copyWith(
            builtInUsageOverrides: Map.unmodifiable(merged),
          );
        }
        final updated = settings.copyWith(aiBubblePolicy: policy);
        await saveAppSettings(updated);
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
        final existing = library.styleFor(styleId);
        if (existing == null) throw StateError('未找到自定义气泡：$styleId');
        await library.remove(styleId);
        return {
          'deletedId': styleId,
          'name': existing.name,
          'summary': '已删除自定义气泡「${existing.name}」',
        };

      default:
        throw UnsupportedError('未知自定义气泡指令：$tool');
    }
  }

  Future<Map<String, dynamic>> _executeCustomTailTool(
    String tool,
    Map<String, dynamic> args,
  ) async {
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
        final existing = existingId != null && existingId.isNotEmpty
            ? library.styleFor(existingId)
            : null;
        if (existing != null && existing.kind == CustomTailKind.image) {
          throw StateError(
              '自定义尾巴「${existing.name}」为图片尾巴，请使用 update_custom_tail 或 import_custom_tail_image 更新，避免误覆盖图片像素');
        }
        final recipeMap = args['recipe'] is Map
            ? Map<String, dynamic>.from(args['recipe'] as Map)
            : args;
        final recipe = CustomTailRecipe.fromJson(recipeMap);
        final style = CustomTailStyle(
          id: existing?.id ??
              (existingId != null && existingId.isNotEmpty
                  ? existingId
                  : newCustomTailStyleId(name)),
          name: name,
          kind: CustomTailKind.vector,
          category: args['category']?.toString().trim().isNotEmpty == true
              ? args['category'].toString().trim()
              : (existing?.category ?? '自定义'),
          author: args['author']?.toString().trim() ?? existing?.author ?? '',
          usageGuide:
              (args['usageGuide'] ?? args['description'])?.toString().trim() ??
                  existing?.usageGuide ??
                  '',
          recipe: recipe,
          createdAt: existing?.createdAt ?? DateTime.now().toUtc(),
        );
        await library.upsert(style);
        return {
          'tailStyleId': style.id,
          'name': style.name,
          'kind': style.kind.name,
          'mode': style.recipe.mode.name,
          'usageGuide': style.usageGuide,
          'recipe': style.recipe.toJson(),
          'summary':
              '已${existing == null ? '创建' : '更新'}自定义尾巴「${style.name}」（ID: ${style.id}）',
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
        await library.upsert(style);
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
        final existing = library.styleFor(tailStyleId);
        if (existing == null) throw StateError('未找到自定义尾巴：$tailStyleId');

        var nextBytes = existing.imageBytes;
        var nextW = existing.imageWidth;
        var nextH = existing.imageHeight;
        var nextRootX = existing.rootAnchorX;
        var nextRootY = existing.rootAnchorY;
        var nextTipX = existing.tipAnchorX;
        var nextTipY = existing.tipAnchorY;
        var bgRemoved = false;
        var trimmed = false;

        if (existing.isImage && nextBytes != null) {
          final wantCutout =
              args['removeBackground'] == true || args['trimTransparent'] == true;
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
            nextRootX = (args['rootAnchorX'] as num).toDouble().clamp(0.0, 1.0);
          }
          if (args['rootAnchorY'] is num) {
            nextRootY = (args['rootAnchorY'] as num).toDouble().clamp(0.0, 1.0);
          }
          if (args['tipAnchorX'] is num) {
            nextTipX = (args['tipAnchorX'] as num).toDouble().clamp(0.0, 1.0);
          }
          if (args['tipAnchorY'] is num) {
            nextTipY = (args['tipAnchorY'] as num).toDouble().clamp(0.0, 1.0);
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

        final updated = existing.copyWith(
          name: args['name']?.toString().trim().isNotEmpty == true
              ? args['name'].toString().trim()
              : existing.name,
          category: args['category']?.toString().trim().isNotEmpty == true
              ? args['category'].toString().trim()
              : existing.category,
          author: args['author']?.toString().trim() ?? existing.author,
          usageGuide:
              (args['usageGuide'] ?? args['description'])?.toString().trim() ??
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
        await library.upsert(updated);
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
        if (style.isImage) {
          await library.ensureDecoded(style);
        }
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
        final rect = Rect.fromLTWH((pw - bw) * 0.5, ph * 0.14, bw, bh);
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
        paintBubblePreviewOnCanvas(
          canvas,
          rect,
          previewBubble,
          strokeColorOverride: const Color(0xff17181b),
          fillColorOverride: Colors.white,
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

      case 'import_custom_tail_pack':
        final rawJson = args['packJson']?.toString() ?? '';
        if (rawJson.trim().isEmpty) throw ArgumentError('尾巴分享包内容为空');
        final bundle = decodeCustomTailShareBundle(rawJson);
        final saved = await library.upsertAll(bundle.styles);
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
        final existing = library.styleFor(id);
        if (existing == null) throw StateError('未找到自定义尾巴：$id');
        await library.remove(id);
        return {
          'deletedId': id,
          'name': existing.name,
          'summary': '已删除自定义尾巴「${existing.name}」',
        };

      default:
        throw UnsupportedError('未知自定义尾巴指令：$tool');
    }
  }
}
