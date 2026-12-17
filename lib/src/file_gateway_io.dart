import 'dart:typed_data';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import 'file_gateway.dart' show OpenedBinaryFile;
import 'app_localization.dart' show tr;

String _safeIoFileName(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[\x00-\x1f\\/:*?"<>|]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') return 'export';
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
  await target.writeAsBytes(bytes, flush: true);
}

bool get supportsIndividualBrowserDownloads => false;
