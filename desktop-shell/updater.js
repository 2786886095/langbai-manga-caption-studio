const crypto = require('node:crypto');
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const path = require('node:path');
const { spawn } = require('node:child_process');
const { Readable } = require('node:stream');

const UPDATE_SOURCE_GITHUB = 'github';
const UPDATE_SOURCE_CNB = 'cnb';

const GITHUB_OWNER = '2786886095';
const GITHUB_REPO = 'langbai-manga-caption-studio';
const CNB_ORG = 'langbai-studio';
const CNB_REPO = 'langbai-manga-caption-studio';

const GITHUB_RELEASE_PAGE_URL =
  `https://github.com/${GITHUB_OWNER}/${GITHUB_REPO}/releases/latest`;
const CNB_RELEASE_PAGE_URL =
  `https://cnb.cool/${CNB_ORG}/${CNB_REPO}/-/releases/latest`;

const GITHUB_LATEST_YAML_URL =
  `https://github.com/${GITHUB_OWNER}/${GITHUB_REPO}/releases/latest/download/latest.yml`;
const CNB_LATEST_YAML_URL =
  `https://cnb.cool/${CNB_ORG}/${CNB_REPO}/-/releases/latest/download/latest.yml`;
const GITHUB_RELEASE_API_URL =
  `https://api.github.com/repos/${GITHUB_OWNER}/${GITHUB_REPO}/releases/latest`;

const ALLOWED_HOSTS = Object.freeze({
  [UPDATE_SOURCE_GITHUB]: new Set([
    'github.com',
    'api.github.com',
    'objects.githubusercontent.com',
    'release-assets.githubusercontent.com',
  ]),
  [UPDATE_SOURCE_CNB]: new Set([
    'cnb.cool',
    'asset.cnb.cool',
  ]),
});

const SEMVER_RE = /^\d+\.\d+\.\d+(?:[-+][A-Za-z0-9.-]+)?$/;
const SHA512_BASE64_RE = /^[A-Za-z0-9+/]{86}==$/;
const SHA256_HEX_RE = /^[a-f0-9]{64}$/i;
const MAX_MANIFEST_BYTES = 256 * 1024;
const MAX_INSTALLER_BYTES = 2 * 1024 * 1024 * 1024;
const REDIRECT_STATUSES = new Set([301, 302, 303, 307, 308]);
const FAILOVER_HTTP_STATUSES = new Set([403, 404, 408, 429, 500, 502, 503, 504, 520, 521, 522, 523, 524, 618]);
const RETRYABLE_NETWORK_CODES = new Set([
  'ENOTFOUND',
  'ETIMEDOUT',
  'ECONNABORTED',
  'ECONNRESET',
  'EAI_AGAIN',
  'ECONNREFUSED',
  'EHOSTUNREACH',
  'ENETUNREACH',
  'EPIPE',
  'UND_ERR_CONNECT_TIMEOUT',
  'UND_ERR_HEADERS_TIMEOUT',
  'UND_ERR_BODY_TIMEOUT',
  'UND_ERR_SOCKET',
  'UND_ERR_ABORTED',
]);

class UpdateSecurityError extends Error {
  constructor(code, message) {
    super(message);
    this.name = 'UpdateSecurityError';
    this.code = code;
    this.failoverAllowed = false;
  }
}

class UpdateIntegrityError extends Error {
  constructor(code, message) {
    super(message);
    this.name = 'UpdateIntegrityError';
    this.code = code;
    this.failoverAllowed = false;
  }
}

class UpdateAbortError extends Error {
  constructor(message = '已取消更新下载') {
    super(message);
    this.name = 'UpdateAbortError';
    this.code = 'CANCELLED';
    this.failoverAllowed = false;
  }
}

class UpdateSourceFailureError extends Error {
  constructor(code, message, { status = 0, source = '' } = {}) {
    super(message);
    this.name = 'UpdateSourceFailureError';
    this.code = code;
    this.status = status;
    this.source = source;
    this.failoverAllowed = true;
  }
}

function normalizeUpdateSource(raw) {
  return String(raw || '').trim().toLowerCase() === UPDATE_SOURCE_CNB
    ? UPDATE_SOURCE_CNB
    : UPDATE_SOURCE_GITHUB;
}

function updateSourceOrder(preferred) {
  const primary = normalizeUpdateSource(preferred);
  return primary === UPDATE_SOURCE_CNB
    ? [UPDATE_SOURCE_CNB, UPDATE_SOURCE_GITHUB]
    : [UPDATE_SOURCE_GITHUB, UPDATE_SOURCE_CNB];
}

function sourceDisplayName(source) {
  return normalizeUpdateSource(source) === UPDATE_SOURCE_CNB
    ? 'CNB.cool 中国站镜像'
    : 'GitHub';
}

function releasePageUrlForSource(source) {
  return normalizeUpdateSource(source) === UPDATE_SOURCE_CNB
    ? CNB_RELEASE_PAGE_URL
    : GITHUB_RELEASE_PAGE_URL;
}

function latestYamlUrlForSource(source) {
  return normalizeUpdateSource(source) === UPDATE_SOURCE_CNB
    ? CNB_LATEST_YAML_URL
    : GITHUB_LATEST_YAML_URL;
}

function expectedInstallerName(version) {
  if (!SEMVER_RE.test(String(version || ''))) {
    throw new UpdateSecurityError('INVALID_VERSION', `无效的版本号：${version}`);
  }
  return `Langbai-Manga-Caption-Studio-Setup-${version}.exe`;
}

function assertSafeAssetName(value, { requireExe = false } = {}) {
  const raw = String(value ?? '').trim();
  const base = path.posix.basename(raw);
  if (
    !raw ||
    raw !== base ||
    raw.includes('/') ||
    raw.includes('\\') ||
    raw.includes('..') ||
    raw.includes('\0') ||
    !/^[A-Za-z0-9._-]+$/.test(raw)
  ) {
    throw new UpdateSecurityError('UNSAFE_PATH', `拒绝不安全的更新文件名：${raw}`);
  }
  if (requireExe && !raw.toLowerCase().endsWith('.exe')) {
    throw new UpdateSecurityError('UNSAFE_PATH', `安装包必须为 .exe 可执行文件：${raw}`);
  }
  return raw;
}

function pinnedAssetUrl(source, version, fileName) {
  const normalizedSource = normalizeUpdateSource(source);
  const cleanVersion = String(version || '').trim().replace(/^v/i, '');
  if (!SEMVER_RE.test(cleanVersion)) {
    throw new UpdateSecurityError('INVALID_VERSION', `无效的固定版本号：${version}`);
  }
  const safeName = assertSafeAssetName(fileName);
  const encodedVersion = encodeURIComponent(`v${cleanVersion}`);
  const encodedName = encodeURIComponent(safeName);
  if (normalizedSource === UPDATE_SOURCE_CNB) {
    return `https://cnb.cool/${CNB_ORG}/${CNB_REPO}/-/releases/download/${encodedVersion}/${encodedName}`;
  }
  return `https://github.com/${GITHUB_OWNER}/${GITHUB_REPO}/releases/download/${encodedVersion}/${encodedName}`;
}

function validateUpdateUrl(
  rawUrl,
  source,
  { isRedirect = false, requirePinnedAsset = false } = {},
) {
  let parsed;
  try {
    parsed = new URL(String(rawUrl || ''));
  } catch {
    throw new UpdateSecurityError(
      isRedirect ? 'UNTRUSTED_REDIRECT' : 'UNTRUSTED_URL',
      `更新地址格式无效：${rawUrl}`,
    );
  }
  const normalizedSource = normalizeUpdateSource(source);
  const allowed = ALLOWED_HOSTS[normalizedSource];
  const host = parsed.hostname.toLowerCase();
  if (parsed.protocol !== 'https:') {
    throw new UpdateSecurityError(
      isRedirect ? 'UNTRUSTED_REDIRECT' : 'UNTRUSTED_URL',
      `拒绝非 HTTPS 更新地址：${parsed.protocol}//${host}`,
    );
  }
  if (parsed.port !== '') {
    throw new UpdateSecurityError(
      isRedirect ? 'UNTRUSTED_REDIRECT' : 'UNTRUSTED_URL',
      `拒绝带自定义端口的更新地址：${host}:${parsed.port}`,
    );
  }
  if (parsed.username !== '' || parsed.password !== '') {
    throw new UpdateSecurityError(
      isRedirect ? 'UNTRUSTED_REDIRECT' : 'UNTRUSTED_URL',
      `拒绝包含凭据的更新地址：${host}`,
    );
  }
  if (!allowed.has(host)) {
    throw new UpdateSecurityError(
      isRedirect ? 'UNTRUSTED_REDIRECT' : 'UNTRUSTED_URL',
      `拒绝非白名单更新域名：${host}`,
    );
  }
  if (
    requirePinnedAsset &&
    /\/releases\/latest(?:\/|$)/i.test(parsed.pathname)
  ) {
    throw new UpdateSecurityError(
      'FLOATING_EXECUTABLE_URL',
      `禁止使用浮动 latest 地址下载安装包：${parsed.pathname}`,
    );
  }
  return parsed.href;
}

function parseSemverParts(raw) {
  return String(raw || '')
    .trim()
    .replace(/^v/i, '')
    .split(/[-+]/)[0]
    .split('.')
    .map((part) => {
      const n = Number.parseInt(part, 10);
      return Number.isFinite(n) ? n : 0;
    });
}

function compareVersions(left, right) {
  const a = parseSemverParts(left);
  const b = parseSemverParts(right);
  const len = Math.max(3, a.length, b.length);
  for (let i = 0; i < len; i += 1) {
    const diff = (a[i] || 0) - (b[i] || 0);
    if (diff !== 0) return diff > 0 ? 1 : -1;
  }
  return 0;
}

function stripYamlScalar(raw) {
  const value = String(raw || '').trim();
  if (
    (value.startsWith('"') && value.endsWith('"')) ||
    (value.startsWith("'") && value.endsWith("'"))
  ) {
    return value.slice(1, -1).trim();
  }
  return value;
}

function looksLikeHtml(text) {
  const sample = String(text || '').trimStart().slice(0, 512).toLowerCase();
  return (
    sample.startsWith('<!doctype html') ||
    sample.startsWith('<html') ||
    sample.includes('<head>') ||
    sample.includes('<body')
  );
}

function parseLatestYaml(yamlText, { source = UPDATE_SOURCE_GITHUB } = {}) {
  const normalizedSource = normalizeUpdateSource(source);
  const text = String(yamlText || '');
  if (!text.trim() || looksLikeHtml(text)) {
    throw new UpdateSourceFailureError(
      'HTML_HIJACK',
      `${sourceDisplayName(normalizedSource)} 返回了异常网页内容，而非更新清单`,
      { source: normalizedSource },
    );
  }

  const top = {};
  const files = [];
  let inFiles = false;
  let currentFile = null;

  const lines = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  for (const rawLine of lines) {
    const trimmed = rawLine.trim();
    if (!trimmed || trimmed.startsWith('#')) continue;
    const indent = rawLine.length - rawLine.trimStart().length;

    if (indent === 0) {
      inFiles = false;
      currentFile = null;
      const match = /^([A-Za-z0-9_]+)\s*:\s*(.*)$/.exec(trimmed);
      if (!match) continue;
      const key = match[1];
      const value = stripYamlScalar(match[2]);
      if (key === 'files' && value === '') {
        inFiles = true;
      } else {
        top[key] = value;
      }
      continue;
    }

    if (!inFiles) continue;
    const listItemMatch = /^-\s*([A-Za-z0-9_]+)\s*:\s*(.*)$/.exec(trimmed);
    if (listItemMatch) {
      currentFile = {
        [listItemMatch[1]]: stripYamlScalar(listItemMatch[2]),
      };
      files.push(currentFile);
      continue;
    }
    const fieldMatch = /^([A-Za-z0-9_]+)\s*:\s*(.*)$/.exec(trimmed);
    if (fieldMatch && currentFile) {
      currentFile[fieldMatch[1]] = stripYamlScalar(fieldMatch[2]);
    }
  }

  const version = String(top.version || '').trim().replace(/^v/i, '');
  if (!SEMVER_RE.test(version)) {
    throw new UpdateSourceFailureError(
      'INVALID_MANIFEST',
      `${sourceDisplayName(normalizedSource)} 更新清单缺少有效版本号`,
      { source: normalizedSource },
    );
  }

  const installerName = expectedInstallerName(version);
  const topPath = String(top.path || '').trim();
  const topSha512 = String(top.sha512 || '').trim();
  const topSha256 = String(top.sha256 || '').trim().toLowerCase();

  if (topPath !== installerName) {
    throw new UpdateIntegrityError(
      'MANIFEST_MISMATCH',
      `${sourceDisplayName(normalizedSource)} 更新清单安装包名称不一致`,
    );
  }
  if (!SHA512_BASE64_RE.test(topSha512)) {
    throw new UpdateIntegrityError(
      'MANIFEST_MISSING_HASH',
      `${sourceDisplayName(normalizedSource)} 更新清单缺少有效的 SHA-512 校验值`,
    );
  }

  const matchingFiles = files.filter((entry) => entry && entry.url === installerName);
  if (matchingFiles.length !== 1) {
    throw new UpdateIntegrityError(
      'MANIFEST_MISMATCH',
      `${sourceDisplayName(normalizedSource)} 更新清单未包含唯一合法安装包条目`,
    );
  }
  const fileEntry = matchingFiles[0];
  const size = Number(fileEntry.size);
  if (!Number.isSafeInteger(size) || size <= 0 || size > MAX_INSTALLER_BYTES) {
    throw new UpdateIntegrityError(
      'MANIFEST_INVALID_SIZE',
      `${sourceDisplayName(normalizedSource)} 更新清单安装包大小无效`,
    );
  }
  if (String(fileEntry.sha512 || '').trim() !== topSha512) {
    throw new UpdateIntegrityError(
      'MANIFEST_MISMATCH',
      `${sourceDisplayName(normalizedSource)} 更新清单 SHA-512 校验值不一致`,
    );
  }

  const entrySha256 = String(fileEntry.sha256 || '').trim().toLowerCase();
  if (topSha256 && !SHA256_HEX_RE.test(topSha256)) {
    throw new UpdateIntegrityError('MANIFEST_INVALID_HASH', '更新清单 SHA-256 格式无效');
  }
  if (entrySha256 && !SHA256_HEX_RE.test(entrySha256)) {
    throw new UpdateIntegrityError('MANIFEST_INVALID_HASH', '更新清单文件 SHA-256 格式无效');
  }
  if (topSha256 && entrySha256 && topSha256 !== entrySha256) {
    throw new UpdateIntegrityError('MANIFEST_MISMATCH', '更新清单 SHA-256 不一致');
  }
  const sha256 = entrySha256 || topSha256 || '';

  const pinnedUrl = pinnedAssetUrl(normalizedSource, version, installerName);
  validateUpdateUrl(pinnedUrl, normalizedSource, { requirePinnedAsset: true });

  return Object.freeze({
    source: normalizedSource,
    version,
    fileName: installerName,
    size,
    sha512: topSha512,
    sha256,
    pinnedUrl,
    releaseUrl: releasePageUrlForSource(normalizedSource),
  });
}

async function assertSafeDownloadPath(baseDir, version, fileName) {
  if (!baseDir || !path.isAbsolute(baseDir)) {
    throw new UpdateSecurityError('UNSAFE_PATH', '本地更新缓存目录不是合法的绝对路径');
  }
  const cleanVersion = String(version || '').trim().replace(/^v/i, '');
  if (!SEMVER_RE.test(cleanVersion)) {
    throw new UpdateSecurityError('UNSAFE_PATH', `拒绝非法的更新版本目录名：${version}`);
  }
  const safeName = assertSafeAssetName(fileName, { requireExe: true });
  const resolvedBase = path.resolve(baseDir);
  const versionDir = path.resolve(resolvedBase, cleanVersion);
  const targetPath = path.resolve(versionDir, safeName);

  const relVersion = path.relative(resolvedBase, versionDir);
  const relTarget = path.relative(versionDir, targetPath);
  if (
    !relVersion ||
    relVersion.startsWith('..') ||
    path.isAbsolute(relVersion) ||
    !relTarget ||
    relTarget.startsWith('..') ||
    path.isAbsolute(relTarget)
  ) {
    throw new UpdateSecurityError('UNSAFE_PATH', '本地更新路径越界，已拦截');
  }

  for (const candidate of [resolvedBase, versionDir, targetPath, `${targetPath}.part`]) {
    try {
      const stat = await fsp.lstat(candidate);
      if (stat.isSymbolicLink()) {
        throw new UpdateSecurityError('UNSAFE_PATH', `拒绝通过符号链接写入更新文件：${candidate}`);
      }
    } catch (error) {
      if (error instanceof UpdateSecurityError) throw error;
      if (!error || error.code !== 'ENOENT') {
        throw new UpdateSecurityError('UNSAFE_PATH', `无法校验本地更新路径安全性：${error?.message || error}`);
      }
    }
  }
  return { versionDir, targetPath };
}

function isAbortLikeError(error, signal) {
  if (signal && signal.aborted) return true;
  if (!error) return false;
  if (error instanceof UpdateAbortError) return true;
  if (error.name === 'AbortError' || error.code === 'ABORT_ERR') {
    return true;
  }
  return false;
}

function isNetworkFailureError(error) {
  if (!error) return false;
  if (error.name === 'TimeoutError') return true;
  const code = error.code || error.cause?.code || '';
  if (RETRYABLE_NETWORK_CODES.has(code)) return true;
  if (error instanceof TypeError && /fetch failed|network|socket|connect|timed?\s*out/i.test(error.message || '')) {
    return true;
  }
  return false;
}

function createAttemptSignal(externalSignal, timeoutMs) {
  const controller = new AbortController();
  let timedOut = false;
  const onExternalAbort = () => controller.abort(externalSignal.reason || new UpdateAbortError());
  if (externalSignal) {
    if (externalSignal.aborted) {
      controller.abort(externalSignal.reason || new UpdateAbortError());
    } else {
      externalSignal.addEventListener('abort', onExternalAbort, { once: true });
    }
  }
  const timer = setTimeout(() => {
    timedOut = true;
    controller.abort(new Error('REQUEST_TIMEOUT'));
  }, timeoutMs);
  return {
    signal: controller.signal,
    didTimeout: () => timedOut,
    cleanup: () => {
      clearTimeout(timer);
      if (externalSignal) {
        externalSignal.removeEventListener('abort', onExternalAbort);
      }
    },
  };
}

async function cancelBodySafely(response) {
  try {
    if (response && response.body && typeof response.body.cancel === 'function') {
      await response.body.cancel();
    }
  } catch {
    // Best-effort drain/cancel.
  }
}

async function fetchWithValidatedRedirects(
  initialUrl,
  source,
  {
    fetchImpl = globalThis.fetch,
    signal,
    timeoutMs = 20_000,
    maxRedirects = 8,
    accept = 'application/octet-stream, text/plain, */*',
    expectBinary = false,
    expectJson = false,
    requirePinnedInitial = false,
  } = {},
) {
  const normalizedSource = normalizeUpdateSource(source);
  let currentUrl = validateUpdateUrl(initialUrl, normalizedSource, {
    isRedirect: false,
    requirePinnedAsset: requirePinnedInitial,
  });

  for (let hop = 0; hop <= maxRedirects; hop += 1) {
    if (signal && signal.aborted) {
      throw new UpdateAbortError();
    }
    const attempt = createAttemptSignal(signal, timeoutMs);
    let response;
    try {
      response = await fetchImpl(currentUrl, {
        method: 'GET',
        redirect: 'manual',
        headers: {
          Accept: accept,
          'Cache-Control': 'no-cache',
          'User-Agent': 'langbai-manga-caption-studio',
        },
        signal: attempt.signal,
      });
    } catch (error) {
      const wasTimeout = attempt.didTimeout();
      attempt.cleanup();
      if (wasTimeout) {
        throw new UpdateSourceFailureError(
          'TIMEOUT',
          `${sourceDisplayName(normalizedSource)} 请求超时`,
          { source: normalizedSource },
        );
      }
      if (isAbortLikeError(error, signal)) {
        throw new UpdateAbortError();
      }
      if (
        error instanceof UpdateSecurityError ||
        error instanceof UpdateIntegrityError
      ) {
        throw error;
      }
      if (isNetworkFailureError(error) || error instanceof Error) {
        throw new UpdateSourceFailureError(
          'NETWORK_ERROR',
          `${sourceDisplayName(normalizedSource)} 网络连接失败：${error.message || error}`,
          { source: normalizedSource },
        );
      }
      throw new UpdateSourceFailureError(
        'NETWORK_ERROR',
        `${sourceDisplayName(normalizedSource)} 网络请求失败`,
        { source: normalizedSource },
      );
    }

    if (REDIRECT_STATUSES.has(response.status)) {
      const location = response.headers?.get?.('location') || '';
      await cancelBodySafely(response);
      attempt.cleanup();
      if (!location) {
        throw new UpdateSourceFailureError(
          'INVALID_REDIRECT',
          `${sourceDisplayName(normalizedSource)} 返回空重定向头`,
          { status: response.status, source: normalizedSource },
        );
      }
      if (hop >= maxRedirects) {
        throw new UpdateSourceFailureError(
          'TOO_MANY_REDIRECTS',
          `${sourceDisplayName(normalizedSource)} 重定向次数过多`,
          { status: response.status, source: normalizedSource },
        );
      }
      let nextUrl;
      try {
        nextUrl = new URL(location, currentUrl).href;
      } catch {
        throw new UpdateSecurityError(
          'UNTRUSTED_REDIRECT',
          `拒绝无效重定向目标：${location}`,
        );
      }
      // Strict per-hop validation: non-allowlisted domain or non-HTTPS/port/creds
      // throws UpdateSecurityError and immediately aborts without failover!
      currentUrl = validateUpdateUrl(nextUrl, normalizedSource, {
        isRedirect: true,
        requirePinnedAsset: false,
      });
      continue;
    }

    if (response.status !== 200) {
      await cancelBodySafely(response);
      attempt.cleanup();
      if (FAILOVER_HTTP_STATUSES.has(response.status) || response.status >= 500) {
        throw new UpdateSourceFailureError(
          'HTTP_STATUS',
          `${sourceDisplayName(normalizedSource)} 返回 HTTP ${response.status}`,
          { status: response.status, source: normalizedSource },
        );
      }
      throw new UpdateSourceFailureError(
        'HTTP_STATUS',
        `${sourceDisplayName(normalizedSource)} 返回异常状态 HTTP ${response.status}`,
        { status: response.status, source: normalizedSource },
      );
    }

    const contentType = String(response.headers?.get?.('content-type') || '').toLowerCase();
    if (/text\/html/i.test(contentType)) {
      await cancelBodySafely(response);
      attempt.cleanup();
      throw new UpdateSourceFailureError(
        'HTML_HIJACK',
        `${sourceDisplayName(normalizedSource)} 返回了 HTML 页面而非更新资源`,
        { status: 200, source: normalizedSource },
      );
    }
    if (expectBinary && /application\/json|text\/plain/i.test(contentType)) {
      await cancelBodySafely(response);
      attempt.cleanup();
      throw new UpdateSourceFailureError(
        'UNEXPECTED_CONTENT_TYPE',
        `${sourceDisplayName(normalizedSource)} 返回了非安装包类型：${contentType}`,
        { status: 200, source: normalizedSource },
      );
    }
    if (expectJson && !contentType.includes('json') && contentType !== '') {
      await cancelBodySafely(response);
      attempt.cleanup();
      throw new UpdateSourceFailureError(
        'UNEXPECTED_CONTENT_TYPE',
        `${sourceDisplayName(normalizedSource)} 返回了非 JSON 元数据：${contentType}`,
        { status: 200, source: normalizedSource },
      );
    }

    return {
      response,
      finalUrl: currentUrl,
      cleanup: attempt.cleanup,
      didTimeout: attempt.didTimeout,
    };
  }

  throw new UpdateSourceFailureError(
    'TOO_MANY_REDIRECTS',
    `${sourceDisplayName(normalizedSource)} 重定向次数过多`,
    { source: normalizedSource },
  );
}

async function readBoundedText(response, maxBytes, source) {
  const contentLength = Number(response.headers?.get?.('content-length') || 0);
  if (Number.isFinite(contentLength) && contentLength > maxBytes) {
    await cancelBodySafely(response);
    throw new UpdateSourceFailureError(
      'MANIFEST_TOO_LARGE',
      `${sourceDisplayName(source)} 更新清单体积超出安全上限`,
      { source },
    );
  }
  const arrayBuffer = await response.arrayBuffer();
  if (arrayBuffer.byteLength > maxBytes) {
    throw new UpdateSourceFailureError(
      'MANIFEST_TOO_LARGE',
      `${sourceDisplayName(source)} 更新清单体积超出安全上限`,
      { source },
    );
  }
  return new TextDecoder('utf-8').decode(arrayBuffer);
}

function timingSafeStringEqual(actual, expected) {
  const a = Buffer.from(String(actual || ''), 'utf8');
  const b = Buffer.from(String(expected || ''), 'utf8');
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

async function verifyFileIntegrity(
  filePath,
  { expectedSize, expectedSha512, expectedSha256 = '' },
) {
  const stat = await fsp.lstat(filePath);
  if (!stat.isFile() || stat.isSymbolicLink()) {
    throw new UpdateSecurityError('UNSAFE_PATH', '待校验安装包不是安全的常规文件');
  }
  if (!Number.isSafeInteger(expectedSize) || expectedSize <= 0 || stat.size !== expectedSize) {
    throw new UpdateIntegrityError(
      'SIZE_MISMATCH',
      `安装包字节大小校验失败：期望 ${expectedSize}，实际 ${stat.size}`,
    );
  }
  const sha512 = crypto.createHash('sha512');
  const sha256 = expectedSha256 ? crypto.createHash('sha256') : null;
  for await (const chunk of fs.createReadStream(filePath)) {
    sha512.update(chunk);
    if (sha256) sha256.update(chunk);
  }
  const actualSha512 = sha512.digest('base64');
  if (!timingSafeStringEqual(actualSha512, expectedSha512)) {
    throw new UpdateIntegrityError(
      'HASH_MISMATCH',
      '安装包 SHA-512 完整性校验失败，文件可能已被篡改或损坏',
    );
  }
  if (sha256) {
    const actualSha256 = sha256.digest('hex').toLowerCase();
    if (!timingSafeStringEqual(actualSha256, expectedSha256.toLowerCase())) {
      throw new UpdateIntegrityError(
        'HASH_MISMATCH',
        '安装包 SHA-256 完整性校验失败，文件可能已被篡改或损坏',
      );
    }
  }
  return { size: stat.size, sha512: actualSha512 };
}

async function fetchManifestFromSource(source, { fetchImpl, signal, timeoutMs = 15_000 }) {
  const normalizedSource = normalizeUpdateSource(source);
  const url = latestYamlUrlForSource(normalizedSource);
  const { response, cleanup } = await fetchWithValidatedRedirects(url, normalizedSource, {
    fetchImpl,
    signal,
    timeoutMs,
    accept: 'text/yaml, text/plain, application/octet-stream, */*',
    expectBinary: false,
  });
  let text;
  try {
    text = await readBoundedText(response, MAX_MANIFEST_BYTES, normalizedSource);
  } finally {
    cleanup();
  }
  return parseLatestYaml(text, { source: normalizedSource });
}

async function fetchExternalGitHubApiFallback({ fetchImpl, signal, timeoutMs = 15_000 }) {
  const { response, cleanup } = await fetchWithValidatedRedirects(
    GITHUB_RELEASE_API_URL,
    UPDATE_SOURCE_GITHUB,
    {
      fetchImpl,
      signal,
      timeoutMs,
      accept: 'application/vnd.github+json',
      expectJson: true,
    },
  );
  let body;
  try {
    body = await readBoundedText(response, MAX_MANIFEST_BYTES, UPDATE_SOURCE_GITHUB);
  } finally {
    cleanup();
  }
  let parsed;
  try {
    parsed = JSON.parse(body);
  } catch {
    throw new UpdateSourceFailureError(
      'INVALID_MANIFEST',
      'GitHub API 返回了无法解析的 JSON',
      { source: UPDATE_SOURCE_GITHUB },
    );
  }
  const latestVersion = String(parsed?.tag_name || '').trim().replace(/^v/i, '');
  if (!SEMVER_RE.test(latestVersion)) {
    throw new UpdateSourceFailureError(
      'INVALID_MANIFEST',
      'GitHub API 返回的版本号格式无效',
      { source: UPDATE_SOURCE_GITHUB },
    );
  }
  return Object.freeze({
    source: UPDATE_SOURCE_GITHUB,
    version: latestVersion,
    fileName: expectedInstallerName(latestVersion),
    size: 0,
    sha512: '',
    sha256: '',
    pinnedUrl: '',
    releaseUrl: GITHUB_RELEASE_PAGE_URL,
    metadataOnly: true,
  });
}

async function streamDownloadAndVerify({
  plan,
  source,
  updatesDir,
  fetchImpl,
  signal,
  timeoutMs = 120_000,
  onProgress,
}) {
  const normalizedSource = normalizeUpdateSource(source);
  const pinnedUrl = pinnedAssetUrl(normalizedSource, plan.version, plan.fileName);
  const { versionDir, targetPath } = await assertSafeDownloadPath(
    updatesDir,
    plan.version,
    plan.fileName,
  );
  await fsp.mkdir(versionDir, { recursive: true });
  const partPath = `${targetPath}.part`;
  await fsp.rm(partPath, { force: true }).catch(() => {});

  const { response, cleanup, didTimeout } = await fetchWithValidatedRedirects(
    pinnedUrl,
    normalizedSource,
    {
      fetchImpl,
      signal,
      timeoutMs,
      accept: 'application/octet-stream',
      expectBinary: true,
      requirePinnedInitial: true,
    },
  );

  let received = 0;
  const expectedSize = plan.size;
  const writeStream = fs.createWriteStream(partPath, { flags: 'w' });
  try {
    if (!response.body) {
      throw new UpdateSourceFailureError(
        'EMPTY_BODY',
        `${sourceDisplayName(normalizedSource)} 返回空安装包响应`,
        { source: normalizedSource },
      );
    }
    const sourceStream = typeof response.body.getReader === 'function'
      ? Readable.fromWeb(response.body)
      : response.body;

    await new Promise((resolve, reject) => {
      let settled = false;
      const fail = (err) => {
        if (settled) return;
        settled = true;
        sourceStream.destroy();
        writeStream.destroy();
        reject(err);
      };
      const onAbort = () => fail(new UpdateAbortError());
      if (signal) {
        if (signal.aborted) {
          fail(new UpdateAbortError());
          return;
        }
        signal.addEventListener('abort', onAbort, { once: true });
      }
      sourceStream.on('data', (chunk) => {
        const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
        received += buf.length;
        if (expectedSize > 0 && received > expectedSize) {
          fail(
            new UpdateIntegrityError(
              'SIZE_MISMATCH',
              `安装包体积超出清单声明（>${expectedSize} 字节），已中止`,
            ),
          );
          return;
        }
        if (expectedSize > 0 && typeof onProgress === 'function') {
          const percent = Math.min(99, Math.round((received / expectedSize) * 100));
          onProgress(percent);
        }
        if (!writeStream.write(buf)) {
          sourceStream.pause();
          writeStream.once('drain', () => sourceStream.resume());
        }
      });
      sourceStream.once('error', (err) => {
        if (didTimeout()) {
          fail(
            new UpdateSourceFailureError(
              'TIMEOUT',
              `${sourceDisplayName(normalizedSource)} 下载超时`,
              { source: normalizedSource },
            ),
          );
        } else if (isAbortLikeError(err, signal)) {
          fail(new UpdateAbortError());
        } else {
          fail(
            new UpdateSourceFailureError(
              'NETWORK_ERROR',
              `${sourceDisplayName(normalizedSource)} 下载中断：${err.message || err}`,
              { source: normalizedSource },
            ),
          );
        }
      });
      writeStream.once('error', (err) => {
        fail(
          new UpdateSecurityError(
            'UNSAFE_PATH',
            `写入本地更新安装包失败：${err.message || err}`,
          ),
        );
      });
      sourceStream.once('end', () => {
        writeStream.end();
      });
      writeStream.once('finish', () => {
        if (signal) signal.removeEventListener('abort', onAbort);
        if (!settled) {
          settled = true;
          resolve();
        }
      });
    });

    if (signal && signal.aborted) {
      throw new UpdateAbortError();
    }
    if (expectedSize > 0 && received !== expectedSize) {
      throw new UpdateIntegrityError(
        'SIZE_MISMATCH',
        `安装包大小校验失败：期望 ${expectedSize}，实际 ${received}`,
      );
    }

    await verifyFileIntegrity(partPath, {
      expectedSize,
      expectedSha512: plan.sha512,
      expectedSha256: plan.sha256,
    });

    await fsp.rm(targetPath, { force: true }).catch(() => {});
    await fsp.rename(partPath, targetPath);
    return { path: targetPath, version: plan.version, source: normalizedSource };
  } catch (error) {
    await fsp.rm(partPath, { force: true }).catch(() => {});
    throw error;
  } finally {
    cleanup();
  }
}

function createDesktopUpdater({
  currentVersion,
  installSupported = false,
  updatesDir,
  readSettings = async () => ({}),
  saveSettings = async () => {},
  fetchImpl = globalThis.fetch,
  spawnImpl = spawn,
  openExternal = () => {},
  quitApp = () => {},
  checkTimeoutMs = 15_000,
  downloadTimeoutMs = 120_000,
  onStateChange = () => {},
}) {
  let pendingPlan = null;
  let downloadedArtifact = null;
  let downloadInFlight = null;
  let downloadAbortController = null;
  let installInFlight = false;

  let state = {
    state: 'idle',
    currentVersion: String(currentVersion || '0.0.0'),
    latestVersion: null,
    progress: 0,
    releaseUrl: GITHUB_RELEASE_PAGE_URL,
    installSupported: Boolean(installSupported),
    message: '',
    updateSource: UPDATE_SOURCE_GITHUB,
    activeSource: UPDATE_SOURCE_GITHUB,
    switchedFrom: null,
    githubReleaseUrl: GITHUB_RELEASE_PAGE_URL,
    cnbReleaseUrl: CNB_RELEASE_PAGE_URL,
  };

  function emitState(patch) {
    state = { ...state, ...patch };
    try {
      onStateChange({ ...state });
    } catch {
      // Ignore UI observer errors.
    }
    return { ...state };
  }

  async function resolvePreferredSource(overrideSource) {
    if (overrideSource) {
      return normalizeUpdateSource(overrideSource);
    }
    try {
      const settings = await readSettings();
      const source = normalizeUpdateSource(settings?.updateSource);
      state = {
        ...state,
        updateSource: source,
        releaseUrl: state.latestVersion
          ? releasePageUrlForSource(state.activeSource || source)
          : releasePageUrlForSource(source),
      };
      return source;
    } catch {
      return normalizeUpdateSource(state.updateSource);
    }
  }

  async function persistWorkingSource(workingSource, previousPreferred) {
    const normalized = normalizeUpdateSource(workingSource);
    const prev = normalizeUpdateSource(previousPreferred);
    if (normalized === prev) return false;
    try {
      await saveSettings({ updateSource: normalized });
    } catch {
      // Keep working source in memory even if disk write fails transiently.
    }
    return true;
  }

  async function syncSourceFromSettings() {
    if (
      downloadInFlight ||
      state.state === 'checking' ||
      state.state === 'downloading'
    ) {
      return { ...state };
    }
    const source = await resolvePreferredSource();
    return emitState({
      updateSource: source,
      activeSource: state.latestVersion ? state.activeSource : source,
      releaseUrl: releasePageUrlForSource(
        state.latestVersion ? state.activeSource : source,
      ),
    });
  }

  async function setUpdateSource(rawSource) {
    const source = normalizeUpdateSource(rawSource);
    await saveSettings({ updateSource: source });
    return emitState({
      updateSource: source,
      activeSource: source,
      switchedFrom: null,
      releaseUrl: releasePageUrlForSource(source),
    });
  }

  async function checkForUpdates({ preferredSource, signal } = {}) {
    const preferred = await resolvePreferredSource(preferredSource);
    const order = updateSourceOrder(preferred);
    emitState({
      state: 'checking',
      progress: 0,
      message: '',
      updateSource: preferred,
      activeSource: preferred,
      switchedFrom: null,
      releaseUrl: releasePageUrlForSource(preferred),
    });

    const sourceErrors = [];
    for (const source of order) {
      try {
        let plan;
        try {
          plan = await fetchManifestFromSource(source, {
            fetchImpl,
            signal,
            timeoutMs: checkTimeoutMs,
          });
        } catch (err) {
          if (
            !installSupported &&
            source === UPDATE_SOURCE_GITHUB &&
            err instanceof UpdateSourceFailureError &&
            err.status === 404
          ) {
            plan = await fetchExternalGitHubApiFallback({
              fetchImpl,
              signal,
              timeoutMs: checkTimeoutMs,
            });
          } else {
            throw err;
          }
        }

        const switched = await persistWorkingSource(source, preferred);
        const newer = compareVersions(plan.version, state.currentVersion) > 0;
        pendingPlan = newer && !plan.metadataOnly ? plan : null;
        if (!newer) {
          downloadedArtifact = null;
        }
        const canInstallNow = Boolean(installSupported && pendingPlan);
        return emitState({
          state: newer ? (canInstallNow ? 'available' : 'external') : 'upToDate',
          latestVersion: plan.version,
          progress: 0,
          installSupported: Boolean(installSupported),
          releaseUrl: releasePageUrlForSource(source),
          updateSource: source,
          activeSource: source,
          switchedFrom: switched ? preferred : null,
          message: switched
            ? `原更新源不可用，已自动切换并记住 ${sourceDisplayName(source)}`
            : '',
        });
      } catch (error) {
        if (error && error.failoverAllowed === false) {
          return emitState({
            state: 'error',
            progress: 0,
            updateSource: preferred,
            activeSource: source,
            switchedFrom: null,
            message: String(error.message || error),
          });
        }
        sourceErrors.push(`${sourceDisplayName(source)}：${error?.message || error}`);
      }
    }

    return emitState({
      state: 'error',
      progress: 0,
      updateSource: preferred,
      activeSource: preferred,
      switchedFrom: null,
      message: `检查更新失败（${sourceErrors.join('；')}）`,
    });
  }

  async function runDownload({ preferredSource, signal } = {}) {
    if (!installSupported) {
      return emitState({
        state: state.latestVersion ? 'external' : state.state,
        message: '当前运行模式请前往发行页手动下载安装包',
      });
    }

    // Emit 'downloading' synchronously before any await so IPC callers
    // immediately observe downloading state and start progress polling.
    const initialSource = preferredSource
      ? normalizeUpdateSource(preferredSource)
      : normalizeUpdateSource(pendingPlan?.source || state.updateSource);
    emitState({
      state: 'downloading',
      latestVersion: pendingPlan?.version || state.latestVersion,
      progress: 0,
      updateSource: initialSource,
      activeSource: initialSource,
      switchedFrom: null,
      message: '',
    });

    let plan = pendingPlan;
    if (!plan) {
      const checked = await checkForUpdates({ preferredSource, signal });
      if (checked.state !== 'available' || !pendingPlan) {
        return checked;
      }
      plan = pendingPlan;
    }

    const preferred = await resolvePreferredSource(preferredSource || plan.source);
    const order = updateSourceOrder(preferred);
    const abortController = new AbortController();
    downloadAbortController = abortController;
    const onExternalAbort = () => abortController.abort(new UpdateAbortError());
    if (signal) {
      if (signal.aborted) {
        abortController.abort(new UpdateAbortError());
      } else {
        signal.addEventListener('abort', onExternalAbort, { once: true });
      }
    }

    emitState({
      state: 'downloading',
      latestVersion: plan.version,
      progress: 0,
      updateSource: preferred,
      activeSource: preferred,
      switchedFrom: null,
      message: '',
    });

    const errors = [];
    try {
      for (const source of order) {
        try {
          emitState({
            state: 'downloading',
            activeSource: source,
            progress: 0,
          });
          const downloaded = await streamDownloadAndVerify({
            plan,
            source,
            updatesDir,
            fetchImpl,
            signal: abortController.signal,
            timeoutMs: downloadTimeoutMs,
            onProgress: (percent) => {
              emitState({
                state: 'downloading',
                activeSource: source,
                progress: percent,
              });
            },
          });

          const switched = await persistWorkingSource(source, preferred);
          downloadedArtifact = {
            path: downloaded.path,
            version: plan.version,
            fileName: plan.fileName,
            size: plan.size,
            sha512: plan.sha512,
            sha256: plan.sha256,
            source,
          };
          return emitState({
            state: 'downloaded',
            latestVersion: plan.version,
            progress: 100,
            updateSource: source,
            activeSource: source,
            switchedFrom: switched ? preferred : null,
            releaseUrl: releasePageUrlForSource(source),
            message: switched
              ? `下载源已自动切换并记住 ${sourceDisplayName(source)}`
              : '',
          });
        } catch (error) {
          if (error instanceof UpdateAbortError) {
            return emitState({
              state: pendingPlan ? 'available' : 'idle',
              progress: 0,
              message: error.message,
            });
          }
          if (error && error.failoverAllowed === false) {
            return emitState({
              state: 'error',
              progress: 0,
              activeSource: source,
              message: String(error.message || error),
            });
          }
          errors.push(`${sourceDisplayName(source)}：${error?.message || error}`);
        }
      }

      return emitState({
        state: 'error',
        progress: 0,
        message: `下载更新失败（${errors.join('；')}）`,
      });
    } finally {
      if (signal) signal.removeEventListener('abort', onExternalAbort);
      if (downloadAbortController === abortController) {
        downloadAbortController = null;
      }
    }
  }

  function downloadUpdate(options = {}) {
    if (!installSupported) {
      return Promise.resolve({ ...state });
    }
    if (downloadInFlight) {
      return downloadInFlight;
    }
    downloadInFlight = runDownload(options).finally(() => {
      downloadInFlight = null;
    });
    return downloadInFlight;
  }

  function cancelDownload() {
    if (downloadAbortController) {
      downloadAbortController.abort(new UpdateAbortError());
    }
    return { ...state };
  }

  async function installUpdate() {
    if (!installSupported || !downloadedArtifact || state.state !== 'downloaded') {
      openUpdatePage();
      return 'external';
    }
    if (installInFlight) return 'ok';
    installInFlight = true;
    try {
      const { targetPath } = await assertSafeDownloadPath(
        updatesDir,
        downloadedArtifact.version,
        downloadedArtifact.fileName,
      );
      if (path.resolve(targetPath) !== path.resolve(downloadedArtifact.path)) {
        throw new UpdateSecurityError('UNSAFE_PATH', '待安装路径校验不一致，已拦截');
      }
      await verifyFileIntegrity(downloadedArtifact.path, {
        expectedSize: downloadedArtifact.size,
        expectedSha512: downloadedArtifact.sha512,
        expectedSha256: downloadedArtifact.sha256,
      });

      const child = spawnImpl(
        downloadedArtifact.path,
        ['--updated', '--force-run'],
        {
          detached: true,
          stdio: 'ignore',
        },
      );
      child.once('error', (err) => {
        installInFlight = false;
        emitState({
          state: 'error',
          message: `启动安装程序失败：${err?.message || err}`,
        });
      });
      child.unref();
      setImmediate(() => quitApp());
      return 'ok';
    } catch (error) {
      installInFlight = false;
      emitState({
        state: 'error',
        message: String(error?.message || error),
      });
      throw error;
    }
  }

  function openUpdatePage(sourceOverride) {
    const target = releasePageUrlForSource(
      sourceOverride || state.activeSource || state.updateSource,
    );
    validateUpdateUrl(target, sourceOverride || state.activeSource || state.updateSource);
    openExternal(target);
    return target;
  }

  return {
    getState: () => ({ ...state }),
    syncSourceFromSettings,
    setUpdateSource,
    checkForUpdates,
    downloadUpdate,
    cancelDownload,
    installUpdate,
    openUpdatePage,
  };
}

module.exports = {
  UPDATE_SOURCE_GITHUB,
  UPDATE_SOURCE_CNB,
  GITHUB_RELEASE_PAGE_URL,
  CNB_RELEASE_PAGE_URL,
  GITHUB_LATEST_YAML_URL,
  CNB_LATEST_YAML_URL,
  GITHUB_RELEASE_API_URL,
  ALLOWED_HOSTS,
  UpdateSecurityError,
  UpdateIntegrityError,
  UpdateAbortError,
  UpdateSourceFailureError,
  normalizeUpdateSource,
  updateSourceOrder,
  sourceDisplayName,
  releasePageUrlForSource,
  latestYamlUrlForSource,
  expectedInstallerName,
  assertSafeAssetName,
  assertSafeDownloadPath,
  pinnedAssetUrl,
  validateUpdateUrl,
  parseSemverParts,
  compareVersions,
  parseLatestYaml,
  fetchWithValidatedRedirects,
  verifyFileIntegrity,
  createDesktopUpdater,
};
