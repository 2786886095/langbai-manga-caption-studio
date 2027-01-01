import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fsp from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const updater = require('./updater.js');

function buildManifest(version, payloadBuf, { includeSha256 = false, overrideSha512, overrideSize } = {}) {
  const fileName = `Langbai-Manga-Caption-Studio-Setup-${version}.exe`;
  const sha512 = overrideSha512 || crypto.createHash('sha512').update(payloadBuf).digest('base64');
  const sha256 = crypto.createHash('sha256').update(payloadBuf).digest('hex');
  const size = overrideSize ?? payloadBuf.length;
  return [
    `version: ${version}`,
    'files:',
    `  - url: ${fileName}`,
    `    sha512: ${sha512}`,
    ...(includeSha256 ? [`    sha256: ${sha256}`] : []),
    `    size: ${size}`,
    `path: ${fileName}`,
    `sha512: ${sha512}`,
    ...(includeSha256 ? [`sha256: ${sha256}`] : []),
    `releaseDate: '2027-01-01T12:00:00.000Z'`,
  ].join('\n');
}

function makeResponse(status, body = '', headers = {}) {
  const headerMap = new Map(
    Object.entries(headers).map(([k, v]) => [k.toLowerCase(), String(v)]),
  );
  const bytes = Buffer.isBuffer(body) ? body : Buffer.from(String(body), 'utf8');
  return {
    status,
    ok: status >= 200 && status < 300,
    headers: {
      get: (name) => headerMap.get(String(name).toLowerCase()) ?? null,
    },
    async arrayBuffer() {
      return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
    },
    body: new ReadableStream({
      start(controller) {
        if (bytes.length > 0) controller.enqueue(bytes);
        controller.close();
      },
    }),
  };
}

async function withTempDir(fn) {
  const dir = await fsp.mkdtemp(path.join(os.tmpdir(), 'langbai-updater-test-'));
  try {
    return await fn(dir);
  } finally {
    await fsp.rm(dir, { recursive: true, force: true }).catch(() => {});
  }
}

test('default source is github and legacy gitee normalizes cleanly to github', () => {
  assert.equal(updater.normalizeUpdateSource(undefined), 'github');
  assert.equal(updater.normalizeUpdateSource(''), 'github');
  assert.equal(updater.normalizeUpdateSource('gitee'), 'github');
  assert.equal(updater.normalizeUpdateSource('other'), 'github');
  assert.equal(updater.normalizeUpdateSource('cnb'), 'cnb');
  assert.equal(updater.normalizeUpdateSource('CNB'), 'cnb');
  assert.deepEqual(updater.updateSourceOrder('github'), ['github', 'cnb']);
  assert.deepEqual(updater.updateSourceOrder('cnb'), ['cnb', 'github']);
  assert.deepEqual(updater.updateSourceOrder('gitee'), ['github', 'cnb']);
});

test('default GitHub succeeds without touching CNB.cool across check and download', async () => {
  await withTempDir(async (dir) => {
    const payload = Buffer.from('MZ-valid-setup-installer-1.5.0-payload');
    const manifest = buildManifest('1.5.0', payload, { includeSha256: true });
    const seenUrls = [];
    const savedPatches = [];
    let settings = {};

    const fetchImpl = async (url) => {
      seenUrls.push(url);
      if (url === updater.GITHUB_LATEST_YAML_URL) {
        return makeResponse(302, '', {
          location: 'https://github.com/2786886095/langbai-manga-caption-studio/releases/download/v1.5.0/latest.yml',
          'content-type': 'text/html; charset=utf-8',
        });
      }
      if (url.endsWith('/releases/download/v1.5.0/latest.yml')) {
        return makeResponse(302, '', {
          location: 'https://release-assets.githubusercontent.com/assets/latest.yml',
        });
      }
      if (url === 'https://release-assets.githubusercontent.com/assets/latest.yml') {
        return makeResponse(200, manifest, { 'content-type': 'application/octet-stream' });
      }
      if (url === 'https://github.com/2786886095/langbai-manga-caption-studio/releases/download/v1.5.0/Langbai-Manga-Caption-Studio-Setup-1.5.0.exe') {
        return makeResponse(302, '', {
          location: 'https://objects.githubusercontent.com/assets/setup-1.5.0.exe',
        });
      }
      if (url === 'https://objects.githubusercontent.com/assets/setup-1.5.0.exe') {
        return makeResponse(200, payload, {
          'content-type': 'application/octet-stream',
          'content-length': payload.length,
        });
      }
      throw new Error(`Unexpected URL: ${url}`);
    };

    const ctrl = updater.createDesktopUpdater({
      currentVersion: '1.4.4',
      installSupported: true,
      updatesDir: dir,
      readSettings: async () => settings,
      saveSettings: async (patch) => {
        savedPatches.push(patch);
        settings = { ...settings, ...patch };
      },
      fetchImpl,
    });

    const checked = await ctrl.checkForUpdates();
    assert.equal(checked.state, 'available');
    assert.equal(checked.latestVersion, '1.5.0');
    assert.equal(checked.updateSource, 'github');
    assert.equal(checked.switchedFrom, null);
    assert.equal(seenUrls.some((u) => u.includes('cnb.cool')), false);

    const downloaded = await ctrl.downloadUpdate();
    assert.equal(downloaded.state, 'downloaded');
    assert.equal(downloaded.progress, 100);
    assert.equal(downloaded.updateSource, 'github');
    assert.equal(downloaded.switchedFrom, null);
    assert.equal(seenUrls.some((u) => u.includes('cnb.cool')), false);
    assert.equal(savedPatches.length, 0);
  });
});

test('GitHub failure auto-switches to CNB.cool, remembers cnb persistently, and never calls api.cnb.cool', async () => {
  await withTempDir(async (dir) => {
    const payload = Buffer.from('MZ-cnb-setup-1.5.0');
    const manifest = buildManifest('1.5.0', payload);
    const seenUrls = [];
    let settings = { updateSource: 'github' };

    const fetchImpl = async (url) => {
      seenUrls.push(url);
      assert.equal(url.includes('api.cnb.cool'), false, 'Client must never call api.cnb.cool');
      if (url.includes('github.com')) {
        return makeResponse(200, '<!DOCTYPE html><html><body>Captive Portal</body></html>', {
          'content-type': 'text/html; charset=utf-8',
        });
      }
      if (url === updater.CNB_LATEST_YAML_URL) {
        return makeResponse(302, '', {
          location: 'https://asset.cnb.cool/releases/v1.5.0/latest.yml',
        });
      }
      if (url === 'https://asset.cnb.cool/releases/v1.5.0/latest.yml') {
        return makeResponse(200, manifest, { 'content-type': 'application/octet-stream' });
      }
      throw new Error(`Unexpected URL: ${url}`);
    };

    const ctrl = updater.createDesktopUpdater({
      currentVersion: '1.4.4',
      installSupported: true,
      updatesDir: dir,
      readSettings: async () => settings,
      saveSettings: async (patch) => {
        settings = { ...settings, ...patch };
      },
      fetchImpl,
    });

    const checked = await ctrl.checkForUpdates();
    assert.equal(checked.state, 'available');
    assert.equal(checked.latestVersion, '1.5.0');
    assert.equal(checked.updateSource, 'cnb');
    assert.equal(checked.activeSource, 'cnb');
    assert.equal(checked.switchedFrom, 'github');
    assert.equal(checked.releaseUrl, updater.CNB_RELEASE_PAGE_URL);
    assert.equal(settings.updateSource, 'cnb');

    // Second check starts directly on remembered CNB.cool without touching GitHub.
    seenUrls.length = 0;
    const second = await ctrl.checkForUpdates();
    assert.equal(second.state, 'available');
    assert.equal(second.updateSource, 'cnb');
    assert.equal(second.switchedFrom, null);
    assert.equal(seenUrls.some((u) => u.includes('github.com')), false);
  });
});

test('CNB.cool failure auto-switches back to GitHub and remembers github', async () => {
  await withTempDir(async (dir) => {
    const payload = Buffer.from('MZ-gh-setup-1.5.1');
    const manifest = buildManifest('1.5.1', payload);
    let settings = { updateSource: 'cnb' };

    const fetchImpl = async (url) => {
      if (url.includes('cnb.cool')) {
        return makeResponse(503, 'Service Unavailable');
      }
      if (url === updater.GITHUB_LATEST_YAML_URL) {
        return makeResponse(200, manifest, { 'content-type': 'application/octet-stream' });
      }
      throw new Error(`Unexpected URL: ${url}`);
    };

    const ctrl = updater.createDesktopUpdater({
      currentVersion: '1.4.4',
      installSupported: true,
      updatesDir: dir,
      readSettings: async () => settings,
      saveSettings: async (patch) => {
        settings = { ...settings, ...patch };
      },
      fetchImpl,
    });

    const checked = await ctrl.checkForUpdates();
    assert.equal(checked.state, 'available');
    assert.equal(checked.latestVersion, '1.5.1');
    assert.equal(checked.updateSource, 'github');
    assert.equal(checked.switchedFrom, 'cnb');
    assert.equal(settings.updateSource, 'github');
  });
});

test('download phase fails over from GitHub to pinned CNB.cool URL and remembers cnb', async () => {
  await withTempDir(async (dir) => {
    const payload = Buffer.from('MZ-setup-download-failover-1.6.0');
    const manifest = buildManifest('1.6.0', payload, { includeSha256: true });
    let settings = { updateSource: 'github' };
    const downloadedUrls = [];

    const fetchImpl = async (url) => {
      downloadedUrls.push(url);
      if (url === updater.GITHUB_LATEST_YAML_URL) {
        return makeResponse(200, manifest, { 'content-type': 'application/octet-stream' });
      }
      if (url.startsWith('https://github.com/') && url.endsWith('.exe')) {
        const err = new Error('connect ETIMEDOUT');
        err.code = 'ETIMEDOUT';
        throw err;
      }
      if (url === 'https://cnb.cool/langbai-studio/langbai-manga-caption-studio/-/releases/download/v1.6.0/Langbai-Manga-Caption-Studio-Setup-1.6.0.exe') {
        return makeResponse(302, '', {
          location: 'https://asset.cnb.cool/pinned/setup-1.6.0.exe',
        });
      }
      if (url === 'https://asset.cnb.cool/pinned/setup-1.6.0.exe') {
        return makeResponse(200, payload, {
          'content-type': 'application/octet-stream',
          'content-length': payload.length,
        });
      }
      throw new Error(`Unexpected URL: ${url}`);
    };

    const ctrl = updater.createDesktopUpdater({
      currentVersion: '1.4.4',
      installSupported: true,
      updatesDir: dir,
      readSettings: async () => settings,
      saveSettings: async (patch) => {
        settings = { ...settings, ...patch };
      },
      fetchImpl,
    });

    const checked = await ctrl.checkForUpdates();
    assert.equal(checked.state, 'available');
    assert.equal(checked.updateSource, 'github');

    const downloaded = await ctrl.downloadUpdate();
    assert.equal(downloaded.state, 'downloaded');
    assert.equal(downloaded.updateSource, 'cnb');
    assert.equal(downloaded.switchedFrom, 'github');
    assert.equal(settings.updateSource, 'cnb');
    assert.equal(
      downloadedUrls.some((u) => u.includes('/releases/latest/download/') && u.endsWith('.exe')),
      false,
      'Executable must never use floating latest URL',
    );
  });
});

test('non-allowlisted redirect, non-HTTPS, custom port, credentials, and floating executable URL abort immediately without failover', async () => {
  assert.throws(
    () => updater.validateUpdateUrl('https://github.com/2786886095/langbai-manga-caption-studio/releases/latest/download/Setup.exe', 'github', { requirePinnedAsset: true }),
    (err) => err instanceof updater.UpdateSecurityError && err.code === 'FLOATING_EXECUTABLE_URL',
  );

  const badRedirects = [
    'https://evil.example.com/latest.yml',
    'http://asset.cnb.cool/latest.yml',
    'https://release-assets.githubusercontent.com:8443/latest.yml',
    'https://user:pass@github.com/latest.yml',
  ];

  for (const target of badRedirects) {
    await withTempDir(async (dir) => {
      const seenUrls = [];
      let settings = { updateSource: 'github' };
      const fetchImpl = async (url) => {
        seenUrls.push(url);
        return makeResponse(302, '', { location: target });
      };
      const ctrl = updater.createDesktopUpdater({
        currentVersion: '1.4.4',
        installSupported: true,
        updatesDir: dir,
        readSettings: async () => settings,
        saveSettings: async (patch) => {
          settings = { ...settings, ...patch };
        },
        fetchImpl,
      });

      const res = await ctrl.checkForUpdates();
      assert.equal(res.state, 'error');
      assert.equal(seenUrls.length, 1, `Should abort immediately on ${target} without failing over`);
      assert.equal(settings.updateSource, 'github');
    });
  }
});

test('tampered SHA-512 / SHA-256 hash or size mismatch is intercepted without failover or install', async () => {
  await withTempDir(async (dir) => {
    const expectedPayload = Buffer.from('MZ-genuine-installer-1.7.0');
    const tamperedPayload = Buffer.from('MZ-TAMPERED-installer-1.7.0'.slice(0, expectedPayload.length));
    const manifest = buildManifest('1.7.0', expectedPayload, { includeSha256: true });
    const seenUrls = [];
    let settings = { updateSource: 'github' };

    const fetchImpl = async (url) => {
      seenUrls.push(url);
      if (url === updater.GITHUB_LATEST_YAML_URL) {
        return makeResponse(200, manifest, { 'content-type': 'application/octet-stream' });
      }
      if (url.endsWith('.exe')) {
        return makeResponse(200, tamperedPayload, {
          'content-type': 'application/octet-stream',
          'content-length': tamperedPayload.length,
        });
      }
      throw new Error(`Unexpected URL: ${url}`);
    };

    const ctrl = updater.createDesktopUpdater({
      currentVersion: '1.4.4',
      installSupported: true,
      updatesDir: dir,
      readSettings: async () => settings,
      saveSettings: async (patch) => {
        settings = { ...settings, ...patch };
      },
      fetchImpl,
    });

    await ctrl.checkForUpdates();
    const res = await ctrl.downloadUpdate();
    assert.equal(res.state, 'error');
    assert.match(res.message, /SHA-512|校验失败/);
    assert.equal(seenUrls.some((u) => u.includes('cnb.cool')), false);
    assert.equal(settings.updateSource, 'github');

    const leftover = await fsp.readdir(path.join(dir, '1.7.0')).catch(() => []);
    assert.deepEqual(leftover, [], 'Tampered .part file must be deleted');
  });
});

test('user cancellation and local unsafe path abort immediately without failover', async () => {
  await assert.rejects(
    () => updater.assertSafeDownloadPath('relative/path', '1.8.0', 'Langbai-Manga-Caption-Studio-Setup-1.8.0.exe'),
    (err) => err instanceof updater.UpdateSecurityError && err.code === 'UNSAFE_PATH',
  );
  await assert.rejects(
    () => updater.assertSafeDownloadPath(os.tmpdir(), '1.8.0', '../evil.exe'),
    (err) => err instanceof updater.UpdateSecurityError && err.code === 'UNSAFE_PATH',
  );

  await withTempDir(async (dir) => {
    const payload = Buffer.from('MZ-cancel-test-1.8.0');
    const manifest = buildManifest('1.8.0', payload);
    const seenUrls = [];
    const controller = new AbortController();

    const fetchImpl = async (url) => {
      seenUrls.push(url);
      if (url === updater.GITHUB_LATEST_YAML_URL) {
        return makeResponse(200, manifest, { 'content-type': 'application/octet-stream' });
      }
      controller.abort();
      const abortErr = new Error('The operation was aborted');
      abortErr.name = 'AbortError';
      throw abortErr;
    };

    const ctrl = updater.createDesktopUpdater({
      currentVersion: '1.4.4',
      installSupported: true,
      updatesDir: dir,
      fetchImpl,
    });

    await ctrl.checkForUpdates();
    const res = await ctrl.downloadUpdate({ signal: controller.signal });
    assert.equal(res.state, 'available');
    assert.equal(seenUrls.some((u) => u.includes('cnb.cool')), false);
  });
});

test('installUpdate re-verifies installer integrity before spawning and blocks tampered file on disk', async () => {
  await withTempDir(async (dir) => {
    const payload = Buffer.from('MZ-verified-setup-1.9.0');
    const manifest = buildManifest('1.9.0', payload, { includeSha256: true });
    const spawned = [];
    let quitCalled = false;

    const fetchImpl = async (url) => {
      if (url === updater.GITHUB_LATEST_YAML_URL) {
        return makeResponse(200, manifest, { 'content-type': 'application/octet-stream' });
      }
      if (url.endsWith('.exe')) {
        return makeResponse(200, payload, { 'content-type': 'application/octet-stream' });
      }
      throw new Error(`Unexpected URL: ${url}`);
    };

    const ctrl = updater.createDesktopUpdater({
      currentVersion: '1.4.4',
      installSupported: true,
      updatesDir: dir,
      fetchImpl,
      spawnImpl: (exe, args) => {
        spawned.push({ exe, args });
        return { once() {}, unref() {} };
      },
      quitApp: () => {
        quitCalled = true;
      },
    });

    await ctrl.checkForUpdates();
    const dl = await ctrl.downloadUpdate();
    assert.equal(dl.state, 'downloaded');

    // Tamper on disk before install -> must reject!
    const installerPath = path.join(dir, '1.9.0', 'Langbai-Manga-Caption-Studio-Setup-1.9.0.exe');
    await fsp.writeFile(installerPath, Buffer.from('MZ-MODIFIED-setup-1.9.0'));
    await assert.rejects(
      () => ctrl.installUpdate(),
      (err) => err instanceof updater.UpdateIntegrityError && err.code === 'HASH_MISMATCH',
    );
    assert.equal(spawned.length, 0);
    assert.equal(quitCalled, false);

    // Restore valid bytes and verify install spawns cleanly.
    await fsp.writeFile(installerPath, payload);
    const installRes = await ctrl.downloadUpdate();
    assert.equal(installRes.state, 'downloaded');
    const status = await ctrl.installUpdate();
    assert.equal(status, 'ok');
    assert.equal(spawned.length, 1);
    assert.deepEqual(spawned[0].args, ['--updated', '--force-run']);
  });
});
