import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'agent_activity_dialog.dart';
import 'app_theme.dart';
import 'app_settings.dart';
import 'app_localization.dart';
import 'custom_bubble_library.dart';
import 'mcp_bridge.dart';
import 'project_store.dart';
import 'settings_dialog.dart';
import 'text_context_menu.dart';
import 'workspace_screen.dart';
import 'update_service.dart';

class ProjectHubScreen extends StatefulWidget {
  const ProjectHubScreen({super.key});

  @override
  State<ProjectHubScreen> createState() => _ProjectHubScreenState();
}

class _ProjectHubScreenState extends State<ProjectHubScreen> {
  static const int _maxCachedThumbnails = 48;

  List<LocalProjectSummary> _projects = const [];
  bool _loading = true;
  bool _openingProject = false;
  bool _pollingUpdate = false;
  String? _loadError;
  AppSettings _settings = const AppSettings();
  AppUpdateInfo? _updateInfo;
  Timer? _updatePoll;
  final Map<String, ({String key, Uint8List bytes})> _thumbnailCache = {};
  final Set<String> _thumbnailLoading = <String>{};
  final Map<String, String> _thumbnailMissing = <String, String>{};
  final Object _mcpRegistrationToken = Object();

  @override
  void initState() {
    super.initState();
    AppLocaleController.instance.addListener(_onLocaleChanged);
    McpBridgeController.instance.registerHubHandler(
      _handleHubMcpCommand,
      token: _mcpRegistrationToken,
    );
    _refresh();
    _loadSettings();
    _checkUpdates();
  }

  void _onLocaleChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    AppLocaleController.instance.removeListener(_onLocaleChanged);
    McpBridgeController.instance.unregisterHubHandler(
      _handleHubMcpCommand,
      token: _mcpRegistrationToken,
    );
    _updatePoll?.cancel();
    super.dispose();
  }

  Future<Map<String, dynamic>> _handleHubMcpCommand(
    String tool,
    Map<String, dynamic> args,
  ) async {
    switch (tool) {
      case 'get_app_state':
        final projects = await listLocalProjects();
        return {
          'screen': 'project_hub',
          'projectCount': projects.length,
          'customBubbleCount': CustomBubbleLibrary.instance.styles.length,
          'projects': [
            for (final p in projects)
              {
                'id': p.id,
                'name': p.name,
                'updatedAt': p.updatedAt.toUtc().toIso8601String(),
                'hasData': p.hasData,
              },
          ],
          'summary': '当前位于项目中心，共 ${projects.length} 个本地工程',
        };

      case 'list_projects':
        final projects = await _refresh();
        return {
          'count': projects.length,
          'projects': [
            for (final p in projects)
              {
                'id': p.id,
                'name': p.name,
                'updatedAt': p.updatedAt.toUtc().toIso8601String(),
                'hasData': p.hasData,
              },
          ],
          'summary': '列出 ${projects.length} 个本地工程',
        };

      case 'create_project':
        final rawName = args['name']?.toString().trim() ?? '';
        final name = rawName.isEmpty ? _defaultName(DateTime.now()) : rawName;
        final open = args['open'] != false;
        final lockOwner =
            'hub:create:${DateTime.now().microsecondsSinceEpoch}';
        var lockedWorkspaceForSwitch = false;
        if (open && mounted && Navigator.of(context).canPop()) {
          // R05, F06 & R4-H03: Freeze and flush active workspace under a unique
          // transaction owner BEFORE creating/switching.
          await McpBridgeController.instance.flushActiveWorkspaceBeforeSwitch(
            lockAfterFlush: true,
            lockOwner: lockOwner,
          );
          lockedWorkspaceForSwitch = true;
        }
        late LocalProjectSummary project;
        try {
          project = await createLocalProject(name);
          await _refresh();
          if (open && mounted) {
            if (Navigator.of(context).canPop()) {
              // F06: Final re-flush check right before destroying old route.
              await McpBridgeController.instance
                  .flushActiveWorkspaceBeforeSwitch(
                lockAfterFlush: true,
                lockOwner: lockOwner,
              );
              if (mounted && Navigator.of(context).canPop()) {
                Navigator.of(context).popUntil((route) => route.isFirst);
                await McpBridgeController.instance.waitForWorkspaceDisposed();
                lockedWorkspaceForSwitch = false;
              }
            }
            if (mounted) {
              unawaited(_openProject(project));
              await McpBridgeController.instance
                  .waitForWorkspaceReady(project.id);
            }
          }
        } catch (_) {
          if (lockedWorkspaceForSwitch) {
            McpBridgeController.instance
                .unlockActiveWorkspaceSwitch(lockOwner: lockOwner);
            lockedWorkspaceForSwitch = false;
          }
          rethrow;
        } finally {
          if (lockedWorkspaceForSwitch) {
            McpBridgeController.instance
                .unlockActiveWorkspaceSwitch(lockOwner: lockOwner);
          }
        }
        return {
          'projectId': project.id,
          'projectName': project.name,
          'opened': open,
          'summary': '已新建工程「${project.name}」${open ? '并打开工作区' : ''}',
        };

      case 'open_project':
        final projects = await listLocalProjects();
        final targetId = args['projectId']?.toString().trim();
        final targetName = args['name']?.toString().trim();
        LocalProjectSummary? matched;
        if (targetId != null && targetId.isNotEmpty) {
          for (final p in projects) {
            if (p.id == targetId) {
              matched = p;
              break;
            }
          }
        }
        if (matched == null && targetName != null && targetName.isNotEmpty) {
          for (final p in projects) {
            if (p.name == targetName) {
              matched = p;
              break;
            }
          }
          matched ??= projects
              .where((p) =>
                  p.name.toLowerCase().contains(targetName.toLowerCase()))
              .firstOrNull;
        }
        if (matched == null) {
          throw StateError('未找到匹配的工程（projectId=$targetId, name=$targetName）');
        }
        if (mounted) {
          final lockOwner =
              'hub:open:${matched.id}:${DateTime.now().microsecondsSinceEpoch}';
          var lockedForOpen = false;
          try {
            if (Navigator.of(context).canPop()) {
              await McpBridgeController.instance
                  .flushActiveWorkspaceBeforeSwitch(
                lockAfterFlush: true,
                lockOwner: lockOwner,
              );
              lockedForOpen = true;
              if (!mounted) {
                return {
                  'projectId': matched.id,
                  'projectName': matched.name,
                  'summary': '已打开工程「${matched.name}」',
                };
              }
              Navigator.of(context).popUntil((route) => route.isFirst);
              await McpBridgeController.instance.waitForWorkspaceDisposed();
              lockedForOpen = false;
            }
            if (mounted) {
              unawaited(_openProject(matched));
              await McpBridgeController.instance
                  .waitForWorkspaceReady(matched.id);
            }
          } finally {
            if (lockedForOpen) {
              McpBridgeController.instance
                  .unlockActiveWorkspaceSwitch(lockOwner: lockOwner);
            }
          }
        }
        return {
          'projectId': matched.id,
          'projectName': matched.name,
          'summary': '已打开工程「${matched.name}」',
        };

      case 'delete_project':
        final projectId = args['projectId']?.toString().trim() ?? '';
        if (projectId.isEmpty) throw ArgumentError('缺少 projectId');
        final projects = await listLocalProjects();
        final existing =
            projects.where((p) => p.id == projectId).firstOrNull;
        if (existing == null) throw StateError('未找到工程：$projectId');
        // H8-04: Pin workspace token + projectId and re-verify AFTER waiting
        // for any in-flight open/restore transaction so deleting old project A
        // while Ctrl+O opens project B can NEVER close or suppress B!
        final initialToken =
            McpBridgeController.instance.activeWorkspaceLifecycleToken;
        final initiallyDeletingActive =
            McpBridgeController.instance.activeWorkspaceProjectId == projectId;
        var suspendedActiveWorkspace = false;
        if (initiallyDeletingActive) {
          // F07 & H8-04: Suspend autosaves & freeze edits ONLY if the workspace
          // is STILL open on `projectId` after any active open/restore settles.
          suspendedActiveWorkspace = await McpBridgeController.instance
              .suspendActiveWorkspaceForDelete(targetProjectId: projectId);
        }
        final stillDeletingSameWorkspace = suspendedActiveWorkspace &&
            identical(
              McpBridgeController.instance.activeWorkspaceLifecycleToken,
              initialToken,
            ) &&
            McpBridgeController.instance.activeWorkspaceProjectId == projectId;
        try {
          await deleteLocalProject(projectId);
        } catch (_) {
          if (stillDeletingSameWorkspace) {
            McpBridgeController.instance
                .resumeActiveWorkspaceAfterDeleteFailed();
          }
          rethrow;
        }
        if (stillDeletingSameWorkspace) {
          await McpBridgeController.instance.closeActiveWorkspaceWithoutSaving(
            expectedProjectId: projectId,
            expectedToken: initialToken,
          );
        }
        await _refresh();
        return {
          'deletedProjectId': projectId,
          'projectName': existing.name,
          'summary': '已删除工程「${existing.name}」',
        };

      case 'rename_project':
        final projectId = args['projectId']?.toString().trim() ?? '';
        final newName = args['name']?.toString().trim() ?? '';
        if (projectId.isEmpty || newName.isEmpty) {
          throw ArgumentError('重命名工程需要有效的 projectId 和 name');
        }
        final manifest = await loadLocalProjectManifest(projectId);
        if (manifest != null) {
          await saveLocalProjectManifest(
            projectId,
            newName,
            manifest,
            recordHistory: false,
            preValidated: false,
          );
        } else {
          final data = await loadLocalProject(projectId);
          if (data != null) {
            await saveLocalProject(
              projectId,
              newName,
              data,
              recordHistory: false,
              preValidated: false,
            );
          } else {
            throw StateError('工程尚未有保存数据，请先打开该工程后再重命名');
          }
        }
        await _refresh();
        return {
          'projectId': projectId,
          'projectName': newName,
          'summary': '已将工程重命名为「$newName」',
        };

      default:
        throw UnsupportedError('项目中心不支持指令：$tool');
    }
  }

  void _startUpdatePolling(Duration interval, {bool onlyDownloading = false}) {
    _updatePoll?.cancel();
    _updatePoll = Timer.periodic(interval, (_) async {
      if (_pollingUpdate) return;
      _pollingUpdate = true;
      try {
        final next = await getAppUpdateStatus();
        if (!mounted) return;
        setState(() => _updateInfo = next);
        final keepPolling = onlyDownloading
            ? next.state == 'downloading'
            : const {'checking', 'available', 'downloading'}
                .contains(next.state);
        if (!keepPolling) {
          _updatePoll?.cancel();
        }
      } catch (_) {
        _updatePoll?.cancel();
      } finally {
        _pollingUpdate = false;
      }
    });
  }

  Future<void> _checkUpdates({bool manual = false}) async {
    try {
      final info = await checkForAppUpdate();
      if (!mounted) return;
      setState(() => _updateInfo = info);
      if (info.state == 'downloading') {
        _startUpdatePolling(const Duration(seconds: 1));
      } else if (manual && info.state == 'upToDate') {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: LText('当前已经是最新版本 ${info.currentVersion}'),
            duration: const Duration(milliseconds: 1200),
          ),
        );
      }
    } catch (_) {
      // Update check failure should never crash ProjectHub.
    }
  }

  Future<void> _downloadUpdate() async {
    try {
      final info = await downloadAppUpdate();
      if (!mounted) return;
      setState(() => _updateInfo = info);
      if (info.state != 'downloading') return;
      _startUpdatePolling(const Duration(seconds: 2), onlyDownloading: true);
    } catch (_) {
      // Handled gracefully.
    }
  }

  Widget _updateBanner() {
    final info = _updateInfo;
    if (info == null || !info.shouldShow) return const SizedBox.shrink();
    final downloaded = info.state == 'downloaded';
    final available = info.state == 'available';
    final external = !info.installSupported || info.state == 'external';
    final isCnb = info.effectiveSource == updateSourceCnb;
    final progress = info.progress.clamp(0, 100).round();
    final title = downloaded
        ? '新版本 ${info.latestVersion} 已准备完成'
        : external
            ? '发现新版本 ${info.latestVersion}'
            : available
                ? '发现新版本 ${info.latestVersion}'
                : '正在下载新版本 ${info.latestVersion} · $progress%';
    final description = downloaded
        ? '点击后将关闭软件、安装更新并重新启动。项目数据不会被删除。'
        : external
            ? (isCnb
                ? '当前平台请前往 CNB.cool 中国站镜像免登录高速下载最新版本。'
                : '当前平台请前往 GitHub Releases 下载最新版本。')
            : available
                ? '检测完成。只有点击下载后才会获取安装包，不再启动即后台下载。'
                : '安装包正在后台下载，完成后可以直接在软件内安装。';
    final action = downloaded || external || available
        ? FilledButton.icon(
            onPressed: available
                ? _downloadUpdate
                : () => installOrOpenAppUpdate(info),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: AppColors.pink,
            ),
            icon: Icon(
              downloaded
                  ? Icons.restart_alt
                  : available
                      ? Icons.download_outlined
                      : Icons.open_in_new,
            ),
            label: LText(
              downloaded
                  ? '立即安装并重启'
                  : available
                      ? '下载更新'
                      : (isCnb ? '前往 CNB.cool 更新' : '前往 GitHub 更新'),
            ),
          )
        : LinearProgressIndicator(
            value: info.progress > 0 ? info.progress / 100 : null,
            minHeight: 8,
            color: Colors.white,
            backgroundColor: Colors.white30,
            borderRadius: BorderRadius.circular(8),
          );
    final message = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.system_update_alt, color: Colors.white, size: 26),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LText(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 2),
              LText(
                description,
                style: const TextStyle(color: Colors.white, fontSize: 11),
              ),
            ],
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 600;
        return Container(
          width: double.infinity,
          color: AppColors.pink,
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 12 : 24,
            vertical: compact ? 10 : 13,
          ),
          child: compact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    message,
                    const SizedBox(height: 9),
                    action,
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: message),
                    const SizedBox(width: 16),
                    ConstrainedBox(
                      constraints:
                          const BoxConstraints(minWidth: 160, maxWidth: 260),
                      child: action,
                    ),
                  ],
                ),
        );
      },
    );
  }

  Future<void> _loadSettings() async {
    try {
      final settings = await loadAppSettings();
      if (mounted) setState(() => _settings = settings);
    } catch (error) {
      _showSettingsLoadError(error);
    }
  }

  Future<void> _showSettings() async {
    try {
      final settings = await loadAppSettings();
      if (!mounted) return;
      setState(() => _settings = settings);
    } catch (error) {
      // Keep the last confirmed defaults available when storage is temporarily
      // unavailable; a failed read must not make the settings entry unusable.
      _showSettingsLoadError(error);
    }
    if (!mounted) return;
    final result = await showAppSettingsDialog(
      context,
      _settings,
      onAiBubblePolicySaved: (policy) {
        if (mounted) {
          setState(() => _settings = _settings.copyWith(aiBubblePolicy: policy));
        }
      },
    );
    if (result != null && mounted) setState(() => _settings = result.settings);
  }

  void _showSettingsLoadError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(trArgs('设置读取失败：{error}', {'error': error})),
      duration: const Duration(seconds: 3),
    ));
  }

  Future<List<LocalProjectSummary>> _refresh() async {
    try {
      final projects = await listLocalProjects();
      if (!mounted) return projects;
      final activeIds = projects.map((project) => project.id).toSet();
      _thumbnailCache.removeWhere((id, _) => !activeIds.contains(id));
      _thumbnailMissing.removeWhere((id, _) => !activeIds.contains(id));
      for (final project in projects) {
        final cached = _thumbnailCache[project.id];
        final expectedKey = _thumbnailCacheKey(project);
        if (cached != null && cached.key != expectedKey) {
          _thumbnailCache.remove(project.id);
        }
        final missingKey = _thumbnailMissing[project.id];
        if (missingKey != null && missingKey != expectedKey) {
          _thumbnailMissing.remove(project.id);
        }
      }
      setState(() {
        _projects = projects;
        _loading = false;
        _loadError = null;
      });
      return projects;
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = error.toString();
        });
      }
      return _projects;
    }
  }

  String _thumbnailCacheKey(LocalProjectSummary project) {
    final encoded = project.thumbnailBase64;
    if (encoded != null && encoded.isNotEmpty) return 'b64:$encoded';
    return 'ext:${project.thumbnailVersion ?? project.updatedAt.millisecondsSinceEpoch}';
  }

  void _cacheThumbnail(String projectId, String key, Uint8List bytes) {
    _thumbnailCache.remove(projectId);
    _thumbnailCache[projectId] = (key: key, bytes: bytes);
    while (_thumbnailCache.length > _maxCachedThumbnails) {
      _thumbnailCache.remove(_thumbnailCache.keys.first);
    }
  }

  Uint8List? _thumbnailFor(LocalProjectSummary project) {
    final expectedKey = _thumbnailCacheKey(project);
    final cached = _thumbnailCache[project.id];
    if (cached != null && cached.key == expectedKey) {
      // Touch LRU position without mutating during build when already latest.
      return cached.bytes;
    }
    final encoded = project.thumbnailBase64;
    if (encoded != null && encoded.isNotEmpty) {
      try {
        final bytes = base64Decode(encoded);
        _cacheThumbnail(project.id, expectedKey, bytes);
        return bytes;
      } catch (_) {
        _thumbnailCache.remove(project.id);
        return null;
      }
    }
    if (!project.hasThumbnail ||
        _thumbnailMissing[project.id] == expectedKey ||
        _thumbnailLoading.contains(project.id)) {
      return null;
    }
    _thumbnailLoading.add(project.id);
    unawaited(_loadExternalThumbnail(project.id, expectedKey));
    return null;
  }

  Future<void> _loadExternalThumbnail(String projectId, String key) async {
    try {
      final bytes = await loadLocalProjectThumbnail(projectId);
      if (!mounted) return;
      if (bytes != null && bytes.isNotEmpty) {
        _thumbnailMissing.remove(projectId);
        _cacheThumbnail(projectId, key, bytes);
        setState(() {});
      } else {
        _thumbnailMissing[projectId] = key;
      }
    } catch (_) {
      _thumbnailMissing[projectId] = key;
    } finally {
      _thumbnailLoading.remove(projectId);
    }
  }

  String _defaultName(DateTime value) {
    String two(int number) => number.toString().padLeft(2, '0');
    return '${tr('项目')} ${value.year}-${two(value.month)}-${two(value.day)} '
        '${two(value.hour)}-${two(value.minute)}-${two(value.second)}';
  }

  Future<void> _createProject() async {
    final controller = TextEditingController();
    final route = DialogRoute<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: LText('新建项目'),
        content: SizedBox(
          width: 430,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LText('可以输入项目名；留空会自动按创建时间命名。'),
              const SizedBox(height: 14),
              TextField(
                controller: controller,
                autofocus: true,
                maxLength: 60,
                contextMenuBuilder: buildAppTextContextMenu,
                decoration: InputDecoration(
                  labelText: tr('项目名称（可选）'),
                  hintText: tr('例如：第 01 话 初遇'),
                ),
                onSubmitted: (_) =>
                    Navigator.pop(context, controller.text.trim()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: LText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: LText('创建项目'),
          ),
        ],
      ),
    );
    unawaited(route.completed.whenComplete(controller.dispose));
    final name = await Navigator.of(context, rootNavigator: true).push(route);
    if (name == null || !mounted) return;
    try {
      final project = await createLocalProject(
        name.isEmpty ? _defaultName(DateTime.now()) : name,
      );
      if (!mounted) return;
      await _openProject(project);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(trArgs('创建项目失败：{error}', {'error': error})),
        duration: const Duration(seconds: 3),
      ));
    }
  }

  Future<void> _openProject(LocalProjectSummary project) async {
    if (_openingProject) return;
    _openingProject = true;
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => WorkspaceScreen(
            projectId: project.id,
            projectName: project.name,
            onExitToProjects: () => Navigator.pop(context),
          ),
        ),
      );
    } finally {
      _openingProject = false;
    }
    if (mounted) await _refresh();
  }

  Future<void> _deleteProject(LocalProjectSummary project) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: LText('删除项目？'),
        content: Text(
          trArgs(
            '“{name}”及其本地图片、字幕和排版将被永久删除。',
            {'name': project.name},
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: LText('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.pink),
            onPressed: () => Navigator.pop(context, true),
            child: LText('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await deleteLocalProject(project.id);
      await _refresh();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(trArgs('删除项目失败：{error}', {'error': error})),
        duration: const Duration(seconds: 3),
      ));
    }
  }

  String _updatedLabel(DateTime value) {
    final local = value.toLocal();
    String two(int number) => number.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  Widget _coverPlaceholder() => Container(
        width: 96,
        height: 96,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: AppColors.blush,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.auto_stories_outlined, color: AppColors.pink),
            const SizedBox(height: 5),
            LText(
              '暂无首图',
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.muted, fontSize: 10),
            ),
          ],
        ),
      );

  Widget _projectCover(LocalProjectSummary project) {
    final thumbnail = _thumbnailFor(project);
    if (thumbnail != null) {
      return Semantics(
        label: trArgs('项目第一张图片：{name}', {'name': project.name}),
        image: true,
        child: Stack(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.memory(
                thumbnail,
                width: 96,
                height: 96,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, __, ___) => _coverPlaceholder(),
              ),
            ),
            Positioned(
              left: 6,
              bottom: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(.72),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: LText(
                  '首图',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return _coverPlaceholder();
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 680;
    return Scaffold(
      backgroundColor: AppColors.paper,
      body: SafeArea(
        child: Column(
          children: [
            _updateBanner(),
            Container(
              height: compact ? 72 : 92,
              padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 24),
              decoration: const BoxDecoration(
                color: AppColors.panel,
                border: Border(bottom: BorderSide(color: AppColors.line)),
              ),
              child: Row(
                children: [
                  ClipOval(
                    child: Image.asset(
                      'assets/mascot.png',
                      width: compact ? 48 : 58,
                      height: compact ? 48 : 58,
                      fit: BoxFit.cover,
                    ),
                  ),
                  SizedBox(width: compact ? 10 : 14),
                  Expanded(
                    child: compact
                        ? LText(
                            '浪白漫画字幕工坊',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w900,
                            ),
                          )
                        : Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              LText(
                                '浪白漫画字幕工坊',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 23,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              LText(
                                '本地项目 · 图片与字幕不会上传',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.pink,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                  ),
                  if (compact)
                    IconButton.filled(
                      onPressed: _createProject,
                      tooltip: tr('新建项目'),
                      icon: const Icon(Icons.add),
                    )
                  else ...[
                    FilledButton.icon(
                      onPressed: _createProject,
                      icon: const Icon(Icons.add),
                      label: LText('新建项目'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  AgentActivityButton(
                    compact: compact,
                    onPressed: () => showAgentActivityDialog(
                      context,
                      onOpenSettings: _showSettings,
                    ),
                  ),
                  IconButton(
                    onPressed: () => _checkUpdates(manual: true),
                    tooltip: tr('检查更新'),
                    icon: const Icon(Icons.system_update_alt),
                  ),
                  IconButton(
                    onPressed: _showSettings,
                    tooltip: tr('设置'),
                    icon: const Icon(Icons.settings_outlined),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _loadError != null && _projects.isEmpty
                      ? Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(24),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 460),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.error_outline,
                                      size: 42, color: AppColors.pink),
                                  const SizedBox(height: 12),
                                  LText(
                                    '无法读取本地项目列表',
                                    style: const TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    _loadError!,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                        color: AppColors.muted, fontSize: 12),
                                  ),
                                  const SizedBox(height: 16),
                                  FilledButton.icon(
                                    onPressed: () {
                                      setState(() => _loading = true);
                                      _refresh();
                                    },
                                    icon: const Icon(Icons.refresh),
                                    label: LText('重试'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      : _projects.isEmpty
                          ? _emptyState()
                          : _projectList(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyState() => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 82,
                  height: 82,
                  decoration: BoxDecoration(
                    color: AppColors.blush,
                    border: Border.all(color: AppColors.line),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Icon(
                    Icons.folder_copy_outlined,
                    size: 38,
                    color: AppColors.pink,
                  ),
                ),
                const SizedBox(height: 20),
                LText(
                  '还没有项目',
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 8),
                LText(
                  '每个项目独立保存图片、字幕和排版。创建后即可添加图片。',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.muted, height: 1.55),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _createProject,
                  icon: const Icon(Icons.add),
                  label: LText('创建第一个项目'),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _projectList() => LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 680;
          final columns = constraints.maxWidth >= 1120
              ? 3
              : constraints.maxWidth >= 720
                  ? 2
                  : 1;
          final textScale = MediaQuery.textScalerOf(context).scale(1.0);
          final cardHeight = (226.0 * textScale.clamp(1.0, 1.45)).ceilToDouble();
          return GridView.builder(
            padding: EdgeInsets.all(compact ? 12 : 24),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisExtent: cardHeight,
              crossAxisSpacing: 16,
              mainAxisSpacing: 16,
            ),
            itemCount: _projects.length,
            itemBuilder: (context, index) {
              final project = _projects[index];
              return Material(
                color: AppColors.panel,
                shape: RoundedRectangleBorder(
                  side: const BorderSide(color: AppColors.line),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: InkWell(
                  onTap: () => _openProject(project),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: EdgeInsets.all(compact ? 14 : 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            _projectCover(project),
                            const Spacer(),
                            IconButton(
                              onPressed: () => _deleteProject(project),
                              tooltip: tr('删除项目'),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Text(
                          project.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: normalizeAppFontStyle(const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          )),
                        ),
                        const Spacer(),
                        Row(
                          children: [
                            Icon(
                              project.hasData
                                  ? Icons.check_circle_outline
                                  : Icons.add_photo_alternate_outlined,
                              size: 16,
                              color: project.hasData
                                  ? AppColors.success
                                  : AppColors.muted,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: LText(
                                project.hasData ? '已有工程内容' : '等待添加图片',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppColors.muted,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _updatedLabel(project.updatedAt),
                              style: const TextStyle(
                                color: AppColors.muted,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      );
}
