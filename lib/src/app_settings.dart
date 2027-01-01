import 'dart:async';

import 'ai_bubble_policy.dart';
import 'export_naming.dart';
import 'models.dart' show TextSizeMode, TextStyleLimits;

import 'app_settings_io.dart'
    if (dart.library.js_interop) 'app_settings_web.dart' as implementation;

const updateSourceGitHub = 'github';
const updateSourceCnb = 'cnb';

String normalizeUpdateSource(Object? raw) {
  return raw?.toString().trim().toLowerCase() == updateSourceCnb
      ? updateSourceCnb
      : updateSourceGitHub;
}

class AppSettings {
  const AppSettings({
    this.exportDirectory = '',
    this.askExportLocation = true,
    this.numberedExportNames = true,
    this.languageCode = 'zh_CN',
    this.defaultTextSizeMode = TextSizeMode.fit,
    this.defaultManualFontSize = 34,
    this.aiBubblePolicy = const AiBubblePolicy(),
    this.exportNaming = const ExportNamingSettings(),
    this.updateSource = updateSourceGitHub,
  });

  final String exportDirectory;
  final bool askExportLocation;
  final bool numberedExportNames;
  final String languageCode;

  // Defaults apply only to new objects without an explicit script style.
  final TextSizeMode defaultTextSizeMode;
  final double defaultManualFontSize;
  final AiBubblePolicy aiBubblePolicy;
  final ExportNamingSettings exportNaming;
  final String updateSource;

  AppSettings copyWith({
    String? exportDirectory,
    bool? askExportLocation,
    bool? numberedExportNames,
    String? languageCode,
    TextSizeMode? defaultTextSizeMode,
    double? defaultManualFontSize,
    AiBubblePolicy? aiBubblePolicy,
    ExportNamingSettings? exportNaming,
    String? updateSource,
  }) =>
      AppSettings(
        exportDirectory: exportDirectory ?? this.exportDirectory,
        askExportLocation: askExportLocation ?? this.askExportLocation,
        numberedExportNames: numberedExportNames ?? this.numberedExportNames,
        languageCode: languageCode ?? this.languageCode,
        defaultTextSizeMode: defaultTextSizeMode ?? this.defaultTextSizeMode,
        defaultManualFontSize: defaultManualFontSize == null
            ? this.defaultManualFontSize
            : _readManualFontSize(defaultManualFontSize),
        aiBubblePolicy: aiBubblePolicy ?? this.aiBubblePolicy,
        exportNaming: exportNaming ?? this.exportNaming,
        updateSource: updateSource == null
            ? this.updateSource
            : normalizeUpdateSource(updateSource),
      );

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        exportDirectory: json['exportDirectory']?.toString() ?? '',
        askExportLocation: json['askExportLocation'] != false,
        numberedExportNames: json['numberedExportNames'] != false,
        languageCode: supportedLanguageCodes.contains(json['languageCode'])
            ? json['languageCode'].toString()
            : 'zh_CN',
        defaultTextSizeMode:
            json['defaultTextSizeMode'] == TextSizeMode.fixed.name
                ? TextSizeMode.fixed
                : TextSizeMode.fit,
        defaultManualFontSize:
            _readManualFontSize(json['defaultManualFontSize']),
        aiBubblePolicy: json['aiBubblePolicy'] is Map<String, dynamic>
            ? AiBubblePolicy.fromJson(
                json['aiBubblePolicy'] as Map<String, dynamic>,
              )
            : json['aiBubblePolicy'] is Map
                ? AiBubblePolicy.fromJson(
                    Map<String, dynamic>.from(json['aiBubblePolicy'] as Map),
                  )
                : const AiBubblePolicy(),
        exportNaming: json['exportNaming'] is Map<String, dynamic>
            ? ExportNamingSettings.fromJson(
                json['exportNaming'] as Map<String, dynamic>,
              )
            : json['exportNaming'] is Map
                ? ExportNamingSettings.fromJson(
                    Map<String, dynamic>.from(json['exportNaming'] as Map),
                  )
                : const ExportNamingSettings(),
        updateSource: normalizeUpdateSource(json['updateSource']),
      );

  Map<String, Object?> toJson() => {
        'exportDirectory': exportDirectory,
        'askExportLocation': askExportLocation,
        'numberedExportNames': numberedExportNames,
        'languageCode': languageCode,
        'defaultTextSizeMode': defaultTextSizeMode.name,
        'defaultManualFontSize': defaultManualFontSize,
        'updateSource': normalizeUpdateSource(updateSource),
        if (aiBubblePolicy.isCustomized)
          'aiBubblePolicy': aiBubblePolicy.toJson(),
        if (exportNaming.isCustomized) 'exportNaming': exportNaming.toJson(),
      };
}

// Missing, malformed or unsupported old values must never turn Auto into Manual.
double _readManualFontSize(Object? value) {
  final number = value is num ? value.toDouble() : null;
  if (number == null ||
      !number.isFinite ||
      number < TextStyleLimits.minFontSize ||
      number > TextStyleLimits.maxFontSize) {
    return 34;
  }
  return number;
}

const supportedLanguageCodes = <String>{
  'zh_CN',
  'zh_TW',
  'en',
  'ja',
  'ko',
};

Future<void>? _activeSettingsTransaction;
bool _rejectAppSettingsWritesForClose = false;
int _appSettingsMutationSeq = 0;
final List<({Future<void> done, Object? Function() error})>
    _activeSettingsJobs = [];

void setRejectAppSettingsWritesForClose(bool reject) {
  _rejectAppSettingsWritesForClose = reject;
}

bool get hasPendingAppSettingsTransactions =>
    _activeSettingsJobs.isNotEmpty || _activeSettingsTransaction != null;

int get appSettingsMutationSeq => _appSettingsMutationSeq;

/// Runs a serialized load -> transform -> save transaction on [AppSettings]
/// so concurrent UI dialogs, preset saves, and MCP policy mutations never
/// overwrite each other's unrelated fields (R25/R26).
Future<AppSettings> updateAppSettings(
  AppSettings Function(AppSettings current) transform,
) async {
  if (_rejectAppSettingsWritesForClose) {
    throw StateError('窗口正在保存并关闭，已拒绝新的设置写入');
  }
  final completer = Completer<void>();
  Object? caughtError;
  final job = (done: completer.future, error: () => caughtError);
  _activeSettingsJobs.add(job);
  try {
    while (_activeSettingsTransaction != null) {
      try {
        await _activeSettingsTransaction;
      } catch (_) {}
    }
    _activeSettingsTransaction = completer.future;
    final current = await loadAppSettings();
    final next = transform(current);
    await saveAppSettings(next);
    _appSettingsMutationSeq++;
    return next;
  } catch (error) {
    caughtError = error;
    rethrow;
  } finally {
    if (identical(_activeSettingsTransaction, completer.future)) {
      _activeSettingsTransaction = null;
    }
    if (!completer.isCompleted) completer.complete();
    _activeSettingsJobs.remove(job);
  }
}

/// Waits for any in-flight [updateAppSettings] transaction to finish (H09/R3-M10).
/// When [propagateError] is `true`, rethrows if any awaited save failed.
Future<void> waitForPendingAppSettingsTransactions({
  bool propagateError = false,
}) async {
  Object? firstError;
  while (_activeSettingsJobs.isNotEmpty || _activeSettingsTransaction != null) {
    final snapshot = List.of(_activeSettingsJobs);
    if (snapshot.isNotEmpty) {
      await Future.wait([for (final j in snapshot) j.done]);
      for (final j in snapshot) {
        final err = j.error();
        if (err != null && firstError == null) {
          firstError = err;
        }
      }
    } else if (_activeSettingsTransaction != null) {
      try {
        await _activeSettingsTransaction;
      } catch (_) {}
    }
  }
  if (propagateError && firstError != null) {
    throw StateError('设置保存事务失败：$firstError');
  }
}

Future<AppSettings> loadAppSettings() => implementation.loadAppSettings();
Future<void> saveAppSettings(AppSettings settings) =>
    implementation.saveAppSettings(settings);
Future<String?> chooseExportDirectory() =>
    implementation.chooseExportDirectory();
