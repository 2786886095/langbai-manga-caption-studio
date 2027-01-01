import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bubble_caption_studio/src/app_settings.dart';
import 'package:bubble_caption_studio/src/app_theme.dart';
import 'package:bubble_caption_studio/src/settings_dialog.dart';
import 'package:bubble_caption_studio/src/update_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

String _buildLatestYaml(
  String version,
  Uint8List bytes, {
  bool includeSha256 = false,
  String? overrideSha512,
  int? overrideSize,
}) {
  final fileName = 'Langbai-Manga-Caption-Studio-Setup-$version.exe';
  final digest512 = overrideSha512 ?? base64Encode(sha512.convert(bytes).bytes);
  final digest256 = sha256.convert(bytes).toString();
  final size = overrideSize ?? bytes.length;
  final lines = <String>[
    'version: $version',
    'files:',
    '  - url: $fileName',
    '    sha512: $digest512',
    if (includeSha256) '    sha256: $digest256',
    '    size: $size',
    'path: $fileName',
    'sha512: $digest512',
    if (includeSha256) 'sha256: $digest256',
    "releaseDate: '2027-01-01T12:00:00.000Z'",
  ];
  return lines.join('\n');
}

void main() {
  test('AppSettings defaults updateSource to github and migrates legacy gitee to github', () {
    const defaults = AppSettings();
    expect(defaults.updateSource, updateSourceGitHub);
    expect(normalizeUpdateSource('gitee'), updateSourceGitHub);
    expect(normalizeUpdateSource('CNB'), updateSourceCnb);
    expect(updateSourceOrder('github'), [updateSourceGitHub, updateSourceCnb]);
    expect(updateSourceOrder('cnb'), [updateSourceCnb, updateSourceGitHub]);
    expect(updateSourceOrder('gitee'), [updateSourceGitHub, updateSourceCnb]);

    final restoredCnb = AppSettings.fromJson(
      defaults.copyWith(updateSource: updateSourceCnb).toJson(),
    );
    expect(restoredCnb.updateSource, updateSourceCnb);

    final restoredLegacy = AppSettings.fromJson({'updateSource': 'gitee'});
    expect(restoredLegacy.updateSource, updateSourceGitHub);
  });

  test('default GitHub check succeeds without touching CNB.cool', () async {
    final payload = Uint8List.fromList(utf8.encode('MZ-setup-1.5.0'));
    final yml = _buildLatestYaml('1.5.0', payload);
    final seenUrls = <String>[];
    final savedSources = <String>[];

    final client = MockClient.streaming((request, bodyStream) async {
      final url = request.url.toString();
      seenUrls.add(url);
      if (url == githubLatestYamlUrl) {
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          302,
          headers: const {
            'location':
                'https://release-assets.githubusercontent.com/r/v1.5.0/latest.yml',
            'content-type': 'text/html; charset=utf-8',
          },
        );
      }
      if (url ==
          'https://release-assets.githubusercontent.com/r/v1.5.0/latest.yml') {
        final data = utf8.encode(yml);
        return http.StreamedResponse(
          Stream<List<int>>.value(data),
          200,
          contentLength: data.length,
          headers: const {'content-type': 'application/octet-stream'},
        );
      }
      throw StateError('Unexpected request: $url');
    });

    final info = await checkForAppUpdateDirect(
      client: client,
      currentVersion: '1.4.4',
      loadPreferredSource: () async => updateSourceGitHub,
      savePreferredSource: (source) async => savedSources.add(source),
    );

    expect(info.state, 'external');
    expect(info.latestVersion, '1.5.0');
    expect(info.updateSource, updateSourceGitHub);
    expect(info.switchedFrom, isNull);
    expect(info.releaseUrl, githubReleasePageUrl);
    expect(seenUrls.any((u) => u.contains('cnb.cool')), isFalse);
    expect(savedSources, isEmpty);
  });

  test('GitHub failure switches to CNB.cool, persists cnb, and never touches api.cnb.cool', () async {
    final payload = Uint8List.fromList(utf8.encode('MZ-cnb-1.5.0'));
    final yml = _buildLatestYaml('1.5.0', payload);
    var persistedSource = updateSourceGitHub;
    final seenUrls = <String>[];

    final client = MockClient.streaming((request, bodyStream) async {
      final url = request.url.toString();
      seenUrls.add(url);
      expect(url.contains('api.cnb.cool'), isFalse);
      if (url.contains('github.com')) {
        final html = utf8.encode('<!DOCTYPE html><html><body>Blocked</body></html>');
        return http.StreamedResponse(
          Stream<List<int>>.value(html),
          200,
          contentLength: html.length,
          headers: const {'content-type': 'text/html; charset=utf-8'},
        );
      }
      if (url == cnbLatestYamlUrl) {
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          302,
          headers: const {
            'location': 'https://asset.cnb.cool/v1.5.0/latest.yml',
          },
        );
      }
      if (url == 'https://asset.cnb.cool/v1.5.0/latest.yml') {
        final data = utf8.encode(yml);
        return http.StreamedResponse(
          Stream<List<int>>.value(data),
          200,
          contentLength: data.length,
          headers: const {'content-type': 'application/octet-stream'},
        );
      }
      throw StateError('Unexpected request: $url');
    });

    final first = await checkForAppUpdateDirect(
      client: client,
      currentVersion: '1.4.4',
      loadPreferredSource: () async => persistedSource,
      savePreferredSource: (source) async => persistedSource = source,
    );

    expect(first.state, 'external');
    expect(first.latestVersion, '1.5.0');
    expect(first.updateSource, updateSourceCnb);
    expect(first.switchedFrom, updateSourceGitHub);
    expect(first.releaseUrl, cnbReleasePageUrl);
    expect(persistedSource, updateSourceCnb);

    // Subsequent check remembers CNB.cool and skips GitHub completely.
    seenUrls.clear();
    final second = await checkForAppUpdateDirect(
      client: client,
      currentVersion: '1.5.0',
      loadPreferredSource: () async => persistedSource,
      savePreferredSource: (source) async => persistedSource = source,
    );
    expect(second.state, 'upToDate');
    expect(second.updateSource, updateSourceCnb);
    expect(second.switchedFrom, isNull);
    expect(seenUrls.any((u) => u.contains('github.com')), isFalse);
  });

  test('CNB.cool failure switches back to GitHub and persists github', () async {
    final payload = Uint8List.fromList(utf8.encode('MZ-gh-1.5.2'));
    final yml = _buildLatestYaml('1.5.2', payload);
    var persistedSource = updateSourceCnb;

    final client = MockClient.streaming((request, bodyStream) async {
      final url = request.url.toString();
      if (url.contains('cnb.cool')) {
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          503,
        );
      }
      if (url == githubLatestYamlUrl) {
        final data = utf8.encode(yml);
        return http.StreamedResponse(
          Stream<List<int>>.value(data),
          200,
          contentLength: data.length,
          headers: const {'content-type': 'application/octet-stream'},
        );
      }
      throw StateError('Unexpected request: $url');
    });

    final info = await checkForAppUpdateDirect(
      client: client,
      currentVersion: '1.4.4',
      loadPreferredSource: () async => persistedSource,
      savePreferredSource: (source) async => persistedSource = source,
    );

    expect(info.state, 'external');
    expect(info.latestVersion, '1.5.2');
    expect(info.updateSource, updateSourceGitHub);
    expect(info.switchedFrom, updateSourceCnb);
    expect(persistedSource, updateSourceGitHub);
  });

  test('non-allowlisted redirect, non-HTTPS, custom port, or credentials abort immediately without failover', () async {
    final badTargets = <String>[
      'https://evil.example.com/latest.yml',
      'http://asset.cnb.cool/latest.yml',
      'https://github.com:8443/latest.yml',
      'https://user:pass@github.com/latest.yml',
    ];

    for (final target in badTargets) {
      final seenUrls = <String>[];
      var persistedSource = updateSourceGitHub;
      final client = MockClient.streaming((request, bodyStream) async {
        seenUrls.add(request.url.toString());
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          302,
          headers: {'location': target},
        );
      });

      final info = await checkForAppUpdateDirect(
        client: client,
        currentVersion: '1.4.4',
        loadPreferredSource: () async => persistedSource,
        savePreferredSource: (source) async => persistedSource = source,
      );

      expect(info.state, 'error', reason: 'Must block redirect to $target');
      expect(seenUrls.length, 1, reason: 'Must not failover on untrusted redirect $target');
      expect(persistedSource, updateSourceGitHub);
    }
  });

  test('verified artifact download enforces pinned URL, failover persistence, hash integrity, and cancellation', () async {
    expect(
      () => validateUpdateUri(
        Uri.parse(
          'https://github.com/2786886095/langbai-manga-caption-studio/releases/latest/download/Setup.exe',
        ),
        updateSourceGitHub,
        requirePinnedAsset: true,
      ),
      throwsA(isA<UpdateSecurityException>()),
    );
    expect(
      () => assertSafeUpdateAssetName('../evil.exe', requireExe: true),
      throwsA(isA<UpdateSecurityException>()),
    );

    final validBytes = Uint8List.fromList(utf8.encode('MZ-verified-binary-1.6.0'));
    final validSha512 = base64Encode(sha512.convert(validBytes).bytes);
    final validSha256 = sha256.convert(validBytes).toString();
    var persistedSource = updateSourceGitHub;

    // 1) GitHub 502 -> auto failover to pinned CNB.cool + verify SHA-512 & SHA-256 + remember CNB.
    final failoverClient = MockClient.streaming((request, bodyStream) async {
      final url = request.url.toString();
      if (url.startsWith('https://github.com/')) {
        return http.StreamedResponse(const Stream<List<int>>.empty(), 502);
      }
      if (url ==
          'https://cnb.cool/langbai-studio/langbai-manga-caption-studio/-/releases/download/v1.6.0/Langbai-Manga-Caption-Studio-Setup-1.6.0.exe') {
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          302,
          headers: const {'location': 'https://asset.cnb.cool/v1.6.0/setup.exe'},
        );
      }
      if (url == 'https://asset.cnb.cool/v1.6.0/setup.exe') {
        return http.StreamedResponse(
          Stream<List<int>>.value(validBytes),
          200,
          contentLength: validBytes.length,
          headers: const {'content-type': 'application/octet-stream'},
        );
      }
      throw StateError('Unexpected URL: $url');
    });

    final downloaded = await downloadVerifiedUpdateArtifact(
      version: '1.6.0',
      fileName: 'Langbai-Manga-Caption-Studio-Setup-1.6.0.exe',
      expectedSize: validBytes.length,
      expectedSha512: validSha512,
      expectedSha256: validSha256,
      preferredSource: updateSourceGitHub,
      client: failoverClient,
      savePreferredSource: (source) async => persistedSource = source,
    );
    expect(downloaded.source, updateSourceCnb);
    expect(downloaded.switchedFrom, updateSourceGitHub);
    expect(downloaded.bytes, validBytes);
    expect(persistedSource, updateSourceCnb);

    // 2) Tampered bytes -> immediately rejected with UpdateIntegrityException, no failover!
    final tamperedBytes = Uint8List.fromList(utf8.encode('MZ-TAMPERED-binary-1.6.0'));
    final seenTamperedUrls = <String>[];
    final tamperClient = MockClient.streaming((request, bodyStream) async {
      seenTamperedUrls.add(request.url.toString());
      return http.StreamedResponse(
        Stream<List<int>>.value(tamperedBytes),
        200,
        contentLength: tamperedBytes.length,
        headers: const {'content-type': 'application/octet-stream'},
      );
    });

    await expectLater(
      () => downloadVerifiedUpdateArtifact(
        version: '1.6.0',
        fileName: 'Langbai-Manga-Caption-Studio-Setup-1.6.0.exe',
        expectedSize: validBytes.length,
        expectedSha512: validSha512,
        expectedSha256: validSha256,
        preferredSource: updateSourceGitHub,
        client: tamperClient,
      ),
      throwsA(isA<UpdateIntegrityException>()),
    );
    expect(seenTamperedUrls.any((u) => u.contains('cnb.cool')), isFalse);

    // 3) User cancellation -> immediately aborts without failover!
    await expectLater(
      () => downloadVerifiedUpdateArtifact(
        version: '1.6.0',
        fileName: 'Langbai-Manga-Caption-Studio-Setup-1.6.0.exe',
        expectedSize: validBytes.length,
        expectedSha512: validSha512,
        preferredSource: updateSourceGitHub,
        client: failoverClient,
        isCancelled: () => true,
      ),
      throwsA(isA<UpdateCancelledException>()),
    );
  });

  testWidgets('SettingsDialog displays update source selector and CNB.cool mirror shortcut without overflow', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showAppSettingsDialog(
                  context,
                  const AppSettings(),
                ),
                child: const Text('OPEN_SETTINGS'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('OPEN_SETTINGS'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.byKey(const ValueKey('settings-update-source')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-open-cnb-releases')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-open-github-releases')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
