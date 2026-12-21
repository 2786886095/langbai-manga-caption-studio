import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'agent_activity_dialog.dart';
import 'ai_bubble_policy.dart';
import 'ai_bubble_policy_dialog.dart';
import 'app_theme.dart';
import 'app_settings.dart';
import 'app_localization.dart';
import 'bcs_script_exporter.dart';
import 'bubble_frame_editor_dialog.dart';
import 'bubble_painter.dart';
import 'bubble_text_editor.dart';
import 'custom_bubble_library.dart';
import 'custom_bubble_manager_dialog.dart';
import 'custom_tail_library.dart';
import 'custom_tail_manager_dialog.dart';
import 'export_batch_dialog.dart';
import 'export_naming.dart';
import 'exporter.dart';
import 'file_gateway.dart';
import 'layout_engine.dart';
import 'image_decoder.dart';
import 'mcp_bridge.dart';
import 'models.dart';
import 'page_collection.dart';
import 'project_codec.dart';
import 'project_store.dart';
import 'script_parser.dart';
import 'settings_dialog.dart';
import 'sticker_library.dart';
import 'tail_editor_dialog.dart';
import 'text_context_menu.dart';
import 'project_document.dart';
import 'script_merge.dart';
import 'revision_save_queue.dart';
import 'text_layout_service.dart';
import 'font_library.dart';
import 'font_picker.dart';

enum _DragMode {
  move,
  topLeft,
  top,
  topRight,
  right,
  bottomRight,
  bottom,
  bottomLeft,
  left,
  rotate,
  tailTip,
  tailBend,
  tailBase,
}

enum _CanvasSelection { none, bubble, image }

enum _BubbleStyleProperty {
  fontFamily,
  fontColor,
  fontSize,
  lineHeight,
  strokeWidth,
  shape,
  tailDirection,
  tailStyle,
  tailLength,
  fillOpacity,
  textSizeMode,
  letterSpacing,
  textAlign,
  textStrokeWidth,
  textStrokeColor,
}

SnackBar _quickFeedback(String message) => SnackBar(
      content: LText(message),
      duration: const Duration(milliseconds: 700),
    );

enum _ExistingImageChoice { overwrite, overwriteAll, skip, cancel }

enum WorkspaceLayoutMode { desktop, mobilePortrait, mobileLandscape }

WorkspaceLayoutMode workspaceLayoutModeFor(Size size) {
  if (size.width >= 1180) return WorkspaceLayoutMode.desktop;
  return size.height >= size.width
      ? WorkspaceLayoutMode.mobilePortrait
      : WorkspaceLayoutMode.mobileLandscape;
}

Size workspaceDialogContentSize(
  Size viewport, {
  required double maxWidth,
  required double maxHeight,
}) =>
    Size(
      math.min(maxWidth, math.max(220, viewport.width - 48)),
      math.min(maxHeight, math.max(120, viewport.height - 190)),
    );

Widget workspaceDialogContent(
  BuildContext context, {
  required double maxWidth,
  required double maxHeight,
  required Widget child,
}) {
  final size = workspaceDialogContentSize(
    MediaQuery.sizeOf(context),
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );
  return SizedBox(width: size.width, height: size.height, child: child);
}

class WorkspaceScreen extends StatefulWidget {
  const WorkspaceScreen({
    super.key,
    required this.projectId,
    required this.projectName,
    required this.onExitToProjects,
  });

  final String projectId;
  final String projectName;
  final VoidCallback onExitToProjects;

  @override
  State<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends State<WorkspaceScreen>
    with WidgetsBindingObserver {
  final _engine = const LayoutEngine();
  final _script = TextEditingController();
  final List<ImagePage> _pages = [];
  final _history = EditorHistory();
  final _commandFocus = FocusNode(debugLabel: 'ProjectCommands');
  final _documentAssets = DocumentAssetPool();
  ProjectDocument? _document;
  ProjectDocument? _pendingBefore;
  String _commandLabel = '编辑对象';
  String? _commandGroup;
  DateTime? _lastTextChange;
  final _saveQueue = RevisionSaveQueue();
  List<DocumentCommand> get _undoStack => _history.undoEntries;
  List<DocumentCommand> get _redoStack => _history.redoEntries;
  final ValueNotifier<int> _canvasRevision = ValueNotifier(0);
  final ValueNotifier<int> _staticSliceRevision = ValueNotifier(0);
  final ValueNotifier<int> _textLayoutRevision = ValueNotifier(0);
  final ValueNotifier<int> _inspectorUiRevision = ValueNotifier(0);
  final ValueNotifier<int> _saveStatusRevision = ValueNotifier(0);
  final ValueNotifier<int> _sourceImageRevision = ValueNotifier(0);
  final TransformationController _canvasTransformController =
      TransformationController();
  String? _cachedFontResKey;
  Future<FontResolution>? _cachedFontResFuture;
  DateTime? _lastHistorySnapshotAt;
  bool _thumbnailDirty = false;
  int _lastHoverMicros = 0;
  final ValueNotifier<MouseCursor> _canvasCursor =
      ValueNotifier<MouseCursor>(SystemMouseCursors.basic);
  bool _dragMutated = false;
  bool _dragTouchedAllPages = false;
  final List<ui.Image> _deferredImageDisposals = <ui.Image>[];
  final List<ImagePage> _deferredPageDisposals = <ImagePage>[];
  Timer? _autoSaveTimer;
  Timer? _textCommitTimer;
  final LinkedHashMap<String, ui.Image> _sourceImageCache =
      LinkedHashMap<String, ui.Image>();
  static const int _maxSourceImageCacheEntries = 4;
  final Set<String> _persistedImageKeys = <String>{};
  final Set<String> _persistedAssetKeys = <String>{};
  ProjectDocument? _lastSavedCheckpoint;
  Object? _lastSavedCheckpointEmbedded;
  ProjectDocument? _previousSavedCheckpoint;
  Object? _previousSavedCheckpointEmbedded;
  int _selectedPage = 0;
  int _selectedBubble = 0;
  int _selectedImage = 0;
  _CanvasSelection _canvasSelection = _CanvasSelection.none;
  bool _processing = true;
  bool _loadFailed = false;
  bool _loadFailedDialogOpen = false;
  /// R3-H03 & R3-H09: Set when one or more placed-image assets failed to decode
  /// or an optional edit layer failed to merge; blocks automatic overwrite saves
  /// so intact disk data or newer edits are never silently wiped.
  bool _overwriteSaveBlocked = false;
  String? _overwriteSaveBlockReason;
  bool _exporting = false;
  int? _activeExportLeaseId;
  int _exportLeaseSeq = 0;
  ProjectDocument? _activeExportSnapshot;
  bool _recordingMcpMutation = false;
  ProjectDocument? _mcpCommitBefore;
  ProjectDocument? _mcpCommitAfter;
  DocumentCommand? _mcpCommitCommand;
  bool _mcpCommitCommandUndone = false;
  final Set<String> _switchLockOwners = <String>{};
  bool get _switchingProjectLocked => _switchLockOwners.isNotEmpty;
  bool get _isReadOnlyProtected => _loadFailed || _overwriteSaveBlocked;
  bool _applyingVersionRestore = false;
  Future<void>? _activeVersionRestore;
  Future<void>? _activeOpenProject;
  bool _openingProjectDialog = false;
  final Object _mcpRegistrationToken = Object();
  bool _suspendAutosaveForDelete = false;
  int _projectSessionEpoch = 0;
  String? _boundProjectGenerationId;
  int? _boundProjectGeneration;
  int _sessionBubbleIdSeq = 0;
  final Set<String> _retiredSessionBubbleIds = <String>{};
  final Set<String> _reservedSessionBubbleIds = <String>{};
  final Map<String, int> _bubbleRemovalGeneration = <String, int>{};
  String? _dragPageId;
  String? _dragTargetId;
  _CanvasSelection? _dragTargetType;
  int _canvasGestureEpoch = 0;
  int? _dragGestureEpoch;
  int? _dragPointerId;
  int? _lastMovedCanvasPointer;
  bool _lastTapDownValid = false;
  final Set<int> _downCanvasPointers = <int>{};
  final Set<int> _invalidatedCanvasPointers = <int>{};
  int _selectionMutationEpoch = 0;
  int _tailEditModeEpoch = 0;
  final Map<
      int,
      ({
        int epoch,
        String pageId,
        _CanvasSelection? targetType,
        String? targetId,
        bool startedOnEmptyCanvas,
      })> _pointerBindings = <int,
      ({
        int epoch,
        String pageId,
        _CanvasSelection? targetType,
        String? targetId,
        bool startedOnEmptyCanvas,
      })>{};

  void _bumpSelectionMutationEpoch({bool cancelCanvasDrag = false}) {
    _selectionMutationEpoch++;
    _clearTailTipTapRecord();
    _invalidateActiveSliderDrag();
    if (cancelCanvasDrag) {
      _cancelActiveDrag();
    }
  }

  void _cancelActiveDrag() {
    _dragMode = null;
    _dragPageId = null;
    _dragTargetId = null;
    _dragTargetType = null;
    _dragGestureEpoch = null;
    _dragPointerId = null;
    _lastTapDownValid = false;
    // M9-03 (Round 11/12/13): Permanently invalidate ALL currently pressed
    // pointers, bump selection epoch (blocking A->B->A slider/tap resurrection),
    // clear tail-tip tap state, and invalidate any active sidebar slider drag!
    _invalidatedCanvasPointers.addAll(_downCanvasPointers);
    _pointerBindings.clear();
    _clearTailTipTapRecord();
    _invalidateActiveSliderDrag();
    _selectionMutationEpoch++;
    _canvasGestureEpoch++;
  }

  void _resetProjectBubbleSessionTracking() {
    _sessionBubbleIdSeq = 0;
    _retiredSessionBubbleIds.clear();
    _reservedSessionBubbleIds.clear();
    _bubbleRemovalGeneration.clear();
    _cancelActiveDrag();
  }
  /// R3-H02: Monotonic generation bumped whenever an effective custom bubble or
  /// tail style referenced by the open project changes, so an in-flight older
  /// save can never clear `_dirty` for the newer style definition.
  int _embeddedStyleRevision = 0;
  int _persistedEmbeddedStyleRevision = 0;
  final Map<String, CustomBubbleStyle> _originalEmbeddedBubbles = {};
  final Map<String, CustomTailStyle> _originalEmbeddedTails = {};
  final Map<String, CustomBubbleStyle> _sessionCustomBubbles = {};
  final Map<String, CustomTailStyle> _sessionCustomTails = {};
  final Set<String> _knownSessionCustomStyleIds = {};
  bool _saving = false;
  bool _autoSaving = false;
  bool _autoSaveFailed = false;
  String? _saveError;
  bool _dirty = false;
  bool _hadPersistedPages = false;
  bool _allowEmptyProjectPersist = false;
  bool get _canPersistEmptyProject =>
      _hadPersistedPages || _allowEmptyProjectPersist;
  bool _isDemoProject = false;
  bool _showRendered = true;
  bool _inspectorVisible = true;
  String _projectName = '未命名工程';
  late String _activeProjectId;
  Size _lastCanvasViewportSize = Size.zero;
  _DragMode? _dragMode;
  _DragMode? _hoverMode;
  bool _tailEditMode = false;
  bool _suppressNextTapUp = false;
  bool _suppressSaveOnDispose = false;
  int _exportGeneration = 0;
  bool _showAdvancedTailSliders = false;
  bool _secBubbleOpen = true;
  bool _secTypographyOpen = false;
  bool _secTailOpen = false;
  bool _secAppearanceOpen = false;
  bool _secPlainTextTypographyOpen = true;
  ({
    DateTime completedAt,
    String projectId,
    int projectEpoch,
    String pageId,
    String bubbleId,
    int delGen,
    int selectionEpoch,
    int tailEditEpoch,
  })? _lastCompletedTailTipTap;
  final Map<
      int,
      ({
        String projectId,
        int projectEpoch,
        String pageId,
        String bubbleId,
        int delGen,
        int selectionEpoch,
        int tailEditEpoch,
        Offset downLocalPos,
        DateTime downAt,
        bool isSecondTap,
      })> _pendingTailTipTapPointers = {};

  void _clearTailTipTapRecord() {
    _lastCompletedTailTipTap = null;
    _pendingTailTipTapPointers.clear();
  }

  int _sliderDragSeq = 0;
  ({
    int dragId,
    String projectId,
    int projectEpoch,
    ImagePage page,
    _CanvasSelection targetType,
    String targetId,
    int delGen,
    int selectionEpoch,
  })? _activeSliderDragPin;

  void _invalidateActiveSliderDrag() {
    _activeSliderDragPin = null;
  }

  int? _beginBubbleSliderDrag(String label) {
    final pin = _pinCurrentBubbleTarget();
    if (pin == null ||
        _isReadOnlyProtected ||
        _switchingProjectLocked ||
        _processing) {
      _activeSliderDragPin = null;
      return null;
    }
    final dragId = ++_sliderDragSeq;
    _activeSliderDragPin = (
      dragId: dragId,
      projectId: pin.projectId,
      projectEpoch: pin.epoch,
      page: pin.page,
      targetType: _CanvasSelection.bubble,
      targetId: pin.bubbleId,
      delGen: pin.delGen,
      selectionEpoch: _selectionMutationEpoch,
    );
    _finishEdit();
    _commandGroup = 'slider:$label:${pin.bubbleId}';
    _remember(currentPageOnly: true, label: '修改$label');
    return dragId;
  }

  bool _validateBubbleSliderDrag(int dragId) {
    final pin = _activeSliderDragPin;
    if (pin == null ||
        pin.dragId != dragId ||
        pin.targetType != _CanvasSelection.bubble ||
        !mounted ||
        _isReadOnlyProtected ||
        _switchingProjectLocked ||
        _processing ||
        pin.projectId != _activeProjectId ||
        pin.projectEpoch != _projectSessionEpoch ||
        pin.selectionEpoch != _selectionMutationEpoch ||
        !identical(_page, pin.page) ||
        _canvasSelection != _CanvasSelection.bubble ||
        _bubble?.caption.bubbleId != pin.targetId ||
        (_bubbleRemovalGeneration[pin.targetId] ?? 0) != pin.delGen) {
      if (pin != null && pin.dragId == dragId) {
        _activeSliderDragPin = null;
      }
      return false;
    }
    return true;
  }

  int? _beginImageSliderDrag(String label) {
    final page = _page;
    final image = _placedImage;
    if (page == null ||
        image == null ||
        _isReadOnlyProtected ||
        _switchingProjectLocked ||
        _processing) {
      _activeSliderDragPin = null;
      return null;
    }
    final dragId = ++_sliderDragSeq;
    _activeSliderDragPin = (
      dragId: dragId,
      projectId: _activeProjectId,
      projectEpoch: _projectSessionEpoch,
      page: page,
      targetType: _CanvasSelection.image,
      targetId: image.id,
      delGen: 0,
      selectionEpoch: _selectionMutationEpoch,
    );
    _finishEdit();
    _commandGroup = 'slider:$label:${image.id}';
    _remember(currentPageOnly: true, label: '修改$label');
    return dragId;
  }

  bool _validateImageSliderDrag(int dragId) {
    final pin = _activeSliderDragPin;
    if (pin == null ||
        pin.dragId != dragId ||
        pin.targetType != _CanvasSelection.image ||
        !mounted ||
        _isReadOnlyProtected ||
        _switchingProjectLocked ||
        _processing ||
        pin.projectId != _activeProjectId ||
        pin.projectEpoch != _projectSessionEpoch ||
        pin.selectionEpoch != _selectionMutationEpoch ||
        !identical(_page, pin.page) ||
        _canvasSelection != _CanvasSelection.image ||
        _placedImage?.id != pin.targetId) {
      if (pin != null && pin.dragId == dragId) {
        _activeSliderDragPin = null;
      }
      return false;
    }
    return true;
  }

  void _endSliderDrag(int dragId, {required bool isImage}) {
    final valid = isImage
        ? _validateImageSliderDrag(dragId)
        : _validateBubbleSliderDrag(dragId);
    if (_activeSliderDragPin?.dragId == dragId) {
      _activeSliderDragPin = null;
    }
    if (valid) {
      _finishEdit();
      _inspectorUiRevision.value++;
    } else if (_commandGroup?.startsWith('slider:') == true) {
      _commandGroup = null;
    }
  }

  void _cancelSliderDrag() {
    _activeSliderDragPin = null;
    if (_commandGroup?.startsWith('slider:') == true) {
      _commandGroup = null;
    }
  }
  late final AgentWorkspaceHistoryDelegate _mcpHistoryDelegate;
  late final Future<void> _projectReady;
  bool _projectLoaded = false;
  bool _settingsLoaded = false;
  bool _selectionVisible = false;
  bool _structureDirty = false;
  int _editRevision = 0;
  AppSettings _settings = const AppSettings();
  late final Future<void> _settingsReady;
  final List<String> _importedFonts = [];
  final Map<String, Uint8List> _fontBytes = {};
  String? _projectThumbnailBase64;
  ui.Image? _activeSourceImage;
  String? _activeSourcePageId;
  String? _loadingSourcePageId;
  int _sourceLoadGeneration = 0;
  int _mobileDestination = 2;
  List<StickerAsset> _stickers = const [];
  List<StickerAsset> _lastPersistedStickers = const [];
  final List<({int seq, List<StickerAsset> list})> _pendingStickerMutations = [];
  int _stickerMutationSeq = 0;
  bool _showChapterText = false;
  final Set<String> _multiSelected = {};
  final _exportProgress = ValueNotifier<int>(0);
  bool _cancelExport = false;
  bool _useBrowserDownloads = false;
  int _exportDone = 0;
  int _exportTotal = 0;
  final List<int> _failedExportIndexes = [];

  static const _autoSaveDelay = Duration(seconds: 1);
  static const _autoSaveRetryDelay = Duration(seconds: 3);

  ImagePage? get _page =>
      _pages.isEmpty ? null : _pages[_selectedPage.clamp(0, _pages.length - 1)];
  BubblePlacement? get _bubble {
    final page = _page;
    if (page == null || page.placements.isEmpty) return null;
    return page.placements[_selectedBubble.clamp(
      0,
      page.placements.length - 1,
    )];
  }

  PlacedImage? get _placedImage {
    final page = _page;
    if (page == null || page.placedImages.isEmpty) return null;
    return page
        .placedImages[_selectedImage.clamp(0, page.placedImages.length - 1)];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _projectName = widget.projectName;
    _activeProjectId = widget.projectId;
    _mcpHistoryDelegate = AgentWorkspaceHistoryDelegate(
      projectId: () => _activeProjectId,
      captureSnapshot: () => _pages.isEmpty && _document == null
          ? _captureDocument()
          : _captureDocument(),
      restoreSnapshot: (doc, {required String label}) =>
          _restoreDocument(doc, record: true, label: label),
      canUndo: () => _undoStack.isNotEmpty,
      canRedo: () => _redoStack.isNotEmpty,
      undoCount: () => _undoStack.length,
      redoCount: () => _redoStack.length,
      lastUndoLabel: () => _undoStack.isEmpty ? null : _undoStack.last.label,
      lastRedoLabel: () => _redoStack.isEmpty ? null : _redoStack.last.label,
      undo: _undo,
      redo: _redo,
      ensureReady: () {
        if (_settingsLoaded && _projectLoaded) {
          if (_loadFailed || _overwriteSaveBlocked) {
            throw StateError(
              _overwriteSaveBlockReason ?? '当前工程处于只读保护模式，已锁定写入以防止覆盖原工程',
            );
          }
          return null;
        }
        return () async {
          await _settingsReady;
          await _projectReady;
          if (_loadFailed || _overwriteSaveBlocked) {
            throw StateError(
              _overwriteSaveBlockReason ?? '当前工程处于只读保护模式，已锁定写入以防止覆盖原工程',
            );
          }
        }();
      },
      consumeLastCommitPair: () {
        final b = _mcpCommitBefore;
        final a = _mcpCommitAfter;
        _mcpCommitBefore = null;
        _mcpCommitAfter = null;
        if (b == null || a == null) return null;
        return (before: b, after: a);
      },
      bindCheckpointToLastCommit: (activityId) {
        final cmd = _mcpCommitCommand;
        final undone = _mcpCommitCommandUndone;
        _mcpCommitCommand = null;
        _mcpCommitCommandUndone = false;
        if (cmd != null) {
          cmd.beforeAiCheckpointStates = {
            ...?cmd.beforeAiCheckpointStates,
            activityId: true,
          };
          cmd.afterAiCheckpointStates = {
            ...?cmd.afterAiCheckpointStates,
            activityId: false,
          };
          // F17: Backfill any subsequent undo entries pushed after `cmd` so
          // undoing a later manual edit restores the exact checkpoint state.
          final cmdIdx = _history.undoEntries.indexOf(cmd);
          if (cmdIdx >= 0) {
            for (var i = cmdIdx + 1; i < _history.undoEntries.length; i++) {
              final later = _history.undoEntries[i];
              later.beforeAiCheckpointStates = {
                ...?later.beforeAiCheckpointStates,
                activityId: false,
              };
              later.afterAiCheckpointStates = {
                ...?later.afterAiCheckpointStates,
                activityId: false,
              };
            }
          }
        }
        return undone;
      },
      documentRevision: () => _editRevision,
      syncLastCommandAfterAiStates: () {
        if (_history.undoEntries.isNotEmpty) {
          _history.undoEntries.last.afterAiCheckpointStates =
              McpBridgeController.instance
                  .captureWorkspaceCheckpointStates(_activeProjectId);
        }
      },
    );
    McpBridgeController.instance.registerWorkspaceHandler(
      _handleWorkspaceMcpCommand,
      token: _mcpRegistrationToken,
    );
    McpBridgeController.instance
        .registerWorkspaceHistoryDelegate(_mcpHistoryDelegate);
    McpBridgeController.instance.registerWorkspaceLifecycle(
      closeSilently: _closeWorkspaceSilentlyForMcp,
      flushBeforeSwitch: _flushBeforeMcpProjectSwitch,
      unlockSwitch: _unlockWorkspaceSwitch,
      suspendForDelete: _suspendWorkspaceForDelete,
      resumeAfterDeleteFailed: _resumeWorkspaceAfterDeleteFailed,
      token: _mcpRegistrationToken,
    );
    McpBridgeController.instance.registerPolicyChangedListener(
      _reloadPolicyFromSettings,
      token: _mcpRegistrationToken,
    );
    CustomBubbleLibrary.instance.revision.addListener(_onCustomLibraryChanged);
    CustomTailLibrary.instance.revision.addListener(_onCustomLibraryChanged);
    FontLibrary.instance.addListener(_onFontLibraryChanged);
    _settingsReady = _loadSettings();
    _projectReady = _loadStoredProject();
    _loadStickerAssets();
    unawaited(CustomBubbleLibrary.instance.ensureLoaded());
    unawaited(CustomTailLibrary.instance.ensureLoaded());
    unawaited(FontLibrary.instance.load().catchError((Object e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_quickFeedback('字体库读取失败：$e'));
      }
    }));
    unawaited(
      FontLibrary.instance.ensureFallbackFontsLoaded().catchError((Object _) {}),
    );
  }

  void _onFontLibraryChanged() {
    if (!mounted) return;
    _cachedFontResKey = null;
    _cachedFontResFuture = null;
    _textLayoutRevision.value++;
    _canvasRevision.value++;
    _inspectorUiRevision.value++;
  }

  void _onCustomLibraryChanged() {
    if (!mounted || _applyingVersionRestore) return;
    // F12, H08 & R3-H02: Detect whether any custom bubble/tail referenced by
    // the open project changed its effective definition. Always bump
    // `_embeddedStyleRevision` and preserve dirty flags (even during
    // `_processing`) so an in-flight older save cannot wipe the dirty flag.
    final effectiveChanged = _retainSessionCustomStyles(_pages);
    if (effectiveChanged && !_loadFailed && !_overwriteSaveBlocked) {
      _embeddedStyleRevision++;
    }
    setState(() {
      if (_tailEditMode && !_bubbleHasVisibleTail(_bubble)) {
        _tailEditMode = false;
      }
      if (effectiveChanged && !_loadFailed && !_overwriteSaveBlocked) {
        _dirty = true;
        _structureDirty = true;
      }
    });
    if (effectiveChanged &&
        !_loadFailed &&
        !_processing &&
        !_overwriteSaveBlocked) {
      _scheduleAutoSave();
    }
    _canvasRevision.value++;
    _inspectorUiRevision.value++;
  }

  void _notifyReadOnlyProtectionBlocked() {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            _overwriteSaveBlockReason ??
                '当前工程处于只读保护模式，暂不可直接编辑或覆盖保存；请先「另存工程副本」或「恢复历史版本」。',
          ),
          action: _pages.isNotEmpty
              ? SnackBarAction(
                  label: tr('另存副本'),
                  onPressed: _exportProjectCopy,
                )
              : null,
        ),
      );
  }

  void _setProcessing(bool value) {
    final wasProcessing = _processing;
    if (mounted) {
      if (_processing != value) {
        setState(() => _processing = value);
      }
    } else {
      _processing = value;
    }
    // R4-M03: If a custom style or document mutation occurred while `_processing`
    // was active (e.g. MCP updated a referenced bubble during an image import
    // that failed or was cancelled), immediately arm auto-save once idle.
    if (wasProcessing &&
        !value &&
        mounted &&
        _dirty &&
        !_loadFailed &&
        !_overwriteSaveBlocked &&
        !_suspendAutosaveForDelete &&
        !_isDemoProject) {
      _scheduleAutoSave();
    }
  }

  void _acquireSwitchLock(String owner) {
    final wasLocked = _switchLockOwners.isNotEmpty;
    _switchLockOwners.add(owner);
    if (!wasLocked) {
      if (mounted) {
        FocusManager.instance.primaryFocus?.unfocus();
        setState(() {});
      }
    }
  }

  void _releaseSwitchLock(String owner) {
    if (!_switchLockOwners.remove(owner)) return;
    if (_switchLockOwners.isEmpty && mounted) {
      setState(() {});
    }
  }

  Future<void> _flushBeforeMcpProjectSwitch({
    bool lockAfterFlush = false,
    String? lockOwner,
    Future<void>? ignoreActiveOpen,
  }) async {
    // H-05: Wait for any atomic history-version restore publish transaction to
    // settle (either fully committed or fully rolled back) BEFORE bumping epoch
    // or flushing so a project switch/close can never save mixed A+H state.
    final pendingRestore = _activeVersionRestore;
    if (pendingRestore != null) {
      try {
        await pendingRestore;
      } catch (_) {
        // Restore rolls back its own embedded state on error.
      }
    }
    final pendingOpen = _activeOpenProject;
    if (pendingOpen != null && !identical(pendingOpen, ignoreActiveOpen)) {
      try {
        await pendingOpen;
      } catch (_) {
        // Open-project handles its own rollback on error.
      }
    }
    _autoSaveTimer?.cancel();
    final owner = lockOwner ?? 'switch-default';
    if (lockAfterFlush) {
      // R3-H01 & R4-H03: Invalidate any in-flight async command epoch and
      // acquire an owner-scoped switch/close lock so an expired close/switch
      // task can NEVER release a newer transaction's lock.
      _projectSessionEpoch++;
      _acquireSwitchLock(owner);
    }
    if (_loadFailed || _overwriteSaveBlocked) {
      // H7-02: Protected mode forbids starting NEW writes, but MUST STILL
      // drain any already-enqueued writes before switching/exiting!
      try {
        await _saveQueue.flush();
      } catch (_) {}
      return;
    }
    try {
      // R05 & F06: Loop until no debounced or dirty edits remain and propagate
      // any save/flush error so project switching aborts cleanly.
      for (var pass = 0; pass < 4; pass++) {
        if (_dragMutated) _finishEdit();
        if (_dirty && (_pages.isNotEmpty || _canPersistEmptyProject)) {
          await _persistLocalProject(
            includeManifest: true,
            recordHistory: true,
            allowEmpty: _canPersistEmptyProject,
          );
        }
        await _saveQueue.flush();
        if (!_dirty && !_dragMutated) break;
      }
      if (_dirty || _dragMutated) {
        throw StateError('工程在切换前仍有未完成保存的修改，已取消切换');
      }
    } catch (_) {
      if (lockAfterFlush) {
        _releaseSwitchLock(owner);
      }
      rethrow;
    }
  }

  void _unlockWorkspaceSwitch({String? lockOwner}) {
    if (lockOwner != null && lockOwner.isNotEmpty) {
      _releaseSwitchLock(lockOwner);
    } else if (_switchLockOwners.isNotEmpty) {
      _switchLockOwners.clear();
      if (mounted) setState(() {});
    }
  }

  Future<bool> _suspendWorkspaceForDelete({String? targetProjectId}) async {
    // H8-04: Wait for any in-flight restore or Ctrl+O open transaction BEFORE
    // suppressing autosave or acquiring the delete lock, then re-verify that
    // the workspace is STILL open on `targetProjectId` so deleting old A while
    // opening B can NEVER suppress B's autosave or close B!
    for (var pass = 0; pass < 4; pass++) {
      final pendingRestore = _activeVersionRestore;
      if (pendingRestore != null) {
        try {
          await pendingRestore;
        } catch (_) {}
      }
      final pendingOpen = _activeOpenProject;
      if (pendingOpen != null) {
        try {
          await pendingOpen;
        } catch (_) {}
      }
      if (!mounted ||
          (targetProjectId != null && _activeProjectId != targetProjectId)) {
        return false;
      }
      if (_activeVersionRestore == null && _activeOpenProject == null) {
        break;
      }
    }
    if (!mounted ||
        (targetProjectId != null && _activeProjectId != targetProjectId)) {
      return false;
    }
    _suspendAutosaveForDelete = true;
    _autoSaveTimer?.cancel();
    _acquireSwitchLock('delete-project');
    // Let any already-enqueued autosave settle before deleting files on disk.
    try {
      await _saveQueue.flush();
    } catch (_) {
      // Deletion proceeds even if a previous autosave failed.
    }
    if (!mounted ||
        (targetProjectId != null && _activeProjectId != targetProjectId)) {
      _suspendAutosaveForDelete = false;
      _releaseSwitchLock('delete-project');
      return false;
    }
    return true;
  }

  void _resumeWorkspaceAfterDeleteFailed() {
    _suspendAutosaveForDelete = false;
    _releaseSwitchLock('delete-project');
    if (_dirty && !_isReadOnlyProtected) _scheduleAutoSave();
  }

  static bool _sameBytes(Uint8List? a, Uint8List? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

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

  static bool _sameCustomBubbleDef(CustomBubbleStyle a, CustomBubbleStyle b) =>
      a.id == b.id &&
      a.name == b.name &&
      a.category == b.category &&
      a.author == b.author &&
      a.description == b.description &&
      a.usageGuide == b.usageGuide &&
      a.allowAiUse == b.allowAiUse &&
      a.scaleMode == b.scaleMode &&
      a.sliceLeft == b.sliceLeft &&
      a.sliceTop == b.sliceTop &&
      a.sliceRight == b.sliceRight &&
      a.sliceBottom == b.sliceBottom &&
      a.textInsetLeft == b.textInsetLeft &&
      a.textInsetTop == b.textInsetTop &&
      a.textInsetRight == b.textInsetRight &&
      a.textInsetBottom == b.textInsetBottom &&
      a.supportsTail == b.supportsTail &&
      a.defaultTailStyle == b.defaultTailStyle &&
      a.defaultCustomTailStyleId == b.defaultCustomTailStyleId &&
      a.defaultTailLength == b.defaultTailLength &&
      a.defaultTailBend == b.defaultTailBend &&
      a.defaultTailWidth == b.defaultTailWidth &&
      a.recommendedFont == b.recommendedFont &&
      a.recommendedTextColorValue == b.recommendedTextColorValue &&
      jsonEncode(_canonicalizeJsonValue(a.editorRecipe)) ==
          jsonEncode(_canonicalizeJsonValue(b.editorRecipe)) &&
      _sameBytes(a.bytes, b.bytes);

  static bool _sameCustomTailDef(CustomTailStyle a, CustomTailStyle b) =>
      a.id == b.id &&
      a.name == b.name &&
      a.kind == b.kind &&
      a.category == b.category &&
      a.author == b.author &&
      a.usageGuide == b.usageGuide &&
      a.imageWidth == b.imageWidth &&
      a.imageHeight == b.imageHeight &&
      a.rootAnchorX == b.rootAnchorX &&
      a.rootAnchorY == b.rootAnchorY &&
      a.tipAnchorX == b.tipAnchorX &&
      a.tipAnchorY == b.tipAnchorY &&
      jsonEncode(_canonicalizeJsonValue(a.recipe.toJson())) ==
          jsonEncode(_canonicalizeJsonValue(b.recipe.toJson())) &&
      _sameBytes(a.imageBytes, b.imageBytes);

  /// Retains session-scoped definitions of any custom bubble or tail adopted
  /// by the active project so deleting them from the global library in the same
  /// session never causes subsequent saves to drop embedded backups (R14 & F12).
  ///
  /// Returns `true` if any referenced custom bubble/tail changed its effective
  /// definition compared to `_sessionCustomBubbles`/`_sessionCustomTails` (H08).
  bool _retainSessionCustomStyles(Iterable<ImagePage> pages) {
    final newlyEmbeddedBubbles = <CustomBubbleStyle>[];
    final newlyEmbeddedTails = <CustomTailStyle>[];
    var effectiveChanged = false;
    for (final page in pages) {
      for (final bubble in page.placements) {
        final bId = bubble.customBubbleStyleId;
        if (bId != null && bId.isNotEmpty) {
          final live = CustomBubbleLibrary.instance.styleFor(bId);
          if (live != null) {
            final prev = _sessionCustomBubbles[bId];
            final changed = prev == null || !_sameCustomBubbleDef(prev, live);
            if (prev != null && changed) effectiveChanged = true;
            _sessionCustomBubbles[bId] = live;
            _knownSessionCustomStyleIds.add(bId);
            if (!_originalEmbeddedBubbles.containsKey(bId) && changed) {
              newlyEmbeddedBubbles.add(live);
            }
            final comboTailId = live.defaultCustomTailStyleId;
            if (live.supportsTail &&
                live.resolvedDefaultTailStyle == TailStyle.custom &&
                comboTailId != null &&
                comboTailId.isNotEmpty) {
              final liveTail = CustomTailLibrary.instance.styleFor(comboTailId);
              if (liveTail != null) {
                final prevT = _sessionCustomTails[comboTailId];
                final tailChanged =
                    prevT == null || !_sameCustomTailDef(prevT, liveTail);
                if (prevT != null && tailChanged) effectiveChanged = true;
                _sessionCustomTails[comboTailId] = liveTail;
                _knownSessionCustomStyleIds.add(comboTailId);
                if (!_originalEmbeddedTails.containsKey(comboTailId) &&
                    tailChanged) {
                  newlyEmbeddedTails.add(liveTail);
                }
              }
            }
          }
        }
        final tId = bubble.customTailStyleId;
        if (tId != null && tId.isNotEmpty) {
          final liveTail = CustomTailLibrary.instance.styleFor(tId);
          if (liveTail != null) {
            final prevT = _sessionCustomTails[tId];
            final tailChanged =
                prevT == null || !_sameCustomTailDef(prevT, liveTail);
            if (prevT != null && tailChanged) effectiveChanged = true;
            _sessionCustomTails[tId] = liveTail;
            _knownSessionCustomStyleIds.add(tId);
            if (!_originalEmbeddedTails.containsKey(tId) && tailChanged) {
              newlyEmbeddedTails.add(liveTail);
            }
          }
        }
      }
    }
    if (newlyEmbeddedBubbles.isNotEmpty) {
      unawaited(CustomBubbleLibrary.instance
          .registerEmbeddedStyles(newlyEmbeddedBubbles));
    }
    if (newlyEmbeddedTails.isNotEmpty) {
      unawaited(CustomTailLibrary.instance.registerEmbedded(newlyEmbeddedTails));
    }
    return effectiveChanged;
  }

  /// H11, R4-H01, H6-01 & M6-04: Snapshot / restore project-embedded custom
  /// bubble & tail maps AND read-only/load-failed protection flags across
  /// undo/redo and saved-checkpoint rollbacks so neither Ctrl+Z nor rollback
  /// ever drops embedded styles or writes a broken/protected project to disk.
  ({
    Map<String, CustomBubbleStyle> origBubbles,
    Map<String, CustomTailStyle> origTails,
    Map<String, CustomBubbleStyle> sessBubbles,
    Map<String, CustomTailStyle> sessTails,
    bool overwriteSaveBlocked,
    String? overwriteSaveBlockReason,
    bool loadFailed,
  }) _captureEmbeddedStyleState() => (
        origBubbles: Map<String, CustomBubbleStyle>.of(_originalEmbeddedBubbles),
        origTails: Map<String, CustomTailStyle>.of(_originalEmbeddedTails),
        sessBubbles: Map<String, CustomBubbleStyle>.of(_sessionCustomBubbles),
        sessTails: Map<String, CustomTailStyle>.of(_sessionCustomTails),
        overwriteSaveBlocked: _overwriteSaveBlocked,
        overwriteSaveBlockReason: _overwriteSaveBlockReason,
        loadFailed: _loadFailed,
      );

  bool _sameEmbeddedStyleState(Object? rawA, Object? rawB) {
    if (identical(rawA, rawB)) return true;
    if (rawA == null || rawB == null) return false;
    final a = rawA as ({
      Map<String, CustomBubbleStyle> origBubbles,
      Map<String, CustomTailStyle> origTails,
      Map<String, CustomBubbleStyle> sessBubbles,
      Map<String, CustomTailStyle> sessTails,
      bool overwriteSaveBlocked,
      String? overwriteSaveBlockReason,
      bool loadFailed,
    });
    final b = rawB as ({
      Map<String, CustomBubbleStyle> origBubbles,
      Map<String, CustomTailStyle> origTails,
      Map<String, CustomBubbleStyle> sessBubbles,
      Map<String, CustomTailStyle> sessTails,
      bool overwriteSaveBlocked,
      String? overwriteSaveBlockReason,
      bool loadFailed,
    });
    if (a.overwriteSaveBlocked != b.overwriteSaveBlocked ||
        a.overwriteSaveBlockReason != b.overwriteSaveBlockReason ||
        a.loadFailed != b.loadFailed) {
      return false;
    }
    bool sameBubbles(
      Map<String, CustomBubbleStyle> x,
      Map<String, CustomBubbleStyle> y,
    ) {
      if (x.length != y.length) return false;
      for (final e in x.entries) {
        final other = y[e.key];
        if (other == null || !_sameCustomBubbleDef(e.value, other)) {
          return false;
        }
      }
      return true;
    }

    bool sameTails(
      Map<String, CustomTailStyle> x,
      Map<String, CustomTailStyle> y,
    ) {
      if (x.length != y.length) return false;
      for (final e in x.entries) {
        final other = y[e.key];
        if (other == null || !_sameCustomTailDef(e.value, other)) {
          return false;
        }
      }
      return true;
    }

    return sameBubbles(a.origBubbles, b.origBubbles) &&
        sameTails(a.origTails, b.origTails) &&
        sameBubbles(a.sessBubbles, b.sessBubbles) &&
        sameTails(a.sessTails, b.sessTails);
  }

  void _applyEmbeddedStyleState(Object? rawState) {
    if (rawState == null) return;
    final state = rawState as ({
      Map<String, CustomBubbleStyle> origBubbles,
      Map<String, CustomTailStyle> origTails,
      Map<String, CustomBubbleStyle> sessBubbles,
      Map<String, CustomTailStyle> sessTails,
      bool overwriteSaveBlocked,
      String? overwriteSaveBlockReason,
      bool loadFailed,
    });
    _overwriteSaveBlocked = state.overwriteSaveBlocked;
    _overwriteSaveBlockReason = state.overwriteSaveBlockReason;
    _loadFailed = state.loadFailed;
    if (_overwriteSaveBlocked || _loadFailed) {
      _autoSaveTimer?.cancel();
    }
    _originalEmbeddedBubbles
      ..clear()
      ..addAll(state.origBubbles);
    _originalEmbeddedTails
      ..clear()
      ..addAll(state.origTails);
    _sessionCustomBubbles
      ..clear()
      ..addAll(state.sessBubbles);
    _sessionCustomTails
      ..clear()
      ..addAll(state.sessTails);
    _knownSessionCustomStyleIds
      ..clear()
      ..addAll(_sessionCustomBubbles.keys)
      ..addAll(_sessionCustomTails.keys);
    // H7-01: Session-captured effective styles (`sessBubbles`/`sessTails`, e.g.
    // a global override persisted into version A) MUST take precedence over
    // stale file-open definitions (`origBubbles`/`origTails`) on restore!
    final embeddedBubblesToRestore = <String, CustomBubbleStyle>{
      ...state.origBubbles,
      ...state.sessBubbles,
    };
    final embeddedTailsToRestore = <String, CustomTailStyle>{
      ...state.origTails,
      ...state.sessTails,
    };
    CustomBubbleLibrary.instance.clearEmbeddedStyles();
    CustomTailLibrary.instance.clearEmbedded();
    if (embeddedBubblesToRestore.isNotEmpty) {
      unawaited(CustomBubbleLibrary.instance
          .registerEmbeddedStyles(embeddedBubblesToRestore.values));
    }
    if (embeddedTailsToRestore.isNotEmpty) {
      unawaited(CustomTailLibrary.instance
          .registerEmbedded(embeddedTailsToRestore.values));
    }
  }

  /// Synchronously scopes `_recordingMcpMutation` around an AI `_markDirty()`
  /// commit ONLY — never spanning async awaits or user `_finishEdit()` flushes (R01).
  void _commitMcpMutation({int? dirtyPageIndex}) {
    _recordingMcpMutation = true;
    try {
      _markDirty(dirtyPageIndex: dirtyPageIndex);
    } finally {
      _recordingMcpMutation = false;
    }
  }

  int? _tryAcquireExportLease() {
    if (_activeExportLeaseId != null || _exporting) return null;
    final lease = ++_exportLeaseSeq;
    _activeExportLeaseId = lease;
    return lease;
  }

  void _releaseExportLease(int lease) {
    if (_activeExportLeaseId == lease) {
      _activeExportLeaseId = null;
      if (_exporting && mounted) {
        setState(() => _exporting = false);
      } else {
        _exporting = false;
      }
    }
  }

  Future<void> _closeWorkspaceSilentlyForMcp() async {
    _suppressSaveOnDispose = true;
    _autoSaveTimer?.cancel();
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).popUntil((route) => route.isFirst);
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
  }

  Future<void> _loadStickerAssets() async {
    final assets = await loadStickerLibrary();
    if (mounted) {
      _lastPersistedStickers = assets;
      if (_pendingStickerMutations.isEmpty) {
        _stickers = assets;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Live External Agent MCP Workspace Controller
  // ---------------------------------------------------------------------------

  int _resolveMcpPageIndex(Map<String, dynamic> args, {bool required = false}) {
    if (_pages.isEmpty) {
      throw StateError('当前工程还没有任何图片页面，请先调用 import_images 导入图片。');
    }
    final pageId = args['pageId']?.toString().trim();
    if (pageId != null && pageId.isNotEmpty) {
      final idx = _pages.indexWhere((p) => p.pageId == pageId);
      if (idx < 0) throw StateError('未找到页面 ID：$pageId');
      return idx;
    }
    final rawIndex = args['pageIndex'];
    if (rawIndex is num) {
      final idx = rawIndex.toInt();
      if (idx < 0 || idx >= _pages.length) {
        throw RangeError('pageIndex 超出范围：$idx（共 ${_pages.length} 页，0-based）');
      }
      return idx;
    }
    if (required) {
      throw ArgumentError('请提供 pageId 或 pageIndex');
    }
    return _selectedPage.clamp(0, _pages.length - 1);
  }

  (int pageIndex, int bubbleIndex) _findMcpBubble(Map<String, dynamic> args) {
    final bubbleId = args['bubbleId']?.toString().trim();
    if (bubbleId != null && bubbleId.isNotEmpty) {
      for (var p = 0; p < _pages.length; p++) {
        final idx = _pages[p]
            .placements
            .indexWhere((b) => b.caption.bubbleId == bubbleId);
        if (idx >= 0) return (p, idx);
      }
      throw StateError('未找到气泡 ID：$bubbleId');
    }
    final pIdx = _resolveMcpPageIndex(args);
    final rawBIdx = args['bubbleIndex'];
    final page = _pages[pIdx];
    if (page.placements.isEmpty) {
      throw StateError('第 ${pIdx + 1} 页没有任何气泡。');
    }
    final bIdx = rawBIdx is num
        ? rawBIdx.toInt()
        : (pIdx == _selectedPage ? _selectedBubble : 0);
    if (bIdx < 0 || bIdx >= page.placements.length) {
      throw RangeError(
          'bubbleIndex 超出范围：$bIdx（第 ${pIdx + 1} 页共 ${page.placements.length} 个气泡）');
    }
    return (pIdx, bIdx);
  }

  static final RegExp _bubbleIdSuffixRe = RegExp(r'-b(\d+)$');
  // Round 12 JS precision safety: bound auto-allocated numeric suffixes well
  // below IEEE-754 MAX_SAFE_INTEGER (2^53 - 1) so huge user-imported IDs like
  // `pA-b9007199254740992` never poison `_sessionBubbleIdSeq` or stall `++suffix`
  // when compiled to JavaScript!
  static const int _maxSafeAutoBubbleSuffix = 1000000000;

  void _advanceSessionBubbleIdSeqFromId(String bubbleId) {
    final m = _bubbleIdSuffixRe.firstMatch(bubbleId);
    if (m == null) return;
    final raw = m.group(1)!;
    if (raw.length > 9) return;
    final parsed = int.tryParse(raw);
    if (parsed != null &&
        parsed >= 0 &&
        parsed < _maxSafeAutoBubbleSuffix &&
        parsed > _sessionBubbleIdSeq) {
      _sessionBubbleIdSeq = parsed;
    }
  }

  int _stepSafeBubbleSuffix(int current) {
    final next = current + 1;
    if (next <= current || next <= 0 || next >= _maxSafeAutoBubbleSuffix) {
      return 1;
    }
    return next;
  }

  void _syncSessionBubbleIdSeq(Iterable<ImagePage> pages) {
    for (final p in pages) {
      for (final b in p.placements) {
        _advanceSessionBubbleIdSeqFromId(b.caption.bubbleId);
      }
      for (final c in p.captions) {
        _advanceSessionBubbleIdSeqFromId(c.bubbleId);
      }
    }
  }

  void _recordBubbleRemoved(String bubbleId) {
    if (bubbleId.isEmpty) return;
    _retiredSessionBubbleIds.add(bubbleId);
    _advanceSessionBubbleIdSeqFromId(bubbleId);
    _bubbleRemovalGeneration[bubbleId] =
        (_bubbleRemovalGeneration[bubbleId] ?? 0) + 1;
  }

  ({
    ImagePage page,
    String bubbleId,
    int delGen,
    int epoch,
    String projectId,
  })? _pinCurrentBubbleTarget() {
    final page = _page;
    final bubble = _bubble;
    if (page == null || bubble == null) return null;
    final bid = bubble.caption.bubbleId;
    return (
      page: page,
      bubbleId: bid,
      delGen: _bubbleRemovalGeneration[bid] ?? 0,
      epoch: _projectSessionEpoch,
      projectId: _activeProjectId,
    );
  }

  BubblePlacement? _resolvePinnedBubbleTarget(
    ({
      ImagePage page,
      String bubbleId,
      int delGen,
      int epoch,
      String projectId,
    }) pin, {
    bool notifyOnDrift = true,
  }) {
    if (!mounted ||
        pin.epoch != _projectSessionEpoch ||
        pin.projectId != _activeProjectId ||
        _switchingProjectLocked ||
        _processing ||
        _isReadOnlyProtected ||
        !identical(_page, pin.page) ||
        (_bubbleRemovalGeneration[pin.bubbleId] ?? 0) != pin.delGen) {
      if (notifyOnDrift && mounted && !_switchingProjectLocked) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_quickFeedback('页面或气泡已切换，未修改其他气泡'));
      }
      return null;
    }
    final current = _bubble;
    if (current == null || current.caption.bubbleId != pin.bubbleId) {
      if (notifyOnDrift && mounted && !_switchingProjectLocked) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_quickFeedback('当前选中气泡已变化，未修改其他气泡'));
      }
      return null;
    }
    return current;
  }

  String _nextUniqueBubbleId(ImagePage page) {
    _syncSessionBubbleIdSeq(_pages);
    final existing = <String>{
      for (final p in _pages)
        for (final b in p.placements) b.caption.bubbleId,
    };
    // M6-05, M7-01 & Round 12 JS precision safety: Advance `_sessionBubbleIdSeq`
    // within safe integer range and never reuse any retired ID deleted earlier
    // in this project session.
    var suffix = _stepSafeBubbleSuffix(
      math.max(page.placements.length, _sessionBubbleIdSeq),
    );
    var candidate = '${page.pageId}-b$suffix';
    var guard = 0;
    while (existing.contains(candidate) ||
        _retiredSessionBubbleIds.contains(candidate) ||
        _reservedSessionBubbleIds.contains(candidate)) {
      if (++guard > 1000000) {
        candidate =
            '${page.pageId}-b${DateTime.now().microsecondsSinceEpoch}-$guard';
        break;
      }
      suffix = _stepSafeBubbleSuffix(suffix);
      candidate = '${page.pageId}-b$suffix';
    }
    _sessionBubbleIdSeq = suffix;
    return candidate;
  }

  String _colorHex(int argb) =>
      '#${argb.toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

  int? _parseHexColorValue(Object? raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    final text = raw.toString().trim().replaceFirst('#', '');
    if (RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(text)) {
      return int.parse('ff$text', radix: 16);
    }
    if (RegExp(r'^[0-9a-fA-F]{8}$').hasMatch(text)) {
      return int.parse(text, radix: 16);
    }
    throw ArgumentError('颜色格式无效：$raw（应为六位十六进制如 #141518）');
  }

  BubbleShape? _parseMcpShape(Object? raw) {
    if (raw == null) return null;
    final value = raw.toString().trim();
    if (value.isEmpty) return null;
    for (final shape in BubbleShape.values) {
      if (shape.name.toLowerCase() == value.toLowerCase()) return shape;
    }
    return switch (value) {
      '对话' || '对话气泡' || '椭圆' => BubbleShape.ellipse,
      '旁白' || '旁白框' || '圆角' => BubbleShape.rounded,
      '心理' || '心理气泡' || '思考' => BubbleShape.thought,
      '惊喊' || '惊喊气泡' || '爆炸' => BubbleShape.shout,
      '耳语' || '耳语气泡' => BubbleShape.whisper,
      '纯文字' || '无框文字' => BubbleShape.plainText,
      '柔雾' || '柔雾气泡' || '柔光' => BubbleShape.softGlow,
      '颤抖' || '颤抖气泡' || '波浪' => BubbleShape.wavy,
      '闪光' || '闪光气泡' || '海胆' => BubbleShape.flash,
      '暗黑' || '暗黑气泡' => BubbleShape.gloom,
      '电波' || '电波气泡' => BubbleShape.electric,
      '自定义' || '自定义气泡' => BubbleShape.custom,
      _ => throw ArgumentError('不支持的气泡样式：$value'),
    };
  }

  TailDirection? _parseMcpTailDirection(Object? raw) {
    if (raw == null) return null;
    final value = raw.toString().trim();
    if (value.isEmpty) return null;
    return switch (value) {
      'upLeft' || '左上' => TailDirection.upLeft,
      'upRight' || '右上' => TailDirection.upRight,
      'downLeft' || '左下' => TailDirection.downLeft,
      'downRight' || '右下' => TailDirection.downRight,
      _ => throw ArgumentError('不支持的尾巴方向：$value'),
    };
  }

  TailStyle? _parseMcpTailStyle(Object? raw) {
    if (raw == null) return null;
    final value = raw.toString().trim();
    if (value.isEmpty) return null;
    for (final s in TailStyle.values) {
      if (s.name.toLowerCase() == value.toLowerCase()) return s;
    }
    return switch (value) {
      '默认' || '自动' => TailStyle.auto,
      '无' || '无尾' || '无尾巴' || '隐藏' => TailStyle.none,
      '弯尾' || '经典' || '经典弯尾' => TailStyle.curved,
      '尖尾' || '直尾' || '尖锐' => TailStyle.sharp,
      '波浪' || '波浪尾' || '颤抖尾' => TailStyle.wavy,
      '闪电' || '闪电尾' || '电波尾' => TailStyle.electric,
      '圆珠' || '圆珠尾' || '思考尾' => TailStyle.thought,
      '自定义' || '自定义尾' || '自定义尾巴' => TailStyle.custom,
      _ => throw ArgumentError('不支持的尾巴样式：$value'),
    };
  }

  ui.TextAlign? _parseMcpTextAlign(Object? raw) {
    if (raw == null) return null;
    final value = raw.toString().trim().toLowerCase();
    return switch (value) {
      'left' || '左' || '左对齐' => ui.TextAlign.left,
      'right' || '右' || '右对齐' => ui.TextAlign.right,
      'center' || '中' || '居中' => ui.TextAlign.center,
      _ => throw ArgumentError('不支持的文字对齐：$raw'),
    };
  }

  TextSizeMode? _parseMcpTextSizeMode(Object? raw) {
    if (raw == null) return null;
    final value = raw.toString().trim().toLowerCase();
    return switch (value) {
      'fit' || '自动' || '自动挡' || '自动适配' => TextSizeMode.fit,
      'fixed' || '手动' || '手动挡' || '固定' => TextSizeMode.fixed,
      _ => throw ArgumentError('不支持的字号模式：$raw'),
    };
  }

  Map<String, Object?> _serializeMcpBubble(
    BubblePlacement b,
    int pageIndex,
    int bubbleIndex,
    ImagePage page,
  ) {
    final layout = const TextLayoutService().layout(b, includeStroke: false);
    final effectiveSize = layout.effectiveFontSize;
    final overflow = layout.overflow;
    layout.dispose();
    return {
      'pageIndex': pageIndex,
      'pageId': page.pageId,
      'bubbleIndex': bubbleIndex,
      'bubbleId': b.caption.bubbleId,
      'speaker': b.caption.speaker,
      'text': b.caption.text,
      'x': double.parse(b.x.toStringAsFixed(2)),
      'y': double.parse(b.y.toStringAsFixed(2)),
      'width': double.parse(b.width.toStringAsFixed(2)),
      'height': double.parse(b.height.toStringAsFixed(2)),
      'shape': b.shape.name,
      'shapeLabel': bcsShapeName(b.shape),
      if (b.customBubbleStyleId != null)
        'customBubbleStyleId': b.customBubbleStyleId,
      'tailDirection': b.tailDirection.name,
      'tailStyle': b.tailStyle.name,
      if (b.customTailStyleId != null)
        'customTailStyleId': b.customTailStyleId,
      'tailLength': double.parse(b.tailLength.toStringAsFixed(2)),
      if (b.hasCustomTailTip) ...{
        'tailTipOffsetX': double.parse(b.tailTipOffsetX!.toStringAsFixed(3)),
        'tailTipOffsetY': double.parse(b.tailTipOffsetY!.toStringAsFixed(3)),
      },
      if (b.tailBaseAngle != null)
        'tailBaseAngle': double.parse(b.tailBaseAngle!.toStringAsFixed(4)),
      if (b.tailBend.abs() > 0.001)
        'tailBend': double.parse(b.tailBend.toStringAsFixed(3)),
      if ((b.tailWidth - TextStyleLimits.defaultTailWidth).abs() > 0.001)
        'tailWidth': double.parse(b.tailWidth.toStringAsFixed(2)),
      'fontFamily': b.fontDisplayName ?? b.fontFamily,
      'fontColor': _colorHex(b.fontColorValue),
      'fontSize': double.parse(b.fontSize.toStringAsFixed(2)),
      'effectiveFontSize': double.parse(effectiveSize.toStringAsFixed(2)),
      'overflow': overflow,
      'textSizeMode': b.textSizeMode.name,
      'lineHeight': b.lineHeight,
      'letterSpacing': b.letterSpacing,
      'strokeWidth': b.strokeWidth,
      'textStrokeWidth': b.textStrokeWidth,
      'textStrokeColor': _colorHex(b.textStrokeColorValue),
      'textAlign': b.textAlign.name,
      'fillOpacity': b.fillOpacity,
      if (b.styleId != null) 'styleId': b.styleId,
    };
  }

  Future<
      ({
        String? resolvedFamily,
        String? resolvedAssetId,
        String? resolvedDisplayName,
        String? pendingFontFamily,
        Uint8List? pendingFontBytes,
      })> _prepareMcpBubblePatchResources(Map<String, dynamic> patch) async {
    final customStyleIdRaw = patch['customBubbleStyleId']?.toString().trim();
    if (customStyleIdRaw != null && customStyleIdRaw.isNotEmpty) {
      await CustomBubbleLibrary.instance.ensureDecodedById(customStyleIdRaw);
      final combo = CustomBubbleLibrary.instance.styleFor(customStyleIdRaw);
      if (combo != null &&
          combo.supportsTail &&
          combo.resolvedDefaultTailStyle == TailStyle.custom &&
          combo.defaultCustomTailStyleId != null) {
        await CustomTailLibrary.instance
            .ensureDecodedById(combo.defaultCustomTailStyleId);
      }
    }
    final customTailIdRaw = patch['customTailStyleId']?.toString().trim();
    if (customTailIdRaw != null && customTailIdRaw.isNotEmpty) {
      await CustomTailLibrary.instance.ensureDecodedById(customTailIdRaw);
    }
    String? resolvedFamily;
    String? resolvedAssetId;
    String? resolvedDisplayName;
    String? pendingFontFamily;
    Uint8List? pendingFontBytes;
    if (patch['fontFamily'] != null &&
        patch['fontFamily'].toString().trim().isNotEmpty) {
      final rawFont = normalizeBubbleFontFamily(patch['fontFamily'].toString());
      final resolved = await FontLibrary.instance.resolve(rawFont);
      if (resolved.asset != null && !resolved.missingFont) {
        resolvedFamily = resolved.asset!.runtimeFamily;
        resolvedAssetId = resolved.asset!.id;
        resolvedDisplayName = resolved.asset!.displayName;
        if (resolved.asset!.record.source != FontSource.builtIn) {
          pendingFontFamily = resolved.asset!.runtimeFamily;
          pendingFontBytes = resolved.asset!.bytes;
        }
      } else {
        resolvedFamily = rawFont;
        resolvedAssetId = null;
        resolvedDisplayName = patch['fontFamily'].toString().trim();
      }
    }
    return (
      resolvedFamily: resolvedFamily,
      resolvedAssetId: resolvedAssetId,
      resolvedDisplayName: resolvedDisplayName,
      pendingFontFamily: pendingFontFamily,
      pendingFontBytes: pendingFontBytes,
    );
  }

  BubblePlacement _applyPreparedMcpBubblePatch(
    BubblePlacement base,
    ImagePage page,
    Map<String, dynamic> patch, {
    required String? resolvedFamily,
    required String? resolvedAssetId,
    required String? resolvedDisplayName,
  }) {
    var next = base;
    if (patch.containsKey('text') || patch.containsKey('speaker')) {
      next = next.copyWith(
        caption: next.caption.copyWith(
          text: patch['text']?.toString(),
          speaker: patch['speaker']?.toString(),
        ),
      );
    }
    final maxW = math.max(1.0, page.originalWidth.toDouble());
    final minW = math.min(36.0, maxW);
    final maxH = math.max(1.0, page.originalHeight.toDouble());
    final minH = math.min(28.0, maxH);
    final nextWidth = patch['width'] is num
        ? (patch['width'] as num).toDouble().clamp(minW, maxW)
        : next.width.clamp(minW, maxW);
    final nextHeight = patch['height'] is num
        ? (patch['height'] as num).toDouble().clamp(minH, maxH)
        : next.height.clamp(minH, maxH);
    final nextX = patch['x'] is num
        ? _safeClamp(
            (patch['x'] as num).toDouble(),
            0,
            page.originalWidth - nextWidth,
          )
        : _safeClamp(next.x, 0, page.originalWidth - nextWidth);
    final nextY = patch['y'] is num
        ? _safeClamp(
            (patch['y'] as num).toDouble(),
            0,
            page.originalHeight - nextHeight,
          )
        : _safeClamp(next.y, 0, page.originalHeight - nextHeight);

    final parsedShape = _parseMcpShape(patch['shape']);
    final customStyleIdRaw = patch['customBubbleStyleId']?.toString().trim();
    final hasCustomIdKey = patch.containsKey('customBubbleStyleId');
    final nextCustomStyleId = hasCustomIdKey
        ? (customStyleIdRaw != null && customStyleIdRaw.isNotEmpty
            ? customStyleIdRaw
            : null)
        : (parsedShape != null && parsedShape != BubbleShape.custom
            ? null
            : next.customBubbleStyleId);
    final nextShape = parsedShape ??
        (nextCustomStyleId != null && hasCustomIdKey
            ? BubbleShape.custom
            : next.shape);

    final nextMode = _parseMcpTextSizeMode(patch['textSizeMode']);
    double? nextFontSize;
    if (patch['fontSize'] is num) {
      nextFontSize = (patch['fontSize'] as num)
          .toDouble()
          .clamp(TextStyleLimits.minFontSize, TextStyleLimits.maxFontSize);
    } else if (nextMode == TextSizeMode.fit) {
      nextFontSize = TextStyleLimits.maxFontSize;
    }

    final nextTailLength = patch['tailLength'] is num
        ? (patch['tailLength'] as num).toDouble().clamp(
              TextStyleLimits.minTailLength,
              TextStyleLimits.maxTailLength,
            )
        : null;
    final resetTail = patch['resetTail'] == true;
    final parsedTailStyle = _parseMcpTailStyle(patch['tailStyle']);
    final customTailIdRaw = patch['customTailStyleId']?.toString().trim();
    final hasCustomTailIdKey = patch.containsKey('customTailStyleId');
    final nextCustomTailStyleId = resetTail
        ? null
        : hasCustomTailIdKey
            ? (customTailIdRaw != null && customTailIdRaw.isNotEmpty
                ? customTailIdRaw
                : null)
            : (parsedTailStyle != null && parsedTailStyle != TailStyle.custom
                ? null
                : next.customTailStyleId);
    final nextTailStyle = resetTail
        ? TailStyle.auto
        : (parsedTailStyle ??
            (nextCustomTailStyleId != null && hasCustomTailIdKey
                ? TailStyle.custom
                : null));
    final hasTipX = patch.containsKey('tailTipOffsetX');
    final hasTipY = patch.containsKey('tailTipOffsetY');
    final hasBaseAngle = patch.containsKey('tailBaseAngle');
    final double? nextTipX = resetTail
        ? null
        : hasTipX
            ? (patch['tailTipOffsetX'] is num
                ? (patch['tailTipOffsetX'] as num).toDouble().clamp(
                      -TextStyleLimits.maxTailTipOffset,
                      TextStyleLimits.maxTailTipOffset,
                    )
                : null)
            : next.tailTipOffsetX;
    final double? nextTipY = resetTail
        ? null
        : hasTipY
            ? (patch['tailTipOffsetY'] is num
                ? (patch['tailTipOffsetY'] as num).toDouble().clamp(
                      -TextStyleLimits.maxTailTipOffset,
                      TextStyleLimits.maxTailTipOffset,
                    )
                : null)
            : next.tailTipOffsetY;
    final double? nextBaseAngle = resetTail
        ? null
        : hasBaseAngle
            ? (patch['tailBaseAngle'] is num
                ? (patch['tailBaseAngle'] as num).toDouble()
                : null)
            : next.tailBaseAngle;
    final double? nextTailBend = resetTail
        ? TextStyleLimits.defaultTailBend
        : patch['tailBend'] is num
            ? (patch['tailBend'] as num).toDouble().clamp(
                  TextStyleLimits.minTailBend,
                  TextStyleLimits.maxTailBend,
                )
            : null;
    final double? nextTailWidth = resetTail
        ? TextStyleLimits.defaultTailWidth
        : patch['tailWidth'] is num
            ? (patch['tailWidth'] as num).toDouble().clamp(
                  TextStyleLimits.minTailWidth,
                  TextStyleLimits.maxTailWidth,
                )
            : null;

    next = next.copyWith(
      x: nextX,
      y: nextY,
      width: nextWidth,
      height: nextHeight,
      shape: nextShape,
      customBubbleStyleId: nextCustomStyleId,
      tailDirection: _parseMcpTailDirection(patch['tailDirection']),
      tailStyle: nextTailStyle,
      customTailStyleId: nextCustomTailStyleId,
      tailLength: resetTail ? TextStyleLimits.defaultTailLength : nextTailLength,
      tailTipOffsetX: nextTipX,
      tailTipOffsetY: nextTipY,
      tailBaseAngle: nextBaseAngle,
      tailBend: nextTailBend,
      tailWidth: nextTailWidth,
      hasExplicitTailLength: resetTail
          ? false
          : (patch['tailLength'] is num ? true : next.hasExplicitTailLength),
      hasExplicitTailBend: resetTail
          ? false
          : (patch['tailBend'] is num ? true : next.hasExplicitTailBend),
      hasExplicitTailWidth: resetTail
          ? false
          : (patch['tailWidth'] is num ? true : next.hasExplicitTailWidth),
      fontFamily: resolvedFamily,
      fontAssetId: resolvedFamily != null ? resolvedAssetId : next.fontAssetId,
      fontDisplayName: resolvedFamily != null
          ? resolvedDisplayName
          : next.fontDisplayName,
      fontColorValue: _parseHexColorValue(patch['fontColor']),
      fontSize: nextFontSize,
      textSizeMode: nextMode,
      lineHeight: patch['lineHeight'] is num
          ? (patch['lineHeight'] as num).toDouble().clamp(
                TextStyleLimits.minLineHeight,
                TextStyleLimits.maxLineHeight,
              )
          : null,
      letterSpacing: patch['letterSpacing'] is num
          ? (patch['letterSpacing'] as num).toDouble().clamp(
                TextStyleLimits.minLetterSpacing,
                TextStyleLimits.maxLetterSpacing,
              )
          : null,
      strokeWidth: patch['strokeWidth'] is num
          ? (patch['strokeWidth'] as num).toDouble().clamp(
                TextStyleLimits.minStrokeWidth,
                TextStyleLimits.maxStrokeWidth,
              )
          : null,
      textStrokeWidth: patch['textStrokeWidth'] is num
          ? (patch['textStrokeWidth'] as num).toDouble().clamp(
                TextStyleLimits.minStrokeWidth,
                TextStyleLimits.maxStrokeWidth,
              )
          : null,
      textStrokeColorValue: _parseHexColorValue(patch['textStrokeColor']),
      textAlign: _parseMcpTextAlign(patch['textAlign']),
      fillOpacity: patch['fillOpacity'] is num
          ? (patch['fillOpacity'] as num).toDouble().clamp(0.0, 1.0)
          : null,
    );
    return next;
  }

  Future<Map<String, dynamic>> _handleWorkspaceMcpCommand(
    String tool,
    Map<String, dynamic> args,
  ) async {
    if (!_settingsLoaded) await _settingsReady;
    if (!_projectLoaded) await _projectReady;
    if ((_loadFailed || _overwriteSaveBlocked) && tool != 'get_app_state') {
      throw StateError(
        _overwriteSaveBlockReason ?? '当前工程处于只读保护模式，已锁定写入以防止覆盖原工程',
      );
    }
    // H04: Block mutating/stateful MCP commands while UI or MCP is switching/opening a project.
    if ((_switchingProjectLocked || _processing) && tool != 'get_app_state') {
      throw StateError('当前工程正在打开或切换，请稍后重试');
    }
    _mcpCommitBefore = null;
    _mcpCommitAfter = null;
    _mcpCommitCommand = null;
    _mcpCommitCommandUndone = false;
    return _dispatchWorkspaceMcpCommand(tool, args);
  }

  Future<Map<String, dynamic>> _dispatchWorkspaceMcpCommand(
    String tool,
    Map<String, dynamic> args,
  ) async {
    switch (tool) {
      case 'get_app_state':
        final page = _page;
        return {
          'screen': 'workspace',
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'loadFailed': _loadFailed,
          'overwriteSaveBlocked': _overwriteSaveBlocked,
          'overwriteSaveBlockReason': _overwriteSaveBlockReason,
          'readOnlyProtected': _isReadOnlyProtected,
          'pageCount': _pages.length,
          'selectedPageIndex': _pages.isEmpty ? -1 : _selectedPage,
          'selectedPageId': page?.pageId,
          'selectedBubbleIndex':
              page == null || page.placements.isEmpty ? -1 : _selectedBubble,
          'selectedBubbleId': _bubble?.caption.bubbleId,
          'dirty': _dirty,
          'switching': _switchingProjectLocked,
          'undoDepth': _undoStack.length,
          'redoDepth': _redoStack.length,
          'customBubbleCount': CustomBubbleLibrary.instance.styles.length,
          'customTailCount': CustomTailLibrary.instance.styles.length,
          'summary': '工作区「$_projectName」共 ${_pages.length} 页',
        };

      case 'rename_project':
        final nextName = args['name']?.toString().trim() ?? '';
        if (nextName.isEmpty) throw ArgumentError('新工程名不能为空');
        setState(() {
          _projectName = nextName;
          _editRevision++;
          _dirty = true;
          // M8-08: Remember that this empty project has pending persistable
          // metadata so retry autosave/Ctrl+S/save_project never silently skip
          // if the very first empty-project rename save fails on disk.
          _allowEmptyProjectPersist = true;
        });
        _saveStatusRevision.value++;
        await _persistLocalProject(
          includeManifest: true,
          allowEmpty: true,
        );
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'summary': '已将当前工程重命名为「$_projectName」',
        };

      case 'save_project':
        _finishEdit();
        await _persistLocalProject(
          includeManifest: true,
          recordHistory: true,
          allowEmpty: _canPersistEmptyProject,
        );
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'pageCount': _pages.length,
          'summary': '已保存工程「$_projectName」到本地',
        };

      case 'list_pages':
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'selectedPageIndex': _pages.isEmpty ? -1 : _selectedPage,
          'count': _pages.length,
          'pages': [
            for (var i = 0; i < _pages.length; i++)
              {
                'pageIndex': i,
                'pageId': _pages[i].pageId,
                'name': _pages[i].name,
                'width': _pages[i].originalWidth,
                'height': _pages[i].originalHeight,
                'bubbleCount': _pages[i].placements.length,
                'stickerCount': _pages[i].placedImages.length,
                'approved': _pages[i].approved,
                'captionPreview': _pages[i]
                    .placements
                    .take(3)
                    .map((b) => b.caption.text)
                    .join(' / '),
              },
          ],
          'summary': '工程「$_projectName」共 ${_pages.length} 张图片',
        };

      case 'import_images':
      case 'insert_images':
        final rawFiles = args['files'];
        if (rawFiles is! List || rawFiles.isEmpty) {
          throw ArgumentError('缺少有效的图片文件数据');
        }
        final opened = <OpenedBinaryFile>[];
        for (final item in rawFiles.whereType<Map>()) {
          final b64 = item['base64']?.toString() ?? '';
          opened.add(
            OpenedBinaryFile(
              name: item['name']?.toString() ?? 'image.png',
              bytes: base64Decode(b64),
              path: item['path']?.toString(),
            ),
          );
        }
        final importEpoch = _projectSessionEpoch;
        final decoded = await _decodePickedImages(
          opened,
          targetPageCount: _pages.length + opened.length,
        );
        if (!mounted ||
            _projectSessionEpoch != importEpoch ||
            _switchingProjectLocked ||
            _processing ||
            _isReadOnlyProtected) {
          _disposePages(decoded.pages);
          throw StateError('工作区已关闭、切换或进入只读保护，导入图片已取消');
        }
        if (decoded.pages.isEmpty) {
          throw StateError('无法解析传入的图片文件（${decoded.failed.join(', ')}）');
        }
        final incoming = decoded.pages;
        if (args['naturalSort'] == true) {
          incoming.sort((a, b) => compareNaturalNames(a.name, b.name));
        }
        final isInsert = tool == 'insert_images';
        final insertAt = isInsert
            ? ((args['index'] as num?)?.toInt() ?? _pages.length)
                .clamp(0, _pages.length)
            : _pages.length;
        final selectedPageId = incoming.first.pageId;
        final prevFirstId = _pages.isEmpty ? null : _pages.first.pageId;
        _clearActiveSourceImage();
        _finishEdit();
        _remember(label: isInsert ? 'AI: 插入图片' : 'AI: 导入图片');
        setState(() {
          final merged = isInsert
              ? insertImagePages(_pages, incoming, insertAt: insertAt)
              : mergeImagePages(_pages, incoming, replace: false);
          _pages
            ..clear()
            ..addAll(merged);
          _selectedPage =
              _pages.indexWhere((p) => p.pageId == selectedPageId).clamp(0, _pages.length - 1);
          _selectedBubble = 0;
          _selectedImage = 0;
          _canvasSelection = _CanvasSelection.none;
          _selectionVisible = false;
          _hadPersistedPages = true;
          _isDemoProject = false;
          _structureDirty = true;
          _commitMcpMutation();
        });
        unawaited(_loadSelectedPageSource());
        if (prevFirstId == null || _pages.first.pageId != prevFirstId) {
          await _refreshProjectThumbnail();
        }
        await _persistLocalProject(includeManifest: true, recordHistory: true);
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'addedCount': incoming.length,
          'failed': decoded.failed,
          'insertIndex': insertAt,
          'totalPages': _pages.length,
          'addedPageIds': [for (final p in incoming) p.pageId],
          'summary': isInsert
              ? '在第 ${insertAt + 1} 位插入了 ${incoming.length} 张图片（共 ${_pages.length} 张）'
              : '批量导入了 ${incoming.length} 张图片（共 ${_pages.length} 张）',
        };

      case 'replace_page_image':
        final replaceEpoch = _projectSessionEpoch;
        final idx = _resolveMcpPageIndex(args);
        final targetPageId = _pages[idx].pageId;
        final file = args['file'];
        if (file is! Map) throw ArgumentError('缺少替换图片文件载荷');
        final opened = OpenedBinaryFile(
          name: file['name']?.toString() ?? 'replaced.png',
          bytes: base64Decode(file['base64']?.toString() ?? ''),
          path: file['path']?.toString(),
        );
        final decoded = await _decodePickedImages(
          [opened],
          targetPageCount: _pages.length,
        );
        if (!mounted ||
            _projectSessionEpoch != replaceEpoch ||
            _switchingProjectLocked ||
            _processing ||
            _isReadOnlyProtected) {
          _disposePages(decoded.pages);
          throw StateError('工作区已关闭、切换或进入只读保护，替换图片已取消');
        }
        if (decoded.pages.isEmpty) {
          throw StateError('无法解析替换图片：${opened.name}');
        }
        final replacement = decoded.pages.first;
        final liveIdx = _pages.indexWhere((p) => p.pageId == targetPageId);
        if (liveIdx < 0) {
          replacement.dispose();
          throw StateError('目标图片已不存在，替换已取消');
        }
        final keepAnnotations = args['keepAnnotations'] != false;
        final oldPage = _pages[liveIdx];
        final removedBubbleIds = keepAnnotations
            ? const <String>{}
            : oldPage.placements.map((b) => b.caption.bubbleId).toSet();
        _clearActiveSourceImage();
        _finishEdit();
        _remember(label: 'AI: 替换图片');
        setState(() {
          final updated = replaceImagePageAt(
            _pages,
            liveIdx,
            replacement,
            keepAnnotations: keepAnnotations,
          );
          _pages
            ..clear()
            ..addAll(updated);
          if (removedBubbleIds.isNotEmpty) {
            _multiSelected.removeAll(removedBubbleIds);
            for (final id in removedBubbleIds) {
              _recordBubbleRemoved(id);
            }
          }
          _cancelActiveDrag();
          _selectedPage = liveIdx.clamp(0, _pages.length - 1);
          _selectedBubble = 0;
          _selectedImage = 0;
          _canvasSelection = _CanvasSelection.none;
          _selectionVisible = false;
          _hadPersistedPages = true;
          _isDemoProject = false;
          _structureDirty = true;
          _commitMcpMutation();
        });
        _disposePagesSafely([oldPage]);
        unawaited(_loadSelectedPageSource());
        if (liveIdx == 0) await _refreshProjectThumbnail();
        await _persistLocalProject(includeManifest: true, recordHistory: true);
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'pageIndex': liveIdx,
          'pageId': _pages[liveIdx].pageId,
          'name': _pages[liveIdx].name,
          'width': _pages[liveIdx].originalWidth,
          'height': _pages[liveIdx].originalHeight,
          'keepAnnotations': keepAnnotations,
          'bubbleCount': _pages[liveIdx].placements.length,
          'summary':
              '已替换第 ${liveIdx + 1} 张原图为「${_pages[liveIdx].name}」（${keepAnnotations ? '保留字幕' : '已清空字幕'}）',
        };

      case 'reorder_pages':
        if (_pages.length < 2) {
          return {
            'projectId': _activeProjectId,
            'projectName': _projectName,
            'pageOrder': [for (final p in _pages) p.pageId],
            'summary': '当前页数不足 2 页，无需调整顺序',
          };
        }
        final activePageId = _page?.pageId;
        late List<ImagePage> nextPages;
        if (args['pageIds'] is List) {
          final ids = (args['pageIds'] as List).map((e) => e.toString()).toList();
          if (ids.length != _pages.length || ids.toSet().length != _pages.length) {
            throw ArgumentError('pageIds 必须包含当前工程全部 ${_pages.length} 个唯一 pageId');
          }
          final byId = {for (final p in _pages) p.pageId: p};
          nextPages = [
            for (final id in ids)
              byId[id] ?? (throw ArgumentError('未知 pageId：$id')),
          ];
        } else if (args['orderIndices'] is List) {
          final indices = (args['orderIndices'] as List)
              .map((e) => (e as num).toInt())
              .toList();
          if (indices.length != _pages.length ||
              indices.toSet().length != _pages.length ||
              indices.any((i) => i < 0 || i >= _pages.length)) {
            throw ArgumentError(
                'orderIndices 必须是 0..${_pages.length - 1} 的完整排列');
          }
          nextPages = [for (final i in indices) _pages[i]];
        } else if (args['fromIndex'] is num && args['toIndex'] is num) {
          final from = (args['fromIndex'] as num).toInt();
          final to = (args['toIndex'] as num).toInt();
          if (from < 0 ||
              from >= _pages.length ||
              to < 0 ||
              to >= _pages.length) {
            throw RangeError('fromIndex/toIndex 超出页面范围 0..${_pages.length - 1}');
          }
          nextPages = List<ImagePage>.of(_pages);
          final moved = nextPages.removeAt(from);
          nextPages.insert(to, moved);
        } else {
          throw ArgumentError('请提供 pageIds、orderIndices 或 fromIndex+toIndex');
        }
        final prevFirstId = _pages.first.pageId;
        _finishEdit();
        _remember(label: 'AI: 调整图片顺序');
        setState(() {
          for (var i = 0; i < nextPages.length; i++) {
            nextPages[i].orderRank = i;
          }
          _pages
            ..clear()
            ..addAll(nextPages);
          if (activePageId != null) {
            final idx = _pages.indexWhere((p) => p.pageId == activePageId);
            if (idx >= 0) _selectedPage = idx;
          }
          _structureDirty = true;
          _commitMcpMutation();
        });
        if (_pages.first.pageId != prevFirstId) {
          await _refreshProjectThumbnail();
        }
        await _persistLocalProject(includeManifest: true, recordHistory: true);
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'pageOrder': [
            for (var i = 0; i < _pages.length; i++)
              {'pageIndex': i, 'pageId': _pages[i].pageId, 'name': _pages[i].name},
          ],
          'summary': '已重新排序 ${_pages.length} 张图片页面',
        };

      case 'delete_page':
        final idx = _resolveMcpPageIndex(args, required: true);
        final removedPage = _pages[idx];
        final removedBubbleIds =
            removedPage.placements.map((b) => b.caption.bubbleId).toSet();
        _clearActiveSourceImage();
        _finishEdit();
        _remember(label: 'AI: 删除图片');
        final removal =
            removeImagePageAt(_pages, idx, selectedPage: _selectedPage);
        setState(() {
          _pages
            ..clear()
            ..addAll(removal.pages);
          if (removedBubbleIds.isNotEmpty) {
            _multiSelected.removeAll(removedBubbleIds);
            for (final id in removedBubbleIds) {
              _recordBubbleRemoved(id);
            }
          }
          _cancelActiveDrag();
          _selectedPage = removal.nextSelectedPage;
          _selectedBubble = 0;
          _selectedImage = 0;
          _canvasSelection = _CanvasSelection.none;
          _selectionVisible = false;
          _tailEditMode = false;
          _structureDirty = true;
          _commitMcpMutation();
        });
        _disposePagesSafely([removedPage]);
        unawaited(_loadSelectedPageSource());
        if (idx == 0 || _pages.isEmpty) await _refreshProjectThumbnail();
        await _persistLocalProject(
          includeManifest: true,
          recordHistory: true,
          allowEmpty: _hadPersistedPages,
        );
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'deletedPageId': removedPage.pageId,
          'deletedName': removedPage.name,
          'remainingPages': _pages.length,
          'summary': '已删除第 ${idx + 1} 张图片「${removedPage.name}」，剩余 ${_pages.length} 张',
        };

      case 'select_page':
        final idx = _resolveMcpPageIndex(args, required: true);
        _selectPage(idx);
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'selectedPageIndex': _selectedPage,
          'pageId': _pages[_selectedPage].pageId,
          'name': _pages[_selectedPage].name,
          'summary': '已切换到第 ${_selectedPage + 1} 张图片「${_pages[_selectedPage].name}」',
        };

      case 'set_page_approved':
        final idx = _resolveMcpPageIndex(args);
        final approved = args['approved'] == true;
        _finishEdit();
        _remember(label: approved ? 'AI: 标记已核对' : 'AI: 取消已核对');
        setState(() {
          _pages[idx].approved = approved;
          _commitMcpMutation();
        });
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'pageIndex': idx,
          'pageId': _pages[idx].pageId,
          'approved': approved,
          'summary': '已将第 ${idx + 1} 页标记为${approved ? '已核对' : '待核对'}',
        };

      case 'render_page_preview':
        final idx = _resolveMcpPageIndex(args);
        final pageSnapshot =
            DocumentPage.capture(_pages[idx], _documentAssets).toPage();
        FrozenCustomStyleSnapshot? previewFrozenStyles;
        try {
          if (pageSnapshot.placements.isNotEmpty) {
            await FontLibrary.instance.ensureFallbackFontsLoaded();
          }
          previewFrozenStyles = await FrozenCustomStyleSnapshot.capture(
            [pageSnapshot],
            fallbackBubbles: _sessionCustomBubbles,
            fallbackTails: _sessionCustomTails,
          );
          final rendered = await renderPageForExport(
            pageSnapshot,
            idx,
            frozenStyles: previewFrozenStyles,
            strictFonts: args['allowFontFallback'] != true,
          );
          return {
            'projectId': _activeProjectId,
            'projectName': _projectName,
            'pageIndex': idx,
            'pageId': pageSnapshot.pageId,
            'fileName': rendered.fileName,
            'width': pageSnapshot.originalWidth,
            'height': pageSnapshot.originalHeight,
            'sizeBytes': rendered.bytes.length,
            'pngBase64': base64Encode(rendered.bytes),
            if (rendered.fontWarnings.isNotEmpty)
              'fontWarnings': rendered.fontWarnings,
            'hasFontWarnings': rendered.fontWarnings.isNotEmpty,
            'summary':
                '已渲染第 ${idx + 1} 页预览图（${pageSnapshot.originalWidth}×${pageSnapshot.originalHeight}）',
          };
        } finally {
          previewFrozenStyles?.dispose();
          pageSnapshot.dispose();
        }

      case 'export_bcs_script':
        final version = (args['version'] as num?)?.toInt() == 2 ? 2 : 3;
        final script = buildBcsScript(_pages, version: version);
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'version': version,
          'pageCount': _pages.length,
          'bubbleCount':
              _pages.fold<int>(0, (sum, p) => sum + p.placements.length),
          'script': script,
          'summary': '已导出 BCS v$version 脚本（共 ${_pages.length} 页）',
        };

      case 'import_bcs_script':
        final scriptText = args['script']?.toString() ?? '';
        if (scriptText.trim().isEmpty) throw ArgumentError('script 内容不能为空');
        if (_pages.isEmpty) {
          throw StateError('当前工程还没有导入图片，请先导入图片再导入字幕脚本。');
        }
        final parsed = parseCaptionScript(scriptText);
        final blocking = validateScriptForPages(parsed, _pages);
        if (blocking.isNotEmpty) {
          throw FormatException('BCS 脚本校验失败：\n${blocking.join('\n')}');
        }
        final existingById = {
          for (final p in _pages)
            for (final b in p.placements)
              if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId: b,
        };
        final options = ScriptImportOptions(
          text: args['applyText'] != false,
          style: args['applyStyle'] != false,
          geometry: args['applyGeometry'] != false,
        );
        final baseline = parseCaptionScript(buildBcsScript(_pages));
        final globalBaselineById = {
          for (final sec in baseline.sections)
            for (final cap in sec.captions)
              if (cap.bubbleId.isNotEmpty) cap.bubbleId: cap,
        };
        final globalIncomingIds = {
          for (final sec in parsed.sections)
            for (final cap in sec.captions)
              if (cap.bubbleId.isNotEmpty) cap.bubbleId,
        };
        // F02 & H01: Always call unconditional `_finishEdit()` BEFORE capturing
        // candidates so any open debounced text undo group is closed cleanly.
        _finishEdit();
        final candidates = _captureDocument().toPages();
        final beforeFlat = _pages.expand((p) => p.placements).toList();
        try {
          for (var pageIndex = 0; pageIndex < candidates.length; pageIndex++) {
            final page = candidates[pageIndex];
            final incoming = parsed.sections[pageIndex].captions;
            final generated = _engine.arrange(
              incoming,
              imageWidth: page.originalWidth,
              imageHeight: page.originalHeight,
              defaultTextSizeMode: _settings.defaultTextSizeMode,
              defaultManualFontSize: _settings.defaultManualFontSize,
            );
            final oldPlacements = page.placements;
            final placements = mergeScriptPlacements(
              oldPlacements,
              generated,
              pageIndex < baseline.sections.length
                  ? baseline.sections[pageIndex].captions
                  : const [],
              options: options,
              scriptVersion: parsed.version,
              globalCurrentById: existingById,
              globalBaselineById: globalBaselineById,
              globalIncomingIds: globalIncomingIds,
            );
            page
              ..captions = placements.map((b) => b.caption).toList()
              ..placements = placements
              ..approved = false;
            _syncPlacedImagesForMergedBubbles(page, oldPlacements, placements);
          }
          // M9-02 (Round 11): Never allow newly introduced script bubbles to
          // reuse retired/reserved bubble IDs from deleted/replaced pages.
          _ensureBubbleIds(
            candidates,
            allowedExistingIds: existingById.keys.toSet(),
          );
          final merged = mergeLinkedStyleChanges(
            beforeFlat,
            candidates.expand((p) => p.placements).toList(),
            applyStyle: options.style,
          );
          var offset = 0;
          for (final page in candidates) {
            final count = page.placements.length;
            page.placements = merged.sublist(offset, offset + count);
            page.captions = page.placements.map((b) => b.caption).toList();
            offset += count;
          }
          final policyErrors = _validateCandidateAiBubblePolicy(
            candidates,
            existingById: existingById,
            incomingIds: globalIncomingIds,
            applyStyle: options.style,
          );
          if (policyErrors.isNotEmpty) {
            throw FormatException('违反用户 AI 气泡白名单：\n${policyErrors.join('\n')}');
          }
        } catch (error) {
          _disposePages(candidates);
          rethrow;
        }
        final importEpoch = _projectSessionEpoch;
        final importStartRevision = _editRevision;
        final extraFontBytes = <String, Uint8List>{};
        try {
          await _resolveFontsOnCandidatePages(candidates, extraFontBytes);
          final customIds = <String>{
            for (final p in candidates)
              for (final b in p.placements)
                if (b.customBubbleStyleId?.isNotEmpty == true)
                  b.customBubbleStyleId!,
          };
          if (customIds.isNotEmpty) {
            await CustomBubbleLibrary.instance.ensureDecodedIds(customIds);
          }
          final customTailIds = <String>{
            for (final p in candidates)
              for (final b in p.placements) ...[
                if (b.customTailStyleId?.isNotEmpty == true)
                  b.customTailStyleId!,
                if (b.shape == BubbleShape.custom &&
                    b.customBubbleStyleId?.isNotEmpty == true)
                  if (CustomBubbleLibrary.instance
                          .styleFor(b.customBubbleStyleId)
                          ?.defaultCustomTailStyleId
                      case final tid?)
                    if (tid.isNotEmpty) tid,
              ],
          };
          if (customTailIds.isNotEmpty) {
            await CustomTailLibrary.instance.ensureDecodedIds(customTailIds);
          }
          if (!mounted ||
              _projectSessionEpoch != importEpoch ||
              _switchingProjectLocked ||
              _processing ||
              _isReadOnlyProtected) {
            throw StateError('导入脚本期间工程状态发生并发变更，已中止以避免覆盖人工修改');
          }
          // F02 & H01: Unconditionally flush any debounced input & close any
          // open text undo group BEFORE checking `_editRevision`!
          _finishEdit();
          if (_editRevision != importStartRevision) {
            throw StateError('导入脚本期间工程状态发生并发变更，已中止以避免覆盖人工修改');
          }
          // M13: Re-validate against LIVE AI bubble policy right before commit
          // so policy tightened via dialog during font lookup is enforced.
          final livePolicyErrors = _validateCandidateAiBubblePolicy(
            candidates,
            existingById: existingById,
            incomingIds: globalIncomingIds,
            applyStyle: options.style,
          );
          if (livePolicyErrors.isNotEmpty) {
            throw FormatException('违反用户最新 AI 气泡白名单：\n${livePolicyErrors.join('\n')}');
          }
        } catch (_) {
          _disposePages(candidates);
          rethrow;
        }
        final oldPages = List<ImagePage>.of(_pages);
        final oldIds = <String>{
          for (final p in oldPages)
            for (final b in p.placements)
              if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId,
        };
        final nextIds = <String>{
          for (final p in candidates)
            for (final b in p.placements)
              if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId,
        };
        _remember(label: 'AI: 导入字幕脚本');
        setState(() {
          for (final id in oldIds.difference(nextIds)) {
            _recordBubbleRemoved(id);
          }
          _cancelActiveDrag();
          if (extraFontBytes.isNotEmpty) {
            _fontBytes.addAll(extraFontBytes);
            for (final fam in extraFontBytes.keys) {
              if (!_importedFonts.contains(fam)) _importedFonts.add(fam);
            }
            _structureDirty = true;
          }
          _pages
            ..clear()
            ..addAll(candidates);
          _pruneMultiSelected();
          _selectedBubble = 0;
          _selectionVisible = false;
          _canvasSelection = _CanvasSelection.none;
          _tailEditMode = false;
          _commitMcpMutation();
        });
        _disposePagesSafely(oldPages);
        final totalBubbles =
            _pages.fold<int>(0, (sum, p) => sum + p.placements.length);
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'pageCount': _pages.length,
          'bubbleCount': totalBubbles,
          'warnings': parsed.warnings,
          'summary': '已导入并应用 BCS 脚本（${_pages.length} 页 / 共 $totalBubbles 个气泡）',
        };

      case 'list_bubbles':
        final allPages = args['allPages'] == true;
        final pageIndices = allPages
            ? [for (var i = 0; i < _pages.length; i++) i]
            : [_resolveMcpPageIndex(args)];
        final bubbles = <Map<String, Object?>>[];
        for (final pIdx in pageIndices) {
          final page = _pages[pIdx];
          for (var bIdx = 0; bIdx < page.placements.length; bIdx++) {
            bubbles.add(
              _serializeMcpBubble(page.placements[bIdx], pIdx, bIdx, page),
            );
          }
        }
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'count': bubbles.length,
          'bubbles': bubbles,
          'summary': '查询到 ${bubbles.length} 个气泡',
        };

      case 'add_bubble':
        final pIdx = _resolveMcpPageIndex(args);
        final page = _pages[pIdx];
        final requestedId = args['bubbleId']?.toString().trim() ?? '';
        var reservedExplicitId = false;
        if (requestedId.isNotEmpty) {
          final exists = _pages.any(
            (p) => p.placements.any((b) => b.caption.bubbleId == requestedId),
          );
          if (exists || _reservedSessionBubbleIds.contains(requestedId)) {
            throw ArgumentError('气泡 ID 已存在：$requestedId');
          }
          // L8-02 & M7-01: Never allow explicit reuse of a bubble ID that was
          // already deleted in this session (prevents stale dialog/pin aliasing).
          if (_retiredSessionBubbleIds.contains(requestedId)) {
            throw ArgumentError('气泡 ID 已在当前会话中删除，不可复用：$requestedId');
          }
          // M9-02: Reserve explicit ID across async resource prep so concurrent
          // UI `_addBubble` / `_duplicateBubble` can never allocate the same ID!
          _reservedSessionBubbleIds.add(requestedId);
          reservedExplicitId = true;
        }
        try {
          final addEpoch = _projectSessionEpoch;
          final prepared = await _prepareMcpBubblePatchResources(args);
          if (!mounted ||
              _projectSessionEpoch != addEpoch ||
              _switchingProjectLocked ||
              _processing ||
              _isReadOnlyProtected ||
              pIdx >= _pages.length ||
              !identical(_pages[pIdx], page)) {
            throw StateError('工作区状态已变更，新增气泡已取消');
          }
          if (requestedId.isNotEmpty) {
            final nowExists = _pages.any(
              (p) => p.placements.any((b) => b.caption.bubbleId == requestedId),
            );
            if (nowExists) {
              throw ArgumentError('气泡 ID 已存在：$requestedId');
            }
            if (_retiredSessionBubbleIds.contains(requestedId)) {
              throw ArgumentError('气泡 ID 已在当前会话中删除，不可复用：$requestedId');
            }
          }
          final bubbleId =
              requestedId.isNotEmpty ? requestedId : _nextUniqueBubbleId(page);
          final defaultW =
              math.min(page.originalWidth * .40, math.max(180.0, page.originalWidth * .32));
          final defaultH =
              math.min(page.originalHeight * .22, math.max(100.0, page.originalHeight * .16));
          final base = BubblePlacement(
            caption: CaptionLine(
              speaker: args['speaker']?.toString() ?? '',
              text: args['text']?.toString() ?? '',
              bubbleId: bubbleId,
            ),
            x: (page.originalWidth - defaultW) / 2,
            y: (page.originalHeight - defaultH) / 2,
            width: defaultW,
            height: defaultH,
            textSizeMode: _settings.defaultTextSizeMode,
            fontSize: _settings.defaultTextSizeMode == TextSizeMode.fit
                ? TextStyleLimits.maxFontSize
                : _settings.defaultManualFontSize,
          );
          final created = _applyPreparedMcpBubblePatch(
            base,
            page,
            args,
            resolvedFamily: prepared.resolvedFamily,
            resolvedAssetId: prepared.resolvedAssetId,
            resolvedDisplayName: prepared.resolvedDisplayName,
          );
          final policyErrors = _settings.aiBubblePolicy.validateBubbles(
            [
              (
                shape: created.shape,
                customStyleId: created.customBubbleStyleId,
                label: '新增气泡',
              ),
            ],
            CustomBubbleLibrary.instance.styles,
          );
          if (policyErrors.isNotEmpty) {
            throw StateError(policyErrors.first);
          }
          final pageChanged = _selectedPage != pIdx;
          _finishEdit();
          _remember(label: 'AI: 新增气泡');
          setState(() {
            if (prepared.pendingFontFamily != null &&
                prepared.pendingFontBytes != null) {
              _fontBytes[prepared.pendingFontFamily!] =
                  prepared.pendingFontBytes!;
              if (!_importedFonts.contains(prepared.pendingFontFamily!)) {
                _importedFonts.add(prepared.pendingFontFamily!);
              }
              _structureDirty = true;
            }
            page.placements.add(created);
            page.captions.add(created.caption);
            page.approved = false;
            _cancelActiveDrag();
            _selectedPage = pIdx;
            _selectedBubble = page.placements.length - 1;
            _canvasSelection = _CanvasSelection.bubble;
            _selectionVisible = true;
            if (_tailEditMode) {
              _tailEditMode = false;
              _tailEditModeEpoch++;
            }
            _commitMcpMutation();
          });
          if (pageChanged) unawaited(_loadSelectedPageSource());
          return {
            'projectId': _activeProjectId,
            'projectName': _projectName,
            'bubble': _serializeMcpBubble(
              created,
              pIdx,
              page.placements.length - 1,
              page,
            ),
            'summary':
                '在第 ${pIdx + 1} 页新增气泡「${created.caption.text.replaceAll('\n', ' ').trim()}」',
          };
        } finally {
          if (reservedExplicitId) {
            _reservedSessionBubbleIds.remove(requestedId);
          }
        }

      case 'update_bubble':
        final (pIdx, bIdx) = _findMcpBubble(args);
        final page = _pages[pIdx];
        final originalId = page.placements[bIdx].caption.bubbleId;
        final updateEpoch = _projectSessionEpoch;
        final prepared = await _prepareMcpBubblePatchResources(args);
        if (!mounted ||
            _projectSessionEpoch != updateEpoch ||
            _switchingProjectLocked ||
            _processing ||
            _isReadOnlyProtected ||
            pIdx >= _pages.length ||
            !identical(_pages[pIdx], page)) {
          throw StateError('工作区状态已变更，修改气泡已取消');
        }
        final liveBIdx =
            page.placements.indexWhere((b) => b.caption.bubbleId == originalId);
        if (liveBIdx < 0) {
          throw StateError('工作区状态已变更，目标气泡已不存在');
        }
        // Re-read the live placement right before synchronous commit so manual
        // edits on unpatched fields made during async font lookup survive (D18).
        final liveOriginal = page.placements[liveBIdx];
        var updated = _applyPreparedMcpBubblePatch(
          liveOriginal,
          page,
          args,
          resolvedFamily: prepared.resolvedFamily,
          resolvedAssetId: prepared.resolvedAssetId,
          resolvedDisplayName: prepared.resolvedDisplayName,
        );
        if (updated.styleId != null &&
            liveOriginal.styleId == updated.styleId &&
            _textStyleKey(liveOriginal) != _textStyleKey(updated)) {
          // Detach linked styleId if MCP modifies typography individually so
          // mergeLinkedStyleChanges never rejects subsequent script imports.
          updated = updated.copyWith(styleId: null);
        }
        if (args.containsKey('shape') ||
            args.containsKey('customBubbleStyleId')) {
          final policyErrors = _settings.aiBubblePolicy.validateBubbles(
            [
              (
                shape: updated.shape,
                customStyleId: updated.customBubbleStyleId,
                label: '气泡 ${updated.caption.bubbleId}',
              ),
            ],
            CustomBubbleLibrary.instance.styles,
          );
          if (policyErrors.isNotEmpty) {
            throw StateError(policyErrors.first);
          }
        }
        final pageChanged = _selectedPage != pIdx;
        _finishEdit();
        _remember(label: 'AI: 修改气泡');
        setState(() {
          if (prepared.pendingFontFamily != null &&
              prepared.pendingFontBytes != null) {
            _fontBytes[prepared.pendingFontFamily!] =
                prepared.pendingFontBytes!;
            if (!_importedFonts.contains(prepared.pendingFontFamily!)) {
              _importedFonts.add(prepared.pendingFontFamily!);
            }
            _structureDirty = true;
          }
          page.placements[liveBIdx] = updated;
          page.captions[liveBIdx] = updated.caption;
          _syncBoundImagesForBubbleChange(page, liveOriginal, updated);
          page.approved = false;
          _cancelActiveDrag();
          _selectedPage = pIdx;
          _selectedBubble = liveBIdx;
          _canvasSelection = _CanvasSelection.bubble;
          _selectionVisible = true;
          if (_tailEditMode && !_bubbleHasVisibleTail(updated)) {
            _tailEditMode = false;
            _tailEditModeEpoch++;
          }
          _commitMcpMutation();
        });
        if (pageChanged) unawaited(_loadSelectedPageSource());
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'bubble': _serializeMcpBubble(updated, pIdx, liveBIdx, page),
          'summary': '已修改第 ${pIdx + 1} 页气泡 ${updated.caption.bubbleId}',
        };

      case 'batch_update_bubbles':
        final rawPatch = args['patch'];
        if (rawPatch is! Map) throw ArgumentError('缺少 patch 对象');
        final patch = Map<String, dynamic>.from(rawPatch);
        final targetIds = args['bubbleIds'] is List
            ? (args['bubbleIds'] as List).map((e) => e.toString()).toSet()
            : null;
        final allPages = args['allPages'] == true || targetIds != null;
        // R10 & F15: Pin project epoch, target page IDs, AND exact target
        // bubble IDs per page BEFORE awaiting async font resolution so
        // concurrent bubbles duplicated/added during preparation stay untouched.
        final batchEpoch = _projectSessionEpoch;
        final initialTargetPages = allPages
            ? List<ImagePage>.of(_pages)
            : [_pages[_resolveMcpPageIndex(args)]];
        final pinnedPageIds = [for (final p in initialTargetPages) p.pageId];
        final pinnedBubbleIdsByPage = <String, Set<String>>{
          for (final p in initialTargetPages)
            p.pageId: {
              for (final b in p.placements)
                if (b.caption.bubbleId.isNotEmpty &&
                    (targetIds == null ||
                        targetIds.contains(b.caption.bubbleId)))
                  b.caption.bubbleId,
            },
        };
        final prepared = await _prepareMcpBubblePatchResources(patch);
        if (!mounted ||
            _projectSessionEpoch != batchEpoch ||
            _switchingProjectLocked ||
            _processing ||
            _isReadOnlyProtected) {
          throw StateError('工作区已关闭、切换或进入只读保护，批量修改已取消');
        }
        final pagesById = {for (final p in _pages) p.pageId: p};
        final targetPages = [
          for (final pid in pinnedPageIds)
            if (pagesById[pid] case final page?) page,
        ];
        // Compute all updates synchronously against the current live placements
        // after async resource preparation (fixing D18 & D19 & R10 & F15).
        final updates =
            <({ImagePage page, int bIdx, BubblePlacement previous, BubblePlacement next})>[];
        for (final page in targetPages) {
          final allowedBubbleIds = pinnedBubbleIdsByPage[page.pageId];
          if (allowedBubbleIds == null || allowedBubbleIds.isEmpty) continue;
          for (var bIdx = 0; bIdx < page.placements.length; bIdx++) {
            final current = page.placements[bIdx];
            if (!allowedBubbleIds.contains(current.caption.bubbleId)) {
              continue;
            }
            var next = _applyPreparedMcpBubblePatch(
              current,
              page,
              patch,
              resolvedFamily: prepared.resolvedFamily,
              resolvedAssetId: prepared.resolvedAssetId,
              resolvedDisplayName: prepared.resolvedDisplayName,
            );
            if (next.styleId != null &&
                current.styleId == next.styleId &&
                _textStyleKey(current) != _textStyleKey(next)) {
              next = next.copyWith(styleId: null);
            }
            updates.add((
              page: page,
              bIdx: bIdx,
              previous: current,
              next: next,
            ));
          }
        }
        if (updates.isEmpty) {
          return {
            'projectId': _activeProjectId,
            'projectName': _projectName,
            'updatedCount': 0,
            'summary': '未匹配到需要批量修改的气泡',
          };
        }
        if (patch.containsKey('shape') ||
            patch.containsKey('customBubbleStyleId')) {
          final policyErrors = _settings.aiBubblePolicy.validateBubbles(
            [
              for (final item in updates)
                (
                  shape: item.next.shape,
                  customStyleId: item.next.customBubbleStyleId,
                  label: '气泡 ${item.next.caption.bubbleId}',
                ),
            ],
            CustomBubbleLibrary.instance.styles,
          );
          if (policyErrors.isNotEmpty) {
            throw StateError(policyErrors.first);
          }
        }
        _finishEdit();
        _remember(label: 'AI: 批量修改气泡');
        var actualUpdated = 0;
        setState(() {
          if (prepared.pendingFontFamily != null &&
              prepared.pendingFontBytes != null) {
            _fontBytes[prepared.pendingFontFamily!] =
                prepared.pendingFontBytes!;
            if (!_importedFonts.contains(prepared.pendingFontFamily!)) {
              _importedFonts.add(prepared.pendingFontFamily!);
            }
            _structureDirty = true;
          }
          for (final item in updates) {
            item.page.placements[item.bIdx] = item.next;
            item.page.captions[item.bIdx] = item.next.caption;
            _syncBoundImagesForBubbleChange(item.page, item.previous, item.next);
            item.page.approved = false;
            actualUpdated++;
          }
          _cancelActiveDrag();
          if (_tailEditMode && !_bubbleHasVisibleTail(_bubble)) {
            _tailEditMode = false;
            _tailEditModeEpoch++;
          }
          _commitMcpMutation();
        });
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'updatedCount': actualUpdated,
          'summary': '已批量修改 $actualUpdated 个气泡属性',
        };

      case 'delete_bubble':
        final (pIdx, bIdx) = _findMcpBubble(args);
        final page = _pages[pIdx];
        final removed = page.placements[bIdx];
        _finishEdit();
        _remember(label: 'AI: 删除气泡');
        setState(() {
          page.placements.removeAt(bIdx);
          page.captions.removeAt(bIdx);
          _recordBubbleRemoved(removed.caption.bubbleId);
          _cancelActiveDrag();
          _multiSelected.remove(removed.caption.bubbleId);
          page.placedImages = [
            for (final img in page.placedImages)
              img.bubbleId == removed.caption.bubbleId
                  ? img.copyWith(bubbleId: null)
                  : img,
          ];
          page.approved = false;
          if (_selectedPage == pIdx) {
            if (page.placements.isEmpty) {
              _selectedBubble = 0;
              _canvasSelection = _CanvasSelection.none;
              _selectionVisible = false;
              _tailEditMode = false;
            } else {
              _selectedBubble =
                  _selectedBubble.clamp(0, page.placements.length - 1);
              if (_tailEditMode && !_bubbleHasVisibleTail(_bubble)) {
                _tailEditMode = false;
              }
            }
          }
          _commitMcpMutation();
        });
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'deletedBubbleId': removed.caption.bubbleId,
          'remainingBubbles': page.placements.length,
          'summary': '已删除第 ${pIdx + 1} 页气泡 ${removed.caption.bubbleId}',
        };

      case 'duplicate_bubble':
        final (pIdx, bIdx) = _findMcpBubble(args);
        final page = _pages[pIdx];
        final source = page.placements[bIdx];
        final dx = (args['offsetX'] as num?)?.toDouble() ?? 24.0;
        final dy = (args['offsetY'] as num?)?.toDouble() ?? 24.0;
        final newId = _nextUniqueBubbleId(page);
        final copy = source.copyWith(
          caption: source.caption.copyWith(bubbleId: newId),
          x: _safeClamp(source.x + dx, 0, page.originalWidth - source.width),
          y: _safeClamp(source.y + dy, 0, page.originalHeight - source.height),
        );
        final dupPolicyErrors = _settings.aiBubblePolicy.validateBubbles(
          [
            (
              shape: copy.shape,
              customStyleId: copy.customBubbleStyleId,
              label: '复制气泡 ${source.caption.bubbleId}',
            ),
          ],
          CustomBubbleLibrary.instance.styles,
        );
        if (dupPolicyErrors.isNotEmpty) {
          throw StateError(dupPolicyErrors.first);
        }
        final pageChanged = _selectedPage != pIdx;
        _finishEdit();
        _remember(label: 'AI: 复制气泡');
        setState(() {
          page.placements.add(copy);
          page.captions.add(copy.caption);
          page.approved = false;
          _cancelActiveDrag();
          _selectedPage = pIdx;
          _selectedBubble = page.placements.length - 1;
          _canvasSelection = _CanvasSelection.bubble;
          _selectionVisible = true;
          if (_tailEditMode) {
            _tailEditMode = false;
            _tailEditModeEpoch++;
          }
          _commitMcpMutation();
        });
        if (pageChanged) unawaited(_loadSelectedPageSource());
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'bubble': _serializeMcpBubble(
            copy,
            pIdx,
            page.placements.length - 1,
            page,
          ),
          'summary': '已复制气泡 ${source.caption.bubbleId} → $newId',
        };

      case 'reorder_bubbles':
        final pIdx = _resolveMcpPageIndex(args);
        final page = _pages[pIdx];
        if (page.placements.length < 2) {
          return {
            'projectId': _activeProjectId,
            'projectName': _projectName,
            'pageIndex': pIdx,
            'bubbleIds': [for (final b in page.placements) b.caption.bubbleId],
            'summary': '当前页气泡少于 2 个，无需重排',
          };
        }
        late List<BubblePlacement> nextList;
        if (args['bubbleIds'] is List) {
          final ids =
              (args['bubbleIds'] as List).map((e) => e.toString()).toList();
          if (ids.length != page.placements.length ||
              ids.toSet().length != page.placements.length) {
            throw ArgumentError('bubbleIds 必须包含该页全部唯一气泡 ID');
          }
          final byId = {
            for (final b in page.placements) b.caption.bubbleId: b,
          };
          nextList = [
            for (final id in ids)
              byId[id] ?? (throw ArgumentError('该页不存在气泡 ID：$id')),
          ];
        } else if (args['fromIndex'] is num && args['toIndex'] is num) {
          final from = (args['fromIndex'] as num).toInt();
          final to = (args['toIndex'] as num).toInt();
          if (from < 0 ||
              from >= page.placements.length ||
              to < 0 ||
              to >= page.placements.length) {
            throw RangeError('fromIndex/toIndex 超出该页气泡范围');
          }
          nextList = List<BubblePlacement>.of(page.placements);
          final moved = nextList.removeAt(from);
          nextList.insert(to, moved);
        } else {
          throw ArgumentError('请提供 bubbleIds 或 fromIndex+toIndex');
        }
        _finishEdit();
        _remember(label: 'AI: 调整气泡顺序');
        setState(() {
          page.placements = nextList;
          page.captions = [for (final b in nextList) b.caption];
          page.approved = false;
          _cancelActiveDrag();
          _commitMcpMutation();
        });
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'pageIndex': pIdx,
          'bubbleIds': [for (final b in page.placements) b.caption.bubbleId],
          'summary': '已调整第 ${pIdx + 1} 页气泡顺序',
        };

      case 'auto_relayout':
        final allPages = args['allPages'] == true;
        final targets = allPages ? _pages : [_pages[_resolveMcpPageIndex(args)]];
        _finishEdit();
        _remember(label: 'AI: 自动排版');
        var count = 0;
        setState(() {
          count = _applyGeometricLayout(targets);
          _cancelActiveDrag();
          _commitMcpMutation();
        });
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'relayoutCount': count,
          'summary': '已自动重排 $count 个气泡',
        };

      case 'list_stickers':
        final pIdx = _resolveMcpPageIndex(args);
        final page = _pages[pIdx];
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'pageIndex': pIdx,
          'count': page.placedImages.length,
          'stickers': [
            for (final s in page.placedImages)
              {
                'stickerId': s.id,
                'name': s.name,
                'x': s.x,
                'y': s.y,
                'width': s.width,
                'height': s.height,
                'rotation': s.rotation,
                'opacity': s.opacity,
                'layer': s.layer.name,
                if (s.bubbleId != null) 'bubbleId': s.bubbleId,
              },
          ],
          'summary': '第 ${pIdx + 1} 页共有 ${page.placedImages.length} 个贴图',
        };

      case 'add_sticker_from_file':
        final pIdx = _resolveMcpPageIndex(args);
        final page = _pages[pIdx];
        final rawBubbleId = args['bubbleId']?.toString().trim();
        if (rawBubbleId != null &&
            rawBubbleId.isNotEmpty &&
            !page.placements.any((b) => b.caption.bubbleId == rawBubbleId)) {
          throw ArgumentError('目标页中未找到气泡 ID：$rawBubbleId');
        }
        final file = args['file'];
        if (file is! Map) throw ArgumentError('缺少贴图图片文件载荷');
        final bytes = base64Decode(file['base64']?.toString() ?? '');
        final stickerEpoch = _projectSessionEpoch;
        final decodedImg = await decodeOriginalImage(bytes);
        if (!mounted ||
            _projectSessionEpoch != stickerEpoch ||
            _switchingProjectLocked ||
            _processing ||
            _isReadOnlyProtected ||
            pIdx < 0 ||
            pIdx >= _pages.length ||
            !identical(_pages[pIdx], page)) {
          decodedImg.dispose();
          throw StateError('工作区状态已变更，添加贴图已取消');
        }
        if (rawBubbleId != null &&
            rawBubbleId.isNotEmpty &&
            !page.placements.any((b) => b.caption.bubbleId == rawBubbleId)) {
          decodedImg.dispose();
          throw StateError('目标气泡已被删除，添加贴图已取消');
        }
        final ratio = decodedImg.width / math.max(1, decodedImg.height);
        final rawW = (args['width'] as num?)?.toDouble() ??
            math.min(page.originalWidth * .28, decodedImg.width.toDouble());
        final w = (rawW.isFinite ? rawW : 160.0)
            .clamp(16.0, math.max(16.0, page.originalWidth.toDouble() * 2))
            .toDouble();
        final rawH = (args['height'] as num?)?.toDouble() ?? (w / ratio);
        final h = (rawH.isFinite ? rawH : 160.0)
            .clamp(16.0, math.max(16.0, page.originalHeight.toDouble() * 2))
            .toDouble();
        final x = (args['x'] as num?)?.toDouble() ??
            (page.originalWidth - w) / 2;
        final y = (args['y'] as num?)?.toDouble() ??
            (page.originalHeight - h) / 2;
        final sticker = PlacedImage(
          id: newPlacedImageId(),
          name: file['name']?.toString() ?? '贴图',
          bytes: bytes,
          image: decodedImg,
          x: x.isFinite ? x : 0,
          y: y.isFinite ? y : 0,
          width: w,
          height: h,
          rotation: (args['rotation'] as num?)?.toDouble() ?? 0,
          opacity: ((args['opacity'] as num?)?.toDouble() ?? 1).clamp(0.0, 1.0),
          layer: args['layer']?.toString() == 'behindBubbles'
              ? PlacedImageLayer.behindBubbles
              : PlacedImageLayer.aboveBubbles,
          bubbleId: (rawBubbleId == null || rawBubbleId.isEmpty)
              ? null
              : rawBubbleId,
        );
        _finishEdit();
        _remember(label: 'AI: 添加贴图');
        setState(() {
          page.placedImages.add(sticker);
          page.approved = false;
          _structureDirty = true;
          _cancelActiveDrag();
          _commitMcpMutation();
        });
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'pageIndex': pIdx,
          'stickerId': sticker.id,
          'name': sticker.name,
          'summary': '已在第 ${pIdx + 1} 页添加贴图「${sticker.name}」',
        };

      case 'update_sticker':
        final pIdx = _resolveMcpPageIndex(args);
        final page = _pages[pIdx];
        final stickerId = args['stickerId']?.toString().trim() ?? '';
        final idx = page.placedImages.indexWhere((s) => s.id == stickerId);
        if (idx < 0) throw StateError('未找到贴图 ID：$stickerId');
        final current = page.placedImages[idx];
        final rawUpdateW = (args['width'] as num?)?.toDouble();
        final rawUpdateH = (args['height'] as num?)?.toDouble();
        final updated = current.copyWith(
          x: (args['x'] as num?)?.toDouble(),
          y: (args['y'] as num?)?.toDouble(),
          width: rawUpdateW != null && rawUpdateW.isFinite
              ? rawUpdateW
                  .clamp(16.0, math.max(16.0, page.originalWidth.toDouble() * 2))
                  .toDouble()
              : null,
          height: rawUpdateH != null && rawUpdateH.isFinite
              ? rawUpdateH
                  .clamp(16.0, math.max(16.0, page.originalHeight.toDouble() * 2))
                  .toDouble()
              : null,
          rotation: (args['rotation'] as num?)?.toDouble(),
          opacity: (args['opacity'] as num?)?.toDouble().clamp(0.0, 1.0),
          layer: args['layer'] == null
              ? null
              : (args['layer'].toString() == 'behindBubbles'
                  ? PlacedImageLayer.behindBubbles
                  : PlacedImageLayer.aboveBubbles),
        );
        _finishEdit();
        _remember(label: 'AI: 修改贴图');
        setState(() {
          page.placedImages[idx] = updated;
          page.approved = false;
          _cancelActiveDrag();
          _commitMcpMutation();
        });
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'pageIndex': pIdx,
          'stickerId': updated.id,
          'summary': '已修改贴图 ${updated.id}',
        };

      case 'delete_sticker':
        final pIdx = _resolveMcpPageIndex(args);
        final page = _pages[pIdx];
        final stickerId = args['stickerId']?.toString().trim() ?? '';
        final idx = page.placedImages.indexWhere((s) => s.id == stickerId);
        if (idx < 0) throw StateError('未找到贴图 ID：$stickerId');
        final removed = page.placedImages[idx];
        _finishEdit();
        _remember(label: 'AI: 删除贴图');
        setState(() {
          page.placedImages.removeAt(idx);
          _cancelActiveDrag();
          if (_selectedPage == pIdx) {
            if (page.placedImages.isEmpty) {
              _selectedImage = 0;
              if (_canvasSelection == _CanvasSelection.image) {
                _canvasSelection = _CanvasSelection.none;
                _selectionVisible = false;
              }
            } else {
              _selectedImage =
                  _selectedImage.clamp(0, page.placedImages.length - 1);
            }
          }
          page.approved = false;
          _commitMcpMutation();
        });
        _disposeImageSafely(removed.image);
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'deletedStickerId': stickerId,
          'summary': '已删除第 ${pIdx + 1} 页贴图 $stickerId',
        };

      case 'undo':
        if (_processing || _exporting) {
          throw StateError('工作区当前正忙或正在导出，无法执行撤销');
        }
        final steps = ((args['steps'] as num?)?.toInt() ?? 1).clamp(1, 20);
        var done = 0;
        for (var i = 0; i < steps && _undoStack.isNotEmpty; i++) {
          if (!_undo()) break;
          done++;
        }
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'undoneSteps': done,
          'remainingUndo': _undoStack.length,
          'remainingRedo': _redoStack.length,
          'summary': done > 0 ? '已撤销 $done 步操作' : '没有可撤销的历史记录',
        };

      case 'redo':
        if (_processing || _exporting) {
          throw StateError('工作区当前正忙或正在导出，无法执行重做');
        }
        final steps = ((args['steps'] as num?)?.toInt() ?? 1).clamp(1, 20);
        var done = 0;
        for (var i = 0; i < steps && _redoStack.isNotEmpty; i++) {
          if (!_redo()) break;
          done++;
        }
        return {
          'projectId': _activeProjectId,
          'projectName': _projectName,
          'redoneSteps': done,
          'remainingUndo': _undoStack.length,
          'remainingRedo': _redoStack.length,
          'summary': done > 0 ? '已重做 $done 步操作' : '没有可重做的历史记录',
        };

      case 'export_rendered_pages':
        if (_pages.isEmpty) throw StateError('当前工程没有可导出的图片页');
        final leaseId = _tryAcquireExportLease();
        if (leaseId == null) {
          throw StateError('已有导出任务正在进行，请稍后再试');
        }
        List<ImagePage>? snapshotPages;
        FrozenCustomStyleSnapshot? exportFrozenStyles;
        final exportEpoch = _projectSessionEpoch;
        try {
          _finishEdit();
          final hasNumberedArg = args.containsKey('numbered');
          final numbered = hasNumberedArg
              ? args['numbered'] != false
              : _settings.numberedExportNames;
          final overwrite = args['overwrite'] != false;
          final outputDir = args['outputDir']?.toString().trim() ?? '';
          final streamDirectToDisk =
              outputDir.isNotEmpty && !isBrowserDownloadExport(outputDir);
          final rawIndices = args['pageIndices'];
          final indices = <int>[];
          if (rawIndices is List) {
            final seen = <int>{};
            for (final entry in rawIndices) {
              if (entry is! num || entry % 1 != 0) {
                throw ArgumentError('pageIndices 必须为整数数组');
              }
              final i = entry.toInt();
              if (i < 0 || i >= _pages.length) {
                throw RangeError.range(i, 0, _pages.length - 1, 'pageIndices');
              }
              if (seen.add(i)) indices.add(i);
            }
          } else {
            for (var i = 0; i < _pages.length; i++) {
              indices.add(i);
            }
          }
          if (indices.isEmpty) throw ArgumentError('没有有效的导出页面索引');

          // Validate startNumber strictly instead of silently clamping out-of-range values.
          var startNumber = 1;
          if (args.containsKey('startNumber') && args['startNumber'] != null) {
            final rawStart = args['startNumber'];
            if (rawStart is! num ||
                !rawStart.isFinite ||
                rawStart % 1 != 0 ||
                rawStart < 0 ||
                rawStart > maxExportStartNumber) {
              throw ArgumentError(
                'startNumber 必须是 0 到 $maxExportStartNumber 之间的整数',
              );
            }
            startNumber = rawStart.toInt();
          }

          snapshotPages = (_document ?? _captureDocument()).toPages();
          final namingTemplate = args['namingTemplate']?.toString().trim() ?? '';
          final presetIdArg = args['presetId']?.toString().trim() ?? '';
          ExportNamingRule? effectiveNamingRule;
          if (namingTemplate.isNotEmpty) {
            effectiveNamingRule = ExportNamingRule(
              template: namingTemplate,
              startNumber: startNumber,
              reverseOrder: args['reverseOrder'] == true,
            );
          } else if (presetIdArg.isNotEmpty) {
            final allPresets = _settings.exportNaming.allPresets;
            ExportNamingPreset? preset =
                allPresets.where((p) => p.id == presetIdArg).firstOrNull;
            if (preset == null) {
              final byName = allPresets
                  .where(
                      (p) => p.name.toLowerCase() == presetIdArg.toLowerCase())
                  .toList(growable: false);
              if (byName.length > 1) {
                throw ArgumentError(
                  '存在多个同名导出命名预设「$presetIdArg」，请改用预设 ID 指定',
                );
              }
              preset = byName.firstOrNull;
            }
            if (preset == null) {
              throw ArgumentError('未找到导出命名预设：$presetIdArg');
            }
            effectiveNamingRule = preset.rule;
          } else if (!hasNumberedArg && _settings.exportNaming.isCustomized) {
            effectiveNamingRule = _settings.exportNaming.effectiveRule(
              fallbackNumbered: _settings.numberedExportNames,
            );
          }
          final resolvedNamesByIndex = <int, String>{};
          if (effectiveNamingRule != null) {
            final plan = buildExportNamePlan(
              pages: snapshotPages,
              selectedIndexes: indices.toSet(),
              rule: effectiveNamingRule,
              projectName: _projectName,
            );
            if (plan.hasBlockingIssues) {
              throw FormatException(
                plan.ruleError ?? '导出命名规则存在重名冲突或非法文件名，请调整模板或预设。',
              );
            }
            resolvedNamesByIndex.addAll(plan.selectedFileNameMap());
          } else {
            final seenLower = <String>{};
            for (final i in indices) {
              final name =
                  exportImageName(snapshotPages[i], i, numbered: numbered);
              if (!seenLower.add(name.toLowerCase())) {
                throw FormatException('导出文件名冲突：$name');
              }
              resolvedNamesByIndex[i] = name;
            }
          }

          if (mounted) setState(() => _exporting = true);
          exportFrozenStyles = await FrozenCustomStyleSnapshot.capture(
            [for (final i in indices) snapshotPages[i]],
            fallbackBubbles: _sessionCustomBubbles,
            fallbackTails: _sessionCustomTails,
          );
          final renderedFiles = <Map<String, Object?>>[];
          final allFontWarnings = <String>[];
          final strictFonts = args['allowFontFallback'] != true;
          if (indices.any((i) => snapshotPages![i].placements.isNotEmpty)) {
            await FontLibrary.instance.ensureFallbackFontsLoaded();
          }
          for (final i in indices) {
            if (!mounted || _projectSessionEpoch != exportEpoch) {
              throw StateError(
                '导出期间工作区已关闭或切换工程，仅完成 ${renderedFiles.length}/${indices.length} 张，导出未完整成功',
              );
            }
            final snapPage = snapshotPages[i];
            final rendered = await renderPageForExport(
              snapPage,
              i,
              numbered: numbered,
              fileNameOverride: resolvedNamesByIndex[i],
              frozenStyles: exportFrozenStyles,
              strictFonts: strictFonts,
            );
            if (rendered.fontWarnings.isNotEmpty) {
              allFontWarnings.addAll(
                rendered.fontWarnings.map((w) => '第 ${i + 1} 页：$w'),
              );
            }
            if (!mounted || _projectSessionEpoch != exportEpoch) {
              throw StateError(
                '导出期间工作区已关闭或切换工程，仅完成 ${renderedFiles.length}/${indices.length} 张，导出未完整成功',
              );
            }
            if (streamDirectToDisk) {
              await writeExportImage(
                outputDir,
                rendered.fileName,
                rendered.bytes,
                overwrite: overwrite,
              );
              renderedFiles.add({
                'pageIndex': i,
                'pageId': snapPage.pageId,
                'fileName': rendered.fileName,
                'sizeBytes': rendered.bytes.length,
                'alreadyWritten': true,
                if (rendered.fontWarnings.isNotEmpty)
                  'fontWarnings': rendered.fontWarnings,
              });
            } else {
              renderedFiles.add({
                'pageIndex': i,
                'pageId': snapPage.pageId,
                'fileName': rendered.fileName,
                'pngBase64': base64Encode(rendered.bytes),
                if (rendered.fontWarnings.isNotEmpty)
                  'fontWarnings': rendered.fontWarnings,
              });
            }
            await Future<void>.delayed(Duration.zero);
          }
          return {
            'projectId': _activeProjectId,
            'projectName': _projectName,
            'alreadyWritten': streamDirectToDisk,
            'exportedCount': renderedFiles.length,
            'renderedFiles': renderedFiles,
            if (allFontWarnings.isNotEmpty) 'fontWarnings': allFontWarnings,
            'hasFontWarnings': allFontWarnings.isNotEmpty,
            'summary': '已渲染导出 ${renderedFiles.length} 张高清 PNG 成图',
          };
        } finally {
          exportFrozenStyles?.dispose();
          if (snapshotPages != null) _disposePages(snapshotPages);
          _releaseExportLease(leaseId);
        }

      default:
        throw UnsupportedError('工作区暂不支持 MCP 工具：$tool');
    }
  }

  void _stepCanvasZoom(double delta) {
    final cur = _canvasTransformController.value;
    final s0 = cur.getMaxScaleOnAxis().clamp(0.6, 3.0);
    final s1 = ((s0 + delta) * 10.0).round() / 10.0;
    final clamped = s1.clamp(0.6, 3.0);
    if ((clamped - s0).abs() < 1e-4) return;
    if ((clamped - 1.0).abs() < 0.015) {
      _canvasTransformController.value = Matrix4.identity();
      return;
    }
    final vw = _lastCanvasViewportSize.width;
    final vh = _lastCanvasViewportSize.height;
    final cx = vw * 0.5;
    final cy = vh * 0.5;
    final tx0 = cur.storage[12];
    final ty0 = cur.storage[13];
    final sceneX = (cx - tx0) / s0;
    final sceneY = (cy - ty0) / s0;
    final tx1 = cx - sceneX * clamped;
    final ty1 = cy - sceneY * clamped;
    final next = Matrix4.identity();
    next.storage[0] = clamped;
    next.storage[5] = clamped;
    next.storage[10] = 1.0;
    next.storage[12] = tx1;
    next.storage[13] = ty1;
    _canvasTransformController.value = next;
  }

  void _reloadPolicyFromSettings(AiBubblePolicy policy) {
    _settings = _settings.copyWith(aiBubblePolicy: policy);
    if (mounted) setState(() {});
  }

  Future<void> _openAiBubblePolicy() async {
    await _settingsReady;
    if (!mounted) return;
    final updated = await showAiBubblePolicyDialog(context, _settings);
    if (updated != null && mounted) {
      setState(() => _settings = updated);
      ScaffoldMessenger.of(context)
          .showSnackBar(_quickFeedback('已更新 AI 允许生成的气泡范围'));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _autoSaveTimer?.cancel();
      unawaited(_flushAutoSave());
    }
  }

  Future<void> _loadSettings() async {
    try {
      _settings = await loadAppSettings();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            _quickFeedback(trArgs('设置读取失败：{error}', {'error': error})));
      }
    } finally {
      _settingsLoaded = true;
    }
    if (mounted) setState(() {});
  }

  Future<void> _showSettings() async {
    await _settingsReady;
    if (!mounted) return;
    final result = await showAppSettingsDialog(
      context,
      _settings,
      canApplyTextSizeModeToCurrentProject:
          !_isReadOnlyProtected && _pages.any((page) => page.placements.isNotEmpty),
      onAiBubblePolicySaved: (policy) {
        if (!mounted) return;
        setState(() => _settings = _settings.copyWith(aiBubblePolicy: policy));
      },
    );
    if (result == null || !mounted) return;
    setState(() => _settings = result.settings);
    if (result.applyTextSizeModeToCurrentProject) {
      await _applyDefaultTextSizeModeToProject();
    }
  }

  Future<void> _applyDefaultTextSizeModeToProject() async {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    _finishEdit();
    final revision = _editRevision;
    final projectId = _activeProjectId;
    final mode = _settings.defaultTextSizeMode;
    bool interrupted() {
      if (!mounted) return true;
      if (_isReadOnlyProtected) {
        _notifyReadOnlyProtectionBlocked();
        return true;
      }
      if (revision == _editRevision && projectId == _activeProjectId) {
        return false;
      }
      ScaffoldMessenger.of(context)
          .showSnackBar(_quickFeedback('项目已变化，未应用字号模式；默认设置已保存，请重试'));
      return true;
    }

    final updates = <ImagePage, List<BubblePlacement>>{};
    final loadedFonts = <String>{};
    var changed = 0;
    var measured = 0;
    for (final page in _pages.toList()) {
      final placements = <BubblePlacement>[];
      var pageChanged = false;
      for (final bubble in page.placements) {
        var size = bubble.fontSize;
        if (mode == TextSizeMode.fit) {
          size = TextStyleLimits.maxFontSize;
        } else if (bubble.textSizeMode == TextSizeMode.fit) {
          final fontKey = '${bubble.fontAssetId ?? ''}|${bubble.fontFamily}';
          if (loadedFonts.add(fontKey)) {
            try {
              await FontLibrary.instance
                  .resolve(bubble.fontFamily, assetId: bubble.fontAssetId);
            } catch (error) {
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(_quickFeedback(
                    trArgs('字体读取失败，未应用字号模式：{error}', {'error': error})));
              }
              return;
            }
            if (interrupted()) return;
          }
          final layout = const TextLayoutService().layout(bubble);
          size = layout.effectiveFontSize;
          layout.dispose();
        }
        if (bubble.textSizeMode == mode && bubble.fontSize == size) {
          placements.add(bubble);
        } else {
          placements.add(bubble.copyWith(
              textSizeMode: mode, fontSize: size, styleId: null));
          pageChanged = true;
          changed++;
        }
        if (++measured % 24 == 0) {
          // Yield between pages/objects, but never commit a stale snapshot.
          await Future<void>.delayed(Duration.zero);
          if (interrupted()) return;
        }
      }
      if (pageChanged) updates[page] = placements;
    }
    if (!mounted || interrupted()) return;
    if (changed > 0) {
      _remember(label: '统一项目字号模式');
      setState(() {
        for (final entry in updates.entries) {
          entry.key.placements = entry.value;
          entry.key.approved = false;
        }
        _markDirty();
      });
    }
    ScaffoldMessenger.of(context).showSnackBar(_quickFeedback(changed == 0
        ? '所有文字已使用此字号模式，无需修改'
        : trArgs('已将 {count} 个文字对象切换字号模式，可撤销', {'count': changed})));
  }

  Future<T?> _showTextDialog<T>(TextEditingController controller,
      {required BuildContext context, required WidgetBuilder builder}) {
    final route = DialogRoute<T>(context: context, builder: builder);
    unawaited(route.completed.then((_) => controller.dispose()));
    return Navigator.of(context, rootNavigator: true).push<T>(route);
  }

  Future<void> _importFont() async {
    final bubble = _canvasSelection == _CanvasSelection.bubble ? _bubble : null;
    final pin = bubble != null ? _pinCurrentBubbleTarget() : null;
    final asset = await showDialog<FontAsset>(
        context: context,
        builder: (dialogContext) => AlertDialog(
                title: LText('全局字体库'),
                content: workspaceDialogContent(dialogContext,
                    maxWidth: 760,
                    maxHeight: 620,
                    child: FontPicker(
                        sampleText: bubble?.caption.text ?? '漫画对白：你好，世界！',
                        selectedFamily: bubble?.fontFamily,
                        selectedAssetId: bubble?.fontAssetId,
                        projectFontFamilies: _fontBytes.keys.toSet(),
                        onSelected: (asset) =>
                            Navigator.pop(dialogContext, asset))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      child: LText('关闭'))
                ]));
    if (asset == null || !mounted || bubble == null || pin == null) return;
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    final current = _resolvePinnedBubbleTarget(pin);
    if (current == null) {
      return;
    }
    _finishEdit();
    _remember(label: '修改字体');
    if (asset.record.source != FontSource.builtIn) {
      _fontBytes[asset.runtimeFamily] = asset.bytes;
      if (!_importedFonts.contains(asset.runtimeFamily)) {
        _importedFonts.add(asset.runtimeFamily);
      }
      _structureDirty = true;
    }
    _replaceBubble(current.copyWith(
        fontFamily: asset.runtimeFamily,
        fontAssetId: asset.id,
        fontDisplayName: asset.displayName));
  }

  Future<void> _pickFontColor(BubblePlacement bubble) async {
    final pin = _pinCurrentBubbleTarget();
    var selected = Color(bubble.fontColorValue);
    String? hexError;
    final hexController = TextEditingController(
      text: _colorHex(bubble.fontColorValue).replaceFirst('#', ''),
    );
    final route = DialogRoute<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (c, setDialogState) => AlertDialog(
          title: LText('选择任意字体颜色'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ColorPicker(
                  pickerColor: selected,
                  onColorChanged: (color) {
                    setDialogState(() {
                      selected = color;
                      hexError = null;
                      final nextHex = color
                          .toARGB32()
                          .toRadixString(16)
                          .padLeft(8, '0')
                          .substring(2)
                          .toUpperCase();
                      if (hexController.text.toUpperCase() != nextHex) {
                        hexController.value = TextEditingValue(
                          text: nextHex,
                          selection:
                              TextSelection.collapsed(offset: nextHex.length),
                        );
                      }
                    });
                  },
                  enableAlpha: false,
                  displayThumbColor: true,
                  hexInputBar: false,
                  portraitOnly: true,
                  paletteType: PaletteType.hsvWithHue,
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: hexController,
                  contextMenuBuilder: buildAppTextContextMenu,
                  maxLength: 7,
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    prefixText: '#',
                    labelText: tr('HEX 色号'),
                    hintText: '141518',
                    errorText: hexError,
                  ),
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontFamilyFallback: appUiFontFamilyFallback,
                  ),
                  onChanged: (raw) {
                    final trimmed = raw.trim();
                    final match =
                        RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(trimmed);
                    setDialogState(() {
                      if (match != null) {
                        hexError = null;
                        selected = Color(
                          int.parse('FF${match.group(1)!}', radix: 16),
                        );
                      } else {
                        hexError = tr('请输入 6 位十六进制色号（如 141518）');
                      }
                    });
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: LText('取消'),
            ),
            FilledButton(
              onPressed:
                  hexError != null ? null : () => Navigator.pop(dialogContext, true),
              child: LText('应用颜色'),
            ),
          ],
        ),
      ),
    );
    unawaited(route.completed.whenComplete(hexController.dispose));
    final accepted =
        await Navigator.of(context, rootNavigator: true).push<bool>(route);
    if (accepted == true && mounted && pin != null) {
      final current = _resolvePinnedBubbleTarget(pin);
      if (current == null) {
        return;
      }
      _replaceBubble(
        current.copyWith(fontColorValue: selected.toARGB32()),
        remember: true,
      );
    }
  }

  @override
  void dispose() {
    McpBridgeController.instance.unregisterWorkspaceHandler(
      _handleWorkspaceMcpCommand,
      token: _mcpRegistrationToken,
    );
    McpBridgeController.instance.unregisterWorkspaceHistoryDelegate(
      _mcpHistoryDelegate,
      clearProjectId: _activeProjectId,
    );
    McpBridgeController.instance.unregisterWorkspaceLifecycle(
      _closeWorkspaceSilentlyForMcp,
      flushBeforeSwitch: _flushBeforeMcpProjectSwitch,
      unlockSwitch: _unlockWorkspaceSwitch,
      suspendForDelete: _suspendWorkspaceForDelete,
      resumeAfterDeleteFailed: _resumeWorkspaceAfterDeleteFailed,
      token: _mcpRegistrationToken,
    );
    McpBridgeController.instance.unregisterPolicyChangedListener(
      _reloadPolicyFromSettings,
      token: _mcpRegistrationToken,
    );
    CustomBubbleLibrary.instance.revision
        .removeListener(_onCustomLibraryChanged);
    CustomTailLibrary.instance.revision
        .removeListener(_onCustomLibraryChanged);
    FontLibrary.instance.removeListener(_onFontLibraryChanged);
    WidgetsBinding.instance.removeObserver(this);
    _autoSaveTimer?.cancel();
    _textCommitTimer?.cancel();
    if (!_loadFailed &&
        !_overwriteSaveBlocked &&
        !_suppressSaveOnDispose &&
        (_dirty || _dragMutated) &&
        (_pages.isNotEmpty || _canPersistEmptyProject)) {
      if (_dragMutated) {
        final touchedAll = _dragTouchedAllPages;
        _dragMutated = false;
        _dragTouchedAllPages = false;
        final dirtyPage = touchedAll ? null : _selectedPage;
        final script = _synchronizeTextObjects(pageIndex: dirtyPage);
        _editRevision++;
        _document = _captureDocument(
          dirtyPageIndex: dirtyPage,
          prebuiltScript: script,
        );
        _dirty = true;
      }
      unawaited(
        _persistLocalProject(
          includeManifest: true,
          recordHistory: true,
          allowEmpty: _canPersistEmptyProject,
        ).catchError((Object error) {
          debugPrint('Dispose save skipped/failed: $error');
        }),
      );
    }
    _clearActiveSourceImage(immediate: true, clearCache: true);
    _flushDeferredDisposals();
    _disposePages(_pages);
    CustomBubbleLibrary.instance.clearEmbeddedStyles();
    CustomTailLibrary.instance.clearEmbedded();
    _canvasRevision.dispose();
    _staticSliceRevision.dispose();
    _textLayoutRevision.dispose();
    _inspectorUiRevision.dispose();
    _saveStatusRevision.dispose();
    _sourceImageRevision.dispose();
    _canvasTransformController.dispose();
    _canvasCursor.dispose();
    _exportProgress.dispose();
    _script.dispose();
    _commandFocus.dispose();
    _history.clear();
    _documentAssets.dispose();
    super.dispose();
  }

  void _disposePages(Iterable<ImagePage> pages) {
    for (final page in pages) {
      page.dispose();
    }
  }

  void _flushDeferredDisposals() {
    if (_deferredImageDisposals.isNotEmpty) {
      final images = List<ui.Image>.of(_deferredImageDisposals);
      _deferredImageDisposals.clear();
      for (final image in images) {
        image.dispose();
      }
    }
    if (_deferredPageDisposals.isNotEmpty) {
      final pages = List<ImagePage>.of(_deferredPageDisposals);
      _deferredPageDisposals.clear();
      for (final page in pages) {
        page.dispose();
      }
    }
  }

  void _scheduleDeferredDisposalFlush() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _flushDeferredDisposals();
    });
  }

  void _disposeImageSafely(ui.Image? image, {bool immediate = false}) {
    if (image == null) return;
    if (immediate || !mounted) {
      image.dispose();
      return;
    }
    final shouldSchedule =
        _deferredImageDisposals.isEmpty && _deferredPageDisposals.isEmpty;
    _deferredImageDisposals.add(image);
    if (shouldSchedule) _scheduleDeferredDisposalFlush();
  }

  void _disposePagesSafely(
    Iterable<ImagePage> pages, {
    bool immediate = false,
  }) {
    final list = pages.toList(growable: false);
    if (list.isEmpty) return;
    if (immediate || !mounted) {
      _disposePages(list);
      return;
    }
    final shouldSchedule =
        _deferredImageDisposals.isEmpty && _deferredPageDisposals.isEmpty;
    _deferredPageDisposals.addAll(list);
    if (shouldSchedule) _scheduleDeferredDisposalFlush();
  }

  String _pageBytesCacheKey(ImagePage page) =>
      '${page.pageId}:${identityHashCode(page.bytes)}';

  void _clearActiveSourceImage({
    bool immediate = false,
    bool clearCache = false,
  }) {
    _sourceLoadGeneration++;
    final previous = _activeSourceImage;
    _activeSourceImage = null;
    _activeSourcePageId = null;
    _loadingSourcePageId = null;
    if (clearCache) {
      final cached = _sourceImageCache.values.toList(growable: false);
      _sourceImageCache.clear();
      for (final img in cached) {
        if (!identical(img, previous)) {
          _disposeImageSafely(img, immediate: immediate);
        }
      }
      _disposeImageSafely(previous, immediate: immediate);
    } else if (previous != null && !_sourceImageCache.containsValue(previous)) {
      _disposeImageSafely(previous, immediate: immediate);
    }
  }

  bool _isTextInputFocused() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  double _safeClamp(double value, double lower, double upper) {
    final minVal = math.min(lower, upper);
    final maxVal = math.max(lower, upper);
    return value.clamp(minVal, maxVal).toDouble();
  }

  Future<void> _loadSelectedPageSource() async {
    final page = _page;
    if (page == null) return;
    final pageId = page.pageId;
    final cacheKey = _pageBytesCacheKey(page);
    if (_activeSourcePageId == pageId &&
        _activeSourceImage != null &&
        identical(_sourceImageCache[cacheKey], _activeSourceImage)) {
      return;
    }
    final cached = _sourceImageCache.remove(cacheKey);
    if (cached != null) {
      _sourceImageCache[cacheKey] = cached;
      _sourceLoadGeneration++;
      _activeSourceImage = cached;
      _activeSourcePageId = pageId;
      _loadingSourcePageId = null;
      _sourceImageRevision.value++;
      return;
    }
    if (_loadingSourcePageId == pageId) return;
    final generation = ++_sourceLoadGeneration;
    _activeSourceImage = null;
    _activeSourcePageId = null;
    _loadingSourcePageId = pageId;
    if (mounted) _sourceImageRevision.value++;
    ui.Image source;
    try {
      source = await decodeOriginalImage(page.bytes);
    } catch (_) {
      if (mounted && generation == _sourceLoadGeneration) {
        _loadingSourcePageId = null;
        _sourceImageRevision.value++;
      }
      return;
    }
    if (!mounted ||
        generation != _sourceLoadGeneration ||
        _page?.pageId != pageId ||
        _pageBytesCacheKey(_page!) != cacheKey) {
      source.dispose();
      return;
    }
    final existingKeyImg = _sourceImageCache.remove(cacheKey);
    if (existingKeyImg != null && !identical(existingKeyImg, source)) {
      _disposeImageSafely(existingKeyImg);
    }
    _sourceImageCache[cacheKey] = source;
    while (_sourceImageCache.length > _maxSourceImageCacheEntries) {
      final oldestKey = _sourceImageCache.keys.first;
      if (oldestKey == cacheKey) break;
      final evicted = _sourceImageCache.remove(oldestKey);
      if (evicted != null && !identical(evicted, source)) {
        _disposeImageSafely(evicted);
      }
    }
    _activeSourceImage = source;
    _activeSourcePageId = pageId;
    _loadingSourcePageId = null;
    _sourceImageRevision.value++;
  }

  ProjectDocument _captureDocument({
    int? dirtyPageIndex,
    String? prebuiltScript,
  }) =>
      ProjectDocument.capture(
        _pages,
        _documentAssets,
        revision: _editRevision,
        script: prebuiltScript ?? buildBcsScript(_pages),
        selectedPage: _selectedPage,
        selectedBubble: _selectedBubble,
        fonts: _fontBytes,
        previous: _document,
        dirtyPageIndex: dirtyPageIndex,
      );

  String _synchronizeTextObjects({int? pageIndex}) {
    void syncPage(ImagePage page) {
      page.placements = page.placements
          .map((b) => b.copyWith(
                  caption: b.caption.copyWith(
                      layout: CaptionLayoutSpec(
                x: b.x,
                y: b.y,
                width: b.width,
                height: b.height,
                shape: b.shape,
                tailDirection: b.tailDirection,
                tailStyle: b.tailStyle,
                tailLength: b.tailLength,
                tailTipOffsetX: b.tailTipOffsetX,
                tailTipOffsetY: b.tailTipOffsetY,
                tailBaseAngle: b.tailBaseAngle,
                tailBend: b.tailBend,
                tailWidth: b.tailWidth,
                customTailStyleId: b.customTailStyleId,
                customBubbleStyleId: b.customBubbleStyleId,
                fontFamily: b.fontFamily,
                fontDisplayName: b.fontDisplayName,
                fontAssetId: b.fontAssetId,
                fontColorValue: b.fontColorValue,
                fontSize: b.fontSize,
                lineHeight: b.lineHeight,
                textSizeMode: b.textSizeMode,
                textStrokeWidth: b.textStrokeWidth,
                textStrokeColorValue: b.textStrokeColorValue,
                letterSpacing: b.letterSpacing,
                textAlign: b.textAlign,
                styleId: b.styleId,
                strokeWidth: b.strokeWidth,
                fillOpacity: b.fillOpacity,
              ))))
          .toList();
      page.captions = page.placements.map((b) => b.caption).toList();
    }

    if (pageIndex != null && pageIndex >= 0 && pageIndex < _pages.length) {
      syncPage(_pages[pageIndex]);
    } else {
      for (final page in _pages) {
        syncPage(page);
      }
    }
    final built = buildBcsScript(_pages);
    _script.text = built;
    return built;
  }

  bool _restoringDocument = false;
  void _markDirty({
    int? dirtyPageIndex,
    Object? beforeEmbeddedState,
    Object? afterEmbeddedState,
    bool forceRecordHistory = false,
  }) {
    final before = _pendingBefore ?? _document ?? _captureDocument();
    final beforeAiStates = McpBridgeController.instance
        .captureWorkspaceCheckpointStates(_activeProjectId);
    final script = _synchronizeTextObjects(pageIndex: dirtyPageIndex);
    _editRevision++;
    final after = _captureDocument(
      dirtyPageIndex: dirtyPageIndex,
      prebuiltScript: script,
    );
    if (_recordingMcpMutation) {
      _mcpCommitBefore ??= before;
      _mcpCommitAfter = after;
    }
    if (!_restoringDocument) {
      // R3-H05: Attach embedded-style snapshots directly when creating the
      // DocumentCommand so undo/redo remains intact even at the 100-entry cap
      // or when only embedded custom style bytes changed.
      final cmd = _history.recordCommand(
        before,
        after,
        _commandLabel,
        group: _commandGroup,
        beforeAiCheckpointStates: beforeAiStates,
        afterAiCheckpointStates: Map<String, bool>.of(beforeAiStates),
        beforeEmbeddedState: beforeEmbeddedState,
        afterEmbeddedState: afterEmbeddedState,
        forceRecord: forceRecordHistory,
      );
      if (_recordingMcpMutation && cmd != null) {
        _mcpCommitCommand = cmd;
        _mcpCommitCommandUndone = false;
      }
    }
    _retainSessionCustomStyles(_pages);
    _pendingBefore = null;
    _document = after;
    if (_isReadOnlyProtected) {
      // R4-H01, R4-H02 & L7-01: Never mark ANY read-only protected state
      // (`_overwriteSaveBlocked` OR `_loadFailed`) dirty or schedule auto-save.
      _dirty = false;
      _autoSaveTimer?.cancel();
    } else {
      _dirty = true;
    }
    _autoSaveFailed = false;
    _saveError = null;
    _canvasRevision.value++;
    _textLayoutRevision.value++;
    _saveStatusRevision.value++;
    if (!_isReadOnlyProtected) {
      _scheduleAutoSave();
    }
    McpBridgeController.instance.notifyHistoryChanged();
  }

  void _pruneMultiSelected() {
    if (_multiSelected.isEmpty) return;
    final validIds = <String>{
      for (final page in _pages)
        for (final b in page.placements) b.caption.bubbleId,
    };
    _multiSelected.retainAll(validIds);
  }

  void _pruneDocumentAssets() {
    final retainedPageIds = <String>{
      for (final p in _pages) p.pageId,
    };
    final retainedAssetIds = <String>{
      for (final p in _pages)
        for (final img in p.placedImages) img.id,
    };
    void collectDoc(ProjectDocument? doc) {
      if (doc == null) return;
      for (final page in doc.pages) {
        retainedPageIds.add(page.id);
        for (final img in page.images) {
          retainedAssetIds.add(img.id);
        }
      }
    }

    collectDoc(_document);
    collectDoc(_activeExportSnapshot);
    collectDoc(_pendingBefore);
    collectDoc(_lastSavedCheckpoint);
    collectDoc(_previousSavedCheckpoint);
    for (final entry in _history.undoEntries) {
      collectDoc(entry.before);
      collectDoc(entry.after);
    }
    for (final entry in _history.redoEntries) {
      collectDoc(entry.before);
      collectDoc(entry.after);
    }
    for (final doc in McpBridgeController.instance
        .checkpointDocumentsForProject(_activeProjectId)) {
      collectDoc(doc);
    }
    _documentAssets.pruneUnreferenced(retainedPageIds, retainedAssetIds);
  }

  void _finishEdit() {
    _textCommitTimer?.cancel();
    _textCommitTimer = null;
    if (_dragMutated) {
      final touchedAll = _dragTouchedAllPages;
      _dragMutated = false;
      _dragTouchedAllPages = false;
      _markDirty(dirtyPageIndex: touchedAll ? null : _selectedPage);
      _inspectorUiRevision.value++;
    }
    _history.finishGroup();
    _commandGroup = null;
    _commandLabel = '编辑对象';
    _pendingBefore = null;
  }

  void _editText(BubblePlacement bubble, String value) {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    if (bubble.caption.text == value) return;
    final now = DateTime.now();
    final group = 'text:${bubble.caption.bubbleId}';
    final newBurst = _lastTextChange == null ||
        now.difference(_lastTextChange!).inMilliseconds > 1000 ||
        _commandGroup != group;
    final shouldRefreshUndoBtn = newBurst && _undoStack.isEmpty;
    if (newBurst) {
      _finishEdit();
      _commandGroup = group;
      _commandLabel = '修改文字';
      _remember(currentPageOnly: true, label: '修改文字');
    }
    _lastTextChange = now;
    _replaceBubble(
      bubble.copyWith(caption: bubble.caption.copyWith(text: value)),
      remember: false,
      deferCommit: true,
    );
    _textCommitTimer?.cancel();
    _textCommitTimer = Timer(const Duration(milliseconds: 280), () {
      if (!mounted || !_dragMutated) return;
      _dragMutated = false;
      _markDirty(dirtyPageIndex: _selectedPage);
      _inspectorUiRevision.value++;
    });
    if (shouldRefreshUndoBtn && mounted) {
      _inspectorUiRevision.value++;
    }
  }

  void _scheduleAutoSave([Duration delay = _autoSaveDelay]) {
    _autoSaveTimer?.cancel();
    if (_loadFailed ||
        _overwriteSaveBlocked ||
        _applyingVersionRestore ||
        _suspendAutosaveForDelete ||
        (_pages.isEmpty && !_canPersistEmptyProject) ||
        _processing ||
        _isDemoProject) {
      return;
    }
    _autoSaveTimer = Timer(
      delay,
      () => unawaited(_runAutoSave()),
    );
  }

  Future<void> _flushAutoSave() async {
    _autoSaveTimer?.cancel();
    // M9-04: Respect delete-suspend & dispose-suppress flags so lifecycle
    // inactive/paused events during project deletion never emit a late write.
    if (_loadFailed ||
        _overwriteSaveBlocked ||
        _applyingVersionRestore ||
        _suspendAutosaveForDelete ||
        _suppressSaveOnDispose) {
      return;
    }
    if (_dragMutated) _finishEdit();
    if (_dirty) await _runAutoSave();
  }

  Future<void> _runAutoSave() async {
    if (_loadFailed ||
        _overwriteSaveBlocked ||
        _applyingVersionRestore ||
        _suspendAutosaveForDelete ||
        _suppressSaveOnDispose) {
      return;
    }
    if (_dragMutated) {
      _finishEdit();
    }
    if (!mounted ||
        _loadFailed ||
        _applyingVersionRestore ||
        (_pages.isEmpty && !_canPersistEmptyProject) ||
        !_dirty ||
        _saving ||
        _autoSaving) {
      if (!_loadFailed &&
          !_applyingVersionRestore &&
          _dirty &&
          (_saving || _autoSaving)) {
        _scheduleAutoSave();
      }
      return;
    }
    _autoSaving = true;
    _saveStatusRevision.value++;
    var failed = false;
    try {
      // A compact manifest checkpoint writes captions and geometry without
      // copying source image bytes again. The edit layer remains a second,
      // independently recoverable copy.
      await _persistLocalProject(
        includeManifest: true,
        recordHistory: true,
        allowEmpty: _canPersistEmptyProject,
      );
    } catch (error) {
      _saveError = error.toString();
      debugPrint('Local project save failed: $error');
      failed = true;
    } finally {
      if (mounted) {
        _autoSaving = false;
        _autoSaveFailed = failed;
        _saveStatusRevision.value++;
        if (_dirty) {
          _scheduleAutoSave(
            failed ? _autoSaveRetryDelay : _autoSaveDelay,
          );
        }
      }
    }
  }

  String get _saveStatusText {
    if (_loadFailed) return '加载失败 · 只读锁定';
    if (_overwriteSaveBlocked) return '只读保护（未覆盖原工程）';
    if (_autoSaving || _saving) return '正在保存';
    if (_autoSaveFailed) return '保存失败 · 正在重试';
    if (_dirty) return '等待自动保存';
    return '已保存 · 本地';
  }

  IconData get _saveStatusIcon {
    if (_loadFailed || _overwriteSaveBlocked) return Icons.shield_outlined;
    if (_autoSaving || _saving) return Icons.sync;
    if (_autoSaveFailed) return Icons.error_outline;
    if (_dirty) return Icons.schedule;
    return Icons.check_circle;
  }

  Color get _saveStatusColor {
    if (_loadFailed || _overwriteSaveBlocked) return AppColors.warning;
    if (_autoSaveFailed) return AppColors.warning;
    if (_autoSaving || _saving || _dirty) return AppColors.warning;
    return AppColors.success;
  }

  void _recordSavedCheckpoint({
    bool resetHistory = false,
    ProjectDocument? savedDocument,
    Object? savedEmbeddedState,
  }) {
    // H-01, H6-01 & H7-01: Never store a read-only/incomplete protected
    // document into writable rollback checkpoints, and bind each checkpoint to
    // the ACTUAL persisted `snapshot + customStyleSnapshot` rather than
    // re-sampling potentially mutated live state after save completes.
    if (_isReadOnlyProtected) {
      if (resetHistory) {
        _previousSavedCheckpoint = null;
        _previousSavedCheckpointEmbedded = null;
        _lastSavedCheckpoint = null;
        _lastSavedCheckpointEmbedded = null;
      }
      return;
    }
    final current = savedDocument ?? _document ?? _captureDocument();
    final currentEmbedded = savedEmbeddedState ?? _captureEmbeddedStyleState();
    if (resetHistory) {
      _previousSavedCheckpoint = null;
      _previousSavedCheckpointEmbedded = null;
    } else if (_lastSavedCheckpoint != null &&
        (!_lastSavedCheckpoint!.sameContent(current) ||
            !_sameEmbeddedStyleState(
              _lastSavedCheckpointEmbedded,
              currentEmbedded,
            ))) {
      _previousSavedCheckpoint = _lastSavedCheckpoint;
      _previousSavedCheckpointEmbedded = _lastSavedCheckpointEmbedded;
    }
    if (savedDocument == null) {
      _document ??= current;
    }
    _lastSavedCheckpoint = current;
    _lastSavedCheckpointEmbedded = currentEmbedded;
  }

  Future<void> _loadStoredProject() async {
    var loadSucceeded = false;
    Object? loadFailure;
    try {
      await _settingsReady;
      if (!mounted) return;
      final openProjectId = _activeProjectId;
      int? requiredRetryGeneration;
      for (var loadAttempt = 0; loadAttempt < 2; loadAttempt++) {
        final initialGeneration = await readLocalProjectGeneration(openProjectId);
        if (!mounted || openProjectId != _activeProjectId) return;
        if (initialGeneration == -1) {
          throw StateError('项目已被删除，无法打开：$openProjectId');
        }
        if (requiredRetryGeneration != null &&
            initialGeneration != requiredRetryGeneration) {
          throw StateError(
            '项目在打开重试期间世代已变更（期望 $requiredRetryGeneration，实际 $initialGeneration），已中止跨代加载：$openProjectId',
          );
        }
        _boundProjectGenerationId = openProjectId;
        _boundProjectGeneration = initialGeneration;
        final manifest = supportsIncrementalProjectStorage
            ? await loadLocalProjectManifest(openProjectId)
            : null;
        final legacyBytes =
            manifest == null ? await loadLocalProject(openProjectId) : null;
        if (manifest == null && legacyBytes == null) {
          final postGeneration = await readLocalProjectGeneration(openProjectId);
          if (!mounted || openProjectId != _activeProjectId) return;
          if (initialGeneration != null && postGeneration != initialGeneration) {
            if (loadAttempt == 0 &&
                initialGeneration == 0 &&
                postGeneration == 1) {
              requiredRetryGeneration = 1;
              continue;
            }
            throw StateError(
              '项目在打开过程中世代已变更（$initialGeneration -> $postGeneration），已中止加载：$openProjectId',
            );
          }
          loadSucceeded = true;
          _setProcessing(false);
          return;
        }
        ProjectData? decodedProject;
        try {
          final project = manifest != null
              ? await decodeProjectManifest(
                  manifest,
                  (pageId) => loadLocalProjectImage(openProjectId, pageId),
                  (assetId) => loadLocalProjectAsset(openProjectId, assetId),
                )
              : await decodeProject(legacyBytes!);
          decodedProject = project;
          final needsMigration = supportsIncrementalProjectStorage &&
              (manifest == null || project.schemaVersion < 3);
          var loadedRevision = project.revision ?? 0;
          final thumbnail = (needsMigration && project.pages.isNotEmpty)
              ? await encodeThumbnailBase64(project.pages.first.image)
              : null;
          String? editedScript;
          var recoveredLegacyPages = 0;
          var editsFallbackUsed = false;
          final unpersistedStickers = <String>{
            ...project.unpersistedPlacedImageIds,
          };
          try {
            final edits = await loadLocalProjectEdits(openProjectId);
            if (edits != null) {
              final result = await applyProjectEdits(
                edits,
                project.pages,
                fontAliases: project.fontAliases,
                projectRevision: project.revision,
                loadPlacedImage: (assetId) =>
                    loadLocalProjectAsset(openProjectId, assetId),
                placedImageIdRemap: project.placedImageIdRemap,
                placedImageIdRemapByPage: project.placedImageIdRemapByPage,
                ambiguousPlacedImageIds: project.ambiguousPlacedImageIds,
                pageIdRemap: project.pageIdRemap,
              );
              loadedRevision = math.max(loadedRevision, result.revision ?? 0);
              recoveredLegacyPages = result.preservedManifestPages;
              // F08: Preserve unpersisted inline sticker IDs decoded from edits.
              unpersistedStickers.addAll(result.unpersistedPlacedImageIds);
              editedScript = result.recoveredLegacyData
                  ? buildBcsScript(project.pages)
                  : result.script;
            }
          } catch (editError) {
            // The full project remains usable even if the optional edit layer
            // cannot be read or decoded.
            editsFallbackUsed = true;
            debugPrint('Optional edit layer ignored on open: $editError');
          }
          // R18-②: Re-verify the bound project generation AFTER all manifest,
          // image, asset, and edit reads complete and BEFORE publishing canvas,
          // script, or export state so mid-open ABA replacement can never render
          // or export a mixed generation.
          final postGeneration = await readLocalProjectGeneration(openProjectId);
          if (!mounted || openProjectId != _activeProjectId) {
            _disposePages(project.pages);
            decodedProject = null;
            return;
          }
          if (initialGeneration != null && postGeneration != initialGeneration) {
            _disposePages(project.pages);
            decodedProject = null;
            if (loadAttempt == 0 &&
                initialGeneration == 0 &&
                postGeneration == 1) {
              requiredRetryGeneration = 1;
              continue;
            }
            throw StateError(
              '项目在打开过程中世代已变更（$initialGeneration -> $postGeneration），已中止跨代混读加载：$openProjectId',
            );
          }
          _restoredFontRefs
            ..clear()
            ..addAll(project.fontAssetReferences);
          if (mounted && project.fontWarnings.isNotEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(project.fontWarnings.join('\n'))));
              }
            });
          }
          _ensureBubbleIds(project.pages);
          if (!mounted) {
            _disposePages(project.pages);
            decodedProject = null;
            return;
          }
          _projectSessionEpoch++;
          _originalEmbeddedBubbles
            ..clear()
            ..addEntries(project.customBubbleStyles.map((s) => MapEntry(s.id, s)));
          _originalEmbeddedTails
            ..clear()
            ..addEntries(project.customTailStyles.map((t) => MapEntry(t.id, t)));
          _sessionCustomBubbles
            ..clear()
            ..addEntries(project.customBubbleStyles.map((s) => MapEntry(s.id, s)));
          _sessionCustomTails
            ..clear()
            ..addEntries(project.customTailStyles.map((t) => MapEntry(t.id, t)));
          _knownSessionCustomStyleIds
            ..clear()
            ..addAll(_sessionCustomBubbles.keys)
            ..addAll(_sessionCustomTails.keys);
          _retainSessionCustomStyles(project.pages);
          _persistedImageKeys.clear();
          _persistedAssetKeys.clear();
          final hasUnpersistedRemaps = unpersistedStickers.isNotEmpty ||
              project.unpersistedPageIds.isNotEmpty;
          if (manifest != null && !needsMigration) {
            for (final p in project.pages) {
              // M04: Never mark remapped page IDs as already persisted on disk.
              if (!project.unpersistedPageIds.contains(p.pageId)) {
                _persistedImageKeys.add(_pageBytesCacheKey(p));
              }
              for (final img in p.placedImages) {
                // R07 & F08: Never mark newly remapped or inline-decoded sticker IDs as already persisted.
                if (unpersistedStickers.contains(img.id)) continue;
                _persistedAssetKeys.add('${img.id}:${identityHashCode(img.bytes)}');
              }
            }
          }
          // R3-H03 & R3-H09: Block destructive automatic overwrite saves when
          // placed-image assets failed to decode or an existing edit layer could
          // not be applied cleanly.
          final blockOverwrite =
              project.hasIncompleteAssets || editsFallbackUsed;
          final blockReason = project.hasIncompleteAssets
              ? '工程有 ${project.failedPlacedImageWarnings.length} 个贴图素材未能读取，已暂停覆盖保存以防止丢失原素材'
              : (editsFallbackUsed
                  ? '编辑层读取异常，已回退只读保护模式以防止旧主数据覆盖原编辑层'
                  : null);
          decodedProject = null;
          loadSucceeded = true;
          setState(() {
            _pages
              ..clear()
              ..addAll(project.pages);
            _syncSessionBubbleIdSeq(_pages);
            _fontBytes
              ..clear()
              ..addAll(project.fonts);
            _importedFonts
              ..clear()
              ..addAll(project.fonts.keys);
            _script.text = editedScript ?? buildBcsScript(project.pages);
            _projectThumbnailBase64 = thumbnail;
            _thumbnailDirty = thumbnail != null;
            _selectedPage = 0;
            _selectedBubble = 0;
            _selectionVisible = false;
            _canvasSelection = _CanvasSelection.none;
            _tailEditMode = false;
            _processing = false;
            _loadFailed = false;
            _overwriteSaveBlocked = blockOverwrite;
            _overwriteSaveBlockReason = blockReason;
            _dirty = !blockOverwrite &&
                (needsMigration ||
                    recoveredLegacyPages > 0 ||
                    hasUnpersistedRemaps);
            _hadPersistedPages = true;
            _editRevision = loadedRevision;
            _embeddedStyleRevision = 0;
            _persistedEmbeddedStyleRevision = 0;
            _structureDirty =
                !blockOverwrite && (needsMigration || hasUnpersistedRemaps);
          });
          _document = _captureDocument(prebuiltScript: _script.text);
          _recordSavedCheckpoint(resetHistory: true);
          unawaited(_loadSelectedPageSource());
          if (needsMigration && !blockOverwrite) {
            try {
              await _persistLocalProject(forceFull: true);
            } catch (migrationError) {
              // Decoding succeeded; do NOT lock the workspace as `_loadFailed`.
              // Keep dirty/structural flags so auto-save retries safely (D20).
              debugPrint('Initial project migration save failed: $migrationError');
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  _quickFeedback('工程已打开，但升级保存暂未完成，稍后将自动重试。'),
                );
              }
            }
          }
          if (mounted && project.hasIncompleteAssets) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  '${blockReason!}：\n${project.failedPlacedImageWarnings.take(3).join('\n')}',
                ),
              ),
            );
          } else if (mounted && recoveredLegacyPages > 0) {
            ScaffoldMessenger.of(context).showSnackBar(
              _quickFeedback(
                '已从项目主数据恢复 $recoveredLegacyPages 页气泡；请点击保存确认恢复结果。',
              ),
            );
          } else if (mounted && editsFallbackUsed) {
            ScaffoldMessenger.of(context).showSnackBar(
              _quickFeedback('编辑层读取异常，已自动回退到项目主数据并暂停自动覆盖保存。'),
            );
          }
          return;
        } catch (_) {
          if (decodedProject != null) {
            _disposePages(decodedProject.pages);
          }
          rethrow;
        }
      }
    } catch (error) {
      loadFailure = error;
      if (!mounted) return;
      setState(() {
        _processing = false;
        _loadFailed = true;
        _loadFailedDialogOpen = true;
      });
      showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: LText('项目无法打开'),
          content: LText(
            '本地项目数据可能已经损坏：$error\n\n为防止覆盖原工程，当前工作区已锁定保存与导入，请返回项目中心或恢复历史备份。',
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                widget.onExitToProjects();
              },
              child: LText('返回项目中心'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                unawaited(_showSavedVersions());
              },
              child: LText('恢复历史版本'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: LText('知道了'),
            ),
          ],
        ),
      ).whenComplete(() {
        if (mounted && _loadFailedDialogOpen) {
          setState(() => _loadFailedDialogOpen = false);
        }
      });
    } finally {
      _projectLoaded = true;
      if (mounted) {
        if (loadSucceeded) {
          McpBridgeController.instance.notifyWorkspaceReady(_activeProjectId);
        } else if (loadFailure != null) {
          McpBridgeController.instance
              .notifyWorkspaceLoadFailed(_activeProjectId, loadFailure);
        }
      }
    }
  }

  final Map<String, String> _fontStorageReferences = {};
  final Map<String, String> _restoredFontRefs = {};
  final Set<String> _storedFontAssets = {};
  Future<void> _persistLocalProject({
    bool forceFull = false,
    bool includeManifest = false,
    bool recordHistory = false,
    bool allowEmpty = false,
  }) async {
    if (_loadFailed) {
      throw StateError('工程加载失败，已禁止覆盖保存原工程');
    }
    if (_overwriteSaveBlocked) {
      throw StateError(
        _overwriteSaveBlockReason ?? '工程加载不完整，已禁止自动覆盖保存原工程',
      );
    }
    if (_applyingVersionRestore) {
      throw StateError('正在恢复历史版本，请稍后再保存');
    }
    // M9-04: Do not enqueue late writes for a project suspended/closing for deletion.
    if (_suspendAutosaveForDelete || _suppressSaveOnDispose) {
      return;
    }
    if (_dragMutated) {
      _finishEdit();
    }
    if (allowEmpty) {
      _allowEmptyProjectPersist = true;
    }
    if (_pages.isEmpty && !allowEmpty && !_canPersistEmptyProject) return;
    final snapshot = _document ?? _captureDocument();
    final revision = _editRevision;
    final styleRev = _embeddedStyleRevision;
    final structural = forceFull || _structureDirty;
    final writeThumb = _thumbnailDirty && _projectThumbnailBase64 != null;
    final thumbnail = writeThumb ? _projectThumbnailBase64 : null;
    final projectId = _activeProjectId;
    final projectName = _projectName;
    final generationAlreadyBound = _boundProjectGenerationId == projectId;
    final boundGeneration =
        generationAlreadyBound ? _boundProjectGeneration : null;
    final now = DateTime.now();
    final shouldRecordHistory = recordHistory ||
        structural ||
        _lastHistorySnapshotAt == null ||
        now.difference(_lastHistorySnapshotAt!) >= const Duration(seconds: 30);
    final forceQueue = recordHistory ||
        includeManifest ||
        writeThumb ||
        structural ||
        styleRev > _persistedEmbeddedStyleRevision;
    // Snapshot embedded custom bubbles/tails synchronously BEFORE enqueuing
    // async persistence so dispose() or mid-session global deletions can
    // never drop embedded assets from a pending save (D02 & R14).
    _retainSessionCustomStyles(_pages);
    final customStyleSnapshot = snapshotReferencedCustomStyles(
      snapshot,
      fallbackBubbles: _sessionCustomBubbles,
      fallbackTails: _sessionCustomTails,
      requireKnownIds: _knownSessionCustomStyleIds,
    );
    // H7-01: Bind the persisted embedded styles actually written to disk for
    // this snapshot so rollback checkpoints always match the saved version even
    // across same-ID global overrides or concurrent edits during slow writes!
    final persistedEmbeddedState = (
      origBubbles:
          Map<String, CustomBubbleStyle>.of(customStyleSnapshot.bubbles),
      origTails: Map<String, CustomTailStyle>.of(customStyleSnapshot.tails),
      sessBubbles:
          Map<String, CustomBubbleStyle>.of(customStyleSnapshot.bubbles),
      sessTails: Map<String, CustomTailStyle>.of(customStyleSnapshot.tails),
      overwriteSaveBlocked: false,
      overwriteSaveBlockReason: null as String?,
      loadFailed: false,
    );
    // Capture before awaiting: one write transaction cannot mix two revisions.
    try {
      await _saveQueue.enqueue(revision, () async {
        if (mounted) {
          _saving = true;
          _saveStatusRevision.value++;
        }
        try {
          // R16-B4 & R17-B4: Pin the project generation token to the original
          // workspace session and snapshot so manual save, autosave, retry, or
          // dispose can NEVER re-acquire a recreated project's new generation.
          int? saveGen = boundGeneration;
          if (!generationAlreadyBound) {
            if (_boundProjectGenerationId == projectId) {
              saveGen = _boundProjectGeneration;
            } else {
              final fetched = await readLocalProjectGeneration(projectId);
              if (projectId == _activeProjectId) {
                _boundProjectGenerationId = projectId;
                _boundProjectGeneration = fetched;
              }
              saveGen = fetched;
            }
          }
          if (supportsIncrementalProjectStorage) {
            if (structural) {
              for (final page in snapshot.pages) {
                var wroteForPage = false;
                final pageBytes = page.bytes;
                final pageKey = '${page.id}:${identityHashCode(pageBytes)}';
                if (forceFull || !_persistedImageKeys.contains(pageKey)) {
                  await saveLocalProjectImage(
                    projectId,
                    page.id,
                    pageBytes,
                    expectedGeneration: saveGen,
                  );
                  _persistedImageKeys.add(pageKey);
                  wroteForPage = true;
                }
                for (final image in page.images) {
                  final assetBytes = image.bytes;
                  final assetKey = '${image.id}:${identityHashCode(assetBytes)}';
                  if (forceFull || !_persistedAssetKeys.contains(assetKey)) {
                    await saveLocalProjectAsset(
                      projectId,
                      image.id,
                      assetBytes,
                      expectedGeneration: saveGen,
                    );
                    _persistedAssetKeys.add(assetKey);
                    wroteForPage = true;
                  }
                }
                if (wroteForPage && mounted) {
                  await Future<void>.delayed(Duration.zero);
                }
              }
            }
            final fontRefs = <String, String>{};
            for (final entry in snapshot.fonts.entries) {
              final cacheKey = '${entry.key}:${identityHashCode(entry.value)}';
              final assetId = _fontStorageReferences.putIfAbsent(
                  cacheKey, () => 'font-${sha256.convert(entry.value)}');
              fontRefs[entry.key] = assetId;
              if (!_storedFontAssets.contains(assetId)) {
                await saveLocalProjectAsset(
                  projectId,
                  assetId,
                  entry.value,
                  expectedGeneration: saveGen,
                );
                _storedFontAssets.add(assetId);
              }
            }
            if (includeManifest || structural || forceFull) {
              await saveLocalProjectManifest(
                projectId,
                projectName,
                encodeProjectManifestFromDocument(
                  snapshot,
                  revision: revision,
                  fontAssetReferences: {..._restoredFontRefs, ...fontRefs},
                  embeddedBubbleStylesOverride: customStyleSnapshot.bubbles,
                  embeddedTailStylesOverride: customStyleSnapshot.tails,
                ),
                thumbnailBase64: thumbnail,
                revision: revision,
                recordHistory: shouldRecordHistory,
                preValidated: true,
                expectedGeneration: saveGen,
              );
              if (shouldRecordHistory) {
                _lastHistorySnapshotAt = DateTime.now();
              }
            }
          } else {
            final pages = snapshot.toPages();
            try {
              await saveLocalProject(
                projectId,
                projectName,
                encodeProject(
                  pages,
                  snapshot.script,
                  fonts: snapshot.fonts,
                  revision: snapshot.revision,
                  embeddedBubbleStylesOverride: customStyleSnapshot.bubbles,
                  embeddedTailStylesOverride: customStyleSnapshot.tails,
                ),
                thumbnailBase64: thumbnail,
                revision: revision,
                expectedGeneration: saveGen,
              );
            } finally {
              _disposePages(pages);
            }
          }
          await saveLocalProjectEdits(
            projectId,
            projectName,
            encodeProjectEditsFromDocument(snapshot, revision: revision),
            thumbnailBase64: null,
            preValidated: true,
            expectedGeneration: saveGen,
          );
          if (projectId == _boundProjectGenerationId &&
              _boundProjectGeneration == 0) {
            _boundProjectGeneration = 1;
          }
          if (writeThumb && identical(_projectThumbnailBase64, thumbnail)) {
            _thumbnailDirty = false;
          }
          // H8-01 & M7-09: Advance rollback checkpoints ONLY inside the writer
          // callback that ACTUALLY committed to disk (never on coalesced
          // RevisionSaveQueue waiters whose snapshot B was superseded by C!).
          if (mounted &&
              !_loadFailed &&
              !_overwriteSaveBlocked &&
              projectId == _activeProjectId) {
            _hadPersistedPages = true;
            _recordSavedCheckpoint(
              savedDocument: snapshot,
              savedEmbeddedState: persistedEmbeddedState,
            );
          }
        } finally {
          if (mounted) {
            _saving = false;
            _saveStatusRevision.value++;
          }
        }
      }, force: forceQueue);
      if (mounted &&
          !_loadFailed &&
          !_overwriteSaveBlocked &&
          !_dragMutated &&
          revision == _editRevision &&
          styleRev == _embeddedStyleRevision) {
        _persistedEmbeddedStyleRevision = styleRev;
        _dirty = false;
        _autoSaveFailed = false;
        _saveError = null;
        if (structural) {
          _structureDirty = false;
          _pruneDocumentAssets();
        }
        _saveStatusRevision.value++;
      } else if (mounted &&
          !_loadFailed &&
          !_overwriteSaveBlocked &&
          styleRev < _embeddedStyleRevision) {
        // R3-H02 & M-02: A newer custom bubble/tail style mutation occurred
        // while this save was in flight; re-arm autosave ONLY if still writable.
        _dirty = true;
        _structureDirty = true;
        _saveStatusRevision.value++;
        _scheduleAutoSave();
      } else if (mounted) {
        _saveStatusRevision.value++;
      }
    } catch (error) {
      if (mounted) {
        _saveError = error.toString();
        if (!_loadFailed && !_overwriteSaveBlocked) {
          _dirty = true;
          _autoSaveFailed = true;
          if (structural || includeManifest || forceFull) {
            _structureDirty = true;
            _persistedImageKeys.clear();
            _persistedAssetKeys.clear();
            _storedFontAssets.clear();
          }
        }
        _saveStatusRevision.value++;
        if (!_autoSaving &&
            !_loadFailed &&
            !_overwriteSaveBlocked &&
            !_isDemoProject) {
          _scheduleAutoSave(_autoSaveRetryDelay);
        }
      }
      rethrow;
    }
  }

  Future<void> _returnToProjects() async {
    if (_switchingProjectLocked) return;
    final returnOwner =
        'return-hub:${DateTime.now().microsecondsSinceEpoch}';
    if (_loadFailed || _overwriteSaveBlocked) {
      // H7-02: Even in read-only protected mode, never abandon already-in-flight
      // restores, open-project persists, or queued disk writes before exiting!
      _autoSaveTimer?.cancel();
      _acquireSwitchLock(returnOwner);
      try {
        final pendingRestore = _activeVersionRestore;
        if (pendingRestore != null) {
          try {
            await pendingRestore;
          } catch (_) {}
        }
        final pendingOpen = _activeOpenProject;
        if (pendingOpen != null) {
          try {
            await pendingOpen;
          } catch (_) {}
        }
        try {
          await _saveQueue.flush();
        } catch (_) {}
        if (mounted) {
          _suppressSaveOnDispose = true;
          ScaffoldMessenger.of(context).clearSnackBars();
          widget.onExitToProjects();
        } else {
          _releaseSwitchLock(returnOwner);
        }
      } catch (_) {
        _releaseSwitchLock(returnOwner);
      }
      return;
    }
    try {
      // M-05: Acquire an owner-scoped switch lock and run the full multi-pass
      // flush loop so concurrent/debounced edits cannot slip past return-to-hub
      // and degrade into fire-and-forget dispose saves.
      await _flushBeforeMcpProjectSwitch(
        lockAfterFlush: true,
        lockOwner: returnOwner,
      );
      if (mounted) {
        _suppressSaveOnDispose = true;
        ScaffoldMessenger.of(context).clearSnackBars();
        widget.onExitToProjects();
      } else {
        _releaseSwitchLock(returnOwner);
      }
    } catch (error) {
      _releaseSwitchLock(returnOwner);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('尚未安全保存，已留在当前项目：$error')));
      }
    }
  }

  void _ensureBubbleIds(
    List<ImagePage> pages, {
    Set<String>? allowedExistingIds,
  }) {
    _syncSessionBubbleIdSeq(pages);
    final seen = <String>{};
    for (final page in pages) {
      final localCounts = <String, int>{};
      for (final caption in page.captions) {
        localCounts.update(caption.bubbleId, (v) => v + 1, ifAbsent: () => 1);
      }
      for (var i = 0; i < page.captions.length; i++) {
        final caption = page.captions[i];
        final rawId = caption.bubbleId;
        final blockedByRetirement = allowedExistingIds != null &&
            rawId.isNotEmpty &&
            !allowedExistingIds.contains(rawId) &&
            (_retiredSessionBubbleIds.contains(rawId) ||
                _reservedSessionBubbleIds.contains(rawId));
        if (rawId.isNotEmpty && !blockedByRetirement && seen.add(rawId)) {
          continue;
        }
        var suffix = _stepSafeBubbleSuffix(
          math.max(i, _sessionBubbleIdSeq),
        );
        var id = '${page.pageId}-b$suffix';
        var guard = 0;
        while (!seen.add(id) ||
            _retiredSessionBubbleIds.contains(id) ||
            _reservedSessionBubbleIds.contains(id) ||
            (allowedExistingIds?.contains(id) ?? false)) {
          if (++guard > 1000000) {
            id = '${page.pageId}-b${DateTime.now().microsecondsSinceEpoch}-$guard';
            seen.add(id);
            break;
          }
          suffix = _stepSafeBubbleSuffix(suffix);
          id = '${page.pageId}-b$suffix';
        }
        _sessionBubbleIdSeq = suffix;
        final migrated = caption.copyWith(bubbleId: id);
        page.captions[i] = migrated;
        if (i < page.placements.length) {
          page.placements[i] = page.placements[i].copyWith(caption: migrated);
        }
        if (caption.bubbleId.isNotEmpty && localCounts[caption.bubbleId] == 1) {
          page.placedImages = [
            for (final image in page.placedImages)
              image.bubbleId == caption.bubbleId
                  ? image.copyWith(bubbleId: id)
                  : image
          ];
        }
      }
    }
  }

  Future<({List<ImagePage> pages, List<String> failed})> _decodePickedImages(
    List<OpenedBinaryFile> pickedFiles, {
    int? targetPageCount,
  }) async {
    final pages = <ImagePage>[];
    final failed = <String>[];
    final previewDimension = previewDimensionForPageCount(
      targetPageCount ?? (_pages.length + pickedFiles.length),
    );
    for (final file in pickedFiles) {
      final name = file.name;
      final bytes = file.bytes;
      try {
        final preview = await decodeImagePreview(
          bytes,
          maxDimension: previewDimension,
        );
        pages.add(
          ImagePage(
            name: name,
            bytes: bytes,
            image: preview.image,
            originalWidth: preview.originalWidth,
            originalHeight: preview.originalHeight,
          ),
        );
      } catch (_) {
        failed.add(name);
      }
    }
    return (pages: pages, failed: failed);
  }

  Future<void> _refreshProjectThumbnail() async {
    if (_pages.isEmpty) {
      // L9-02: Mark explicit empty sentinel so saving clears stale disk/catalog cover.
      _projectThumbnailBase64 = '';
      _thumbnailDirty = true;
      return;
    }
    try {
      _projectThumbnailBase64 = await encodeThumbnailBase64(_pages.first.image);
      _thumbnailDirty = _projectThumbnailBase64 != null;
    } catch (_) {
      // Keep the previous thumbnail if re-encoding fails transiently.
    }
  }

  Future<void> _pickImages({bool replaceProject = false}) async {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    if (_processing || _exporting || _switchingProjectLocked) return;
    final pickEpoch = _projectSessionEpoch;
    final pickProjectId = _activeProjectId;
    final startRevision = _editRevision;
    final initialReplace = replaceProject || _isDemoProject || _pages.isEmpty;
    if (replaceProject && _dirty && _pages.isNotEmpty && !_isDemoProject) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: LText('新建图片项目？'),
          content: LText('这会替换当前工程。请先保存需要保留的修改。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: LText('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: LText('放弃并新建'),
            ),
          ],
        ),
      );
      if (discard != true ||
          !mounted ||
          _projectSessionEpoch != pickEpoch ||
          _activeProjectId != pickProjectId ||
          _switchingProjectLocked ||
          _isReadOnlyProtected) {
        return;
      }
    }
    final pickedFiles = await pickImageFiles();
    if (pickedFiles == null ||
        !mounted ||
        _projectSessionEpoch != pickEpoch ||
        _activeProjectId != pickProjectId ||
        _switchingProjectLocked ||
        _isReadOnlyProtected) {
      return;
    }
    _setProcessing(true);
    late ({List<ImagePage> pages, List<String> failed}) decoded;
    try {
      decoded = await _decodePickedImages(
        pickedFiles,
        targetPageCount: initialReplace
            ? pickedFiles.length
            : _pages.length + pickedFiles.length,
      );
    } finally {
      _setProcessing(false);
    }
    final pages = decoded.pages;
    final failed = decoded.failed;
    if (!mounted ||
        _projectSessionEpoch != pickEpoch ||
        _activeProjectId != pickProjectId ||
        _switchingProjectLocked ||
        _isReadOnlyProtected) {
      _disposePages(pages);
      return;
    }
    if (pages.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: LText('没有读取到有效图片，请检查文件格式或文件是否损坏。')));
      return;
    }
    pages.sort((a, b) => compareNaturalNames(a.name, b.name));
    final List<ImagePage>? orderedPages =
        pages.length == 1 ? pages : await _confirmImageOrder(pages);
    if (orderedPages == null ||
        !mounted ||
        _projectSessionEpoch != pickEpoch ||
        _activeProjectId != pickProjectId ||
        _switchingProjectLocked ||
        _isReadOnlyProtected) {
      if (orderedPages != null) _disposePages(pages);
      return;
    }
    // H-02: Re-evaluate replace semantics against LIVE project state right
    // before committing. If explicit replaceProject was requested while a
    // concurrent MCP/user mutation changed the project, abort instead of
    // silently wiping newly added pages; if adding into an initially empty
    // project that gained pages (e.g. via MCP) while the order dialog was open,
    // append instead of replacing.
    if (replaceProject && _editRevision != startRevision) {
      _disposePages(pages);
      ScaffoldMessenger.of(context).showSnackBar(
        _quickFeedback('操作期间工程已被其他操作修改，已取消替换导入以防丢失内容，请重试'),
      );
      return;
    }
    final effectiveReplace = replaceProject || _isDemoProject || _pages.isEmpty;
    final existingCount = effectiveReplace ? 0 : _pages.length;
    final selectedPageId = orderedPages.first.pageId;
    final replacedPages =
        effectiveReplace ? List<ImagePage>.of(_pages) : const <ImagePage>[];
    final replacedBubbleIds = <String>[
      for (final p in replacedPages)
        for (final b in p.placements) b.caption.bubbleId,
    ];
    final prevFirstId = _pages.isEmpty ? null : _pages.first.pageId;
    _clearActiveSourceImage();
    _finishEdit();
    _remember(label: effectiveReplace ? '替换图片' : '添加图片');
    setState(() {
      // M9-02 (Round 10): Retire every bubble ID from pages replaced by
      // "清空图片并重新导入" so old IDs cannot be reused on newly imported pages.
      for (final id in replacedBubbleIds) {
        _recordBubbleRemoved(id);
      }
      _cancelActiveDrag();
      final merged = mergeImagePages(
        _pages,
        orderedPages,
        replace: effectiveReplace,
      );
      _pages
        ..clear()
        ..addAll(merged);
      if (effectiveReplace) _pruneMultiSelected();
      _selectedPage = _pages.indexWhere(
        (page) => page.pageId == selectedPageId,
      );
      _selectedBubble = 0;
      _selectedImage = 0;
      _canvasSelection = _CanvasSelection.none;
      _selectionVisible = false;
      _tailEditMode = false;
      _processing = false;
      _hadPersistedPages = true;
      _structureDirty = true;
      _isDemoProject = false;
      _markDirty();
    });
    unawaited(_loadSelectedPageSource());
    _disposePagesSafely(replacedPages);
    if (effectiveReplace ||
        prevFirstId == null ||
        _pages.first.pageId != prevFirstId) {
      await _refreshProjectThumbnail();
    }
    try {
      await _persistLocalProject(includeManifest: true, recordHistory: true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('图片已添加，但自动保存失败：$error')),
        );
      }
      return;
    }
    if (mounted) {
      final messages = <String>[
        '${effectiveReplace ? '已导入' : '已添加'} ${pages.length} 张图片，项目共 ${_pages.length} 张。',
        if (failed.isNotEmpty) '跳过 ${failed.length} 个无法读取的文件。',
        '${orderedPages.length} 张图片已按确认顺序放在第 ${existingCount + 1}–${existingCount + orderedPages.length} 位。',
      ];
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: LText(messages.join(' '))));
    }
  }

  Future<void> _insertImagesAt(
    int insertIndex, {
    String? anchorPageId,
    bool insertBeforeAnchor = false,
  }) async {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    if (_processing || _exporting || _switchingProjectLocked) return;
    final insertEpoch = _projectSessionEpoch;
    final insertProjectId = _activeProjectId;
    final targetIndex = insertIndex.clamp(0, _pages.length);
    final anchorAfterPageId = (targetIndex > 0 && targetIndex - 1 < _pages.length)
        ? _pages[targetIndex - 1].pageId
        : null;
    final anchorBeforePageId =
        targetIndex < _pages.length ? _pages[targetIndex].pageId : null;
    final pickedFiles = await pickImageFiles(allowMultiple: true);
    if (pickedFiles == null ||
        pickedFiles.isEmpty ||
        !mounted ||
        _projectSessionEpoch != insertEpoch ||
        _activeProjectId != insertProjectId ||
        _switchingProjectLocked ||
        _isReadOnlyProtected) {
      return;
    }
    _setProcessing(true);
    late ({List<ImagePage> pages, List<String> failed}) decoded;
    try {
      decoded = await _decodePickedImages(pickedFiles);
    } finally {
      _setProcessing(false);
    }
    final pages = decoded.pages;
    final failed = decoded.failed;
    if (!mounted ||
        _projectSessionEpoch != insertEpoch ||
        _activeProjectId != insertProjectId ||
        _switchingProjectLocked ||
        _isReadOnlyProtected) {
      _disposePages(pages);
      return;
    }
    if (pages.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: LText('没有读取到有效图片，请检查文件格式或文件是否损坏。')));
      return;
    }
    pages.sort((a, b) => compareNaturalNames(a.name, b.name));
    final List<ImagePage>? orderedPages = pages.length == 1
        ? pages
        : await _confirmImageOrder(
            pages,
            title: '确认插入图片顺序',
            confirmLabel: '确认插入',
          );
    if (orderedPages == null ||
        !mounted ||
        _projectSessionEpoch != insertEpoch ||
        _activeProjectId != insertProjectId ||
        _switchingProjectLocked ||
        _isReadOnlyProtected) {
      if (orderedPages != null) _disposePages(pages);
      return;
    }
    // M8-04 & L9-03: Honor explicit menu anchor semantics ("before X" vs
    // "after X"). If the user explicitly targeted anchor X and X was removed
    // while picking files, cancel cleanly instead of silently inserting at a
    // different neighbor page!
    var safeInsertAt = targetIndex.clamp(0, _pages.length);
    if (anchorPageId != null) {
      final explicitIdx = _pages.indexWhere((p) => p.pageId == anchorPageId);
      if (explicitIdx < 0) {
        _disposePages(pages);
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(_quickFeedback('目标锚点图片已被移除，已取消插入'));
        }
        return;
      }
      safeInsertAt = insertBeforeAnchor ? explicitIdx : explicitIdx + 1;
    } else {
      if (anchorBeforePageId != null) {
        final beforeIdx =
            _pages.indexWhere((p) => p.pageId == anchorBeforePageId);
        if (beforeIdx >= 0) {
          safeInsertAt = beforeIdx;
        } else if (anchorAfterPageId != null) {
          final afterIdx =
              _pages.indexWhere((p) => p.pageId == anchorAfterPageId);
          if (afterIdx >= 0) safeInsertAt = afterIdx + 1;
        }
      } else if (anchorAfterPageId != null) {
        final afterIdx =
            _pages.indexWhere((p) => p.pageId == anchorAfterPageId);
        if (afterIdx >= 0) safeInsertAt = afterIdx + 1;
      }
    }
    safeInsertAt = safeInsertAt.clamp(0, _pages.length);
    final selectedPageId = orderedPages.first.pageId;
    _clearActiveSourceImage();
    _finishEdit();
    _remember(label: '插入图片');
    setState(() {
      final merged = insertImagePages(
        _pages,
        orderedPages,
        insertAt: safeInsertAt,
      );
      _pages
        ..clear()
        ..addAll(merged);
      _selectedPage = _pages.indexWhere(
        (page) => page.pageId == selectedPageId,
      );
      _selectedBubble = 0;
      _selectedImage = 0;
      _canvasSelection = _CanvasSelection.none;
      _selectionVisible = false;
      _tailEditMode = false;
      _hadPersistedPages = true;
      _isDemoProject = false;
      _structureDirty = true;
      _markDirty();
    });
    unawaited(_loadSelectedPageSource());
    if (safeInsertAt == 0 || _projectThumbnailBase64 == null) {
      await _refreshProjectThumbnail();
    }
    try {
      await _persistLocalProject(includeManifest: true, recordHistory: true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('图片已插入，但自动保存失败：$error')),
        );
      }
      return;
    }
    if (mounted) {
      final startPos = safeInsertAt + 1;
      final endPos = safeInsertAt + orderedPages.length;
      final posText = startPos == endPos ? '第 $startPos 位' : '第 $startPos–$endPos 位';
      final messages = <String>[
        '已在$posText插入 ${orderedPages.length} 张图片，项目共 ${_pages.length} 张；可撤销',
        if (failed.isNotEmpty) '跳过 ${failed.length} 个无法读取的文件。',
      ];
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: LText(messages.join(' ')),
          action: SnackBarAction(
            label: tr('撤销'),
            onPressed: _undo,
          ),
        ),
      );
    }
  }

  Future<void> _replacePageImage(int index) async {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    if (_processing ||
        _exporting ||
        _switchingProjectLocked ||
        index < 0 ||
        index >= _pages.length) {
      return;
    }
    // R10 & R4-M01: Pin project epoch and target pageId BEFORE picking/decoding,
    // and ALWAYS reset `_processing` via `finally` so an epoch-invalidated
    // early return (e.g. failed close during decode) never leaves the UI stuck.
    final replaceEpoch = _projectSessionEpoch;
    final replaceProjectId = _activeProjectId;
    final targetPageId = _pages[index].pageId;
    final pickedFiles = await pickImageFiles(allowMultiple: false);
    if (pickedFiles == null ||
        pickedFiles.isEmpty ||
        !mounted ||
        _projectSessionEpoch != replaceEpoch ||
        _activeProjectId != replaceProjectId ||
        _switchingProjectLocked ||
        _isReadOnlyProtected) {
      return;
    }
    _setProcessing(true);
    late ({List<ImagePage> pages, List<String> failed}) decoded;
    try {
      decoded = await _decodePickedImages(
        [pickedFiles.first],
        targetPageCount: _pages.length,
      );
    } finally {
      _setProcessing(false);
    }
    if (!mounted ||
        _projectSessionEpoch != replaceEpoch ||
        _activeProjectId != replaceProjectId ||
        _switchingProjectLocked ||
        _isReadOnlyProtected) {
      _disposePages(decoded.pages);
      return;
    }
    if (decoded.pages.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: LText('没有读取到有效图片，请检查文件格式或文件是否损坏。')));
      return;
    }
    final replacement = decoded.pages.first;
    final currentIdx = _pages.indexWhere((p) => p.pageId == targetPageId);
    if (currentIdx < 0) {
      replacement.dispose();
      return;
    }
    final target = _pages[currentIdx];
    var keepAnnotations = true;
    final hasAnnotations =
        target.placements.isNotEmpty || target.placedImages.isNotEmpty;
    if (hasAnnotations) {
      final sameSize = target.originalWidth == replacement.originalWidth &&
          target.originalHeight == replacement.originalHeight;
      final choice = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: LText('替换第 ${currentIdx + 1} 张图片'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${target.name} (${target.originalWidth}×${target.originalHeight}) → ${replacement.name} (${replacement.originalWidth}×${replacement.originalHeight})',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              LText(
                sameSize
                    ? '当前页已有 ${target.placements.length} 条字幕和 ${target.placedImages.length} 个图片元素，请选择替换方式：'
                    : '新图与原图尺寸不同。选择保留现有字幕时，气泡与图片元素将按新图比例自动缩放对齐。',
                style: const TextStyle(fontSize: 13, height: 1.45),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: LText('取消'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(context, false),
              child: LText('替换并清空该页字幕'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: LText('替换并保留现有字幕'),
            ),
          ],
        ),
      );
      if (choice == null ||
          !mounted ||
          _projectSessionEpoch != replaceEpoch ||
          _activeProjectId != replaceProjectId ||
          _switchingProjectLocked ||
          _isReadOnlyProtected) {
        replacement.dispose();
        return;
      }
      keepAnnotations = choice;
    }
    final liveIndex = _pages.indexWhere((p) => p.pageId == targetPageId);
    if (liveIndex < 0) {
      replacement.dispose();
      return;
    }
    final oldPage = _pages[liveIndex];
    final removedBubbleIds = keepAnnotations
        ? const <String>{}
        : oldPage.placements.map((b) => b.caption.bubbleId).toSet();
    _clearActiveSourceImage();
    _finishEdit();
    _remember(label: '替换图片');
    setState(() {
      final updated = replaceImagePageAt(
        _pages,
        liveIndex,
        replacement,
        keepAnnotations: keepAnnotations,
      );
      _pages
        ..clear()
        ..addAll(updated);
      if (removedBubbleIds.isNotEmpty) {
        _multiSelected.removeAll(removedBubbleIds);
        for (final id in removedBubbleIds) {
          _recordBubbleRemoved(id);
        }
      }
      _cancelActiveDrag();
      _selectedPage = liveIndex.clamp(0, _pages.length - 1);
      _selectedBubble = 0;
      _selectedImage = 0;
      _canvasSelection = _CanvasSelection.none;
      _selectionVisible = false;
      _tailEditMode = false;
      _hadPersistedPages = true;
      _isDemoProject = false;
      _structureDirty = true;
      _markDirty();
    });
    _disposePagesSafely([oldPage]);
    unawaited(_loadSelectedPageSource());
    if (liveIndex == 0) {
      await _refreshProjectThumbnail();
    }
    try {
      await _persistLocalProject(includeManifest: true, recordHistory: true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('图片已替换，但自动保存失败：$error')),
        );
      }
      return;
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: LText('已替换第 ${liveIndex + 1} 张图片；可撤销'),
          action: SnackBarAction(
            label: tr('撤销'),
            onPressed: _undo,
          ),
        ),
      );
    }
  }

  Future<void> _deletePageAt(int index) async {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    if (_processing ||
        _exporting ||
        _switchingProjectLocked ||
        index < 0 ||
        index >= _pages.length) {
      return;
    }
    final deleteEpoch = _projectSessionEpoch;
    final deleteProjectId = _activeProjectId;
    final target = _pages[index];
    final targetPageId = target.pageId;
    final hasAnnotations =
        target.placements.isNotEmpty || target.placedImages.isNotEmpty;
    if (hasAnnotations) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: LText('删除第 ${index + 1} 张图片？'),
          content: LText(
            '“${target.name}”包含 ${target.placements.length} 条字幕和 ${target.placedImages.length} 个图片元素。删除后可通过撤销恢复。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: LText('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.warning),
              onPressed: () => Navigator.pop(context, true),
              child: LText('删除图片'),
            ),
          ],
        ),
      );
      if (confirmed != true ||
          !mounted ||
          _projectSessionEpoch != deleteEpoch ||
          _activeProjectId != deleteProjectId ||
          _switchingProjectLocked ||
          _isReadOnlyProtected) {
        return;
      }
    }
    final liveIndex = _pages.indexWhere((p) => p.pageId == targetPageId);
    if (liveIndex < 0) return;
    final removedPage = _pages[liveIndex];
    final removedBubbleIds =
        removedPage.placements.map((b) => b.caption.bubbleId).toSet();
    _clearActiveSourceImage();
    _finishEdit();
    _remember(label: '删除图片');
    final removal = removeImagePageAt(
      _pages,
      liveIndex,
      selectedPage: _selectedPage,
    );
    setState(() {
      _pages
        ..clear()
        ..addAll(removal.pages);
      if (removedBubbleIds.isNotEmpty) {
        _multiSelected.removeAll(removedBubbleIds);
        for (final id in removedBubbleIds) {
          _recordBubbleRemoved(id);
        }
      }
      _cancelActiveDrag();
      _selectedPage = removal.nextSelectedPage;
      _selectedBubble = 0;
      _selectedImage = 0;
      _canvasSelection = _CanvasSelection.none;
      _selectionVisible = false;
      _tailEditMode = false;
      _structureDirty = true;
      _markDirty();
    });
    _disposePagesSafely([removedPage]);
    unawaited(_loadSelectedPageSource());
    if (liveIndex == 0 || _pages.isEmpty) {
      await _refreshProjectThumbnail();
    }
    try {
      await _persistLocalProject(
        includeManifest: true,
        recordHistory: true,
        allowEmpty: _canPersistEmptyProject,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('图片已删除，但自动保存失败：$error')),
        );
      }
      return;
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: LText(
            '已删除第 ${liveIndex + 1} 张图片“${removedPage.name}”，剩余 ${_pages.length} 张；可撤销',
          ),
          action: SnackBarAction(
            label: tr('撤销'),
            onPressed: _undo,
          ),
        ),
      );
    }
  }

  String _encodeFrozenPageAction(String action, String pageId) => jsonEncode({
        'a': action,
        'p': pageId,
        'proj': _activeProjectId,
        'e': _projectSessionEpoch,
      });

  Future<void> _handleFrozenPageActionPayload(String payload) async {
    if (payload == 'replace_all') {
      await _pickImages(replaceProject: true);
      return;
    }
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map<String, dynamic>) {
        final action = decoded['a']?.toString() ?? '';
        final targetPageId = decoded['p']?.toString() ?? '';
        final proj = decoded['proj']?.toString() ?? '';
        final epoch = (decoded['e'] as num?)?.toInt();
        if (action.isEmpty || targetPageId.isEmpty) return;
        if (!mounted ||
            proj != _activeProjectId ||
            epoch != _projectSessionEpoch ||
            _switchingProjectLocked ||
            _processing) {
          if (mounted && !_switchingProjectLocked) {
            ScaffoldMessenger.of(context)
                .showSnackBar(_quickFeedback('工程状态已变化，已取消该页面操作'));
          }
          return;
        }
        await _handlePageActionById(targetPageId, action);
        return;
      }
    } catch (_) {
      // Fallback for non-JSON action payloads if ever invoked directly.
    }
    if (_pages.isNotEmpty) {
      final currentIndex = _selectedPage.clamp(0, _pages.length - 1);
      await _handlePageAction(currentIndex, payload);
    }
  }

  List<PopupMenuEntry<String>> _pageActionMenuItems({
    String? freezeForPageId,
  }) {
    String val(String action) => freezeForPageId != null
        ? _encodeFrozenPageAction(action, freezeForPageId)
        : action;
    return [
      PopupMenuItem(
        value: val('insert_before'),
        child: Row(
          children: [
            const Icon(Icons.vertical_align_top, size: 17),
            const SizedBox(width: 8),
            LText('在此前插入图片'),
          ],
        ),
      ),
      PopupMenuItem(
        value: val('insert_after'),
        child: Row(
          children: [
            const Icon(Icons.vertical_align_bottom, size: 17),
            const SizedBox(width: 8),
            LText('在此后插入图片'),
          ],
        ),
      ),
      PopupMenuItem(
        value: val('replace'),
        child: Row(
          children: [
            const Icon(Icons.swap_horiz, size: 17),
            const SizedBox(width: 8),
            LText('替换此图片'),
          ],
        ),
      ),
      const PopupMenuDivider(),
      PopupMenuItem(
        value: val('delete'),
        child: Row(
          children: [
            Icon(Icons.delete_outline, size: 17, color: AppColors.warning),
            const SizedBox(width: 8),
            LText(
              '删除此图片',
              style: const TextStyle(color: AppColors.warning),
            ),
          ],
        ),
      ),
    ];
  }

  Future<void> _showPageContextMenu(Offset globalPosition, int index) async {
    if (index < 0 || index >= _pages.length) return;
    // M6-01: Pin target pageId + session/project BEFORE opening the async
    // context menu so concurrent MCP page insertions/reorders never redirect
    // delete/replace/insert onto the wrong page!
    final targetPageId = _pages[index].pageId;
    final menuEpoch = _projectSessionEpoch;
    final menuProjectId = _activeProjectId;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        globalPosition & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: _pageActionMenuItems(),
    );
    if (action == null || !mounted) return;
    if (menuEpoch != _projectSessionEpoch ||
        menuProjectId != _activeProjectId ||
        _switchingProjectLocked ||
        _processing) {
      if (!_switchingProjectLocked) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_quickFeedback('工程状态已变化，已取消该页面操作'));
      }
      return;
    }
    await _handlePageActionById(targetPageId, action);
  }

  Future<void> _handlePageActionById(String targetPageId, String action) async {
    final liveIndex = _pages.indexWhere((p) => p.pageId == targetPageId);
    if (liveIndex < 0) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_quickFeedback('目标图片已被移除，操作已取消'));
      }
      return;
    }
    await _handlePageAction(liveIndex, action);
  }

  Future<void> _handlePageAction(int index, String action) async {
    if (index < 0 || index >= _pages.length) return;
    final anchorId = _pages[index].pageId;
    switch (action) {
      case 'insert_before':
        await _insertImagesAt(
          index,
          anchorPageId: anchorId,
          insertBeforeAnchor: true,
        );
      case 'insert_after':
        await _insertImagesAt(
          index + 1,
          anchorPageId: anchorId,
          insertBeforeAnchor: false,
        );
      case 'replace':
        await _replacePageImage(index);
      case 'delete':
        await _deletePageAt(index);
    }
  }

  Future<List<ImagePage>?> _confirmImageOrder(
    List<ImagePage> source, {
    String title = '确认图片顺序',
    String confirmLabel = '确认此顺序',
  }) async {
    final ordered = [...source];
    // Use an explicit DialogRoute so cancelled pages are only disposed AFTER
    // the dialog's exit animation completes (preventing RawImage paint crash).
    final route = DialogRoute<List<ImagePage>>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: LText(title),
          content: workspaceDialogContent(
            context,
            maxWidth: 620,
            maxHeight: 480,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LText('当前默认按文件名自然排序；可以拖动调整。字幕将严格按确认后的第 1、2、3 张依次对应。'),
                const SizedBox(height: 12),
                Expanded(
                  child: ReorderableListView.builder(
                    itemCount: ordered.length,
                    onReorder: (oldIndex, newIndex) {
                      setDialogState(() {
                        if (newIndex > oldIndex) newIndex--;
                        final page = ordered.removeAt(oldIndex);
                        ordered.insert(newIndex, page);
                      });
                    },
                    itemBuilder: (context, index) {
                      final page = ordered[index];
                      return ListTile(
                        key: ValueKey(page.pageId),
                        leading: SizedBox(
                          width: 54,
                          height: 54,
                          child: RawImage(image: page.image, fit: BoxFit.cover),
                        ),
                        title: Text('${index + 1}. ${page.name}'),
                        subtitle: LText(
                          '${page.originalWidth} × ${page.originalHeight} px',
                        ),
                        trailing: const Icon(Icons.drag_handle),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: LText('取消导入'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, [...ordered]),
              child: LText(confirmLabel),
            ),
          ],
        ),
      ),
    );
    unawaited(route.completed.then((result) {
      if (result == null) {
        _disposePages(source);
      }
    }));
    return Navigator.of(context, rootNavigator: true)
        .push<List<ImagePage>>(route);
  }

  Future<void> _resolveFontsOnCandidatePages(
    List<ImagePage> candidates,
    Map<String, Uint8List> extraFontBytes,
  ) async {
    await FontLibrary.instance.ensureFallbackFontsLoaded();
    for (final page in candidates) {
      for (var i = 0; i < page.placements.length; i++) {
        final bubble = page.placements[i];
        final result = await FontLibrary.instance.resolve(
          bubble.fontFamily,
          assetId: bubble.fontAssetId,
          text: bubble.caption.text,
        );
        final asset = result.asset;
        if (asset == null || result.missingFont) continue;
        page.placements[i] = bubble.copyWith(
          fontFamily: asset.runtimeFamily,
          fontAssetId: asset.id,
          fontDisplayName: asset.displayName,
        );
        if (asset.record.source != FontSource.builtIn) {
          extraFontBytes[asset.runtimeFamily] = asset.bytes;
        }
      }
    }
  }

  Future<void> _resolveDocumentFonts() async {
    // R11: Snapshot (epoch, pageId, bubbleId, fontFamily, fontAssetId) before
    // awaiting font lookups and patch ONLY typography metadata onto the live
    // bubble so concurrent user text/geometry edits are never overwritten.
    final epoch = _projectSessionEpoch;
    final targets = <({
      String pageId,
      String bubbleId,
      String fontFamily,
      String? fontAssetId,
      String text,
    })>[
      for (final page in _pages)
        for (final bubble in page.placements)
          (
            pageId: page.pageId,
            bubbleId: bubble.caption.bubbleId,
            fontFamily: bubble.fontFamily,
            fontAssetId: bubble.fontAssetId,
            text: bubble.caption.text,
          ),
    ];
    await FontLibrary.instance.ensureFallbackFontsLoaded();
    var resolvedAny = false;
    for (final target in targets) {
      if (!mounted || _projectSessionEpoch != epoch) return;
      final hadCached = FontLibrary.instance.resolveCached(
            target.fontFamily,
            assetId: target.fontAssetId,
            text: target.text,
          ) !=
          null;
      final result = await FontLibrary.instance.resolve(
        target.fontFamily,
        assetId: target.fontAssetId,
        text: target.text,
      );
      if (!mounted || _projectSessionEpoch != epoch) return;
      final asset = result.asset;
      if (asset == null || result.missingFont) continue;
      if (!hadCached) resolvedAny = true;
      final page =
          _pages.where((p) => p.pageId == target.pageId).firstOrNull;
      if (page == null) continue;
      final liveIdx = page.placements
          .indexWhere((b) => b.caption.bubbleId == target.bubbleId);
      if (liveIdx < 0) continue;
      final liveBubble = page.placements[liveIdx];
      // Skip if user already changed the bubble's font during async lookup.
      if (liveBubble.fontFamily != target.fontFamily ||
          liveBubble.fontAssetId != target.fontAssetId) {
        continue;
      }
      final changed = liveBubble.fontFamily != asset.runtimeFamily ||
          liveBubble.fontAssetId != asset.id ||
          liveBubble.fontDisplayName != asset.displayName;
      if (changed) {
        page.placements[liveIdx] = liveBubble.copyWith(
          fontFamily: asset.runtimeFamily,
          fontAssetId: asset.id,
          fontDisplayName: asset.displayName,
        );
        resolvedAny = true;
      }
      if (asset.record.source != FontSource.builtIn) {
        _fontBytes[asset.runtimeFamily] = asset.bytes;
        _structureDirty = true;
        resolvedAny = true;
      }
    }
    if (resolvedAny && mounted && _projectSessionEpoch == epoch) {
      clearTextLayoutCache();
      _canvasRevision.value++;
      setState(() {});
    }
  }

  void _syncBoundImagesForBubbleChange(
    ImagePage page,
    BubblePlacement before,
    BubblePlacement next,
  ) {
    if (page.placedImages.isEmpty) return;
    if (before.x == next.x &&
        before.y == next.y &&
        before.width == next.width &&
        before.height == next.height) {
      return;
    }
    final bubbleId = next.caption.bubbleId;
    final scaleX = before.width == 0 ? 1.0 : next.width / before.width;
    final scaleY = before.height == 0 ? 1.0 : next.height / before.height;
    var mutated = false;
    final updated = <PlacedImage>[];
    for (final image in page.placedImages) {
      if (image.bubbleId != bubbleId) {
        updated.add(image);
        continue;
      }
      mutated = true;
      updated.add(
        image.copyWith(
          x: next.x + (image.x - before.x) * scaleX,
          y: next.y + (image.y - before.y) * scaleY,
          width: image.width * scaleX,
          height: image.height * scaleY,
        ),
      );
    }
    if (mutated) {
      page.placedImages = updated;
    }
  }

  List<String> _validateCandidateAiBubblePolicy(
    List<ImagePage> candidates, {
    required Map<String, BubblePlacement> existingById,
    required Set<String> incomingIds,
    required bool applyStyle,
  }) {
    final toValidate = <({
      BubbleShape shape,
      String? customStyleId,
      String label,
    })>[];
    for (var p = 0; p < candidates.length; p++) {
      final placements = candidates[p].placements;
      for (var b = 0; b < placements.length; b++) {
        final item = placements[b];
        final id = item.caption.bubbleId;
        final existing = existingById[id];
        // Concurrently added bubbles not present in the script are untouched.
        if (existing != null &&
            id.isNotEmpty &&
            !incomingIds.contains(id) &&
            item.shape == existing.shape &&
            item.customBubbleStyleId == existing.customBubbleStyleId) {
          continue;
        }
        // When style import is disabled, untouched existing bubbles keep their
        // pre-existing style and must not be falsely blocked.
        if (!applyStyle &&
            existing != null &&
            item.shape == existing.shape &&
            item.customBubbleStyleId == existing.customBubbleStyleId) {
          continue;
        }
        toValidate.add((
          shape: item.shape,
          customStyleId: item.customBubbleStyleId,
          label: '第 ${p + 1} 页气泡 ${b + 1}',
        ));
      }
    }
    if (toValidate.isEmpty) return const [];
    return _settings.aiBubblePolicy.validateBubbles(
      toValidate,
      CustomBubbleLibrary.instance.styles,
    );
  }

  void _syncPlacedImagesForMergedBubbles(
    ImagePage page,
    List<BubblePlacement> oldPlacements,
    List<BubblePlacement> placements,
  ) {
    final ids = placements.map((b) => b.caption.bubbleId).toSet();
    final oldById = {for (final b in oldPlacements) b.caption.bubbleId: b};
    final nextById = {for (final b in placements) b.caption.bubbleId: b};
    page.placedImages = [
      for (final image in page.placedImages)
        if (image.bubbleId != null && !ids.contains(image.bubbleId))
          image.copyWith(bubbleId: null)
        else if (oldById[image.bubbleId] case final before?)
          if (nextById[image.bubbleId] case final next?)
            image.copyWith(
              x: next.x +
                  (image.x - before.x) *
                      (before.width == 0 ? 1.0 : next.width / before.width),
              y: next.y +
                  (image.y - before.y) *
                      (before.height == 0 ? 1.0 : next.height / before.height),
              width: image.width *
                  (before.width == 0 ? 1.0 : next.width / before.width),
              height: image.height *
                  (before.height == 0 ? 1.0 : next.height / before.height),
            )
          else
            image
        else
          image,
    ];
  }

  bool _autoArrange({
    ScriptImportOptions options = const ScriptImportOptions(),
    String? baselineSource,
    List<String>? outWarnings,
  }) {
    final parsed = parseCaptionScript(_script.text);
    final existingById = {
      for (final p in _pages)
        for (final b in p.placements)
          if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId: b,
    };
    final blocking = validateScriptForPages(parsed, _pages);
    if (blocking.isNotEmpty) {
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: LText('字幕脚本无法应用'),
          content: LText(blocking.take(8).join('\n\n')),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: LText('返回修改'),
            ),
          ],
        ),
      );
      return false;
    }
    final baseline =
        parseCaptionScript(baselineSource ?? buildBcsScript(_pages));
    final globalBaselineById = {
      for (final sec in baseline.sections)
        for (final cap in sec.captions)
          if (cap.bubbleId.isNotEmpty) cap.bubbleId: cap,
    };
    final globalIncomingIds = {
      for (final sec in parsed.sections)
        for (final cap in sec.captions)
          if (cap.bubbleId.isNotEmpty) cap.bubbleId,
    };
    final migratedLegacy = parsed.sections.any(
      (section) => section.legacyHeader,
    );
    final candidates = _captureDocument().toPages();
    final beforeFlat = _pages.expand((p) => p.placements).toList();
    try {
      for (var pageIndex = 0; pageIndex < candidates.length; pageIndex++) {
        final page = candidates[pageIndex];
        final incoming = parsed.sections[pageIndex].captions;
        final generated = _engine.arrange(
          incoming,
          imageWidth: page.originalWidth,
          imageHeight: page.originalHeight,
          defaultTextSizeMode: _settings.defaultTextSizeMode,
          defaultManualFontSize: _settings.defaultManualFontSize,
        );
        final oldPlacements = page.placements;
        final placements = baselineSource == null
            ? preserveEditedPlacements(oldPlacements, generated, incoming)
            : mergeScriptPlacements(
                oldPlacements,
                generated,
                pageIndex < baseline.sections.length
                    ? baseline.sections[pageIndex].captions
                    : const [],
                options: options,
                scriptVersion: parsed.version,
                globalCurrentById: existingById,
                globalBaselineById: globalBaselineById,
                globalIncomingIds: globalIncomingIds,
              );
        final changed = page.captions.length != incoming.length ||
            List.generate(
              incoming.length,
              (i) =>
                  i >= page.captions.length ||
                  page.captions[i].speaker != incoming[i].speaker ||
                  page.captions[i].text != incoming[i].text,
            ).any((value) => value);
        page
          ..captions = placements.map((b) => b.caption).toList()
          ..placements = placements;
        _syncPlacedImagesForMergedBubbles(page, oldPlacements, placements);
        if (changed) page.approved = false;
      }
      // M9-02 (Round 11): Never allow newly added script bubbles to reuse
      // retired/reserved bubble IDs from previously deleted/replaced pages.
      _ensureBubbleIds(
        candidates,
        allowedExistingIds: existingById.keys.toSet(),
      );
      final merged = mergeLinkedStyleChanges(
          beforeFlat, candidates.expand((p) => p.placements).toList(),
          applyStyle: options.style);
      var offset = 0;
      for (final page in candidates) {
        final count = page.placements.length;
        page.placements = merged.sublist(offset, offset + count);
        page.captions = page.placements.map((b) => b.caption).toList();
        offset += count;
      }
      final policyErrors = _validateCandidateAiBubblePolicy(
        candidates,
        existingById: existingById,
        incomingIds: globalIncomingIds,
        applyStyle: options.style,
      );
      if (policyErrors.isNotEmpty) {
        _disposePages(candidates);
        showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: LText('字幕脚本无法应用'),
            content: LText(policyErrors.take(8).join('\n\n')),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: LText('返回修改'),
              ),
            ],
          ),
        );
        return false;
      }
    } catch (error) {
      _disposePages(candidates);
      _script.text = buildBcsScript(_pages);
      showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
                  title: const Text('脚本未应用，当前项目保持不变'),
                  content: Text(error.toString()),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('返回修改'))
                  ]));
      return false;
    }
    final oldPages = List<ImagePage>.of(_pages);
    final oldIds = <String>{
      for (final p in oldPages)
        for (final b in p.placements)
          if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId,
    };
    final nextIds = <String>{
      for (final p in candidates)
        for (final b in p.placements)
          if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId,
    };
    _remember(label: '应用字幕脚本');
    setState(() {
      for (final id in oldIds.difference(nextIds)) {
        _recordBubbleRemoved(id);
      }
      _cancelActiveDrag();
      _pages
        ..clear()
        ..addAll(candidates);
      _pruneMultiSelected();
      _selectedBubble = 0;
      _selectionVisible = false;
      _canvasSelection = _CanvasSelection.none;
      _tailEditMode = false;
      _markDirty();
    });
    _disposePagesSafely(oldPages);
    if (migratedLegacy) _script.text = buildBcsScript(_pages);
    if (mounted && (parsed.warnings.isNotEmpty || migratedLegacy)) {
      final messages = <String>[
        if (migratedLegacy) '旧版文件名脚本已按段落出现顺序迁移为 v3；文件名不再参与匹配。',
        ...parsed.warnings.take(3),
        if (parsed.warnings.length > 3)
          '另有 ${parsed.warnings.length - 3} 条格式警告。',
      ];
      if (outWarnings != null) {
        outWarnings.addAll(messages);
      } else {
        showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: LText('字幕格式检查'),
            content: LText(messages.join('\n\n')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: LText('知道了'),
              ),
            ],
          ),
        );
      }
    }
    return true;
  }

  int _applyGeometricLayout(List<ImagePage> pages, {Set<String>? ids}) {
    var count = 0;
    for (final page in pages) {
      final slots = [
        for (var i = 0; i < page.placements.length; i++)
          if (ids == null || ids.contains(page.placements[i].caption.bubbleId))
            i
      ];
      if (slots.isEmpty) continue;
      final generated = _engine.arrange([
        for (final slot in slots)
          CaptionLine(
              speaker: '',
              text: page.placements[slot].caption.text,
              bubbleId: page.placements[slot].caption.bubbleId)
      ], imageWidth: page.originalWidth, imageHeight: page.originalHeight);
      for (var i = 0; i < slots.length; i++) {
        final old = page.placements[slots[i]], next = generated[i];
        final updated = old.copyWith(
            x: next.x, y: next.y, width: next.width, height: next.height);
        page.placements[slots[i]] = updated;
        _syncBoundImagesForBubbleChange(page, old, updated);
        count++;
      }
      page.approved = false;
    }
    return count;
  }

  void _resetCurrentPageLayout() {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    final page = _page;
    if (page == null || page.placements.isEmpty) return;
    _finishEdit();
    _remember(label: '重排当前图片');
    setState(() {
      _applyGeometricLayout([page]);
      _markDirty();
    });
    ScaffoldMessenger.of(context)
        .showSnackBar(_quickFeedback('已重排当前图片，保留文字、样式和素材绑定；可撤销'));
  }

  Future<void> _runLayoutStep() async {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    if (_pages.every((p) => p.placements.isEmpty)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(_quickFeedback('当前没有可排版字幕，请先导入脚本或添加文字'));
      return;
    }
    var scope = 'page';
    final dialogEpoch = _projectSessionEpoch;
    final dialogProjectId = _activeProjectId;
    final dialogPageId = _page?.pageId;
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (c) => StatefulBuilder(
            builder: (c, setDialogState) => AlertDialog(
                    title: const Text('重新自动排版'),
                    content: Column(mainAxisSize: MainAxisSize.min, children: [
                      DropdownButton<String>(
                          value: scope,
                          isExpanded: true,
                          items: [
                            const DropdownMenuItem(
                                value: 'page', child: Text('当前图片')),
                            DropdownMenuItem(
                                value: 'selected',
                                enabled: _multiSelected.isNotEmpty,
                                child: const Text('章节文本中勾选的对象')),
                            const DropdownMenuItem(
                                value: 'all', child: Text('整个章节'))
                          ],
                          onChanged: (v) => setDialogState(() => scope = v!)),
                      const Text(
                          '只重算位置和框尺寸，保留文字、字号、颜色、气泡类型、关联样式及素材绑定。不判断画面语义，重要人物附近仍需手动检查。')
                    ]),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(c, false),
                          child: const Text('取消')),
                      FilledButton(
                          onPressed: () => Navigator.pop(c, true),
                          child: const Text('开始排版'))
                    ])));
    if (confirmed != true ||
        !mounted ||
        _isReadOnlyProtected ||
        _switchingProjectLocked ||
        _processing ||
        McpBridgeController.instance.isClosingWindow ||
        dialogEpoch != _projectSessionEpoch ||
        dialogProjectId != _activeProjectId) {
      return;
    }
    // M8-03: Resolve the pinned target pageId rather than live `_page!` so an
    // MCP `select_page` or `delete_page` while the dialog was open can neither
    // rearrange the wrong page nor throw a null-check crash.
    List<ImagePage> targetPages;
    if (scope == 'page') {
      final livePage = dialogPageId == null
          ? null
          : _pages.where((p) => p.pageId == dialogPageId).firstOrNull;
      if (livePage == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_quickFeedback('目标页面已被移除，已取消重新排版'));
        return;
      }
      targetPages = [livePage];
    } else {
      if (_pages.isEmpty) return;
      targetPages = _pages;
    }
    _finishEdit();
    _remember(label: '重新排版');
    var count = 0;
    setState(() {
      count = _applyGeometricLayout(targetPages,
          ids: scope == 'selected' ? _multiSelected : null);
      _selectedBubble = 0;
      _selectionVisible = false;
      _markDirty();
    });
    ScaffoldMessenger.of(context)
        .showSnackBar(_quickFeedback('已重排 $count 个对象，保留文字和样式；可撤销'));
  }

  void _remember({bool currentPageOnly = false, String? label}) {
    if (currentPageOnly &&
        _document != null &&
        !_dragMutated &&
        _document!.pages.length == _pages.length) {
      _pendingBefore = _document!.withSelection(
        selectedPage: _selectedPage,
        selectedBubble: _selectedBubble,
      );
    } else {
      _pendingBefore = _captureDocument(
        dirtyPageIndex: currentPageOnly ? _selectedPage : null,
      );
    }
    if (label != null) _commandLabel = label;
  }

  bool _undo() {
    if (!mounted || _processing || _exporting || _switchingProjectLocked) {
      return false;
    }
    _finishEdit();
    final command = _history.undoCommand();
    if (command == null) return false;
    if (identical(command, _mcpCommitCommand)) {
      _mcpCommitCommandUndone = true;
    }
    final wasProtected = _isReadOnlyProtected;
    if (command.beforeEmbeddedState != null) {
      _applyEmbeddedStyleState(command.beforeEmbeddedState);
      if (!_isReadOnlyProtected) {
        _embeddedStyleRevision++;
        _structureDirty = true;
      }
    }
    if (_isReadOnlyProtected != wasProtected) {
      // M-02 & L7-01: Invalidate any in-flight async MCP/UI operations across a
      // read-only protection OR load-failed boundary transition.
      _projectSessionEpoch++;
    }
    _restoreDocument(command.before);
    if (command.beforeAiCheckpointStates != null) {
      McpBridgeController.instance.restoreWorkspaceCheckpointStates(
        _activeProjectId,
        command.beforeAiCheckpointStates!,
      );
    }
    McpBridgeController.instance.notifyHistoryChanged();
    ScaffoldMessenger.of(context)
        .showSnackBar(_quickFeedback('已撤销：${command.label}'));
    return true;
  }

  bool _redo() {
    if (!mounted || _processing || _exporting || _switchingProjectLocked) {
      return false;
    }
    _finishEdit();
    final command = _history.redoCommand();
    if (command == null) return false;
    if (identical(command, _mcpCommitCommand)) {
      _mcpCommitCommandUndone = false;
    }
    final wasProtected = _isReadOnlyProtected;
    if (command.afterEmbeddedState != null) {
      _applyEmbeddedStyleState(command.afterEmbeddedState);
      if (!_isReadOnlyProtected) {
        _embeddedStyleRevision++;
        _structureDirty = true;
      }
    }
    if (_isReadOnlyProtected != wasProtected) {
      _projectSessionEpoch++;
    }
    _restoreDocument(command.after);
    if (command.afterAiCheckpointStates != null) {
      McpBridgeController.instance.restoreWorkspaceCheckpointStates(
        _activeProjectId,
        command.afterAiCheckpointStates!,
      );
    }
    McpBridgeController.instance.notifyHistoryChanged();
    ScaffoldMessenger.of(context)
        .showSnackBar(_quickFeedback('已重做：${command.label}'));
    return true;
  }

  void _restoreDocument(
    ProjectDocument document, {
    bool record = false,
    String label = '恢复保存版本',
    Object? beforeEmbeddedState,
    Object? afterEmbeddedState,
    bool forceRecordHistory = false,
  }) {
    _cancelActiveDrag();
    _finishEdit();
    if (record) _remember(label: label);
    final oldPages = List<ImagePage>.of(_pages);
    final oldBubbleIds = <String>{
      for (final p in oldPages)
        for (final b in p.placements)
          if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId,
    };
    final oldFirstKey =
        oldPages.isEmpty ? null : _pageBytesCacheKey(oldPages.first);
    final oldSelectedKey =
        _page == null ? null : _pageBytesCacheKey(_page!);
    _restoringDocument = !record;
    setState(() {
      final restoredPages = document.toPages();
      final nextBubbleIds = <String>{
        for (final p in restoredPages)
          for (final b in p.placements)
            if (b.caption.bubbleId.isNotEmpty) b.caption.bubbleId,
      };
      // M9-02 (Round 11): Retire every bubble ID disappearing in this document
      // swap (e.g. reverting `import_images` / undoing page creation), while
      // distinguishing historical restoration of the SAME object back into
      // `nextBubbleIds` (still guarded by live uniqueness on `add_bubble`).
      for (final id in oldBubbleIds.difference(nextBubbleIds)) {
        _recordBubbleRemoved(id);
      }
      _retiredSessionBubbleIds.removeAll(nextBubbleIds);
      _pages
        ..clear()
        ..addAll(restoredPages);
      _syncSessionBubbleIdSeq(_pages);
      _pruneMultiSelected();
      _fontBytes
        ..clear()
        ..addAll(document.fonts);
      _importedFonts
        ..clear()
        ..addAll(document.fonts.keys);
      _selectedPage = _pages.isEmpty
          ? 0
          : document.selectedPage.clamp(0, _pages.length - 1);
      _selectedBubble = _page == null || _page!.placements.isEmpty
          ? 0
          : document.selectedBubble.clamp(0, _page!.placements.length - 1);
      _selectionVisible = false;
      _canvasSelection = _CanvasSelection.none;
      _tailEditMode = false;
      final hasUnpersistedAsset = _pages.any((p) =>
          !_persistedImageKeys.contains(_pageBytesCacheKey(p)) ||
          p.placedImages.any((img) => !_persistedAssetKeys
              .contains('${img.id}:${identityHashCode(img.bytes)}')));
      if (hasUnpersistedAsset && !_overwriteSaveBlocked && !_loadFailed) {
        _structureDirty = true;
      }
      _markDirty(
        beforeEmbeddedState: beforeEmbeddedState,
        afterEmbeddedState: afterEmbeddedState,
        forceRecordHistory: forceRecordHistory,
      );
    });
    _restoringDocument = false;
    final newFirstKey =
        _pages.isEmpty ? null : _pageBytesCacheKey(_pages.first);
    final newSelectedKey =
        _page == null ? null : _pageBytesCacheKey(_page!);
    if (newSelectedKey != oldSelectedKey) {
      _clearActiveSourceImage();
      unawaited(_loadSelectedPageSource());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _commandFocus.requestFocus();
    });
    _disposePagesSafely(oldPages);
    if (newFirstKey != oldFirstKey) {
      unawaited(_refreshProjectThumbnail());
    }
  }

  ProjectDocument? get _rollbackCheckpoint =>
      _dirty ? _lastSavedCheckpoint : _previousSavedCheckpoint;

  Object? get _rollbackCheckpointEmbedded =>
      _dirty ? _lastSavedCheckpointEmbedded : _previousSavedCheckpointEmbedded;

  bool get _canRollbackToLastSave {
    if (_isReadOnlyProtected || _applyingVersionRestore) return false;
    final checkpoint = _rollbackCheckpoint;
    return checkpoint != null &&
        checkpoint.pages.length == _pages.length &&
        !_saving &&
        !_autoSaving;
  }

  void _rollbackToLastSave() {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    if (_switchingProjectLocked || _processing || _applyingVersionRestore) {
      return;
    }
    // M8-10: Commit any pending debounced text/drag edit BEFORE selecting
    // `_rollbackCheckpoint` so `_dirty` accurately reflects uncommitted edits
    // and rollback restores the most recent saved state B instead of older A!
    if (_dragMutated) _finishEdit();
    final checkpoint = _rollbackCheckpoint;
    if (checkpoint == null) return;
    final targetEmbedded = _rollbackCheckpointEmbedded;
    final beforeEmbedded = _captureEmbeddedStyleState();
    final embeddedChanged = targetEmbedded != null &&
        !_sameEmbeddedStyleState(beforeEmbedded, targetEmbedded);
    _finishEdit();
    if (targetEmbedded != null) {
      _applyEmbeddedStyleState(targetEmbedded);
    }
    if (embeddedChanged) {
      _embeddedStyleRevision++;
      _structureDirty = true;
    }
    _restoreDocument(
      checkpoint,
      record: true,
      beforeEmbeddedState: targetEmbedded != null ? beforeEmbedded : null,
      afterEmbeddedState: targetEmbedded,
      forceRecordHistory: embeddedChanged,
    );
    ScaffoldMessenger.of(context)
        .showSnackBar(_quickFeedback('已恢复保存版本，正在保存；可用撤销恢复操作前的修改'));
  }

  void _replaceBubble(
    BubblePlacement bubble, {
    bool remember = false,
    bool deferCommit = false,
  }) {
    if (_isReadOnlyProtected) {
      if (!deferCommit) _notifyReadOnlyProtectionBlocked();
      return;
    }
    final page = _page;
    if (page == null || page.placements.isEmpty) return;
    final previous = page.placements[_selectedBubble];
    final textEdit = previous.caption.text != bubble.caption.text &&
        (_commandGroup?.startsWith('text:') ?? false);
    if (remember && !textEdit) {
      _finishEdit();
      _commandLabel = previous.fontFamily != bubble.fontFamily
          ? '修改字体'
          : previous.fontSize != bubble.fontSize
              ? '修改字号'
              : previous.fontColorValue != bubble.fontColorValue
                  ? '修改字体颜色'
                  : previous.shape != bubble.shape
                      ? '修改气泡样式'
                      : '修改对象属性';
    }
    if (remember) _remember(currentPageOnly: true);
    var tailExited = false;
    var linkedSiblingsUpdated = false;
    void applyMutation() {
      page.placements[_selectedBubble] = bubble;
      page.captions[_selectedBubble] = bubble.caption;
      if (bubble.styleId != null &&
          previous.styleId == bubble.styleId &&
          _textStyleKey(previous) != _textStyleKey(bubble)) {
        for (final targetPage in _pages) {
          for (var i = 0; i < targetPage.placements.length; i++) {
            final target = targetPage.placements[i];
            if (target.styleId == bubble.styleId &&
                target.caption.bubbleId != bubble.caption.bubbleId) {
              targetPage.placements[i] =
                  _copyTextStyle(target, bubble, bubble.styleId);
              linkedSiblingsUpdated = true;
            }
          }
        }
      }
      page.approved = false;
      if (_tailEditMode && !_bubbleHasVisibleTail(bubble)) {
        _tailEditMode = false;
        tailExited = true;
      }
    }

    if (deferCommit) {
      // Zero root setState() and zero full-inspector rebuild during continuous
      // slider drag / rapid typing: repaint only the active canvas layer!
      final wasDirty = _dirty;
      final hadSaveFailure = _autoSaveFailed || _saveError != null;
      final textLayoutChanged = previous.caption.text != bubble.caption.text ||
          previous.width != bubble.width ||
          previous.height != bubble.height ||
          previous.fontSize != bubble.fontSize ||
          previous.lineHeight != bubble.lineHeight ||
          previous.letterSpacing != bubble.letterSpacing ||
          previous.textSizeMode != bubble.textSizeMode ||
          previous.textStrokeWidth != bubble.textStrokeWidth ||
          previous.textAlign != bubble.textAlign ||
          previous.fontFamily != bubble.fontFamily ||
          previous.fontAssetId != bubble.fontAssetId ||
          previous.shape != bubble.shape ||
          previous.customBubbleStyleId != bubble.customBubbleStyleId;
      applyMutation();
      _dragMutated = true;
      if (linkedSiblingsUpdated) _dragTouchedAllPages = true;
      _dirty = true;
      _autoSaveFailed = false;
      _saveError = null;
      _canvasRevision.value++;
      if (linkedSiblingsUpdated) _staticSliceRevision.value++;
      if (textLayoutChanged) _textLayoutRevision.value++;
      if (!wasDirty || hadSaveFailure) _saveStatusRevision.value++;
      if (tailExited && mounted) {
        _inspectorUiRevision.value++;
        setState(() {});
      }
      return;
    }

    setState(() {
      applyMutation();
      _markDirty(
        dirtyPageIndex: bubble.styleId != null ? null : _selectedPage,
      );
    });
    if (linkedSiblingsUpdated) _staticSliceRevision.value++;
    _inspectorUiRevision.value++;
  }

  void _replaceBubbleDuringDrag(BubblePlacement bubble) {
    if (_isReadOnlyProtected) return;
    final page = _page;
    if (page == null || page.placements.isEmpty) return;
    final previous = page.placements[_selectedBubble];
    final wasDirty = _dirty;
    final hadSaveFailure = _autoSaveFailed || _saveError != null;
    final sizeChanged =
        previous.width != bubble.width || previous.height != bubble.height;
    page.placements[_selectedBubble] = bubble;
    page.captions[_selectedBubble] = bubble.caption;
    final scaleX = previous.width == 0 ? 1 : bubble.width / previous.width;
    final scaleY = previous.height == 0 ? 1 : bubble.height / previous.height;
    for (var i = 0; i < page.placedImages.length; i++) {
      final image = page.placedImages[i];
      if (image.bubbleId != previous.caption.bubbleId) continue;
      page.placedImages[i] = image.copyWith(
        x: bubble.x + (image.x - previous.x) * scaleX,
        y: bubble.y + (image.y - previous.y) * scaleY,
        width: image.width * scaleX,
        height: image.height * scaleY,
      );
    }
    page.approved = false;
    _dragMutated = true;
    _dirty = true;
    _autoSaveFailed = false;
    _saveError = null;
    _canvasRevision.value++;
    if (sizeChanged) _textLayoutRevision.value++;
    if (!wasDirty || hadSaveFailure) _saveStatusRevision.value++;
  }

  Future<void> _applySelectedStyleToAll(BubblePlacement source) async {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    final selected = <_BubbleStyleProperty>{};
    var scope = 'all';
    var selectedTextSizeMode = TextSizeMode.fit;
    double visibleFontSize(BubblePlacement bubble) {
      if (bubble.textSizeMode == TextSizeMode.fixed) return bubble.fontSize;
      final layout = const TextLayoutService().layout(bubble);
      final size = layout.effectiveFontSize;
      layout.dispose();
      return size;
    }

    final sourceFontSize = visibleFontSize(source);
    final propertyOrder = [
      _BubbleStyleProperty.textSizeMode,
      ..._BubbleStyleProperty.values
          .where((property) => property != _BubbleStyleProperty.textSizeMode),
    ];
    final chosenPageIds = <String>{if (_page != null) _page!.pageId};
    final labels = <_BubbleStyleProperty, String>{
      _BubbleStyleProperty.fontFamily: '字体',
      _BubbleStyleProperty.fontColor: '字体颜色',
      _BubbleStyleProperty.fontSize: '字体大小',
      _BubbleStyleProperty.lineHeight: '行间距',
      _BubbleStyleProperty.strokeWidth: '气泡边框',
      _BubbleStyleProperty.textSizeMode: '字号模式',
      _BubbleStyleProperty.letterSpacing: '字距',
      _BubbleStyleProperty.textAlign: '文字对齐',
      _BubbleStyleProperty.textStrokeWidth: '文字描边',
      _BubbleStyleProperty.textStrokeColor: '文字描边颜色',
      _BubbleStyleProperty.shape: '气泡样式',
      _BubbleStyleProperty.tailDirection: '尾部方向',
      _BubbleStyleProperty.tailStyle: '尾巴样式',
      _BubbleStyleProperty.tailLength: '尾巴长度',
      _BubbleStyleProperty.fillOpacity: '白底透明度',
    };
    final dialogEpoch = _projectSessionEpoch;
    final dialogProjectId = _activeProjectId;
    final dialogPageId = _page?.pageId;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: LText('选择应用到全部气泡的属性'),
          content: SizedBox(
            width: 430,
            height: math.min(470, MediaQuery.sizeOf(context).height * .65),
            child: Column(
              children: [
                DropdownButton<String>(
                    key: const ValueKey('bulk-style-scope'),
                    value: scope,
                    isExpanded: true,
                    items: [
                      DropdownMenuItem(
                          value: 'all', child: LText('全部图片（整个项目）')),
                      DropdownMenuItem(value: 'page', child: LText('当前图片全部对象')),
                      DropdownMenuItem(
                          value: 'pages', child: LText('指定多张图片全部对象')),
                      DropdownMenuItem(
                          value: 'selected', child: LText('章节文本中勾选的对象')),
                    ],
                    onChanged: (v) => setDialogState(() => scope = v!)),
                if (scope == 'pages')
                  TextButton.icon(
                      icon: const Icon(Icons.collections_outlined),
                      label: Text(
                          '选择图片（已选 ${chosenPageIds.length} / ${_pages.length}）'),
                      onPressed: () async {
                        final working = Set<String>.of(chosenPageIds);
                        final confirmed = await showDialog<bool>(
                            context: context,
                            builder: (c) => StatefulBuilder(
                                builder: (c, setPages) => AlertDialog(
                                        title: const Text('选择批量格式化的图片'),
                                        content: workspaceDialogContent(c,
                                            maxWidth: 540,
                                            maxHeight: 420,
                                            child: ListView(children: [
                                              for (var i = 0;
                                                  i < _pages.length;
                                                  i++)
                                                CheckboxListTile(
                                                    value: working.contains(
                                                        _pages[i].pageId),
                                                    title: Text(
                                                        '${i + 1}. ${_pages[i].name}'),
                                                    subtitle: Text(
                                                        '${_pages[i].placements.length} 个文字对象'),
                                                    onChanged: (v) =>
                                                        setPages(() {
                                                          if (v == true) {
                                                            working.add(
                                                                _pages[i]
                                                                    .pageId);
                                                          } else {
                                                            working.remove(
                                                                _pages[i]
                                                                    .pageId);
                                                          }
                                                        }))
                                            ])),
                                        actions: [
                                          TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(c, false),
                                              child: const Text('取消')),
                                          FilledButton(
                                              onPressed: working.isEmpty
                                                  ? null
                                                  : () =>
                                                      Navigator.pop(c, true),
                                              child: const Text('确认图片'))
                                        ])));
                        if (confirmed == true && dialogContext.mounted) {
                          setDialogState(() {
                            chosenPageIds
                              ..clear()
                              ..addAll(working);
                          });
                        }
                      }),
                Row(
                  children: [
                    TextButton(
                      onPressed: () => setDialogState(() {
                        selected.addAll(_BubbleStyleProperty.values);
                        if (selectedTextSizeMode == TextSizeMode.fit) {
                          selected.remove(_BubbleStyleProperty.fontSize);
                        }
                      }),
                      child: LText('全选'),
                    ),
                    TextButton(
                      onPressed: () => setDialogState(selected.clear),
                      child: LText('清空'),
                    ),
                    const Spacer(),
                    LText('已选 ${selected.length} 项'),
                  ],
                ),
                Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: LText('仅实际修改对象解除文字样式关联；未改变对象保持关联。',
                        style: const TextStyle(
                            fontSize: 11, color: AppColors.muted))),
                const Divider(height: 1),
                Expanded(
                  child: ListView(
                    children: [
                      for (final property in propertyOrder) ...[
                        CheckboxListTile(
                          key: ValueKey('bulk-style-property-${property.name}'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: selected.contains(property),
                          title: LText(labels[property]!),
                          subtitle: property == _BubbleStyleProperty.fontSize
                              ? Text(
                                  '${trArgs('来源当前可见字号：{size}', {
                                        'size':
                                            sourceFontSize.toStringAsFixed(2),
                                      })}\n${selected.contains(_BubbleStyleProperty.textSizeMode) && selectedTextSizeMode == TextSizeMode.fit ? trArgs('已选择自动挡：字体大小不参与批量应用，上限统一为 {limit}。', {
                                          'limit': TextStyleLimits.maxFontSize
                                              .toStringAsFixed(0),
                                        }) : tr('只对手动挡生效；要统一手动字号，请勾选字号模式并选择手动挡。')}',
                                  style: const TextStyle(fontSize: 11))
                              : null,
                          onChanged:
                              property == _BubbleStyleProperty.fontSize &&
                                      selected.contains(
                                          _BubbleStyleProperty.textSizeMode) &&
                                      selectedTextSizeMode == TextSizeMode.fit
                                  ? null
                                  : (checked) => setDialogState(() {
                                        if (checked == true) {
                                          selected.add(property);
                                          if (property ==
                                                  _BubbleStyleProperty
                                                      .textSizeMode &&
                                              selectedTextSizeMode ==
                                                  TextSizeMode.fit) {
                                            selected.remove(
                                                _BubbleStyleProperty.fontSize);
                                          }
                                        } else {
                                          selected.remove(property);
                                        }
                                      }),
                        ),
                        if (property == _BubbleStyleProperty.textSizeMode &&
                            selected.contains(property))
                          Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    SegmentedButton<TextSizeMode>(
                                        key: const ValueKey(
                                            'bulk-style-mode-selector'),
                                        showSelectedIcon: false,
                                        segments: [
                                          ButtonSegment(
                                              value: TextSizeMode.fixed,
                                              label: LText('手动挡')),
                                          ButtonSegment(
                                              value: TextSizeMode.fit,
                                              label: LText('自动挡')),
                                        ],
                                        selected: {selectedTextSizeMode},
                                        onSelectionChanged: (value) =>
                                            setDialogState(() {
                                              selectedTextSizeMode =
                                                  value.single;
                                              if (selectedTextSizeMode ==
                                                  TextSizeMode.fit) {
                                                selected.remove(
                                                    _BubbleStyleProperty
                                                        .fontSize);
                                              }
                                            })),
                                    const SizedBox(height: 6),
                                    Text(
                                        selectedTextSizeMode == TextSizeMode.fit
                                            ? trArgs(
                                                '自动挡统一上限 {limit}，字体大小由各对象文字框自动计算。',
                                                {
                                                    'limit': TextStyleLimits
                                                        .maxFontSize
                                                        .toStringAsFixed(0),
                                                  })
                                            : tr(
                                                '手动挡：未勾选字体大小时，自动挡对象冻结当前可见字号；手动挡对象保持原字号。'),
                                        style: const TextStyle(
                                            fontSize: 11,
                                            color: AppColors.muted)),
                                  ])),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: LText('取消'),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(dialogContext, true),
              child: LText('应用'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true ||
        !mounted ||
        _isReadOnlyProtected ||
        _switchingProjectLocked ||
        _processing ||
        McpBridgeController.instance.isClosingWindow ||
        dialogEpoch != _projectSessionEpoch ||
        dialogProjectId != _activeProjectId) {
      return;
    }
    // M8-03: Resolve pinned pageId when scope is `'page'` so MCP `select_page`
    // or `delete_page` while the dialog was open cannot mutate the wrong page.
    ImagePage? pinnedScopePage;
    if (scope == 'page') {
      pinnedScopePage = dialogPageId == null
          ? null
          : _pages.where((p) => p.pageId == dialogPageId).firstOrNull;
      if (pinnedScopePage == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_quickFeedback('目标页面已被移除，已取消批量应用样式'));
        return;
      }
    }
    _finishEdit();
    final changes = <({ImagePage page, int index, BubblePlacement bubble})>[];
    final applyMode = selected.contains(_BubbleStyleProperty.textSizeMode);
    for (final page in _pages) {
      if (scope == 'page' && page != pinnedScopePage) continue;
      if (scope == 'pages' && !chosenPageIds.contains(page.pageId)) continue;
      for (var i = 0; i < page.placements.length; i++) {
        final target = page.placements[i];
        if (scope == 'selected' &&
            !_multiSelected.contains(target.caption.bubbleId)) continue;
        final nextMode = applyMode ? selectedTextSizeMode : target.textSizeMode;
        double? nextFontSize;
        if (applyMode && nextMode == TextSizeMode.fit) {
          nextFontSize = TextStyleLimits.maxFontSize;
        } else if (selected.contains(_BubbleStyleProperty.fontSize) &&
            nextMode == TextSizeMode.fixed) {
          nextFontSize = sourceFontSize;
        } else if (applyMode &&
            nextMode == TextSizeMode.fixed &&
            target.textSizeMode == TextSizeMode.fit) {
          nextFontSize = visibleFontSize(target);
        }
        final applyTailDir =
            selected.contains(_BubbleStyleProperty.tailDirection);
        final applyTailLen =
            selected.contains(_BubbleStyleProperty.tailLength);
        double? nextTailTipX = target.tailTipOffsetX;
        double? nextTailTipY = target.tailTipOffsetY;
        double? nextTailBaseAngle = target.tailBaseAngle;
        if (applyTailDir) {
          nextTailTipX = null;
          nextTailTipY = null;
          nextTailBaseAngle = null;
        } else if (applyTailLen && target.hasCustomTailTip) {
          final rect = Rect.fromLTWH(
            target.x,
            target.y,
            target.width,
            target.height,
          );
          final ctrl = bubbleTailControlGeometry(rect, target);
          final shortest = math.max(1.0, rect.shortestSide);
          final nominalReach = math.max(18.0, shortest * 0.25);
          final vec = ctrl.tip - ctrl.baseEdgePoint;
          var dir = vec.distance > 4.0
              ? vec / vec.distance
              : ctrl.outwardNormal;
          if (dir.dx * ctrl.outwardNormal.dx +
                  dir.dy * ctrl.outwardNormal.dy <
              -0.15) {
            dir = ctrl.outwardNormal;
          }
          final scaledTip =
              ctrl.baseEdgePoint + dir * (nominalReach * source.tailLength);
          nextTailTipX =
              ((scaledTip.dx - rect.center.dx) / math.max(1.0, rect.width))
                  .clamp(
            -TextStyleLimits.maxTailTipOffset,
            TextStyleLimits.maxTailTipOffset,
          );
          nextTailTipY =
              ((scaledTip.dy - rect.center.dy) / math.max(1.0, rect.height))
                  .clamp(
            -TextStyleLimits.maxTailTipOffset,
            TextStyleLimits.maxTailTipOffset,
          );
        }
        final next = target.copyWith(
          fontFamily: selected.contains(_BubbleStyleProperty.fontFamily)
              ? source.fontFamily
              : null,
          fontAssetId: selected.contains(_BubbleStyleProperty.fontFamily)
              ? source.fontAssetId
              : target.fontAssetId,
          fontDisplayName: selected.contains(_BubbleStyleProperty.fontFamily)
              ? source.fontDisplayName
              : target.fontDisplayName,
          fontColorValue: selected.contains(_BubbleStyleProperty.fontColor)
              ? source.fontColorValue
              : null,
          fontSize: nextFontSize,
          lineHeight: selected.contains(_BubbleStyleProperty.lineHeight)
              ? source.lineHeight
              : null,
          strokeWidth: selected.contains(_BubbleStyleProperty.strokeWidth)
              ? source.strokeWidth
              : null,
          shape: selected.contains(_BubbleStyleProperty.shape)
              ? source.shape
              : null,
          customBubbleStyleId: selected.contains(_BubbleStyleProperty.shape)
              ? source.customBubbleStyleId
              : target.customBubbleStyleId,
          tailDirection: applyTailDir ? source.tailDirection : null,
          tailStyle: selected.contains(_BubbleStyleProperty.tailStyle)
              ? source.tailStyle
              : null,
          customTailStyleId: selected.contains(_BubbleStyleProperty.tailStyle)
              ? source.customTailStyleId
              : target.customTailStyleId,
          tailLength: applyTailLen ? source.tailLength : null,
          tailTipOffsetX: nextTailTipX,
          tailTipOffsetY: nextTailTipY,
          tailBaseAngle: nextTailBaseAngle,
          tailBend: selected.contains(_BubbleStyleProperty.tailStyle) ||
                  applyTailLen
              ? source.tailBend
              : null,
          tailWidth: selected.contains(_BubbleStyleProperty.tailStyle) ||
                  applyTailLen
              ? source.tailWidth
              : null,
          textSizeMode: applyMode ? selectedTextSizeMode : null,
          letterSpacing: selected.contains(_BubbleStyleProperty.letterSpacing)
              ? source.letterSpacing
              : null,
          textAlign: selected.contains(_BubbleStyleProperty.textAlign)
              ? source.textAlign
              : null,
          textStrokeWidth:
              selected.contains(_BubbleStyleProperty.textStrokeWidth)
                  ? source.textStrokeWidth
                  : null,
          textStrokeColorValue:
              selected.contains(_BubbleStyleProperty.textStrokeColor)
                  ? source.textStrokeColorValue
                  : null,
          fillOpacity: selected.contains(_BubbleStyleProperty.fillOpacity)
              ? source.fillOpacity
              : null,
        );
        final unchanged = target.fontFamily == next.fontFamily &&
            target.fontAssetId == next.fontAssetId &&
            target.fontDisplayName == next.fontDisplayName &&
            target.fontColorValue == next.fontColorValue &&
            target.fontSize == next.fontSize &&
            target.lineHeight == next.lineHeight &&
            target.strokeWidth == next.strokeWidth &&
            target.shape == next.shape &&
            target.customBubbleStyleId == next.customBubbleStyleId &&
            target.tailDirection == next.tailDirection &&
            target.tailStyle == next.tailStyle &&
            target.customTailStyleId == next.customTailStyleId &&
            target.tailLength == next.tailLength &&
            target.tailTipOffsetX == next.tailTipOffsetX &&
            target.tailTipOffsetY == next.tailTipOffsetY &&
            target.tailBaseAngle == next.tailBaseAngle &&
            target.tailBend == next.tailBend &&
            target.tailWidth == next.tailWidth &&
            target.textSizeMode == next.textSizeMode &&
            target.letterSpacing == next.letterSpacing &&
            target.textAlign == next.textAlign &&
            target.textStrokeWidth == next.textStrokeWidth &&
            target.textStrokeColorValue == next.textStrokeColorValue &&
            target.fillOpacity == next.fillOpacity;
        if (unchanged) continue;
        // Only real formatting changes detach a linked style. A no-op must not
        // change styleId, approval, undo history, or the saved revision.
        changes
            .add((page: page, index: i, bubble: next.copyWith(styleId: null)));
      }
    }
    if (changes.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(_quickFeedback('所选属性没有实际变化，项目保持不变。'));
      return;
    }
    _remember(label: '批量应用样式');
    for (final change in changes) {
      change.page.placements[change.index] = change.bubble;
      change.page.approved = false;
    }
    setState(() {
      if (_tailEditMode && !_bubbleHasVisibleTail(_bubble)) {
        _tailEditMode = false;
      }
      _markDirty();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      _quickFeedback(trArgs('已将 {properties} 项属性应用到 {objects} 个对象', {
        'properties': selected.length,
        'objects': changes.length,
      })),
    );
  }

  void _deleteSelection() {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    _finishEdit();
    if (_canvasSelection == _CanvasSelection.image) {
      _deletePlacedImage();
    } else if (_canvasSelection == _CanvasSelection.bubble) {
      _deleteBubble();
    }
  }

  Future<void> _pickTextStrokeColor(BubblePlacement bubble) async {
    final pin = _pinCurrentBubbleTarget();
    var color = Color(bubble.textStrokeColorValue);
    final selected = await showDialog<Color>(
        context: context,
        builder: (c) => AlertDialog(
                title: const Text('文字描边颜色'),
                content: SingleChildScrollView(
                    child: ColorPicker(
                        pickerColor: color,
                        onColorChanged: (value) => color = value,
                        enableAlpha: false,
                        portraitOnly: true)),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('取消')),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, color),
                      child: const Text('应用'))
                ]));
    if (selected != null && mounted && pin != null) {
      final current = _resolvePinnedBubbleTarget(pin);
      if (current == null) {
        return;
      }
      _replaceBubble(current.copyWith(textStrokeColorValue: selected.value),
          remember: true);
    }
  }

  String _textStyleKey(BubblePlacement b) => linkedTextStyleKey(b);

  BubblePlacement _copyTextStyle(
          BubblePlacement target, BubblePlacement source, String? styleId) =>
      target.copyWith(
          fontFamily: source.fontFamily,
          fontAssetId: source.fontAssetId,
          fontDisplayName: source.fontDisplayName,
          fontSize: source.fontSize,
          fontColorValue: source.fontColorValue,
          lineHeight: source.lineHeight,
          textSizeMode: source.textSizeMode,
          letterSpacing: source.letterSpacing,
          textAlign: source.textAlign,
          textStrokeWidth: source.textStrokeWidth,
          textStrokeColorValue: source.textStrokeColorValue,
          styleId: styleId);

  Widget _textMetricsLabel(BubblePlacement bubble) {
    final result = const TextLayoutService().measureMetrics(bubble);
    final effective = result.effectiveFontSize;
    final overflow = result.overflow;
    final automatic = bubble.textSizeMode == TextSizeMode.fit;
    return Text(
        overflow
            ? automatic
                ? trArgs('自动挡：最小字号 {min} 仍超框，请扩大文字框或精简文字', {
                    'min': TextStyleLimits.minFontSize.toStringAsFixed(0),
                  })
                : tr('手动挡：文字超框，请扩大文字框、减小字号或选择自动挡')
            : automatic
                ? trArgs('自动挡 · 上限 {limit} · 实际字号 {size}', {
                    'limit': TextStyleLimits.maxFontSize.toStringAsFixed(0),
                    'size': effective.toStringAsFixed(1),
                  })
                : trArgs('手动挡 · 字号 {size} · 拉框不会改变字号', {
                    'size': bubble.fontSize.toStringAsFixed(1),
                  }),
        style: TextStyle(
            fontSize: 11,
            color: overflow ? Colors.deepOrange : AppColors.muted));
  }

  void _setTextSizeMode(TextSizeMode mode) {
    final bubble = _bubble;
    if (bubble == null || bubble.textSizeMode == mode) return;
    double fontSize;
    if (mode == TextSizeMode.fit) {
      fontSize = TextStyleLimits.maxFontSize;
    } else {
      // Freeze the visible automatic result, not its global 200px upper bound.
      final layout = const TextLayoutService().layout(bubble);
      fontSize = layout.effectiveFontSize;
      layout.dispose();
    }
    _replaceBubble(bubble.copyWith(textSizeMode: mode, fontSize: fontSize),
        remember: true);
  }

  Widget _linkedStyleControls(BubblePlacement bubble) {
    final styles = <String, BubblePlacement>{};
    for (final page in _pages) {
      for (final b in page.placements) {
        if (b.styleId != null) styles[b.styleId!] = b;
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 8),
      Text(
          bubble.styleId == null
              ? '文字样式：独立编辑'
              : '关联样式：${bubble.styleId}（修改会同步关联对象）',
          style: const TextStyle(fontSize: 11)),
      Wrap(spacing: 4, children: [
        TextButton.icon(
            onPressed: () async {
              final controller = TextEditingController();
              final name = await _showTextDialog<String>(controller,
                  context: context,
                  builder: (c) => AlertDialog(
                          title: const Text('创建 / 更新关联文字样式'),
                          content: TextField(
                              controller: controller,
                              contextMenuBuilder: buildAppTextContextMenu,
                              decoration: const InputDecoration(
                                  labelText: '样式名称',
                                  helperText: '同名会更新全部已关联对象')),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(c),
                                child: const Text('取消')),
                            FilledButton(
                                onPressed: () {
                                  if (controller.text.trim().isNotEmpty) {
                                    Navigator.pop(c, controller.text.trim());
                                  }
                                },
                                child: const Text('保存'))
                          ]));
              // Controller ownership ends when the route transition completes.
              if (name == null || !mounted || _isReadOnlyProtected) return;
              _finishEdit();
              _remember(label: '更新关联文字样式');
              setState(() {
                for (final page in _pages) {
                  for (var i = 0; i < page.placements.length; i++) {
                    final target = page.placements[i];
                    if (target.styleId == name ||
                        target.caption.bubbleId == bubble.caption.bubbleId) {
                      page.placements[i] = _copyTextStyle(target, bubble, name);
                    }
                  }
                }
                _markDirty();
              });
            },
            icon: const Icon(Icons.bookmark_add_outlined, size: 16),
            label: const Text('保存关联样式')),
        if (bubble.styleId != null)
          TextButton(
              onPressed: () {
                final current = _bubble;
                if (current != null) {
                  _replaceBubble(current.copyWith(styleId: null),
                      remember: true);
                }
              },
              child: const Text('解除关联')),
      ]),
      if (styles.isNotEmpty)
        DropdownButton<String>(
            hint: const Text('应用已有文字样式'),
            isExpanded: true,
            items: styles.keys
                .map((id) => DropdownMenuItem(value: id, child: Text(id)))
                .toList(),
            onChanged: (id) {
              final current = _bubble;
              if (id != null && current != null && styles.containsKey(id)) {
                _replaceBubble(_copyTextStyle(current, styles[id]!, id),
                    remember: true);
              }
            }),
    ]);
  }

  Future<void> _showMobileTextList() async {
    await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheetContext) => ValueListenableBuilder<int>(
            valueListenable: _canvasRevision,
            builder: (context, _, child) => _chapterTextDock(
                  inModal: true,
                  onClose: () => Navigator.pop(sheetContext),
                )));
  }

  Widget _chapterTextDock({
    bool inModal = false,
    VoidCallback? onClose,
  }) {
    if (!inModal && !_showChapterText) return const SizedBox.shrink();
    final items = [
      for (var p = 0; p < _pages.length; p++)
        for (var b = 0; b < _pages[p].placements.length; b++) (p, b)
    ];
    return StatefulBuilder(
      builder: (context, setDockState) => SizedBox(
        height: inModal ? 320 : 220,
        child: Material(
            color: AppColors.panel,
            child: Column(children: [
              Row(children: [
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '章节文字 · ${_multiSelected.length} 个已选对象',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                    onPressed: () {
                      onClose?.call();
                      _showScriptEditor();
                    },
                    child: const Text('当前 BCS / 导入草稿')),
                IconButton(
                    onPressed: () {
                      if (onClose != null) {
                        onClose();
                      } else {
                        setState(() => _showChapterText = false);
                      }
                    },
                    icon: const Icon(Icons.close))
              ]),
              Expanded(
                  child: ListView.builder(
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final (pageIndex, bubbleIndex) = items[index];
                        final bubble =
                            _pages[pageIndex].placements[bubbleIndex];
                        return CheckboxListTile(
                            dense: true,
                            controlAffinity: ListTileControlAffinity.leading,
                            value: _multiSelected
                                .contains(bubble.caption.bubbleId),
                            onChanged: (value) {
                              setDockState(() {
                                if (value == true) {
                                  _multiSelected.add(bubble.caption.bubbleId);
                                } else {
                                  _multiSelected
                                      .remove(bubble.caption.bubbleId);
                                }
                              });
                            },
                            title: Text(
                                '${pageIndex + 1} · ${bubble.caption.text}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            secondary: IconButton(
                                tooltip: '定位对象',
                                icon: const Icon(Icons.my_location),
                                onPressed: () {
                                  _selectPage(pageIndex);
                                  setState(() {
                                    _selectedBubble = bubbleIndex;
                                    _canvasSelection = _CanvasSelection.bubble;
                                    _selectionVisible = true;
                                    _inspectorVisible = true;
                                  });
                                  onClose?.call();
                                }));
                      })),
            ])),
      ),
    );
  }

  void _duplicateSelection() {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    _finishEdit();
    if (_canvasSelection == _CanvasSelection.bubble) {
      _duplicateBubble();
      return;
    }
    final image =
        _canvasSelection == _CanvasSelection.image ? _placedImage : null;
    if (image == null || _page == null) return;
    _remember(label: '复制图片元素');
    setState(() {
      _page!.placedImages.add(image.copyWith(
          id: 'image-${DateTime.now().microsecondsSinceEpoch}',
          image: image.image.clone(),
          x: image.x + 12,
          y: image.y + 12));
      _selectedImage = _page!.placedImages.length - 1;
      _bumpSelectionMutationEpoch();
      _structureDirty = true;
      _markDirty();
    });
  }

  void _addPlainText() => _addBubble(shape: BubbleShape.plainText);

  void _addBubble({BubbleShape shape = BubbleShape.ellipse}) {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    final page = _page;
    if (page == null) return;
    _finishEdit();
    _remember(currentPageOnly: true);
    final index = page.placements.length;
    _commandLabel = shape == BubbleShape.plainText ? '添加文字' : '添加气泡';
    final caption = CaptionLine(
      speaker: '',
      text: trArgs('新字幕 {index}', {'index': index + 1}),
      bubbleId: _nextUniqueBubbleId(page),
    );
    final width = page.originalWidth * .30;
    final height = page.originalHeight * .16;
    final offset = (index % 5) * page.originalWidth * .035;
    final bubble = BubblePlacement(
      caption: caption,
      shape: shape,
      fontSize: _settings.defaultTextSizeMode == TextSizeMode.fit
          ? TextStyleLimits.maxFontSize
          : _settings.defaultManualFontSize,
      textSizeMode: _settings.defaultTextSizeMode,
      x: (page.originalWidth * .08 + offset).clamp(
        0,
        page.originalWidth - width,
      ),
      y: (page.originalHeight * .08 + offset).clamp(
        0,
        page.originalHeight - height,
      ),
      width: width,
      height: height,
    );
    setState(() {
      page.captions.add(caption);
      page.placements.add(bubble);
      _selectedBubble = page.placements.length - 1;
      _canvasSelection = _CanvasSelection.bubble;
      _selectionVisible = true;
      if (_tailEditMode) {
        _tailEditMode = false;
        _tailEditModeEpoch++;
      }
      _bumpSelectionMutationEpoch();
      _showRendered = true;
      _inspectorVisible = true;
      page.approved = false;
      _markDirty();
    });
    _canvasRevision.value++;
    ScaffoldMessenger.of(context).showSnackBar(
      _quickFeedback(shape == BubbleShape.plainText
          ? '已添加纯文字，可输入文字并拖动调整位置'
          : '已添加气泡，直接在右侧输入文字或拖动调整位置'),
    );
  }

  bool _supportedPlacedImageName(String name) =>
      RegExp(r'\.(png|jpe?g|webp)$', caseSensitive: false).hasMatch(name);

  Future<void> _addImageElement({bool insideBubble = false}) async {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    if (_processing || _switchingProjectLocked) return;
    final page = _page;
    if (page == null) return;
    final targetBubble = insideBubble ? _bubble : null;
    if (insideBubble && targetBubble == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        _quickFeedback('请先选择一个气泡，再把图片放进气泡'),
      );
      return;
    }
    // M-06: Pin page, target bubble, epoch, and project ID BEFORE opening the
    // file picker so concurrent MCP page switches/edits during picking cannot
    // retarget the insertion onto a different page or project.
    final pickEpoch = _projectSessionEpoch;
    final pickProjectId = _activeProjectId;
    final pickBubbleDelGen = targetBubble == null
        ? 0
        : (_bubbleRemovalGeneration[targetBubble.caption.bubbleId] ?? 0);
    final files = await pickImageFiles();
    if (files == null || files.isEmpty || !mounted) return;
    if (pickEpoch != _projectSessionEpoch ||
        pickProjectId != _activeProjectId ||
        _switchingProjectLocked ||
        _processing ||
        _isReadOnlyProtected ||
        !identical(_page, page) ||
        (targetBubble != null &&
            (_bubbleRemovalGeneration[targetBubble.caption.bubbleId] ?? 0) !=
                pickBubbleDelGen)) {
      if (mounted && !_switchingProjectLocked) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_quickFeedback('页面或目标气泡已变化，图片未添加，请重新选择'));
      }
      return;
    }
    final file = files.firstWhere(
      (item) => _supportedPlacedImageName(item.name),
      orElse: () => files.first,
    );
    if (!_supportedPlacedImageName(file.name)) {
      ScaffoldMessenger.of(context).showSnackBar(
        _quickFeedback('图片元素仅支持 PNG、JPG 和静态 WebP'),
      );
      return;
    }
    await _insertPlacedImage(
      name: file.name,
      bytes: file.bytes,
      insideBubble: insideBubble,
      pinnedPage: page,
      pinnedBubble: targetBubble,
      pinnedBubbleDelGen: pickBubbleDelGen,
      pinnedEpoch: pickEpoch,
      pinnedProjectId: pickProjectId,
    );
  }

  Future<void> _insertPlacedImage({
    required String name,
    required Uint8List bytes,
    required bool insideBubble,
    ImagePage? pinnedPage,
    BubblePlacement? pinnedBubble,
    int? pinnedBubbleDelGen,
    int? pinnedEpoch,
    String? pinnedProjectId,
  }) async {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    if (_processing || _switchingProjectLocked) return;
    final page = pinnedPage ?? _page;
    if (page == null) return;
    var targetBubble = insideBubble ? (pinnedBubble ?? _bubble) : null;
    // R4-M02, M-06 & M6-05: Preserve caller-pinned session epoch/project/page
    // AND bubble removal generation across both file-picking and async decode.
    final insertionEpoch = pinnedEpoch ?? _projectSessionEpoch;
    final insertionProjectId = pinnedProjectId ?? _activeProjectId;
    final insertionBubbleDelGen = targetBubble == null
        ? 0
        : (pinnedBubbleDelGen ??
            (_bubbleRemovalGeneration[targetBubble.caption.bubbleId] ?? 0));
    if (insideBubble && targetBubble == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        _quickFeedback('请先选择一个气泡，再把图片放进气泡'),
      );
      return;
    }
    ui.Image decoded;
    try {
      decoded = await decodeOriginalImage(bytes);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          _quickFeedback('图片无法读取，请确认它是有效的 PNG、JPG 或静态 WebP'),
        );
      }
      return;
    }
    if (!mounted ||
        insertionEpoch != _projectSessionEpoch ||
        insertionProjectId != _activeProjectId ||
        _switchingProjectLocked ||
        _processing ||
        _isReadOnlyProtected ||
        !identical(_page, page) ||
        (targetBubble != null &&
            (_bubbleRemovalGeneration[targetBubble.caption.bubbleId] ?? 0) !=
                insertionBubbleDelGen)) {
      decoded.dispose();
      if (mounted && !_switchingProjectLocked) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_quickFeedback('页面或目标气泡已变化，图片未添加，请重新选择'));
      }
      return;
    }
    if (targetBubble != null) {
      final matching = page.placements
          .where((b) => b.caption.bubbleId == targetBubble!.caption.bubbleId)
          .toList();
      if (matching.isEmpty) {
        decoded.dispose();
        return;
      }
      targetBubble = matching.single;
    }
    _finishEdit();
    _remember(label: '添加图片元素');
    final maxWidth = page.originalWidth * (insideBubble ? .22 : .28);
    final aspect = decoded.width / decoded.height;
    var width = maxWidth;
    var height = width / aspect;
    final maxHeight = page.originalHeight * (insideBubble ? .14 : .24);
    if (height > maxHeight) {
      height = maxHeight;
      width = height * aspect;
    }
    final centerX = targetBubble?.x != null
        ? targetBubble!.x + targetBubble.width / 2
        : page.originalWidth / 2;
    final centerY = targetBubble?.y != null
        ? targetBubble!.y + targetBubble.height / 2
        : page.originalHeight / 2;
    final image = PlacedImage(
      id: newPlacedImageId(),
      name: name,
      bytes: Uint8List.fromList(bytes),
      image: decoded,
      x: (centerX - width / 2).clamp(0, page.originalWidth - width),
      y: (centerY - height / 2).clamp(0, page.originalHeight - height),
      width: width,
      height: height,
      bubbleId: targetBubble?.caption.bubbleId,
    );
    setState(() {
      page.placedImages.add(image);
      _selectedImage = page.placedImages.length - 1;
      _canvasSelection = _CanvasSelection.image;
      _selectionVisible = true;
      _inspectorVisible = true;
      _bumpSelectionMutationEpoch();
      page.approved = false;
      _structureDirty = true;
      _markDirty();
    });
    if (!mounted) return;
    _canvasRevision.value++;
    ScaffoldMessenger.of(context).showSnackBar(
      _quickFeedback(
          insideBubble ? '图片已放入气泡，可继续移动、缩放和旋转' : '图片元素已添加，可直接在画布上调整'),
    );
  }

  Future<String?> _askShortText({
    required String title,
    required String initialValue,
    required String label,
  }) async {
    final controller = TextEditingController(text: initialValue);
    try {
      return await _showTextDialog<String>(
        controller,
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: LText(title),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 40,
            contextMenuBuilder: buildAppTextContextMenu,
            decoration: InputDecoration(labelText: tr(label)),
            onSubmitted: (value) => Navigator.pop(
              dialogContext,
              value.trim(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: LText('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                dialogContext,
                controller.text.trim(),
              ),
              child: LText('确定'),
            ),
          ],
        ),
      );
    } finally {
      // Controller ownership ends when the route transition completes.
    }
  }

  Future<bool> _commitStickerLibraryMutation(
    List<StickerAsset> nextStickers, {
    String failurePrefix = '保存表情包库失败',
  }) async {
    // M7-06: Reject immediately when window close write gate is closed without
    // mutating UI state or corrupting in-flight mutation rollback order.
    if (isStickerLibraryClosing) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$failurePrefix：窗口正在保存并关闭，请稍候')),
        );
      }
      return false;
    }
    final seq = ++_stickerMutationSeq;
    final entry = (seq: seq, list: nextStickers);
    _pendingStickerMutations.add(entry);
    _stickers = nextStickers;
    try {
      await saveStickerLibrary(nextStickers);
      _lastPersistedStickers = nextStickers;
      _pendingStickerMutations.removeWhere((e) => e.seq == seq);
      if (_pendingStickerMutations.isEmpty) {
        _stickers = _lastPersistedStickers;
      }
      return true;
    } catch (error) {
      // M-12, M6-10 & M7-06: Remove this failed entry from the pending stack;
      // if older/newer in-flight writes remain, display the newest surviving
      // pending state and keep Dart's sticky error intact. Once ALL in-flight
      // writes settle, restore `_stickers = _lastPersistedStickers` (true disk
      // baseline) and clear Dart's sticky save error cleanly!
      _pendingStickerMutations.removeWhere((e) => e.seq == seq);
      if (_pendingStickerMutations.isNotEmpty) {
        _stickers = _pendingStickerMutations.last.list;
      } else {
        _stickers = _lastPersistedStickers;
        clearUnresolvedStickerSaveErrorAfterRollback();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$failurePrefix：$error')),
        );
      }
      return false;
    }
  }

  Future<void> _importStickers(String category) async {
    final files = await pickImageFiles();
    if (files == null || files.isEmpty) return;
    final supported =
        files.where((file) => _supportedPlacedImageName(file.name)).toList();
    if (supported.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          _quickFeedback('表情包库仅支持 PNG、JPG 和静态 WebP'),
        );
      }
      return;
    }
    // M8-06: Skip empty/zero-byte image files so they can never poison the
    // sticker library on disk and cause strict startup validation fallback.
    final validFiles = supported.where((file) => file.bytes.isNotEmpty).toList();
    if (validFiles.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          _quickFeedback('所选图片文件为空或损坏，未导入表情包库'),
        );
      }
      return;
    }
    final now = DateTime.now().toUtc();
    final additions = [
      for (var i = 0; i < validFiles.length; i++)
        StickerAsset(
          id: 'sticker-${now.microsecondsSinceEpoch}-$i-${validFiles[i].name.hashCode}',
          name: validFiles[i].name.replaceFirst(RegExp(r'\.[^.]+$'), ''),
          category: category.isEmpty ? '未分类' : category,
          bytes: Uint8List.fromList(validFiles[i].bytes),
          createdAt: now,
        ),
    ];
    final skippedEmpty = supported.length - validFiles.length;
    final saved = await _commitStickerLibraryMutation([...additions, ..._stickers]);
    // L9-04: Only show partial-import success feedback when persistence actually succeeded.
    if (saved && skippedEmpty > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        _quickFeedback('已跳过 $skippedEmpty 个空文件，其余表情包已导入'),
      );
    }
  }

  Future<void> _showStickerLibrary() async {
    var query = '';
    var category = '全部';
    final search = TextEditingController();
    try {
      await _showTextDialog<void>(
        search,
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            final categories = <String>{
              '全部',
              '最近使用',
              '收藏',
              ..._stickers.map((asset) => asset.category),
            }.toList();
            final filtered = _stickers.where((asset) {
              final queryMatches = query.isEmpty ||
                  asset.name.toLowerCase().contains(query.toLowerCase()) ||
                  asset.category.toLowerCase().contains(query.toLowerCase());
              final categoryMatches = switch (category) {
                '全部' => true,
                '最近使用' => asset.lastUsedAt != null,
                '收藏' => asset.favorite,
                _ => asset.category == category,
              };
              return queryMatches && categoryMatches;
            }).toList()
              ..sort((a, b) {
                if (category == '最近使用') {
                  return (b.lastUsedAt ??
                          DateTime.fromMillisecondsSinceEpoch(0))
                      .compareTo(a.lastUsedAt ??
                          DateTime.fromMillisecondsSinceEpoch(0));
                }
                return b.createdAt.compareTo(a.createdAt);
              });

            Future<void> useAsset(StickerAsset asset, bool insideBubble) async {
              final pinPage = _page;
              final pinBubble = insideBubble ? _bubble : null;
              final pinBubbleDelGen = pinBubble == null
                  ? 0
                  : (_bubbleRemovalGeneration[pinBubble.caption.bubbleId] ?? 0);
              final pinEpoch = _projectSessionEpoch;
              final pinProjectId = _activeProjectId;
              // M8-05: Always read the LIVE sticker entry from `_stickers` by ID
              // instead of the stale UI-closure `asset` so tapping a sticker
              // right after toggling favorite never reverts `favorite: true`!
              final liveAsset =
                  _stickers.where((item) => item.id == asset.id).firstOrNull ??
                      asset;
              final used = liveAsset.copyWith(lastUsedAt: DateTime.now().toUtc());
              final nextStickers = [
                for (final item in _stickers)
                  item.id == asset.id ? used : item,
              ];
              final saved = await _commitStickerLibraryMutation(nextStickers);
              if (!saved) {
                if (dialogContext.mounted) setDialogState(() {});
                return;
              }
              if (!dialogContext.mounted || !mounted) return;
              Navigator.pop(dialogContext);
              await _insertPlacedImage(
                name: asset.name,
                bytes: asset.bytes,
                insideBubble: insideBubble,
                pinnedPage: pinPage,
                pinnedBubble: pinBubble,
                pinnedBubbleDelGen: pinBubbleDelGen,
                pinnedEpoch: pinEpoch,
                pinnedProjectId: pinProjectId,
              );
            }

            final size = workspaceDialogContentSize(
              MediaQuery.sizeOf(context),
              maxWidth: 860,
              maxHeight: 680,
            );
            return AlertDialog(
              title: Row(
                children: [
                  const Icon(Icons.emoji_emotions_outlined),
                  const SizedBox(width: 10),
                  Expanded(child: LText('全局表情包库')),
                  FilledButton.icon(
                    onPressed: () async {
                      var targetCategory = category;
                      if (const {'全部', '最近使用', '收藏'}.contains(targetCategory)) {
                        targetCategory = '未分类';
                      }
                      await _importStickers(targetCategory);
                      if (dialogContext.mounted) setDialogState(() {});
                    },
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    label: LText('加入表情包'),
                  ),
                ],
              ),
              content: SizedBox(
                width: size.width,
                height: size.height,
                child: Column(
                  children: [
                    TextField(
                      controller: search,
                      contextMenuBuilder: buildAppTextContextMenu,
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: tr('搜索名称或分类'),
                        suffixIcon: query.isEmpty
                            ? null
                            : IconButton(
                                onPressed: () {
                                  search.clear();
                                  setDialogState(() => query = '');
                                },
                                icon: const Icon(Icons.close),
                              ),
                      ),
                      onChanged: (value) => setDialogState(() => query = value),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 42,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: categories.length + 1,
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (context, index) {
                          if (index == categories.length) {
                            return ActionChip(
                              avatar: const Icon(
                                  Icons.create_new_folder_outlined,
                                  size: 18),
                              label: LText('新建分类'),
                              onPressed: () async {
                                final value = await _askShortText(
                                  title: '新建表情包分类',
                                  initialValue: '',
                                  label: '分类名称',
                                );
                                if (value != null &&
                                    value.isNotEmpty &&
                                    dialogContext.mounted) {
                                  setDialogState(() => category = value);
                                }
                              },
                            );
                          }
                          final item = categories[index];
                          return FilterChip(
                            label: LText(item),
                            selected: category == item,
                            onSelected: (_) =>
                                setDialogState(() => category = item),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.photo_library_outlined,
                                      size: 52, color: AppColors.muted),
                                  const SizedBox(height: 10),
                                  LText(query.isEmpty
                                      ? '表情包库还是空的，点击右上角加入图片'
                                      : '没有找到匹配的表情包'),
                                ],
                              ),
                            )
                          : GridView.builder(
                              gridDelegate:
                                  const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 180,
                                mainAxisExtent: 205,
                                crossAxisSpacing: 12,
                                mainAxisSpacing: 12,
                              ),
                              itemCount: filtered.length,
                              itemBuilder: (context, index) {
                                final asset = filtered[index];
                                return Card(
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: () => useAsset(asset, false),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Expanded(
                                          child: ColoredBox(
                                            color: AppColors.canvas,
                                            child: Image.memory(
                                              asset.bytes,
                                              fit: BoxFit.contain,
                                              gaplessPlayback: true,
                                              errorBuilder: (_, __, ___) =>
                                                  const Icon(
                                                Icons.broken_image_outlined,
                                                color: AppColors.muted,
                                              ),
                                            ),
                                          ),
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                              9, 7, 5, 3),
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  asset.name,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700),
                                                ),
                                              ),
                                              IconButton(
                                                visualDensity:
                                                    VisualDensity.compact,
                                                tooltip: tr(asset.favorite
                                                    ? '取消收藏'
                                                    : '收藏'),
                                                onPressed: () async {
                                                  final nextStickers = [
                                                    for (final item
                                                        in _stickers)
                                                      item.id == asset.id
                                                          ? item.copyWith(
                                                              favorite: !item
                                                                  .favorite)
                                                          : item,
                                                  ];
                                                  // M8-05: Rebuild dialog right
                                                  // after optimistic update AND
                                                  // after settlement so stale
                                                  // card snapshots refresh fast.
                                                  final commitFuture =
                                                      _commitStickerLibraryMutation(
                                                          nextStickers);
                                                  if (dialogContext.mounted) {
                                                    setDialogState(() {});
                                                  }
                                                  await commitFuture;
                                                  if (dialogContext.mounted) {
                                                    setDialogState(() {});
                                                  }
                                                },
                                                icon: Icon(
                                                  asset.favorite
                                                      ? Icons.star
                                                      : Icons.star_border,
                                                  color: asset.favorite
                                                      ? AppColors.warning
                                                      : AppColors.muted,
                                                ),
                                              ),
                                              PopupMenuButton<String>(
                                                position:
                                                    PopupMenuPosition.under,
                                                offset: const Offset(0, 4),
                                                tooltip: tr('更多操作'),
                                                onSelected: (value) async {
                                                  if (value == 'bubble') {
                                                    await useAsset(asset, true);
                                                    return;
                                                  }
                                                  List<StickerAsset>? nextStickers;
                                                  if (value == 'rename') {
                                                    final name =
                                                        await _askShortText(
                                                      title: '重命名表情包',
                                                      initialValue: asset.name,
                                                      label: '表情包名称',
                                                    );
                                                    if (name != null &&
                                                        name.isNotEmpty) {
                                                      nextStickers = [
                                                        for (final item
                                                            in _stickers)
                                                          item.id == asset.id
                                                              ? item.copyWith(
                                                                  name: name)
                                                              : item,
                                                      ];
                                                    }
                                                  } else if (value ==
                                                      'category') {
                                                    final value =
                                                        await _askShortText(
                                                      title: '修改分类',
                                                      initialValue:
                                                          asset.category,
                                                      label: '分类名称',
                                                    );
                                                    if (value != null &&
                                                        value.isNotEmpty) {
                                                      nextStickers = [
                                                        for (final item
                                                            in _stickers)
                                                          item.id == asset.id
                                                              ? item.copyWith(
                                                                  category:
                                                                      value)
                                                              : item,
                                                      ];
                                                    }
                                                  } else if (value ==
                                                      'delete') {
                                                    nextStickers = [
                                                      for (final item
                                                          in _stickers)
                                                        if (item.id !=
                                                            asset.id)
                                                          item,
                                                    ];
                                                  }
                                                  if (nextStickers != null) {
                                                    await _commitStickerLibraryMutation(
                                                        nextStickers);
                                                    if (dialogContext.mounted) {
                                                      setDialogState(() {});
                                                    }
                                                  }
                                                },
                                                itemBuilder: (_) => [
                                                  PopupMenuItem(
                                                    value: 'bubble',
                                                    enabled: _bubble != null,
                                                    child: LText('放进当前气泡'),
                                                  ),
                                                  PopupMenuItem(
                                                      value: 'rename',
                                                      child: LText('重命名')),
                                                  PopupMenuItem(
                                                      value: 'category',
                                                      child: LText('修改分类')),
                                                  PopupMenuItem(
                                                      value: 'delete',
                                                      child: LText('从库中删除')),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                              9, 0, 9, 8),
                                          child: Text(
                                            asset.category,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                                fontSize: 11,
                                                color: AppColors.muted),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: LText('关闭'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      // Controller ownership ends when the route transition completes.
    }
  }

  void _replacePlacedImage(
    PlacedImage image, {
    bool remember = false,
    bool deferCommit = false,
  }) {
    if (_isReadOnlyProtected) {
      if (!deferCommit) _notifyReadOnlyProtectionBlocked();
      return;
    }
    final page = _page;
    if (page == null || page.placedImages.isEmpty) return;
    if (remember) {
      _finishEdit();
      _remember(currentPageOnly: true);
    }
    final safeIdx = _selectedImage.clamp(0, page.placedImages.length - 1);
    _selectedImage = safeIdx;
    if (deferCommit) {
      final wasDirty = _dirty;
      final hadSaveFailure = _autoSaveFailed || _saveError != null;
      page.placedImages[safeIdx] = image;
      page.approved = false;
      _dragMutated = true;
      _dirty = true;
      _autoSaveFailed = false;
      _saveError = null;
      _canvasRevision.value++;
      if (!wasDirty || hadSaveFailure) _saveStatusRevision.value++;
      return;
    }
    setState(() {
      page.placedImages[safeIdx] = image;
      page.approved = false;
      _markDirty(dirtyPageIndex: _selectedPage);
    });
    _inspectorUiRevision.value++;
  }

  void _replacePlacedImageDuringDrag(PlacedImage image) {
    if (_isReadOnlyProtected) return;
    final page = _page;
    if (page == null || page.placedImages.isEmpty) return;
    final safeIdx = _selectedImage.clamp(0, page.placedImages.length - 1);
    _selectedImage = safeIdx;
    final wasDirty = _dirty;
    final hadSaveFailure = _autoSaveFailed || _saveError != null;
    page.placedImages[safeIdx] = image;
    page.approved = false;
    _dragMutated = true;
    _dirty = true;
    _autoSaveFailed = false;
    _saveError = null;
    _canvasRevision.value++;
    if (!wasDirty || hadSaveFailure) _saveStatusRevision.value++;
  }

  void _deletePlacedImage() {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    _finishEdit();
    final page = _page;
    final image = _placedImage;
    if (page == null || image == null) return;
    final safeIdx = _selectedImage.clamp(0, page.placedImages.length - 1);
    _remember(currentPageOnly: true);
    late final PlacedImage removed;
    setState(() {
      removed = page.placedImages.removeAt(safeIdx);
      _cancelActiveDrag();
      _selectedImage = page.placedImages.isEmpty
          ? 0
          : safeIdx.clamp(0, page.placedImages.length - 1);
      _canvasSelection = _CanvasSelection.none;
      _selectionVisible = false;
      page.approved = false;
      _markDirty();
    });
    _disposeImageSafely(removed.image);
    _canvasRevision.value++;
  }

  void _movePlacedImageLayer(int delta) {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    final page = _page;
    if (page == null || page.placedImages.length < 2) return;
    _finishEdit();
    final currentIdx = _selectedImage.clamp(0, page.placedImages.length - 1);
    final target = (currentIdx + delta).clamp(0, page.placedImages.length - 1);
    if (target == currentIdx) return;
    _remember(currentPageOnly: true);
    setState(() {
      final image = page.placedImages.removeAt(currentIdx);
      page.placedImages.insert(target, image);
      _selectedImage = target;
      page.approved = false;
      _markDirty();
    });
    _canvasRevision.value++;
  }

  void _duplicateBubble() {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    _finishEdit();
    final page = _page;
    final source = _bubble;
    if (page == null || source == null) return;
    _remember(currentPageOnly: true);
    final caption = source.caption.copyWith(
      text: '${source.caption.text}${tr('（副本）')}',
      bubbleId: _nextUniqueBubbleId(page),
    );
    final bubble = source.copyWith(
      caption: caption,
      x: (source.x + 24)
          .clamp(0, math.max(0.0, page.originalWidth - source.width)),
      y: (source.y + 24)
          .clamp(0, math.max(0.0, page.originalHeight - source.height)),
    );
    setState(() {
      final boundCopies = [
        for (final image in page.placedImages)
          if (image.bubbleId == source.caption.bubbleId)
            image.copyWith(
                id: newPlacedImageId(),
                image: image.image.clone(),
                bubbleId: caption.bubbleId,
                x: image.x + bubble.x - source.x,
                y: image.y + bubble.y - source.y)
      ];
      page.placedImages.addAll(boundCopies);
      if (boundCopies.isNotEmpty) _structureDirty = true;
      page.captions.add(caption);
      page.placements.add(bubble);
      _selectedBubble = page.placements.length - 1;
      _selectionVisible = true;
      _canvasSelection = _CanvasSelection.bubble;
      _tailEditMode = false;
      _inspectorVisible = true;
      page.approved = false;
      _markDirty();
    });
  }

  bool _bubbleHasVisibleTail(BubblePlacement? bubble) {
    if (bubble == null || bubble.shape == BubbleShape.plainText) return false;
    final customStyle = bubble.shape == BubbleShape.custom
        ? CustomBubbleLibrary.instance.styleFor(bubble.customBubbleStyleId)
        : null;
    return effectiveTailStyle(
          bubble.shape,
          bubble.tailStyle,
          customStyle: customStyle,
        ) !=
        TailStyle.none;
  }

  bool get _isTailEditActive =>
      _tailEditMode &&
      _showRendered &&
      _selectionVisible &&
      _canvasSelection == _CanvasSelection.bubble &&
      _bubbleHasVisibleTail(_bubble);

  void _setTailEditMode(bool enabled) {
    final next = enabled &&
        _showRendered &&
        _selectionVisible &&
        _canvasSelection == _CanvasSelection.bubble &&
        _bubbleHasVisibleTail(_bubble);
    if (_tailEditMode == next) return;
    if (next && _isTextInputFocused()) {
      _commandFocus.requestFocus();
    }
    setState(() {
      _tailEditMode = next;
      _tailEditModeEpoch++;
      _clearTailTipTapRecord();
      if (next) _secTailOpen = true;
      _dragMode = null;
      _hoverMode = null;
    });
    _canvasCursor.value = SystemMouseCursors.basic;
    _canvasRevision.value++;
    _inspectorUiRevision.value++;
  }

  Widget _tailEditModeToolbarChip({
    bool compact = false,
    bool iconOnly = false,
  }) {
    final active = _isTailEditActive;
    const sky = Color(0xff0284c7);
    final tip = tr(
      active
          ? '当前处于画布调尾巴模式（框体已锁定防误触），点击切回调框模式或按 Esc 退出'
          : '进入画布调尾巴模式（仅显示尾巴控制点，避免与缩放框误触）',
    );
    if (iconOnly) {
      return IconButton(
        key: const ValueKey('canvas-toggle-tail-edit-mode'),
        tooltip: tip,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: active ? sky : const Color(0xfff0f9ff),
          foregroundColor: active ? Colors.white : sky,
        ),
        onPressed: () => _setTailEditMode(!active),
        icon: Icon(
          active ? Icons.check_circle_outline : Icons.near_me_outlined,
          size: 17,
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(right: compact ? 2 : 6),
      child: Tooltip(
        message: tip,
        child: Material(
          key: const ValueKey('canvas-toggle-tail-edit-mode'),
          color: active ? sky : const Color(0xfff0f9ff),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: active ? sky : const Color(0xff7dd3fc),
              width: active ? 1.4 : 1.1,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => _setTailEditMode(!active),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 : 10,
                vertical: compact ? 4 : 5,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    active ? Icons.check_circle_outline : Icons.near_me_outlined,
                    size: 14,
                    color: active ? Colors.white : sky,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    active
                        ? (compact ? '完成调尾' : '调尾巴中 · 切回调框')
                        : '调尾巴',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: active ? Colors.white : const Color(0xff0369a1),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _deleteBubble() {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    _finishEdit();
    final page = _page;
    if (page == null || page.placements.isEmpty) return;
    _remember(currentPageOnly: true);
    final removedBubbleId = page.placements[_selectedBubble].caption.bubbleId;
    setState(() {
      page.placements.removeAt(_selectedBubble);
      page.captions.removeAt(_selectedBubble);
      _recordBubbleRemoved(removedBubbleId);
      _cancelActiveDrag();
      _multiSelected.remove(removedBubbleId);
      page.placedImages = [
        for (final image in page.placedImages)
          image.bubbleId == removedBubbleId
              ? image.copyWith(bubbleId: null)
              : image,
      ];
      _selectedBubble = page.placements.isEmpty
          ? 0
          : _selectedBubble.clamp(0, page.placements.length - 1);
      _selectionVisible = false;
      _tailEditMode = false;
      _canvasSelection = _CanvasSelection.none;
      page.approved = false;
      _markDirty();
    });
  }

  void _moveLayer(int delta) {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    _finishEdit();
    final page = _page;
    if (page == null || page.placements.length < 2) return;
    final target = (_selectedBubble + delta).clamp(
      0,
      page.placements.length - 1,
    );
    if (target == _selectedBubble) return;
    _remember(currentPageOnly: true);
    setState(() {
      final bubble = page.placements.removeAt(_selectedBubble);
      final caption = page.captions.removeAt(_selectedBubble);
      page.placements.insert(target, bubble);
      page.captions.insert(target, caption);
      _selectedBubble = target;
      page.approved = false;
      _markDirty();
    });
  }

  void _selectPage(int index) {
    _cancelActiveDrag();
    _finishEdit();
    _canvasTransformController.value = Matrix4.identity();
    setState(() {
      _selectedPage = index;
      _selectedBubble = 0;
      _selectedImage = 0;
      _canvasSelection = _CanvasSelection.none;
      _selectionVisible = false;
      _tailEditMode = false;
      // Keep project undo/redo history while navigating pages.
    });
    unawaited(_loadSelectedPageSource());
  }

  Future<void> _exportAll({
    List<int>? retryIndexes,
    Map<int, String>? retryFileNames,
    ProjectDocument? retrySnapshot,
    FrozenCustomStyleSnapshot? retryFrozenStyles,
  }) async {
    // R23: Retrying from a frozen snapshot must NOT abort just because the live
    // workspace pages were later emptied.
    if (retrySnapshot == null && _pages.isEmpty) return;
    final leaseId = _tryAcquireExportLease();
    if (leaseId == null) {
      retryFrozenStyles?.dispose();
      return;
    }
    _finishEdit();
    // Freeze ONE immutable snapshot + frozen custom bubble/tail handles shared
    // across preview dialog, preflight, rendering, and retry (D06, D34, R22).
    final snapshot = retrySnapshot ?? (_document ?? _captureDocument());
    if (snapshot.pages.isEmpty) {
      retryFrozenStyles?.dispose();
      _releaseExportLease(leaseId);
      return;
    }
    _activeExportSnapshot = snapshot;
    final pages = snapshot.toPages();
    FrozenCustomStyleSnapshot? frozenStyles = retryFrozenStyles;
    var transferFrozenToRetry = false;
    var transferFrozenToManualList = false;
    BuildContext? progressContext;
    var dialogVisible = false;
    List<int>? retryToRun;
    List<int>? manualListIndexes;
    List<ImagePage>? manualListPages;
    Map<int, String> fileNamesByIndex =
        retryFileNames ?? const <int, String>{};
    try {
      frozenStyles ??= await FrozenCustomStyleSnapshot.capture(
        pages,
        fallbackBubbles: _sessionCustomBubbles,
        fallbackTails: _sessionCustomTails,
      );
      List<int>? selectedIndexes = retryIndexes;
      if (selectedIndexes == null) {
        final chosen = await _chooseExportPages(pages);
        if (chosen == null || chosen.selectedIndexes.isEmpty || !mounted) {
          return;
        }
        selectedIndexes = chosen.selectedIndexes;
        fileNamesByIndex = chosen.fileNamesByIndex;
        _useBrowserDownloads = chosen.useBrowserDownloads;
      }
      selectedIndexes = selectedIndexes
          .where((i) => i >= 0 && i < pages.length)
          .toSet()
          .toList()
        ..sort();
      if (selectedIndexes.isEmpty || !mounted) return;
      if (!await _confirmLargeExport(pages, selectedIndexes) || !mounted) {
        return;
      }
      final hasAnyBubbles =
          selectedIndexes.any((index) => pages[index].placements.isNotEmpty);
      if (hasAnyBubbles) {
        await FontLibrary.instance.ensureFallbackFontsLoaded();
      }
      final warnings = <String>[];
      for (final index in selectedIndexes) {
        for (final bubble in pages[index].placements) {
          final font = await FontLibrary.instance.resolve(bubble.fontFamily,
              assetId: bubble.fontAssetId, text: bubble.caption.text);
          if (font.hasWarning) {
            warnings.add(
                '${index + 1} · ${bubble.caption.bubbleId}：字体缺失/缺字，将使用替代字形');
          }
          final layout = frozenStyles.run(
            () => const TextLayoutService().layout(bubble),
          );
          if (layout.overflow) {
            warnings
                .add('${index + 1} · ${bubble.caption.bubbleId}：文字超框，可遮挡其他内容');
          }
          final lineMetrics = layout.painter.computeLineMetrics();
          var minLineLeft = 0.0;
          var maxLineRight = layout.painter.width;
          if (lineMetrics.isNotEmpty) {
            minLineLeft = lineMetrics.first.left;
            maxLineRight = lineMetrics.first.left + lineMetrics.first.width;
            for (var li = 1; li < lineMetrics.length; li++) {
              final line = lineMetrics[li];
              if (line.left < minLineLeft) minLineLeft = line.left;
              final right = line.left + line.width;
              if (right > maxLineRight) maxLineRight = right;
            }
          }
          final painted = Rect.fromLTRB(
                  bubble.x + layout.paintOffset.dx + minLineLeft,
                  bubble.y + layout.paintOffset.dy,
                  bubble.x + layout.paintOffset.dx + maxLineRight,
                  bubble.y + layout.paintOffset.dy + layout.painter.height)
              .inflate(bubble.textStrokeWidth / 2);
          if (painted.left < 0 ||
              painted.top < 0 ||
              painted.right > pages[index].originalWidth ||
              painted.bottom > pages[index].originalHeight) {
            warnings
                .add('${index + 1} · ${bubble.caption.bubbleId}：文字出界，将被整页边界裁切');
          }
          layout.dispose();
        }
      }
      if (!mounted) return;
      if (warnings.isNotEmpty) {
        final proceed = await showDialog<bool>(
            context: context,
            builder: (c) => AlertDialog(
                    title: const Text('导出技术预检'),
                    content: SingleChildScrollView(
                        child: Text(
                            '${warnings.take(20).join('\n')}\n\n继续会保留预览中的字号和断行，不自动缩字；文字可越框，但整页边界仍裁切。')),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(c, false),
                          child: const Text('返回调整')),
                      FilledButton(
                          onPressed: () => Navigator.pop(c, true),
                          child: const Text('确认并继续'))
                    ]));
        if (proceed != true) return;
      }
      String? directory;
      if (_useBrowserDownloads && supportsIndividualBrowserDownloads) {
        directory = 'browser-download:individual-png';
      } else if (!_settings.askExportLocation &&
          _settings.exportDirectory.trim().isNotEmpty &&
          await canReuseExportDirectory(_settings.exportDirectory.trim())) {
        directory = _settings.exportDirectory.trim();
      } else {
        directory = await chooseImageExportDirectory(
          initialDirectory: _settings.exportDirectory.isEmpty
              ? null
              : _settings.exportDirectory,
        );
      }
      if (directory == null || !mounted) return;
      _failedExportIndexes.clear();
      _cancelExport = false;
      _exportDone = 0;
      _exportTotal = selectedIndexes.length;
      final exportGen = ++_exportGeneration;
      setState(() => _exporting = true);
      dialogVisible = true;
      unawaited(showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (c) {
            progressContext = c;
            return PopScope(
                canPop: false,
                child: ValueListenableBuilder<int>(
                    valueListenable: _exportProgress,
                    builder: (context, _, child) => AlertDialog(
                            title: const Text('正在导出图片'),
                            content: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  LinearProgressIndicator(
                                      value: _exportTotal == 0
                                          ? 0
                                          : _exportDone / _exportTotal),
                                  const SizedBox(height: 12),
                                  Text(
                                      '$_exportDone / $_exportTotal · 修订 ${snapshot.revision}'),
                                  Text(exportTargetLabel(directory!),
                                      style: const TextStyle(fontSize: 11))
                                ]),
                            actions: [
                              TextButton(
                                  onPressed: () {
                                    _cancelExport = true;
                                    _exportProgress.value++;
                                  },
                                  child: Text(
                                      _cancelExport ? '正在取消（当前文件完成后）' : '取消'))
                            ])));
          }).whenComplete(() => dialogVisible = false));
      var exported = 0, skipped = 0;
      var overwriteAll = false;
      final errors = <String>[];
      for (final index in selectedIndexes) {
        if (_cancelExport || !mounted) break;
        final customFileName = fileNamesByIndex[index];
        final fileName = customFileName ??
            exportImageName(pages[index], index,
                numbered: _settings.numberedExportNames);
        var overwrite = overwriteAll;
        try {
          if (!overwrite && await exportImageExists(directory, fileName)) {
            final choice = await _askExistingImage(fileName);
            if (choice == _ExistingImageChoice.cancel) {
              _cancelExport = true;
              break;
            }
            if (choice == _ExistingImageChoice.skip) {
              skipped++;
              _exportDone++;
              if (mounted) _exportProgress.value++;
              continue;
            }
            overwriteAll = choice == _ExistingImageChoice.overwriteAll;
            overwrite = true;
          }
          final rendered = await renderPageForExport(
            pages[index],
            index,
            numbered: _settings.numberedExportNames,
            fileNameOverride: customFileName,
            frozenStyles: frozenStyles,
          );
          if (_cancelExport) break;
          await writeExportImage(directory, rendered.fileName, rendered.bytes,
              overwrite: overwrite);
          exported++;
        } catch (error) {
          _failedExportIndexes.add(index);
          errors.add('$fileName：$error');
        }
        _exportDone++;
        if (mounted) _exportProgress.value++;
        await Future<void>.delayed(Duration.zero);
      }
      if (dialogVisible && progressContext?.mounted == true) {
        Navigator.pop(progressContext!);
      }
      if (mounted) {
        if (exportGen == _exportGeneration) {
          setState(() => _exporting = false);
        }
        retryToRun = await showDialog<List<int>?>(
            context: context,
            builder: (c) => AlertDialog(
                    title: Text(_cancelExport
                        ? '导出已取消'
                        : errors.isNotEmpty
                            ? '部分图片导出失败'
                            : '导出结束'),
                    content: SingleChildScrollView(
                        child: Text(
                            '$exported 张${isBrowserDownloadExport(directory!) ? '已交给浏览器下载（请检查下载记录）' : '已写入目录'}；跳过 $skipped 张，失败 ${errors.length} 张。\n${errors.take(10).join('\n')}\n'
                            '${isBrowserDownloadExport(directory) ? '若浏览器阻止连续下载，请允许该站点多文件下载，或使用下方逐图保存。' : exportTargetLabel(directory)}')),
                    actions: [
                      if (isBrowserDownloadExport(directory))
                        TextButton(
                            onPressed: () {
                              // M10: Keep frozen custom styles alive for manual
                              // per-image download list instead of disposing early.
                              manualListIndexes = List<int>.of(selectedIndexes!);
                              manualListPages = snapshot.toPages();
                              Navigator.pop(c);
                            },
                            child: const Text('逐图保存列表')),
                      if (_failedExportIndexes.isNotEmpty)
                        TextButton(
                            onPressed: () {
                              final retry = List<int>.of(_failedExportIndexes);
                              Navigator.pop(c, retry);
                            },
                            child: const Text('重试失败图片')),
                      FilledButton(
                          onPressed: () => Navigator.pop(c),
                          child: const Text('关闭'))
                    ]));
      }
    } catch (error) {
      if (mounted) {
        if (dialogVisible && progressContext?.mounted == true) {
          Navigator.pop(progressContext!);
        }
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('导出失败：$error')));
      }
    } finally {
      _disposePagesSafely(pages);
      if (retryToRun != null && retryToRun.isNotEmpty && mounted) {
        transferFrozenToRetry = true;
      } else if (manualListIndexes != null &&
          manualListPages != null &&
          mounted) {
        transferFrozenToManualList = true;
      } else {
        if (manualListPages != null) _disposePages(manualListPages!);
        frozenStyles?.dispose();
        if (identical(_activeExportSnapshot, snapshot)) {
          _activeExportSnapshot = null;
        }
      }
      _releaseExportLease(leaseId);
    }
    if (transferFrozenToManualList &&
        manualListIndexes != null &&
        manualListPages != null &&
        mounted) {
      unawaited(
        _showManualDownloadList(
          manualListPages!,
          manualListIndexes!,
          fileNamesByIndex: fileNamesByIndex,
          frozenStyles: frozenStyles,
          ownedSnapshot: snapshot,
        ),
      );
      return;
    }
    if (transferFrozenToRetry &&
        retryToRun != null &&
        retryToRun.isNotEmpty &&
        mounted) {
      unawaited(_exportAll(
        retryIndexes: retryToRun,
        retryFileNames: fileNamesByIndex,
        retrySnapshot: snapshot,
        retryFrozenStyles: frozenStyles,
      ));
    }
  }

  Future<void> _showManualDownloadList(
    List<ImagePage> pages,
    List<int> indexes, {
    Map<int, String> fileNamesByIndex = const <int, String>{},
    FrozenCustomStyleSnapshot? frozenStyles,
    ProjectDocument? ownedSnapshot,
  }) async {
    // M10 & R3-M08: Reuse the exact frozen pages & FrozenCustomStyleSnapshot
    // captured for this export batch, and defer disposal until ALL in-flight
    // single-page renders triggered from the list have settled.
    final copy = pages;
    final inFlightExports = <Future<void>>{};
    try {
      if (!mounted) return;
      await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
                  title: const Text('逐图保存'),
                  content: SizedBox(
                      width: (MediaQuery.sizeOf(c).width - 64).clamp(260.0, 420.0),
                      height: (MediaQuery.sizeOf(c).height - 200).clamp(200.0, 350.0),
                      child: ListView(children: [
                        for (final index in indexes)
                          ListTile(
                              title: Text(
                                  fileNamesByIndex[index] ?? copy[index].name),
                              subtitle: fileNamesByIndex[index] != null
                                  ? Text(copy[index].name,
                                      style: const TextStyle(fontSize: 11))
                                  : null,
                              trailing: IconButton(
                                  icon: const Icon(Icons.download),
                                  onPressed: () {
                                    late final Future<void> job;
                                    job = () async {
                                      final jobPage = DocumentPage.capture(
                                              copy[index], _documentAssets)
                                          .toPage();
                                      try {
                                        final rendered =
                                            await renderPageForExport(
                                                jobPage, index,
                                                numbered: _settings
                                                    .numberedExportNames,
                                                fileNameOverride:
                                                    fileNamesByIndex[index],
                                                frozenStyles: frozenStyles);
                                        await writeExportImage(
                                            'browser-download:manual',
                                            rendered.fileName,
                                            rendered.bytes,
                                            overwrite: true);
                                      } catch (error) {
                                        if (mounted) {
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(SnackBar(
                                                  content: Text(
                                                      '单张导出失败：$error')));
                                        }
                                      } finally {
                                        jobPage.dispose();
                                      }
                                    }();
                                    inFlightExports.add(job);
                                    unawaited(
                                      job.whenComplete(
                                        () => inFlightExports.remove(job),
                                      ),
                                    );
                                  }))
                      ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('关闭'))
                  ]));
    } finally {
      if (inFlightExports.isNotEmpty) {
        await Future.wait(List.of(inFlightExports))
            .catchError((_) => const <void>[]);
      }
      _disposePages(copy);
      frozenStyles?.dispose();
      if (ownedSnapshot != null &&
          identical(_activeExportSnapshot, ownedSnapshot)) {
        _activeExportSnapshot = null;
      }
    }
  }

  Future<bool> _confirmLargeExport(
      List<ImagePage> pages, List<int> indexes) async {
    var largestBytes = 0;
    ImagePage? largestPage;
    for (final index in indexes) {
      final page = pages[index];
      final estimate = page.originalWidth * page.originalHeight * 4;
      if (estimate > largestBytes) {
        largestBytes = estimate;
        largestPage = page;
      }
    }
    const warningThreshold = 220 * 1024 * 1024;
    if (largestBytes < warningThreshold || largestPage == null) return true;
    final megabytes = (largestBytes / 1024 / 1024).round();
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: LText('检测到超大图片'),
            content: LText(
              '${largestPage!.name} 为 ${largestPage.originalWidth} × ${largestPage.originalHeight}。'
              '单张渲染画布至少需要约 $megabytes MB 内存，PNG 编码期间还会额外占用内存。\n\n'
              '软件会逐张导出且使用二进制写盘，但该图片编码时仍可能短暂停顿。建议先关闭其他大型程序。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: LText('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: LText('继续逐张导出'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<BatchExportSelection?> _chooseExportPages(
    List<ImagePage> snapshotPages,
  ) async {
    return showBatchExportDialog(
      context: context,
      pages: snapshotPages,
      currentPageIndex: snapshotPages.isEmpty
          ? 0
          : _selectedPage.clamp(0, snapshotPages.length - 1),
      projectName: _projectName,
      settings: _settings,
      onPersistNamingSettings: (updated) async {
        final next = await updateAppSettings(
          (latest) => latest.copyWith(exportNaming: updated),
        );
        if (mounted) {
          setState(() => _settings = _settings.copyWith(
                aiBubblePolicy: next.aiBubblePolicy,
                exportNaming: next.exportNaming,
              ));
        }
      },
      onPersistActiveRule: (activePresetId, activeRule) async {
        final next = await updateAppSettings(
          (latest) => latest.copyWith(
            exportNaming: latest.exportNaming.copyWith(
              activePresetId: activePresetId,
              clearActivePresetId: activePresetId == null,
              activeRule: activeRule,
            ),
          ),
        );
        if (mounted) {
          setState(() => _settings = _settings.copyWith(
                aiBubblePolicy: next.aiBubblePolicy,
                exportNaming: next.exportNaming,
              ));
        }
      },
    );
  }

  Future<_ExistingImageChoice> _askExistingImage(String fileName) async {
    return await showDialog<_ExistingImageChoice>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: LText('图片已存在'),
            content: LText('“$fileName”已在导出目录中。是否用当前修改后的成图覆盖它？'),
            actions: [
              TextButton(
                onPressed: () =>
                    Navigator.pop(context, _ExistingImageChoice.cancel),
                child: LText('取消导出'),
              ),
              TextButton(
                onPressed: () =>
                    Navigator.pop(context, _ExistingImageChoice.skip),
                child: LText('跳过此图'),
              ),
              OutlinedButton(
                onPressed: () =>
                    Navigator.pop(context, _ExistingImageChoice.overwriteAll),
                child: LText('全部覆盖'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.pop(context, _ExistingImageChoice.overwrite),
                child: LText('覆盖此图'),
              ),
            ],
          ),
        ) ??
        _ExistingImageChoice.cancel;
  }

  Future<void> _saveProject() async {
    if (_loadFailed || _overwriteSaveBlocked) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    if (_applyingVersionRestore || _switchingProjectLocked) return;
    if (_pages.isEmpty && !_canPersistEmptyProject) return;
    _finishEdit();
    _autoSaveTimer?.cancel();
    try {
      await _persistLocalProject(
        includeManifest: true,
        recordHistory: true,
        allowEmpty: _canPersistEmptyProject,
      );
      await _saveQueue.flush();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(_quickFeedback('已保存当前项目 · 修订 $_editRevision'));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败，修改仍保留：$error')));
      }
    }
  }

  Future<void> _showSavedVersions() async {
    if (_switchingProjectLocked || _processing || _applyingVersionRestore) {
      return;
    }
    try {
      _finishEdit();
      if (_dirty && !_loadFailed && !_overwriteSaveBlocked) {
        await _persistLocalProject(includeManifest: true);
      }
      await _saveQueue.flush();
      final versions = await listLocalProjectVersions(_activeProjectId);
      if (!mounted) return;
      final selected = await showDialog<LocalProjectVersion>(
          context: context,
          builder: (c) => AlertDialog(
                  title: const Text('保存版本历史'),
                  content: workspaceDialogContent(c,
                      maxWidth: 620,
                      maxHeight: 480,
                      child: versions.isEmpty
                          ? const Text('暂无保存版本')
                          : ListView(children: [
                              const Padding(
                                  padding: EdgeInsets.all(8),
                                  child: Text(
                                      '保留最近 20 个已成功提交的版本。恢复会写入新版本，且可撤销；不会承诺恢复尚未提交的输入。')),
                              for (final version in versions)
                                ListTile(
                                    leading: const Icon(Icons.history),
                                    title: Text(version.createdAt
                                        .toLocal()
                                        .toString()
                                        .split('.')
                                        .first),
                                    subtitle: Text(
                                        '${version.isMigrationBackup ? "升级前永久备份 · " : ""}${version.name} · 修订 ${version.revision ?? "旧版"}'),
                                    onTap: () => Navigator.pop(c, version))
                            ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('取消'))
                  ]));
      if (selected == null || !mounted) return;
      final projectId = _activeProjectId;
      final restoreEpoch = _projectSessionEpoch;
      final bytes = await loadLocalProjectVersion(projectId, selected.id);
      if (bytes == null) throw StateError('版本不存在，当前项目未改动');
      final payload = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final isManifest = payload['format'] == 'bubble-caption-studio-manifest';
      // F20 & L7-06: Decode history candidate with registerEmbedded=false and
      // guard candidate pages with immediate `try/finally` disposal so any
      // pre-flush error, switch, or abort can NEVER leak GPU textures.
      final project = isManifest
          ? await decodeProjectManifest(
              bytes,
              (pageId) => loadLocalProjectImage(projectId, pageId),
              (assetId) => loadLocalProjectAsset(projectId, assetId),
              false,
            )
          : await decodeProject(bytes, registerEmbedded: false);
      var pagesDisposed = false;
      void disposeCandidatePagesOnce() {
        if (!pagesDisposed) {
          pagesDisposed = true;
          _disposePages(project.pages);
        }
      }

      try {
        if (!mounted ||
            projectId != _activeProjectId ||
            _projectSessionEpoch != restoreEpoch ||
            _switchingProjectLocked ||
            _processing) {
          return;
        }
        // R4-H01: Reject any history candidate with missing or unreadable placed
        // image assets BEFORE clearing protection or persisting back to disk!
        if (project.hasIncompleteAssets) {
          final failedCount = project.failedPlacedImageWarnings.length;
          throw FormatException(
            '该历史版本包含 $failedCount 个缺失或损坏的贴图素材，已中止恢复以保护当前工程',
          );
        }
        // H6-03 & H7-02: Drain outgoing dirty edits/autosaves in a bounded loop
        // BEFORE mutating embedded styles, then re-verify session/epoch/dirty
        // cleanly before entering the exclusive restore transaction!
        _autoSaveTimer?.cancel();
        for (var pass = 0; pass < 4; pass++) {
          if (_dragMutated) _finishEdit();
          if (_dirty && !_loadFailed && !_overwriteSaveBlocked) {
            await _persistLocalProject(
              includeManifest: true,
              allowEmpty: _canPersistEmptyProject,
            );
          }
          await _saveQueue.flush();
          if ((!_dirty && !_dragMutated) || _loadFailed || _overwriteSaveBlocked) break;
        }
        if (!mounted ||
            projectId != _activeProjectId ||
            _projectSessionEpoch != restoreEpoch ||
            _switchingProjectLocked ||
            _processing ||
            _applyingVersionRestore ||
            ((_dirty || _dragMutated) && !_loadFailed && !_overwriteSaveBlocked)) {
          return;
        }
        // H11, R4-H01, H-05, H6-03, H7-02 & M6-04: Hold `restoreOwner` lock
        // across BOTH atomic swap AND initial persistence of the restored
        // version so Ctrl+Z / exit / MCP mutations can NEVER interleave before
        // restored version H finishes writing to disk!
        final restoreOwner =
            'restore-version:${DateTime.now().microsecondsSinceEpoch}';
        final restoreDone = Completer<void>();
        _activeVersionRestore = restoreDone.future;
        _applyingVersionRestore = true;
        _autoSaveTimer?.cancel();
        _projectSessionEpoch++;
        _acquireSwitchLock(restoreOwner);
        final beforeEmbedded = _captureEmbeddedStyleState();
        var documentCommitted = false;
        try {
          try {
            // H9-03 (Round 10): Inspect ALL surviving primary & backup artifacts
            // independently BEFORE clearing embedded styles or writing manifest!
            // Missing or confirmed-corrupt candidates are skipped inside the
            // store helper, while genuine read locks / disk I/O errors propagate
            // here and abort history recovery cleanly with zero state mutation.
            final maxPersistedRev =
                await inspectLocalProjectMaxPersistedRevision(projectId);
            var minRevision = math.max(_editRevision, project.revision ?? 0);
            if (maxPersistedRev != null && maxPersistedRev > minRevision) {
              minRevision = maxPersistedRev;
            }
            if (!mounted || projectId != _activeProjectId) {
              return;
            }
            CustomBubbleLibrary.instance.clearEmbeddedStyles();
            CustomTailLibrary.instance.clearEmbedded();
            if (project.customBubbleStyles.isNotEmpty) {
              await CustomBubbleLibrary.instance
                  .registerEmbeddedStyles(project.customBubbleStyles);
            }
            if (project.customTailStyles.isNotEmpty) {
              await CustomTailLibrary.instance
                  .registerEmbedded(project.customTailStyles);
            }
            if (!mounted || projectId != _activeProjectId) {
              return;
            }
            _originalEmbeddedBubbles
              ..clear()
              ..addEntries(
                  project.customBubbleStyles.map((s) => MapEntry(s.id, s)));
            _originalEmbeddedTails
              ..clear()
              ..addEntries(
                  project.customTailStyles.map((t) => MapEntry(t.id, t)));
            _sessionCustomBubbles
              ..clear()
              ..addEntries(
                  project.customBubbleStyles.map((s) => MapEntry(s.id, s)));
            _sessionCustomTails
              ..clear()
              ..addEntries(
                  project.customTailStyles.map((t) => MapEntry(t.id, t)));
            _knownSessionCustomStyleIds
              ..clear()
              ..addAll(_sessionCustomBubbles.keys)
              ..addAll(_sessionCustomTails.keys);
            _loadFailed = false;
            _overwriteSaveBlocked = false;
            _overwriteSaveBlockReason = null;
            _hadPersistedPages = true;
            _editRevision = minRevision;
            final afterEmbedded = _captureEmbeddedStyleState();
            _ensureBubbleIds(project.pages);
            final document = ProjectDocument.capture(
                project.pages, _documentAssets,
                revision: _editRevision,
                script: buildBcsScript(project.pages),
                selectedPage: 0,
                selectedBubble: 0,
                fonts: project.fonts);
            _restoredFontRefs.addAll(project.fontAssetReferences);
            final embeddedChanged =
                !_sameEmbeddedStyleState(beforeEmbedded, afterEmbedded);
            if (embeddedChanged) {
              _embeddedStyleRevision++;
              _structureDirty = true;
            }
            // R3-H05, R4-H01 & M6-04: Pass embedded+protection+loadFailed snapshots
            // into `_restoreDocument` -> `_history.recordCommand` so undo/redo
            // restores protection/loadFailed state cleanly.
            _restoreDocument(
              document,
              record: true,
              beforeEmbeddedState: beforeEmbedded,
              afterEmbeddedState: afterEmbedded,
              forceRecordHistory: embeddedChanged,
            );
            documentCommitted = true;
            disposeCandidatePagesOnce();
          } catch (_) {
            if (!documentCommitted && mounted) {
              try {
                final rollbackBubbles = <String, CustomBubbleStyle>{
                  ...beforeEmbedded.origBubbles,
                  ...beforeEmbedded.sessBubbles,
                };
                final rollbackTails = <String, CustomTailStyle>{
                  ...beforeEmbedded.origTails,
                  ...beforeEmbedded.sessTails,
                };
                CustomBubbleLibrary.instance.clearEmbeddedStyles();
                CustomTailLibrary.instance.clearEmbedded();
                if (rollbackBubbles.isNotEmpty) {
                  await CustomBubbleLibrary.instance
                      .registerEmbeddedStyles(rollbackBubbles.values);
                }
                if (rollbackTails.isNotEmpty) {
                  await CustomTailLibrary.instance
                      .registerEmbedded(rollbackTails.values);
                }
              } catch (_) {}
            }
            rethrow;
          } finally {
            disposeCandidatePagesOnce();
            _applyingVersionRestore = false;
          }
          if (!documentCommitted || !mounted || projectId != _activeProjectId) {
            return;
          }
          // L8-04: Refresh cover thumbnail from the restored first page BEFORE
          // persisting so `manifest` + `catalog.json` store the restored cover.
          await _refreshProjectThumbnail();
          if (!mounted || projectId != _activeProjectId) {
            return;
          }
          await _persistLocalProject(
            includeManifest: true,
            recordHistory: true,
            allowEmpty: true,
          );
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(_quickFeedback('已恢复该保存版本；可撤销'));
          }
        } finally {
          _releaseSwitchLock(restoreOwner);
          if (!restoreDone.isCompleted) {
            restoreDone.complete();
          }
          if (identical(_activeVersionRestore, restoreDone.future)) {
            _activeVersionRestore = null;
          }
        }
      } finally {
        disposeCandidatePagesOnce();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('版本恢复失败：$error')));
      }
    }
  }

  Future<void> _exportProjectCopy() async {
    if (_pages.isEmpty) return;
    _finishEdit();
    final snapshot = _document ?? _captureDocument();
    final pages = snapshot.toPages();
    try {
      final data = encodeProject(pages, snapshot.script,
          fonts: snapshot.fonts, revision: snapshot.revision);
      await saveBinaryFile(
          title: '备份工程（包含原图和字体）',
          fileName: '$_projectName.bcs.json',
          bytes: data,
          kind: 'project');
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('工程备份失败：$error')));
      }
    } finally {
      _disposePages(pages);
    }
  }

  Future<void> _openProject() async {
    if (_processing ||
        _exporting ||
        _switchingProjectLocked ||
        _openingProjectDialog ||
        _activeOpenProject != null ||
        McpBridgeController.instance.isClosingWindow) {
      return;
    }
    _openingProjectDialog = true;
    final startProjectId = _activeProjectId;
    final startEpoch = _projectSessionEpoch;
    _finishEdit();
    _autoSaveTimer?.cancel();
    ProjectData? decodedProject;
    final openOwner = 'open-project:${DateTime.now().microsecondsSinceEpoch}';
    var lockedForOpen = false;
    Completer<void>? openDone;
    try {
      if (_dirty &&
          !_loadFailed &&
          !_overwriteSaveBlocked &&
          (_pages.isNotEmpty || _canPersistEmptyProject)) {
        await _persistLocalProject(
          includeManifest: true,
          allowEmpty: _canPersistEmptyProject,
        );
      }
      await _saveQueue.flush();
      if (!mounted ||
          startProjectId != _activeProjectId ||
          startEpoch != _projectSessionEpoch ||
          _switchingProjectLocked ||
          _processing ||
          McpBridgeController.instance.isClosingWindow) {
        return;
      }
      final file = await openProjectFile();
      if (file == null ||
          !mounted ||
          startProjectId != _activeProjectId ||
          startEpoch != _projectSessionEpoch ||
          _switchingProjectLocked ||
          _processing ||
          McpBridgeController.instance.isClosingWindow) {
        return;
      }
      // H04, R3-H01, R4-H03 & M7-07: Invalidate session epoch, register
      // `_activeOpenProject` so close/switch/delete waits for open+initial
      // persistence, and acquire owner-scoped switch lock BEFORE flushing A.
      openDone = Completer<void>();
      _activeOpenProject = openDone.future;
      _projectSessionEpoch++;
      _acquireSwitchLock(openOwner);
      _setProcessing(true);
      lockedForOpen = true;
      await _flushBeforeMcpProjectSwitch(
        lockAfterFlush: true,
        lockOwner: openOwner,
        ignoreActiveOpen: openDone.future,
      );
      if (!mounted) return;
      // Defer registering embedded styles until the switch commits so we never
      // corrupt the active project on failure or immediately wipe new styles.
      final project = decodedProject =
          await decodeProject(file.bytes, registerEmbedded: false);
      final thumbnail = project.pages.isEmpty
          ? null
          : await encodeThumbnailBase64(project.pages.first.image);
      if (!mounted) {
        _disposePages(project.pages);
        decodedProject = null;
        return;
      }
      final cleanProjectName = file.name
          .replaceFirst(RegExp(r'\.bcs\.json$', caseSensitive: false), '')
          .replaceFirst(RegExp(r'\.[^.]+$'), '');
      final newProject = await createLocalProject(cleanProjectName);
      final openedProjectGen = await readLocalProjectGeneration(newProject.id);
      if (!mounted) {
        _disposePages(project.pages);
        decodedProject = null;
        return;
      }
      final oldProjectId = _activeProjectId;
      final replacedPages = List<ImagePage>.of(_pages);
      McpBridgeController.instance.clearWorkspaceCheckpoints(oldProjectId);
      _history.clear();
      _pendingBefore = null;
      _document = null;
      _lastSavedCheckpoint = null;
      _lastSavedCheckpointEmbedded = null;
      _previousSavedCheckpoint = null;
      _previousSavedCheckpointEmbedded = null;
      _documentAssets.dispose();
      _storedFontAssets.clear();
      _fontStorageReferences.clear();
      _restoredFontRefs.clear();
      _persistedImageKeys.clear();
      _persistedAssetKeys.clear();
      _multiSelected.clear();
      _lastHistorySnapshotAt = null;
      _applyingVersionRestore = true;
      try {
        CustomBubbleLibrary.instance.clearEmbeddedStyles();
        CustomTailLibrary.instance.clearEmbedded();
        if (project.customBubbleStyles.isNotEmpty) {
          await CustomBubbleLibrary.instance
              .registerEmbeddedStyles(project.customBubbleStyles);
        }
        if (project.customTailStyles.isNotEmpty) {
          await CustomTailLibrary.instance
              .registerEmbedded(project.customTailStyles);
        }
      } finally {
        _applyingVersionRestore = false;
      }
      if (!mounted) {
        _disposePages(project.pages);
        decodedProject = null;
        return;
      }
      _projectSessionEpoch++;
      // M9-02 (Round 12): Isolate bubble retirement/reservation sets, deletion
      // generations, and sequence counters per project session once the new
      // project commits takeover, THEN normalize incoming pages' bubble IDs
      // against the fresh session!
      _resetProjectBubbleSessionTracking();
      _ensureBubbleIds(project.pages);
      // H08: Populate BOTH original-embedded and session-embedded maps on Ctrl+O
      // so temporary global overrides never overwrite original embedded assets.
      _originalEmbeddedBubbles
        ..clear()
        ..addEntries(project.customBubbleStyles.map((s) => MapEntry(s.id, s)));
      _originalEmbeddedTails
        ..clear()
        ..addEntries(project.customTailStyles.map((t) => MapEntry(t.id, t)));
      _sessionCustomBubbles
        ..clear()
        ..addEntries(project.customBubbleStyles.map((s) => MapEntry(s.id, s)));
      _sessionCustomTails
        ..clear()
        ..addEntries(project.customTailStyles.map((t) => MapEntry(t.id, t)));
      _knownSessionCustomStyleIds
        ..clear()
        ..addAll(_sessionCustomBubbles.keys)
        ..addAll(_sessionCustomTails.keys);
      _retainSessionCustomStyles(project.pages);
      _clearActiveSourceImage(clearCache: true);
      _canvasTransformController.value = Matrix4.identity();
      setState(() {
        _activeProjectId = newProject.id;
        _boundProjectGenerationId = newProject.id;
        _boundProjectGeneration = openedProjectGen;
        _projectName = newProject.name;
        _fontBytes
          ..clear()
          ..addAll(project.fonts);
        _importedFonts
          ..clear()
          ..addAll(project.fonts.keys);
        _restoredFontRefs.addAll(project.fontAssetReferences);
        _pages
          ..clear()
          ..addAll(project.pages);
        _script.text = buildBcsScript(project.pages);
        _projectThumbnailBase64 = thumbnail;
        _thumbnailDirty = thumbnail != null;
        _selectedPage = 0;
        _selectedBubble = 0;
        _selectedImage = 0;
        _canvasSelection = _CanvasSelection.none;
        _selectionVisible = false;
        _tailEditMode = false;
        // M6-03: A valid opened project (including `allowEmptyPages: true` with
        // 0 pages) has been created in the local catalog and must be allowed to
        // persist and drain cleanly before returning to the Project Hub.
        _hadPersistedPages = true;
        _allowEmptyProjectPersist = true;
        _structureDirty = true;
        _isDemoProject = false;
        _loadFailed = false;
        _overwriteSaveBlocked = project.hasIncompleteAssets;
        _overwriteSaveBlockReason = project.hasIncompleteAssets
            ? '导入的工程文件包含无法读取的贴图素材，已暂停覆盖保存'
            : null;
        _embeddedStyleRevision = 0;
        _persistedEmbeddedStyleRevision = 0;
        _processing = false;
        _markDirty();
        _history.clear();
      });
      unawaited(_loadSelectedPageSource());
      _disposePagesSafely(replacedPages);
      decodedProject = null;
      if (!project.hasIncompleteAssets) {
        await _persistLocalProject(
          forceFull: true,
          includeManifest: true,
          recordHistory: true,
          allowEmpty: true,
        );
      }
      if (lockedForOpen) {
        lockedForOpen = false;
        _releaseSwitchLock(openOwner);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(_quickFeedback('已打开工程：${file.name}'));
    } catch (error) {
      if (decodedProject != null) _disposePages(decodedProject.pages);
      if (lockedForOpen) {
        lockedForOpen = false;
        _releaseSwitchLock(openOwner);
      }
      _setProcessing(false);
      if (!mounted) return;
      showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: LText('无法打开工程'),
          content: LText('$error\n\n请确认文件由本软件生成，且内容未被破坏。'),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: LText('知道了'),
            ),
          ],
        ),
      );
    } finally {
      if (lockedForOpen) {
        lockedForOpen = false;
        _releaseSwitchLock(openOwner);
      }
      if (openDone != null && !openDone.isCompleted) {
        openDone.complete();
      }
      if (openDone != null && identical(_activeOpenProject, openDone.future)) {
        _activeOpenProject = null;
      }
      _openingProjectDialog = false;
    }
  }

  Future<void> _showScriptEditor() async {
    if (_isReadOnlyProtected) {
      _notifyReadOnlyProtectionBlocked();
      return;
    }
    _finishEdit();
    final baselineScript = buildBcsScript(_pages);
    final baselinePageIds = [for (final p in _pages) p.pageId];
    var applyText = true, applyStyle = true, applyGeometry = true;
    final draft = TextEditingController(text: baselineScript);
    var draftAlive = true;
    final deferredWarnings = <String>[];
    try {
      final applied = await _showTextDialog<bool>(
        draft,
        context: context,
        builder: (dialogContext) => StatefulBuilder(
            builder: (dialogContext, setDraftState) => AlertDialog(
                  title: LText('当前字幕 / 导入草稿'),
                  content: workspaceDialogContent(
                    dialogContext,
                    maxWidth: 620,
                    maxHeight: 460,
                    child: Column(children: [
                      Wrap(children: [
                        FilterChip(
                            label: const Text('文字'),
                            selected: applyText,
                            onSelected: (v) =>
                                setDraftState(() => applyText = v)),
                        FilterChip(
                            label: const Text('样式'),
                            selected: applyStyle,
                            onSelected: (v) =>
                                setDraftState(() => applyStyle = v)),
                        FilterChip(
                            label: const Text('坐标'),
                            selected: applyGeometry,
                            onSelected: (v) =>
                                setDraftState(() => applyGeometry = v)),
                      ]),
                      const Text('只合并草稿中实际变更的字段；未修改字段保留当前编辑。',
                          style: TextStyle(fontSize: 11)),
                      Expanded(
                          child: TextField(
                        controller: draft,
                        expands: true,
                        maxLines: null,
                        minLines: null,
                        contextMenuBuilder: buildAppTextContextMenu,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontFamilyFallback: appUiFontFamilyFallback,
                          height: 1.5,
                        ),
                      )),
                    ]),
                  ),
                  actions: [
                    TextButton.icon(
                      onPressed: () => _importScriptFile(
                        draft,
                        isAlive: () => mounted && draftAlive,
                      ),
                      icon: const Icon(Icons.upload_file_outlined),
                      label: LText('导入 TXT'),
                    ),
                    TextButton.icon(
                      onPressed: _exportCurrentBcsScript,
                      icon: const Icon(Icons.download_outlined),
                      label: LText('导出完整 BCS 字幕'),
                    ),
                    TextButton.icon(
                      onPressed: _showFormatGuide,
                      icon: const Icon(Icons.rule_outlined),
                      label: LText('格式规范'),
                    ),
                    TextButton.icon(
                      onPressed: _showAiScriptGuide,
                      icon: const Icon(Icons.auto_awesome_outlined),
                      label: LText('AI 生成指南'),
                    ),
                    TextButton.icon(
                      onPressed: () => _showScriptMatchPreview(draft.text),
                      icon: const Icon(Icons.fact_check_outlined),
                      label: LText('检查匹配'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext, false),
                      child: LText('取消'),
                    ),
                    FilledButton(
                      onPressed: () {
                        final candidateText = draft.text;
                        if (candidateText == baselineScript) {
                          Navigator.pop(dialogContext, false);
                          return;
                        }
                        final currentPageIds = [for (final p in _pages) p.pageId];
                        final pagesUnchanged =
                            currentPageIds.length == baselinePageIds.length &&
                                List.generate(
                                  baselinePageIds.length,
                                  (i) => currentPageIds[i] == baselinePageIds[i],
                                ).every((v) => v);
                        if (!pagesUnchanged) {
                          showDialog<void>(
                            context: dialogContext,
                            builder: (c) => AlertDialog(
                              title: LText('页面顺序或数量已变化'),
                              content: LText(
                                '草稿打开期间，工程图片页已被增删、替换或重排。为防止字幕错配到错误原图，请先复制您的修改内容，关闭并重新打开字幕编辑器后再应用。',
                              ),
                              actions: [
                                FilledButton(
                                  onPressed: () => Navigator.pop(c),
                                  child: LText('返回草稿'),
                                ),
                              ],
                            ),
                          );
                          return;
                        }
                        if (_isReadOnlyProtected) {
                          _notifyReadOnlyProtectionBlocked();
                          return;
                        }
                        final previousLiveScript = _script.text;
                        deferredWarnings.clear();
                        _remember(label: '应用字幕脚本');
                        _script.text = candidateText;
                        _commandGroup = 'script-apply';
                        final ok = _autoArrange(
                          options: ScriptImportOptions(
                            text: applyText,
                            style: applyStyle,
                            geometry: applyGeometry,
                          ),
                          baselineSource: baselineScript,
                          outWarnings: deferredWarnings,
                        );
                        if (!ok) {
                          _script.text = previousLiveScript;
                          _finishEdit();
                          return;
                        }
                        Navigator.pop(dialogContext, true);
                      },
                      child: LText('应用字幕变更'),
                    ),
                  ],
                )),
      );
      draftAlive = false;
      if (applied != true || !mounted) return;
      if (deferredWarnings.isNotEmpty && mounted) {
        unawaited(
          showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: LText('字幕格式检查'),
              content: LText(deferredWarnings.join('\n\n')),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: LText('知道了'),
                ),
              ],
            ),
          ),
        );
      }
      try {
        _setProcessing(true);
        await _resolveDocumentFonts();
        final customIds = <String>{
          for (final p in _pages)
            for (final b in p.placements)
              if (b.customBubbleStyleId?.isNotEmpty == true)
                b.customBubbleStyleId!,
        };
        if (customIds.isNotEmpty) {
          await CustomBubbleLibrary.instance.ensureDecodedIds(customIds);
        }
        final customTailIds = <String>{
          for (final p in _pages)
            for (final b in p.placements) ...[
              if (b.customTailStyleId?.isNotEmpty == true)
                b.customTailStyleId!,
              if (b.shape == BubbleShape.custom &&
                  b.customBubbleStyleId?.isNotEmpty == true)
                if (CustomBubbleLibrary.instance
                        .styleFor(b.customBubbleStyleId)
                        ?.defaultCustomTailStyleId
                    case final tid?)
                  if (tid.isNotEmpty) tid,
            ],
        };
        if (customTailIds.isNotEmpty) {
          await CustomTailLibrary.instance.ensureDecodedIds(customTailIds);
        }
        if (mounted) {
          setState(() {
            _processing = false;
            _markDirty();
          });
        }
        _finishEdit();
        await _persistLocalProject(includeManifest: true);
        if (mounted) {
          final bubbleCount = _pages.fold<int>(
            0,
            (total, page) => total + page.placements.length,
          );
          ScaffoldMessenger.of(context).showSnackBar(
            _quickFeedback(
              '字幕已应用并保存：${_pages.length} 张图片，共 $bubbleCount 个气泡。',
            ),
          );
        }
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: LText('字幕已应用，但本地保存失败：$error')),
          );
        }
      } finally {
        _setProcessing(false);
      }
    } finally {
      // Controller ownership ends when the route transition completes.
    }
  }

  Future<void> _showScriptMatchPreview(String source) async {
    final parsed = parseCaptionScript(source);
    final blocking = validateScriptForPages(parsed, _pages);
    final lines = <String>[];
    if (blocking.isEmpty) {
      for (var index = 0;
          index < _pages.length && index < parsed.sections.length;
          index++) {
        lines.add(
          '图片 ${index + 1} → ${_pages[index].name}：'
          '${parsed.sections[index].captions.length} 个气泡',
        );
      }
      if (lines.length > 12) {
        final hidden = lines.length - 12;
        lines
          ..removeRange(12, lines.length)
          ..add('另有 $hidden 张图片，匹配规则相同。');
      }
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: LText(blocking.isEmpty ? '字幕匹配检查通过' : '字幕匹配检查未通过'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: LText(
              blocking.isEmpty
                  ? [
                      '脚本按 [图片 1]、[图片 2] 的出现顺序对应项目图片，不按文件名匹配。',
                      '',
                      ...lines,
                      if (parsed.warnings.isNotEmpty) '',
                      ...parsed.warnings.take(5),
                    ].join('\n')
                  : blocking.take(10).join('\n\n'),
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: LText('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _importScriptFile(
    TextEditingController target, {
    bool Function()? isAlive,
  }) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['txt'],
        withData: true,
      );
      if (isAlive != null && !isAlive()) return;
      final file = result?.files.singleOrNull;
      if (file?.bytes == null) return;
      var text = utf8.decode(file!.bytes!, allowMalformed: false);
      if (text.startsWith('\ufeff')) text = text.substring(1);
      if (isAlive != null && !isAlive()) return;
      target.text = text;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: LText('字幕文件读取失败：$error')));
      }
    }
  }

  Future<void> _exportCurrentBcsScript() async {
    if (_pages.isEmpty) return;
    try {
      final version = await showDialog<int>(
          context: context,
          builder: (c) =>
              SimpleDialog(title: const Text('导出字幕脚本格式'), children: [
                SimpleDialogOption(
                    onPressed: () => Navigator.pop(c, 3),
                    child: const Text('BCS v3（推荐，完整文字与文字样式）')),
                SimpleDialogOption(
                    onPressed: () => Navigator.pop(c, 2),
                    child: const Text('兼容 BCS v2（旧软件）'))
              ]));
      if (version == null || !mounted) return;
      if (version == 2) {
        final warnings = bcsV2CompatibilityWarnings(_pages);
        if (warnings.isNotEmpty) {
          final proceed = await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                      title: const Text('v2 兼容导出会丢失属性'),
                      content: SingleChildScrollView(
                          child: Text(warnings.join('\n'))),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(c, false),
                            child: const Text('取消')),
                        FilledButton(
                            onPressed: () => Navigator.pop(c, true),
                            child: const Text('确认导出'))
                      ]));
          if (proceed != true) return;
        }
      }
      final text = buildBcsScript(_pages, version: version);
      final path = await saveBinaryFile(
        title: tr('导出完整 BCS 字幕脚本'),
        fileName: bcsScriptFileName(_projectName),
        bytes: Uint8List.fromList(utf8.encode(text)),
        kind: 'text',
      );
      if (mounted && path != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(_quickFeedback('BCS 字幕脚本已保存：$path'));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: LText('导出失败：$error')));
      }
    }
  }

  String _formatGuideText() {
    const sample = '@格式=BCS顺序字幕脚本\n@版本=3\n@坐标单位=px\n\n'
        '[图片 1]\n@原文件名=example.png\n@原图尺寸=1080x1920\n\n'
        '@气泡ID=p1-b1\n@矩形=80,100,520,260\n@尾巴=右下\n@气泡=对话气泡\n@字体=Noto Sans SC\n@字号=200\n@颜色=#141518\n@行距=1.25\n@描边=2\n@白底透明度=100\n@字号模式=自动适配\n@文字描边=0\n@文字描边颜色=#000000\n@字距=0\n@对齐=居中\n@正文行数=1\nCaption text\n\n';
    return switch (AppLocaleController.instance.languageCode) {
      'en' => '$sample'
          'BCS v3: @正文行数 counts literal body lines; @字号模式=固定 does not shrink text. v1/v2 remain readable.\nNotes:\n'
          '• [图片 1], [图片 2] follow the confirmed image order; file names are hints only.\n'
          '• Every section requires the exact @原图尺寸=widthxheight.\n'
          '• @矩形=x,y,width,height uses source-image pixels from top-left 0,0.\n'
          '• Keep @气泡ID stable and unique to preserve manual edits.\n'
          '• @尾巴 only accepts 左上, 右上, 左下, 右下; the tail is fixed and cannot be dragged.\n'
          '• @气泡 accepts 11 orthogonal manga styles: 对话气泡, 心理气泡, 柔雾气泡, 耳语气泡, 颤抖气泡, 惊喊气泡, 闪光气泡, 暗黑气泡, 电波气泡, 旁白框, 纯文字 (emotion aliases like 害怕/黑化/电话/回忆 are also mapped automatically).\n'
          '• @颜色 changes text only. @白底透明度 is 0–100 and changes only the fill.\n'
          '• Narration boxes (@气泡=旁白框) should default to hugging one of the four image corners; keep each character on a consistent @字体.\n'
          '• Leave one blank line between bubble blocks. Protocol fields remain Chinese.',
      'ja' => '$sample'
          '説明：\n'
          '• [图片 1]、[图片 2] は確認済み画像順に対応し、ファイル名はヒントだけです。\n'
          '• 各画像段に正確な @原图尺寸=幅x高さ が必要です。\n'
          '• @矩形=x,y,幅,高さ は元画像ピクセルで、左上が 0,0 です。\n'
          '• @气泡ID は一意かつ安定させ、手動編集を保持します。\n'
          '• @尾巴 は 左上、右上、左下、右下 のみで、しっぽは固定されドラッグできません。\n'
          '• @气泡 は11種の感情別スタイルを使用できます：对话气泡、心理气泡、柔雾气泡、耳语气泡、颤抖气泡、惊喊气泡、闪光气泡、暗黑气泡、电波气泡、旁白框、纯文字。\n'
          '• @颜色 は文字だけ、@白底透明度 は 0～100 で背景だけを変更します。\n'
          '• ナレーション枠（@气泡=旁白框）は既定で画像の四隅に寄せて配置し、同一キャラクターの @字体 は一貫させます。\n'
          '• ブロック間に空行を一つ入れ、プロトコル欄は中国語のままにします。',
      'ko' => '$sample'
          '설명:\n'
          '• [图片 1], [图片 2]는 확인한 이미지 순서에 대응하며 파일명은 힌트일 뿐입니다.\n'
          '• 모든 구간에 정확한 @原图尺寸=너비x높이가 필요합니다.\n'
          '• @矩形=x,y,너비,높이는 원본 픽셀이며 왼쪽 위가 0,0입니다.\n'
          '• @气泡ID는 고유하고 안정적으로 유지해 수동 편집을 보존합니다.\n'
          '• @尾巴는 左上, 右上, 左下, 右下만 허용되며 꼬리는 고정되어 드래그할 수 없습니다.\n'
          '• @气泡는 11가지 감정 채널을 지원합니다: 对话气泡, 心理气泡, 柔雾气泡, 耳语气泡, 颤抖气泡, 惊喊气泡, 闪光气泡, 暗黑气泡, 电波气泡, 旁白框, 纯文字.\n'
          '• @颜色은 글자만, @白底透明度는 0–100으로 배경만 변경합니다.\n'
          '• 내레이션 상자(@气泡=旁白框)는 기본적으로 이미지 네 모서리에 밀착 배치하고, 동일 인물의 @字体는 일관되게 유지합니다.\n'
          '• 말풍선 블록 사이에 빈 줄 하나를 두고 프로토콜 필드는 중국어로 유지합니다.',
      'zh_TW' => '$sample'
          '說明：\n'
          '• [图片 1]、[图片 2] 嚴格對應確認後的圖片順序；檔名只作提示。\n'
          '• 每段必須填寫精確的 @原图尺寸=寬x高。\n'
          '• @矩形=x,y,寬,高 使用原圖像素；左上角為 0,0。\n'
          '• @气泡ID 必須唯一且穩定，用於保留手動編輯。\n'
          '• @尾巴 只能使用 左上、右上、左下、右下；尾部固定且不可拖曳。\n'
          '• @气泡 可使用 11 種互斥漫畫情緒頻道：对话气泡、心理气泡、柔雾气泡、耳语气泡、颤抖气泡、惊喊气泡、闪光气泡、暗黑气泡、电波气泡、旁白框、纯文字（也自動相容情緒別名如 害怕/黑化/电话/回忆）。\n'
          '• @颜色 只改變文字；@白底透明度 為 0–100，只影響底色。\n'
          '• 旁白框（@气泡=旁白框）預設緊靠畫面四個角落（左上／右上／左下／右下貼邊安全區）；同一角色的台詞字體保持一致。\n'
          '• 氣泡區塊之間留一個空行；協定欄位保持簡體中文。',
      _ => '$sample'
          'BCS v3：@正文行数 是正文的准确行数（包括空行）；正文按原样读取。@字号模式=固定 不缩字；@文字描边、@文字描边颜色、@字距、@对齐 控制文字而非气泡边框。继续读取 v1/v2；兼容导出会提示属性损失。\n说明：\n'
          '• [图片 1]、[图片 2] 严格对应确认后的图片顺序；文件名只作提示。\n'
          '• 每张必须填写准确的 @原图尺寸=宽x高。\n'
          '• @矩形=x,y,宽,高 使用原图像素；左上角为 0,0。\n'
          '• @气泡ID 必须唯一且稳定，用于保留手工编辑。\n'
          '• @尾巴 只能使用左上、右上、左下、右下；尾部固定不可拖动。\n'
          '• @气泡 可使用 11 种互斥漫画情绪频道：对话气泡、心理气泡、柔雾气泡、耳语气泡、颤抖气泡、惊喊气泡、闪光气泡、暗黑气泡、电波气泡、旁白框、纯文字（同时自动兼容 害怕/黑化/电话/回忆/顿悟 等情绪词别名）。\n'
          '• @颜色 只改变文字；@白底透明度 为 0–100，只影响底色。\n'
          '• 旁白框（@气泡=旁白框）默认紧靠画面四个角落（左上/右上/左下/右下贴边安全区）；同一角色的台词字体保持一致。\n'
          '• 每个气泡块之间留一个空行。',
    };
  }

  void _showFormatGuide() => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: LText('精准字幕格式规范'),
          content: workspaceDialogContent(
            context,
            maxWidth: 700,
            maxHeight: 540,
            child: SingleChildScrollView(
              child: SelectableText(
                _formatGuideText(),
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontFamilyFallback: appUiFontFamilyFallback,
                  fontSize: 14,
                  height: 1.55,
                ),
                contextMenuBuilder: buildAppTextContextMenu,
              ),
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: LText('知道了'),
            ),
          ],
        ),
      );

  String _currentProjectContext({bool includePolicySection = true}) {
    final language = AppLocaleController.instance.languageCode;
    final images = _pages.indexed
        .map(
          (entry) => trArgs(
            '图片 {index}：{name}，原图尺寸={width}x{height}',
            {
              'index': entry.$1 + 1,
              'name': entry.$2.name,
              'width': entry.$2.originalWidth,
              'height': entry.$2.originalHeight,
            },
            languageCode: language,
          ),
        )
        .join('\n');
    final policySection = includePolicySection
        ? _settings.aiBubblePolicy.buildPromptSection(
            CustomBubbleLibrary.instance.styles,
            languageCode: language,
          )
        : '';
    final policyBlock = policySection.isEmpty ? '' : '$policySection\n\n';
    return '# ${tr('当前项目的精确输入', languageCode: language)}\n\n'
        '${tr('下面的数据由软件直接生成。图片顺序和尺寸是强制约束，不允许 AI 修改或重新排序。', languageCode: language)}\n\n'
        '$policyBlock'
        '## ${tr('图片顺序与原图尺寸', languageCode: language)}\n\n$images\n\n'
        '## ${tr('当前项目完整模板', languageCode: language)}\n\n'
        '```text\n${buildBcsScript(_pages)}\n```\n\n'
        '${tr('请把实际图片、需要加入的对白或旁白，与以上规范和模板一起提供给 AI。AI 必须只返回最终的 BCS 纯文本脚本。', languageCode: language)}';
  }

  Future<void> _showAiScriptGuide() async {
    final language = AppLocaleController.instance.languageCode;
    final guideAsset = switch (language) {
      'zh_TW' => 'guides/ai_guide_zh_TW.md',
      'en' => 'guides/ai_guide_en.md',
      'ja' => 'guides/ai_guide_ja.md',
      'ko' => 'guides/ai_guide_ko.md',
      _ => 'AI字幕脚本生成指南.md',
    };
    await CustomBubbleLibrary.instance.ensureLoaded();
    await CustomTailLibrary.instance.ensureLoaded();
    final exactGuide = await rootBundle.loadString(guideAsset);
    if (!mounted) return;
    showDialog<void>(
      context: context,
      builder: (context) => AnimatedBuilder(
        animation: Listenable.merge([
          CustomBubbleLibrary.instance.revision,
          CustomTailLibrary.instance.revision,
          McpBridgeController.instance.policyRevision,
        ]),
        builder: (context, _) => StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            final installedCustom = CustomBubbleLibrary.instance.styles;
            final syncedGuide = _settings.aiBubblePolicy.applyToAiScriptGuide(
              exactGuide,
              installedCustom,
              languageCode: language,
            );
            final prompt =
                '$syncedGuide\n\n---\n\n${_currentProjectContext(includePolicySection: false)}';
            final allowedLabels = _settings.aiBubblePolicy
                .syncedBubbleLabels(installedCustom);
            final rawAllowedCount = _settings.aiBubblePolicy
                    .resolvedAllowedBuiltins()
                    .length +
                _settings.aiBubblePolicy
                    .resolvedAllowedCustomStyles(installedCustom)
                    .length;
            final effectiveCount = allowedLabels.length;
            return AlertDialog(
              title: Row(
                children: [
                  Expanded(child: LText('完整 AI 字幕脚本生成指南')),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final updated = await showAiBubblePolicyDialog(
                          dialogContext, _settings);
                      if (updated != null && mounted) {
                        setState(() => _settings = updated);
                      }
                      if (dialogContext.mounted) {
                        setDialogState(() {});
                      }
                    },
                    icon: const Icon(Icons.checklist_rtl, size: 16),
                    label: Text(
                      trArgs('AI 可选气泡 ({count})', {'count': effectiveCount}),
                    ),
                  ),
                ],
              ),
              content: workspaceDialogContent(
                dialogContext,
                maxWidth: 760,
                maxHeight: 540,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: AppColors.blush,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                              color: AppColors.pink.withValues(alpha: 0.25)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.sync,
                                    size: 15, color: AppColors.pink),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    rawAllowedCount == 0
                                        ? tr('当前未勾选气泡，已回落并同步默认「对话气泡」到下方提示词')
                                        : trArgs(
                                            '已自动同步 {count} 种可选气泡到下方提示词（含自定义气泡与说明）',
                                            {'count': effectiveCount},
                                          ),
                                    style: normalizeAppFontStyle(const TextStyle(
                                      color: AppColors.pink,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                    )),
                                  ),
                                ),
                                if (_settings.aiBubblePolicy.enforceStrict)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: AppColors.pink,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: LText(
                                      '严格拦截',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final label in allowedLabels)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: label.endsWith('（自定义）')
                                          ? AppColors.pink
                                              .withValues(alpha: 0.14)
                                          : AppColors.panel,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: label.endsWith('（自定义）')
                                            ? AppColors.pink
                                                .withValues(alpha: 0.45)
                                            : AppColors.line,
                                      ),
                                    ),
                                    child: Text(
                                      label,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: AppColors.ink,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      LText(
                        '以下提示词已按你勾选的气泡清单实时同步，并在末尾附加当前项目的真实顺序、原图尺寸及完整模板，可直接复制给 AI。',
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12.5,
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 12),
                      SelectableText(
                        prompt,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontFamilyFallback: appUiFontFamilyFallback,
                          height: 1.5,
                        ),
                        contextMenuBuilder: buildAppTextContextMenu,
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: LText('关闭'),
                ),
                FilledButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: prompt));
                    if (dialogContext.mounted) {
                      ScaffoldMessenger.of(dialogContext).showSnackBar(
                        _quickFeedback('已复制含同步气泡清单的完整规范与当前模板'),
                      );
                    }
                  },
                  icon: const Icon(Icons.copy_all_outlined),
                  label: LText('复制精确规范 + 当前模板'),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _showHelp() => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Row(
            children: [
              const Icon(Icons.menu_book_outlined, color: AppColors.pink),
              const SizedBox(width: 10),
              LText('使用指南'),
            ],
          ),
          content: SizedBox(
            width: 560,
            child: LText(
              '1. 软件启动后先进入项目页。可以创建、删除或切换项目；名称留空时会按创建时间自动命名。\n\n2. 点击“添加图片”后，图片默认按文件名自然排序，例如 1、2、10。可以在顺序确认窗口继续拖动调整。\n\n3. 点击顶部“字幕”。每个 [图片 N] 段必须包含 @原图尺寸；气泡使用原图像素 @矩形=x,y,宽,高。字幕只按确认顺序对应，不按文件名匹配。\n\n4. 字幕编辑器采用草稿模式；点击取消不会改变工程。稳定的 @气泡ID 可在再次应用时保留手工位置和样式。\n\n5. 单击气泡会立即显示选框；单击画布空白处会关闭选框，直到再次单击气泡。右侧可修改文字、形状、字体、颜色、字号、行距、描边和尾巴方向。\n\n6. 编辑停止约一秒后会自动保存；保存后可使用“回退到最近保存”恢复上一个保存版本，也可用撤销恢复当前修改。导出位于右上角，不属于编辑流程。\n\n图片和字幕始终只在当前设备处理，不会上传。',
              style: const TextStyle(fontSize: 15, height: 1.6),
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                Navigator.pop(context);
                _showFormatGuide();
              },
              icon: const Icon(Icons.rule_outlined),
              label: LText('精准格式'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: LText('知道了'),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final layoutMode = workspaceLayoutModeFor(MediaQuery.sizeOf(context));
    final desktop = layoutMode == WorkspaceLayoutMode.desktop;
    final portrait = layoutMode == WorkspaceLayoutMode.mobilePortrait;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_returnToProjects());
        }
      },
      child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          if (!_processing && !_exporting && !_switchingProjectLocked) {
            _saveProject();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): () {
          if (!_processing && !_exporting && !_switchingProjectLocked) {
            _openProject();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () {
          if (!_processing &&
              !_exporting &&
              !_switchingProjectLocked &&
              !_isTextInputFocused()) {
            _undo();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): () {
          if (!_processing &&
              !_exporting &&
              !_switchingProjectLocked &&
              !_isTextInputFocused()) {
            _redo();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyD, control: true): () {
          if (!_processing &&
              !_exporting &&
              !_switchingProjectLocked &&
              !_isTextInputFocused()) {
            _duplicateSelection();
          }
        },
        const SingleActivator(LogicalKeyboardKey.delete): () {
          if (!_processing &&
              !_exporting &&
              !_switchingProjectLocked &&
              !_isTextInputFocused()) {
            _deleteSelection();
          }
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_tailEditMode && !_isTextInputFocused()) {
            _setTailEditMode(false);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): () {
          if (!_processing &&
              !_exporting &&
              !_switchingProjectLocked &&
              !_isTextInputFocused()) {
            _undo();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyZ,
            control: true, shift: true): () {
          if (!_processing &&
              !_exporting &&
              !_switchingProjectLocked &&
              !_isTextInputFocused()) {
            _redo();
          }
        },
      },
      child: Focus(
        focusNode: _commandFocus,
        autofocus: true,
        child: AbsorbPointer(
          absorbing: _switchingProjectLocked,
          child: Scaffold(
          bottomNavigationBar:
              portrait && !_processing ? _mobileNavigationBar() : null,
          body: SafeArea(
            child: _processing
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    children: [
                      desktop ? _header(true) : _mobileHeader(portrait),
                      const Divider(height: 1),
                      if (_overwriteSaveBlocked ||
                          (_loadFailed && !_loadFailedDialogOpen))
                        _readOnlyProtectionBanner(),
                      Expanded(
                        child: switch (layoutMode) {
                          WorkspaceLayoutMode.desktop => _desktopBody(),
                          WorkspaceLayoutMode.mobilePortrait =>
                            _mobilePortraitBody(),
                          WorkspaceLayoutMode.mobileLandscape =>
                            _mobileLandscapeBody(),
                        },
                      ),
                    ],
                  ),
          ),
        ),
      ),
      ),
    ),
    );
  }

  Widget _mobileHeader(bool portrait) => Container(
        height: portrait ? 60 : 56,
        color: AppColors.panel,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: [
            IconButton(
              onPressed: _returnToProjects,
              tooltip: tr('切换项目'),
              icon: const Icon(Icons.arrow_back),
            ),
            ClipOval(
              child: Image.asset(
                'assets/mascot.png',
                width: 36,
                height: 36,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _projectName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  ValueListenableBuilder<int>(
                    valueListenable: _saveStatusRevision,
                    builder: (context, _, __) => Row(
                      children: [
                        Icon(
                          _saveStatusIcon,
                          size: 10,
                          color: _saveStatusColor,
                        ),
                        const SizedBox(width: 4),
                        LText(
                          _saveStatusText,
                          style: const TextStyle(
                            fontSize: 10,
                            color: AppColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ValueListenableBuilder<int>(
              valueListenable: _saveStatusRevision,
              builder: (context, _, __) => IconButton(
                onPressed: (_saving || _autoSaving) ? null : _saveProject,
                tooltip: _saveError == null
                    ? tr('保存工程')
                    : '保存失败：$_saveError · 点击重试',
                icon: (_saving || _autoSaving)
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
              ),
            ),
            IconButton(
              onPressed: _exporting ? null : _exportAll,
              tooltip: tr('批量导出'),
              icon: _exporting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.file_download_outlined),
            ),
            PopupMenuButton<String>(
              position: PopupMenuPosition.under,
              offset: const Offset(0, 4),
              tooltip: tr('更多操作'),
              onSelected: (value) {
                switch (value) {
                  case 'adjustLayout':
                    _runLayoutStep();
                  case 'exportBcs':
                    _exportCurrentBcsScript();
                  case 'bubbleEditor':
                    unawaited(showCustomBubbleManagerDialog(context));
                  case 'aiBubblePolicy':
                    unawaited(_openAiBubblePolicy());
                  case 'backup':
                    _exportProjectCopy();
                  case 'versions':
                    _showSavedVersions();
                  case 'open':
                    _openProject();
                  case 'help':
                    _showHelp();
                  case 'aiLog':
                    showAgentActivityDialog(
                      context,
                      onUndo: _undoStack.isEmpty ? null : _undo,
                      onOpenSettings: _showSettings,
                    );
                  case 'settings':
                    _showSettings();
                }
              },
              itemBuilder: (context) => [
                if (!portrait)
                  PopupMenuItem(
                    value: 'adjustLayout',
                    enabled: _pages.isNotEmpty,
                    child: ListTile(
                      leading: const Icon(Icons.auto_fix_high_outlined),
                      title: LText('调整排版'),
                    ),
                  ),
                PopupMenuItem(
                  value: 'bubbleEditor',
                  child: ListTile(
                    leading: const Icon(Icons.draw_outlined),
                    title: LText('气泡框编辑器 / 自定义气泡库'),
                  ),
                ),
                PopupMenuItem(
                  value: 'aiBubblePolicy',
                  child: ListTile(
                    leading: const Icon(Icons.checklist_rtl),
                    title: LText('AI 允许生成的气泡范围'),
                  ),
                ),
                PopupMenuItem(
                  value: 'aiLog',
                  child: ListTile(
                    leading: const Icon(Icons.smart_toy_outlined),
                    title: LText('AI / MCP 操作记录'),
                  ),
                ),
                PopupMenuItem(
                  value: 'exportBcs',
                  enabled: _pages.isNotEmpty,
                  child: LText('导出完整 BCS 字幕'),
                ),
                PopupMenuItem(value: 'versions', child: LText('保存版本历史')),
                PopupMenuItem(value: 'backup', child: LText('备份工程')),
                PopupMenuItem(value: 'open', child: LText('打开工程')),
                PopupMenuItem(value: 'help', child: LText('使用指南')),
                PopupMenuItem(value: 'settings', child: LText('设置')),
              ],
            ),
          ],
        ),
      );

  Widget _header(bool wide) => Container(
        constraints: const BoxConstraints(minHeight: 72),
        color: AppColors.panel,
        padding: EdgeInsets.symmetric(
          horizontal: wide ? 18 : 12,
          vertical: 6,
        ),
        child: Row(
          children: [
            ClipOval(
              child: Image.asset(
                'assets/mascot.png',
                width: wide ? 56 : 46,
                height: wide ? 56 : 46,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(width: 12),
            if (wide)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 215),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LText(
                      '浪白漫画字幕工坊',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    ValueListenableBuilder<int>(
                      valueListenable: _saveStatusRevision,
                      builder: (context, _, __) => Text(
                        '${_dirty ? '● ' : ''}$_projectName',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.pink,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              Expanded(
                child: LText(
                  '浪白漫画字幕工坊',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w900),
                ),
              ),
            if (wide) ...[
              const SizedBox(width: 16),
              Expanded(
                  child: Wrap(
                spacing: 4,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: _pickImages,
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                      label: LText('导入图片')),
                  TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: _showScriptEditor,
                      icon: const Icon(Icons.subtitles_outlined),
                      label: LText('字幕脚本')),
                  TextButton.icon(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: _runLayoutStep,
                      icon: const Icon(Icons.auto_fix_high_outlined),
                      label: LText('调整排版')),
                  IconButton(
                      onPressed: () =>
                          setState(() => _showChapterText = !_showChapterText),
                      tooltip: '章节文本 / 多选对象',
                      icon: const Icon(Icons.view_list_outlined)),
                ],
              )),
            ],
            const SizedBox(width: 12),
            if (wide)
              ValueListenableBuilder<int>(
                valueListenable: _saveStatusRevision,
                builder: (context, _, __) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _saveStatusIcon,
                      color: _saveStatusColor,
                      size: 16,
                    ),
                    const SizedBox(width: 5),
                    LText(
                      _saveStatusText,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AppColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
            IconButton(
              onPressed: _returnToProjects,
              tooltip: tr('切换项目'),
              icon: const Icon(Icons.grid_view_outlined),
            ),
            if (wide)
              IconButton(
                onPressed: _openProject,
                tooltip: tr('打开工程'),
                icon: const Icon(Icons.folder_open_outlined),
              ),
            ValueListenableBuilder<int>(
              valueListenable: _saveStatusRevision,
              builder: (context, _, __) => IconButton(
                onPressed: (_saving || _autoSaving) ? null : _saveProject,
                tooltip: _saveError == null
                    ? tr('保存工程')
                    : '保存失败：$_saveError · 点击重试',
                icon: (_saving || _autoSaving)
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
              ),
            ),
            if (wide) ...[
              AgentActivityButton(
                onPressed: () => showAgentActivityDialog(
                  context,
                  onUndo: _undoStack.isEmpty ? null : _undo,
                  onOpenSettings: _showSettings,
                ),
              ),
              IconButton(
                onPressed: _showHelp,
                tooltip: tr('使用指南'),
                icon: const Icon(Icons.help_outline),
              ),
              IconButton(
                onPressed: _showSettings,
                tooltip: tr('设置'),
                icon: const Icon(Icons.settings_outlined),
              ),
            ],
            if (wide)
              FilledButton.icon(
                onPressed: _exporting ? null : _exportAll,
                icon: _exporting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.file_download_outlined, size: 18),
                label: LText('批量导出'),
              )
            else
              IconButton(
                onPressed: _exporting ? null : _exportAll,
                tooltip: tr('批量导出'),
                icon: const Icon(Icons.file_download_outlined),
              ),
            PopupMenuButton<String>(
              position: PopupMenuPosition.under,
              offset: const Offset(0, 4),
              tooltip: tr('更多操作'),
              onSelected: (value) {
                switch (value) {
                  case 'adjustLayout':
                    _runLayoutStep();
                  case 'exportBcs':
                    _exportCurrentBcsScript();
                  case 'bubbleEditor':
                    unawaited(showCustomBubbleManagerDialog(context));
                  case 'aiBubblePolicy':
                    unawaited(_openAiBubblePolicy());
                  case 'backup':
                    _exportProjectCopy();
                  case 'versions':
                    _showSavedVersions();
                  case 'open':
                    _openProject();
                  case 'help':
                    _showHelp();
                  case 'aiLog':
                    showAgentActivityDialog(
                      context,
                      onUndo: _undoStack.isEmpty ? null : _undo,
                      onOpenSettings: _showSettings,
                    );
                  case 'settings':
                    _showSettings();
                }
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: 'bubbleEditor',
                  child: ListTile(
                    leading: const Icon(Icons.draw_outlined),
                    title: LText('气泡框编辑器 / 自定义气泡库'),
                  ),
                ),
                PopupMenuItem(
                  value: 'aiBubblePolicy',
                  child: ListTile(
                    leading: const Icon(Icons.checklist_rtl),
                    title: LText('AI 允许生成的气泡范围'),
                  ),
                ),
                PopupMenuItem(
                  value: 'exportBcs',
                  enabled: _pages.isNotEmpty,
                  child: ListTile(
                    leading: const Icon(Icons.description_outlined),
                    title: LText('导出完整 BCS 字幕'),
                  ),
                ),
                PopupMenuItem(
                    value: 'versions',
                    enabled: _pages.isNotEmpty ||
                        _hadPersistedPages ||
                        _loadFailed ||
                        _overwriteSaveBlocked,
                    child: ListTile(
                        leading: const Icon(Icons.history),
                        title: LText('保存版本历史'))),
                PopupMenuItem(
                    value: 'backup',
                    enabled: _pages.isNotEmpty,
                    child: ListTile(
                        leading: const Icon(Icons.inventory_2_outlined),
                        title: LText('备份完整工程'))),
                if (!wide)
                  PopupMenuItem(
                    value: 'open',
                    child: ListTile(
                      leading: const Icon(Icons.folder_open_outlined),
                      title: LText('打开工程'),
                    ),
                  ),
                if (!wide)
                  PopupMenuItem(
                    value: 'help',
                    child: ListTile(
                      leading: const Icon(Icons.help_outline),
                      title: LText('使用指南'),
                    ),
                  ),
                if (!wide)
                  PopupMenuItem(
                    value: 'aiLog',
                    child: ListTile(
                      leading: const Icon(Icons.smart_toy_outlined),
                      title: LText('AI 操作记录'),
                    ),
                  ),
                if (!wide)
                  PopupMenuItem(
                    value: 'settings',
                    child: ListTile(
                      leading: const Icon(Icons.settings_outlined),
                      title: LText('设置'),
                    ),
                  ),
              ],
            ),
          ],
        ),
      );

  Widget _readOnlyProtectionBanner() => Material(
        key: const ValueKey('workspace-readonly-protection-banner'),
        color: AppColors.warning.withValues(alpha: 0.14),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: AppColors.warning.withValues(alpha: 0.45),
              ),
            ),
          ),
          child: Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Icon(
                Icons.shield_outlined,
                size: 18,
                color: AppColors.warning,
              ),
              Text(
                _overwriteSaveBlockReason ??
                    '当前工程存在读取异常，已进入只读保护模式（禁止编辑与覆盖原工程）',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (_pages.isNotEmpty)
                FilledButton.tonalIcon(
                  onPressed: _exportProjectCopy,
                  icon: const Icon(Icons.save_as_outlined, size: 15),
                  label: LText('另存工程副本'),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              FilledButton.tonalIcon(
                onPressed: _showSavedVersions,
                icon: const Icon(Icons.history, size: 15),
                label: LText('恢复历史版本'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
              OutlinedButton.icon(
                onPressed: _returnToProjects,
                icon: const Icon(Icons.home_outlined, size: 15),
                label: LText('返回项目中心'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
        ),
      );

  Widget _maybeReadOnlyInspector(Widget child) {
    if (!_isReadOnlyProtected) return child;
    return AbsorbPointer(
      absorbing: true,
      child: Opacity(opacity: 0.62, child: child),
    );
  }

  Widget _desktopBody() => Row(
        children: [
          RepaintBoundary(
            child: SizedBox(width: 300, child: _pageRail()),
          ),
          const VerticalDivider(width: 1),
          Expanded(
              child: Column(children: [
            Expanded(child: _workspace()),
            _chapterTextDock()
          ])),
          if (_inspectorVisible) ...[
            RepaintBoundary(
              child: Container(
                width: 348,
                margin: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                clipBehavior: Clip.hardEdge,
                decoration: BoxDecoration(
                  color: AppColors.panel,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.line),
                ),
                child: ValueListenableBuilder<int>(
                  valueListenable: _inspectorUiRevision,
                  builder: (context, _, __) => _maybeReadOnlyInspector(
                    _canvasSelection == _CanvasSelection.image
                        ? _imageInspector()
                        : _inspector(),
                  ),
                ),
              ),
            ),
          ],
        ],
      );

  Widget _mobilePortraitBody() => _workspace(compact: true);

  Widget _mobileLandscapeBody() => LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 760;
          final pagesWidth = narrow ? 132.0 : 148.0;
          final inspectorWidth = narrow ? 208.0 : 236.0;
          return Row(
            children: [
              RepaintBoundary(
                child: SizedBox(
                  width: pagesWidth,
                  child: _mobilePagePanel(compact: true),
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(child: _workspace(compact: true)),
              const VerticalDivider(width: 1),
              RepaintBoundary(
                child: SizedBox(
                  width: inspectorWidth,
                  child: ValueListenableBuilder<int>(
                    valueListenable: _inspectorUiRevision,
                    builder: (context, _, __) => _maybeReadOnlyInspector(
                      _canvasSelection == _CanvasSelection.image
                          ? _imageInspector(compact: true, allowClose: false)
                          : _inspector(compact: true, allowClose: false),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      );

  Widget _mobileNavigationBar() => NavigationBar(
        height: 64,
        selectedIndex: _mobileDestination,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        onDestinationSelected: _openMobileDestination,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.collections_outlined),
            selectedIcon: Icon(Icons.collections),
            label: '图片',
          ),
          NavigationDestination(
            icon: Icon(Icons.subtitles_outlined),
            selectedIcon: Icon(Icons.subtitles),
            label: '字幕',
          ),
          NavigationDestination(
            icon: Icon(Icons.edit_outlined),
            selectedIcon: Icon(Icons.edit),
            label: '画布',
          ),
          NavigationDestination(
            icon: Icon(Icons.auto_fix_high_outlined),
            selectedIcon: Icon(Icons.auto_fix_high),
            label: '排版',
          ),
          NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune),
            label: '属性',
          ),
        ],
      );

  Future<void> _openMobileDestination(int index) async {
    setState(() => _mobileDestination = index);
    switch (index) {
      case 0:
        await _showMobilePagesSheet();
      case 1:
        await _showScriptEditor();
      case 2:
        return;
      case 3:
        await _runLayoutStep();
      case 4:
        await _showMobileInspectorSheet();
    }
    if (mounted) setState(() => _mobileDestination = 2);
  }

  Future<void> _showMobilePagesSheet() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) => DraggableScrollableSheet(
          initialChildSize: .72,
          minChildSize: .38,
          maxChildSize: .94,
          expand: false,
          builder: (context, controller) => ListenableBuilder(
            listenable: _canvasRevision,
            builder: (context, _) => _mobileSheet(
              child: _mobilePagePanel(
                controller: controller,
                onPageSelected: () => Navigator.pop(sheetContext),
              ),
            ),
          ),
        ),
      );

  Future<void> _showMobileInspectorSheet() {
    final hasSelection = (_canvasSelection == _CanvasSelection.bubble &&
            _bubble != null) ||
        (_canvasSelection == _CanvasSelection.image && _placedImage != null);
    if (!hasSelection) {
      ScaffoldMessenger.of(context).showSnackBar(
        _quickFeedback('请先点击一个气泡或图片元素，再打开属性'),
      );
      return Future.value();
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => DraggableScrollableSheet(
        initialChildSize: .68,
        minChildSize: .34,
        maxChildSize: .96,
        expand: false,
        builder: (context, controller) => ListenableBuilder(
            listenable: Listenable.merge([
              _canvasRevision,
              _inspectorUiRevision,
            ]),
            builder: (context, child) => _mobileSheet(
                child: _maybeReadOnlyInspector(
                    _canvasSelection == _CanvasSelection.image
                        ? _imageInspector(
                            compact: true,
                            controller: controller,
                            onClose: () => Navigator.pop(sheetContext),
                          )
                        : _inspector(
                            compact: true,
                            controller: controller,
                            onClose: () => Navigator.pop(sheetContext),
                          ),
                  ),
                )),
      ),
    );
  }

  Widget _mobileSheet({required Widget child}) => Material(
        color: AppColors.panel,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
        child: Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.line,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(height: 4),
            Expanded(child: child),
          ],
        ),
      );

  Widget _mobilePagePanel({
    ScrollController? controller,
    VoidCallback? onPageSelected,
    bool compact = false,
  }) {
    final matched = _pages.where((page) => page.captions.isNotEmpty).length;
    return ColoredBox(
      color: AppColors.panel,
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(compact ? 10 : 16, 10, 10, 8),
            child: Row(
              children: [
                Expanded(
                  child: LText(
                    '图片 · ${_pages.length} 张',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                _statusPill(
                  Icons.subtitles_outlined,
                  '$matched/${_pages.length}',
                  matched == _pages.length && _pages.isNotEmpty
                      ? AppColors.success
                      : AppColors.muted,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _pages.isEmpty
                ? Center(
                    child: FilledButton.icon(
                      onPressed: () => _pickImages(),
                      icon: const Icon(Icons.add_photo_alternate_outlined),
                      label: LText('添加图片'),
                    ),
                  )
                : ListView.separated(
                    controller: controller,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    itemCount: _pages.length,
                    separatorBuilder: (_, index) => _PageInsertDivider(
                      key: ValueKey('compact-insert-between-$index-${index + 1}'),
                      tooltip: tr(
                        '在第 ${index + 1} 张与第 ${index + 2} 张之间插入图片',
                      ),
                      compact: true,
                      onPressed: () => _insertImagesAt(index + 1),
                    ),
                    itemBuilder: (context, index) {
                      final page = _pages[index];
                      final selected = index == _selectedPage;
                      return Material(
                        color: selected ? AppColors.blush : Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(9),
                          side: BorderSide(
                            color:
                                selected ? AppColors.pink : Colors.transparent,
                          ),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(9),
                          onTap: () {
                            _selectPage(index);
                            onPageSelected?.call();
                          },
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(7, 7, 2, 7),
                            child: Row(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: RawImage(
                                    image: page.image,
                                    width: compact ? 52 : 64,
                                    height: compact ? 52 : 64,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${index + 1}. ${page.name}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      LText(
                                        page.captions.isEmpty
                                            ? '等待匹配字幕'
                                            : '${page.captions.length} 条字幕',
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: page.captions.isEmpty
                                              ? AppColors.muted
                                              : AppColors.success,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (selected && !compact)
                                  const Padding(
                                    padding: EdgeInsets.only(right: 2),
                                    child: Icon(
                                      Icons.check_circle,
                                      size: 16,
                                      color: AppColors.pink,
                                    ),
                                  ),
                                SizedBox(
                                  width: 26,
                                  height: 28,
                                  child: PopupMenuButton<String>(
                                    key: ValueKey('compact-page-menu-$index'),
                                    position: PopupMenuPosition.under,
                                    offset: const Offset(0, 2),
                                    tooltip: tr('管理此图片'),
                                    padding: EdgeInsets.zero,
                                    iconSize: 17,
                                    icon: const Icon(
                                      Icons.more_vert,
                                      color: AppColors.muted,
                                    ),
                                    onSelected: _handleFrozenPageActionPayload,
                                    itemBuilder: (_) => _pageActionMenuItems(
                                      freezeForPageId: page.pageId,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
            child: compact
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _pickImages(),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 6,
                          ),
                        ),
                        icon: const Icon(
                          Icons.add_photo_alternate_outlined,
                          size: 16,
                        ),
                        label: LText(
                          '添加图片',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                      const SizedBox(height: 6),
                      FilledButton.tonalIcon(
                        onPressed: _showScriptEditor,
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 6,
                          ),
                        ),
                        icon: const Icon(Icons.link, size: 16),
                        label: LText(
                          '匹配字幕',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _pickImages(),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          icon: const Icon(Icons.add_photo_alternate_outlined),
                          label: LText('添加'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: _showScriptEditor,
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          icon: const Icon(Icons.link),
                          label: LText('匹配字幕'),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _pageRail() {
    final visible = <MapEntry<int, ImagePage>>[
      for (var i = 0; i < _pages.length; i++) MapEntry(i, _pages[i]),
    ];
    final matched = _pages.where((page) => page.captions.isNotEmpty).length;
    return ColoredBox(
      color: AppColors.panel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _projectName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                LText(
                  '共${_pages.length}张',
                  style: const TextStyle(fontSize: 12, color: AppColors.muted),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            child: Row(
              children: [
                _statusPill(
                  Icons.subtitles_outlined,
                  '$matched/${_pages.length} 已匹配字幕',
                  matched == _pages.length && _pages.isNotEmpty
                      ? AppColors.success
                      : AppColors.muted,
                ),
                const Spacer(),
                LText(
                  '按确认顺序',
                  style: TextStyle(fontSize: 11, color: AppColors.muted),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: visible.length,
              separatorBuilder: (_, row) {
                final nextInsertIndex = visible[row].key + 1;
                return _PageInsertDivider(
                  key: ValueKey('insert-between-$row-${row + 1}'),
                  tooltip: tr(
                    '在第 ${row + 1} 张与第 ${row + 2} 张之间插入图片',
                  ),
                  onPressed: () => _insertImagesAt(nextInsertIndex),
                );
              },
              itemBuilder: (_, row) {
                final index = visible[row].key;
                final page = visible[row].value;
                final selected = index == _selectedPage;
                final preview = page.captions
                    .map((caption) => caption.text.trim())
                    .where((text) => text.isNotEmpty)
                    .join(' / ');
                final statusColor =
                    page.captions.isEmpty ? AppColors.muted : AppColors.success;
                final statusText = page.captions.isEmpty ? '未匹配' : '已匹配';
                return GestureDetector(
                  onSecondaryTapDown: (details) =>
                      _showPageContextMenu(details.globalPosition, index),
                  child: InkWell(
                    onTap: () => _selectPage(index),
                    borderRadius: BorderRadius.circular(9),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(9, 10, 4, 10),
                      decoration: BoxDecoration(
                        color: selected ? AppColors.blush : Colors.transparent,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: selected ? AppColors.pink : Colors.transparent,
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 26,
                            child: LText(
                              '${index + 1}'.padLeft(2, '0'),
                              style: TextStyle(
                                color: selected ? AppColors.pink : AppColors.ink,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(5),
                            child: RawImage(
                              image: page.image,
                              width: 78,
                              height: 66,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        page.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                    SizedBox(
                                      width: 26,
                                      height: 24,
                                      child: PopupMenuButton<String>(
                                        key: ValueKey('page-menu-$index'),
                                        position: PopupMenuPosition.under,
                                        offset: const Offset(0, 2),
                                        tooltip: tr('管理此图片'),
                                        padding: EdgeInsets.zero,
                                        iconSize: 16,
                                        icon: const Icon(
                                          Icons.more_vert,
                                          color: AppColors.muted,
                                        ),
                                        onSelected:
                                            _handleFrozenPageActionPayload,
                                        itemBuilder: (_) =>
                                            _pageActionMenuItems(
                                          freezeForPageId: page.pageId,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Padding(
                                  padding: const EdgeInsets.only(right: 5),
                                  child: Text(
                                    preview.isEmpty ? tr('等待匹配字幕') : preview,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      height: 1.35,
                                      color: selected
                                          ? AppColors.pinkPressed
                                          : AppColors.muted,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Padding(
                                  padding: const EdgeInsets.only(right: 5),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: LText(
                                          page.captions.isEmpty
                                              ? '等待字幕'
                                              : '${page.captions.length} 条字幕',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 10,
                                            color: AppColors.muted,
                                          ),
                                        ),
                                      ),
                                      Icon(
                                        page.captions.isEmpty
                                            ? Icons.remove_circle_outline
                                            : Icons.check_circle,
                                        size: 13,
                                        color: statusColor,
                                      ),
                                      const SizedBox(width: 4),
                                      LText(
                                        statusText,
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: statusColor,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _pickImages(),
                    icon: const Icon(
                      Icons.add_photo_alternate_outlined,
                      size: 18,
                    ),
                    label: LText('添加图片'),
                  ),
                ),
                PopupMenuButton<String>(
                  position: PopupMenuPosition.under,
                  offset: const Offset(0, 4),
                  tooltip: tr('更多图片选项'),
                  onSelected: _handleFrozenPageActionPayload,
                  itemBuilder: (context) {
                    final currentPageId = _page?.pageId ?? '';
                    return [
                      if (_pages.isNotEmpty) ...[
                        PopupMenuItem(
                          value: _encodeFrozenPageAction(
                            'insert_before',
                            currentPageId,
                          ),
                          child: LText('在当前图前插入图片'),
                        ),
                        PopupMenuItem(
                          value: _encodeFrozenPageAction(
                            'insert_after',
                            currentPageId,
                          ),
                          child: LText('在当前图后插入图片'),
                        ),
                        PopupMenuItem(
                          value: _encodeFrozenPageAction(
                            'replace',
                            currentPageId,
                          ),
                          child: LText('替换当前图片'),
                        ),
                        PopupMenuItem(
                          value: _encodeFrozenPageAction(
                            'delete',
                            currentPageId,
                          ),
                          child: LText(
                            '删除当前图片',
                            style: const TextStyle(color: AppColors.warning),
                          ),
                        ),
                        const PopupMenuDivider(),
                      ],
                      PopupMenuItem(
                        value: 'replace_all',
                        child: LText('清空图片并重新导入'),
                      ),
                    ];
                  },
                ),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _showScriptEditor,
                    icon: const Icon(Icons.link, size: 18),
                    label: LText('匹配字幕'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(IconData icon, String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: color.withOpacity(.08),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
            LText(
              text,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
      );

  Widget _compactCanvasToolbar(
    ImagePage page, {
    bool isDesktopLayout = false,
  }) =>
      LayoutBuilder(
        builder: (context, constraints) {
          final ultraNarrow = constraints.maxWidth < 460;
          final compactBtnConstraints = ultraNarrow
              ? const BoxConstraints(minWidth: 32, minHeight: 32)
              : null;
          final compactBtnStyle = ultraNarrow
              ? IconButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(32, 32),
                )
              : null;
          final compactBtnPadding = ultraNarrow ? EdgeInsets.zero : null;
          return Container(
            height: 44,
            padding: const EdgeInsets.only(left: 10, right: 2),
            color: AppColors.panel,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${_selectedPage + 1}. ${page.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (_showRendered &&
                    _selectionVisible &&
                    _canvasSelection == _CanvasSelection.bubble &&
                    _bubbleHasVisibleTail(_bubble))
                  _tailEditModeToolbarChip(
                    compact: true,
                    iconOnly: ultraNarrow,
                  ),
                IconButton(
                  style: compactBtnStyle,
                  padding: compactBtnPadding,
                  constraints: compactBtnConstraints,
                  onPressed: () => setState(() {
                    _showRendered = !_showRendered;
                    if (!_showRendered && _tailEditMode) {
                      _tailEditMode = false;
                      _tailEditModeEpoch++;
                      _clearTailTipTapRecord();
                    }
                  }),
                  tooltip: tr(_showRendered ? '查看原图' : '查看渲染'),
                  icon: Icon(
                    _showRendered ? Icons.visibility : Icons.visibility_off,
                    size: 19,
                  ),
                ),
                ValueListenableBuilder<int>(
                  valueListenable: _saveStatusRevision,
                  builder: (context, _, __) => Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        style: compactBtnStyle,
                        padding: compactBtnPadding,
                        constraints: compactBtnConstraints,
                        onPressed:
                            (_undoStack.isEmpty && !_dragMutated) ? null : _undo,
                        tooltip: _undoStack.isEmpty
                            ? tr('撤销')
                            : '撤销 ${_undoStack.last.label}',
                        icon: const Icon(Icons.undo, size: 19),
                      ),
                      IconButton(
                        style: compactBtnStyle,
                        padding: compactBtnPadding,
                        constraints: compactBtnConstraints,
                        onPressed: _redoStack.isEmpty ? null : _redo,
                        tooltip: _redoStack.isEmpty
                            ? tr('重做')
                            : '重做 ${_redoStack.last.label}',
                        icon: const Icon(Icons.redo, size: 19),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  position: PopupMenuPosition.under,
                  offset: const Offset(0, 4),
                  style: compactBtnStyle,
                  padding: compactBtnPadding ?? const EdgeInsets.all(8),
                  onSelected: (value) =>
                      value == 'text' ? _addPlainText() : _addBubble(),
                  tooltip: tr('添加气泡或文字'),
                  icon: const Icon(Icons.add_comment_outlined, size: 19),
                  iconColor: AppColors.pink,
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'bubble', child: LText('添加气泡')),
                    PopupMenuItem(value: 'text', child: LText('添加文字')),
                  ],
                ),
                PopupMenuButton<String>(
                  position: PopupMenuPosition.under,
                  offset: const Offset(0, 4),
                  style: compactBtnStyle,
                  padding: compactBtnPadding ?? const EdgeInsets.all(8),
                  tooltip: '对象操作',
                  icon: const Icon(Icons.more_vert, size: 19),
                  onSelected: (value) {
                    switch (value) {
                      case 'delete':
                        _deleteSelection();
                      case 'duplicate':
                        _duplicateSelection();
                      case 'textList':
                        if (isDesktopLayout) {
                          setState(() => _showChapterText = !_showChapterText);
                        } else {
                          _showMobileTextList();
                        }
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                        value: 'duplicate', child: Text('复制当前对象')),
                    const PopupMenuItem(value: 'delete', child: Text('删除当前对象')),
                    const PopupMenuItem(
                        value: 'textList', child: Text('章节文本 / 多选'))
                  ],
                ),
                PopupMenuButton<String>(
                  position: PopupMenuPosition.under,
                  offset: const Offset(0, 4),
                  style: compactBtnStyle,
                  padding: compactBtnPadding ?? const EdgeInsets.all(8),
                  tooltip: tr('添加图片元素'),
                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 19),
                  onSelected: (value) {
                    switch (value) {
                      case 'free':
                        _addImageElement();
                      case 'bubble':
                        _addImageElement(insideBubble: true);
                      case 'library':
                        _showStickerLibrary();
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'free', child: LText('添加独立图片')),
                    PopupMenuItem(
                      value: 'bubble',
                      enabled: _bubble != null,
                      child: LText('图片放进气泡'),
                    ),
                    PopupMenuItem(value: 'library', child: LText('打开表情包库')),
                  ],
                ),
                if (isDesktopLayout)
                  IconButton(
                    key: const ValueKey('desktop-toggle-inspector'),
                    style: compactBtnStyle,
                    padding: compactBtnPadding,
                    constraints: compactBtnConstraints,
                    onPressed: () =>
                        setState(() => _inspectorVisible = !_inspectorVisible),
                    tooltip: tr(_inspectorVisible ? '收起右侧属性面板' : '展开右侧属性面板'),
                    icon: Icon(
                      Icons.tune,
                      size: 19,
                      color:
                          _inspectorVisible ? AppColors.pink : AppColors.muted,
                    ),
                  )
                else
                  IconButton(
                    style: compactBtnStyle,
                    padding: compactBtnPadding,
                    constraints: compactBtnConstraints,
                    onPressed: (_canvasSelection == _CanvasSelection.bubble &&
                                _bubble != null) ||
                            (_canvasSelection == _CanvasSelection.image &&
                                _placedImage != null)
                        ? _showMobileInspectorSheet
                        : null,
                    tooltip: tr('元素属性'),
                    icon: const Icon(Icons.tune, size: 19),
                  ),
              ],
            ),
          );
        },
      );

  Widget _workspace({bool compact = false}) {
    final page = _page;
    if (page == null) {
      return Center(
        child: FilledButton.icon(
          onPressed: () => _pickImages(),
          icon: const Icon(Icons.folder_open),
          label: LText('导入图片'),
        ),
      );
    }
    return ColoredBox(
      color: AppColors.canvas,
      child: Column(
        children: [
          if (!compact)
            LayoutBuilder(
              builder: (_, toolbarBox) => toolbarBox.maxWidth < 920
                  ? _compactCanvasToolbar(page, isDesktopLayout: true)
                  : Container(
                      height: 48,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      color: AppColors.panel,
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '$_projectName · ${page.name}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (_showRendered &&
                              _selectionVisible &&
                              _canvasSelection == _CanvasSelection.bubble &&
                              _bubbleHasVisibleTail(_bubble))
                            _tailEditModeToolbarChip(),
                          LText(
                            '对比：',
                            style:
                                TextStyle(fontSize: 11, color: AppColors.muted),
                          ),
                          TextButton(
                            onPressed: () => setState(() {
                              _showRendered = false;
                              if (_tailEditMode) {
                                _tailEditMode = false;
                                _tailEditModeEpoch++;
                                _clearTailTipTapRecord();
                              }
                            }),
                            style: TextButton.styleFrom(
                              foregroundColor: !_showRendered
                                  ? AppColors.pink
                                  : AppColors.muted,
                              minimumSize: const Size(42, 32),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 7),
                            ),
                            child: LText('原图'),
                          ),
                          Switch(
                            value: _showRendered,
                            onChanged: (value) => setState(() {
                              _showRendered = value;
                              if (!value && _tailEditMode) {
                                _tailEditMode = false;
                                _tailEditModeEpoch++;
                                _clearTailTipTapRecord();
                              }
                            }),
                          ),
                          TextButton(
                            onPressed: () =>
                                setState(() => _showRendered = true),
                            style: TextButton.styleFrom(
                              foregroundColor: _showRendered
                                  ? AppColors.pink
                                  : AppColors.muted,
                              minimumSize: const Size(42, 32),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 7),
                            ),
                            child: LText('渲染'),
                          ),
                          const VerticalDivider(indent: 11, endIndent: 11),
                          ValueListenableBuilder<int>(
                            valueListenable: _saveStatusRevision,
                            builder: (context, _, __) => Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  onPressed: (_undoStack.isEmpty && !_dragMutated)
                                      ? null
                                      : _undo,
                                  tooltip: _undoStack.isEmpty
                                      ? tr('撤销')
                                      : '撤销 ${_undoStack.last.label}',
                                  icon: const Icon(Icons.undo, size: 20),
                                ),
                                IconButton(
                                  onPressed: _redoStack.isEmpty ? null : _redo,
                                  tooltip: _redoStack.isEmpty
                                      ? tr('重做')
                                      : '重做 ${_redoStack.last.label}',
                                  icon: const Icon(Icons.redo, size: 20),
                                ),
                                IconButton(
                                  onPressed: _canRollbackToLastSave
                                      ? _rollbackToLastSave
                                      : null,
                                  tooltip: tr('回退到最近保存'),
                                  icon: const Icon(Icons.restore, size: 20),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          FilledButton.icon(
                            onPressed: _addBubble,
                            icon: const Icon(Icons.add_comment_outlined,
                                size: 18),
                            label: LText('添加气泡'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 34),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton.outlined(
                            onPressed: _addPlainText,
                            tooltip: tr('添加文字'),
                            icon: const Icon(Icons.text_fields, size: 20),
                          ),
                          const SizedBox(width: 4),
                          PopupMenuButton<String>(
                            position: PopupMenuPosition.under,
                            offset: const Offset(0, 4),
                            tooltip: tr('添加图片元素'),
                            icon: const Icon(Icons.add_photo_alternate_outlined,
                                size: 21),
                            onSelected: (value) {
                              switch (value) {
                                case 'free':
                                  _addImageElement();
                                case 'bubble':
                                  _addImageElement(insideBubble: true);
                                case 'library':
                                  _showStickerLibrary();
                              }
                            },
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                value: 'free',
                                child: ListTile(
                                  leading: const Icon(Icons.image_outlined),
                                  title: LText('添加独立图片'),
                                  dense: true,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'bubble',
                                enabled: _bubble != null,
                                child: ListTile(
                                  leading:
                                      const Icon(Icons.bubble_chart_outlined),
                                  title: LText('图片放进当前气泡'),
                                  dense: true,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'library',
                                child: ListTile(
                                  leading:
                                      const Icon(Icons.emoji_emotions_outlined),
                                  title: LText('全局表情包库'),
                                  dense: true,
                                ),
                              ),
                            ],
                          ),
                          PopupMenuButton<String>(
                            position: PopupMenuPosition.under,
                            offset: const Offset(0, 4),
                            tooltip: tr('气泡编辑命令'),
                            icon: const Icon(Icons.edit_note, size: 21),
                            onSelected: (value) {
                              switch (value) {
                                case 'new':
                                  _addBubble();
                                case 'text':
                                  _addPlainText();
                                case 'rollback':
                                  _rollbackToLastSave();
                                case 'duplicate':
                                  _duplicateBubble();
                                case 'back':
                                  _moveLayer(-1);
                                case 'front':
                                  _moveLayer(1);
                                case 'delete':
                                  _deleteBubble();
                                case 'inspector':
                                  setState(() => _inspectorVisible = true);
                              }
                            },
                            itemBuilder: (context) => [
                              PopupMenuItem(
                                value: 'rollback',
                                enabled: _canRollbackToLastSave,
                                child: ListTile(
                                  leading: const Icon(Icons.restore),
                                  title: LText('回退到最近保存'),
                                  dense: true,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'new',
                                child: ListTile(
                                  leading:
                                      const Icon(Icons.add_comment_outlined),
                                  title: LText('新建气泡'),
                                  dense: true,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'text',
                                child: ListTile(
                                  leading: const Icon(Icons.text_fields),
                                  title: LText('添加文字'),
                                  dense: true,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'duplicate',
                                enabled: _bubble != null,
                                child: ListTile(
                                  leading:
                                      const Icon(Icons.content_copy_outlined),
                                  title: LText('复制气泡'),
                                  dense: true,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'back',
                                enabled: _bubble != null,
                                child: ListTile(
                                  leading:
                                      const Icon(Icons.flip_to_back_outlined),
                                  title: LText('下移一层'),
                                  dense: true,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'front',
                                enabled: _bubble != null,
                                child: ListTile(
                                  leading:
                                      const Icon(Icons.flip_to_front_outlined),
                                  title: LText('上移一层'),
                                  dense: true,
                                ),
                              ),
                              PopupMenuItem(
                                value: 'delete',
                                enabled: _bubble != null,
                                child: ListTile(
                                  leading: const Icon(Icons.delete_outline),
                                  title: LText('删除气泡'),
                                  dense: true,
                                ),
                              ),
                              if (!_inspectorVisible)
                                PopupMenuItem(
                                  value: 'inspector',
                                  enabled: _bubble != null,
                                  child: ListTile(
                                    leading: const Icon(Icons.tune),
                                    title: LText('打开属性面板'),
                                    dense: true,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(width: 8),
                          LText(
                            '${page.originalWidth} × ${page.originalHeight}',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
            )
          else
            _compactCanvasToolbar(page),
          Expanded(
            child: LayoutBuilder(
              builder: (_, box) {
                _lastCanvasViewportSize = box.biggest;
                final ratio = page.aspectRatio;
                var height = box.maxHeight * .88;
                var width = height * ratio;
                if (width > box.maxWidth * .90) {
                  width = box.maxWidth * .90;
                  height = width / ratio;
                }
                final sx = width / page.originalWidth;
                final sy = height / page.originalHeight;
                final outerW = math.max(box.maxWidth, width + 8.0);
                final outerH = math.max(box.maxHeight, height + 8.0);
                final pageOrigin = Offset(
                  (outerW - width) * 0.5,
                  (outerH - height) * 0.5,
                );
                Offset toPageLocal(Offset outerLocal) =>
                    outerLocal - pageOrigin;
                int hitTest(Offset local) {
                  final point = Offset(local.dx / sx, local.dy / sy);
                  return hitTestBubble(page.placements, point);
                }

                int hitTestImageInLayer(
                  Offset local,
                  PlacedImageLayer layer,
                ) {
                  final point = Offset(local.dx / sx, local.dy / sy);
                  for (var idx = page.placedImages.length - 1; idx >= 0; idx--) {
                    final img = page.placedImages[idx];
                    if (img.bubbleId != null || img.layer != layer) continue;
                    if (placedImageContainsPoint(img, point)) return idx;
                  }
                  return -1;
                }

                int hitTestBoundImageForBubble(
                  Offset local,
                  String bubbleId,
                ) {
                  if (bubbleId.isEmpty) return -1;
                  final point = Offset(local.dx / sx, local.dy / sy);
                  for (var idx = page.placedImages.length - 1; idx >= 0; idx--) {
                    final img = page.placedImages[idx];
                    if (img.bubbleId != bubbleId ||
                        img.layer != PlacedImageLayer.aboveBubbles) {
                      continue;
                    }
                    if (placedImageContainsPoint(img, point)) return idx;
                  }
                  return -1;
                }

                _DragMode? hitHandle(
                  Offset local,
                  BubblePlacement bubble, {
                  required bool tailOnly,
                }) {
                  final point = Offset(local.dx / sx, local.dy / sy);
                  final rect = Rect.fromLTWH(
                    bubble.x,
                    bubble.y,
                    bubble.width,
                    bubble.height,
                  );
                  if (tailOnly) {
                    if (bubble.shape == BubbleShape.plainText) return null;
                    final customStyle = bubble.shape == BubbleShape.custom
                        ? CustomBubbleLibrary.instance
                            .styleFor(bubble.customBubbleStyleId)
                        : null;
                    final resolvedTail = effectiveTailStyle(
                      bubble.shape,
                      bubble.tailStyle,
                      customStyle: customStyle,
                    );
                    if (resolvedTail == TailStyle.none) return null;
                    final ctrl = bubbleTailControlGeometry(
                      rect,
                      bubble,
                      resolvedTail: resolvedTail,
                    );
                    final tipScreen =
                        Offset(ctrl.tip.dx * sx, ctrl.tip.dy * sy);
                    final baseScreen = Offset(
                      ctrl.baseEdgePoint.dx * sx,
                      ctrl.baseEdgePoint.dy * sy,
                    );
                    final bendScreen = Offset(
                      ctrl.bendHandle.dx * sx,
                      ctrl.bendHandle.dy * sy,
                    );
                    final resolvedCustomTailId = effectiveCustomTailStyleId(
                      bubble,
                      customStyle: customStyle,
                    );
                    final isImageTail = resolvedTail == TailStyle.custom &&
                        CustomTailLibrary.instance
                                .styleFor(resolvedCustomTailId)
                                ?.kind ==
                            CustomTailKind.image;
                    final candidates = <(_DragMode, double)>[
                      if ((local - tipScreen).distance <= 17.0)
                        (_DragMode.tailTip, (local - tipScreen).distance),
                      if (!isImageTail &&
                          (tipScreen - baseScreen).distance >= 26.0 &&
                          (local - bendScreen).distance <= 14.0)
                        (_DragMode.tailBend, (local - bendScreen).distance),
                      if ((local - baseScreen).distance <= 13.0)
                        (_DragMode.tailBase, (local - baseScreen).distance),
                    ];
                    if (candidates.isEmpty) return null;
                    candidates.sort((a, b) => a.$2.compareTo(b.$2));
                    return candidates.first.$1;
                  }
                  final scale = (sx + sy) / 2;
                  final radius = 13.0 / scale;
                  final handles = bubbleResizeHandles(rect);
                  const modes = [
                    _DragMode.topLeft,
                    _DragMode.top,
                    _DragMode.topRight,
                    _DragMode.right,
                    _DragMode.bottomRight,
                    _DragMode.bottom,
                    _DragMode.bottomLeft,
                    _DragMode.left,
                  ];
                  _DragMode? bestMode;
                  var bestDist = radius;
                  for (var i = 0; i < handles.length; i++) {
                    final d = (point - handles[i]).distance;
                    if (d <= bestDist) {
                      bestDist = d;
                      bestMode = modes[i];
                    }
                  }
                  return bestMode;
                }

                _DragMode? hitImageHandle(Offset local, PlacedImage image) {
                  final point = Offset(local.dx / sx, local.dy / sy);
                  final center = Offset(
                    image.x + image.width / 2,
                    image.y + image.height / 2,
                  );
                  final translated = point - center;
                  final cosine = math.cos(-image.rotation);
                  final sine = math.sin(-image.rotation);
                  final rotated = Offset(
                        translated.dx * cosine - translated.dy * sine,
                        translated.dx * sine + translated.dy * cosine,
                      ) +
                      center;
                  final rect = Rect.fromLTWH(
                    image.x,
                    image.y,
                    image.width,
                    image.height,
                  );
                  final scale = (sx + sy) / 2;
                  final radius = 22 / scale;
                  if ((rotated - Offset(rect.center.dx, rect.top - 30 / scale))
                          .distance <=
                      radius) {
                    return _DragMode.rotate;
                  }
                  final handles = bubbleResizeHandles(rect);
                  const modes = [
                    _DragMode.topLeft,
                    _DragMode.top,
                    _DragMode.topRight,
                    _DragMode.right,
                    _DragMode.bottomRight,
                    _DragMode.bottom,
                    _DragMode.bottomLeft,
                    _DragMode.left,
                  ];
                  for (var i = 0; i < handles.length; i++) {
                    if ((rotated - handles[i]).distance <= radius) {
                      return modes[i];
                    }
                  }
                  return null;
                }

                bool isTailModeBodyShield(Offset local) {
                  if (!_isTailEditActive ||
                      page.placements.isEmpty ||
                      _selectedBubble >= page.placements.length) {
                    return false;
                  }
                  if (hitHandle(
                        local,
                        page.placements[_selectedBubble],
                        tailOnly: true,
                      ) !=
                      null) {
                    return false;
                  }
                  return hitTest(local) == _selectedBubble;
                }

                (_CanvasSelection, int, _DragMode)? interactionAt(
                    Offset local) {
                  if (!_showRendered) return null;
                  if (_selectionVisible &&
                      _canvasSelection == _CanvasSelection.image &&
                      page.placedImages.isNotEmpty &&
                      _selectedImage < page.placedImages.length) {
                    final selectedMode = hitImageHandle(
                      local,
                      page.placedImages[_selectedImage],
                    );
                    if (selectedMode != null) {
                      return (
                        _CanvasSelection.image,
                        _selectedImage,
                        selectedMode,
                      );
                    }
                  }
                  if (_selectionVisible &&
                      _canvasSelection == _CanvasSelection.bubble &&
                      page.placements.isNotEmpty &&
                      _selectedBubble < page.placements.length) {
                    final tailMode = _isTailEditActive;
                    final selectedMode = hitHandle(
                      local,
                      page.placements[_selectedBubble],
                      tailOnly: tailMode,
                    );
                    if (selectedMode != null) {
                      return (
                        _CanvasSelection.bubble,
                        _selectedBubble,
                        selectedMode,
                      );
                    }
                    // In Tail Edit Mode, clicking/hovering inside the selected
                    // bubble body locks box movement to prevent accidental drags.
                    if (tailMode && hitTest(local) == _selectedBubble) {
                      return null;
                    }
                  }
                  // Match exact visual z-order (top to bottom):
                  // 1. Unbound stickers above bubbles
                  final aboveImageIndex = hitTestImageInLayer(
                    local,
                    PlacedImageLayer.aboveBubbles,
                  );
                  if (aboveImageIndex >= 0) {
                    return (
                      _CanvasSelection.image,
                      aboveImageIndex,
                      hitImageHandle(local, page.placedImages[aboveImageIndex]) ??
                          _DragMode.move,
                    );
                  }
                  // 2. Bubbles (plus any aboveBubbles sticker clipped inside the hit bubble)
                  final index = hitTest(local);
                  if (index >= 0) {
                    final hitBubble = page.placements[index];
                    final boundImgIdx = hitTestBoundImageForBubble(
                      local,
                      hitBubble.caption.bubbleId,
                    );
                    if (boundImgIdx >= 0) {
                      return (
                        _CanvasSelection.image,
                        boundImgIdx,
                        hitImageHandle(local, page.placedImages[boundImgIdx]) ??
                            _DragMode.move,
                      );
                    }
                    final isCurrentSelectedBubble = _selectionVisible &&
                        _canvasSelection == _CanvasSelection.bubble &&
                        index == _selectedBubble;
                    return (
                      _CanvasSelection.bubble,
                      index,
                      isCurrentSelectedBubble
                          ? (hitHandle(
                                local,
                                hitBubble,
                                tailOnly: false,
                              ) ??
                              _DragMode.move)
                          : _DragMode.move,
                    );
                  }
                  // 3. Unbound stickers behind bubbles
                  final behindImageIndex = hitTestImageInLayer(
                    local,
                    PlacedImageLayer.behindBubbles,
                  );
                  if (behindImageIndex >= 0) {
                    return (
                      _CanvasSelection.image,
                      behindImageIndex,
                      hitImageHandle(
                            local,
                            page.placedImages[behindImageIndex],
                          ) ??
                          _DragMode.move,
                    );
                  }
                  return null;
                }

                MouseCursor cursorFor(_DragMode? mode) => switch (mode) {
                      _DragMode.topLeft ||
                      _DragMode.bottomRight =>
                        SystemMouseCursors.resizeUpLeftDownRight,
                      _DragMode.topRight ||
                      _DragMode.bottomLeft =>
                        SystemMouseCursors.resizeUpRightDownLeft,
                      _DragMode.top ||
                      _DragMode.bottom =>
                        SystemMouseCursors.resizeUpDown,
                      _DragMode.left ||
                      _DragMode.right =>
                        SystemMouseCursors.resizeLeftRight,
                      _DragMode.move => SystemMouseCursors.move,
                      _DragMode.rotate ||
                      _DragMode.tailTip ||
                      _DragMode.tailBend ||
                      _DragMode.tailBase =>
                        SystemMouseCursors.grab,
                      null => SystemMouseCursors.basic,
                    };

                void updateCanvasCursor() {
                  final next = cursorFor(_dragMode ?? _hoverMode);
                  if (_canvasCursor.value != next) {
                    _canvasCursor.value = next;
                  }
                }

                void applyPointerSelection(
                  (_CanvasSelection, int, _DragMode)? interaction, {
                  bool beginDrag = false,
                }) {
                  if (_isTextInputFocused()) {
                    _commandFocus.requestFocus();
                  }
                  if (interaction == null) {
                    if (!_selectionVisible &&
                        !_tailEditMode &&
                        _canvasSelection == _CanvasSelection.none &&
                        _dragMode == null) {
                      _hoverMode = null;
                      updateCanvasCursor();
                      return;
                    }
                    setState(() {
                      _selectionVisible = false;
                      if (_tailEditMode) {
                        _tailEditMode = false;
                        _tailEditModeEpoch++;
                      }
                      _canvasSelection = _CanvasSelection.none;
                      _dragMode = null;
                      _hoverMode = null;
                      _bumpSelectionMutationEpoch();
                    });
                    updateCanvasCursor();
                    return;
                  }
                  final alreadySelected = _selectionVisible &&
                      _canvasSelection == interaction.$1 &&
                      (interaction.$1 == _CanvasSelection.bubble
                          ? _selectedBubble == interaction.$2
                          : _selectedImage == interaction.$2);
                  if (alreadySelected) {
                    if (beginDrag && !_isReadOnlyProtected) {
                      _dragMode = interaction.$3;
                      _dragPageId = page.pageId;
                      _dragTargetType = interaction.$1;
                      _dragTargetId = interaction.$1 == _CanvasSelection.bubble
                          ? page.placements[interaction.$2].caption.bubbleId
                          : page.placedImages[interaction.$2].id;
                      _dragGestureEpoch = _canvasGestureEpoch;
                      _hoverMode = interaction.$3;
                      updateCanvasCursor();
                    }
                    return;
                  }
                  setState(() {
                    _canvasSelection = interaction.$1;
                    if (interaction.$1 == _CanvasSelection.bubble) {
                      _selectedBubble = interaction.$2;
                    } else {
                      _selectedImage = interaction.$2;
                    }
                    _selectionVisible = true;
                    if (_tailEditMode) {
                      _tailEditMode = false;
                      _tailEditModeEpoch++;
                    }
                    _bumpSelectionMutationEpoch();
                    _inspectorVisible = true;
                    if (beginDrag && !_isReadOnlyProtected) {
                      _dragMode = interaction.$3;
                      _dragPageId = page.pageId;
                      _dragTargetType = interaction.$1;
                      _dragTargetId = interaction.$1 == _CanvasSelection.bubble
                          ? page.placements[interaction.$2].caption.bubbleId
                          : page.placedImages[interaction.$2].id;
                      _dragGestureEpoch = _canvasGestureEpoch;
                      _hoverMode = interaction.$3;
                    }
                  });
                  updateCanvasCursor();
                }

                return InteractiveViewer(
                  transformationController: _canvasTransformController,
                  constrained: false,
                  minScale: 0.6,
                  maxScale: 3.0,
                  panEnabled: true,
                  scaleEnabled: true,
                  child: SizedBox(
                    width: outerW,
                    height: outerH,
                    child: ValueListenableBuilder<MouseCursor>(
                      valueListenable: _canvasCursor,
                      builder: (context, cursor, child) => MouseRegion(
                        cursor: cursor,
                        onHover: (event) {
                          if (_dragMode != null) return;
                          final nowMicros =
                              DateTime.now().microsecondsSinceEpoch;
                          if (nowMicros - _lastHoverMicros < 16000) {
                            return;
                          }
                          _lastHoverMicros = nowMicros;
                          final mode =
                              interactionAt(toPageLocal(event.localPosition))
                                  ?.$3;
                          if (mode != _hoverMode) {
                            _hoverMode = mode;
                            updateCanvasCursor();
                          }
                        },
                        onExit: (_) {
                          if (_dragMode == null && _hoverMode != null) {
                            _hoverMode = null;
                            updateCanvasCursor();
                          }
                        },
                        child: child,
                      ),
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: (event) {
                          // M9-03 (Round 11): Track every pressed pointer
                          // individually. If a second pointer touches down
                          // while an earlier (or invalidated) pointer is
                          // still held, invalidate the whole gesture until
                          // ALL pointers are released so an old pointer can
                          // NEVER borrow a newer pointer's binding!
                          _downCanvasPointers.add(event.pointer);
                          _suppressNextTapUp = false;
                          if (_downCanvasPointers.length > 1 ||
                              _invalidatedCanvasPointers.isNotEmpty) {
                            _cancelActiveDrag();
                            _suppressNextTapUp = true;
                            return;
                          }
                          _lastTapDownValid = true;
                          final pageLocal = toPageLocal(event.localPosition);
                          if (isTailModeBodyShield(pageLocal)) {
                            _clearTailTipTapRecord();
                            _pointerBindings[event.pointer] = (
                              epoch: _canvasGestureEpoch,
                              pageId: page.pageId,
                              targetType: null,
                              targetId: null,
                              startedOnEmptyCanvas: false,
                            );
                            return;
                          }
                          final hit = interactionAt(pageLocal);
                          _pointerBindings[event.pointer] = (
                            epoch: _canvasGestureEpoch,
                            pageId: page.pageId,
                            targetType: hit?.$1,
                            targetId: hit == null
                                ? null
                                : (hit.$1 == _CanvasSelection.bubble
                                    ? page.placements[hit.$2].caption.bubbleId
                                    : page.placedImages[hit.$2].id),
                            startedOnEmptyCanvas: hit == null,
                          );
                          if (hit != null &&
                              hit.$1 == _CanvasSelection.bubble &&
                              hit.$3 == _DragMode.tailTip) {
                            final current = page.placements[hit.$2];
                            final bid = current.caption.bubbleId;
                            final delGen = _bubbleRemovalGeneration[bid] ?? 0;
                            final now = DateTime.now();
                            final prevTap = _lastCompletedTailTipTap;
                            final matchesPrevTap = !_isReadOnlyProtected &&
                                prevTap != null &&
                                prevTap.projectId == _activeProjectId &&
                                prevTap.projectEpoch == _projectSessionEpoch &&
                                prevTap.pageId == page.pageId &&
                                prevTap.bubbleId == bid &&
                                prevTap.delGen == delGen &&
                                prevTap.selectionEpoch ==
                                    _selectionMutationEpoch &&
                                prevTap.tailEditEpoch == _tailEditModeEpoch &&
                                now.difference(prevTap.completedAt) <
                                    const Duration(milliseconds: 340);
                            _lastCompletedTailTipTap = null;
                            _pendingTailTipTapPointers[event.pointer] = (
                              projectId: _activeProjectId,
                              projectEpoch: _projectSessionEpoch,
                              pageId: page.pageId,
                              bubbleId: bid,
                              delGen: delGen,
                              selectionEpoch: _selectionMutationEpoch,
                              tailEditEpoch: _tailEditModeEpoch,
                              downLocalPos: event.localPosition,
                              downAt: now,
                              isSecondTap: matchesPrevTap,
                            );
                          } else {
                            _clearTailTipTapRecord();
                          }
                          _suppressNextTapUp = true;
                          applyPointerSelection(hit);
                        },
                        onPointerMove: (event) {
                          _lastMovedCanvasPointer = event.pointer;
                          final pendingTip =
                              _pendingTailTipTapPointers[event.pointer];
                          if (pendingTip != null &&
                              (event.localPosition - pendingTip.downLocalPos)
                                      .distance >
                                  10.0) {
                            _pendingTailTipTapPointers.remove(event.pointer);
                          }
                        },
                        onPointerUp: (event) {
                          final wasInvalidated = _invalidatedCanvasPointers
                              .contains(event.pointer);
                          final pendingTip =
                              _pendingTailTipTapPointers.remove(event.pointer);
                          final pointerCountBeforeUp =
                              _downCanvasPointers.length;
                          _downCanvasPointers.remove(event.pointer);
                          _invalidatedCanvasPointers.remove(event.pointer);
                          _pointerBindings.remove(event.pointer);
                          if (_lastMovedCanvasPointer == event.pointer) {
                            _lastMovedCanvasPointer = null;
                          }
                          if (_dragPointerId == event.pointer) {
                            _dragPointerId = null;
                          }
                          if (pendingTip != null &&
                              !wasInvalidated &&
                              _dragMode == null &&
                              pointerCountBeforeUp == 1 &&
                              (event.localPosition - pendingTip.downLocalPos)
                                      .distance <=
                                  10.0 &&
                              pendingTip.projectId == _activeProjectId &&
                              pendingTip.projectEpoch == _projectSessionEpoch &&
                              _page?.pageId == pendingTip.pageId &&
                              _bubble?.caption.bubbleId ==
                                  pendingTip.bubbleId &&
                              (_bubbleRemovalGeneration[pendingTip.bubbleId] ??
                                      0) ==
                                  pendingTip.delGen &&
                              pendingTip.selectionEpoch ==
                                  _selectionMutationEpoch &&
                              pendingTip.tailEditEpoch == _tailEditModeEpoch) {
                            final now = DateTime.now();
                            if (pendingTip.isSecondTap) {
                              if (!_isReadOnlyProtected &&
                                  now.difference(pendingTip.downAt) <
                                      const Duration(milliseconds: 340)) {
                                final liveBubble = _bubble;
                                if (liveBubble != null &&
                                    liveBubble.caption.bubbleId ==
                                        pendingTip.bubbleId) {
                                  _clearTailTipTapRecord();
                                  _replaceBubble(
                                    liveBubble.copyWith(
                                      tailTipOffsetX: null,
                                      tailTipOffsetY: null,
                                      tailBaseAngle: null,
                                      tailBend:
                                          TextStyleLimits.defaultTailBend,
                                      tailWidth:
                                          TextStyleLimits.defaultTailWidth,
                                      tailLength:
                                          TextStyleLimits.defaultTailLength,
                                      hasExplicitTailLength: false,
                                      hasExplicitTailBend: false,
                                      hasExplicitTailWidth: false,
                                    ),
                                    remember: true,
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    _quickFeedback('已双击重置尾巴为默认形态'),
                                  );
                                }
                              }
                            } else {
                              _lastCompletedTailTipTap = (
                                completedAt: now,
                                projectId: pendingTip.projectId,
                                projectEpoch: pendingTip.projectEpoch,
                                pageId: pendingTip.pageId,
                                bubbleId: pendingTip.bubbleId,
                                delGen: pendingTip.delGen,
                                selectionEpoch: pendingTip.selectionEpoch,
                                tailEditEpoch: pendingTip.tailEditEpoch,
                              );
                            }
                          }
                        },
                        onPointerCancel: (event) {
                          _pendingTailTipTapPointers.remove(event.pointer);
                          _downCanvasPointers.remove(event.pointer);
                          _invalidatedCanvasPointers.remove(event.pointer);
                          _pointerBindings.remove(event.pointer);
                          if (_lastMovedCanvasPointer == event.pointer) {
                            _lastMovedCanvasPointer = null;
                          }
                          // Cancel any active drag, tail-tip tap state, and
                          // invalidate any remaining held pointers until all release.
                          _cancelActiveDrag();
                        },
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          dragStartBehavior: DragStartBehavior.down,
                          onTapUp: (details) {
                            if (!_lastTapDownValid ||
                                _invalidatedCanvasPointers.isNotEmpty) {
                              _suppressNextTapUp = false;
                              return;
                            }
                            if (_suppressNextTapUp) {
                              _suppressNextTapUp = false;
                              return;
                            }
                            final pageLocal =
                                toPageLocal(details.localPosition);
                            if (isTailModeBodyShield(pageLocal)) {
                              return;
                            }
                            applyPointerSelection(interactionAt(pageLocal));
                          },
                          onPanStart: (details) {
                            // M9-03 (Round 11): Verify the EXACT moving pointer
                            // is the sole valid pressed pointer and matches the
                            // active gesture epoch, pageId, and target identity.
                            if (_downCanvasPointers.length != 1 ||
                                _invalidatedCanvasPointers.isNotEmpty) {
                              return;
                            }
                            final ptr = _lastMovedCanvasPointer ??
                                _downCanvasPointers.single;
                            if (_invalidatedCanvasPointers.contains(ptr)) {
                              return;
                            }
                            final binding = _pointerBindings[ptr];
                            if (binding == null ||
                                binding.epoch != _canvasGestureEpoch ||
                                binding.pageId != page.pageId) {
                              return;
                            }
                            _suppressNextTapUp = false;
                            _clearTailTipTapRecord();
                            _invalidateActiveSliderDrag();
                            final pageLocal =
                                toPageLocal(details.localPosition);
                            if (isTailModeBodyShield(pageLocal)) {
                              return;
                            }
                            final interaction = interactionAt(pageLocal);
                            if (interaction == null) return;
                            final panTargetId =
                                interaction.$1 == _CanvasSelection.bubble
                                    ? page.placements[interaction.$2].caption
                                        .bubbleId
                                    : page.placedImages[interaction.$2].id;
                            if (binding.targetType != interaction.$1 ||
                                binding.targetId != panTargetId) {
                              return;
                            }
                            _dragPointerId = ptr;
                            applyPointerSelection(
                              interaction,
                              beginDrag: true,
                            );
                            if (_isReadOnlyProtected) return;
                            _finishEdit();
                            _commandGroup =
                                'drag:${page.pageId}:$_selectedBubble:$_selectedImage';
                            _remember(currentPageOnly: true, label: '移动/调整对象');
                          },
                          onPanUpdate: (details) {
                            final mode = _dragMode;
                            // M9-03 (Round 11): Abort stale drag immediately if
                            // another/invalidated pointer moved, gesture epoch,
                            // page, object type (bubble vs image), or target ID
                            // changed mid-gesture!
                            if (mode != null &&
                                (_downCanvasPointers.length != 1 ||
                                    _invalidatedCanvasPointers.isNotEmpty ||
                                    _dragPointerId == null ||
                                    (_lastMovedCanvasPointer != null &&
                                        _lastMovedCanvasPointer !=
                                            _dragPointerId) ||
                                    _dragGestureEpoch != _canvasGestureEpoch ||
                                    _dragPageId != page.pageId ||
                                    _dragTargetType == null ||
                                    _canvasSelection == _CanvasSelection.none ||
                                    _canvasSelection != _dragTargetType ||
                                    (_canvasSelection ==
                                            _CanvasSelection.bubble &&
                                        _bubble?.caption.bubbleId !=
                                            _dragTargetId) ||
                                    (_canvasSelection ==
                                            _CanvasSelection.image &&
                                        _placedImage?.id != _dragTargetId))) {
                              _cancelActiveDrag();
                              return;
                            }
                            if (mode == null) {
                              // Round 12: Never let an invalidated/stale pointer
                              // (e.g. downed on a bubble deleted mid-gesture)
                              // fall through into zoomed canvas panning!
                              final panPtr = _lastMovedCanvasPointer ??
                                  (_downCanvasPointers.length == 1
                                      ? _downCanvasPointers.single
                                      : null);
                              final panBinding = panPtr == null
                                  ? null
                                  : _pointerBindings[panPtr];
                              if (_downCanvasPointers.length != 1 ||
                                  _invalidatedCanvasPointers.isNotEmpty ||
                                  panPtr == null ||
                                  _invalidatedCanvasPointers.contains(panPtr) ||
                                  panBinding == null ||
                                  !panBinding.startedOnEmptyCanvas ||
                                  panBinding.epoch != _canvasGestureEpoch ||
                                  panBinding.pageId != page.pageId) {
                                return;
                              }
                              final scale = _canvasTransformController.value
                                  .getMaxScaleOnAxis();
                              final contentW = math.max(box.maxWidth, width + 8.0);
                              final contentH = math.max(box.maxHeight, height + 8.0);
                              final canPan = scale > 1.001 ||
                                  contentW > box.maxWidth + 0.5 ||
                                  contentH > box.maxHeight + 0.5;
                              if (canPan) {
                                final m = _canvasTransformController.value
                                    .clone();
                                final minTx = math.min(
                                      0.0,
                                      box.maxWidth - contentW * scale,
                                    ) -
                                    60.0;
                                final maxTx = math.min(
                                  box.maxWidth * 0.45,
                                  math.max(
                                    60.0,
                                    (contentW * scale - box.maxWidth) * 0.5 +
                                        60.0,
                                  ),
                                );
                                final minTy = math.min(
                                      0.0,
                                      box.maxHeight - contentH * scale,
                                    ) -
                                    60.0;
                                final maxTy = math.min(
                                  box.maxHeight * 0.45,
                                  math.max(
                                    60.0,
                                    (contentH * scale - box.maxHeight) * 0.5 +
                                        60.0,
                                  ),
                                );
                                final nextTx =
                                    (m.storage[12] + details.delta.dx * scale)
                                        .clamp(minTx, maxTx)
                                        .toDouble();
                                final nextTy =
                                    (m.storage[13] + details.delta.dy * scale)
                                        .clamp(minTy, maxTy)
                                        .toDouble();
                                m.setTranslationRaw(
                                  nextTx,
                                  nextTy,
                                  m.storage[14],
                                );
                                _canvasTransformController.value = m;
                              }
                              return;
                            }
                            final dx = details.delta.dx / sx;
                            final dy = details.delta.dy / sy;
                            if (_canvasSelection == _CanvasSelection.image) {
                              final image = _placedImage;
                              if (image == null) return;
                              if (mode == _DragMode.rotate) {
                                final center = Offset(
                                  image.x + image.width / 2,
                                  image.y + image.height / 2,
                                );
                                final pageLocal =
                                    toPageLocal(details.localPosition);
                                final point = Offset(
                                  pageLocal.dx / sx,
                                  pageLocal.dy / sy,
                                );
                                final rawAngle = math.atan2(
                                      point.dy - center.dy,
                                      point.dx - center.dx,
                                    ) +
                                    math.pi / 2;
                                final normalizedAngle = rawAngle > math.pi
                                    ? rawAngle - 2 * math.pi
                                    : rawAngle;
                                _replacePlacedImageDuringDrag(
                                  image.copyWith(
                                    rotation: normalizedAngle,
                                  ),
                                );
                                return;
                              }
                              const minimum = 24.0;
                              var left = image.x;
                              var top = image.y;
                              var right = image.x + image.width;
                              var bottom = image.y + image.height;
                              switch (mode) {
                                case _DragMode.move:
                                  left = _safeClamp(
                                    left + dx,
                                    0,
                                    math.max(0.0, page.originalWidth - image.width),
                                  );
                                  top = _safeClamp(
                                    top + dy,
                                    0,
                                    math.max(0.0, page.originalHeight - image.height),
                                  );
                                  right = left + image.width;
                                  bottom = top + image.height;
                                case _DragMode.topLeft:
                                  left = _safeClamp(left + dx, 0, right - minimum);
                                  top = _safeClamp(top + dy, 0, bottom - minimum);
                                case _DragMode.top:
                                  top = _safeClamp(top + dy, 0, bottom - minimum);
                                case _DragMode.topRight:
                                  right = _safeClamp(
                                    right + dx,
                                    left + minimum,
                                    page.originalWidth.toDouble(),
                                  );
                                  top = _safeClamp(top + dy, 0, bottom - minimum);
                                case _DragMode.right:
                                  right = _safeClamp(
                                    right + dx,
                                    left + minimum,
                                    page.originalWidth.toDouble(),
                                  );
                                case _DragMode.bottomRight:
                                  right = _safeClamp(
                                    right + dx,
                                    left + minimum,
                                    page.originalWidth.toDouble(),
                                  );
                                  bottom = _safeClamp(
                                    bottom + dy,
                                    top + minimum,
                                    page.originalHeight.toDouble(),
                                  );
                                case _DragMode.bottom:
                                  bottom = _safeClamp(
                                    bottom + dy,
                                    top + minimum,
                                    page.originalHeight.toDouble(),
                                  );
                                case _DragMode.bottomLeft:
                                  left = _safeClamp(left + dx, 0, right - minimum);
                                  bottom = _safeClamp(
                                    bottom + dy,
                                    top + minimum,
                                    page.originalHeight.toDouble(),
                                  );
                                case _DragMode.left:
                                  left = _safeClamp(left + dx, 0, right - minimum);
                                case _DragMode.rotate:
                                  return;
                                case _DragMode.tailTip:
                                case _DragMode.tailBend:
                                case _DragMode.tailBase:
                                  return;
                              }
                              _replacePlacedImageDuringDrag(
                                image.copyWith(
                                  x: left,
                                  y: top,
                                  width: right - left,
                                  height: bottom - top,
                                ),
                              );
                              return;
                            }
                            final b = _bubble;
                            if (b == null) return;
                            final minWidth = math.min(
                              80.0,
                              page.originalWidth.toDouble(),
                            );
                            final minHeight = math.min(
                              56.0,
                              page.originalHeight.toDouble(),
                            );
                            var left = b.x;
                            var top = b.y;
                            var right = b.x + b.width;
                            var bottom = b.y + b.height;
                            switch (mode) {
                              case _DragMode.move:
                                left = _safeClamp(
                                  left + dx,
                                  0,
                                  math.max(0.0, page.originalWidth - b.width),
                                );
                                top = _safeClamp(
                                  top + dy,
                                  0,
                                  math.max(0.0, page.originalHeight - b.height),
                                );
                                right = left + b.width;
                                bottom = top + b.height;
                              case _DragMode.topLeft:
                                left = _safeClamp(left + dx, 0, right - minWidth);
                                top = _safeClamp(top + dy, 0, bottom - minHeight);
                              case _DragMode.top:
                                top = _safeClamp(top + dy, 0, bottom - minHeight);
                              case _DragMode.topRight:
                                right = _safeClamp(
                                  right + dx,
                                  left + minWidth,
                                  page.originalWidth.toDouble(),
                                );
                                top = _safeClamp(top + dy, 0, bottom - minHeight);
                              case _DragMode.right:
                                right = _safeClamp(
                                  right + dx,
                                  left + minWidth,
                                  page.originalWidth.toDouble(),
                                );
                              case _DragMode.bottomRight:
                                right = _safeClamp(
                                  right + dx,
                                  left + minWidth,
                                  page.originalWidth.toDouble(),
                                );
                                bottom = _safeClamp(
                                  bottom + dy,
                                  top + minHeight,
                                  page.originalHeight.toDouble(),
                                );
                              case _DragMode.bottom:
                                bottom = _safeClamp(
                                  bottom + dy,
                                  top + minHeight,
                                  page.originalHeight.toDouble(),
                                );
                              case _DragMode.bottomLeft:
                                left = _safeClamp(left + dx, 0, right - minWidth);
                                bottom = _safeClamp(
                                  bottom + dy,
                                  top + minHeight,
                                  page.originalHeight.toDouble(),
                                );
                              case _DragMode.left:
                                left = _safeClamp(left + dx, 0, right - minWidth);
                              case _DragMode.rotate:
                                return;
                              case _DragMode.tailTip:
                                final rect = Rect.fromLTWH(
                                  b.x,
                                  b.y,
                                  b.width,
                                  b.height,
                                );
                                final ctrl =
                                    bubbleTailControlGeometry(rect, b);
                                final pageLocal =
                                    toPageLocal(details.localPosition);
                                var pt = Offset(
                                  pageLocal.dx / sx,
                                  pageLocal.dy / sy,
                                );
                                final shortest = math.max(1.0, rect.shortestSide);
                                final minOutward =
                                    math.max(18.0, shortest * 0.09);
                                final fromCenter = pt - rect.center;
                                final rx = math.max(1.0, rect.width * 0.5);
                                final ry = math.max(1.0, rect.height * 0.5);
                                final normR = math.sqrt(
                                  (fromCenter.dx / rx) * (fromCenter.dx / rx) +
                                      (fromCenter.dy / ry) *
                                          (fromCenter.dy / ry),
                                );
                                // Never let the tail tip collapse inside the bubble body;
                                // project cleanly outward past the perimeter instead.
                                if (normR < 1.04) {
                                  final angle = b.tailBaseAngle ??
                                      (fromCenter.distance > 2.0
                                          ? math.atan2(
                                              fromCenter.dy / ry,
                                              fromCenter.dx / rx,
                                            )
                                          : ctrl.baseAngle);
                                  final edgePt = Offset(
                                    rect.center.dx + math.cos(angle) * rx,
                                    rect.center.dy + math.sin(angle) * ry,
                                  );
                                  final outN = Offset(
                                    math.cos(angle) / rx,
                                    math.sin(angle) / ry,
                                  );
                                  final outDir = outN.distance > 1e-5
                                      ? outN / outN.distance
                                      : ctrl.outwardNormal;
                                  pt = edgePt + outDir * minOutward;
                                }
                                if (HardwareKeyboard.instance.isShiftPressed) {
                                  final vec = pt - ctrl.baseEdgePoint;
                                  final dist = vec.distance;
                                  if (dist > 4.0) {
                                    const step = math.pi / 12; // 15° snap
                                    final snapped =
                                        (math.atan2(vec.dy, vec.dx) / step)
                                                .round() *
                                            step;
                                    pt = ctrl.baseEdgePoint +
                                        Offset(
                                          math.cos(snapped) * dist,
                                          math.sin(snapped) * dist,
                                        );
                                  }
                                }
                                final tipX = ((pt.dx - rect.center.dx) /
                                        math.max(1.0, rect.width))
                                    .clamp(
                                  -TextStyleLimits.maxTailTipOffset,
                                  TextStyleLimits.maxTailTipOffset,
                                );
                                final tipY = ((pt.dy - rect.center.dy) /
                                        math.max(1.0, rect.height))
                                    .clamp(
                                  -TextStyleLimits.maxTailTipOffset,
                                  TextStyleLimits.maxTailTipOffset,
                                );
                                final quadrant = tipX >= 0
                                    ? (tipY >= 0
                                        ? TailDirection.downRight
                                        : TailDirection.upRight)
                                    : (tipY >= 0
                                        ? TailDirection.downLeft
                                        : TailDirection.upLeft);
                                final nominalReach =
                                    math.max(18.0, shortest * 0.25);
                                final syncedLen =
                                    ((pt - ctrl.baseEdgePoint).distance /
                                            nominalReach)
                                        .clamp(
                                  TextStyleLimits.minTailLength,
                                  TextStyleLimits.maxTailLength,
                                );
                                _replaceBubbleDuringDrag(
                                  b.copyWith(
                                    tailTipOffsetX: tipX,
                                    tailTipOffsetY: tipY,
                                    tailDirection: quadrant,
                                    tailLength: syncedLen,
                                    hasExplicitTailLength: true,
                                  ),
                                );
                                return;
                              case _DragMode.tailBend:
                                final rect = Rect.fromLTWH(
                                  b.x,
                                  b.y,
                                  b.width,
                                  b.height,
                                );
                                final ctrl = bubbleTailControlGeometry(rect, b);
                                final pageLocal =
                                    toPageLocal(details.localPosition);
                                final pt = Offset(
                                  pageLocal.dx / sx,
                                  pageLocal.dy / sy,
                                );
                                final tipX = b.hasCustomTailTip
                                    ? b.tailTipOffsetX!
                                    : ((ctrl.tip.dx - rect.center.dx) /
                                            math.max(1.0, rect.width))
                                        .clamp(
                                        -TextStyleLimits.maxTailTipOffset,
                                        TextStyleLimits.maxTailTipOffset,
                                      );
                                final tipY = b.hasCustomTailTip
                                    ? b.tailTipOffsetY!
                                    : ((ctrl.tip.dy - rect.center.dy) /
                                            math.max(1.0, rect.height))
                                        .clamp(
                                        -TextStyleLimits.maxTailTipOffset,
                                        TextStyleLimits.maxTailTipOffset,
                                      );
                                final vec = ctrl.tip - ctrl.baseEdgePoint;
                                final spineLen = math.max(12.0, vec.distance);
                                final unit = vec / spineLen;
                                final perp = Offset(-unit.dy, unit.dx);
                                final mid =
                                    Offset.lerp(ctrl.baseEdgePoint, ctrl.tip, 0.5)!;
                                final signedDist = (pt - mid).dx * perp.dx +
                                    (pt - mid).dy * perp.dy;
                                final bendDamp = (spineLen /
                                        math.max(
                                          1.0,
                                          ctrl.halfBaseWidth * 2.1,
                                        ))
                                    .clamp(0.18, 1.0);
                                var nextBend = (signedDist /
                                        math.max(
                                          12.0,
                                          spineLen * 0.275 * bendDamp,
                                        ))
                                    .clamp(
                                  TextStyleLimits.minTailBend,
                                  TextStyleLimits.maxTailBend,
                                );
                                if (nextBend.abs() < 0.045) nextBend = 0.0;
                                _replaceBubbleDuringDrag(
                                  b.copyWith(
                                    tailTipOffsetX: tipX,
                                    tailTipOffsetY: tipY,
                                    tailBend: nextBend,
                                    hasExplicitTailBend: true,
                                  ),
                                );
                                return;
                              case _DragMode.tailBase:
                                final rect = Rect.fromLTWH(
                                  b.x,
                                  b.y,
                                  b.width,
                                  b.height,
                                );
                                final ctrl = bubbleTailControlGeometry(rect, b);
                                final pageLocal =
                                    toPageLocal(details.localPosition);
                                final pt = Offset(
                                  pageLocal.dx / sx,
                                  pageLocal.dy / sy,
                                );
                                final tipX = b.hasCustomTailTip
                                    ? b.tailTipOffsetX!
                                    : ((ctrl.tip.dx - rect.center.dx) /
                                            math.max(1.0, rect.width))
                                        .clamp(
                                        -TextStyleLimits.maxTailTipOffset,
                                        TextStyleLimits.maxTailTipOffset,
                                      );
                                final tipY = b.hasCustomTailTip
                                    ? b.tailTipOffsetY!
                                    : ((ctrl.tip.dy - rect.center.dy) /
                                            math.max(1.0, rect.height))
                                        .clamp(
                                        -TextStyleLimits.maxTailTipOffset,
                                        TextStyleLimits.maxTailTipOffset,
                                      );
                                final angle = math.atan2(
                                  (pt.dy - rect.center.dy) /
                                      math.max(1.0, rect.height / 2),
                                  (pt.dx - rect.center.dx) /
                                      math.max(1.0, rect.width / 2),
                                );
                                _replaceBubbleDuringDrag(
                                  b.copyWith(
                                    tailTipOffsetX: tipX,
                                    tailTipOffsetY: tipY,
                                    tailBaseAngle: angle,
                                  ),
                                );
                                return;
                            }
                            _replaceBubbleDuringDrag(
                              b.copyWith(
                                x: left,
                                y: top,
                                width: right - left,
                                height: bottom - top,
                              ),
                            );
                          },
                          onPanEnd: (_) {
                            _finishEdit();
                            _cancelActiveDrag();
                            updateCanvasCursor();
                          },
                          onPanCancel: () {
                            if (_dragMode != null || _dragPointerId != null) {
                              _finishEdit();
                              _cancelActiveDrag();
                              updateCanvasCursor();
                            }
                          },
                          child: Center(
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                        color: AppColors.ink, width: 2),
                                    color: Colors.white,
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.all(2),
                                    child: SizedBox(
                                      width: width,
                                      height: height,
                                      child: Stack(
                                        fit: StackFit.expand,
                                        clipBehavior: Clip.none,
                                        children: [
                                          RepaintBoundary(
                                            child: ValueListenableBuilder<int>(
                                              valueListenable:
                                                  _sourceImageRevision,
                                              builder: (context, _, __) {
                                                final bgRaster =
                                                    _activeSourcePageId ==
                                                                page.pageId &&
                                                            _activeSourceImage !=
                                                                null
                                                        ? _activeSourceImage!
                                                        : page.image;
                                                return RawImage(
                                                  image: bgRaster,
                                                  fit: BoxFit.fill,
                                                  filterQuality:
                                                      FilterQuality.medium,
                                                );
                                              },
                                            ),
                                          ),
                                          ManagedPagePaint(
                                            key: ValueKey(page.pageId),
                                            staticSliceRepaint:
                                                _staticSliceRevision,
                                            painter: PagePainter(
                                              page: page,
                                              paintBackground: false,
                                              sourceImage: null,
                                              showBubbles: _showRendered,
                                              tailEditMode: _isTailEditActive,
                                              repaint: _canvasRevision,
                                              selectedIndex: !_showRendered ||
                                                      !_selectionVisible ||
                                                      _canvasSelection !=
                                                          _CanvasSelection
                                                              .bubble ||
                                                      page.placements.isEmpty
                                                  ? null
                                                  : _selectedBubble,
                                              selectedImageIndex:
                                                  !_showRendered ||
                                                          !_selectionVisible ||
                                                          _canvasSelection !=
                                                              _CanvasSelection
                                                                  .image ||
                                                          page.placedImages
                                                              .isEmpty
                                                      ? null
                                                      : _selectedImage,
                                            ),
                                          ),
                                          ValueListenableBuilder<int>(
                                            valueListenable:
                                                _sourceImageRevision,
                                            builder: (context, _, __) {
                                              if (_loadingSourcePageId !=
                                                  page.pageId) {
                                                return const SizedBox.shrink();
                                              }
                                              return Positioned(
                                                top: 10,
                                                right: 10,
                                                child: DecoratedBox(
                                                  decoration: BoxDecoration(
                                                    color: Colors.black
                                                        .withOpacity(.72),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            6),
                                                  ),
                                                  child: Padding(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 9,
                                                      vertical: 6,
                                                    ),
                                                    child: Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        const SizedBox(
                                                          width: 13,
                                                          height: 13,
                                                          child:
                                                              RepaintBoundary(
                                                            child:
                                                                CircularProgressIndicator(
                                                              strokeWidth: 2,
                                                              color:
                                                                  Colors.white,
                                                            ),
                                                          ),
                                                        ),
                                                        const SizedBox(
                                                            width: 7),
                                                        LText(
                                                          '正在加载高清原图',
                                                          style:
                                                              const TextStyle(
                                                            color: Colors.white,
                                                            fontSize: 11,
                                                            fontWeight:
                                                                FontWeight.w700,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              );
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Container(
            height: compact ? 48 : 54,
            padding: EdgeInsets.symmetric(horizontal: compact ? 2 : 14),
            color: AppColors.panel,
            child: Row(
              children: [
                IconButton(
                  onPressed: () => _stepCanvasZoom(-0.1),
                  icon: const Icon(Icons.remove),
                ),
                ValueListenableBuilder<Matrix4>(
                  valueListenable: _canvasTransformController,
                  builder: (context, matrix, _) {
                    final pct = (matrix.getMaxScaleOnAxis() * 100).round();
                    return LText(
                      '$pct%',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    );
                  },
                ),
                IconButton(
                  onPressed: () => _stepCanvasZoom(0.1),
                  icon: const Icon(Icons.add),
                ),
                if (!compact) const SizedBox(width: 8),
                if (!compact)
                  OutlinedButton.icon(
                    onPressed: () {
                      _canvasTransformController.value = Matrix4.identity();
                    },
                    icon: const Icon(Icons.fit_screen, size: 17),
                    label: LText('适应画布'),
                  ),
                const Spacer(),
                LText(
                  '${_selectedPage + 1} / ${_pages.length}',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const Spacer(),
                if (compact)
                  IconButton(
                    onPressed: _showScriptEditor,
                    tooltip: tr('匹配字幕'),
                    icon: const Icon(Icons.description_outlined, size: 19),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: _showScriptEditor,
                    icon: const Icon(Icons.description_outlined, size: 18),
                    label: LText('匹配字幕'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _inspector({
    bool compact = false,
    ScrollController? controller,
    VoidCallback? onClose,
    bool allowClose = true,
  }) {
    final selectedBubble =
        _canvasSelection == _CanvasSelection.bubble ? _bubble : null;
    final page = _page;
    final fallbackBubble =
        page != null && page.placements.isNotEmpty ? _bubble : null;
    final emptyView = ColoredBox(
      color: AppColors.panel,
      child: Center(
        child: SingleChildScrollView(
          controller: selectedBubble == null ? controller : null,
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: AppColors.blush,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(
                    Icons.chat_bubble_outline,
                    color: AppColors.pink,
                    size: 28,
                  ),
                ),
                const SizedBox(height: 16),
                LText(
                  '点击画布对象开始编辑',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                LText(
                  _page?.name ?? '请先添加图片',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 10),
                LText(
                  '原图里已经存在的文字属于图片像素，不能直接编辑。你可以匹配字幕，也可以先添加一个空白气泡。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.muted,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _showScriptEditor,
                    icon: const Icon(Icons.description_outlined),
                    label: LText('为图片匹配字幕'),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    onPressed: _page == null ? null : _addBubble,
                    icon: const Icon(Icons.add_comment_outlined),
                    label: LText('添加空白气泡'),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _page == null ? null : _addPlainText,
                    icon: const Icon(Icons.text_fields),
                    label: LText('添加文字'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (fallbackBubble == null || (controller != null && selectedBubble == null)) {
      return emptyView;
    }
    final bubble = selectedBubble ?? fallbackBubble;
    final isPlainText = bubble.shape == BubbleShape.plainText;
    final allSectionsExpanded = _secBubbleOpen &&
        _secTypographyOpen &&
        _secTailOpen &&
        _secAppearanceOpen;

    void toggleInspectorUi(VoidCallback fn) {
      fn();
      _inspectorUiRevision.value++;
    }

    Widget accordionCard({
      required Key key,
      required IconData icon,
      Color iconColor = AppColors.pink,
      required String title,
      String? summary,
      Widget? summaryTrailing,
      required bool expanded,
      required VoidCallback onToggle,
      required WidgetBuilder childBuilder,
    }) =>
        AnimatedAccordionCard(
          key: key,
          icon: icon,
          iconColor: iconColor,
          title: LText(
            title,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          summary: summary,
          summaryTrailing: summaryTrailing,
          expanded: expanded,
          onToggle: onToggle,
          childBuilder: childBuilder,
        );

    final customStyle = bubble.shape == BubbleShape.custom
        ? CustomBubbleLibrary.instance.styleFor(bubble.customBubbleStyleId)
        : null;
    final bubbleSummary = bubble.shape == BubbleShape.custom
        ? (customStyle?.name ?? '自定义气泡')
        : bcsShapeName(bubble.shape);
    final fontSummary = bubble.fontDisplayName ??
        FontLibrary.instance.recordFor(bubble.fontFamily)?.displayName ??
        bubble.fontFamily;
    final sizeModeSummary = bubble.textSizeMode == TextSizeMode.fit
        ? '自动'
        : '${bubble.fontSize.round()}px';
    final resolvedTailForSummary = effectiveTailStyle(
      bubble.shape,
      bubble.tailStyle,
      customStyle: customStyle,
    );
    final effTailLength = effectiveTailLengthFor(
      bubble,
      customStyle: customStyle,
    );
    final effTailBend = effectiveTailBendFor(
      bubble,
      customStyle: customStyle,
    );
    final effTailWidth = effectiveTailWidthFor(
      bubble,
      customStyle: customStyle,
    );
    final tailSummary = switch (resolvedTailForSummary) {
      TailStyle.none => '无尾',
      TailStyle.curved => '弯尾 · ${effTailLength.toStringAsFixed(1)}x',
      TailStyle.sharp => '尖尾 · ${effTailLength.toStringAsFixed(1)}x',
      TailStyle.wavy => '波浪 · ${effTailLength.toStringAsFixed(1)}x',
      TailStyle.electric => '闪电 · ${effTailLength.toStringAsFixed(1)}x',
      TailStyle.thought => '圆珠 · ${effTailLength.toStringAsFixed(1)}x',
      TailStyle.custom => () {
          final ctId = effectiveCustomTailStyleId(
            bubble,
            customStyle: customStyle,
          );
          final ct = CustomTailLibrary.instance.styleFor(ctId);
          return '${ct?.name ?? '自定义尾'} · ${effTailLength.toStringAsFixed(1)}x';
        }(),
      TailStyle.auto => '默认 · ${effTailLength.toStringAsFixed(1)}x',
    };
    final appearanceSummary =
        '边框 ${bubble.strokeWidth.toStringAsFixed(bubble.strokeWidth % 1 == 0 ? 0 : 1)} · 底色 ${(bubble.fillOpacity * 100).round()}%';

    final bubbleView = ColoredBox(
      color: AppColors.panel,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: LText(
                    isPlainText ? '文字属性' : '气泡属性',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (!isPlainText)
                  Tooltip(
                    message: tr(
                      allSectionsExpanded ? '折叠全部分区' : '展开全部分区',
                    ),
                    child: IconButton(
                      key: const ValueKey('inspector-toggle-all-sections'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => toggleInspectorUi(() {
                        final next = !allSectionsExpanded;
                        _secBubbleOpen = next;
                        _secTypographyOpen = next;
                        _secTailOpen = next;
                        _secAppearanceOpen = next;
                      }),
                      icon: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        transitionBuilder: (child, anim) => ScaleTransition(
                          scale: anim,
                          child: FadeTransition(opacity: anim, child: child),
                        ),
                        child: Icon(
                          allSectionsExpanded
                              ? Icons.unfold_less
                              : Icons.unfold_more,
                          key: ValueKey<bool>(allSectionsExpanded),
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  onPressed: _resetCurrentPageLayout,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: LText('重置'),
                ),
                if (allowClose)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: onClose ??
                        () => setState(() => _inspectorVisible = false),
                    tooltip: tr('关闭属性面板'),
                    icon: const Icon(Icons.close, size: 18),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              controller: controller,
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LText(
                      switch (bubble.shape) {
                        BubbleShape.ellipse => '对话气泡 · 经典椭圆与四向弯尾（日常对白）',
                        BubbleShape.thought => '心理气泡 · 蓬松云团与弧线圆珠尾（脑内思考/吐槽）',
                        BubbleShape.softGlow => '柔雾气泡 · 纯净无框羽化柔光（回忆/深情/梦境）',
                        BubbleShape.whisper => '耳语气泡 · 清晰细虚线与柔和弯尾（悄悄话/虚弱）',
                        BubbleShape.wavy => '颤抖气泡 · 舒展大波浪轮廓与颤尾（害怕/哭腔/结巴）',
                        BubbleShape.shout => '惊喊气泡 · 紧绷爆发尖刺与利落尖尾（大喊/怒吼）',
                        BubbleShape.flash => '闪光气泡 · 高密度日漫海胆放射针（瞬间震惊/顿悟）',
                        BubbleShape.gloom => '暗黑气泡 · 纯黑反白压迫框与外白描边（杀气/黑化/绝望）',
                        BubbleShape.electric => '电波气泡 · 切角通讯框与闪电折线尾（电话/广播/系统）',
                        BubbleShape.rounded => '旁白框 · 纯黑直角框，无尾巴（解说/转场）',
                        BubbleShape.plainText => '纯文字 · 无底色、无边框、无尾巴（拟声词/贴字）',
                        BubbleShape.custom => () {
                            if (customStyle == null) {
                              return '自定义气泡 · 请在下方选择或导入自定义样式';
                            }
                            final mode = customStyle.scaleMode ==
                                    CustomBubbleScaleMode.nineSlice
                                ? '九宫格'
                                : '拉伸';
                            final guide = customStyle.effectiveUsageGuide;
                            return guide.isEmpty
                                ? '自定义气泡 · ${customStyle.name}（$mode）'
                                : '自定义气泡 · ${customStyle.name}（$mode）— $guide';
                          }(),
                      },
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      )),
                  if (!compact) ...[
                    const SizedBox(height: 6),
                    LText(
                      '文本内容',
                      style:
                          TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                  ],
                  BubbleTextEditor(
                    key: const ValueKey('bubble-text-editor'),
                    editorId: '${page!.pageId}-${bubble.caption.bubbleId}',
                    text: bubble.caption.text,
                    compact: compact,
                    onTap: () {},
                    onUndo: _undo,
                    onRedo: _redo,
                    onCommit: _finishEdit,
                    onChanged: (value) => _editText(_bubble ?? bubble, value),
                  ),
                  const SizedBox(height: 10),
                  accordionCard(
                    key: const ValueKey('inspector-section-bubble'),
                    icon: Icons.chat_bubble_outline,
                    title: '气泡样式',
                    summary: bubbleSummary,
                    expanded: _secBubbleOpen,
                    onToggle: () =>
                        toggleInspectorUi(() => _secBubbleOpen = !_secBubbleOpen),
                    childBuilder: (context) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (!isPlainText) ...[
                          Row(
                            children: [
                              const Spacer(),
                              InkWell(
                                onTap: () => _applyMoodPreset(_bubble ?? bubble),
                                borderRadius: BorderRadius.circular(6),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.auto_awesome,
                                        size: 13,
                                        color: AppColors.pink,
                                      ),
                                      const SizedBox(width: 3),
                                      LText(
                                        '配推荐字体',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.pink,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                        ],
              LayoutBuilder(
                builder: (context, constraints) {
                  const orderedShapes = [
                    BubbleShape.ellipse,
                    BubbleShape.thought,
                    BubbleShape.softGlow,
                    BubbleShape.whisper,
                    BubbleShape.wavy,
                    BubbleShape.shout,
                    BubbleShape.flash,
                    BubbleShape.gloom,
                    BubbleShape.electric,
                    BubbleShape.rounded,
                    BubbleShape.plainText,
                  ];
                  final columns =
                      compact || constraints.maxWidth < 252 ? 3 : 4;
                  const gap = 6.0;
                  final cellWidth = math.max(
                    44.0,
                    (constraints.maxWidth - gap * (columns - 1)) / columns,
                  );
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final shape in orderedShapes)
                        SizedBox(
                          width: cellWidth,
                          child: _shapeButton(shape, bubble, compact: compact),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 10),
              ValueListenableBuilder<int>(
                valueListenable: CustomBubbleLibrary.instance.revision,
                builder: (context, _, __) {
                  final customStyles = CustomBubbleLibrary.instance.styles;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                              child: LText(
                                customStyles.isEmpty
                                    ? '气泡组合（框 + 尾巴 / 纯气泡框）'
                                    : '气泡组合（${customStyles.length} 款）',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.muted,
                                ),
                              ),
                            ),
                            if (bubble.shape != BubbleShape.plainText)
                              TextButton.icon(
                                key: const ValueKey('save-current-bubble-combo'),
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                ),
                                onPressed: () =>
                                    _saveCurrentBubbleAsCombo(_bubble ?? bubble),
                                icon: const Icon(
                                  Icons.bookmark_add_outlined,
                                  size: 13.5,
                                ),
                                label: LText(
                                  '存为常用组合',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.tonalIcon(
                                key: const ValueKey('open-custom-bubble-manager'),
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                ),
                                onPressed: () async {
                                  final pin = _pinCurrentBubbleTarget();
                                  final picked =
                                      await showCustomBubbleManagerDialog(
                                    context,
                                    activeStyleId: bubble.customBubbleStyleId,
                                  );
                                  if (picked == null || !mounted || pin == null) {
                                    return;
                                  }
                                  await _applyCustomBubbleCombo(
                                    picked,
                                    pinnedTarget: pin,
                                  );
                                },
                                icon: const Icon(
                                  Icons.auto_awesome_mosaic_outlined,
                                  size: 15,
                                ),
                                label: LText(
                                  '气泡组合工作室',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Tooltip(
                              message: tr('直接新建气泡组合（框+尾巴 / 纯气泡框）'),
                              child: OutlinedButton(
                                key: const ValueKey('open-bubble-frame-editor'),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  minimumSize: const Size(38, 34),
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 8),
                                ),
                                onPressed: () async {
                                  final pin = _pinCurrentBubbleTarget();
                                  final created =
                                      await showBubbleFrameEditorDialog(context);
                                  if (created == null || !mounted || pin == null) {
                                    return;
                                  }
                                  await _applyCustomBubbleCombo(
                                    created,
                                    pinnedTarget: pin,
                                  );
                                },
                                child: const Icon(Icons.draw_outlined, size: 15),
                              ),
                            ),
                          const SizedBox(width: 6),
                          Tooltip(
                            message: tr('设置 AI 允许使用的气泡白名单'),
                            child: OutlinedButton(
                              key: const ValueKey('open-ai-bubble-policy'),
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                minimumSize: const Size(38, 34),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                              ),
                              onPressed: _openAiBubblePolicy,
                              child: const Icon(Icons.checklist_rtl, size: 15),
                            ),
                          ),
                        ],
                      ),
                      if (customStyles.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final style in customStyles)
                                _customBubbleChip(style, bubble,
                                    compact: compact),
                            ],
                          ),
                        ),
                    ],
                  );
                },
              ),
                      ],
                    ),
                  ),
                  if (!isPlainText)
                    accordionCard(
                      key: const ValueKey('inspector-section-tail'),
                      icon: Icons.near_me_outlined,
                      iconColor: const Color(0xff0284c7),
                      title: '尾巴设置',
                      summary: tailSummary,
                      expanded: _secTailOpen,
                      onToggle: () =>
                          toggleInspectorUi(() => _secTailOpen = !_secTailOpen),
                      childBuilder: (context) {
                          final resolvedTail = resolvedTailForSummary;
                          final hasVisibleTail = resolvedTail != TailStyle.none;
                          final hasTailChanges =
                              bubble.tailStyle != TailStyle.auto ||
                                  bubble.customTailStyleId != null ||
                                  (bubble.tailLength -
                                              TextStyleLimits.defaultTailLength)
                                          .abs() >
                                      0.001 ||
                                  bubble.hasCustomTailGeometry;
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      customStyle != null
                                          ? '组合默认：${customStyle.comboSummaryLabel(customTailName: CustomTailLibrary.instance.styleFor(customStyle.defaultCustomTailStyleId)?.name)}'
                                          : '当前格尾巴样式与指向',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: AppColors.muted,
                                      ),
                                    ),
                                  ),
                                  Tooltip(
                                    message: tr(
                                        '连接外部 AI Agent (MCP) 自动导入并微调气泡与尾巴'),
                                    child: IconButton(
                                      key: const ValueKey(
                                        'tail-open-mcp-dialog',
                                      ),
                                      visualDensity: VisualDensity.compact,
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 28,
                                        minHeight: 28,
                                      ),
                                      onPressed: () => showAgentActivityDialog(
                                        context,
                                        onUndo:
                                            _undoStack.isEmpty ? null : _undo,
                                        onOpenSettings: _showSettings,
                                      ),
                                      icon: const Icon(
                                        Icons.smart_toy_outlined,
                                        size: 16,
                                        color: AppColors.pink,
                                      ),
                                    ),
                                  ),
                                  if (hasTailChanges)
                                    TextButton(
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                        ),
                                      ),
                                      onPressed: () {
                                        final current = _bubble ?? bubble;
                                        _replaceBubble(
                                          current.copyWith(
                                            tailStyle: TailStyle.auto,
                                            customTailStyleId: null,
                                            tailLength:
                                                TextStyleLimits.defaultTailLength,
                                            tailTipOffsetX: null,
                                            tailTipOffsetY: null,
                                            tailBaseAngle: null,
                                            tailBend:
                                                TextStyleLimits.defaultTailBend,
                                            tailWidth:
                                                TextStyleLimits.defaultTailWidth,
                                            hasExplicitTailLength: false,
                                            hasExplicitTailBend: false,
                                            hasExplicitTailWidth: false,
                                          ),
                                          remember: true,
                                        );
                                      },
                                      child: LText(
                                        '恢复默认',
                                        style: const TextStyle(fontSize: 11),
                                      ),
                                    ),
                                ],
                              ),
                          if (hasVisibleTail) ...[
                            const SizedBox(height: 6),
                            SizedBox(
                              width: double.infinity,
                              child: _isTailEditActive
                                  ? FilledButton.icon(
                                      key: const ValueKey(
                                        'toggle-tail-edit-mode',
                                      ),
                                      style: FilledButton.styleFrom(
                                        backgroundColor:
                                            const Color(0xff0284c7),
                                        foregroundColor: Colors.white,
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 8,
                                        ),
                                      ),
                                      onPressed: () => _setTailEditMode(false),
                                      icon: const Icon(
                                        Icons.check_circle_outline,
                                        size: 16,
                                      ),
                                      label: LText(
                                        '正在画布调尾巴 · 点击切回调框 (Esc)',
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    )
                                  : FilledButton.tonalIcon(
                                      key: const ValueKey(
                                        'toggle-tail-edit-mode',
                                      ),
                                      style: FilledButton.styleFrom(
                                        backgroundColor:
                                            const Color(0xffe0f2fe),
                                        foregroundColor:
                                            const Color(0xff0369a1),
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 8,
                                        ),
                                      ),
                                      onPressed: () => _setTailEditMode(true),
                                      icon: const Icon(
                                        Icons.near_me_outlined,
                                        size: 16,
                                      ),
                                      label: LText(
                                        '开启画布调尾巴（与调框分离防误触）',
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                            ),
                            SmoothCollapse(
                              expanded: _isTailEditActive,
                              child: Padding(
                                padding: const EdgeInsets.only(top: 5),
                                child: Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xfff0f9ff),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: const Color(0xffbae6fd),
                                    ),
                                  ),
                                  child: const Text(
                                    '已锁定气泡框：青菱形拖尾尖(360°) · 橙点掰弯 · 边点滑根 · 双击尾尖重置',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Color(0xff0369a1),
                                      fontWeight: FontWeight.w400,
                                      fontVariations: [
                                        FontVariation('wght', 600),
                                      ],
                                      height: 1.35,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final item in const [
                                (TailStyle.auto, '默认'),
                                (TailStyle.none, '无尾'),
                                (TailStyle.curved, '弯尾'),
                                (TailStyle.sharp, '尖尾'),
                                (TailStyle.wavy, '波浪'),
                                (TailStyle.electric, '闪电'),
                                (TailStyle.thought, '圆珠'),
                              ])
                                _tailStyleChip(item.$1, item.$2, bubble),
                            ],
                          ),
                          const SizedBox(height: 8),
                          ValueListenableBuilder<int>(
                            valueListenable: CustomTailLibrary.instance.revision,
                            builder: (context, _, __) {
                              final customTails =
                                  CustomTailLibrary.instance.styles;
                              final activeCustomTail =
                                  bubble.tailStyle == TailStyle.custom
                                      ? CustomTailLibrary.instance
                                          .styleFor(bubble.customTailStyleId)
                                      : null;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: FilledButton.tonalIcon(
                                          key: const ValueKey(
                                            'import-tail-image-quick',
                                          ),
                                          style: FilledButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 6,
                                            ),
                                          ),
                                          onPressed: () async {
                                            final pin = _pinCurrentBubbleTarget();
                                            final messenger =
                                                ScaffoldMessenger.of(context);
                                            final saved =
                                                await showImportCustomTailImageFlow(
                                              context,
                                            );
                                            if (saved == null || !mounted) {
                                              return;
                                            }
                                            if (pin == null) return;
                                            final current =
                                                _resolvePinnedBubbleTarget(pin);
                                            if (current == null || !mounted) {
                                              return;
                                            }
                                            _replaceBubble(
                                              current.copyWith(
                                                tailStyle: TailStyle.custom,
                                                customTailStyleId: saved.id,
                                              ),
                                              remember: true,
                                            );
                                            messenger.showSnackBar(
                                              _quickFeedback(
                                                '已导入并应用图片尾巴「${saved.name}」',
                                              ),
                                            );
                                          },
                                          icon: const Icon(
                                            Icons.add_photo_alternate_outlined,
                                            size: 14,
                                          ),
                                          label: LText(
                                            '导入图片尾巴',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: FilledButton.tonalIcon(
                                          key: const ValueKey(
                                            'open-tail-editor',
                                          ),
                                          style: FilledButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 6,
                                            ),
                                          ),
                                          onPressed: () async {
                                            final pin = _pinCurrentBubbleTarget();
                                            final saved = activeCustomTail !=
                                                        null &&
                                                    activeCustomTail.isImage
                                                ? await showEditCustomTailImageDialog(
                                                    context,
                                                    activeCustomTail,
                                                  )
                                                : await showTailEditorDialog(
                                                    context,
                                                    existing: activeCustomTail,
                                                  );
                                            if (saved == null || !mounted) {
                                              return;
                                            }
                                            await CustomTailLibrary.instance
                                                .ensureDecoded(saved);
                                            if (pin == null) return;
                                            final current =
                                                _resolvePinnedBubbleTarget(pin);
                                            if (current == null || !mounted) {
                                              return;
                                            }
                                            _replaceBubble(
                                              current.copyWith(
                                                tailStyle: TailStyle.custom,
                                                customTailStyleId: saved.id,
                                              ),
                                              remember: true,
                                            );
                                          },
                                          icon: const Icon(
                                            Icons.gesture_rounded,
                                            size: 14,
                                          ),
                                          label: LText(
                                            activeCustomTail == null
                                                ? '自绘尾巴'
                                                : '编辑当前尾巴',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: OutlinedButton.icon(
                                          key: const ValueKey(
                                            'open-custom-tail-manager',
                                          ),
                                          style: OutlinedButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 6,
                                            ),
                                          ),
                                          onPressed: () async {
                                            final pin = _pinCurrentBubbleTarget();
                                            final picked =
                                                await showCustomTailManagerDialog(
                                              context,
                                              activeTailId:
                                                  bubble.customTailStyleId,
                                            );
                                            if (picked == null || !mounted) {
                                              return;
                                            }
                                            await CustomTailLibrary.instance
                                                .ensureDecoded(picked);
                                            if (pin == null) return;
                                            final current =
                                                _resolvePinnedBubbleTarget(pin);
                                            if (current == null || !mounted) {
                                              return;
                                            }
                                            _replaceBubble(
                                              current.copyWith(
                                                tailStyle: TailStyle.custom,
                                                customTailStyleId: picked.id,
                                              ),
                                              remember: true,
                                            );
                                          },
                                          icon: const Icon(
                                            Icons.collections_bookmark_outlined,
                                            size: 14,
                                          ),
                                          label: LText(
                                            customTails.isEmpty
                                                ? '尾巴库'
                                                : '尾巴库(${customTails.length})',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: OutlinedButton.icon(
                                          key: const ValueKey(
                                            'import-tail-pack-quick',
                                          ),
                                          style: OutlinedButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 6,
                                            ),
                                          ),
                                          onPressed: () async {
                                            final pin = _pinCurrentBubbleTarget();
                                            final messenger =
                                                ScaffoldMessenger.of(context);
                                            try {
                                              final imported =
                                                  await showImportCustomTailPackFlow(
                                                context,
                                              );
                                              if (imported == null ||
                                                  imported.isEmpty ||
                                                  !mounted) {
                                                return;
                                              }
                                              final first = imported.first;
                                              await CustomTailLibrary.instance
                                                  .ensureDecoded(first);
                                              final current = pin == null
                                                  ? null
                                                  : _resolvePinnedBubbleTarget(
                                                      pin,
                                                      notifyOnDrift: false,
                                                    );
                                              if (current != null && mounted) {
                                                _replaceBubble(
                                                  current.copyWith(
                                                    tailStyle: TailStyle.custom,
                                                    customTailStyleId: first.id,
                                                  ),
                                                  remember: true,
                                                );
                                              }
                                              if (mounted) {
                                                messenger.showSnackBar(
                                                  _quickFeedback(
                                                    current != null
                                                        ? '已导入 ${imported.length} 款尾巴并应用「${first.name}」'
                                                        : '已导入 ${imported.length} 款尾巴到尾巴库',
                                                  ),
                                                );
                                              }
                                            } catch (error) {
                                              if (mounted) {
                                                messenger.showSnackBar(
                                                  _quickFeedback(
                                                    '导入尾巴分享包失败：$error',
                                                  ),
                                                );
                                              }
                                            }
                                          },
                                          icon: const Icon(
                                            Icons.file_upload_outlined,
                                            size: 14,
                                          ),
                                          label: LText(
                                            '导入尾巴包',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (customTails.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 6),
                                      child: Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        children: [
                                          for (final ct in customTails)
                                            _customTailStyleChip(ct, bubble),
                                        ],
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                          if (hasVisibleTail) ...[
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: LText(
                                    bubble.hasCustomTailTip
                                        ? '一键快指（当前为画布自由尾）'
                                        : '指向方向（快速定位）',
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                for (final item in const [
                                  (Icons.south_west, TailDirection.downLeft, '左下'),
                                  (Icons.north_west, TailDirection.upLeft, '左上'),
                                  (Icons.north_east, TailDirection.upRight, '右上'),
                                  (Icons.south_east, TailDirection.downRight, '右下'),
                                ])
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.only(right: 5),
                                      child: IconButton.filledTonal(
                                        onPressed: () {
                                          final current = _bubble ?? bubble;
                                          _replaceBubble(
                                            current.copyWith(
                                              tailDirection: item.$2,
                                              tailTipOffsetX: null,
                                              tailTipOffsetY: null,
                                              tailBaseAngle: null,
                                            ),
                                            remember: true,
                                          );
                                        },
                                        tooltip: tr(item.$3),
                                        icon: Icon(item.$1, size: compact ? 16 : 18),
                                        style: IconButton.styleFrom(
                                          minimumSize: compact
                                              ? const Size(34, 34)
                                              : null,
                                          padding: compact
                                              ? EdgeInsets.zero
                                              : null,
                                          backgroundColor:
                                              !bubble.hasCustomTailTip &&
                                                      bubble.tailDirection ==
                                                          item.$2
                                                  ? AppColors.blush
                                                  : Colors.white,
                                          side: BorderSide(
                                            color: !bubble.hasCustomTailTip &&
                                                    bubble.tailDirection ==
                                                        item.$2
                                                ? AppColors.pink
                                                : AppColors.line,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            _sliderRow(
                              '尾巴长度',
                              effTailLength,
                              TextStyleLimits.minTailLength,
                              TextStyleLimits.maxTailLength,
                              (value) {
                                final current = _bubble;
                                if (current == null ||
                                    ((effTailLength - value).abs() < 1e-4 &&
                                        current.hasExplicitTailLength)) {
                                  return;
                                }
                                if (current.hasCustomTailTip) {
                                  final rect = Rect.fromLTWH(
                                    current.x,
                                    current.y,
                                    current.width,
                                    current.height,
                                  );
                                  final ctrl = bubbleTailControlGeometry(
                                    rect,
                                    current,
                                  );
                                  final shortest =
                                      math.max(1.0, rect.shortestSide);
                                  final nominalReach =
                                      math.max(18.0, shortest * 0.25);
                                  final vec = ctrl.tip - ctrl.baseEdgePoint;
                                  var dir = vec.distance > 4.0
                                      ? vec / vec.distance
                                      : ctrl.outwardNormal;
                                  // Guard against a previously inward-collapsed vector
                                  if (dir.dx * ctrl.outwardNormal.dx +
                                          dir.dy * ctrl.outwardNormal.dy <
                                      -0.15) {
                                    dir = ctrl.outwardNormal;
                                  }
                                  final scaledTip = ctrl.baseEdgePoint +
                                      dir * (nominalReach * value);
                                  final nextX =
                                      ((scaledTip.dx - rect.center.dx) /
                                              math.max(1.0, rect.width))
                                          .clamp(
                                    -TextStyleLimits.maxTailTipOffset,
                                    TextStyleLimits.maxTailTipOffset,
                                  );
                                  final nextY =
                                      ((scaledTip.dy - rect.center.dy) /
                                              math.max(1.0, rect.height))
                                          .clamp(
                                    -TextStyleLimits.maxTailTipOffset,
                                    TextStyleLimits.maxTailTipOffset,
                                  );
                                  _replaceBubble(
                                    current.copyWith(
                                      tailLength: value,
                                      tailTipOffsetX: nextX,
                                      tailTipOffsetY: nextY,
                                      hasExplicitTailLength: true,
                                    ),
                                    deferCommit: true,
                                  );
                                  return;
                                }
                                _replaceBubble(
                                  current.copyWith(
                                    tailLength: value,
                                    hasExplicitTailLength: true,
                                  ),
                                  deferCommit: true,
                                );
                              },
                              suffix: 'x',
                            ),
                            Builder(
                              builder: (context) {
                                final advancedTailOpen =
                                    _showAdvancedTailSliders;
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    InkWell(
                                      borderRadius: BorderRadius.circular(6),
                                      onTap: () => toggleInspectorUi(
                                        () => _showAdvancedTailSliders =
                                            !_showAdvancedTailSliders,
                                      ),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 4,
                                          horizontal: 2,
                                        ),
                                        child: Row(
                                          children: [
                                            SmoothChevron(
                                              expanded: advancedTailOpen,
                                              size: 16,
                                            ),
                                            const SizedBox(width: 4),
                                            LText(
                                              '更多尾巴微调（粗细 / 弯度）',
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w600,
                                                color: AppColors.muted,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    SmoothCollapse(
                                      expanded: advancedTailOpen,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          _sliderRow(
                                            '尾根粗细',
                                            effTailWidth,
                                            TextStyleLimits.minTailWidth,
                                            TextStyleLimits.maxTailWidth,
                                            (value) {
                                              final current = _bubble;
                                              if (current == null ||
                                                  ((effTailWidth - value).abs() <
                                                          1e-4 &&
                                                      current
                                                          .hasExplicitTailWidth)) {
                                                return;
                                              }
                                              _replaceBubble(
                                                current.copyWith(
                                                  tailWidth: value,
                                                  hasExplicitTailWidth: true,
                                                ),
                                                deferCommit: true,
                                              );
                                            },
                                            suffix: 'x',
                                          ),
                                          _sliderRow(
                                            '尾巴弯度',
                                            effTailBend,
                                            TextStyleLimits.minTailBend,
                                            TextStyleLimits.maxTailBend,
                                            (value) {
                                              final current = _bubble;
                                              if (current == null) return;
                                              final snapped = value.abs() < 0.04
                                                  ? 0.0
                                                  : value;
                                              if ((effTailBend - snapped).abs() <
                                                      1e-4 &&
                                                  current.hasExplicitTailBend) {
                                                return;
                                              }
                                              _replaceBubble(
                                                current.copyWith(
                                                  tailBend: snapped,
                                                  hasExplicitTailBend: true,
                                                ),
                                                deferCommit: true,
                                              );
                                            },
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                  accordionCard(
                    key: const ValueKey('inspector-section-typography'),
                    icon: Icons.text_fields,
                    title: '文字排版',
                    summary: '$fontSummary · $sizeModeSummary',
                    summaryTrailing: Container(
                      width: 11,
                      height: 11,
                      decoration: BoxDecoration(
                        color: Color(bubble.fontColorValue),
                        shape: BoxShape.circle,
                        border: Border.all(color: AppColors.line),
                      ),
                    ),
                    expanded: isPlainText
                        ? _secPlainTextTypographyOpen
                        : _secTypographyOpen,
                    onToggle: () => toggleInspectorUi(() {
                      if (isPlainText) {
                        _secPlainTextTypographyOpen =
                            !_secPlainTextTypographyOpen;
                      } else {
                        _secTypographyOpen = !_secTypographyOpen;
                      }
                    }),
                    childBuilder: (context) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
              Row(children: [
                Expanded(
                    child: OutlinedButton.icon(
                        onPressed: _importFont,
                        icon: const Icon(Icons.font_download_outlined),
                        label: Text(
                            bubble.fontDisplayName ??
                                FontLibrary.instance
                                    .recordFor(bubble.fontFamily)
                                    ?.displayName ??
                                bubble.fontFamily,
                            overflow: TextOverflow.ellipsis))),
                IconButton(
                    onPressed: _importFont,
                    tooltip: '搜索 / 导入 / 收藏字体',
                    icon: const Icon(Icons.manage_search)),
              ]),
              Builder(builder: (context) {
                Widget warningWidget(FontResolution? res) {
                  if (res == null) return const SizedBox.shrink();
                  if (res.hasWarning) {
                    return Text(
                      res.missingFont
                          ? '缺失字体：正在临时使用思源黑体，原字体标识保留'
                          : '当前字体及内置符号库均缺少 ${res.missingGlyphs.length} 字',
                      style: const TextStyle(
                          color: Colors.deepOrange, fontSize: 11),
                    );
                  }
                  if (res.hasFallbackGlyphs) {
                    return Text(
                      '含 ${res.fallbackGlyphs.length} 个符号/字符，已自动使用内置兜底字体补全',
                      style: const TextStyle(
                          color: AppColors.muted, fontSize: 11),
                    );
                  }
                  return const SizedBox.shrink();
                }
                final cachedRes = FontLibrary.instance.resolveCached(
                  bubble.fontFamily,
                  assetId: bubble.fontAssetId,
                  text: bubble.caption.text,
                );
                if (cachedRes != null &&
                    FontLibrary.instance.isCachedResolutionReady(
                      cachedRes,
                      assetId: bubble.fontAssetId,
                      text: bubble.caption.text,
                    )) {
                  return warningWidget(cachedRes);
                }
                final resKey =
                    '${bubble.fontFamily}|${bubble.fontAssetId ?? ''}|${bubble.caption.text}';
                if (_cachedFontResKey != resKey ||
                    _cachedFontResFuture == null) {
                  _cachedFontResKey = resKey;
                  _cachedFontResFuture = FontLibrary.instance.resolve(
                    bubble.fontFamily,
                    assetId: bubble.fontAssetId,
                    text: bubble.caption.text,
                  );
                }
                return FutureBuilder<FontResolution>(
                  future: _cachedFontResFuture,
                  builder: (context, result) => warningWidget(result.data),
                );
              }),
              const SizedBox(height: 10),
              Wrap(
                spacing: 2,
                runSpacing: 7,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 70,
                    child: LText(
                      '字体颜色',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  for (final color in const [
                    Color(0xff141518),
                    Color(0xffffffff),
                    Color(0xffd52f4f),
                    Color(0xff356db5),
                    Color(0xffe94d72),
                    Color(0xffe7a329),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 7),
                      child: InkWell(
                        onTap: () {
                          final current = _bubble ?? bubble;
                          _replaceBubble(
                            current.copyWith(fontColorValue: color.value),
                            remember: true,
                          );
                        },
                        borderRadius: BorderRadius.circular(18),
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: bubble.fontColorValue == color.value
                                  ? AppColors.pink
                                  : AppColors.line,
                              width:
                                  bubble.fontColorValue == color.value ? 3 : 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  IconButton.outlined(
                    onPressed: () => _pickFontColor(_bubble ?? bubble),
                    tooltip: tr('全部颜色 / 输入 HEX'),
                    icon: const Icon(Icons.colorize, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SegmentedButton<TextSizeMode>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      padding: WidgetStatePropertyAll(
                          EdgeInsets.symmetric(horizontal: 8))),
                  segments: [
                    ButtonSegment(value: TextSizeMode.fixed, label: LText('手动挡')),
                    ButtonSegment(value: TextSizeMode.fit, label: LText('自动挡'))
                  ],
                  selected: {bubble.textSizeMode},
                  onSelectionChanged: (value) => _setTextSizeMode(value.single)),
              const SizedBox(height: 8),
              ValueListenableBuilder<int>(
                valueListenable: _textLayoutRevision,
                builder: (context, _, __) => _textMetricsLabel(_bubble ?? bubble),
              ),
              if (bubble.textSizeMode == TextSizeMode.fixed)
                _sliderRow(
                  '字体大小',
                  bubble.fontSize,
                  TextStyleLimits.minFontSize,
                  TextStyleLimits.maxFontSize,
                  (value) {
                    final current = _bubble;
                    if (current == null || current.fontSize == value) return;
                    _replaceBubble(
                      current.copyWith(fontSize: value),
                      deferCommit: true,
                    );
                  },
                )
              else
                Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 8),
                    child: Text(
                        trArgs('自动挡会在 {min}–{max} 内选取不溢出的最大字号', {
                          'min': TextStyleLimits.minFontSize.toStringAsFixed(0),
                          'max': TextStyleLimits.maxFontSize.toStringAsFixed(0),
                        }),
                        style: const TextStyle(
                            fontSize: 11, color: AppColors.muted))),
              _sliderRow(
                '行间距',
                bubble.lineHeight,
                TextStyleLimits.minLineHeight,
                TextStyleLimits.maxLineHeight,
                (value) {
                  final current = _bubble;
                  if (current == null || current.lineHeight == value) return;
                  _replaceBubble(
                    current.copyWith(lineHeight: value),
                    deferCommit: true,
                  );
                },
              ),
              _sliderRow(
                '字距',
                bubble.letterSpacing,
                TextStyleLimits.minLetterSpacing,
                TextStyleLimits.maxLetterSpacing,
                (value) {
                  final current = _bubble;
                  if (current == null || current.letterSpacing == value) return;
                  _replaceBubble(
                    current.copyWith(letterSpacing: value),
                    deferCommit: true,
                  );
                },
              ),
              _sliderRow(
                '文字描边',
                bubble.textStrokeWidth,
                0,
                20,
                (value) {
                  final current = _bubble;
                  if (current == null || current.textStrokeWidth == value) {
                    return;
                  }
                  _replaceBubble(
                    current.copyWith(textStrokeWidth: value),
                    deferCommit: true,
                  );
                },
              ),
              TextButton.icon(
                  onPressed: () => _pickTextStrokeColor(_bubble ?? bubble),
                  icon: Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: Color(bubble.textStrokeColorValue),
                      shape: BoxShape.circle,
                      border: Border.all(color: AppColors.line, width: 1.5),
                    ),
                  ),
                  label: const Text('描边颜色')),
              Wrap(
                  spacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text('文字对齐'),
                    for (final alignment in [
                      TextAlign.left,
                      TextAlign.center,
                      TextAlign.right
                    ])
                      IconButton(
                          onPressed: () {
                            final current = _bubble ?? bubble;
                            _replaceBubble(
                                current.copyWith(textAlign: alignment),
                                remember: true);
                          },
                          color: bubble.textAlign == alignment
                              ? AppColors.pink
                              : AppColors.muted,
                          tooltip: alignment.name,
                          icon: Icon(alignment == TextAlign.left
                              ? Icons.format_align_left
                              : alignment == TextAlign.right
                                  ? Icons.format_align_right
                                  : Icons.format_align_center))
                  ]),
              _linkedStyleControls(bubble),
                      ],
                    ),
                  ),
                  if (!isPlainText)
                    accordionCard(
                      key: const ValueKey('inspector-section-appearance'),
                      icon: Icons.border_style,
                      title: '边框与底色',
                      summary: appearanceSummary,
                      expanded: _secAppearanceOpen,
                      onToggle: () => toggleInspectorUi(
                        () => _secAppearanceOpen = !_secAppearanceOpen,
                      ),
                      childBuilder: (context) => Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _sliderRow(
                            '气泡边框',
                            bubble.strokeWidth,
                            TextStyleLimits.minStrokeWidth,
                            TextStyleLimits.maxStrokeWidth,
                            (value) {
                              final current = _bubble;
                              if (current == null ||
                                  current.strokeWidth == value) {
                                return;
                              }
                              _replaceBubble(
                                current.copyWith(strokeWidth: value),
                                deferCommit: true,
                              );
                            },
                          ),
                          _sliderRow(
                            '白底透明度',
                            bubble.fillOpacity * 100,
                            0,
                            100,
                            (value) {
                              final current = _bubble;
                              final opacity = value / 100;
                              if (current == null ||
                                  current.fillOpacity == opacity) {
                                return;
                              }
                              _replaceBubble(
                                current.copyWith(fillOpacity: opacity),
                                deferCommit: true,
                              );
                            },
                            percent: true,
                          ),
                        ],
                      ),
                    ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => _applySelectedStyleToAll(_bubble ?? bubble),
                icon: const Icon(Icons.copy_all_outlined),
                label: LText('选择属性并应用到全部'),
              ),
            ),
            ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () {
                    _deleteBubble();
                  },
                  icon: const Icon(Icons.delete_outline),
                  label: LText(bubble.shape == BubbleShape.plainText
                      ? '删除此文字'
                      : '删除此气泡'),
                ),
              ),
            ],
          ],
        ),
      ),
          ),
        ],
      ),
    );
    if (controller != null) return bubbleView;
    return IndexedStack(
      index: selectedBubble == null ? 0 : 1,
      children: [emptyView, bubbleView],
    );
  }

  Widget _imageInspector({
    bool compact = false,
    ScrollController? controller,
    VoidCallback? onClose,
    bool allowClose = true,
  }) {
    final image = _placedImage;
    final page = _page;
    if (image == null || page == null) {
      return ColoredBox(
        color: AppColors.panel,
        child: Center(child: LText('请先选择一个图片元素')),
      );
    }
    final bubbleIds = {
      for (final bubble in page.placements) bubble.caption.bubbleId
    };
    final binding = bubbleIds.contains(image.bubbleId) ? image.bubbleId : null;
    Widget sliderRow(
      String label,
      double value,
      double min,
      double max,
      ValueChanged<double> changed, {
      String Function(double)? formatter,
    }) =>
        _LiveSliderRow(
          label: label,
          value: value,
          min: min,
          max: max,
          percent: false,
          suffix: null,
          formatter: formatter,
          onChangeStart: (_) => _beginImageSliderDrag(label),
          validateDrag: _validateImageSliderDrag,
          onChanged: changed,
          onChangeEnd: (_, dragId) => _endSliderDrag(dragId, isImage: true),
          onCancelDrag: _cancelSliderDrag,
          onTapValue: (currentVal) async {
            final pinPage = _page;
            final pinImageId = _placedImage?.id;
            final pinEpoch = _projectSessionEpoch;
            final pinProjectId = _activeProjectId;
            if (pinPage == null || pinImageId == null) return null;
            final ctrl = TextEditingController(
              text: currentVal.toStringAsFixed(2),
            );
            final changedVal = await _showTextDialog<double>(
              ctrl,
              context: context,
              builder: (c) => AlertDialog(
                title: Text(label),
                content: TextField(
                  controller: ctrl,
                  contextMenuBuilder: buildAppTextContextMenu,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: InputDecoration(
                    helperText:
                        '${min.toStringAsFixed(2)} – ${max.toStringAsFixed(2)}',
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () {
                      final n = double.tryParse(ctrl.text);
                      if (n != null && n.isFinite && n >= min && n <= max) {
                        Navigator.pop(c, n);
                      }
                    },
                    child: const Text('应用'),
                  ),
                ],
              ),
            );
            if (changedVal == null ||
                !mounted ||
                _isReadOnlyProtected ||
                _switchingProjectLocked ||
                _processing ||
                pinEpoch != _projectSessionEpoch ||
                pinProjectId != _activeProjectId ||
                !identical(_page, pinPage) ||
                _placedImage?.id != pinImageId) {
              return null;
            }
            _finishEdit();
            _remember(currentPageOnly: true, label: '修改$label');
            changed(changedVal);
            _finishEdit();
            _inspectorUiRevision.value++;
            return changedVal;
          },
        );
    return ColoredBox(
      color: AppColors.panel,
      child: SingleChildScrollView(
        controller: controller,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.image_outlined, color: AppColors.pink),
                const SizedBox(width: 8),
                Expanded(
                  child: LText(
                    '图片属性',
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                ),
                if (allowClose)
                  IconButton(
                    onPressed: onClose ??
                        () => setState(() => _inspectorVisible = false),
                    tooltip: tr('关闭属性面板'),
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
            Text(
              image.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: AppColors.muted),
            ),
            const SizedBox(height: 14),
            AspectRatio(
              aspectRatio: 2.4,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.canvas,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.line),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: RawImage(image: image.image, fit: BoxFit.contain),
                ),
              ),
            ),
            const SizedBox(height: 16),
            LText('显示方式',
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            SegmentedButton<PlacedImageFit>(
              showSelectedIcon: false,
              style: ButtonStyle(
                visualDensity: VisualDensity.compact,
                padding: WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: compact ? 6 : 10),
                ),
              ),
              segments: [
                ButtonSegment(
                  value: PlacedImageFit.contain,
                  icon: compact ? null : const Icon(Icons.fit_screen, size: 16),
                  label: const Text('完整显示'),
                ),
                ButtonSegment(
                  value: PlacedImageFit.cover,
                  icon: compact ? null : const Icon(Icons.crop, size: 16),
                  label: const Text('铺满裁剪'),
                ),
              ],
              selected: {image.fit},
              onSelectionChanged: (value) {
                final current = _placedImage ?? image;
                _replacePlacedImage(
                  current.copyWith(fit: value.first),
                  remember: true,
                );
              },
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              value: binding,
              isExpanded: true,
              decoration: InputDecoration(labelText: tr('放置方式')),
              items: [
                DropdownMenuItem<String?>(
                    value: null, child: LText('独立图片，不裁剪')),
                for (var i = 0; i < page.placements.length; i++)
                  DropdownMenuItem<String?>(
                    value: page.placements[i].caption.bubbleId,
                    child: LText('放入气泡 ${i + 1}'),
                  ),
              ],
              onChanged: (value) {
                final current = _placedImage ?? image;
                _replacePlacedImage(
                  current.copyWith(bubbleId: value),
                  remember: true,
                );
              },
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<PlacedImageLayer>(
              value: image.layer,
              isExpanded: true,
              decoration: InputDecoration(labelText: tr('图片层级')),
              items: const [
                DropdownMenuItem(
                  value: PlacedImageLayer.behindBubbles,
                  child: Text('文字和气泡下方'),
                ),
                DropdownMenuItem(
                  value: PlacedImageLayer.aboveBubbles,
                  child: Text('文字和气泡上方'),
                ),
              ],
              onChanged: (value) {
                final current = _placedImage ?? image;
                if (value != null) {
                  _replacePlacedImage(
                    current.copyWith(layer: value),
                    remember: true,
                  );
                }
              },
            ),
            const SizedBox(height: 10),
            sliderRow(
              '透明度',
              image.opacity,
              0,
              1,
              (value) {
                final current = _placedImage;
                if (current == null || current.opacity == value) return;
                _replacePlacedImage(
                  current.copyWith(opacity: value),
                  deferCommit: true,
                );
              },
              formatter: (value) => '${(value * 100).round()}%',
            ),
            sliderRow(
              '旋转',
              image.rotation,
              -math.pi,
              math.pi,
              (value) {
                final current = _placedImage;
                if (current == null || current.rotation == value) return;
                _replacePlacedImage(
                  current.copyWith(rotation: value),
                  deferCommit: true,
                );
              },
              formatter: (value) => '${(value * 180 / math.pi).round()}°',
            ),
            if (image.fit == PlacedImageFit.cover) ...[
              sliderRow(
                '水平裁剪',
                image.cropX,
                0,
                1,
                (value) {
                  final current = _placedImage;
                  if (current == null || current.cropX == value) return;
                  _replacePlacedImage(
                    current.copyWith(cropX: value),
                    deferCommit: true,
                  );
                },
                formatter: (value) => '${(value * 100).round()}%',
              ),
              sliderRow(
                '垂直裁剪',
                image.cropY,
                0,
                1,
                (value) {
                  final current = _placedImage;
                  if (current == null || current.cropY == value) return;
                  _replacePlacedImage(
                    current.copyWith(cropY: value),
                    deferCommit: true,
                  );
                },
                formatter: (value) => '${(value * 100).round()}%',
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _movePlacedImageLayer(-1),
                    icon: const Icon(Icons.flip_to_back_outlined),
                    label: LText('下移一层'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _movePlacedImageLayer(1),
                    icon: const Icon(Icons.flip_to_front_outlined),
                    label: LText('上移一层'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _deletePlacedImage,
                icon: const Icon(Icons.delete_outline),
                label: LText('删除图片元素'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _applyMoodPreset(BubblePlacement bubble) {
    final preset = switch (bubble.shape) {
      BubbleShape.ellipse => (font: 'Noto Sans SC', stroke: 2.5, opacity: 1.0),
      BubbleShape.whisper => (font: 'LXGW WenKai', stroke: 2.2, opacity: 0.96),
      BubbleShape.wavy => (font: 'LXGW WenKai', stroke: 2.5, opacity: 1.0),
      BubbleShape.thought => (font: 'LXGW WenKai', stroke: 2.5, opacity: 1.0),
      BubbleShape.softGlow => (font: 'LXGW WenKai', stroke: 0.0, opacity: 1.0),
      BubbleShape.flash => (font: 'Ma Shan Zheng', stroke: 3.0, opacity: 1.0),
      BubbleShape.gloom => (font: 'Noto Serif SC', stroke: 2.8, opacity: 1.0),
      BubbleShape.shout => (
          font: 'ZCOOL QingKe HuangYou',
          stroke: 3.2,
          opacity: 1.0,
        ),
      BubbleShape.electric => (font: 'Noto Sans SC', stroke: 2.5, opacity: 1.0),
      BubbleShape.rounded => (font: 'Noto Serif SC', stroke: 2.5, opacity: 1.0),
      BubbleShape.plainText => (
          font: bubble.fontFamily,
          stroke: bubble.strokeWidth,
          opacity: bubble.fillOpacity,
        ),
      BubbleShape.custom => () {
          final style = CustomBubbleLibrary.instance
              .styleFor(bubble.customBubbleStyleId);
          return (
            font: style?.recommendedFont ?? 'Noto Sans SC',
            stroke: bubble.strokeWidth,
            opacity: bubble.fillOpacity,
          );
        }(),
    };
    final record = FontLibrary.instance.recordFor(preset.font);
    _replaceBubble(
      bubble.copyWith(
        fontFamily: record?.runtimeFamily ?? preset.font,
        fontAssetId: record?.id,
        fontDisplayName: record?.displayName ?? preset.font,
        strokeWidth: preset.stroke,
        fillOpacity: preset.opacity,
      ),
      remember: true,
    );
  }

  Widget _shapeButton(
    BubbleShape shape,
    BubblePlacement bubble, {
    bool compact = false,
  }) {
    final selected = shape == bubble.shape;
    final fullLabel = bcsShapeName(shape);
    final shortLabel = switch (shape) {
      BubbleShape.ellipse => '对话',
      BubbleShape.rounded => '旁白',
      BubbleShape.shout => '惊喊',
      BubbleShape.thought => '心理',
      BubbleShape.whisper => '耳语',
      BubbleShape.plainText => '纯文字',
      BubbleShape.softGlow => '柔雾',
      BubbleShape.wavy => '颤抖',
      BubbleShape.flash => '闪光',
      BubbleShape.gloom => '暗黑',
      BubbleShape.electric => '电波',
      BubbleShape.custom => '自定义',
    };
    final previewWidth = compact ? 34.0 : 44.0;
    final previewHeight = compact ? 23.0 : 29.0;
    return Tooltip(
      message: tr(fullLabel),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: selected ? AppColors.blush : Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? AppColors.pink : AppColors.line,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: () {
              final current = _bubble ?? bubble;
              final leavingCustom = current.shape == BubbleShape.custom &&
                  shape != BubbleShape.custom;
              _replaceBubble(
                current.copyWith(
                  shape: shape,
                  customBubbleStyleId: shape == BubbleShape.custom
                      ? current.customBubbleStyleId
                      : null,
                  tailStyle: leavingCustom ? TailStyle.auto : null,
                  customTailStyleId:
                      leavingCustom ? null : current.customTailStyleId,
                  tailLength: leavingCustom
                      ? TextStyleLimits.defaultTailLength
                      : null,
                  tailBend:
                      leavingCustom ? TextStyleLimits.defaultTailBend : null,
                  tailWidth:
                      leavingCustom ? TextStyleLimits.defaultTailWidth : null,
                  hasExplicitTailLength: leavingCustom ? false : null,
                  hasExplicitTailBend: leavingCustom ? false : null,
                  hasExplicitTailWidth: leavingCustom ? false : null,
                ),
                remember: true,
              );
            },
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              height: compact ? 50 : 56,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  RepaintBoundary(
                    child: SizedBox(
                      width: previewWidth,
                      height: previewHeight,
                      child: CustomPaint(
                        painter: BubbleShapePreviewPainter(
                          shape: shape,
                          strokeColor: selected ? AppColors.pink : AppColors.ink,
                          fillColor: selected ? AppColors.blush : Colors.white,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  LText(
                    shortLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: selected ? AppColors.pink : AppColors.ink,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _applyCustomBubbleCombo(
    CustomBubbleStyle combo, {
    ({
      ImagePage page,
      String bubbleId,
      int delGen,
      int epoch,
      String projectId,
    })? pinnedTarget,
    double? fillOpacityOverride,
  }) async {
    final pin = pinnedTarget ?? _pinCurrentBubbleTarget();
    if (pin == null) return;
    await CustomBubbleLibrary.instance.ensureDecoded(combo);
    if (combo.supportsTail &&
        combo.resolvedDefaultTailStyle == TailStyle.custom &&
        combo.defaultCustomTailStyleId != null) {
      await CustomTailLibrary.instance
          .ensureDecodedById(combo.defaultCustomTailStyleId);
    }
    final current = _resolvePinnedBubbleTarget(pin);
    if (current == null || !mounted) return;
    final hasBakedSemiTransparency =
        combo.recipeFillOpacity != null && combo.recipeFillOpacity! < 0.999;
    final nextFillOpacity = fillOpacityOverride ??
        (hasBakedSemiTransparency ? 1.0 : current.fillOpacity);
    _replaceBubble(
      current.copyWith(
        shape: BubbleShape.custom,
        customBubbleStyleId: combo.id,
        fillOpacity: nextFillOpacity,
        tailStyle: TailStyle.auto,
        customTailStyleId: null,
        tailLength: combo.supportsTail
            ? combo.defaultTailLength
            : TextStyleLimits.defaultTailLength,
        tailBend: combo.supportsTail
            ? combo.defaultTailBend
            : TextStyleLimits.defaultTailBend,
        tailWidth: combo.supportsTail
            ? combo.defaultTailWidth
            : TextStyleLimits.defaultTailWidth,
        hasExplicitTailLength: false,
        hasExplicitTailBend: false,
        hasExplicitTailWidth: false,
        tailTipOffsetX: null,
        tailTipOffsetY: null,
        tailBaseAngle: null,
      ),
      remember: true,
    );
  }

  BubbleFrameRecipe _recipeForBuiltInShape(BubblePlacement bubble) {
    final strokeW = (bubble.strokeWidth * 2.0).clamp(0.0, 18.0);
    return switch (bubble.shape) {
      BubbleShape.thought => BubbleFrameRecipe(
          baseShape: BubbleFrameBaseShape.cloud,
          strokeWidth: math.max(5.5, strokeW),
          fillOpacity: bubble.fillOpacity,
        ),
      BubbleShape.shout => BubbleFrameRecipe(
          baseShape: BubbleFrameBaseShape.burst,
          strokeWidth: math.max(6.5, strokeW),
          fillOpacity: bubble.fillOpacity,
          detailCount: 20,
          detailAmplitude: 0.13,
        ),
      BubbleShape.flash => BubbleFrameRecipe(
          baseShape: BubbleFrameBaseShape.burst,
          strokeWidth: math.max(4.5, strokeW),
          fillOpacity: bubble.fillOpacity,
          detailCount: 32,
          detailAmplitude: 0.18,
        ),
      BubbleShape.wavy => BubbleFrameRecipe(
          baseShape: BubbleFrameBaseShape.wavy,
          strokeWidth: math.max(5.5, strokeW),
          fillOpacity: bubble.fillOpacity,
        ),
      BubbleShape.whisper => BubbleFrameRecipe(
          baseShape: BubbleFrameBaseShape.oval,
          strokeWidth: math.max(5.0, strokeW),
          strokeStyle: BubbleFrameStrokeStyle.dashed,
          fillOpacity: bubble.fillOpacity,
        ),
      BubbleShape.softGlow => BubbleFrameRecipe(
          baseShape: BubbleFrameBaseShape.softGlow,
          strokeWidth: 0,
          fillOpacity: math.max(0.75, bubble.fillOpacity),
          sparkleAccents: true,
        ),
      BubbleShape.gloom => BubbleFrameRecipe(
          baseShape: BubbleFrameBaseShape.wavy,
          fillColorValue: 0xff17181b,
          strokeColorValue: 0xffffffff,
          strokeWidth: math.max(5.5, strokeW),
          fillOpacity: bubble.fillOpacity,
          shadowBlur: 10,
        ),
      BubbleShape.electric => BubbleFrameRecipe(
          baseShape: BubbleFrameBaseShape.chamfer,
          strokeWidth: math.max(5.5, strokeW),
          fillOpacity: bubble.fillOpacity,
        ),
      BubbleShape.rounded => BubbleFrameRecipe(
          baseShape: BubbleFrameBaseShape.roundedRect,
          cornerRadius: 0.04,
          strokeWidth: math.max(5.0, strokeW),
          fillOpacity: bubble.fillOpacity,
        ),
      _ => BubbleFrameRecipe(
          baseShape: BubbleFrameBaseShape.oval,
          strokeWidth: math.max(5.5, strokeW),
          fillOpacity: bubble.fillOpacity,
        ),
    };
  }

  Future<void> _saveCurrentBubbleAsCombo(BubblePlacement bubble) async {
    if (bubble.shape == BubbleShape.plainText) return;
    final pin = _pinCurrentBubbleTarget();
    final existingCustom = bubble.shape == BubbleShape.custom
        ? CustomBubbleLibrary.instance.styleFor(bubble.customBubbleStyleId)
        : null;
    final resolvedTail = effectiveTailStyle(
      bubble.shape,
      bubble.tailStyle,
      customStyle: existingCustom,
    );
    final resolvedCustomTailId = effectiveCustomTailStyleId(
      bubble,
      customStyle: existingCustom,
    );
    final supportsTail = resolvedTail != TailStyle.none;
    final tailName = resolvedCustomTailId != null
        ? CustomTailLibrary.instance.styleFor(resolvedCustomTailId)?.name
        : null;
    final defaultLabel = existingCustom?.name ?? bcsShapeName(bubble.shape);
    final suggestedName = supportsTail
        ? '$defaultLabel·${tailName ?? switch (resolvedTail) {
            TailStyle.curved => '弯尾',
            TailStyle.sharp => '尖尾',
            TailStyle.wavy => '波浪尾',
            TailStyle.electric => '闪电尾',
            TailStyle.thought => '圆珠尾',
            _ => '自定义尾',
          }}'
        : '$defaultLabel·纯框';
    final nameCtrl = TextEditingController(text: suggestedName);
    final usageCtrl = TextEditingController(
      text: existingCustom?.effectiveUsageGuide ?? '',
    );
    var allowAiUse = existingCustom?.allowAiUse ?? true;
    final badgeText = supportsTail
        ? '气泡框 + ${tailName ?? switch (resolvedTail) {
            TailStyle.curved => '弯尾',
            TailStyle.sharp => '尖尾',
            TailStyle.wavy => '波浪尾',
            TailStyle.electric => '闪电尾',
            TailStyle.thought => '圆珠尾',
            _ => '自定义尾',
          }}'
        : '纯气泡框（无尾巴）';

    final route = DialogRoute<({String name, String usage, bool allowAiUse})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.bookmark_add_outlined, color: AppColors.pink),
              const SizedBox(width: 8),
              Expanded(child: LText('保存当前气泡为复用组合')),
            ],
          ),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppColors.blush,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          supportsTail
                              ? Icons.chat_bubble_outline
                              : Icons.crop_square_outlined,
                          size: 14,
                          color: AppColors.pink,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            '当前组合：$badgeText',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: AppColors.pink,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('save-combo-name'),
                    controller: nameCtrl,
                    autofocus: true,
                    contextMenuBuilder: buildAppTextContextMenu,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: tr('组合名称 *'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const ValueKey('save-combo-usage'),
                    controller: usageCtrl,
                    maxLines: 2,
                    contextMenuBuilder: buildAppTextContextMenu,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: tr('什么情况下使用（会同步给 AI）'),
                      hintText: tr('例如：傲娇吐槽或内心吐槽专用组合'),
                    ),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: LText('允许 AI 生成字幕时选用此组合'),
                    value: allowAiUse,
                    onChanged: (v) => setDialogState(() => allowAiUse = v),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: LText('取消'),
            ),
            FilledButton(
              key: const ValueKey('save-combo-confirm'),
              onPressed: () => Navigator.pop(
                dialogContext,
                (
                  name: nameCtrl.text.trim(),
                  usage: usageCtrl.text.trim(),
                  allowAiUse: allowAiUse,
                ),
              ),
              child: LText('保存为复用组合'),
            ),
          ],
        ),
      ),
    );
    unawaited(route.completed.then((_) {
      nameCtrl.dispose();
      usageCtrl.dispose();
    }));
    final savedInput = await Navigator.of(context, rootNavigator: true)
        .push<({String name, String usage, bool allowAiUse})>(route);
    if (savedInput == null || savedInput.name.isEmpty || !mounted) return;
    final name = savedInput.name;
    final usage = savedInput.usage;
    allowAiUse = savedInput.allowAiUse;

    final effLen = effectiveTailLengthFor(bubble, customStyle: existingCustom);
    final effBend = effectiveTailBendFor(bubble, customStyle: existingCustom);
    final effWidth = effectiveTailWidthFor(bubble, customStyle: existingCustom);

    late final CustomBubbleStyle savedCombo;
    if (existingCustom != null) {
      savedCombo = await CustomBubbleLibrary.instance.upsert(
        existingCustom.copyWith(
          id: newCustomBubbleStyleId(name),
          name: name,
          description: usage,
          usageGuide: usage,
          allowAiUse: allowAiUse,
          supportsTail: supportsTail,
          defaultTailStyle: supportsTail ? resolvedTail : TailStyle.curved,
          defaultCustomTailStyleId:
              supportsTail && resolvedTail == TailStyle.custom
                  ? resolvedCustomTailId
                  : null,
          clearDefaultCustomTailStyleId:
              !supportsTail || resolvedTail != TailStyle.custom,
          defaultTailLength: effLen,
          defaultTailBend: effBend,
          defaultTailWidth: effWidth,
          createdAt: DateTime.now().toUtc(),
        ),
      );
    } else {
      final recipe = _recipeForBuiltInShape(bubble);
      final pngBytes = await renderBubbleFrameRecipeToPng(recipe);
      final organic = recipe.baseShape == BubbleFrameBaseShape.cloud ||
          recipe.baseShape == BubbleFrameBaseShape.burst ||
          recipe.baseShape == BubbleFrameBaseShape.wavy ||
          recipe.baseShape == BubbleFrameBaseShape.oval ||
          recipe.baseShape == BubbleFrameBaseShape.softGlow;
      savedCombo = await CustomBubbleLibrary.instance.createFromImageBytes(
        name: name,
        bytes: pngBytes,
        usageGuide: usage,
        description: usage,
        allowAiUse: allowAiUse,
        editorRecipe: recipe.toJson(),
        scaleMode: organic
            ? CustomBubbleScaleMode.stretch
            : CustomBubbleScaleMode.nineSlice,
        supportsTail: supportsTail,
        defaultTailStyle: supportsTail ? resolvedTail : TailStyle.curved,
        defaultCustomTailStyleId:
            supportsTail && resolvedTail == TailStyle.custom
                ? resolvedCustomTailId
                : null,
        defaultTailLength: effLen,
        defaultTailBend: effBend,
        defaultTailWidth: effWidth,
        recommendedFont: bubble.fontDisplayName ?? bubble.fontFamily,
        recommendedTextColorValue:
            TextLayoutService.effectiveTextColorFor(bubble).toARGB32(),
      );
    }
    if (!mounted) return;
    if (pin != null) {
      await _applyCustomBubbleCombo(
        savedCombo,
        pinnedTarget: pin,
        fillOpacityOverride: existingCustom == null ? 1.0 : bubble.fillOpacity,
      );
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      _quickFeedback('已保存复用组合「${savedCombo.name}」（$badgeText）'),
    );
  }

  Widget _customBubbleChip(
    CustomBubbleStyle style,
    BubblePlacement bubble, {
    bool compact = false,
  }) {
    final selected = bubble.shape == BubbleShape.custom &&
        bubble.customBubbleStyleId == style.id;
    final boundTailName = style.defaultCustomTailStyleId != null
        ? CustomTailLibrary.instance
            .styleFor(style.defaultCustomTailStyleId)
            ?.name
        : null;
    final comboLabel = style.comboSummaryLabel(customTailName: boundTailName);
    final tooltipParts = <String>[
      '${style.name}（$comboLabel）',
      if (style.effectiveUsageGuide.isNotEmpty) style.effectiveUsageGuide,
    ];
    return Tooltip(
      message: tooltipParts.join('\n'),
      child: Material(
        key: ValueKey('custom-bubble-chip-${style.id}'),
        color: selected ? AppColors.blush : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(
            color: selected ? AppColors.pink : AppColors.line,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _applyCustomBubbleCombo(style),
          child: SizedBox(
            width: compact ? 70 : 76,
            height: compact ? 54 : 60,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Expanded(
                    child: RepaintBoundary(
                      child: ValueListenableBuilder<int>(
                        valueListenable: CustomTailLibrary.instance.revision,
                        builder: (context, _, __) => CustomPaint(
                          painter: BubbleShapePreviewPainter(
                            shape: BubbleShape.custom,
                            customBubbleStyleId: style.id,
                            strokeColor: AppColors.ink,
                            fillColor: Colors.white,
                          ),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    style.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: selected ? AppColors.pink : AppColors.ink,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tailStyleChip(
    TailStyle style,
    String label,
    BubblePlacement bubble,
  ) {
    final selected = bubble.tailStyle == style;
    return Tooltip(
      message: tr('尾巴样式：$label'),
      child: DecoratedBox(
        key: ValueKey('tail-style-${style.name}'),
        decoration: BoxDecoration(
          color: selected ? AppColors.blush : Colors.white,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? AppColors.pink : AppColors.line,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              final current = _bubble ?? bubble;
              if (style == TailStyle.none && _tailEditMode) {
                _setTailEditMode(false);
              }
              _replaceBubble(
                current.copyWith(
                  tailStyle: style,
                  customTailStyleId: style == TailStyle.custom
                      ? current.customTailStyleId
                      : null,
                ),
                remember: true,
              );
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (style != TailStyle.auto && style != TailStyle.none) ...[
                    SizedBox(
                      width: 22,
                      height: 18,
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: TailStylePreviewPainter(
                            tailStyle: style,
                            strokeColor:
                                selected ? AppColors.pink : AppColors.ink,
                            fillColor: selected ? AppColors.blush : Colors.white,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                  LText(
                    label,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: selected ? AppColors.pink : AppColors.ink,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _customTailStyleChip(
    CustomTailStyle style,
    BubblePlacement bubble,
  ) {
    final selected = bubble.tailStyle == TailStyle.custom &&
        bubble.customTailStyleId == style.id;
    final tooltipText = style.usageGuide.isNotEmpty
        ? '${style.name}\n适用：${style.usageGuide}'
        : '自定义尾巴：${style.name}';
    return Tooltip(
      message: tooltipText,
      child: Material(
        key: ValueKey('custom-tail-chip-${style.id}'),
        color: selected ? AppColors.blush : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(
            color: selected ? AppColors.pink : AppColors.line,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () async {
            final pin = _pinCurrentBubbleTarget();
            if (pin == null) return;
            await CustomTailLibrary.instance.ensureDecoded(style);
            final current = _resolvePinnedBubbleTarget(pin);
            if (current == null || !mounted) return;
            _replaceBubble(
              current.copyWith(
                tailStyle: TailStyle.custom,
                customTailStyleId: style.id,
              ),
              remember: true,
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 24,
                  height: 18,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: CustomTailPreviewPainter(
                        tailStyle: style,
                        strokeColor: selected ? AppColors.pink : AppColors.ink,
                        fillColor: selected ? AppColors.blush : Colors.white,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 74),
                  child: Text(
                    style.name,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: selected ? AppColors.pink : AppColors.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sliderRow(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged, {
    bool percent = false,
    String? suffix,
  }) =>
      _LiveSliderRow(
        label: label,
        value: value,
        min: min,
        max: max,
        percent: percent,
        suffix: suffix,
        onChangeStart: (_) => _beginBubbleSliderDrag(label),
        validateDrag: _validateBubbleSliderDrag,
        onChanged: onChanged,
        onChangeEnd: (_, dragId) => _endSliderDrag(dragId, isImage: false),
        onCancelDrag: _cancelSliderDrag,
        onTapValue: (currentVal) async {
          // M7-02: Pin target bubble/page/epoch/projectId BEFORE opening the
          // async numeric input dialog so concurrent MCP page switches can
          // NEVER mutate another bubble's tail/typography/appearance!
          final pin = _pinCurrentBubbleTarget();
          if (pin == null) return null;
          final controller =
              TextEditingController(text: currentVal.toStringAsFixed(2));
          final changed = await _showTextDialog<double>(
            controller,
            context: context,
            builder: (c) => AlertDialog(
              title: Text(label),
              content: TextField(
                controller: controller,
                contextMenuBuilder: buildAppTextContextMenu,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                  signed: true,
                ),
                decoration: InputDecoration(helperText: '$min – $max'),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () {
                    final n = double.tryParse(controller.text);
                    if (n != null && n.isFinite && n >= min && n <= max) {
                      Navigator.pop(c, n);
                    }
                  },
                  child: const Text('应用'),
                ),
              ],
            ),
          );
          if (changed == null ||
              !mounted ||
              _resolvePinnedBubbleTarget(pin) == null) {
            return null;
          }
          _finishEdit();
          _remember(label: '修改$label');
          onChanged(changed);
          _finishEdit();
          _inspectorUiRevision.value++;
          return changed;
        },
      );
}

class _LiveSliderRow extends StatefulWidget {
  const _LiveSliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.percent,
    required this.suffix,
    this.formatter,
    required this.onChangeStart,
    required this.validateDrag,
    required this.onChanged,
    required this.onChangeEnd,
    this.onCancelDrag,
    required this.onTapValue,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final bool percent;
  final String? suffix;
  final String Function(double)? formatter;
  final int? Function(double) onChangeStart;
  final bool Function(int dragId) validateDrag;
  final ValueChanged<double> onChanged;
  final void Function(double value, int dragId) onChangeEnd;
  final VoidCallback? onCancelDrag;
  final Future<double?> Function(double current) onTapValue;

  @override
  State<_LiveSliderRow> createState() => _LiveSliderRowState();
}

class _LiveSliderRowState extends State<_LiveSliderRow> {
  late double _value = widget.value.clamp(widget.min, widget.max);
  int? _activeDragId;
  bool _dragRejected = false;

  @override
  void didUpdateWidget(covariant _LiveSliderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.value.clamp(widget.min, widget.max);
    if (next != _value) {
      _value = next;
    }
  }

  @override
  Widget build(BuildContext context) {
    final clamped = _value.clamp(widget.min, widget.max);
    final labelText = widget.formatter != null
        ? widget.formatter!(clamped)
        : widget.percent
            ? '${clamped.round()}%'
            : widget.suffix != null
                ? '${clamped.toStringAsFixed(2)}${widget.suffix}'
                : clamped.toStringAsFixed(
                    widget.label == '行间距' || widget.label == '字距' ? 1 : 0,
                  );
    final compactRow = MediaQuery.sizeOf(context).width < 920;
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        children: [
          SizedBox(
            width: compactRow ? 56 : 70,
            child: LText(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compactRow ? 11.5 : 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Slider(
              value: clamped,
              min: widget.min,
              max: widget.max,
              onChangeStart: (v) {
                _dragRejected = false;
                _activeDragId = widget.onChangeStart(v);
                if (_activeDragId == null) {
                  _dragRejected = true;
                }
              },
              onChangeEnd: (v) {
                final id = _activeDragId;
                final rejected = _dragRejected;
                _activeDragId = null;
                _dragRejected = false;
                if (!rejected && id != null && widget.validateDrag(id)) {
                  widget.onChangeEnd(v, id);
                } else {
                  widget.onCancelDrag?.call();
                  final synced = widget.value.clamp(widget.min, widget.max);
                  if (synced != _value) {
                    setState(() => _value = synced);
                  }
                }
              },
              onChanged: (v) {
                if (_dragRejected) return;
                final id = _activeDragId;
                if (id != null && !widget.validateDrag(id)) {
                  _dragRejected = true;
                  _activeDragId = null;
                  widget.onCancelDrag?.call();
                  final synced = widget.value.clamp(widget.min, widget.max);
                  if (synced != _value) {
                    setState(() => _value = synced);
                  }
                  return;
                }
                if (v != _value) {
                  setState(() => _value = v);
                }
                widget.onChanged(v);
              },
            ),
          ),
          SizedBox(
            width: compactRow ? 36 : 42,
            child: InkWell(
              onTap: () async {
                final updated = await widget.onTapValue(clamped);
                if (updated != null && mounted) {
                  setState(() => _value = updated.clamp(widget.min, widget.max));
                }
              },
              child: Text(
                labelText,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PageInsertDivider extends StatefulWidget {
  const _PageInsertDivider({
    super.key,
    required this.tooltip,
    required this.onPressed,
    this.compact = false,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final bool compact;

  @override
  State<_PageInsertDivider> createState() => _PageInsertDividerState();
}

class _PageInsertDividerState extends State<_PageInsertDivider> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final active = _hovered;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Tooltip(
        message: widget.tooltip,
        waitDuration: const Duration(milliseconds: 250),
        child: InkWell(
          onTap: widget.onPressed,
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            height: widget.compact ? 22 : 20,
            child: Row(
              children: [
                Expanded(
                  child: Divider(
                    height: 1,
                    thickness: active ? 1.5 : 1,
                    color: active ? AppColors.pink : AppColors.line,
                  ),
                ),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  padding: EdgeInsets.symmetric(
                    horizontal: active ? 8 : 5,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: active ? AppColors.blush : Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: active ? AppColors.pink : AppColors.line,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.add,
                        size: 12,
                        color: active ? AppColors.pink : AppColors.muted,
                      ),
                      if (active || widget.compact) ...[
                        const SizedBox(width: 2),
                        LText(
                          '插入图片',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: active ? AppColors.pink : AppColors.muted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: Divider(
                    height: 1,
                    thickness: active ? 1.5 : 1,
                    color: active ? AppColors.pink : AppColors.line,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
