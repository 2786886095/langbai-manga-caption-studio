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

Future<List<CustomBubbleStyle>> loadCustomBubbleLibrary() async {
  final file = await _libraryFile();
  for (final candidate in [file, File('${file.path}.bak')]) {
    try {
      if (!await candidate.exists()) continue;
      final root = jsonDecode(await candidate.readAsString());
      if (root is! Map<String, dynamic> ||
          root['format'] != customBubbleLibraryFormat) {
        continue;
      }
      final result = <CustomBubbleStyle>[];
      for (final item in (root['styles'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()) {
        try {
          result.add(CustomBubbleStyle.fromJson(item));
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

Future<void> saveCustomBubbleLibrary(List<CustomBubbleStyle> styles) async {
  final file = await _libraryFile();
  await file.parent.create(recursive: true);
  final temporary = File(
    '${file.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
  );
  await temporary.writeAsString(
    jsonEncode({
      'format': customBubbleLibraryFormat,
      'schemaVersion': customBubbleSchemaVersion,
      'styles': [for (final style in styles) style.toJson()],
    }),
    flush: true,
  );
  try {
    if (await file.exists()) {
      await file.copy('${file.path}.bak');
      await file.delete();
    }
    await temporary.rename(file.path);
  } catch (_) {
    if (await temporary.exists()) await temporary.delete();
    rethrow;
  }
}
