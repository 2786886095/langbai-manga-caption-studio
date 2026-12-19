const { app, BrowserWindow, dialog, ipcMain, shell } = require('electron');
const crypto = require('crypto');
const fs = require('fs/promises');
const path = require('path');
const { fileURLToPath } = require('node:url');
const { createMcpBridge } = require('./mcp-bridge');

const releasePageUrl = 'https://github.com/2786886095/langbai-manga-caption-studio/releases/latest';
const installUpdateSupported = process.platform === 'win32' && !process.env.PORTABLE_EXECUTABLE_FILE;
let autoUpdater = null;
let mainWindow = null;
let mcpBridge = null;
let rendererMcpReady = false;
let rendererReadyWaiters = [];
let isQuitting = false;
let quitAfterWindowClose = false;
const approvedImagePaths = new Set();
const approvedExportDirs = new Set();
const deletedProjectIds = new Set();
const inFlightDeleteIds = new Set();
const processStartedAtMs = Date.now();
const projectHistoryQueues = new Map();
const immutableAssetQueues = new Map();
let settingsWriteQueue = Promise.resolve();
let activeSaveIpcCount = 0;
let activeCatalogOpCount = 0;
let activeSettingsOpCount = 0;
const activeDiskWriteJobs = new Set();
const unresolvedDiskWriteErrors = new Map();
// R17-B1: Per-project pre-commit read snapshots so concurrent IPC reads
// (`load-project-*`, `inspect-project-max-revision`, `load-project-thumbnail`,
// `list-projects`) never observe an uncommitted generation during in-flight
// commits, retries, or rollbacks (including late-arriving backup locks).
const activeProjectReadSnapshots = new Map();
const projectReadSeq = new Map();
let catalogReadSeq = 0;

async function readWithProjectSeqLock(safeId, fromSnapshot, fromDisk) {
  for (let attempt = 0; attempt < 16; attempt++) {
    const snapBefore = activeProjectReadSnapshots.get(safeId);
    if (snapBefore) {
      const res = fromSnapshot(snapBefore);
      if (res.handled) return res.value;
    }
    const seqBefore = projectReadSeq.get(safeId) || 0;
    const diskValue = await fromDisk();
    const snapAfter = activeProjectReadSnapshots.get(safeId);
    if (snapAfter) {
      const res = fromSnapshot(snapAfter);
      if (res.handled) return res.value;
    }
    const seqAfter = projectReadSeq.get(safeId) || 0;
    if (seqBefore === seqAfter) {
      return diskValue;
    }
  }
  return fromDisk();
}
let closeWriteFailureReason = '';
let pendingDeletesLoaded = false;
let pendingDeleteQueue = Promise.resolve();
let closeAckWaiters = new Map();
let closeHandshakeSeq = 0;

function isProjectBlockedForWrite(projectId) {
  const key = String(projectId || '');
  return deletedProjectIds.has(key) || inFlightDeleteIds.has(key);
}

function deletedProjectWriteError(message) {
  const err = new Error(message);
  err.isDeletedProject = true;
  return err;
}

// R4-M09A, M-12 & M9-04: Track real disk-write outcomes AND sticky per-key
// unresolved failures (cleared only when a later write for the same key
// succeeds), while NEVER recording post-delete write rejections for an
// already-deleted project into sticky close errors.
function trackDiskWriteJob(promise, stickyKey = null) {
  let caughtError = null;
  const done = Promise.resolve(promise).then(
    () => {
      if (stickyKey) {
        unresolvedDiskWriteErrors.delete(stickyKey);
      }
    },
    (err) => {
      if (err && err.isDeletedProject === true) {
        return;
      }
      caughtError = err;
      const msg = String(err?.message || err || '磁盘写入失败');
      if (stickyKey) {
        unresolvedDiskWriteErrors.set(stickyKey, msg);
      }
      if (!closeWriteFailureReason) {
        closeWriteFailureReason = msg;
      }
    },
  );
  const job = { done, getError: () => caughtError };
  activeDiskWriteJobs.add(job);
  done.finally(() => {
    activeDiskWriteJobs.delete(job);
  });
  return promise;
}

function queueProjectHistoryOp(safeProjectId, task) {
  const previous = projectHistoryQueues.get(safeProjectId) || Promise.resolve();
  const run = previous.then(task, task);
  trackDiskWriteJob(run);
  const cleanup = run.then(() => {
    if (projectHistoryQueues.get(safeProjectId) === cleanup) {
      projectHistoryQueues.delete(safeProjectId);
    }
  }, () => {
    if (projectHistoryQueues.get(safeProjectId) === cleanup) {
      projectHistoryQueues.delete(safeProjectId);
    }
  });
  projectHistoryQueues.set(safeProjectId, cleanup);
  return run;
}

// Round 11 Storage Obs 2: Serialize concurrent check-then-write operations on
// the same immutable image/asset file path so two distinct payloads racing for
// the same new key can never both succeed.
function queueImmutableFileOp(targetPath, task) {
  const key = process.platform === 'win32'
    ? path.resolve(targetPath).toLowerCase()
    : path.resolve(targetPath);
  const previous = immutableAssetQueues.get(key) || Promise.resolve();
  const run = previous.then(task, task);
  const cleanup = run.then(() => {
    if (immutableAssetQueues.get(key) === cleanup) {
      immutableAssetQueues.delete(key);
    }
  }, () => {
    if (immutableAssetQueues.get(key) === cleanup) {
      immutableAssetQueues.delete(key);
    }
  });
  immutableAssetQueues.set(key, cleanup);
  return run;
}

async function trackSaveTransaction(task, stickyKey = null) {
  activeSaveIpcCount += 1;
  const run = (async () => task())();
  trackDiskWriteJob(run, stickyKey);
  try {
    return await run;
  } finally {
    activeSaveIpcCount = Math.max(0, activeSaveIpcCount - 1);
  }
}

function queueSettingsOp(task) {
  activeSettingsOpCount += 1;
  const run = settingsWriteQueue.then(task, task);
  trackDiskWriteJob(run, 'settings');
  const settled = run.finally(() => {
    activeSettingsOpCount = Math.max(0, activeSettingsOpCount - 1);
  });
  settingsWriteQueue = settled.then(() => {}, () => {});
  return settled;
}

function authorizeExportDirectory(dirPath) {
  if (!dirPath || !path.isAbsolute(dirPath)) return;
  approvedExportDirs.add(path.resolve(dirPath).toLowerCase());
}

async function isApprovedExportDirectory(dirPath) {
  const resolved = path.resolve(dirPath).toLowerCase();
  if (approvedExportDirs.has(resolved)) return true;
  const settings = await readSettings();
  if (settings.exportDirectory && path.isAbsolute(settings.exportDirectory)) {
    const configured = path.resolve(settings.exportDirectory).toLowerCase();
    if (resolved === configured) {
      approvedExportDirs.add(configured);
      return true;
    }
  }
  return false;
}

function markRendererMcpReady(ready) {
  rendererMcpReady = Boolean(ready);
  if (rendererMcpReady && rendererReadyWaiters.length > 0) {
    const waiters = rendererReadyWaiters;
    rendererReadyWaiters = [];
    for (const resolve of waiters) resolve(true);
  }
}

function waitForRendererMcpReady(timeoutMs = 15000) {
  if (rendererMcpReady && mainWindow && !mainWindow.isDestroyed()) {
    return Promise.resolve(true);
  }
  return new Promise((resolve) => {
    let settled = false;
    const done = (val) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      rendererReadyWaiters = rendererReadyWaiters.filter((fn) => fn !== done);
      resolve(val);
    };
    const timer = setTimeout(() => done(rendererMcpReady), timeoutMs);
    rendererReadyWaiters.push(done);
  });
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
let updateState = {
  state: 'idle',
  currentVersion: app.getVersion(),
  latestVersion: null,
  progress: 0,
  releaseUrl: releasePageUrl,
  installSupported: installUpdateSupported,
  message: '',
};

function setUpdateState(changes) {
  updateState = { ...updateState, ...changes };
}

async function checkExternalRelease() {
  try {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 10000);
    let response;
    try {
      response = await fetch(
        'https://api.github.com/repos/2786886095/langbai-manga-caption-studio/releases/latest',
        {
          headers: { Accept: 'application/vnd.github+json', 'User-Agent': 'langbai-manga-caption-studio' },
          signal: controller.signal,
        },
      );
    } finally {
      clearTimeout(timer);
    }
    if (!response.ok) return updateState;
    const release = await response.json();
    const latestVersion = String(release.tag_name || '').replace(/^v/i, '');
    const current = parseSemverParts(app.getVersion());
    const latest = parseSemverParts(latestVersion);
    let newer = false;
    for (let index = 0; index < Math.max(current.length, latest.length); index++) {
      const currentPart = current[index] || 0;
      const latestPart = latest[index] || 0;
      if (latestPart === currentPart) continue;
      newer = latestPart > currentPart;
      break;
    }
    setUpdateState({
      state: newer ? 'external' : 'upToDate',
      latestVersion,
      releaseUrl: release.html_url || releasePageUrl,
      installSupported: false,
    });
  } catch (error) {
    setUpdateState({ state: 'idle', message: String(error.message || error) });
  }
  return updateState;
}

function configureAutoUpdater() {
  if (!installUpdateSupported) return;
  try {
    ({ autoUpdater } = require('electron-updater'));
    // Checking stays cheap; the installer downloads only after user consent.
    autoUpdater.autoDownload = false;
    autoUpdater.autoInstallOnAppQuit = true;
    autoUpdater.on('checking-for-update', () => setUpdateState({ state: 'checking', progress: 0 }));
    autoUpdater.on('update-available', (info) => setUpdateState({
      state: 'available',
      latestVersion: info.version,
      progress: 0,
    }));
    autoUpdater.on('update-not-available', (info) => setUpdateState({
      state: 'upToDate',
      latestVersion: info.version || app.getVersion(),
      progress: 0,
    }));
    autoUpdater.on('download-progress', (progress) => setUpdateState({
      state: 'downloading',
      progress: Number(progress.percent || 0),
    }));
    autoUpdater.on('update-downloaded', (info) => setUpdateState({
      state: 'downloaded',
      latestVersion: info.version,
      progress: 100,
    }));
    autoUpdater.on('error', (error) => setUpdateState({
      state: 'error',
      message: String(error.message || error),
    }));
  } catch (error) {
    setUpdateState({ state: 'error', message: String(error.message || error) });
  }
}

async function projectDirectory() {
  const directory = path.join(app.getPath('userData'), 'projects');
  await fs.mkdir(directory, { recursive: true });
  return directory;
}

let projectCatalogCache = null;
let catalogLoadPromise = null;
let catalogMutationQueue = Promise.resolve();
let lastCatalogWriteAt = 0;

function queueCatalogOp(task) {
  activeCatalogOpCount += 1;
  const run = catalogMutationQueue.then(task, task);
  trackDiskWriteJob(run);
  const settled = run.finally(() => {
    activeCatalogOpCount = Math.max(0, activeCatalogOpCount - 1);
  });
  catalogMutationQueue = settled.then(() => {}, () => {});
  return settled;
}

function pendingDeletesPath(directory) {
  return path.join(directory, 'pending-deletes.json');
}

function normalizePendingDeleteEntries(raw) {
  if (!Array.isArray(raw)) {
    throw new Error('pending-deletes.json 格式无效');
  }
  const byId = new Map();
  for (const item of raw) {
    let id = '';
    let state = 'committed';
    let needsBackupSync = false;
    if (typeof item === 'string') {
      id = item.trim();
      state = 'committed';
    } else if (isPlainObject(item) && typeof item.id === 'string') {
      id = item.id.trim();
      if (item.state !== 'prepared' && item.state !== 'committed') continue;
      state = item.state;
      needsBackupSync = Boolean(item.needsBackupSync);
    } else {
      continue;
    }
    if (!id) continue;
    const prev = byId.get(id);
    if (!prev || (prev.state === 'prepared' && state === 'committed')) {
      byId.set(id, { id, state, ...(needsBackupSync ? { needsBackupSync: true } : {}) });
    } else if (needsBackupSync) {
      byId.set(id, { ...prev, needsBackupSync: true });
    }
  }
  return Array.from(byId.values());
}

function upsertPendingDeleteEntry(existing, id, state, { needsBackupSync = false } = {}) {
  const next = existing.filter((entry) => entry.id !== id);
  next.push({ id, state, ...(needsBackupSync ? { needsBackupSync: true } : {}) });
  return next;
}

async function readPendingDeletesEntries(directory) {
  try {
    const raw = JSON.parse(await fs.readFile(pendingDeletesPath(directory), 'utf8'));
    return normalizePendingDeleteEntries(raw);
  } catch (error) {
    if (error && error.code === 'ENOENT') return [];
    throw error;
  }
}

async function ensurePendingDeletesLoaded(directory) {
  if (pendingDeletesLoaded) return;
  try {
    const entries = await readPendingDeletesEntries(directory);
    for (const entry of entries) {
      if (entry.state === 'committed') {
        deletedProjectIds.add(entry.id);
      }
    }
    pendingDeletesLoaded = true;
  } catch (error) {
    throw new Error(`无法读取待删除工程状态文件 pending-deletes.json：${error?.message || error}`);
  }
}

function updatePendingDeletes(directory, mutator) {
  const run = pendingDeleteQueue.then(async () => {
    const existing = await readPendingDeletesEntries(directory);
    const next = normalizePendingDeleteEntries(mutator(existing));
    const filePath = pendingDeletesPath(directory);
    if (next.length === 0) {
      await retryWindowsFs(() => fs.rm(filePath, { force: true }));
      return;
    }
    await atomicWriteFile(filePath, Buffer.from(JSON.stringify(next), 'utf8'));
  });
  trackDiskWriteJob(run);
  pendingDeleteQueue = run.then(() => {}, () => {});
  return run;
}

function projectDeleteTargets(directory, safeId) {
  return [
    { target: safeChildPath(directory, `${safeId}.bcs.json`), recursive: false },
    { target: safeChildPath(directory, `${safeId}.bcs.json.bak`), recursive: false },
    { target: safeChildPath(directory, `${safeId}.edits.json`), recursive: false },
    { target: safeChildPath(directory, `${safeId}.edits.json.bak`), recursive: false },
    { target: safeChildPath(directory, safeId), recursive: true },
  ];
}

async function removeProjectTargetsBestEffort(directory, projectId, { retries = 4 } = {}) {
  let safeId;
  try {
    safeId = requireValidProjectId(projectId);
  } catch {
    return [];
  }
  const deferred = [];
  for (const item of projectDeleteTargets(directory, safeId)) {
    try {
      await retryWindowsFs(
        () => fs.rm(item.target, { recursive: item.recursive, force: true }),
        retries,
      );
    } catch {
      deferred.push(item);
    }
  }
  return deferred;
}

function projectThumbnailPath(directory, projectId) {
  return safeChildPath(directory, requireValidProjectId(projectId), 'thumbnail.bin');
}

function projectThumbnailRecoveryPath(directory, projectId) {
  return safeChildPath(directory, requireValidProjectId(projectId), '.thumbnail-recovery.json');
}

function sha256Hex(buffer) {
  return crypto.createHash('sha256').update(buffer).digest('hex');
}

async function readThumbnailRecovery(directory, projectId) {
  const recPath = projectThumbnailRecoveryPath(directory, projectId);
  let raw;
  try {
    raw = await retryWindowsFs(() => fs.readFile(recPath, 'utf8'));
  } catch (error) {
    if (error && error.code === 'ENOENT') return null;
    // R18-B7: Never swallow EBUSY/EPERM/EACCES on `.thumbnail-recovery.json` as
    // absent, which would expose an unconfirmed cover or rotate it into `.bak`!
    throw new Error(`IO_ERROR: 缩略图恢复标记暂不可读取：${recPath} · ${error?.message || error}`);
  }
  try {
    const parsed = JSON.parse(raw);
    if (isPlainObject(parsed)) return parsed;
  } catch {
    // Confirmed corrupt JSON marker falls back safely.
  }
  return null;
}

async function writeThumbnailRecovery(
  directory,
  projectId,
  { unconfirmedSha256, unconfirmedCleared, confirmedPrimary, confirmedBackup },
) {
  const recPath = projectThumbnailRecoveryPath(directory, projectId);
  await fs.mkdir(path.dirname(recPath), { recursive: true });
  const payload = Buffer.from(JSON.stringify({
    unconfirmedSha256: unconfirmedSha256 || null,
    unconfirmedCleared: Boolean(unconfirmedCleared),
    confirmedBase64: confirmedPrimary ? confirmedPrimary.toString('base64') : null,
    confirmedBackupBase64: confirmedBackup ? confirmedBackup.toString('base64') : null,
  }), 'utf8');
  await atomicWriteFile(recPath, payload);
}

// R17-B7: Heal any unconfirmed cover left behind by a prior compound rollback
// failure BEFORE capturing `previousThumbBytes` or rotating `thumbnail.bin.bak`
// on the next successful save (works identically in-process and after reopen).
async function healUnconfirmedThumbnailIfNeeded(directory, projectId) {
  const rec = await readThumbnailRecovery(directory, projectId);
  if (!rec) return;
  const thumbTarget = projectThumbnailPath(directory, projectId);
  const thumbBakTarget = `${thumbTarget}.bak`;
  const recPath = projectThumbnailRecoveryPath(directory, projectId);
  const unconfirmedSha = typeof rec.unconfirmedSha256 === 'string' ? rec.unconfirmedSha256 : null;
  const unconfirmedCleared = rec.unconfirmedCleared === true;
  const confirmedB64 = typeof rec.confirmedBase64 === 'string' ? rec.confirmedBase64 : null;
  const confirmedBakB64 = typeof rec.confirmedBackupBase64 === 'string' ? rec.confirmedBackupBase64 : null;

  let current = null;
  try {
    current = await fs.readFile(thumbTarget);
  } catch (error) {
    if (!error || error.code !== 'ENOENT') throw error;
  }
  const primaryNeedsHeal = (unconfirmedSha !== null && current !== null && sha256Hex(current) === unconfirmedSha)
    || (unconfirmedCleared && current === null && confirmedB64 !== null);
  if (primaryNeedsHeal) {
    if (confirmedB64 !== null) {
      await fs.mkdir(path.dirname(thumbTarget), { recursive: true });
      await atomicWriteFile(thumbTarget, Buffer.from(confirmedB64, 'base64'));
    } else if (current !== null) {
      await retryWindowsFs(() => fs.rm(thumbTarget, { force: true }));
    }
  }

  let currentBak = null;
  try {
    currentBak = await fs.readFile(thumbBakTarget);
  } catch (error) {
    if (!error || error.code !== 'ENOENT') throw error;
  }
  const bakNeedsHeal = (unconfirmedSha !== null && currentBak !== null && sha256Hex(currentBak) === unconfirmedSha)
    || (unconfirmedCleared && currentBak === null && confirmedBakB64 !== null);
  if (bakNeedsHeal) {
    if (confirmedBakB64 !== null) {
      await fs.mkdir(path.dirname(thumbBakTarget), { recursive: true });
      await atomicWriteFile(thumbBakTarget, Buffer.from(confirmedBakB64, 'base64'));
    } else if (currentBak !== null) {
      await retryWindowsFs(() => fs.rm(thumbBakTarget, { force: true }));
    }
  }

  await retryWindowsFs(() => fs.rm(recPath, { force: true }));
}

async function readProjectThumbnailDisk(directory, safeId) {
  const thumbTarget = projectThumbnailPath(directory, safeId);
  const rec = await readThumbnailRecovery(directory, safeId);
  let bytes = null;
  try {
    bytes = await fs.readFile(thumbTarget);
  } catch (error) {
    if (!error || error.code !== 'ENOENT') throw error;
  }
  if (rec) {
    const unconfirmedSha = typeof rec.unconfirmedSha256 === 'string' ? rec.unconfirmedSha256 : null;
    const unconfirmedCleared = rec.unconfirmedCleared === true;
    const confirmedB64 = typeof rec.confirmedBase64 === 'string' ? rec.confirmedBase64 : null;
    const matchesUnconfirmed = (unconfirmedSha !== null && bytes !== null && sha256Hex(bytes) === unconfirmedSha)
      || (unconfirmedCleared && bytes === null);
    if (matchesUnconfirmed) {
      return confirmedB64 !== null ? Buffer.from(confirmedB64, 'base64') : null;
    }
  }
  return bytes;
}

async function writeProjectThumbnailFile(directory, projectId, thumbnailBase64) {
  if (typeof thumbnailBase64 !== 'string' || thumbnailBase64.length === 0) return false;
  await healUnconfirmedThumbnailIfNeeded(directory, projectId);
  const target = projectThumbnailPath(directory, projectId);
  await fs.mkdir(path.dirname(target), { recursive: true });
  await atomicWriteWithBackup(target, Buffer.from(thumbnailBase64, 'base64'));
  return true;
}

async function migrateInlineThumbnailsIfNeeded(directory, entries) {
  let migrated = false;
  const cleaned = [];
  for (const item of entries) {
    if (!item || typeof item !== 'object') continue;
    const next = {
      id: String(item.id || ''),
      name: String(item.name || ''),
      updatedAt: String(item.updatedAt || new Date().toISOString()),
      hasData: Boolean(item.hasData),
      hasThumbnail: Boolean(item.hasThumbnail || item.thumbnailBase64),
      ...(item.thumbnailVersion ? { thumbnailVersion: item.thumbnailVersion } : {}),
    };
    if (typeof item.thumbnailBase64 === 'string' && item.thumbnailBase64.length > 0 && next.id) {
      if (!isValidRawBase64(item.thumbnailBase64)) {
        // Skip corrupt non-base64 thumbnail string without failing catalog load.
        next.hasThumbnail = Boolean(item.hasThumbnail);
      } else {
        // R13-07: Never swallow real filesystem write errors (`EIO`/`EACCES`/`EBUSY`)
        // during thumbnail migration; let readProjectCatalogUnlocked throw IO_ERROR
        // and leave catalog cache unset so the inline thumbnail is never lost!
        await writeProjectThumbnailFile(directory, next.id, item.thumbnailBase64);
        next.hasThumbnail = true;
        next.thumbnailVersion = next.thumbnailVersion || String(Date.now());
        migrated = true;
      }
    }
    cleaned.push(next);
  }
  if (migrated) {
    const catalogPath = path.join(directory, 'catalog.json');
    await atomicWriteWithBackup(
      catalogPath,
      Buffer.from(JSON.stringify(cleaned), 'utf8'),
      isValidProjectCatalogJson,
    );
    lastCatalogWriteAt = Date.now();
  }
  return cleaned;
}

function isPlainObject(value) {
  return Boolean(value && typeof value === 'object' && !Array.isArray(value));
}

const STRICT_PROJECT_ID_RE = /^[A-Za-z0-9][A-Za-z0-9_.-]*$/;
const WINDOWS_RESERVED_NAME_RE = /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)/i;

function isValidStorageProjectId(id) {
  return typeof id === 'string'
    && STRICT_PROJECT_ID_RE.test(id)
    && !id.includes('..')
    && !id.endsWith('.')
    && !WINDOWS_RESERVED_NAME_RE.test(id);
}

// L9-01: Strictly enforce project catalog ID rules BEFORE any filesystem access
// so illegal project IDs (e.g. `A B`, `-A`, `A.`) can NEVER alias onto another
// project's folder/files via `storageName` sanitization.
function requireValidProjectId(value) {
  if (!isValidStorageProjectId(value)) {
    throw new Error(`无效的工程标识：${value}`);
  }
  return value;
}

function isValidProjectCatalogJson(parsed) {
  return Array.isArray(parsed)
    && parsed.every(
      (item) => isPlainObject(item) && isValidStorageProjectId(item.id),
    );
}

function isValidSettingsJson(parsed) {
  if (!isPlainObject(parsed)) return false;
  if (parsed.languageCode !== undefined && typeof parsed.languageCode !== 'string') return false;
  if (parsed.exportDirectory !== undefined && typeof parsed.exportDirectory !== 'string') return false;
  if (parsed.mcpEnabled !== undefined && typeof parsed.mcpEnabled !== 'boolean') return false;
  if (parsed.mcpPort !== undefined && (typeof parsed.mcpPort !== 'number' || !Number.isFinite(parsed.mcpPort))) {
    return false;
  }
  if (parsed.aiBubblePolicy !== undefined && !isPlainObject(parsed.aiBubblePolicy)) return false;
  if (parsed.exportNaming !== undefined && !isPlainObject(parsed.exportNaming)) return false;
  return true;
}

// M8-07 & L8-03: Linear O(n), O(1)-stack Base64 validator matching Dart SDK
// `base64Decode()` semantics without catastrophic regex backtracking on 4+ MiB
// images. Supports RFC 4648 standard & URL-safe alphabets and Dart's trailing
// `%3D` percent-encoded padding, while rejecting whitespace, data-URL prefixes
// (in raw mode), invalid padding, and non-zero trailing padding bits.
function _base64CharValue(code, allowUrlSafe) {
  if (code >= 65 && code <= 90) return code - 65; // A-Z
  if (code >= 97 && code <= 122) return code - 71; // a-z
  if (code >= 48 && code <= 57) return code + 4; // 0-9
  if (code === 43 || (allowUrlSafe && code === 45)) return 62; // + or -
  if (code === 47 || (allowUrlSafe && code === 95)) return 63; // / or _
  return -1;
}

function _isValidBase64Linear(str, { allowUrlSafe = false, allowPercentPadding = false } = {}) {
  if (typeof str !== 'string' || str.length === 0) return false;
  // Normalize at most two trailing `%3D`/`%3d` padding escapes (Dart Base64
  // decoder accepts `%3D` in place of `=`), never inside the data body.
  let end = str.length;
  let padCount = 0;
  while (padCount < 2 && end > 0) {
    if (str.charCodeAt(end - 1) === 61 /* '=' */) {
      end -= 1;
      padCount += 1;
    } else if (
      allowPercentPadding
      && end >= 3
      && str.charCodeAt(end - 3) === 37 /* '%' */
      && str.charCodeAt(end - 2) === 51 /* '3' */
      && (str.charCodeAt(end - 1) === 68 /* 'D' */ || str.charCodeAt(end - 1) === 100 /* 'd' */)
    ) {
      end -= 3;
      padCount += 1;
    } else {
      break;
    }
  }
  const logicalLen = end + padCount;
  if (logicalLen === 0 || logicalLen % 4 !== 0) return false;
  // At least 1 decoded byte requires >= 2 data chars before padding.
  if (end < 2) return false;
  let lastVal = 0;
  for (let i = 0; i < end; i++) {
    const v = _base64CharValue(str.charCodeAt(i), allowUrlSafe);
    if (v < 0) return false;
    lastVal = v;
  }
  // Canonical non-zero trailing padding bit check matching Dart `base64Decode`:
  // - `==` leaves 4 unused lower bits on the preceding 6-bit symbol
  // - `=` leaves 2 unused lower bits on the preceding 6-bit symbol
  if (padCount === 2 && (lastVal & 0x0f) !== 0) return false;
  if (padCount === 1 && (lastVal & 0x03) !== 0) return false;
  return true;
}

function isValidNonEmptyBase64(raw) {
  if (typeof raw !== 'string') return false;
  const payload = raw.includes(',') ? raw.slice(raw.indexOf(',') + 1) : raw;
  const cleaned = payload.trim();
  return _isValidBase64Linear(cleaned, {
    allowUrlSafe: true,
    allowPercentPadding: true,
  });
}

function isValidBubbleStyleEntry(item) {
  if (!isPlainObject(item)) return false;
  if (typeof item.name !== 'string' || item.name.trim().length === 0) return false;
  const rawBase64 = typeof item.imageBase64 === 'string'
    ? item.imageBase64
    : (typeof item.bytes === 'string' ? item.bytes : '');
  return isValidNonEmptyBase64(rawBase64);
}

function isValidBubbleLibraryJson(parsed) {
  return isPlainObject(parsed)
    && parsed.format === 'langbai-custom-bubble-library'
    && Array.isArray(parsed.styles)
    && parsed.styles.every(isValidBubbleStyleEntry);
}

function isValidTailStyleEntry(item) {
  if (!isPlainObject(item)) return false;
  if (typeof item.id !== 'string' || item.id.trim().length === 0) return false;
  if (typeof item.name !== 'string' || item.name.trim().length === 0) return false;
  // R3-M04: Match Dart `CustomTailStyle.fromJson()` kind inference exactly.
  const isImage = item.kind === 'image' || (item.kind !== 'vector' && item.imageBase64 != null);
  if (isImage) {
    if (!isValidNonEmptyBase64(item.imageBase64)) return false;
  }
  return true;
}

function isValidTailLibraryJson(parsed) {
  return isPlainObject(parsed)
    && parsed.format === 'langbai-custom-tail-library'
    && Array.isArray(parsed.styles)
    && parsed.styles.every(isValidTailStyleEntry);
}

function isValidRawBase64(raw) {
  if (typeof raw !== 'string') return false;
  // M6-11, L7-05, M8-07 & L8-03: Linear O(n) validation matching Dart
  // `base64Decode()` strictly — no data-URL comma stripping, no leading or
  // trailing whitespace trimming, accepts RFC 4648 URL-safe `-`/`_` and `%3D`
  // trailing padding, rejects non-zero padding bits and handles 4+ MiB images.
  return _isValidBase64Linear(raw, {
    allowUrlSafe: true,
    allowPercentPadding: true,
  });
}

function isValidProjectArtifactJson(parsed, expectedFormat) {
  if (!isPlainObject(parsed) || parsed.format !== expectedFormat) return false;
  if (
    expectedFormat === 'bubble-caption-studio-manifest'
    || expectedFormat === 'bubble-caption-studio'
    || expectedFormat === 'bubble-caption-studio-edits'
  ) {
    // M-10, M6-08 & H8-02: Align structural validation with Dart `project_codec.dart`:
    // check `schemaVersion`, non-negative integer `revision`, `pages` array,
    // `allowEmptyPages === true` for empty manifest/packed projects, unique
    // non-empty string `pageId`, and page caption/placement/placedImages structure.
    const sv = parsed.schemaVersion;
    if (expectedFormat === 'bubble-caption-studio-manifest') {
      if (sv !== 2 && sv !== 3) return false;
    } else if (sv !== 1 && sv !== 2 && sv !== 3) {
      return false;
    }
    if (parsed.revision !== undefined && parsed.revision !== null) {
      if (
        typeof parsed.revision !== 'number'
        || !Number.isInteger(parsed.revision)
        || parsed.revision < 0
      ) {
        return false;
      }
    }
    if (!Array.isArray(parsed.pages)) return false;
    if (
      parsed.pages.length === 0
      && expectedFormat !== 'bubble-caption-studio-edits'
      && parsed.allowEmptyPages !== true
    ) {
      return false;
    }
    const seenPageIds = new Set();
    for (const p of parsed.pages) {
      if (!isPlainObject(p) || typeof p.pageId !== 'string' || p.pageId.length === 0) {
        return false;
      }
      if (seenPageIds.has(p.pageId)) return false;
      seenPageIds.add(p.pageId);
      // H9-01: Match `project_codec.dart` (`P:685–699,714–727,1375,1391,1403–1405`):
      // edits require explicit `captions` and `placements` lists; manifest/packed
      // default missing lists to `[]`; ALL three unconditionally require equal
      // caption/placement counts and valid non-empty string IDs on placedImages!
      if (expectedFormat === 'bubble-caption-studio-edits') {
        if (!Array.isArray(p.captions) || !Array.isArray(p.placements)) return false;
      }
      if (p.captions !== undefined && p.captions !== null) {
        if (!Array.isArray(p.captions) || !p.captions.every(isPlainObject)) return false;
      }
      if (p.placements !== undefined && p.placements !== null) {
        if (!Array.isArray(p.placements) || !p.placements.every(isPlainObject)) return false;
      }
      const capLen = Array.isArray(p.captions) ? p.captions.length : 0;
      const plcLen = Array.isArray(p.placements) ? p.placements.length : 0;
      if (capLen !== plcLen) return false;
      // H9-01 (Round 10): For `edits`, distinguish key absence vs explicit
      // `placedImages: null` 1:1 with `project_codec.dart:714-718`.
      const hasPlacedImages = Object.prototype.hasOwnProperty.call(p, 'placedImages')
        && p.placedImages !== undefined;
      if (
        (expectedFormat === 'bubble-caption-studio-edits' && hasPlacedImages)
        || (p.placedImages !== undefined && p.placedImages !== null)
      ) {
        if (
          !Array.isArray(p.placedImages)
          || !p.placedImages.every(
            (img) => isPlainObject(img)
              && typeof img.id === 'string'
              && img.id.trim().length > 0,
          )
        ) {
          return false;
        }
      }
    }
  }
  return true;
}

function isValidStickerLibraryJson(parsed) {
  // M-14 & M6-11: Validate every sticker entry's `id` and strict raw Base64 `bytes`
  // matching Dart `base64Decode()` so corrupted entries fall back to `.bak`.
  return isPlainObject(parsed)
    && parsed.format === 'langbai-sticker-library'
    && Array.isArray(parsed.assets)
    && parsed.assets.every(
      (item) => isPlainObject(item)
        && typeof item.id === 'string'
        && item.id.trim().length > 0
        && typeof item.bytes === 'string'
        && isValidRawBase64(item.bytes),
    );
}

const HISTORY_VERSION_ID_RE = /^version-(?:\d+-)?[a-f0-9]{64}$/;
const HISTORY_VERSION_FILENAME_RE = /^history-version-(?:\d+-)?[a-f0-9]{64}\.bin$/;
const HISTORY_VERSION_KEY_RE = /^(?:migration-)?history-version-(?:\d+-)?[a-f0-9]{64}$/;
// H03, R3-M01 & R4-L01: Exact Dart SDK `DateTime.parse()` `_parseFormat` grammar
// and JS runtime range semantics (`date_time.dart:313-375,950-954`,
// `js_helper.dart:752-819`).
const DART_ISO_DATETIME_RE = /^([+-]?\d{4,6})-?(\d\d)-?(\d\d)(?:[ T](\d\d)(?::?(\d\d)(?::?(\d\d)(?:[.,](\d+))?)?)?( ?[zZ]| ?([-+])(\d\d)(?::?(\d\d))?)?)?$/;

function brokenDownToEpochMs(year, month, day, hour, minute, second, millisecond, isUtc) {
  if (year >= 0 && year <= 99) {
    // Shift by exact 400-year Gregorian cycle (146097 days = 12622780800000 ms)
    // to bypass JS Date's 0..99 -> 1900..1999 remapping cleanly in one step.
    const shifted = isUtc
      ? Date.UTC(year + 400, month - 1, day, hour, minute, second, millisecond)
      : new Date(year + 400, month - 1, day, hour, minute, second, millisecond).getTime();
    return Number.isFinite(shifted) ? shifted - 12622780800000 : NaN;
  }
  return isUtc
    ? Date.UTC(year, month - 1, day, hour, minute, second, millisecond)
    : new Date(year, month - 1, day, hour, minute, second, millisecond).getTime();
}

function isValidDartIsoDateTime(raw) {
  if (typeof raw !== 'string') return false;
  const match = DART_ISO_DATETIME_RE.exec(raw);
  if (!match) return false;
  const years = Number.parseInt(match[1], 10);
  const month = Number.parseInt(match[2], 10);
  const day = Number.parseInt(match[3], 10);
  const hour = match[4] !== undefined ? Number.parseInt(match[4], 10) : 0;
  let minute = match[5] !== undefined ? Number.parseInt(match[5], 10) : 0;
  const second = match[6] !== undefined ? Number.parseInt(match[6], 10) : 0;
  const frac = match[7];
  let micro = 0;
  if (frac !== undefined) {
    for (let i = 0; i < 6; i++) {
      micro *= 10;
      if (i < frac.length) micro += frac.charCodeAt(i) - 48;
    }
  }
  const millisecond = Math.trunc(micro / 1000);
  const microRemainder = micro % 1000;
  const isUtc = match[8] !== undefined;
  if (isUtc && match[9] !== undefined) {
    const sign = match[9] === '-' ? -1 : 1;
    const tzHour = Number.parseInt(match[10], 10);
    const tzMin = match[11] !== undefined ? Number.parseInt(match[11], 10) : 0;
    minute -= sign * (tzHour * 60 + tzMin);
  }
  const ms = brokenDownToEpochMs(
    years,
    month,
    day,
    hour,
    minute,
    second,
    millisecond,
    isUtc,
  );
  if (!Number.isFinite(ms) || Math.abs(ms) > 8640000000000000) return false;
  if (ms === 8640000000000000 && microRemainder !== 0) return false;
  return true;
}
const MUTABLE_HISTORY_CATALOG_KEYS = new Set([
  'history-catalog',
  'history-catalog-backup',
  'migration-history-catalog',
  'migration-history-catalog-backup',
]);

// F05 & H03: Exact validation matching Dart `_decodeHistory()` and `LocalProjectVersion.fromJson()`.
function parseValidatedHistoryCatalog(raw) {
  if (!isPlainObject(raw)) return null;
  if (raw.format !== 'bubble-caption-studio-history') return null;
  if (!Array.isArray(raw.versions)) return null;
  const fileNames = new Set();
  for (const entry of raw.versions) {
    if (!isPlainObject(entry)) return null;
    if (typeof entry.id !== 'string' || !HISTORY_VERSION_ID_RE.test(entry.id)) return null;
    if (entry.kind !== 'manifest' && entry.kind !== 'packed') return null;
    if (typeof entry.name !== 'string') return null;
    if (!isValidDartIsoDateTime(entry.createdAt)) {
      return null;
    }
    if (
      entry.revision !== undefined
      && entry.revision !== null
      && (typeof entry.revision !== 'number' || !Number.isInteger(entry.revision))
    ) {
      return null;
    }
    const cleanId = storageName(entry.id);
    fileNames.add(`history-${cleanId}.bin`);
  }
  return fileNames;
}

// H06 & M6-14: Verify an unreferenced file is actually a structurally valid JSON
// history snapshot (never a binary user sticker or truncated stub).
async function isHistorySnapshotFile(filePath) {
  try {
    const raw = await fs.readFile(filePath, 'utf8');
    const parsed = JSON.parse(raw);
    return isValidProjectArtifactJson(parsed, 'bubble-caption-studio-manifest')
      || isValidProjectArtifactJson(parsed, 'bubble-caption-studio');
  } catch {
    return false;
  }
}

function isValidHistoryCatalogJson(parsed) {
  return parseValidatedHistoryCatalog(parsed) !== null;
}

function canonicalizeWithoutSavedAt(value) {
  if (Array.isArray(value)) {
    return value.map(canonicalizeWithoutSavedAt);
  }
  if (isPlainObject(value)) {
    const keys = Object.keys(value)
      .filter((key) => key !== 'savedAt')
      .sort();
    const out = {};
    for (const key of keys) {
      out[key] = canonicalizeWithoutSavedAt(value[key]);
    }
    return out;
  }
  return value;
}

function sameCanonicalJsonWithoutSavedAt(bufA, bufB) {
  try {
    const a = JSON.stringify(canonicalizeWithoutSavedAt(JSON.parse(bufA.toString('utf8'))));
    const b = JSON.stringify(canonicalizeWithoutSavedAt(JSON.parse(bufB.toString('utf8'))));
    return a === b;
  } catch {
    return false;
  }
}

async function readProjectCatalogUnlocked() {
  if (Array.isArray(projectCatalogCache)) {
    return projectCatalogCache.slice();
  }
  if (catalogLoadPromise) {
    return (await catalogLoadPromise).slice();
  }
  catalogLoadPromise = (async () => {
    const directory = await projectDirectory();
    await ensurePendingDeletesLoaded(directory);
    const catalogPath = path.join(directory, 'catalog.json');
    let failed = null;
    for (const candidate of [catalogPath, `${catalogPath}.bak`]) {
      let rawText;
      try {
        rawText = await fs.readFile(candidate, 'utf8');
      } catch (error) {
        if (error && error.code === 'ENOENT') continue;
        // Round 11 Storage Obs 1: Propagate genuine non-ENOENT read I/O errors
        // (e.g. transient EIO/lock on primary catalog.json) immediately instead
        // of silently falling back to & caching a stale `.bak` catalog!
        throw new Error(`IO_ERROR: 项目目录暂不可读取，原数据未覆盖：${candidate} · ${error.message}`);
      }
      let filtered = null;
      try {
        const parsed = JSON.parse(rawText);
        if (!isValidProjectCatalogJson(parsed)) throw new Error('项目目录不是有效列表');
        // R3-M12: Never resurrect projects already committed to pending-deletes.json
        // even if primary catalog fell back to `.bak`.
        filtered = parsed.filter((entry) => !deletedProjectIds.has(String(entry.id || '')));
      } catch (error) {
        failed = error;
        continue;
      }
      // Round 12 Obs 1: Separate JSON/schema validation from thumbnail migration
      // persistence! Once the catalog is parsed and validated, any real I/O
      // failure (`EIO`/`EBUSY`/`EACCES`) during thumbnail migration must
      // propagate as `IO_ERROR:` without falling back to & caching stale `.bak`.
      let cleaned;
      try {
        cleaned = await migrateInlineThumbnailsIfNeeded(directory, filtered);
      } catch (error) {
        throw new Error(`IO_ERROR: 项目目录缩略图迁移暂不可写入，原数据未覆盖：${error?.message || error}`);
      }
      projectCatalogCache = cleaned;
      return cleaned;
    }
    if (failed) {
      throw new Error(`项目目录及备份均不可读取，原数据未覆盖：${failed.message}`);
    }
    projectCatalogCache = [];
    return [];
  })().finally(() => {
    catalogLoadPromise = null;
  });
  return (await catalogLoadPromise).slice();
}

async function readProjectCatalog() {
  return queueCatalogOp(() => readProjectCatalogUnlocked());
}

async function mutateProjectCatalog(updater, { syncBackup = false } = {}) {
  return queueCatalogOp(async () => {
    const current = await readProjectCatalogUnlocked();
    const next = await updater(current);
    if (next === null || next === undefined) return current;
    const snapshot = Array.isArray(next) ? next.slice() : [];
    const directory = await projectDirectory();
    try {
      await atomicWriteWithBackup(
        path.join(directory, 'catalog.json'),
        Buffer.from(JSON.stringify(snapshot), 'utf8'),
        isValidProjectCatalogJson,
        { isRollback: syncBackup },
      );
    } catch (error) {
      projectCatalogCache = null;
      throw error;
    }
    projectCatalogCache = snapshot;
    lastCatalogWriteAt = Date.now();
    return snapshot;
  });
}

async function readSettings() {
  const filePath = path.join(app.getPath('userData'), 'settings.json');
  for (const candidate of [filePath, `${filePath}.bak`]) {
    try {
      const parsed = JSON.parse(await fs.readFile(candidate, 'utf8'));
      if (isValidSettingsJson(parsed)) {
        return parsed;
      }
    } catch {
      // Try backup generation.
    }
  }
  return {};
}

async function cleanStaleTempFilesInDir(dirPath, now) {
  let entries;
  try {
    entries = await fs.readdir(dirPath, { withFileTypes: true });
  } catch {
    return;
  }
  for (const entry of entries) {
    if (entry.isFile() && /\.tmp-\d+-\d+(?:-\d+)?$/.test(entry.name)) {
      const full = path.join(dirPath, entry.name);
      try {
        const st = await fs.stat(full);
        if (now - st.mtimeMs > 60_000) await fs.rm(full, { force: true });
      } catch {
        // Ignore transient race.
      }
    }
  }
}

async function recoverPendingDeletes(directory) {
  // H-03, H6-02, R3-M12 & R4-M09B: Two-phase delete recovery!
  // Distinguish `ok` (verified primary catalog), `missing` (ENOENT), and `invalid`
  // (corrupt/unreadable) so a missing primary catalog backed by a healthy `.bak`
  // is NEVER mistaken for a committed deletion.
  await ensurePendingDeletesLoaded(directory);
  const pendingEntries = await readPendingDeletesEntries(directory);
  if (pendingEntries.length === 0) return;
  const resolvedIds = new Set();
  const catalogPath = path.join(directory, 'catalog.json');
  const catalogBakPath = `${catalogPath}.bak`;
  async function readCatalogState(filePath) {
    try {
      const parsed = JSON.parse(await fs.readFile(filePath, 'utf8'));
      if (!isValidProjectCatalogJson(parsed)) return { status: 'invalid', ids: null };
      return { status: 'ok', ids: new Set(parsed.map((item) => String(item.id || ''))) };
    } catch (err) {
      if (err && err.code === 'ENOENT') return { status: 'missing', ids: null };
      return { status: 'invalid', ids: null };
    }
  }
  for (const entry of pendingEntries) {
    const projectId = entry.id;
    if (inFlightDeleteIds.has(projectId)) continue;
    if (entry.state === 'prepared') {
      const primary = await readCatalogState(catalogPath);
      if (primary.status === 'invalid') {
        // Primary unreadable: cannot decide commit state safely — leave untouched.
        continue;
      }
      if (primary.status === 'missing') {
        // H6-02: Primary `catalog.json` does not exist. If healthy `.bak` still
        // contains `projectId`, delete crashed BEFORE committing -> abort tombstone
        // without deleting files! Otherwise cannot prove commit -> leave untouched.
        const bak = await readCatalogState(catalogBakPath);
        if (bak.status === 'ok' && bak.ids.has(projectId)) {
          resolvedIds.add(projectId);
        }
        continue;
      }
      if (primary.ids.has(projectId)) {
        // Crashed before catalog commit: abort prepared tombstone without deleting files!
        resolvedIds.add(projectId);
        continue;
      }
      // Primary exists, is valid, and already dropped `projectId`: finish commit & `.bak` sync!
      deletedProjectIds.add(projectId);
      try {
        await mutateProjectCatalog(
          (catalog) => catalog.filter((project) => project.id !== projectId),
          { syncBackup: true },
        );
        await updatePendingDeletes(
          directory,
          (latest) => upsertPendingDeleteEntry(latest, projectId, 'committed'),
        );
      } catch {
        continue;
      }
    } else {
      deletedProjectIds.add(projectId);
      const primary = await readCatalogState(catalogPath);
      const bak = await readCatalogState(catalogBakPath);
      if (
        entry.needsBackupSync
        || primary.status !== 'ok'
        || bak.status !== 'ok'
        || primary.ids.has(projectId)
        || bak.ids.has(projectId)
      ) {
        try {
          await mutateProjectCatalog(
            (catalog) => catalog.filter((project) => project.id !== projectId),
            { syncBackup: true },
          );
        } catch {
          continue;
        }
      }
    }
    const remaining = await removeProjectTargetsBestEffort(directory, projectId, { retries: 4 });
    if (remaining.length === 0) {
      resolvedIds.add(projectId);
    }
  }
  if (resolvedIds.size > 0) {
    await updatePendingDeletes(
      directory,
      (latest) => latest.filter((entry) => !resolvedIds.has(entry.id)),
    );
  }
}

async function runStartupStorageHousekeeping() {
  try {
    const directory = await projectDirectory();
    const now = Date.now();
    await cleanStaleTempFilesInDir(app.getPath('userData'), now);
    await cleanStaleTempFilesInDir(directory, now);
    await recoverPendingDeletes(directory);
    const rootEntries = await fs.readdir(directory, { withFileTypes: true });
    for (const entry of rootEntries) {
      if (entry.isDirectory()) {
        const projDir = path.join(directory, entry.name);
        await cleanStaleTempFilesInDir(projDir, now);
        const assetsDir = path.join(projDir, 'assets');
        await cleanStaleTempFilesInDir(assetsDir, now);
        await cleanStaleTempFilesInDir(path.join(projDir, 'images'), now);
        await queueProjectHistoryOp(entry.name, async () => {
          try {
            const assetEntries = await fs.readdir(assetsDir, { withFileTypes: true });
            // F10: Match ONLY exact legal rolling history payload filenames (never user stickers).
            const historyFiles = assetEntries
              .filter((e) => e.isFile() && HISTORY_VERSION_FILENAME_RE.test(e.name))
              .map((e) => e.name);
            if (historyFiles.length <= 20) return;
            // R04 & F05: Require PRIMARY history-catalog.bin to pass full schema/entry validation.
            let primaryRaw;
            try {
              primaryRaw = JSON.parse(
                await fs.readFile(path.join(assetsDir, 'history-catalog.bin'), 'utf8'),
              );
            } catch {
              return;
            }
            const primaryIds = parseValidatedHistoryCatalog(primaryRaw);
            if (!primaryIds || primaryIds.size === 0) return;
            const keep = new Set(primaryIds);
            // R3-M01: If `history-catalog-backup.bin` EXISTS on disk and cannot be
            // reliably validated, ABORT GC for this project rather than ignoring backup.
            const backupCatalogPath = path.join(assetsDir, 'history-catalog-backup.bin');
            let backupRawText = null;
            try {
              backupRawText = await fs.readFile(backupCatalogPath, 'utf8');
            } catch (error) {
              if (error && error.code !== 'ENOENT') return;
            }
            if (backupRawText !== null) {
              let backupIds = null;
              try {
                backupIds = parseValidatedHistoryCatalog(JSON.parse(backupRawText));
              } catch {
                backupIds = null;
              }
              if (!backupIds) return;
              for (const name of backupIds) keep.add(name);
            }
            const hasIntersection = historyFiles.some((fileName) => keep.has(fileName));
            if (!hasIntersection) return;
            for (const fileName of historyFiles) {
              if (!keep.has(fileName)) {
                const fullPath = path.join(assetsDir, fileName);
                try {
                  const st = await fs.stat(fullPath);
                  // Never delete history snapshots created during or after this launch.
                  if (st.mtimeMs >= processStartedAtMs - 5000) continue;
                } catch {
                  continue;
                }
                // H06: Only delete files whose payload is a real history snapshot JSON.
                if (!(await isHistorySnapshotFile(fullPath))) continue;
                await fs.rm(fullPath, { force: true }).catch(() => {});
              }
            }
          } catch {
            // No assets folder for this project.
          }
        });
      }
    }
  } catch {
    // Housekeeping is best-effort and must never fail startup.
  }
}

const desktopTranslations = {
  en: {
    appTitle: 'Langbai Manga Caption Studio · Local workspace',
    projectFiles: 'Caption projects',
    bubblePacks: 'Custom bubble packs',
    captionScripts: 'Caption scripts',
    archives: 'ZIP archives',
    saveFile: 'Save file',
    openProject: 'Open caption project',
    openBubblePack: 'Import custom bubble pack',
    selectImages: 'Select manga images',
    images: 'Images',
    chooseDefaultFolder: 'Choose default save folder',
    chooseExportFolder: 'Choose image export folder',
  },
  ja: {
    appTitle: '浪白漫画字幕工房 · ローカルワークスペース',
    projectFiles: '字幕プロジェクト',
    captionScripts: '字幕スクリプト',
    archives: 'ZIP アーカイブ',
    saveFile: 'ファイルを保存',
    openProject: '字幕プロジェクトを開く',
    selectImages: '漫画画像を選択',
    images: '画像',
    chooseDefaultFolder: '既定の保存フォルダーを選択',
    chooseExportFolder: '画像の書き出し先を選択',
  },
  ko: {
    appTitle: '랑바이 만화 자막 공방 · 로컬 작업 공간',
    projectFiles: '자막 프로젝트',
    captionScripts: '자막 스크립트',
    archives: 'ZIP 압축 파일',
    saveFile: '파일 저장',
    openProject: '자막 프로젝트 열기',
    selectImages: '만화 이미지 선택',
    images: '이미지',
    chooseDefaultFolder: '기본 저장 폴더 선택',
    chooseExportFolder: '이미지 내보내기 폴더 선택',
  },
  zh_TW: {
    appTitle: '浪白漫畫字幕工坊 · 本機工作區',
    projectFiles: '氣泡字幕工程',
    captionScripts: '字幕腳本',
    archives: 'ZIP 壓縮檔',
    saveFile: '儲存檔案',
    openProject: '開啟氣泡字幕工程',
    selectImages: '選擇漫畫圖片',
    images: '圖片',
    chooseDefaultFolder: '選擇預設儲存資料夾',
    chooseExportFolder: '選擇成圖匯出資料夾',
  },
};

const desktopChinese = {
  appTitle: '浪白漫画字幕工坊 · 本地漫画工作台',
  projectFiles: '气泡字幕工程',
  bubblePacks: '自定义气泡分享包',
  captionScripts: '字幕脚本',
  archives: 'ZIP 压缩包',
  saveFile: '保存文件',
  openProject: '打开气泡字幕工程',
  openBubblePack: '导入自定义气泡分享包',
  selectImages: '选择漫画图片',
  images: '图片',
  chooseDefaultFolder: '选择默认保存目录',
  chooseExportFolder: '选择成图导出文件夹',
};

async function desktopTranslator(settings = null) {
  const current = settings || await readSettings();
  const messages = desktopTranslations[current.languageCode] || desktopChinese;
  return (key) => messages[key] || desktopChinese[key] || key;
}

app.commandLine.appendSwitch('disable-features', 'OutOfBlinkCors');

let atomicWriteSeq = 0;
const pathWriteQueues = new Map();

function queuePathWrite(filePath, task) {
  const key = path.resolve(filePath).toLowerCase();
  const prev = pathWriteQueues.get(key) || Promise.resolve();
  const run = prev.then(task, task);
  trackDiskWriteJob(run);
  const cleanup = run.then(() => {}, () => {}).finally(() => {
    if (pathWriteQueues.get(key) === cleanup) {
      pathWriteQueues.delete(key);
    }
  });
  pathWriteQueues.set(key, cleanup);
  return run;
}

async function retryWindowsFs(fn, attempts = 5) {
  let delayMs = 20;
  for (let i = 0; i < attempts; i++) {
    try {
      return await fn();
    } catch (error) {
      const retryable = error && (error.code === 'EPERM' || error.code === 'EBUSY' || error.code === 'EACCES');
      if (!retryable || i === attempts - 1) throw error;
      await new Promise((resolve) => setTimeout(resolve, delayMs));
      delayMs = Math.min(200, delayMs * 2);
    }
  }
}

function requestBuffer(request) {
  if (request && request.bytes) {
    const b = request.bytes;
    if (Buffer.isBuffer(b)) return b;
    if (ArrayBuffer.isView(b)) {
      return Buffer.from(b.buffer, b.byteOffset, b.byteLength);
    }
    return Buffer.from(b);
  }
  return Buffer.from(request.base64 || '', 'base64');
}

async function atomicWriteFile(filePath, bytes) {
  return queuePathWrite(filePath, async () => {
    atomicWriteSeq = (atomicWriteSeq + 1) % 1000000;
    const temporaryPath = `${filePath}.tmp-${process.pid}-${Date.now()}-${atomicWriteSeq}`;
    try {
      await fs.writeFile(temporaryPath, bytes);
      await retryWindowsFs(() => fs.rename(temporaryPath, filePath));
    } catch (error) {
      await fs.rm(temporaryPath, { force: true }).catch(() => {});
      throw error;
    }
  });
}

function allDiskWritesIdle() {
  return activeSaveIpcCount === 0
    && activeCatalogOpCount === 0
    && activeSettingsOpCount === 0
    && activeDiskWriteJobs.size === 0
    && pathWriteQueues.size === 0
    && projectHistoryQueues.size === 0;
}

async function waitForPendingDiskWrites(timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  let failureReason = closeWriteFailureReason;
  while (Date.now() < deadline) {
    const jobs = Array.from(activeDiskWriteJobs);
    const pending = [
      catalogMutationQueue,
      settingsWriteQueue,
      pendingDeleteQueue,
      ...jobs.map((j) => j.done),
      ...pathWriteQueues.values(),
      ...projectHistoryQueues.values(),
    ];
    const remaining = Math.max(10, deadline - Date.now());
    let settledInTime = false;
    await Promise.race([
      Promise.allSettled(pending).then(() => {
        settledInTime = true;
      }),
      new Promise((resolve) => setTimeout(resolve, remaining)),
    ]);
    for (const j of jobs) {
      const err = j.getError();
      if (err && !failureReason) {
        failureReason = String(err?.message || err || '磁盘写入失败');
      }
    }
    if (!failureReason && closeWriteFailureReason) {
      failureReason = closeWriteFailureReason;
    }
    if (settledInTime && allDiskWritesIdle()) {
      // Yield one tick to catch follow-up catalog/history writes enqueued immediately after manifest write.
      await new Promise((resolve) => setTimeout(resolve, 25));
      if (!failureReason && closeWriteFailureReason) {
        failureReason = closeWriteFailureReason;
      }
      if (!failureReason && unresolvedDiskWriteErrors.size > 0) {
        failureReason = Array.from(unresolvedDiskWriteErrors.values())[0];
      }
      if (allDiskWritesIdle()) {
        return failureReason ? { ok: false, error: failureReason } : { ok: true };
      }
    } else if (!settledInTime) {
      return { ok: false, error: failureReason || '仍有磁盘保存事务未完成，等待超时' };
    } else {
      await new Promise((resolve) => setTimeout(resolve, 20));
    }
  }
  if (!failureReason && closeWriteFailureReason) {
    failureReason = closeWriteFailureReason;
  }
  if (!failureReason && unresolvedDiskWriteErrors.size > 0) {
    failureReason = Array.from(unresolvedDiskWriteErrors.values())[0];
  }
  if (failureReason) return { ok: false, error: failureReason };
  return allDiskWritesIdle()
    ? { ok: true }
    : { ok: false, error: '仍有磁盘保存事务未完成，等待超时' };
}

async function isValidJsonFileForBackup(filePath, validator = null) {
  if (!validator && !filePath.endsWith('.json')) return true;
  // H9-02: Separate disk I/O read errors from JSON/schema validation failures!
  // ENOENT means no existing primary yet; any OTHER fs.readFile error (EIO /
  // EACCES / EBUSY) MUST propagate to abort the write rather than swallowing
  // the I/O failure and overwriting an unreadable primary!
  let raw;
  try {
    raw = await fs.readFile(filePath, 'utf8');
  } catch (error) {
    if (error && error.code === 'ENOENT') return false;
    throw error;
  }
  try {
    const parsed = JSON.parse(raw);
    if (typeof validator === 'function') {
      return Boolean(validator(parsed, raw));
    }
    return parsed !== null && typeof parsed === 'object';
  } catch {
    return false;
  }
}

async function atomicWriteWithBackup(filePath, bytes, validator = null, options = {}) {
  const isRollback = Boolean(options && options.isRollback);
  const onPrimaryCommitted = typeof options?.onPrimaryCommitted === 'function'
    ? options.onPrimaryCommitted
    : null;
  const onBackupFailed = typeof options?.onBackupFailed === 'function'
    ? options.onBackupFailed
    : null;
  // M7-04: Validate the INCOMING candidate payload BEFORE writing temp files or
  // replacing primary so corrupt manifest/data/edits/library writes are always
  // rejected instead of succeeding on write and failing on subsequent read.
  if (typeof validator === 'function') {
    let validIncoming = false;
    try {
      const rawText = Buffer.isBuffer(bytes)
        ? bytes.toString('utf8')
        : Buffer.from(bytes).toString('utf8');
      const parsedIncoming = JSON.parse(rawText);
      validIncoming = Boolean(validator(parsedIncoming, rawText));
    } catch {
      validIncoming = false;
    }
    if (!validIncoming) {
      throw new Error(`待保存文件未通过格式校验：${path.basename(filePath)}`);
    }
  }
  return queuePathWrite(filePath, async () => {
    atomicWriteSeq = (atomicWriteSeq + 1) % 1000000;
    const temporaryPath = `${filePath}.tmp-${process.pid}-${Date.now()}-${atomicWriteSeq}`;
    let bakTmpPath = null;
    try {
      await fs.writeFile(temporaryPath, bytes);
      // R13-04 & R14-02: Read & validate existing primary BEFORE committing,
      // but DO NOT overwrite `.bak` until BOTH primary rename AND optional
      // `onPrimaryCommitted` (e.g. `catalog.json` publish) succeed! If primary
      // commit OR catalog publish fails, existing healthy `.bak` was NEVER
      // touched (`[10, 42, 42]`) and primary rolls back atomically!
      let previousValidPrimaryBytes = null;
      let originalPrimaryBytes = null;
      let existedBefore = false;
      if (!isRollback) {
        let existingBytes = null;
        try {
          existingBytes = await fs.readFile(filePath);
          existedBefore = true;
        } catch (error) {
          if (error && error.code !== 'ENOENT') throw error;
        }
        if (existingBytes !== null) {
          originalPrimaryBytes = existingBytes;
          let validExisting = true;
          if (typeof validator === 'function') {
            try {
              const rawText = existingBytes.toString('utf8');
              const parsedExisting = JSON.parse(rawText);
              validExisting = Boolean(validator(parsedExisting, rawText));
            } catch {
              validExisting = false;
            }
          }
          if (validExisting) {
            previousValidPrimaryBytes = existingBytes;
          }
        }
      }
      const restorePrimaryBytes = async () => {
        // R15-B3: Restore the ORIGINAL on-disk bytes even when the previous
        // primary was corrupt (and therefore not eligible for `.bak` rotation),
        // so a failed save can never promote an unconfirmed candidate.
        const restoreBytes = previousValidPrimaryBytes !== null
          ? previousValidPrimaryBytes
          : originalPrimaryBytes;
        if (restoreBytes !== null) {
          atomicWriteSeq = (atomicWriteSeq + 1) % 1000000;
          const rbPath = `${filePath}.rb-${process.pid}-${Date.now()}-${atomicWriteSeq}`;
          try {
            await fs.writeFile(rbPath, restoreBytes);
            await retryWindowsFs(() => fs.rename(rbPath, filePath));
          } catch (rbErr) {
            await fs.rm(rbPath, { force: true }).catch(() => {});
            throw rbErr;
          }
        } else if (!existedBefore) {
          await retryWindowsFs(() => fs.rm(filePath, { force: true }));
        }
      };
      // R16-B1: Probe that existing primary and `.bak` can both be replaced
      // BEFORE anything becomes visible (self-rename fails with EBUSY/EPERM
      // when a foreign handle blocks replacement, and is otherwise a no-op).
      const probeReplaceable = async (targetPath) => {
        try {
          await retryWindowsFs(() => fs.rename(targetPath, targetPath), 3);
        } catch (probeError) {
          if (probeError && probeError.code === 'ENOENT') return;
          throw probeError;
        }
      };
      if (existedBefore) {
        await probeReplaceable(filePath);
      }
      if (!isRollback && previousValidPrimaryBytes !== null) {
        await probeReplaceable(`${filePath}.bak`);
      }
      // R16-B1: Publish dependent metadata (catalog/thumbnail) BEFORE the primary
      // becomes visible, so a failing metadata commit can never expose an
      // unconfirmed primary generation to concurrent readers.
      if (onPrimaryCommitted) {
        await onPrimaryCommitted();
      }
      try {
        await retryWindowsFs(() => fs.rename(temporaryPath, filePath));
      } catch (primaryError) {
        if (onBackupFailed) {
          try {
            await onBackupFailed();
          } catch (metaError) {
            throw new Error(
              `${primaryError?.message || primaryError}（补偿回滚异常：${metaError?.message || metaError}）`,
            );
          }
        }
        throw primaryError;
      }
      if (!isRollback && previousValidPrimaryBytes !== null) {
        const bakPath = `${filePath}.bak`;
        atomicWriteSeq = (atomicWriteSeq + 1) % 1000000;
        bakTmpPath = `${bakPath}.tmp-${process.pid}-${Date.now()}-${atomicWriteSeq}`;
        try {
          await fs.writeFile(bakTmpPath, previousValidPrimaryBytes);
          await retryWindowsFs(() => fs.rename(bakTmpPath, bakPath));
          bakTmpPath = null;
        } catch (bakError) {
          await fs.rm(bakTmpPath, { force: true }).catch(() => {});
          bakTmpPath = null;
          // Roll primary (and optional catalog/thumbnail) back if `.bak` publish fails.
          const rollbackErrors = [];
          try {
            await restorePrimaryBytes();
          } catch (rbErr) {
            rollbackErrors.push(rbErr?.message || String(rbErr));
          }
          if (onBackupFailed) {
            try {
              await onBackupFailed();
            } catch (catRbErr) {
              rollbackErrors.push(catRbErr?.message || String(catRbErr));
            }
          }
          if (rollbackErrors.length > 0) {
            throw new Error(
              `${bakError?.message || bakError}（补偿回滚异常：${rollbackErrors.join('; ')}）`,
            );
          }
          throw bakError;
        }
      } else if (isRollback) {
        // M01 & R3-M11: During two-library compensation rollback, also restore `.bak`
        // so the aborted staged candidate never survives in the backup slot.
        // Never silently swallow `.bak` restore failure — propagate explicitly.
        const bakPath = `${filePath}.bak`;
        const bakTmp = `${bakPath}.tmp-${process.pid}-${Date.now()}-${atomicWriteSeq}`;
        try {
          await fs.writeFile(bakTmp, bytes);
          await retryWindowsFs(() => fs.rename(bakTmp, bakPath));
        } catch (bakError) {
          await fs.rm(bakTmp, { force: true }).catch(() => {});
          // Best-effort clear stale `.bak` before propagating degradation error.
          let staleRemoved = false;
          try {
            await retryWindowsFs(() => fs.rm(bakPath, { force: true }), 2);
            staleRemoved = true;
          } catch {
            staleRemoved = false;
          }
          throw new Error(
            staleRemoved
              ? `补偿回滚主文件已恢复，但重建备份 .bak 失败（已清理旧备份）：${bakError?.message || bakError}`
              : `补偿回滚主文件已恢复，但修复或清理备份 .bak 均失败：${bakError?.message || bakError}`,
          );
        }
      }
    } catch (error) {
      await fs.rm(temporaryPath, { force: true }).catch(() => {});
      if (bakTmpPath) await fs.rm(bakTmpPath, { force: true }).catch(() => {});
      throw error;
    }
  });
}

async function readJsonArtifact(filePath, expectedFormat) {
  let corruptError = null;
  for (let i = 0; i < 2; i++) {
    const candidate = i === 0 ? filePath : `${filePath}.bak`;
    let bytes;
    try {
      bytes = await fs.readFile(candidate);
    } catch (error) {
      if (error && error.code === 'ENOENT') {
        continue;
      }
      // H9-02: Never silently fall back to an older `.bak` when the primary
      // file exists on disk but fails with a real I/O error (e.g. EIO/EACCES),
      // because saving afterward could overwrite the unreadable newer primary!
      throw new Error(`IO_ERROR: 项目主数据及备份均不可读取，原数据未覆盖：${candidate} · ${error.message}`);
    }
    try {
      const parsed = JSON.parse(bytes.toString('utf8'));
      if (isValidProjectArtifactJson(parsed, expectedFormat)) return bytes;
      corruptError = new Error(`项目数据格式或结构无效：${expectedFormat}`);
    } catch (error) {
      corruptError = error;
    }
  }
  if (corruptError) {
    // H8-03: Distinguish format/schema corruption from genuine disk I/O errors
    // so history-version recovery can preserve non-corrupt legacy files while
    // overwriting a doubly corrupted primary+.bak safely.
    throw new Error(`CORRUPT_ARTIFACT: 项目主数据及备份无法通过格式校验，原数据未覆盖：${filePath} · ${corruptError.message}`);
  }
  return null;
}

function storageName(value) {
  const raw = String(value || '');
  // L9-01: Align 1:1 with `isValidStorageProjectId` — reject trailing dots or
  // `..` instead of silently collapsing `A.` / `A..` to `A`!
  if (!raw || raw.endsWith('.') || raw.endsWith(' ') || raw.includes('..')) {
    throw new Error(`无效的资源标识：${value}`);
  }
  const cleaned = raw.replace(/[^A-Za-z0-9_.-]/g, '_');
  if (
    !cleaned
    || cleaned === '.'
    || cleaned === '..'
    || cleaned.includes('..')
    || cleaned.endsWith('.')
    || WINDOWS_RESERVED_NAME_RE.test(cleaned)
  ) {
    throw new Error(`无效的资源标识：${value}`);
  }
  return cleaned;
}

function safeChildPath(baseDir, ...segments) {
  const root = path.resolve(baseDir);
  const target = path.resolve(root, ...segments);
  const rootPrefix = root.endsWith(path.sep) ? root : `${root}${path.sep}`;
  if (!target.startsWith(rootPrefix)) {
    throw new Error(`非法路径访问：${segments.join('/')}`);
  }
  return target;
}

async function createWindow() {
  const t = await desktopTranslator();
  const window = new BrowserWindow({
    width: 1440,
    height: 1024,
    minWidth: 960,
    minHeight: 640,
    show: false,
    backgroundColor: '#111216',
    title: t('appTitle'),
    icon: path.join(__dirname, 'assets', 'app-icon.png'),
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      sandbox: true,
      nodeIntegration: false,
      backgroundThrottling: false,
    },
  });
  window.once('ready-to-show', () => {
    if (!window.isDestroyed()) window.show();
  });
  mainWindow = window;
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.webContents.on('will-navigate', (event, url) => {
    const allowedIndex = path.resolve(__dirname, 'web', 'index.html').toLowerCase();
    let targetPath = '';
    try {
      if (url.startsWith('file://')) {
        targetPath = path.resolve(fileURLToPath(url)).toLowerCase();
      }
    } catch {
      targetPath = '';
    }
    if (targetPath !== allowedIndex) {
      event.preventDefault();
    }
  });
  window.webContents.on('did-start-navigation', (_event, _url, isInPlace, isMainFrame) => {
    if (isMainFrame && !isInPlace) {
      markRendererMcpReady(false);
      if (mcpBridge && typeof mcpBridge.rejectAllPending === 'function') {
        mcpBridge.rejectAllPending('桌面端页面正在重载，MCP 指令已取消');
      }
    }
  });
  window.webContents.on('render-process-gone', () => {
    markRendererMcpReady(false);
    for (const settle of closeAckWaiters.values()) {
      if (typeof settle === 'function') {
        settle({ ok: false, error: '渲染进程已退出，无法确认保存结果' });
      }
    }
    closeAckWaiters.clear();
    if (mcpBridge && typeof mcpBridge.rejectAllPending === 'function') {
      mcpBridge.rejectAllPending('桌面端渲染进程异常重启，MCP 指令已取消');
    }
  });
  let allowWindowClose = false;
  let closingInProgress = false;
  window.on('close', (event) => {
    if (allowWindowClose || window.isDestroyed()) return;
    event.preventDefault();
    if (closingInProgress) return;
    closingInProgress = true;
    const finishClose = async () => {
      let flushOk = true;
      let failureReason = '';
      let reqId = '';
      closeWriteFailureReason = '';
      try {
        if (!window.isDestroyed() && !window.webContents.isDestroyed() && rendererMcpReady) {
          reqId = `close-${++closeHandshakeSeq}`;
          const ack = await new Promise((resolve) => {
            let done = false;
            const settle = (result) => {
              if (done) return;
              done = true;
              clearTimeout(timer);
              closeAckWaiters.delete(reqId);
              resolve(result);
            };
            const timer = setTimeout(
              () => settle({ ok: false, timedOut: true, error: '等待渲染层保存完成超时' }),
              8000,
            );
            closeAckWaiters.set(reqId, settle);
            try {
              window.webContents.send('desktop:before-close', { id: reqId });
            } catch (error) {
              settle({ ok: false, error: String(error?.message || error) });
            }
          });
          if (!ack || ack.ok !== true) {
            flushOk = false;
            failureReason = ack?.error || (ack?.timedOut ? '等待渲染层保存完成超时' : '保存未成功完成');
          }
        }
        const diskDrain = await waitForPendingDiskWrites(5000);
        if (!diskDrain || diskDrain.ok !== true) {
          flushOk = false;
          failureReason = failureReason || diskDrain?.error || '仍有磁盘保存事务未完成，等待超时';
        }
      } catch (error) {
        flushOk = false;
        failureReason = String(error?.message || error);
      }

      if (window.isDestroyed()) return;
      if (flushOk) {
        allowWindowClose = true;
        window.close();
        return;
      }

      // F13 & R3-H06: Keep window open on flush failure/timeout unless user
      // explicitly confirms force close; pass `reqId` so stale timed-out flush
      // tasks never re-lock the workspace after user cancels close.
      isQuitting = false;
      quitAfterWindowClose = false;
      closingInProgress = false;
      try {
        const result = await dialog.showMessageBox(window, {
          type: 'warning',
          title: '保存尚未完成',
          message: '当前工程未能确认完整保存，直接关闭可能丢失最近修改。',
          detail: failureReason || undefined,
          buttons: ['取消关闭（继续编辑）', '仍然关闭'],
          defaultId: 0,
          cancelId: 0,
          noLink: true,
        });
        if (result.response === 1 && !window.isDestroyed()) {
          allowWindowClose = true;
          window.close();
        } else if (!window.isDestroyed() && !window.webContents.isDestroyed()) {
          window.webContents.send('desktop:close-cancelled', { id: reqId });
        }
      } catch {
        if (!window.isDestroyed() && !window.webContents.isDestroyed()) {
          window.webContents.send('desktop:close-cancelled', { id: reqId });
        }
      }
    };
    void finishClose();
  });
  window.on('closed', () => {
    if (mainWindow === window) {
      mainWindow = null;
      markRendererMcpReady(false);
    }
    if (mcpBridge && typeof mcpBridge.rejectAllPending === 'function') {
      mcpBridge.rejectAllPending('桌面端窗口已关闭，MCP 指令已取消');
    }
  });
  void window.loadFile(path.join(__dirname, 'web', 'index.html'));
}

function sanitizeFileName(rawName, fallback = 'export') {
  const cleaned = path.basename(String(rawName || ''))
    .replace(/[\x00-\x1f<>:"/\\|?*]/g, '_')
    .replace(/[. ]+$/g, '');
  if (
    !cleaned
    || cleaned === '.'
    || cleaned === '..'
    || /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\s*\.|$)/i.test(cleaned)
  ) {
    return fallback;
  }
  if (cleaned.length > 180) {
    const ext = path.extname(cleaned);
    if (ext && ext.length <= 12) {
      return `${cleaned.slice(0, 180 - ext.length)}${ext}`;
    }
    return cleaned.slice(0, 180);
  }
  return cleaned;
}

ipcMain.handle('desktop:save-file', async (_event, request) => {
  // M-13 & M6-12: Register the save transaction BEFORE awaiting settings/mkdir
  // on the direct-write path so window close drain can never observe an idle
  // gap between request entry and atomicWriteFile. Release before OS dialog if
  // interactive prompt is needed, then re-register for the confirmed write.
  const prep = await trackSaveTransaction(async () => {
    const settings = await readSettings();
    const t = await desktopTranslator(settings);
    const filters = request.kind === 'project'
      ? [{ name: t('projectFiles'), extensions: ['bcs.json'] }]
      : request.kind === 'bubble-pack'
        ? [{ name: t('bubblePacks'), extensions: ['bcs-bubble.json', 'bcs-bubbles.json', 'json'] }]
        : request.kind === 'text'
          ? [{ name: t('captionScripts'), extensions: ['txt', 'json'] }]
          : request.kind === 'image'
            ? [{ name: t('images'), extensions: ['png', 'jpg', 'jpeg', 'webp'] }]
            : [{ name: t('archives'), extensions: ['zip'] }];
    const safeName = sanitizeFileName(request.fileName, 'export.dat');
    const directory = settings.exportDirectory && path.isAbsolute(settings.exportDirectory)
      ? settings.exportDirectory
      : null;
    if (directory && settings.askExportLocation === false) {
      await fs.mkdir(directory, { recursive: true });
      const filePath = safeChildPath(directory, safeName);
      await atomicWriteFile(filePath, requestBuffer(request));
      return { done: true, filePath };
    }
    return {
      done: false,
      title: request.title || t('saveFile'),
      defaultPath: directory ? path.join(directory, safeName) : safeName,
      filters,
    };
  });
  if (prep.done) return prep.filePath;
  const result = await dialog.showSaveDialog({
    title: prep.title,
    defaultPath: prep.defaultPath,
    filters: prep.filters,
  });
  if (result.canceled || !result.filePath) return null;
  await trackSaveTransaction(() => atomicWriteFile(result.filePath, requestBuffer(request)));
  return result.filePath;
});

ipcMain.handle('desktop:open-project', async () => {
  const t = await desktopTranslator();
  const result = await dialog.showOpenDialog({
    title: t('openProject'),
    properties: ['openFile'],
    filters: [{ name: t('projectFiles'), extensions: ['bcs.json', 'json'] }],
  });
  if (result.canceled || result.filePaths.length === 0) return null;
  const filePath = result.filePaths[0];
  const bytes = await fs.readFile(filePath);
  return {
    name: path.basename(filePath),
    path: filePath,
    bytes: new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength),
  };
});

ipcMain.handle('desktop:open-custom-bubble-pack', async () => {
  const t = await desktopTranslator();
  const result = await dialog.showOpenDialog({
    title: t('openBubblePack'),
    properties: ['openFile'],
    filters: [{ name: t('bubblePacks'), extensions: ['json'] }],
  });
  if (result.canceled || result.filePaths.length === 0) return null;
  const filePath = result.filePaths[0];
  const bytes = await fs.readFile(filePath);
  return {
    name: path.basename(filePath),
    path: filePath,
    bytes: new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength),
  };
});

ipcMain.handle('desktop:pick-image-paths', async (_event, request) => {
  const t = await desktopTranslator();
  const allowMultiple = request?.allowMultiple !== false;
  const result = await dialog.showOpenDialog({
    title: t('selectImages'),
    properties: allowMultiple ? ['openFile', 'multiSelections'] : ['openFile'],
    filters: [{ name: t('images'), extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'] }],
  });
  if (result.canceled) return null;
  for (const filePath of result.filePaths) approvedImagePaths.add(path.resolve(filePath));
  return JSON.stringify(result.filePaths.map((filePath) => ({
    name: path.basename(filePath),
    path: filePath,
  })));
});

ipcMain.handle('desktop:read-image-file', async (_event, request) => {
  const filePath = path.resolve(String(request.path || ''));
  if (!approvedImagePaths.has(filePath)) throw new Error('图片路径未经用户选择');
  try {
    const bytes = await fs.readFile(filePath);
    return new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  } finally {
    approvedImagePaths.delete(filePath);
  }
});

ipcMain.handle('desktop:load-sticker-library', async () => {
  const filePath = path.join(app.getPath('userData'), 'sticker-library.json');
  for (const candidate of [filePath, `${filePath}.bak`]) {
    try {
      const raw = await fs.readFile(candidate, 'utf8');
      const parsed = JSON.parse(raw);
      if (isValidStickerLibraryJson(parsed)) return raw;
    } catch {
      // Try the previous complete library generation.
    }
  }
  return null;
});

ipcMain.handle('desktop:save-sticker-library', async (_event, request) => trackSaveTransaction(async () => {
  const raw = String(request.json || '');
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch {
    throw new Error('表情包库格式无效');
  }
  if (!isValidStickerLibraryJson(parsed)) {
    throw new Error('表情包库格式无效');
  }
  await atomicWriteWithBackup(
    path.join(app.getPath('userData'), 'sticker-library.json'),
    Buffer.from(raw, 'utf8'),
    isValidStickerLibraryJson,
  );
  return 'ok';
}, 'sticker-library'));

ipcMain.handle('desktop:load-custom-bubble-library', async () => {
  const filePath = path.join(app.getPath('userData'), 'custom-bubble-library.json');
  for (const candidate of [filePath, `${filePath}.bak`]) {
    try {
      const raw = await fs.readFile(candidate, 'utf8');
      const parsed = JSON.parse(raw);
      if (isValidBubbleLibraryJson(parsed)) return raw;
    } catch {
      // Try previous generation backup.
    }
  }
  return null;
});

ipcMain.handle('desktop:save-custom-bubble-library', async (_event, request) => trackSaveTransaction(async () => {
  const raw = String(request.json || '');
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch {
    throw new Error('自定义气泡库格式无效');
  }
  if (!isValidBubbleLibraryJson(parsed)) {
    throw new Error('自定义气泡库格式无效');
  }
  await atomicWriteWithBackup(
    path.join(app.getPath('userData'), 'custom-bubble-library.json'),
    Buffer.from(raw, 'utf8'),
    isValidBubbleLibraryJson,
  );
  return 'ok';
}, 'custom-bubble-library'));

ipcMain.handle('desktop:load-custom-tail-library', async () => {
  const filePath = path.join(app.getPath('userData'), 'custom-tail-library.json');
  for (const candidate of [filePath, `${filePath}.bak`]) {
    try {
      const raw = await fs.readFile(candidate, 'utf8');
      const parsed = JSON.parse(raw);
      if (isValidTailLibraryJson(parsed)) return raw;
    } catch {
      // Try backup generation.
    }
  }
  return null;
});

ipcMain.handle('desktop:save-custom-tail-library', async (_event, request) => trackSaveTransaction(async () => {
  const raw = String(request.json || '');
  let parsed;
  try {
    parsed = JSON.parse(raw);
  } catch {
    throw new Error('自定义尾巴库格式无效');
  }
  if (!isValidTailLibraryJson(parsed)) {
    throw new Error('自定义尾巴库格式无效');
  }
  await atomicWriteWithBackup(
    path.join(app.getPath('userData'), 'custom-tail-library.json'),
    Buffer.from(raw, 'utf8'),
    isValidTailLibraryJson,
    { isRollback: Boolean(request && request.isRollback) },
  );
  return 'ok';
}, 'custom-tail-library'));

ipcMain.handle('desktop:get-mcp-status', async () => {
  if (!mcpBridge) return JSON.stringify({ enabled: false, running: false });
  return JSON.stringify(mcpBridge.getStatus());
});

ipcMain.handle('desktop:set-mcp-config', async (_event, request = {}) => {
  if (!mcpBridge) return JSON.stringify({ enabled: false, running: false });
  const status = await mcpBridge.setConfig({
    enabled: request.enabled,
    port: request.port,
  });
  return JSON.stringify(status);
});

ipcMain.handle('desktop:get-agent-activity', async (_event, request = {}) => {
  if (!mcpBridge) return JSON.stringify([]);
  const entries = await mcpBridge.getActivities({ limit: request.limit || 200 });
  return JSON.stringify(entries);
});

ipcMain.handle('desktop:clear-agent-activity', async () => {
  if (!mcpBridge) return 'ok';
  await mcpBridge.clearActivities();
  return 'ok';
});

ipcMain.on('desktop:mcp-ready', () => {
  markRendererMcpReady(true);
});

ipcMain.on('desktop:before-close-ack', (_event, message) => {
  const reqId = message && message.id ? String(message.id) : '';
  const settle = closeAckWaiters.get(reqId);
  if (typeof settle === 'function') {
    settle({
      ok: message?.ok === true,
      error: message?.error ? String(message.error) : '',
    });
  }
});

ipcMain.on('desktop:mcp-command-result', (_event, message) => {
  if (!mcpBridge || !message || !message.id) return;
  let parsed = { ok: false, error: '无效的响应载荷' };
  try {
    parsed = typeof message.payloadJson === 'string'
      ? JSON.parse(message.payloadJson)
      : message.payloadJson;
  } catch (error) {
    parsed = { ok: false, error: String(error.message || error) };
  }
  mcpBridge.resolveRendererCommand(message.id, parsed);
});

ipcMain.handle('desktop:list-projects', async () => {
  for (let attempt = 0; attempt < 16; attempt++) {
    const seqBefore = catalogReadSeq;
    const projects = (activeProjectReadSnapshots.size > 0 && Array.isArray(projectCatalogCache))
      ? projectCatalogCache.slice()
      : await readProjectCatalog();
    const seqAfter = catalogReadSeq;
    if (activeProjectReadSnapshots.size > 0) {
      const filtered = projects.filter((p) => !activeProjectReadSnapshots.has(String(p.id || '')));
      for (const snap of activeProjectReadSnapshots.values()) {
        if (snap.catalogEntry) {
          filtered.push({ ...snap.catalogEntry });
        }
      }
      filtered.sort((a, b) => String(b.updatedAt).localeCompare(String(a.updatedAt)));
      return JSON.stringify(filtered);
    }
    if (seqBefore === seqAfter) {
      projects.sort((a, b) => String(b.updatedAt).localeCompare(String(a.updatedAt)));
      return JSON.stringify(projects);
    }
  }
  const fallback = await readProjectCatalog();
  fallback.sort((a, b) => String(b.updatedAt).localeCompare(String(a.updatedAt)));
  return JSON.stringify(fallback);
});

ipcMain.handle('desktop:create-project', async (_event, request) => {
  const now = new Date();
  const project = {
    id: `project-${Date.now()}-${Math.random().toString(16).slice(2)}`,
    name: String(request.name),
    updatedAt: now.toISOString(),
    hasData: false,
    hasThumbnail: false,
  };
  await mutateProjectCatalog((catalog) => [project, ...catalog]);
  return JSON.stringify(project);
});

ipcMain.handle('desktop:load-project-thumbnail', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  const directory = await projectDirectory();
  return readWithProjectSeqLock(
    safeId,
    (snap) => {
      if (!snap.updatesThumbnail) return { handled: false };
      return {
        handled: true,
        value: snap.thumbnail == null
          ? null
          : new Uint8Array(snap.thumbnail.buffer, snap.thumbnail.byteOffset, snap.thumbnail.byteLength),
      };
    },
    async () => {
      const bytes = await readProjectThumbnailDisk(directory, safeId);
      return bytes == null
        ? null
        : new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    },
  );
});

ipcMain.handle('desktop:load-project-data', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  const directory = await projectDirectory();
  return readWithProjectSeqLock(
    safeId,
    (snap) => {
      if (snap.kind !== 'data') return { handled: false };
      if (snap.corruptError) throw snap.corruptError;
      return {
        handled: true,
        value: snap.bytes == null
          ? null
          : new Uint8Array(snap.bytes.buffer, snap.bytes.byteOffset, snap.bytes.byteLength),
      };
    },
    async () => {
      const bytes = await readJsonArtifact(
        safeChildPath(directory, `${safeId}.bcs.json`),
        'bubble-caption-studio',
      );
      return bytes == null
        ? null
        : new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    },
  );
});

ipcMain.handle('desktop:load-project-manifest', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  const directory = await projectDirectory();
  return readWithProjectSeqLock(
    safeId,
    (snap) => {
      if (snap.kind !== 'manifest') return { handled: false };
      if (snap.corruptError) throw snap.corruptError;
      return {
        handled: true,
        value: snap.bytes == null
          ? null
          : new Uint8Array(snap.bytes.buffer, snap.bytes.byteOffset, snap.bytes.byteLength),
      };
    },
    async () => {
      const bytes = await readJsonArtifact(
        safeChildPath(directory, safeId, 'manifest.json'),
        'bubble-caption-studio-manifest',
      );
      return bytes == null
        ? null
        : new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    },
  );
});

ipcMain.handle('desktop:load-project-image', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  const directory = await projectDirectory();
  try {
    const bytes = await fs.readFile(
      safeChildPath(
        directory,
        safeId,
        'images',
        `${storageName(request.pageId)}.bin`,
      ),
    );
    return new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  } catch (error) {
    if (error && error.code === 'ENOENT') return null;
    throw error;
  }
});

ipcMain.handle('desktop:load-project-asset', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  const directory = await projectDirectory();
  try {
    const bytes = await fs.readFile(
      safeChildPath(
        directory,
        safeId,
        'assets',
        `${storageName(request.assetId)}.bin`,
      ),
    );
    return new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  } catch (error) {
    if (error && error.code === 'ENOENT') return null;
    throw error;
  }
});

ipcMain.handle('desktop:delete-project-asset', async (_event, request) => {
  const safeProjectId = requireValidProjectId(request.id);
  const directory = await projectDirectory();
  const safeAssetId = storageName(request.assetId);
  const assetsDir = safeChildPath(directory, safeProjectId, 'assets');
  const target = safeChildPath(assetsDir, `${safeAssetId}.bin`);
  if (HISTORY_VERSION_KEY_RE.test(safeAssetId)) {
    // R3-M02 & R4-M09C: Online history deletion MUST enforce exact parity with
    // startup GC: require non-empty validated primary `history-catalog.bin`,
    // validate optional backup catalog (abort on corrupt), reject non-ENOENT
    // target access errors, and only delete after positive `isHistorySnapshotFile`.
    return queueProjectHistoryOp(safeProjectId, async () => {
      const fileName = `${safeAssetId}.bin`;
      const isMigration = safeAssetId.startsWith('migration-');
      if (isMigration) {
        return 'retained-migration';
      }
      let primaryText;
      try {
        primaryText = await fs.readFile(path.join(assetsDir, 'history-catalog.bin'), 'utf8');
      } catch {
        return 'skipped-missing-primary-catalog';
      }
      let primaryIds = null;
      try {
        primaryIds = parseValidatedHistoryCatalog(JSON.parse(primaryText));
      } catch {
        primaryIds = null;
      }
      if (!primaryIds || primaryIds.size === 0) {
        return 'skipped-invalid-primary-catalog';
      }
      const retained = new Set(primaryIds);
      let backupText = null;
      try {
        backupText = await fs.readFile(path.join(assetsDir, 'history-catalog-backup.bin'), 'utf8');
      } catch (error) {
        if (error && error.code !== 'ENOENT') return 'skipped-unreadable-backup-catalog';
      }
      if (backupText !== null) {
        let backupIds = null;
        try {
          backupIds = parseValidatedHistoryCatalog(JSON.parse(backupText));
        } catch {
          backupIds = null;
        }
        if (!backupIds) return 'skipped-corrupt-backup-catalog';
        for (const item of backupIds) retained.add(item);
      }
      if (retained.has(fileName)) {
        return 'retained';
      }
      // R4-M09C: Validate BOTH primary `target` AND `${target}.bak` independently
      // BEFORE deleting either file (never unlink an unverified `.bak` or half-delete!).
      async function verifyHistoryCandidate(candidatePath) {
        try {
          await fs.access(candidatePath);
        } catch (accessError) {
          if (accessError && accessError.code === 'ENOENT') {
            return 'missing';
          }
          return 'unreadable';
        }
        if (!(await isHistorySnapshotFile(candidatePath))) {
          return 'non-history';
        }
        return 'verified';
      }
      const primaryStatus = await verifyHistoryCandidate(target);
      if (primaryStatus === 'unreadable') return 'skipped-unreadable-target';
      if (primaryStatus === 'non-history') return 'skipped-non-history';
      const backupStatus = await verifyHistoryCandidate(`${target}.bak`);
      if (backupStatus === 'unreadable') return 'skipped-unreadable-target';
      if (backupStatus === 'non-history') return 'skipped-non-history';
      if (primaryStatus === 'verified') {
        await fs.rm(target, { force: true });
      }
      if (backupStatus === 'verified') {
        await fs.rm(`${target}.bak`, { force: true });
      }
      return 'ok';
    });
  }
  await fs.rm(target, { force: true });
  await fs.rm(`${target}.bak`, { force: true });
  return 'ok';
});

ipcMain.handle('desktop:save-project-image', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  return trackSaveTransaction(async () => {
    if (isProjectBlockedForWrite(safeId)) {
      throw deletedProjectWriteError('项目已被删除，已拒绝写入原图');
    }
    const directory = await projectDirectory();
    const imageDirectory = safeChildPath(directory, safeId, 'images');
    const target = safeChildPath(imageDirectory, `${storageName(request.pageId)}.bin`);
    const payload = requestBuffer(request);
    return queueImmutableFileOp(target, async () => {
      if (isProjectBlockedForWrite(safeId)) {
        throw deletedProjectWriteError('项目已被删除，已拒绝写入原图');
      }
      await fs.mkdir(imageDirectory, { recursive: true });
      try {
        const existing = await fs.readFile(target);
        if (existing.equals(payload)) return 'ok';
        throw new Error(`项目原图 ${request.pageId} 不可变内容不一致，已拒绝覆盖`);
      } catch (error) {
        if (error && error.code !== 'ENOENT') throw error;
      }
      await atomicWriteFile(target, payload);
      return 'ok';
    });
  });
});

ipcMain.handle('desktop:save-project-asset', async (_event, request) => {
  const safeProjectId = requireValidProjectId(request.id);
  return trackSaveTransaction(async () => {
    if (isProjectBlockedForWrite(safeProjectId)) {
      throw deletedProjectWriteError('项目已被删除，已拒绝写入素材');
    }
    const directory = await projectDirectory();
    const assetDirectory = safeChildPath(directory, safeProjectId, 'assets');
    const safeAssetId = storageName(request.assetId);
    const lowerAssetId = safeAssetId.toLowerCase();
    const isReservedHistoryKey =
      MUTABLE_HISTORY_CATALOG_KEYS.has(lowerAssetId)
      || HISTORY_VERSION_KEY_RE.test(lowerAssetId);
    if (isReservedHistoryKey && safeAssetId !== lowerAssetId) {
      throw new Error(`项目历史保留键必须使用规范小写名称：${request.assetId}`);
    }
    const target = safeChildPath(assetDirectory, `${safeAssetId}.bin`);
    const payload = requestBuffer(request);
    const writeAsset = async () => {
      await fs.mkdir(assetDirectory, { recursive: true });
      // F09: Only exact whitelisted history catalog keys are mutable.
      if (MUTABLE_HISTORY_CATALOG_KEYS.has(safeAssetId)) {
        let parsed;
        try {
          parsed = JSON.parse(payload.toString('utf8'));
        } catch {
          throw new Error(`历史目录 ${request.assetId} JSON 格式无效`);
        }
        if (!isValidHistoryCatalogJson(parsed)) {
          throw new Error(`历史目录 ${request.assetId} 内容结构无效`);
        }
        await atomicWriteWithBackup(target, payload, isValidHistoryCatalogJson);
      } else if (HISTORY_VERSION_KEY_RE.test(safeAssetId)) {
        // F23: History payload IDs exclude `savedAt`, so retries after a catalog
        // write failure carry a fresh `savedAt` with identical canonical content.
        try {
          const existing = await fs.readFile(target);
          if (existing.equals(payload)) return 'ok';
          if (!sameCanonicalJsonWithoutSavedAt(existing, payload)) {
            throw new Error(`项目历史快照 ${request.assetId} 内容不一致，已拒绝覆盖`);
          }
        } catch (error) {
          if (error && error.code !== 'ENOENT') throw error;
        }
        await atomicWriteFile(target, payload);
      } else {
        // R08 & F09: User sticker/font assets are strictly immutable under normalized key.
        try {
          const existing = await fs.readFile(target);
          if (existing.equals(payload)) return 'ok';
          throw new Error(`项目素材 ${request.assetId} 存储键冲突且内容不一致，已拒绝覆盖`);
        } catch (error) {
          if (error && error.code !== 'ENOENT') throw error;
        }
        await atomicWriteFile(target, payload);
      }
      return 'ok';
    };
    if (isReservedHistoryKey) {
      return queueProjectHistoryOp(safeProjectId, () => queueImmutableFileOp(target, async () => {
        if (isProjectBlockedForWrite(safeProjectId)) {
          throw deletedProjectWriteError('项目已被删除，已拒绝写入素材');
        }
        return writeAsset();
      }));
    }
    return queueImmutableFileOp(target, async () => {
      if (isProjectBlockedForWrite(safeProjectId)) {
        throw deletedProjectWriteError('项目已被删除，已拒绝写入素材');
      }
      return writeAsset();
    });
  });
});

async function updateProjectCatalogAfterSave(directory, request, { coalesceRecentEdits = false } = {}) {
  if (isProjectBlockedForWrite(request.id)) {
    throw deletedProjectWriteError('项目已被删除，已拒绝更新目录');
  }
  const hasNewThumb = typeof request.thumbnailBase64 === 'string' && request.thumbnailBase64.length > 0;
  const clearThumb = request.thumbnailBase64 === '';
  if (hasNewThumb && !isValidNonEmptyBase64(request.thumbnailBase64)) {
    throw new Error('缩略图 Base64 格式无效');
  }
  const thumbTarget = projectThumbnailPath(directory, request.id);
  const thumbBakTarget = `${thumbTarget}.bak`;
  const catalogTarget = path.join(directory, 'catalog.json');
  const catalogBakTarget = `${catalogTarget}.bak`;
  // R16-B7: Make sure any legacy inline catalog thumbnail has been migrated to
  // its own file BEFORE we touch the cover, so a later catalog load can never
  // resurrect an old inline cover over this save's intent (cold-start safe).
  await readProjectCatalog();
  const probeReplaceableMeta = async (targetPath) => {
    try {
      await retryWindowsFs(() => fs.rename(targetPath, targetPath), 3);
    } catch (probeError) {
      if (probeError && probeError.code === 'ENOENT') return;
      throw probeError;
    }
  };
  let previousThumbBytes = null;
  let previousThumbBakBytes = null;
  const newThumbBytes = hasNewThumb ? Buffer.from(request.thumbnailBase64, 'base64') : null;
  if (hasNewThumb || clearThumb) {
    // R17-B7: Heal any unconfirmed cover left by a prior compound rollback
    // failure BEFORE snapshotting `previousThumbBytes` or probing targets.
    await healUnconfirmedThumbnailIfNeeded(directory, request.id);
    try {
      previousThumbBytes = await fs.readFile(thumbTarget);
    } catch (error) {
      if (error && error.code !== 'ENOENT') throw error;
    }
    try {
      previousThumbBakBytes = await fs.readFile(thumbBakTarget);
    } catch (error) {
      if (error && error.code !== 'ENOENT') throw error;
    }
    // R16-B1/B7: Probe cover & catalog replaceability BEFORE mutating cover so
    // a locked catalog/cover never exposes uncommitted cover bytes or dirties `.bak`.
    await probeReplaceableMeta(thumbTarget);
    await probeReplaceableMeta(thumbBakTarget);
    await probeReplaceableMeta(catalogTarget);
    await probeReplaceableMeta(catalogBakTarget);
  }
  let previousCatalogEntry = null;
  let catalogMutated = false;
  const publishCatalogEntry = () => mutateProjectCatalog((catalog) => {
    if (isProjectBlockedForWrite(request.id)) {
      throw deletedProjectWriteError('项目已被删除，已拒绝更新目录');
    }
    const previous = catalog.find((project) => project.id === request.id);
    previousCatalogEntry = previous ? { ...previous } : null;
    if (
      coalesceRecentEdits
      && !hasNewThumb
      && !clearThumb
      && previous
      && catalog[0]?.id === request.id
      && previous.name === String(request.name)
      && previous.hasData === true
      && Date.now() - lastCatalogWriteAt < 5000
    ) {
      return null;
    }
    catalogMutated = true;
    const updated = {
      id: String(request.id),
      name: String(request.name),
      updatedAt: new Date().toISOString(),
      hasData: true,
      hasThumbnail: clearThumb ? false : (hasNewThumb || Boolean(previous?.hasThumbnail)),
      thumbnailVersion: clearThumb
        ? undefined
        : (hasNewThumb ? String(Date.now()) : (previous?.thumbnailVersion || undefined)),
      ...(!hasNewThumb && !clearThumb && typeof previous?.thumbnailBase64 === 'string' && previous.thumbnailBase64.length > 0
        ? { thumbnailBase64: previous.thumbnailBase64 }
        : {}),
    };
    return [updated, ...catalog.filter((project) => project.id !== request.id)];
  });
  const restoreCatalogEntry = async () => {
    if (!catalogMutated) return;
    await mutateProjectCatalog((catalog) => {
      const rest = catalog.filter((project) => project.id !== request.id);
      return previousCatalogEntry ? [previousCatalogEntry, ...rest] : rest;
    }, { syncBackup: true });
  };
  const restoreThumbnail = async () => {
    if (!hasNewThumb && !clearThumb) return;
    // R17-B7: Independently compensate primary `thumbnail.bin` and backup
    // `thumbnail.bin.bak` so a failure on one NEVER skips restoring the other.
    // If either restore is blocked, persist a durable recovery marker so a
    // subsequent successful save (in-process or after reopen) heals disk first
    // and never rotates an unconfirmed failed cover into `thumbnail.bin.bak`.
    const thumbErrors = [];
    let primaryFailed = false;
    let bakFailed = false;
    try {
      let current = null;
      try {
        current = await fs.readFile(thumbTarget);
      } catch (error) {
        if (error && error.code !== 'ENOENT') throw error;
      }
      if (previousThumbBytes !== null) {
        if (current === null || !current.equals(previousThumbBytes)) {
          await fs.mkdir(path.dirname(thumbTarget), { recursive: true });
          await atomicWriteFile(thumbTarget, previousThumbBytes);
        }
      } else if (current !== null) {
        await retryWindowsFs(() => fs.rm(thumbTarget, { force: true }));
      }
    } catch (error) {
      primaryFailed = true;
      thumbErrors.push(`主封面 '${thumbTarget}'：${error?.message || error}`);
    }
    try {
      let currentBak = null;
      try {
        currentBak = await fs.readFile(thumbBakTarget);
      } catch (error) {
        if (error && error.code !== 'ENOENT') throw error;
      }
      if (previousThumbBakBytes !== null) {
        if (currentBak === null || !currentBak.equals(previousThumbBakBytes)) {
          await fs.mkdir(path.dirname(thumbBakTarget), { recursive: true });
          await atomicWriteFile(thumbBakTarget, previousThumbBakBytes);
        }
      } else if (currentBak !== null) {
        await retryWindowsFs(() => fs.rm(thumbBakTarget, { force: true }));
      }
    } catch (error) {
      bakFailed = true;
      thumbErrors.push(`封面备份 '${thumbBakTarget}'：${error?.message || error}`);
    }
    if (primaryFailed || bakFailed) {
      try {
        await writeThumbnailRecovery(directory, request.id, {
          unconfirmedSha256: newThumbBytes ? sha256Hex(newThumbBytes) : null,
          unconfirmedCleared: clearThumb,
          confirmedPrimary: previousThumbBytes,
          confirmedBackup: previousThumbBakBytes,
        });
      } catch (recError) {
        thumbErrors.push(`恢复标记：${recError?.message || recError}`);
      }
      throw new Error(thumbErrors.join('; '));
    }
  };
  // R15-B2: Every compensation step runs independently and is NEVER swallowed;
  // failures are aggregated into the reported error.
  const compensateAll = async () => {
    const errors = [];
    try {
      await restoreCatalogEntry();
    } catch (error) {
      errors.push(`目录 catalog.json：${error?.message || error}`);
    }
    try {
      await restoreThumbnail();
    } catch (error) {
      errors.push(`缩略图：${error?.message || error}`);
    }
    return errors;
  };
  const failWithCompensation = async (cause) => {
    const errors = await compensateAll();
    if (errors.length > 0) {
      throw new Error(`${cause?.message || cause}（补偿回滚异常：${errors.join('; ')}）`);
    }
    throw cause;
  };
  // Thumbnail first (atomic file-level), catalog last: a locked cover leaves the
  // catalog untouched, and a locked catalog restores the prior cover.
  try {
    if (hasNewThumb) {
      await writeProjectThumbnailFile(directory, request.id, request.thumbnailBase64);
    } else if (clearThumb) {
      // L9-02 & R15-B7: Explicit empty thumbnail clears the stale cover; a real
      // delete failure is reported instead of pretending success.
      await retryWindowsFs(() => fs.rm(thumbTarget, { force: true }));
      await retryWindowsFs(() => fs.rm(`${thumbTarget}.bak`, { force: true }));
      await retryWindowsFs(() => fs.rm(projectThumbnailRecoveryPath(directory, request.id), { force: true }));
    }
  } catch (thumbErr) {
    await failWithCompensation(thumbErr);
  }
  try {
    await publishCatalogEntry();
  } catch (catalogErr) {
    // A failed catalog commit leaves the prior catalog generation intact
    // (atomicWriteWithBackup rolls back), so only the cover needs compensation.
    catalogMutated = false;
    await failWithCompensation(catalogErr);
  }
  return async () => {
    const errors = await compensateAll();
    if (errors.length > 0) {
      throw new Error(`补偿回滚异常：${errors.join('; ')}`);
    }
  };
}

async function inspectProjectMaxRevisionDisk(directory, safeId) {
  const candidates = [
    { file: safeChildPath(directory, `${safeId}.edits.json`), format: 'bubble-caption-studio-edits' },
    { file: safeChildPath(directory, `${safeId}.edits.json.bak`), format: 'bubble-caption-studio-edits' },
    { file: safeChildPath(directory, safeId, 'manifest.json'), format: 'bubble-caption-studio-manifest' },
    { file: safeChildPath(directory, safeId, 'manifest.json.bak'), format: 'bubble-caption-studio-manifest' },
    { file: safeChildPath(directory, `${safeId}.bcs.json`), format: 'bubble-caption-studio' },
    { file: safeChildPath(directory, `${safeId}.bcs.json.bak`), format: 'bubble-caption-studio' },
  ];
  let maxRevision = null;
  for (const { file, format } of candidates) {
    let bytes;
    try {
      bytes = await fs.readFile(file);
    } catch (error) {
      if (error && error.code === 'ENOENT') continue;
      throw new Error(`IO_ERROR: 检查工程代际失败，文件不可读取：${file} · ${error.message}`);
    }
    try {
      const parsed = JSON.parse(bytes.toString('utf8'));
      if (
        isValidProjectArtifactJson(parsed, format)
        && typeof parsed.revision === 'number'
        && Number.isInteger(parsed.revision)
        && parsed.revision >= 0
      ) {
        if (maxRevision === null || parsed.revision > maxRevision) {
          maxRevision = parsed.revision;
        }
      }
    } catch {
      // Confirmed format/JSON corruption is safe to skip; I/O errors already threw above.
    }
  }
  return maxRevision;
}

async function withProjectReadSnapshot(
  directory,
  safeId,
  { kind, targetFile, expectedFormat, updatesThumbnail },
  action,
) {
  // Ensure any legacy inline catalog thumbnail is migrated before snapshotting.
  const catalogBefore = await readProjectCatalog();
  const prevRow = catalogBefore.find((project) => project.id === safeId);
  let bytes = null;
  let corruptError = null;
  try {
    bytes = await readJsonArtifact(targetFile, expectedFormat);
  } catch (error) {
    if (error && String(error.message || '').startsWith('CORRUPT_ARTIFACT:')) {
      corruptError = error;
    } else {
      throw error;
    }
  }
  const maxRevision = await inspectProjectMaxRevisionDisk(directory, safeId);
  let thumbnail = null;
  if (updatesThumbnail) {
    thumbnail = await readProjectThumbnailDisk(directory, safeId);
  }
  projectReadSeq.set(safeId, (projectReadSeq.get(safeId) || 0) + 1);
  catalogReadSeq += 1;
  activeProjectReadSnapshots.set(safeId, {
    id: safeId,
    kind,
    bytes,
    corruptError,
    maxRevision,
    updatesThumbnail,
    thumbnail,
    catalogEntry: prevRow ? { ...prevRow } : null,
  });
  try {
    return await action();
  } finally {
    activeProjectReadSnapshots.delete(safeId);
    projectReadSeq.set(safeId, (projectReadSeq.get(safeId) || 0) + 1);
    catalogReadSeq += 1;
  }
}

ipcMain.handle('desktop:save-project-manifest', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  return queuePathWrite(`project-op:${safeId}`, () => trackSaveTransaction(async () => {
    if (isProjectBlockedForWrite(safeId)) {
      throw deletedProjectWriteError('项目已被删除，已拒绝保存工程主数据');
    }
    const directory = await projectDirectory();
    const projectPath = safeChildPath(directory, safeId);
    const targetFile = safeChildPath(projectPath, 'manifest.json');
    const updatesThumbnail = typeof request.thumbnailBase64 === 'string';
    return withProjectReadSnapshot(
      directory,
      safeId,
      {
        kind: 'manifest',
        targetFile,
        expectedFormat: 'bubble-caption-studio-manifest',
        updatesThumbnail,
      },
      async () => {
        await fs.mkdir(projectPath, { recursive: true });
        let rollbackCatalog = null;
        await atomicWriteWithBackup(
          targetFile,
          requestBuffer(request),
          (parsed) => isValidProjectArtifactJson(parsed, 'bubble-caption-studio-manifest'),
          {
            onPrimaryCommitted: async () => {
              rollbackCatalog = await updateProjectCatalogAfterSave(directory, request);
            },
            onBackupFailed: async () => {
              if (rollbackCatalog) await rollbackCatalog();
            },
          },
        );
        return 'ok';
      },
    );
  }, `project:${safeId}`));
});

ipcMain.handle('desktop:save-project-data', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  return queuePathWrite(`project-op:${safeId}`, () => trackSaveTransaction(async () => {
    if (isProjectBlockedForWrite(safeId)) {
      throw deletedProjectWriteError('项目已被删除，已拒绝保存工程数据');
    }
    const directory = await projectDirectory();
    const targetFile = safeChildPath(directory, `${safeId}.bcs.json`);
    const updatesThumbnail = typeof request.thumbnailBase64 === 'string';
    return withProjectReadSnapshot(
      directory,
      safeId,
      {
        kind: 'data',
        targetFile,
        expectedFormat: 'bubble-caption-studio',
        updatesThumbnail,
      },
      async () => {
        let rollbackCatalog = null;
        await atomicWriteWithBackup(
          targetFile,
          requestBuffer(request),
          (parsed) => isValidProjectArtifactJson(parsed, 'bubble-caption-studio'),
          {
            onPrimaryCommitted: async () => {
              rollbackCatalog = await updateProjectCatalogAfterSave(directory, request);
            },
            onBackupFailed: async () => {
              if (rollbackCatalog) await rollbackCatalog();
            },
          },
        );
        return 'ok';
      },
    );
  }, `project:${safeId}`));
});

ipcMain.handle('desktop:load-project-edits', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  const directory = await projectDirectory();
  return readWithProjectSeqLock(
    safeId,
    (snap) => {
      if (snap.kind !== 'edits') return { handled: false };
      if (snap.corruptError) throw snap.corruptError;
      return {
        handled: true,
        value: snap.bytes == null
          ? null
          : new Uint8Array(snap.bytes.buffer, snap.bytes.byteOffset, snap.bytes.byteLength),
      };
    },
    async () => {
      const bytes = await readJsonArtifact(
        safeChildPath(directory, `${safeId}.edits.json`),
        'bubble-caption-studio-edits',
      );
      return bytes == null
        ? null
        : new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    },
  );
});

// H9-03: Inspect ALL surviving primary & backup project artifacts (edits,
// manifest, packed) independently so history recovery computes a strictly newer
// persistence generation above BOTH primary and `.bak` revisions, and ABORTS
// immediately on genuine non-ENOENT I/O errors instead of swallowing read locks!
ipcMain.handle('desktop:inspect-project-max-revision', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  const directory = await projectDirectory();
  return readWithProjectSeqLock(
    safeId,
    (snap) => ({ handled: true, value: snap.maxRevision }),
    () => inspectProjectMaxRevisionDisk(directory, safeId),
  );
});

ipcMain.handle('desktop:save-project-edits', async (_event, request) => {
  const safeId = requireValidProjectId(request.id);
  return queuePathWrite(`project-op:${safeId}`, () => trackSaveTransaction(async () => {
    if (isProjectBlockedForWrite(safeId)) {
      throw deletedProjectWriteError('项目已被删除，已拒绝保存编辑层');
    }
    const directory = await projectDirectory();
    const targetFile = safeChildPath(directory, `${safeId}.edits.json`);
    const updatesThumbnail = typeof request.thumbnailBase64 === 'string';
    return withProjectReadSnapshot(
      directory,
      safeId,
      {
        kind: 'edits',
        targetFile,
        expectedFormat: 'bubble-caption-studio-edits',
        updatesThumbnail,
      },
      async () => {
        let rollbackCatalog = null;
        await atomicWriteWithBackup(
          targetFile,
          requestBuffer(request),
          (parsed) => isValidProjectArtifactJson(parsed, 'bubble-caption-studio-edits'),
          {
            onPrimaryCommitted: async () => {
              rollbackCatalog = await updateProjectCatalogAfterSave(directory, request, { coalesceRecentEdits: true });
            },
            onBackupFailed: async () => {
              if (rollbackCatalog) await rollbackCatalog();
            },
          },
        );
        return 'ok';
      },
    );
  }, `project:${safeId}`));
});

ipcMain.handle('desktop:delete-project', async (_event, request) => {
  const projectId = requireValidProjectId(request.id);
  return trackSaveTransaction(async () => {
  inFlightDeleteIds.add(projectId);
  let catalogAttempted = false;
  let backupSynced = false;
  let primaryDropped = false;
  let directory = null;
  try {
    // M6-02: Acquire directory INSIDE try/finally so any failure always clears
    // `inFlightDeleteIds` without leaking permanent write-block state.
    directory = await projectDirectory();
    // H-03, R3-M12 & R4-M09B: Two-phase delete commit!
    // Phase 1: write `prepared` tombstone (crash before catalog commit will
    // abort cleanly on startup without deleting project files).
    await updatePendingDeletes(
      directory,
      (existing) => upsertPendingDeleteEntry(existing, projectId, 'prepared'),
    );
    catalogAttempted = true;
    try {
      await mutateProjectCatalog(
        (catalog) => catalog.filter((project) => project.id !== projectId),
        { syncBackup: true },
      );
      primaryDropped = true;
      backupSynced = true;
    } catch (catalogError) {
      // Check whether primary `catalog.json` already dropped `projectId`
      // (e.g., `.bak` sync failed after primary rename succeeded).
      let primaryStillHasProject = false;
      try {
        const parsed = JSON.parse(await fs.readFile(path.join(directory, 'catalog.json'), 'utf8'));
        if (isValidProjectCatalogJson(parsed)) {
          primaryStillHasProject = parsed.some((entry) => String(entry.id || '') === projectId);
          primaryDropped = !primaryStillHasProject;
        }
      } catch {
        primaryDropped = false;
      }
      if (!primaryDropped) {
        if (primaryStillHasProject) {
          await updatePendingDeletes(
            directory,
            (existing) => existing.filter((entry) => entry.id !== projectId),
          ).catch(() => {});
        }
        throw catalogError;
      }
      // Primary ALREADY dropped `projectId`: proceed to committed phase and
      // retain `needsBackupSync: true` tombstone until `.bak` syncs cleanly!
      backupSynced = false;
    }
    // Phase 2: Primary catalog dropped `projectId` -> commit point is irreversible!
    // Never throw back to the frontend after this point (M6-02): even if upgrading
    // the tombstone to `committed` fails transiently, `prepared` remains on disk
    // and startup recovery sees primary dropped `projectId` and finishes cleanup.
    deletedProjectIds.add(projectId);
    unresolvedDiskWriteErrors.delete(`project:${projectId}`);
    await updatePendingDeletes(
      directory,
      (existing) => upsertPendingDeleteEntry(
        existing,
        projectId,
        'committed',
        { needsBackupSync: !backupSynced },
      ),
    ).catch(() => {});
    const deferred = await removeProjectTargetsBestEffort(directory, projectId, { retries: 4 });
    if (deferred.length === 0 && backupSynced) {
      await updatePendingDeletes(
        directory,
        (existing) => existing.filter((entry) => entry.id !== projectId),
      ).catch(() => {});
    } else if (deferred.length > 0 && backupSynced) {
      const cleanupTimer = setTimeout(() => {
        void (async () => {
          const remaining = await removeProjectTargetsBestEffort(directory, projectId, { retries: 6 });
          if (remaining.length === 0) {
            await updatePendingDeletes(
              directory,
              (existing) => existing.filter((entry) => entry.id !== projectId),
            ).catch(() => {});
          }
        })();
      }, 1500);
      if (typeof cleanupTimer.unref === 'function') cleanupTimer.unref();
    }
    return 'ok';
  } catch (error) {
    if (!catalogAttempted && directory) {
      await updatePendingDeletes(
        directory,
        (existing) => existing.filter((entry) => entry.id !== projectId),
      ).catch(() => {});
    }
    throw error;
  } finally {
    inFlightDeleteIds.delete(projectId);
  }
  });
});

ipcMain.handle('desktop:get-settings', async () => JSON.stringify(await readSettings()));

ipcMain.handle('desktop:save-settings', async (_event, request) => trackSaveTransaction(() => queueSettingsOp(async () => {
  const existing = await readSettings();
  let incoming;
  try {
    const parsed = JSON.parse(String(request.json || '{}'));
    if (!isValidSettingsJson(parsed)) {
      throw new Error('无效的设置 JSON');
    }
    incoming = parsed;
  } catch {
    throw new Error('无效的设置 JSON');
  }
  const merged = {
    ...incoming,
    ...(existing.mcpEnabled !== undefined && incoming.mcpEnabled === undefined
      ? { mcpEnabled: existing.mcpEnabled }
      : {}),
    ...(existing.mcpPort !== undefined && incoming.mcpPort === undefined
      ? { mcpPort: existing.mcpPort }
      : {}),
  };
  if (merged.exportDirectory && path.isAbsolute(merged.exportDirectory)) {
    authorizeExportDirectory(merged.exportDirectory);
  }
  await atomicWriteWithBackup(
    path.join(app.getPath('userData'), 'settings.json'),
    Buffer.from(JSON.stringify(merged, null, 2), 'utf8'),
    isValidSettingsJson,
  );
  return 'ok';
})));

ipcMain.handle('desktop:choose-export-directory', async () => {
  const t = await desktopTranslator();
  const result = await dialog.showOpenDialog({
    title: t('chooseDefaultFolder'),
    properties: ['openDirectory', 'createDirectory'],
  });
  if (result.canceled || !result.filePaths[0]) return null;
  authorizeExportDirectory(result.filePaths[0]);
  return result.filePaths[0];
});

function safeExportTarget(directory, fileName) {
  if (!directory || !path.isAbsolute(directory)) throw new Error('导出目录无效');
  const safeName = sanitizeFileName(fileName, '');
  if (!safeName) throw new Error(`无效的导出文件名：${fileName}`);
  if (!/\.png$/i.test(safeName)) {
    throw new Error(`导出图片文件名必须以 .png 结尾：${fileName}`);
  }
  return safeChildPath(directory, safeName);
}

ipcMain.handle('desktop:choose-image-export-directory', async (_event, request = {}) => {
  const settings = await readSettings();
  const t = await desktopTranslator(settings);
  const configured = settings.exportDirectory && path.isAbsolute(settings.exportDirectory)
    ? settings.exportDirectory
    : null;
  if (configured && settings.askExportLocation === false) {
    await fs.mkdir(configured, { recursive: true });
    authorizeExportDirectory(configured);
    return configured;
  }
  const initialDirectory = request.initialDirectory && path.isAbsolute(request.initialDirectory)
    ? request.initialDirectory
    : configured;
  const result = await dialog.showOpenDialog({
    title: t('chooseExportFolder'),
    defaultPath: initialDirectory || undefined,
    properties: ['openDirectory', 'createDirectory'],
  });
  if (result.canceled || !result.filePaths[0]) return null;
  authorizeExportDirectory(result.filePaths[0]);
  return result.filePaths[0];
});

ipcMain.handle('desktop:export-image-exists', async (_event, request) => {
  try {
    if (!(await isApprovedExportDirectory(request.directory))) return false;
    await fs.access(safeExportTarget(request.directory, request.fileName));
    return true;
  } catch {
    return false;
  }
});

ipcMain.handle('desktop:write-export-image', async (_event, request) => {
  if (!(await isApprovedExportDirectory(request.directory))) {
    throw new Error('目标导出目录未经授权，请重新选择导出文件夹');
  }
  const target = safeExportTarget(request.directory, request.fileName);
  await fs.mkdir(path.dirname(target), { recursive: true });
  if (!request.overwrite) {
    try {
      await fs.writeFile(target, requestBuffer(request), { flag: 'wx' });
      return target;
    } catch (error) {
      if (error.code === 'EEXIST') throw new Error('目标图片已存在');
      throw error;
    }
  }
  await atomicWriteFile(target, requestBuffer(request));
  return target;
});

ipcMain.handle('desktop:check-for-updates', async () => {
  if (!installUpdateSupported) {
    return JSON.stringify(await checkExternalRelease());
  }
  if (!autoUpdater) return JSON.stringify(updateState);
  setUpdateState({ state: 'checking', message: '', progress: 0 });
  try {
    await autoUpdater.checkForUpdates();
  } catch (error) {
    setUpdateState({ state: 'error', message: String(error.message || error) });
  }
  return JSON.stringify(updateState);
});

ipcMain.handle('desktop:get-update-status', () => JSON.stringify(updateState));

ipcMain.handle('desktop:download-update', () => {
  if (!installUpdateSupported || !autoUpdater || updateState.state !== 'available') {
    return JSON.stringify(updateState);
  }
  setUpdateState({ state: 'downloading', message: '', progress: 0 });
  void autoUpdater.downloadUpdate().catch((error) => {
    setUpdateState({ state: 'error', message: String(error?.message || error) });
  });
  return JSON.stringify(updateState);
});

ipcMain.handle('desktop:install-update', () => {
  if (autoUpdater && updateState.state === 'downloaded') {
    setImmediate(() => autoUpdater.quitAndInstall(false, true));
    return 'ok';
  }
  void shell.openExternal(releasePageUrl);
  return 'external';
});

ipcMain.handle('desktop:open-update-page', () => {
  void shell.openExternal(updateState.releaseUrl || releasePageUrl);
  return 'ok';
});

const hasSingleInstanceLock = app.requestSingleInstanceLock();
if (!hasSingleInstanceLock) {
  app.quit();
} else {
  app.on('second-instance', () => {
    if (mainWindow && !mainWindow.isDestroyed()) {
      if (mainWindow.isMinimized()) mainWindow.restore();
      mainWindow.focus();
    }
  });

  app.whenReady().then(async () => {
    configureAutoUpdater();
    mcpBridge = createMcpBridge({
      userDataDir: app.getPath('userData'),
      appVersion: app.getVersion(),
      sourceDir: __dirname,
      waitForRendererReady: waitForRendererMcpReady,
      dispatchToRenderer: (payload) => {
        const target = mainWindow && !mainWindow.isDestroyed()
          ? mainWindow
          : BrowserWindow.getAllWindows().find((w) => !w.isDestroyed());
        if (!target || target.webContents.isDestroyed()) return false;
        target.webContents.send('desktop:mcp-command', payload);
        return true;
      },
      onActivityUpdate: (entry) => {
        for (const win of BrowserWindow.getAllWindows()) {
          if (!win.isDestroyed() && !win.webContents.isDestroyed()) {
            win.webContents.send('desktop:mcp-activity', entry);
          }
        }
      },
      onStatusUpdate: (status) => {
        for (const win of BrowserWindow.getAllWindows()) {
          if (!win.isDestroyed() && !win.webContents.isDestroyed()) {
            win.webContents.send('desktop:mcp-status', status);
          }
        }
      },
      readSettings,
      authorizeExportDirectory,
      saveSettings: async (nextSettings) => queueSettingsOp(async () => {
        const existing = await readSettings();
        const merged = { ...existing, ...nextSettings };
        await atomicWriteWithBackup(
          path.join(app.getPath('userData'), 'settings.json'),
          Buffer.from(JSON.stringify(merged, null, 2), 'utf8'),
          isValidSettingsJson,
        );
      }),
    });
    // H6-02: Settle pending delete tombstones BEFORE opening the UI window so
    // a crashed delete recovery can never race with reopening a project!
    try {
      await recoverPendingDeletes(await projectDirectory());
    } catch {
      // Best-effort; full housekeeping retries below.
    }
    void mcpBridge.start();
    void createWindow();
    setTimeout(() => { void runStartupStorageHousekeeping(); }, 4000);
    app.on('activate', () => {
      if (BrowserWindow.getAllWindows().length === 0) void createWindow();
    });
  });

  app.on('before-quit', (event) => {
    if (isQuitting) return;
    const openWindows = BrowserWindow.getAllWindows().filter((w) => !w.isDestroyed());
    if (openWindows.length > 0) {
      // F13: Let each window run its save-flush close handshake first.
      event.preventDefault();
      quitAfterWindowClose = true;
      for (const win of openWindows) {
        win.close();
      }
      return;
    }
    isQuitting = true;
    event.preventDefault();
    const stopBridge = mcpBridge ? mcpBridge.stop().catch(() => {}) : Promise.resolve();
    Promise.allSettled([stopBridge, waitForPendingDiskWrites(5000)]).finally(() => {
      app.quit();
    });
  });

  app.on('window-all-closed', () => {
    if (process.platform !== 'darwin' || quitAfterWindowClose) {
      app.quit();
    }
  });
}
