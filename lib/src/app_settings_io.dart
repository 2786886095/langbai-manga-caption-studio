import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'app_settings.dart' show AppSettings;
import 'app_localization.dart' show tr;

Future<File> _settingsFile() async => File(
      '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}settings.json',
    );

Future<AppSettings> loadAppSettings() async {
  final file = await _settingsFile();
  for (final candidate in [file, File('${file.path}.bak')]) {
    try {
      if (!await candidate.exists()) continue;
      return AppSettings.fromJson(jsonDecode(await candidate.readAsString()));
    } catch (_) {
      // Try backup generation.
    }
  }
  return const AppSettings();
}

Future<void> saveAppSettings(AppSettings settings) async {
  final file = await _settingsFile();
  await file.parent.create(recursive: true);
  final tmp = File('${file.path}.tmp-${DateTime.now().microsecondsSinceEpoch}');
  await tmp.writeAsString(jsonEncode(settings.toJson()), flush: true);
  try {
    if (await file.exists()) {
      await file.copy('${file.path}.bak');
    }
    try {
      await tmp.rename(file.path);
    } on FileSystemException {
      if (await file.exists()) await file.delete();
      await tmp.rename(file.path);
    }
  } catch (_) {
    if (await tmp.exists()) await tmp.delete();
    rethrow;
  }
}

Future<String?> chooseExportDirectory() =>
    FilePicker.platform.getDirectoryPath(dialogTitle: tr('选择默认保存目录'));
