import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_settings.dart';
import 'desktop_update_bridge.dart';

const githubReleasePageUrl =
    'https://github.com/2786886095/langbai-manga-caption-studio/releases/latest';
const cnbReleasePageUrl =
    'https://cnb.cool/langbai-studio/langbai-manga-caption-studio/-/releases/latest';
const releasePageUrl = githubReleasePageUrl;

const githubLatestYamlUrl =
    'https://github.com/2786886095/langbai-manga-caption-studio/releases/latest/download/latest.yml';
const cnbLatestYamlUrl =
    'https://cnb.cool/langbai-studio/langbai-manga-caption-studio/-/releases/latest/download/latest.yml';
const githubReleaseApiUrl =
    'https://api.github.com/repos/2786886095/langbai-manga-caption-studio/releases/latest';

const githubAllowedUpdateHosts = <String>{
  'github.com',
  'api.github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
};

const cnbAllowedUpdateHosts = <String>{
  'cnb.cool',
  'asset.cnb.cool',
};

final _semverPattern = RegExp(r'^\d+\.\d+\.\d+(?:[-+][A-Za-z0-9.-]+)?$');
final _sha512Base64Pattern = RegExp(r'^[A-Za-z0-9+/]{86}==$');
final _sha256HexPattern = RegExp(r'^[a-f0-9]{64}$', caseSensitive: false);
final _safeAssetPattern = RegExp(r'^[A-Za-z0-9._-]+$');

const _redirectStatuses = <int>{301, 302, 303, 307, 308};
const _maxManifestBytes = 256 * 1024;
const _maxInstallerBytes = 2 * 1024 * 1024 * 1024;

class UpdateSecurityException implements Exception {
  const UpdateSecurityException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

class UpdateIntegrityException implements Exception {
  const UpdateIntegrityException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}

class UpdateCancelledException implements Exception {
  const UpdateCancelledException([this.message = '已取消更新下载']);

  final String message;

  @override
  String toString() => message;
}

class UpdateSourceFailureException implements Exception {
  const UpdateSourceFailureException(
    this.code,
    this.message, {
    this.statusCode = 0,
    this.source = updateSourceGitHub,
  });

  final String code;
  final String message;
  final int statusCode;
  final String source;

  @override
  String toString() => message;
}

List<String> updateSourceOrder(String? preferred) {
  final primary = normalizeUpdateSource(preferred);
  return primary == updateSourceCnb
      ? const [updateSourceCnb, updateSourceGitHub]
      : const [updateSourceGitHub, updateSourceCnb];
}

String releasePageUrlForSource(String? source) =>
    normalizeUpdateSource(source) == updateSourceCnb
        ? cnbReleasePageUrl
        : githubReleasePageUrl;

String latestYamlUrlForSource(String? source) =>
    normalizeUpdateSource(source) == updateSourceCnb
        ? cnbLatestYamlUrl
        : githubLatestYamlUrl;

String updateSourceDisplayName(String? source) =>
    normalizeUpdateSource(source) == updateSourceCnb
        ? 'CNB.cool 中国站镜像'
        : 'GitHub';

String assertSafeUpdateAssetName(String raw, {bool requireExe = false}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty ||
      trimmed.contains('/') ||
      trimmed.contains('\\') ||
      trimmed.contains('..') ||
      trimmed.contains('\x00') ||
      !_safeAssetPattern.hasMatch(trimmed)) {
    throw UpdateSecurityException('UNSAFE_PATH', '拒绝不安全的更新文件名：$trimmed');
  }
  if (requireExe && !trimmed.toLowerCase().endsWith('.exe')) {
    throw UpdateSecurityException('UNSAFE_PATH', '安装包必须为 .exe 可执行文件：$trimmed');
  }
  return trimmed;
}

String pinnedReleaseAssetUrl(String source, String version, String fileName) {
  final normalizedSource = normalizeUpdateSource(source);
  final cleanVersion = version.trim().replaceFirst(RegExp(r'^[vV]'), '');
  if (!_semverPattern.hasMatch(cleanVersion)) {
    throw UpdateSecurityException('INVALID_VERSION', '无效的固定版本号：$version');
  }
  final safeName = assertSafeUpdateAssetName(fileName);
  final encodedTag = Uri.encodeComponent('v$cleanVersion');
  final encodedFile = Uri.encodeComponent(safeName);
  if (normalizedSource == updateSourceCnb) {
    return 'https://cnb.cool/langbai-studio/langbai-manga-caption-studio/-/releases/download/$encodedTag/$encodedFile';
  }
  return 'https://github.com/2786886095/langbai-manga-caption-studio/releases/download/$encodedTag/$encodedFile';
}

Uri validateUpdateUri(
  Uri uri,
  String source, {
  bool isRedirect = false,
  bool requirePinnedAsset = false,
}) {
  final code = isRedirect ? 'UNTRUSTED_REDIRECT' : 'UNTRUSTED_URL';
  final normalizedSource = normalizeUpdateSource(source);
  final allowedHosts = normalizedSource == updateSourceCnb
      ? cnbAllowedUpdateHosts
      : githubAllowedUpdateHosts;
  final host = uri.host.toLowerCase();

  if (uri.scheme.toLowerCase() != 'https') {
    throw UpdateSecurityException(code, '拒绝非 HTTPS 更新地址：${uri.scheme}://$host');
  }
  if (uri.hasPort && uri.port != 443) {
    throw UpdateSecurityException(code, '拒绝带自定义端口的更新地址：$host:${uri.port}');
  }
  if (uri.port != 443) {
    throw UpdateSecurityException(code, '拒绝带自定义端口的更新地址：$host:${uri.port}');
  }
  if (uri.userInfo.isNotEmpty) {
    throw UpdateSecurityException(code, '拒绝包含凭据的更新地址：$host');
  }
  if (host.isEmpty || !allowedHosts.contains(host)) {
    throw UpdateSecurityException(code, '拒绝非白名单更新域名：$host');
  }
  if (requirePinnedAsset &&
      RegExp(r'/releases/latest(?:/|$)', caseSensitive: false)
          .hasMatch(uri.path)) {
    throw UpdateSecurityException(
      'FLOATING_EXECUTABLE_URL',
      '禁止使用浮动 latest 地址下载安装包：${uri.path}',
    );
  }
  return uri;
}

class ParsedUpdateManifest {
  const ParsedUpdateManifest({
    required this.source,
    required this.version,
    required this.fileName,
    required this.size,
    required this.sha512,
    this.sha256 = '',
    required this.pinnedUrl,
    required this.releaseUrl,
  });

  final String source;
  final String version;
  final String fileName;
  final int size;
  final String sha512;
  final String sha256;
  final String pinnedUrl;
  final String releaseUrl;
}

String _stripYamlScalar(String raw) {
  final value = raw.trim();
  if ((value.startsWith('"') && value.endsWith('"') && value.length >= 2) ||
      (value.startsWith("'") && value.endsWith("'") && value.length >= 2)) {
    return value.substring(1, value.length - 1).trim();
  }
  return value;
}

bool _looksLikeHtml(String text) {
  final sample = text.trimLeft();
  final lower =
      (sample.length > 512 ? sample.substring(0, 512) : sample).toLowerCase();
  return lower.startsWith('<!doctype html') ||
      lower.startsWith('<html') ||
      lower.contains('<head>') ||
      lower.contains('<body');
}

ParsedUpdateManifest parseLatestYamlManifest(
  String yamlText, {
  required String source,
}) {
  final normalizedSource = normalizeUpdateSource(source);
  if (yamlText.trim().isEmpty || _looksLikeHtml(yamlText)) {
    throw UpdateSourceFailureException(
      'HTML_HIJACK',
      '${updateSourceDisplayName(normalizedSource)} 返回了异常网页内容，而非更新清单',
      source: normalizedSource,
    );
  }

  final top = <String, String>{};
  final files = <Map<String, String>>[];
  var inFiles = false;
  Map<String, String>? currentFile;

  final lines = yamlText.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  for (final rawLine in lines) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final indent = rawLine.length - rawLine.trimLeft().length;

    if (indent == 0) {
      inFiles = false;
      currentFile = null;
      final match = RegExp(r'^([A-Za-z0-9_]+)\s*:\s*(.*)$').firstMatch(trimmed);
      if (match == null) continue;
      final key = match.group(1)!;
      final val = _stripYamlScalar(match.group(2)!);
      if (key == 'files' && val.isEmpty) {
        inFiles = true;
      } else {
        top[key] = val;
      }
      continue;
    }

    if (!inFiles) continue;
    final itemMatch =
        RegExp(r'^-\s*([A-Za-z0-9_]+)\s*:\s*(.*)$').firstMatch(trimmed);
    if (itemMatch != null) {
      currentFile = <String, String>{
        itemMatch.group(1)!: _stripYamlScalar(itemMatch.group(2)!),
      };
      files.add(currentFile);
      continue;
    }
    final fieldMatch =
        RegExp(r'^([A-Za-z0-9_]+)\s*:\s*(.*)$').firstMatch(trimmed);
    if (fieldMatch != null && currentFile != null) {
      currentFile[fieldMatch.group(1)!] = _stripYamlScalar(fieldMatch.group(2)!);
    }
  }

  final version = (top['version'] ?? '').trim().replaceFirst(RegExp(r'^[vV]'), '');
  if (!_semverPattern.hasMatch(version)) {
    throw UpdateSourceFailureException(
      'INVALID_MANIFEST',
      '${updateSourceDisplayName(normalizedSource)} 更新清单缺少有效版本号',
      source: normalizedSource,
    );
  }

  final expectedName = 'Langbai-Manga-Caption-Studio-Setup-$version.exe';
  final topPath = (top['path'] ?? '').trim();
  final topSha512 = (top['sha512'] ?? '').trim();
  final topSha256 = (top['sha256'] ?? '').trim().toLowerCase();

  if (topPath != expectedName) {
    throw UpdateIntegrityException(
      'MANIFEST_MISMATCH',
      '${updateSourceDisplayName(normalizedSource)} 更新清单安装包名称不一致',
    );
  }
  if (!_sha512Base64Pattern.hasMatch(topSha512)) {
    throw UpdateIntegrityException(
      'MANIFEST_MISSING_HASH',
      '${updateSourceDisplayName(normalizedSource)} 更新清单缺少有效的 SHA-512 校验值',
    );
  }

  final matched = files.where((e) => e['url'] == expectedName).toList();
  if (matched.length != 1) {
    throw UpdateIntegrityException(
      'MANIFEST_MISMATCH',
      '${updateSourceDisplayName(normalizedSource)} 更新清单未包含唯一合法安装包条目',
    );
  }
  final entry = matched.single;
  final size = int.tryParse(entry['size'] ?? '') ?? -1;
  if (size <= 0 || size > _maxInstallerBytes) {
    throw UpdateIntegrityException(
      'MANIFEST_INVALID_SIZE',
      '${updateSourceDisplayName(normalizedSource)} 更新清单安装包大小无效',
    );
  }
  if ((entry['sha512'] ?? '').trim() != topSha512) {
    throw UpdateIntegrityException(
      'MANIFEST_MISMATCH',
      '${updateSourceDisplayName(normalizedSource)} 更新清单 SHA-512 校验值不一致',
    );
  }

  final entrySha256 = (entry['sha256'] ?? '').trim().toLowerCase();
  if (topSha256.isNotEmpty && !_sha256HexPattern.hasMatch(topSha256)) {
    throw const UpdateIntegrityException('MANIFEST_INVALID_HASH', '更新清单 SHA-256 格式无效');
  }
  if (entrySha256.isNotEmpty && !_sha256HexPattern.hasMatch(entrySha256)) {
    throw const UpdateIntegrityException('MANIFEST_INVALID_HASH', '更新清单文件 SHA-256 格式无效');
  }
  if (topSha256.isNotEmpty && entrySha256.isNotEmpty && topSha256 != entrySha256) {
    throw const UpdateIntegrityException('MANIFEST_MISMATCH', '更新清单 SHA-256 不一致');
  }
  final sha256Value = entrySha256.isNotEmpty ? entrySha256 : topSha256;

  final pinnedUrl = pinnedReleaseAssetUrl(normalizedSource, version, expectedName);
  validateUpdateUri(
    Uri.parse(pinnedUrl),
    normalizedSource,
    requirePinnedAsset: true,
  );

  return ParsedUpdateManifest(
    source: normalizedSource,
    version: version,
    fileName: expectedName,
    size: size,
    sha512: topSha512,
    sha256: sha256Value,
    pinnedUrl: pinnedUrl,
    releaseUrl: releasePageUrlForSource(normalizedSource),
  );
}

void verifyUpdateBytesIntegrity(
  Uint8List bytes, {
  required int expectedSize,
  required String expectedSha512,
  String? expectedSha256,
}) {
  if (expectedSize <= 0 || bytes.length != expectedSize) {
    throw UpdateIntegrityException(
      'SIZE_MISMATCH',
      '安装包字节大小校验失败：期望 $expectedSize，实际 ${bytes.length}',
    );
  }
  final actualSha512 = base64Encode(sha512.convert(bytes).bytes);
  if (actualSha512 != expectedSha512.trim()) {
    throw const UpdateIntegrityException(
      'HASH_MISMATCH',
      '安装包 SHA-512 完整性校验失败，文件可能已被篡改或损坏',
    );
  }
  final targetSha256 = (expectedSha256 ?? '').trim().toLowerCase();
  if (targetSha256.isNotEmpty) {
    final actualSha256 = sha256.convert(bytes).toString().toLowerCase();
    if (actualSha256 != targetSha256) {
      throw const UpdateIntegrityException(
        'HASH_MISMATCH',
        '安装包 SHA-256 完整性校验失败，文件可能已被篡改或损坏',
      );
    }
  }
}

class VerifiedUpdateDownload {
  const VerifiedUpdateDownload({
    required this.bytes,
    required this.source,
    this.switchedFrom,
  });

  final Uint8List bytes;
  final String source;
  final String? switchedFrom;
}

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.state,
    required this.currentVersion,
    this.latestVersion,
    this.progress = 0,
    this.releaseUrl = githubReleasePageUrl,
    this.installSupported = false,
    this.message = '',
    this.updateSource = updateSourceGitHub,
    this.activeSource,
    this.switchedFrom,
  });

  final String state;
  final String currentVersion;
  final String? latestVersion;
  final double progress;
  final String releaseUrl;
  final bool installSupported;
  final String message;
  final String updateSource;
  final String? activeSource;
  final String? switchedFrom;

  String get effectiveSource =>
      normalizeUpdateSource(activeSource ?? updateSource);

  bool get shouldShow =>
      const {
        'available',
        'downloading',
        'downloaded',
        'external',
      }.contains(state) &&
      latestVersion != null;

  factory AppUpdateInfo.fromJson(Map<String, dynamic> json) {
    final source = normalizeUpdateSource(json['updateSource']);
    final active = json['activeSource'] != null
        ? normalizeUpdateSource(json['activeSource'])
        : source;
    final switchedRaw = json['switchedFrom']?.toString();
    final switched =
        switchedRaw != null && switchedRaw.isNotEmpty
            ? normalizeUpdateSource(switchedRaw)
            : null;
    return AppUpdateInfo(
      state: json['state']?.toString() ?? 'idle',
      currentVersion: json['currentVersion']?.toString() ?? '',
      latestVersion: json['latestVersion']?.toString(),
      progress: (json['progress'] as num?)?.toDouble() ?? 0,
      releaseUrl:
          json['releaseUrl']?.toString() ?? releasePageUrlForSource(active),
      installSupported: json['installSupported'] == true,
      message: json['message']?.toString() ?? '',
      updateSource: source,
      activeSource: active,
      switchedFrom: switched,
    );
  }
}

Future<Uint8List> _fetchBytesWithValidatedRedirects(
  http.Client client,
  Uri initialUri,
  String source, {
  required Duration timeout,
  required int maxBytes,
  Map<String, String> headers = const {},
  bool expectBinary = false,
  bool expectJson = false,
  bool requirePinnedInitial = false,
  bool Function()? isCancelled,
  int maxRedirects = 8,
}) async {
  final normalizedSource = normalizeUpdateSource(source);
  var currentUri = validateUpdateUri(
    initialUri,
    normalizedSource,
    isRedirect: false,
    requirePinnedAsset: requirePinnedInitial,
  );

  for (var hop = 0; hop <= maxRedirects; hop++) {
    if (isCancelled?.call() == true) {
      throw const UpdateCancelledException();
    }
    final request = http.Request('GET', currentUri)
      ..followRedirects = false
      ..headers.addAll({
        'Cache-Control': 'no-cache',
        'User-Agent': 'langbai-manga-caption-studio',
        ...headers,
      });

    http.StreamedResponse response;
    try {
      response = await client.send(request).timeout(timeout);
    } on TimeoutException {
      throw UpdateSourceFailureException(
        'TIMEOUT',
        '${updateSourceDisplayName(normalizedSource)} 请求超时',
        source: normalizedSource,
      );
    } on UpdateSecurityException {
      rethrow;
    } on UpdateIntegrityException {
      rethrow;
    } on UpdateCancelledException {
      rethrow;
    } catch (error) {
      throw UpdateSourceFailureException(
        'NETWORK_ERROR',
        '${updateSourceDisplayName(normalizedSource)} 网络连接失败：$error',
        source: normalizedSource,
      );
    }

    if (_redirectStatuses.contains(response.statusCode)) {
      final location = response.headers['location'] ?? '';
      await response.stream.listen(null).cancel();
      if (location.isEmpty) {
        throw UpdateSourceFailureException(
          'INVALID_REDIRECT',
          '${updateSourceDisplayName(normalizedSource)} 返回空重定向头',
          statusCode: response.statusCode,
          source: normalizedSource,
        );
      }
      if (hop >= maxRedirects) {
        throw UpdateSourceFailureException(
          'TOO_MANY_REDIRECTS',
          '${updateSourceDisplayName(normalizedSource)} 重定向次数过多',
          statusCode: response.statusCode,
          source: normalizedSource,
        );
      }
      Uri nextUri;
      try {
        nextUri = currentUri.resolve(location);
      } catch (_) {
        throw UpdateSecurityException('UNTRUSTED_REDIRECT', '拒绝无效重定向目标：$location');
      }
      currentUri = validateUpdateUri(
        nextUri,
        normalizedSource,
        isRedirect: true,
        requirePinnedAsset: false,
      );
      continue;
    }

    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw UpdateSourceFailureException(
        'HTTP_STATUS',
        '${updateSourceDisplayName(normalizedSource)} 返回 HTTP ${response.statusCode}',
        statusCode: response.statusCode,
        source: normalizedSource,
      );
    }

    final contentType = (response.headers['content-type'] ?? '').toLowerCase();
    if (contentType.contains('text/html')) {
      await response.stream.listen(null).cancel();
      throw UpdateSourceFailureException(
        'HTML_HIJACK',
        '${updateSourceDisplayName(normalizedSource)} 返回了 HTML 页面而非更新资源',
        statusCode: 200,
        source: normalizedSource,
      );
    }
    if (expectBinary &&
        (contentType.contains('application/json') ||
            contentType.contains('text/plain'))) {
      await response.stream.listen(null).cancel();
      throw UpdateSourceFailureException(
        'UNEXPECTED_CONTENT_TYPE',
        '${updateSourceDisplayName(normalizedSource)} 返回了非安装包类型：$contentType',
        statusCode: 200,
        source: normalizedSource,
      );
    }
    if (expectJson &&
        contentType.isNotEmpty &&
        !contentType.contains('json')) {
      await response.stream.listen(null).cancel();
      throw UpdateSourceFailureException(
        'UNEXPECTED_CONTENT_TYPE',
        '${updateSourceDisplayName(normalizedSource)} 返回了非 JSON 元数据：$contentType',
        statusCode: 200,
        source: normalizedSource,
      );
    }

    final declaredLength = response.contentLength ?? 0;
    if (declaredLength > maxBytes) {
      await response.stream.listen(null).cancel();
      throw UpdateIntegrityException(
        'SIZE_MISMATCH',
        '更新文件体积超出限制（$declaredLength > $maxBytes）',
      );
    }

    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in response.stream.timeout(timeout)) {
        if (isCancelled?.call() == true) {
          throw const UpdateCancelledException();
        }
        if (builder.length + chunk.length > maxBytes) {
          throw UpdateIntegrityException(
            'SIZE_MISMATCH',
            '更新文件体积超出限制（>$maxBytes）',
          );
        }
        builder.add(chunk);
      }
    } on TimeoutException {
      throw UpdateSourceFailureException(
        'TIMEOUT',
        '${updateSourceDisplayName(normalizedSource)} 下载超时',
        source: normalizedSource,
      );
    }
    return builder.takeBytes();
  }

  throw UpdateSourceFailureException(
    'TOO_MANY_REDIRECTS',
    '${updateSourceDisplayName(normalizedSource)} 重定向次数过多',
    source: normalizedSource,
  );
}

Future<AppUpdateInfo> checkForAppUpdate({String? preferredSource}) async {
  try {
    final request = preferredSource == null
        ? null
        : <String, Object?>{'preferredSource': normalizeUpdateSource(preferredSource)};
    final desktop = await invokeDesktopUpdate('checkForUpdates', request);
    if (desktop != null) {
      return AppUpdateInfo.fromJson(
        jsonDecode(desktop) as Map<String, dynamic>,
      );
    }
  } catch (_) {
    // Fall back to direct dual-source check if desktop bridge is unavailable.
  }
  return checkForAppUpdateDirect(preferredSource: preferredSource);
}

Future<AppUpdateInfo> checkForAppUpdateDirect({
  http.Client? client,
  String? currentVersion,
  String? preferredSource,
  Future<String> Function()? loadPreferredSource,
  Future<void> Function(String source)? savePreferredSource,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final ownedClient = client == null;
  final httpClient = client ?? http.Client();
  try {
    final resolvedCurrentVersion =
        currentVersion ?? (await PackageInfo.fromPlatform()).version;
    final preferred = normalizeUpdateSource(
      preferredSource ??
          (loadPreferredSource != null
              ? await loadPreferredSource()
              : (await loadAppSettings()).updateSource),
    );
    final persistSource = savePreferredSource ??
        (String workingSource) async {
          await updateAppSettings(
            (latest) => latest.copyWith(updateSource: workingSource),
          );
        };

    final order = updateSourceOrder(preferred);
    final errors = <String>[];

    for (final source in order) {
      try {
        String latestVersion;
        if (source == updateSourceCnb) {
          final bytes = await _fetchBytesWithValidatedRedirects(
            httpClient,
            Uri.parse(cnbLatestYamlUrl),
            updateSourceCnb,
            timeout: timeout,
            maxBytes: _maxManifestBytes,
            headers: const {
              'Accept': 'text/yaml, text/plain, application/octet-stream, */*',
            },
          );
          final manifest = parseLatestYamlManifest(
            utf8.decode(bytes),
            source: updateSourceCnb,
          );
          latestVersion = manifest.version;
        } else {
          try {
            final bytes = await _fetchBytesWithValidatedRedirects(
              httpClient,
              Uri.parse(githubLatestYamlUrl),
              updateSourceGitHub,
              timeout: timeout,
              maxBytes: _maxManifestBytes,
              headers: const {
                'Accept': 'text/yaml, text/plain, application/octet-stream, */*',
              },
            );
            final manifest = parseLatestYamlManifest(
              utf8.decode(bytes),
              source: updateSourceGitHub,
            );
            latestVersion = manifest.version;
          } on UpdateSourceFailureException catch (e) {
            if (e.statusCode != 404) rethrow;
            final apiBytes = await _fetchBytesWithValidatedRedirects(
              httpClient,
              Uri.parse(githubReleaseApiUrl),
              updateSourceGitHub,
              timeout: timeout,
              maxBytes: _maxManifestBytes,
              headers: const {'Accept': 'application/vnd.github+json'},
              expectJson: true,
            );
            final data = jsonDecode(utf8.decode(apiBytes));
            if (data is! Map<String, dynamic>) {
              throw const UpdateSourceFailureException(
                'INVALID_MANIFEST',
                'GitHub API 返回格式无效',
                source: updateSourceGitHub,
              );
            }
            final tag = (data['tag_name']?.toString() ?? '')
                .trim()
                .replaceFirst(RegExp(r'^[vV]'), '');
            if (!_semverPattern.hasMatch(tag)) {
              throw const UpdateSourceFailureException(
                'INVALID_MANIFEST',
                'GitHub API 版本号无效',
                source: updateSourceGitHub,
              );
            }
            latestVersion = tag;
          }
        }

        final switched = source != preferred;
        if (switched) {
          try {
            await persistSource(source);
          } catch (_) {
            // Best-effort persist; do not fail an otherwise valid check.
          }
        }

        final isNewer = compareAppVersions(latestVersion, resolvedCurrentVersion) > 0;
        return AppUpdateInfo(
          state: isNewer ? 'external' : 'upToDate',
          currentVersion: resolvedCurrentVersion,
          latestVersion: latestVersion,
          releaseUrl: releasePageUrlForSource(source),
          installSupported: false,
          updateSource: source,
          activeSource: source,
          switchedFrom: switched ? preferred : null,
          message: switched
              ? '原更新源不可用，已自动切换并记住 ${updateSourceDisplayName(source)}'
              : '',
        );
      } on UpdateSecurityException catch (error) {
        return AppUpdateInfo(
          state: 'error',
          currentVersion: resolvedCurrentVersion,
          releaseUrl: releasePageUrlForSource(preferred),
          updateSource: preferred,
          activeSource: source,
          message: error.message,
        );
      } on UpdateIntegrityException catch (error) {
        return AppUpdateInfo(
          state: 'error',
          currentVersion: resolvedCurrentVersion,
          releaseUrl: releasePageUrlForSource(preferred),
          updateSource: preferred,
          activeSource: source,
          message: error.message,
        );
      } on UpdateCancelledException catch (error) {
        return AppUpdateInfo(
          state: 'idle',
          currentVersion: resolvedCurrentVersion,
          releaseUrl: releasePageUrlForSource(preferred),
          updateSource: preferred,
          activeSource: source,
          message: error.message,
        );
      } on UpdateSourceFailureException catch (error) {
        errors.add('${updateSourceDisplayName(source)}：${error.message}');
      }
    }

    return AppUpdateInfo(
      state: 'error',
      currentVersion: resolvedCurrentVersion,
      releaseUrl: releasePageUrlForSource(preferred),
      updateSource: preferred,
      activeSource: preferred,
      message: '检测更新失败（${errors.join('；')}）',
    );
  } finally {
    if (ownedClient) {
      httpClient.close();
    }
  }
}

Future<VerifiedUpdateDownload> downloadVerifiedUpdateArtifact({
  required String version,
  required String fileName,
  required int expectedSize,
  required String expectedSha512,
  String? expectedSha256,
  String? preferredSource,
  required http.Client client,
  Future<void> Function(String source)? savePreferredSource,
  bool Function()? isCancelled,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final safeName = assertSafeUpdateAssetName(fileName, requireExe: true);
  if (expectedSize <= 0 || expectedSize > _maxInstallerBytes) {
    throw const UpdateIntegrityException('SIZE_MISMATCH', '安装包清单体积无效');
  }
  if (!_sha512Base64Pattern.hasMatch(expectedSha512.trim())) {
    throw const UpdateIntegrityException('MANIFEST_MISSING_HASH', '安装包缺少有效的 SHA-512 校验值');
  }

  final preferred = normalizeUpdateSource(preferredSource);
  final order = updateSourceOrder(preferred);
  final errors = <String>[];

  for (final source in order) {
    if (isCancelled?.call() == true) {
      throw const UpdateCancelledException();
    }
    final pinnedUrl = pinnedReleaseAssetUrl(source, version, safeName);
    try {
      final bytes = await _fetchBytesWithValidatedRedirects(
        client,
        Uri.parse(pinnedUrl),
        source,
        timeout: timeout,
        maxBytes: expectedSize,
        headers: const {'Accept': 'application/octet-stream'},
        expectBinary: true,
        requirePinnedInitial: true,
        isCancelled: isCancelled,
      );
      if (isCancelled?.call() == true) {
        throw const UpdateCancelledException();
      }
      verifyUpdateBytesIntegrity(
        bytes,
        expectedSize: expectedSize,
        expectedSha512: expectedSha512,
        expectedSha256: expectedSha256,
      );
      final switched = source != preferred;
      if (switched && savePreferredSource != null) {
        try {
          await savePreferredSource(source);
        } catch (_) {
          // Best-effort persist.
        }
      }
      return VerifiedUpdateDownload(
        bytes: bytes,
        source: source,
        switchedFrom: switched ? preferred : null,
      );
    } on UpdateSecurityException {
      rethrow;
    } on UpdateIntegrityException {
      rethrow;
    } on UpdateCancelledException {
      rethrow;
    } on UpdateSourceFailureException catch (error) {
      errors.add('${updateSourceDisplayName(source)}：${error.message}');
    }
  }

  throw UpdateSourceFailureException(
    'ALL_SOURCES_FAILED',
    '所有更新源下载失败（${errors.join('；')}）',
    source: preferred,
  );
}

Future<AppUpdateInfo> getAppUpdateStatus() async {
  try {
    final desktop = await invokeDesktopUpdate('getUpdateStatus');
    if (desktop != null) {
      return AppUpdateInfo.fromJson(
        jsonDecode(desktop) as Map<String, dynamic>,
      );
    }
  } catch (_) {
    // Return idle state rather than hammering remote hosts during polling.
  }
  final package = await PackageInfo.fromPlatform();
  var source = updateSourceGitHub;
  try {
    source = (await loadAppSettings()).updateSource;
  } catch (_) {}
  return AppUpdateInfo(
    state: 'idle',
    currentVersion: package.version,
    updateSource: source,
    activeSource: source,
    releaseUrl: releasePageUrlForSource(source),
  );
}

Future<AppUpdateInfo?> setAppUpdateSource(String source) async {
  final normalized = normalizeUpdateSource(source);
  try {
    await updateAppSettings(
      (latest) => latest.copyWith(updateSource: normalized),
    );
  } catch (_) {
    // Continue syncing desktop bridge even if web/local settings threw.
  }
  try {
    final desktop = await invokeDesktopUpdate(
      'setUpdateSource',
      <String, Object?>{'source': normalized},
    );
    if (desktop != null) {
      return AppUpdateInfo.fromJson(
        jsonDecode(desktop) as Map<String, dynamic>,
      );
    }
  } catch (_) {}
  return null;
}

Future<AppUpdateInfo> downloadAppUpdate({String? preferredSource}) async {
  try {
    final request = preferredSource == null
        ? null
        : <String, Object?>{'preferredSource': normalizeUpdateSource(preferredSource)};
    final desktop = await invokeDesktopUpdate('downloadUpdate', request);
    if (desktop != null) {
      return AppUpdateInfo.fromJson(
        jsonDecode(desktop) as Map<String, dynamic>,
      );
    }
  } catch (_) {
    // Ignore bridge errors.
  }
  return getAppUpdateStatus();
}

Future<AppUpdateInfo> cancelAppUpdateDownload() async {
  try {
    final desktop = await invokeDesktopUpdate('cancelUpdateDownload');
    if (desktop != null) {
      return AppUpdateInfo.fromJson(
        jsonDecode(desktop) as Map<String, dynamic>,
      );
    }
  } catch (_) {}
  return getAppUpdateStatus();
}

List<int> _parseSemverParts(String version) {
  final core = version
      .trim()
      .replaceFirst(RegExp(r'^[vV]'), '')
      .split(RegExp(r'[-+]'))
      .first;
  return core.split('.').map((part) => int.tryParse(part) ?? 0).toList();
}

int compareAppVersions(String left, String right) {
  final a = _parseSemverParts(left);
  final b = _parseSemverParts(right);
  final len = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < (len < 3 ? 3 : len); i++) {
    final difference = (i < a.length ? a[i] : 0) - (i < b.length ? b[i] : 0);
    if (difference != 0) return difference;
  }
  return 0;
}

Future<void> openUpdateReleasePage({String? source}) async {
  final normalized = source == null ? null : normalizeUpdateSource(source);
  final opened = await invokeDesktopUpdate(
    'openUpdatePage',
    normalized == null ? null : <String, Object?>{'source': normalized},
  );
  if (opened != null) return;
  final target = releasePageUrlForSource(normalized);
  await launchUrl(
    Uri.parse(target),
    mode: LaunchMode.externalApplication,
  );
}

Future<void> installOrOpenAppUpdate(AppUpdateInfo info) async {
  if (info.installSupported && info.state == 'downloaded') {
    await invokeDesktopUpdate('installUpdate');
    return;
  }
  final opened = await invokeDesktopUpdate(
    'openUpdatePage',
    <String, Object?>{'source': info.effectiveSource},
  );
  if (opened != null) return;
  final targetUrl = info.releaseUrl.isNotEmpty
      ? info.releaseUrl
      : releasePageUrlForSource(info.effectiveSource);
  await launchUrl(
    Uri.parse(targetUrl),
    mode: LaunchMode.externalApplication,
  );
}
