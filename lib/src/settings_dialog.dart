import 'dart:async';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'agent_activity_dialog.dart';
import 'ai_bubble_policy.dart';
import 'app_settings.dart';
import 'app_localization.dart';
import 'export_naming.dart';
import 'font_library.dart';
import 'models.dart';
import 'text_context_menu.dart';
import 'update_service.dart';

/// A saved preference and an explicit, one-shot project edit request.
/// The project action is deliberately not persisted in [AppSettings].
class AppSettingsDialogResult {
  const AppSettingsDialogResult({
    required this.settings,
    this.applyTextSizeModeToCurrentProject = false,
  });

  final AppSettings settings;
  final bool applyTextSizeModeToCurrentProject;
}

Future<AppSettingsDialogResult?> showAppSettingsDialog(
  BuildContext context,
  AppSettings initial, {
  bool canApplyTextSizeModeToCurrentProject = false,
  void Function(AiBubblePolicy policy)? onAiBubblePolicySaved,
}) async {
  var settings = initial;
  var applyToCurrentProject = false;
  var exportNamingTouched = false;
  var updateSourceTouched = false;
  var saving = false;
  String? saveError;
  final formKey = GlobalKey<FormState>();
  // Lazily register LXGW WenKai (full Korean Hangul) only when Korean is
  // active or when the user approaches/opens the language dropdown, avoiding a
  // 25 MB background font decode on unrelated Settings visits.
  void ensureKoreanDropdownFont() {
    if (FontLibrary.instance.extendedFallbackLoaded) return;
    unawaited(
      FontLibrary.instance
          .ensureExtendedCjkFallbackLoaded()
          .catchError((Object _) {}),
    );
  }

  if (initial.languageCode == 'ko') {
    ensureKoreanDropdownFont();
  }
  return showDialog<AppSettingsDialogResult>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialogState) => PopScope(
        canPop: !saving,
        child: AlertDialog(
          title: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.settings_outlined),
                  const SizedBox(width: 10),
                  LText('设置'),
                ],
              ),
              if (saveError != null) ...[
                const SizedBox(height: 10),
                Text(
                  saveError!,
                  key: const ValueKey('settings-save-error'),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 13,
                  ),
                ),
              ],
            ],
          ),
          content: Form(
            key: formKey,
            child: SizedBox(
              width: 560,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LText(
                      '语言',
                      style: const TextStyle(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 8),
                    MouseRegion(
                      onEnter: (_) => ensureKoreanDropdownFont(),
                      child: ListenableBuilder(
                        listenable: FontLibrary.instance,
                        builder: (context, _) =>
                            DropdownButtonFormField<String>(
                          initialValue: AppLocaleController.languages.any(
                                  (o) => o.code == settings.languageCode)
                              ? settings.languageCode
                              : AppLocaleController.languages.first.code,
                          isExpanded: true,
                          onTap: ensureKoreanDropdownFont,
                          decoration: InputDecoration(
                            labelText: tr('界面与指南语言'),
                            prefixIcon: const Icon(Icons.language),
                          ),
                          items: [
                            for (final option in AppLocaleController.languages)
                              DropdownMenuItem(
                                value: option.code,
                                child: Text(option.nativeName),
                              ),
                          ],
                          onChanged: saving
                              ? null
                              : (value) {
                                  if (value == null) return;
                                  if (value == 'ko') {
                                    ensureKoreanDropdownFont();
                                  }
                                  setDialogState(() {
                                    settings =
                                        settings.copyWith(languageCode: value);
                                  });
                                },
                        ),
                      ),
                    ),
                    const Divider(height: 28),
                    LText(
                      '全局默认字号模式',
                      style: const TextStyle(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<TextSizeMode>(
                      key: const ValueKey('settings-default-text-size-mode'),
                      segments: [
                        ButtonSegment(
                          value: TextSizeMode.fit,
                          icon: const Icon(Icons.fit_screen),
                          label: LText('自动挡'),
                        ),
                        ButtonSegment(
                          value: TextSizeMode.fixed,
                          icon: const Icon(Icons.format_size),
                          label: LText('手动挡'),
                        ),
                      ],
                      selected: {settings.defaultTextSizeMode},
                      onSelectionChanged: saving
                          ? null
                          : (value) => setDialogState(() {
                                settings = settings.copyWith(
                                  defaultTextSizeMode: value.first,
                                );
                              }),
                    ),
                    const SizedBox(height: 10),
                    LText(
                      '默认只影响新建及未指定模式的新脚本对象；不会改变已保存、复制或明确指定模式的对象。',
                      style:
                          const TextStyle(color: Colors.black54, fontSize: 12),
                    ),
                    const SizedBox(height: 8),
                    if (settings.defaultTextSizeMode == TextSizeMode.fit)
                      Text(
                        trArgs('自动挡会在 {min}–{max} 内选取不溢出的最大字号', {
                          'min': TextStyleLimits.minFontSize.toInt(),
                          'max': TextStyleLimits.maxFontSize.toInt(),
                        }),
                      )
                    else
                      TextFormField(
                        key:
                            const ValueKey('settings-default-manual-font-size'),
                        initialValue: settings.defaultManualFontSize ==
                                settings.defaultManualFontSize.roundToDouble()
                            ? settings.defaultManualFontSize.toInt().toString()
                            : settings.defaultManualFontSize.toString(),
                        enabled: !saving,
                        contextMenuBuilder: buildAppTextContextMenu,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: InputDecoration(
                          labelText: tr('新建对象手动字号（8–200）'),
                          helperText: tr('手动挡严格使用该字号；调整文字框不会自动缩放文字。'),
                          helperMaxLines: 3,
                        ),
                        validator: (value) {
                          if (settings.defaultTextSizeMode !=
                              TextSizeMode.fixed) {
                            return null;
                          }
                          final number = double.tryParse(value?.trim() ?? '');
                          if (number == null ||
                              !number.isFinite ||
                              number < TextStyleLimits.minFontSize ||
                              number > TextStyleLimits.maxFontSize) {
                            return tr('请输入 8–200 之间的有效字号');
                          }
                          return null;
                        },
                        onChanged: (value) {
                          final number = double.tryParse(value.trim());
                          if (number != null &&
                              number.isFinite &&
                              number >= TextStyleLimits.minFontSize &&
                              number <= TextStyleLimits.maxFontSize) {
                            // Do not rebuild this field while a user is typing.
                            settings = settings.copyWith(
                              defaultManualFontSize: number,
                            );
                          }
                        },
                      ),
                    if (canApplyTextSizeModeToCurrentProject) ...[
                      const SizedBox(height: 8),
                      CheckboxListTile(
                        key: const ValueKey(
                          'settings-apply-text-size-mode-to-project',
                        ),
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: LText('同时应用到当前项目全部文字和气泡'),
                        subtitle: LText(
                          '仅修改当前项目，可撤销，不改其他项目。自动挡上限200；切手动保留各对象当前可见字号，不使用上面的新建字号。实际改变的对象会解除文字样式关联。',
                        ),
                        value: applyToCurrentProject,
                        onChanged: saving
                            ? null
                            : (value) => setDialogState(() {
                                  applyToCurrentProject = value == true;
                                }),
                      ),
                    ],
                    const Divider(height: 28),
                    LText(
                      '保存与导出',
                      style: const TextStyle(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 10),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.folder_outlined),
                      title: Text(
                        settings.exportDirectory.isEmpty
                            ? tr('尚未设置默认保存目录')
                            : settings.exportDirectory,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: LText('批量成图会以 PNG 图片直接写入这里，不再生成 ZIP'),
                      trailing: OutlinedButton(
                        onPressed: saving
                            ? null
                            : () async {
                                final directory = await chooseExportDirectory();
                                if (directory != null && context.mounted) {
                                  setDialogState(() {
                                    settings = settings.copyWith(
                                      exportDirectory: directory,
                                    );
                                  });
                                }
                              },
                        child: LText('选择目录'),
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: LText('每次导出都询问保存位置'),
                      subtitle: LText('关闭后直接写入上面的默认目录'),
                      value: settings.askExportLocation,
                      onChanged: saving
                          ? null
                          : (value) => setDialogState(() {
                                settings =
                                    settings.copyWith(askExportLocation: value);
                              }),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: LText('导出文件添加 0001、0002 序号'),
                      subtitle: LText('关闭后保留原文件名；也可在「批量导出」弹窗自定义命名格式与预设'),
                      value: settings.numberedExportNames,
                      onChanged: saving
                          ? null
                          : (value) => setDialogState(() {
                                final targetPresetId = value
                                    ? 'builtin-numbered'
                                    : 'builtin-original';
                                final targetRule = value
                                    ? ExportNamingRule.defaultNumbered
                                    : ExportNamingRule.defaultOriginal;
                                exportNamingTouched = true;
                                settings = settings.copyWith(
                                  numberedExportNames: value,
                                  exportNaming: settings.exportNaming.copyWith(
                                    activePresetId: targetPresetId,
                                    activeRule: targetRule,
                                  ),
                                );
                              }),
                    ),
                    const SizedBox(height: 6),
                    Builder(
                      builder: (context) {
                        final activePresetId = settings.exportNaming
                            .effectivePresetId(
                              fallbackNumbered: settings.numberedExportNames,
                            );
                        return DropdownButtonFormField<String>(
                          key: ValueKey(
                              'settings-export-preset-$activePresetId'),
                          initialValue:
                              activePresetId.isEmpty ? null : activePresetId,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: tr('默认导出命名预设'),
                            helperText: tr('可在批量导出弹窗新建/保存更多预设'),
                            hintText: tr('当前使用自定义命名格式'),
                          ),
                          items: [
                            for (final preset
                                in settings.exportNaming.allPresets)
                              DropdownMenuItem<String>(
                                value: preset.id,
                                child: Text(
                                  preset.builtIn
                                      ? preset.name
                                      : '★ ${preset.name}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: saving
                              ? null
                              : (presetId) {
                                  if (presetId == null) return;
                                  final chosen = settings
                                      .exportNaming.allPresets
                                      .where((p) => p.id == presetId)
                                      .firstOrNull;
                                  if (chosen == null) return;
                                  setDialogState(() {
                                    final nextNumbered =
                                        chosen.id == 'builtin-original'
                                            ? false
                                            : chosen.id == 'builtin-numbered'
                                                ? true
                                                : settings.numberedExportNames;
                                    exportNamingTouched = true;
                                    settings = settings.copyWith(
                                      numberedExportNames: nextNumbered,
                                      exportNaming:
                                          settings.exportNaming.copyWith(
                                        activePresetId: chosen.id,
                                        activeRule: chosen.rule,
                                      ),
                                    );
                                  });
                                },
                        );
                      },
                    ),
                    const Divider(height: 28),
                    McpSettingsSection(
                      onAiBubblePolicyChanged: (policy) {
                        onAiBubblePolicySaved?.call(policy);
                        setDialogState(() {
                          settings = settings.copyWith(aiBubblePolicy: policy);
                        });
                      },
                    ),
                    const Divider(height: 28),
                    _UpdateSettingsSection(
                      updateSource: settings.updateSource,
                      onUpdateSourceChanged: (nextSource, {bool userInitiated = false}) {
                        setDialogState(() {
                          if (userInitiated) updateSourceTouched = true;
                          settings = settings.copyWith(updateSource: nextSource);
                        });
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(context),
              child: LText('取消'),
            ),
            FilledButton(
              key: const ValueKey('settings-save'),
              onPressed: saving
                  ? null
                  : () async {
                      if (saving) return;
                      if (!(formKey.currentState?.validate() ?? false)) return;
                      setDialogState(() {
                        saving = true;
                        saveError = null;
                      });
                      try {
                        // R25: Perform serialized load -> field-level merge -> save
                        // transaction so concurrent MCP/preset writes never clobber.
                        final toSave = await updateAppSettings((latest) {
                          final mergedExportNaming = exportNamingTouched
                              ? latest.exportNaming.copyWith(
                                  activePresetId:
                                      settings.exportNaming.activePresetId,
                                  clearActivePresetId:
                                      settings.exportNaming.activePresetId ==
                                          null,
                                  activeRule: settings.exportNaming.activeRule,
                                )
                              : latest.exportNaming;
                          return latest.copyWith(
                            languageCode: settings.languageCode,
                            defaultTextSizeMode: settings.defaultTextSizeMode,
                            defaultManualFontSize:
                                settings.defaultManualFontSize,
                            exportDirectory: settings.exportDirectory,
                            askExportLocation: settings.askExportLocation,
                            numberedExportNames: settings.numberedExportNames,
                            exportNaming: mergedExportNaming,
                            updateSource: updateSourceTouched
                                ? settings.updateSource
                                : latest.updateSource,
                          );
                        });
                        AppLocaleController.instance
                            .setLanguage(toSave.languageCode);
                        if (context.mounted) {
                          Navigator.pop(
                            context,
                            AppSettingsDialogResult(
                              settings: toSave,
                              applyTextSizeModeToCurrentProject:
                                  canApplyTextSizeModeToCurrentProject &&
                                      applyToCurrentProject,
                            ),
                          );
                        }
                      } catch (error) {
                        if (!context.mounted) return;
                        setDialogState(() {
                          saving = false;
                          saveError = trArgs('保存设置失败：{error}', {
                            'error': error,
                          });
                        });
                      }
                    },
              child: saving
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: tr('正在保存设置…'),
                      ),
                    )
                  : LText('保存设置'),
            ),
          ],
        ),
      ),
    ),
  );
}

class _UpdateSettingsSection extends StatefulWidget {
  const _UpdateSettingsSection({
    required this.updateSource,
    required this.onUpdateSourceChanged,
  });

  final String updateSource;
  final void Function(String source, {bool userInitiated})
      onUpdateSourceChanged;

  @override
  State<_UpdateSettingsSection> createState() => _UpdateSettingsSectionState();
}

class _UpdateSettingsSectionState extends State<_UpdateSettingsSection> {
  Timer? _pollTimer;
  AppUpdateInfo? _info;
  String _currentVersion = '读取中';
  late String _selectedSource;
  bool _checking = false;
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    _selectedSource = normalizeUpdateSource(widget.updateSource);
    _loadStatus();
  }

  @override
  void didUpdateWidget(covariant _UpdateSettingsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final normalized = normalizeUpdateSource(widget.updateSource);
    if (normalized != _selectedSource) {
      _selectedSource = normalized;
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    try {
      final package = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() => _currentVersion = package.version);
      final info = await getAppUpdateStatus();
      if (!mounted) return;
      _updateInfo(info);
    } catch (_) {
      // Ignore update status errors.
    }
  }

  Future<void> _changeUpdateSource(String source) async {
    final normalized = normalizeUpdateSource(source);
    setState(() => _selectedSource = normalized);
    widget.onUpdateSourceChanged(normalized, userInitiated: true);
    final updated = await setAppUpdateSource(normalized);
    if (!mounted) return;
    if (updated != null) {
      _updateInfo(updated);
    }
  }

  Future<void> _checkForUpdates() async {
    setState(() => _checking = true);
    try {
      final info = await checkForAppUpdate(preferredSource: _selectedSource);
      if (!mounted) return;
      _updateInfo(info);
    } catch (_) {
      // Fall through to reset _checking.
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _downloadUpdate() async {
    try {
      final info = await downloadAppUpdate(preferredSource: _selectedSource);
      if (!mounted) return;
      _updateInfo(info);
    } catch (_) {
      // Ignore download start errors.
    }
  }

  Future<void> _cancelDownload() async {
    try {
      final info = await cancelAppUpdateDownload();
      if (!mounted) return;
      _updateInfo(info);
    } catch (_) {
      // Ignore cancel errors.
    }
  }

  void _syncSelectedSourceFromInfo(AppUpdateInfo info) {
    final nextSource = normalizeUpdateSource(info.updateSource);
    if (nextSource != _selectedSource) {
      _selectedSource = nextSource;
      widget.onUpdateSourceChanged(nextSource, userInitiated: false);
    }
  }

  void _updateInfo(AppUpdateInfo info) {
    setState(() {
      _info = info;
      _syncSelectedSourceFromInfo(info);
    });
    if (!const {'checking', 'downloading'}.contains(info.state)) {
      _pollTimer?.cancel();
      return;
    }
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (_polling) return;
      _polling = true;
      try {
        final next = await getAppUpdateStatus();
        if (!mounted) return;
        setState(() {
          _info = next;
          _syncSelectedSourceFromInfo(next);
        });
        if (!const {'checking', 'downloading'}.contains(next.state)) {
          _pollTimer?.cancel();
        }
      } catch (_) {
        _pollTimer?.cancel();
      } finally {
        _polling = false;
      }
    });
  }

  String get _statusText {
    final info = _info;
    if (_checking || info?.state == 'checking') return '正在检测更新…';
    if (info == null) return '正在读取更新状态…';
    final sourceLabel = updateSourceDisplayName(info.effectiveSource);
    final switchPrefix = info.switchedFrom != null
        ? '（已自动切换并记住 $sourceLabel）'
        : '';
    return switch (info.state) {
      'available' => '发现 ${info.latestVersion}，等待你确认下载$switchPrefix',
      'downloading' =>
        '正在从 $sourceLabel 下载 ${info.latestVersion} · ${info.progress.clamp(0, 100).round()}%',
      'downloaded' => '${info.latestVersion} 已下载并校验完成，可以立即安装$switchPrefix',
      'external' => info.effectiveSource == updateSourceCnb
          ? '发现 ${info.latestVersion}，当前平台需前往 CNB.cool 更新$switchPrefix'
          : '发现 ${info.latestVersion}，当前平台需前往 GitHub 更新$switchPrefix',
      'upToDate' => '当前已经是最新版本$switchPrefix',
      'error' => info.message.isEmpty ? '检测更新失败，请稍后重试' : info.message,
      _ => '尚未检测更新',
    };
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final canInstall = info?.state == 'downloaded';
    final canDownload =
        info?.state == 'available' && info?.installSupported == true;
    final isDownloading = info?.state == 'downloading';
    final openExternal = info?.state == 'external';
    final isCnbActive = info?.effectiveSource == updateSourceCnb;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LText(
          '软件与更新',
          style: const TextStyle(fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: const ValueKey('settings-update-source'),
          initialValue: _selectedSource,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: tr('更新源'),
            helperText: tr('默认走 GitHub；失败时自动切换另一官方源并记住可用源'),
            helperMaxLines: 2,
            prefixIcon: const Icon(Icons.cloud_download_outlined),
          ),
          items: [
            DropdownMenuItem(
              value: updateSourceGitHub,
              child: Text(
                tr('GitHub 官方源（默认）'),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            DropdownMenuItem(
              value: updateSourceCnb,
              child: Text(
                tr('CNB.cool 中国站镜像（免登录高速）'),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
          onChanged: (_checking || isDownloading)
              ? null
              : (value) {
                  if (value != null) {
                    unawaited(_changeUpdateSource(value));
                  }
                },
        ),
        const SizedBox(height: 10),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.system_update_alt),
          title: LText('浪白漫画字幕工坊 $_currentVersion'),
          subtitle: LText(_statusText),
          trailing: isDownloading
              ? OutlinedButton.icon(
                  onPressed: _cancelDownload,
                  icon: const Icon(Icons.close, size: 18),
                  label: LText('取消'),
                )
              : FilledButton.icon(
                  onPressed: _checking
                      ? null
                      : canDownload
                          ? _downloadUpdate
                          : canInstall || openExternal
                              ? () => installOrOpenAppUpdate(info!)
                              : _checkForUpdates,
                  icon: Icon(
                    canInstall
                        ? Icons.restart_alt
                        : canDownload
                            ? Icons.download_outlined
                            : openExternal
                                ? Icons.open_in_new
                                : Icons.refresh,
                    size: 18,
                  ),
                  label: LText(
                    canInstall
                        ? '安装并重启'
                        : canDownload
                            ? '下载更新'
                            : openExternal
                                ? (isCnbActive ? '前往 CNB.cool' : '前往 GitHub')
                                : _checking
                                    ? '检测中'
                                    : '检测更新',
                  ),
                ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            OutlinedButton(
              key: const ValueKey('settings-open-cnb-releases'),
              onPressed: () => openUpdateReleasePage(source: updateSourceCnb),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.bolt_outlined, size: 16),
                  const SizedBox(width: 6),
                  Flexible(
                    child: LText(
                      'CNB.cool 中国站免登录高速下载',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            OutlinedButton(
              key: const ValueKey('settings-open-github-releases'),
              onPressed: () =>
                  openUpdateReleasePage(source: updateSourceGitHub),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.open_in_new, size: 16),
                  const SizedBox(width: 6),
                  Flexible(
                    child: LText(
                      'GitHub Releases',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        LText(
          'Windows Setup 版支持双源自动切换、SHA-512 校验与软件内更新；Portable 和其他平台会打开发行页。',
          style: const TextStyle(color: Colors.black54, fontSize: 12),
        ),
      ],
    );
  }
}
