import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'custom_bubble_library.dart'
    show
        CustomBubbleStyle,
        customBubbleLibraryFormat,
        customBubbleSchemaVersion;

Future<File> _libraryFile() async => File(
      '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}custom-bubble-library.json',
    );

List<CustomBubbleStyle>? _parseStrictBubbleLibrary(Object? root) {
  if (root is! Map<String, dynamic> ||
      root['format'] != customBubbleLibraryFormat ||
      root['styles'] is! List) {
    return null;
  }
  final result = <CustomBubbleStyle>[];
  for (final item in root['styles'] as List) {
    if (item is! Map<String, dynamic>) return null;
    try {
      result.add(CustomBubbleStyle.fromJson(item));
    } catch (_) {
      return null;
    }
  }
  return result;
}

Future<List<CustomBubbleStyle>> loadCustomBubbleLibrary() async {
  final file = await _libraryFile();
  final candidates = [file, File('${file.path}.bak')];
  // F16: Prefer a completely valid generation (primary or backup) before
  // falling back to entry-level partial recovery.
  for (final candidate in candidates) {
    try {
      if (!await candidate.exists()) continue;
      final root = jsonDecode(await candidate.readAsString());
      final strict = _parseStrictBubbleLibrary(root);
      if (strict != null) return strict;
    } catch (_) {
      // Try backup generation.
    }
  }
  for (final candidate in candidates) {
    try {
      if (!await candidate.exists()) continue;
      final root = jsonDecode(await candidate.readAsString());
      if (root is! Map<String, dynamic> ||
          root['format'] != customBubbleLibraryFormat ||
          root['styles'] is! List) {
        continue;
      }
      final result = <CustomBubbleStyle>[];
      for (final item in (root['styles'] as List)
          .whereType<Map<String, dynamic>>()) {
        try {
          result.add(CustomBubbleStyle.fromJson(item));
        } catch (_) {
          // Skip damaged single entry only when no fully intact backup exists.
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

Future<void> saveCustomBubbleLibrary(List<CustomBubbleStyle> styles) async {
  while (_activeWrite != null) {
    try {
      await _activeWrite;
    } catch (_) {}
  }
  final current = _saveCustomBubbleLibraryNow(styles);
  _activeWrite = current;
  try {
    await current;
  } finally {
    if (identical(_activeWrite, current)) {
      _activeWrite = null;
    }
  }
}

Future<void> _saveCustomBubbleLibraryNow(List<CustomBubbleStyle> styles) async {
  final file = await _libraryFile();
  await file.parent.create(recursive: true);
  final temporary = File(
    '${file.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}-${++_writeSeq}',
  );
  await temporary.writeAsString(
    jsonEncode({
      'format': customBubbleLibraryFormat,
      'schemaVersion': customBubbleSchemaVersion,
      'styles': [for (final style in styles) style.toJson()],
    }),
    flush: true,
  );
  final backup = File('${file.path}.bak');
  try {
    if (await file.exists()) {
      var primaryValid = false;
      try {
        final existingRoot = jsonDecode(await file.readAsString());
        primaryValid = _parseStrictBubbleLibrary(existingRoot) != null;
      } catch (_) {
        primaryValid = false;
      }
      if (primaryValid) {
        await file.copy(backup.path);
      }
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
