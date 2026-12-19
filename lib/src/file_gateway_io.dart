import 'dart:typed_data';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import 'file_gateway.dart' show OpenedBinaryFile;
import 'app_localization.dart' show tr;

final RegExp _reservedWindowsFileName = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\s*\.|$)',
  caseSensitive: false,
);

String _safeIoFileName(String raw) {
  var cleaned = raw
      .replaceAll(RegExp(r'[\x00-\x1f\\/:*?"<>|]'), '_')
      .replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') return 'export';
  if (_reservedWindowsFileName.hasMatch(cleaned)) {
    cleaned = '_$cleaned';
  }
  if (cleaned.length > 180) {
    final dot = cleaned.lastIndexOf('.');
    if (dot > 0 && cleaned.length - dot <= 12) {
      final ext = cleaned.substring(dot);
      cleaned = '${cleaned.substring(0, 180 - ext.length)}$ext';
    } else {
      cleaned = cleaned.substring(0, 180);
    }
  }
  return cleaned;
}

Future<Uint8List?> _readPickedBytes(PlatformFile file) async {
  if (file.bytes != null) return file.bytes;
  if (file.path != null && file.path!.isNotEmpty) {
    return File(file.path!).readAsBytes();
  }
  return null;
}

Future<String?> saveBinaryFile({
  required String title,
  required String fileName,
  required Uint8List bytes,
  required String kind,
}) =>
    FilePicker.platform.saveFile(
      dialogTitle: title,
      fileName: _safeIoFileName(fileName),
      bytes: bytes,
    );

Future<OpenedBinaryFile?> openProjectFile() async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['json'],
    withData: true,
  );
  final file = result?.files.singleOrNull;
  if (file == null) return null;
  final bytes = await _readPickedBytes(file);
  if (bytes == null) return null;
  return OpenedBinaryFile(name: file.name, bytes: bytes, path: file.path);
}

Future<OpenedBinaryFile?> openCustomBubblePackFile() async {
  final result = await FilePicker.platform.pickFiles(
    dialogTitle: tr('导入自定义气泡包'),
    type: FileType.custom,
    allowedExtensions: const ['json'],
    withData: true,
  );
  final file = result?.files.singleOrNull;
  if (file == null) return null;
  final bytes = await _readPickedBytes(file);
  if (bytes == null) return null;
  return OpenedBinaryFile(name: file.name, bytes: bytes, path: file.path);
}

Future<List<OpenedBinaryFile>?> pickImageFiles({
  bool allowMultiple = true,
}) async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.image,
    allowMultiple: allowMultiple,
    withData: true,
  );
  if (result == null) return null;
  final opened = <OpenedBinaryFile>[];
  for (final file in result.files) {
    final bytes = await _readPickedBytes(file);
    if (bytes != null) {
      opened.add(
          OpenedBinaryFile(name: file.name, bytes: bytes, path: file.path));
    }
  }
  return opened;
}

Future<String?> chooseImageExportDirectory({String? initialDirectory}) =>
    FilePicker.platform.getDirectoryPath(
      dialogTitle: tr('选择成图导出文件夹'),
      initialDirectory: initialDirectory,
    );

Future<bool> canReuseExportDirectory(String directory) async {
  final trimmed = directory.trim();
  if (trimmed.isEmpty) return false;
  try {
    return await Directory(trimmed).exists();
  } catch (_) {
    return false;
  }
}

Future<List<String>> listBrowserExportFiles(String target) async => const [];

String _safeExportPath(String directory, String fileName) =>
    '${Directory(directory).absolute.path}${Platform.pathSeparator}${_safeIoFileName(fileName)}';

Future<bool> exportImageExists(String directory, String fileName) =>
    File(_safeExportPath(directory, fileName)).exists();

Future<void> writeExportImage(
  String directory,
  String fileName,
  Uint8List bytes, {
  required bool overwrite,
}) async {
  final target = File(_safeExportPath(directory, fileName));
  if (!overwrite && await target.exists()) {
    throw FileSystemException(tr('目标图片已存在'));
  }
  await target.parent.create(recursive: true);
  final tmp = File(
    '${target.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
  );
  await tmp.writeAsBytes(bytes, flush: true);
  File? backup;
  var movedTargetToBackup = false;
  try {
    if (overwrite && await target.exists()) {
      backup = File(
        '${target.path}.bak-$pid-${DateTime.now().microsecondsSinceEpoch}',
      );
      await target.rename(backup.path);
      movedTargetToBackup = true;
    }
    await tmp.rename(target.path);
    if (movedTargetToBackup && backup != null) {
      try {
        if (await backup.exists()) await backup.delete();
      } catch (_) {}
    }
  } catch (writeError) {
    Object? restoreError;
    if (movedTargetToBackup && backup != null) {
      try {
        if (await backup.exists() && !await target.exists()) {
          await backup.rename(target.path);
        }
      } catch (e) {
        restoreError = e;
      }
    }
    try {
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {}
    if (restoreError != null && backup != null) {
      throw FileSystemException(
        '覆盖写入失败（$writeError），且自动恢复原文件失败（$restoreError）；原文件已安全保留在备份路径',
        backup.path,
      );
    }
    rethrow;
  }
}

bool get supportsIndividualBrowserDownloads => false;
