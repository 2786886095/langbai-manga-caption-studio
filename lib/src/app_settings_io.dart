import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'app_settings.dart' show AppSettings;
import 'app_localization.dart' show tr;

Future<File> _settingsFile() async => File(
      '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}settings.json',
    );

bool _isValidSettingsJson(Object? decoded) {
  if (decoded is! Map<String, dynamic>) return false;
  if (decoded.containsKey('languageCode') && decoded['languageCode'] is! String) {
    return false;
  }
  if (decoded.containsKey('exportDirectory') &&
      decoded['exportDirectory'] is! String) {
    return false;
  }
  if (decoded.containsKey('askExportLocation') &&
      decoded['askExportLocation'] is! bool) {
    return false;
  }
  if (decoded.containsKey('numberedExportNames') &&
      decoded['numberedExportNames'] is! bool) {
    return false;
  }
  if (decoded.containsKey('aiBubblePolicy') &&
      decoded['aiBubblePolicy'] is! Map) {
    return false;
  }
  if (decoded.containsKey('exportNaming') && decoded['exportNaming'] is! Map) {
    return false;
  }
  if (decoded.containsKey('updateSource') &&
      decoded['updateSource'] is! String) {
    return false;
  }
  try {
    AppSettings.fromJson(decoded);
    return true;
  } catch (_) {
    return false;
  }
}

Future<AppSettings> loadAppSettings() async {
  final file = await _settingsFile();
  for (final candidate in [file, File('${file.path}.bak')]) {
    try {
      if (!await candidate.exists()) continue;
      final decoded = jsonDecode(await candidate.readAsString());
      if (!_isValidSettingsJson(decoded)) continue;
      return AppSettings.fromJson(decoded as Map<String, dynamic>);
    } catch (_) {
      // Try backup generation.
    }
  }
  return const AppSettings();
}

var _settingsWriteSeq = 0;
Future<void>? _activeSettingsWrite;

Future<void> saveAppSettings(AppSettings settings) async {
  while (_activeSettingsWrite != null) {
    try {
      await _activeSettingsWrite;
    } catch (_) {}
  }
  final current = _saveAppSettingsNow(settings);
  _activeSettingsWrite = current;
  try {
    await current;
  } finally {
    if (identical(_activeSettingsWrite, current)) {
      _activeSettingsWrite = null;
    }
  }
}

Future<void> _saveAppSettingsNow(AppSettings settings) async {
  final file = await _settingsFile();
  await file.parent.create(recursive: true);
  final tmp = File(
    '${file.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}-${++_settingsWriteSeq}',
  );
  await tmp.writeAsString(jsonEncode(settings.toJson()), flush: true);
  final backup = File('${file.path}.bak');
  try {
    if (await file.exists()) {
      var primaryValid = false;
      try {
        final existingRoot = jsonDecode(await file.readAsString());
        primaryValid = _isValidSettingsJson(existingRoot);
      } catch (_) {
        primaryValid = false;
      }
      if (primaryValid) {
        await file.copy(backup.path);
      }
    }
    try {
      await tmp.rename(file.path);
    } on FileSystemException {
      if (await file.exists()) await file.delete();
      await tmp.rename(file.path);
    }
  } catch (_) {
    if (!await file.exists() && await backup.exists()) {
      try {
        await backup.copy(file.path);
      } catch (_) {}
    }
    if (await tmp.exists()) {
      try {
        await tmp.delete();
      } catch (_) {}
    }
    rethrow;
  }
}

Future<String?> chooseExportDirectory() =>
    FilePicker.platform.getDirectoryPath(dialogTitle: tr('选择默认保存目录'));
