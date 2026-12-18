import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'custom_tail_library.dart'
    show CustomTailStyle, customTailLibraryFormat, customTailSchemaVersion;

Future<File> _libraryFile() async => File(
      '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}custom-tail-library.json',
    );

Future<List<CustomTailStyle>> loadCustomTailLibrary() async {
  final file = await _libraryFile();
  for (final candidate in [file, File('${file.path}.bak')]) {
    try {
      if (!await candidate.exists()) continue;
      final root = jsonDecode(await candidate.readAsString());
      if (root is! Map<String, dynamic> ||
          root['format'] != customTailLibraryFormat) {
        continue;
      }
      final result = <CustomTailStyle>[];
      for (final item in (root['styles'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()) {
        try {
          result.add(CustomTailStyle.fromJson(item));
        } catch (_) {
          // Skip damaged single entry instead of losing the whole library.
        }
      }
      return result;
    } catch (_) {
      // Try backup generation.
    }
  }
  return const [];
}

var _writeSeq = 0;
Future<void>? _activeWrite;

Future<void> saveCustomTailLibrary(List<CustomTailStyle> styles) async {
  while (_activeWrite != null) {
    try {
      await _activeWrite;
    } catch (_) {}
  }
  final current = _saveCustomTailLibraryNow(styles);
  _activeWrite = current;
  try {
    await current;
  } finally {
    if (identical(_activeWrite, current)) {
      _activeWrite = null;
    }
  }
}

Future<void> _saveCustomTailLibraryNow(List<CustomTailStyle> styles) async {
  final file = await _libraryFile();
  await file.parent.create(recursive: true);
  final temporary = File(
    '${file.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}-${++_writeSeq}',
  );
  await temporary.writeAsString(
    jsonEncode({
      'format': customTailLibraryFormat,
      'schemaVersion': customTailSchemaVersion,
      'styles': [for (final style in styles) style.toJson()],
    }),
    flush: true,
  );
  final backup = File('${file.path}.bak');
  try {
    if (await file.exists()) {
      await file.copy(backup.path);
    }
    try {
      await temporary.rename(file.path);
    } on FileSystemException {
      if (await file.exists()) await file.delete();
      await temporary.rename(file.path);
    }
  } catch (_) {
    if (!await file.exists() && await backup.exists()) {
      try {
        await backup.copy(file.path);
      } catch (_) {}
    }
    if (await temporary.exists()) {
      try {
        await temporary.delete();
      } catch (_) {}
    }
    rethrow;
  }
}
