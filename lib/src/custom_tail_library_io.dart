import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'custom_tail_library.dart'
    show CustomTailStyle, customTailLibraryFormat, customTailSchemaVersion;

Future<File> _libraryFile() async => File(
      '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}custom-tail-library.json',
    );

List<CustomTailStyle>? _parseStrictTailLibrary(Object? root) {
  if (root is! Map<String, dynamic> ||
      root['format'] != customTailLibraryFormat ||
      root['styles'] is! List) {
    return null;
  }
  final result = <CustomTailStyle>[];
  for (final item in root['styles'] as List) {
    if (item is! Map<String, dynamic>) return null;
    try {
      result.add(CustomTailStyle.fromJson(item));
    } catch (_) {
      return null;
    }
  }
  return result;
}

Future<List<CustomTailStyle>> loadCustomTailLibrary() async {
  final file = await _libraryFile();
  final candidates = [file, File('${file.path}.bak')];
  for (final candidate in candidates) {
    try {
      if (!await candidate.exists()) continue;
      final root = jsonDecode(await candidate.readAsString());
      final strict = _parseStrictTailLibrary(root);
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
          root['format'] != customTailLibraryFormat ||
          root['styles'] is! List) {
        continue;
      }
      final result = <CustomTailStyle>[];
      for (final item in (root['styles'] as List)
          .whereType<Map<String, dynamic>>()) {
        try {
          result.add(CustomTailStyle.fromJson(item));
        } catch (_) {
          // Skip damaged single entry only when no intact backup exists.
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

Future<void> saveCustomTailLibrary(
  List<CustomTailStyle> styles, {
  bool isRollback = false,
}) async {
  while (_activeWrite != null) {
    try {
      await _activeWrite;
    } catch (_) {}
  }
  final current = _saveCustomTailLibraryNow(styles, isRollback: isRollback);
  _activeWrite = current;
  try {
    await current;
  } finally {
    if (identical(_activeWrite, current)) {
      _activeWrite = null;
    }
  }
}

Future<void> _saveCustomTailLibraryNow(
  List<CustomTailStyle> styles, {
  bool isRollback = false,
}) async {
  final file = await _libraryFile();
  await file.parent.create(recursive: true);
  final temporary = File(
    '${file.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}-${++_writeSeq}',
  );
  final encoded = jsonEncode({
    'format': customTailLibraryFormat,
    'schemaVersion': customTailSchemaVersion,
    'styles': [for (final style in styles) style.toJson()],
  });
  await temporary.writeAsString(encoded, flush: true);
  final backup = File('${file.path}.bak');
  try {
    if (!isRollback && await file.exists()) {
      var primaryValid = false;
      try {
        final existingRoot = jsonDecode(await file.readAsString());
        primaryValid = _parseStrictTailLibrary(existingRoot) != null;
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
    if (isRollback) {
      // M01 & R3-M11: Rewrite `.bak` with clean rollback content so the aborted
      // staged candidate never remains in the backup slot; surface degradation
      // explicitly if `.bak` rewrite fails instead of silently swallowing it.
      final bakTmp = File(
        '${backup.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}-${++_writeSeq}',
      );
      try {
        await bakTmp.writeAsString(encoded, flush: true);
        try {
          await bakTmp.rename(backup.path);
        } on FileSystemException {
          if (await backup.exists()) await backup.delete();
          await bakTmp.rename(backup.path);
        }
      } catch (bakError) {
        if (await bakTmp.exists()) {
          try {
            await bakTmp.delete();
          } catch (_) {}
        }
        var staleRemoved = false;
        try {
          if (await backup.exists()) await backup.delete();
          staleRemoved = true;
        } catch (_) {
          staleRemoved = false;
        }
        throw FileSystemException(
          staleRemoved
              ? '补偿回滚主文件已恢复，但重建备份 .bak 失败（已清理旧备份）：$bakError'
              : '补偿回滚主文件已恢复，但修复或清理备份 .bak 均失败：$bakError',
          backup.path,
        );
      }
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
