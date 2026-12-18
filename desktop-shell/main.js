const { app, BrowserWindow, dialog, ipcMain, shell } = require('electron');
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
const approvedImagePaths = new Set();
const approvedExportDirs = new Set();
const deletedProjectIds = new Set();
let settingsWriteQueue = Promise.resolve();

function queueSettingsOp(task) {
  const run = settingsWriteQueue.then(task, task);
  settingsWriteQueue = run.then(() => {}, () => {});
  return run;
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
  const run = catalogMutationQueue.then(task, task);
  catalogMutationQueue = run.then(() => {}, () => {});
  return run;
}

function projectThumbnailPath(directory, projectId) {
  return safeChildPath(directory, storageName(projectId), 'thumbnail.bin');
}

async function writeProjectThumbnailFile(directory, projectId, thumbnailBase64) {
  if (typeof thumbnailBase64 !== 'string' || thumbnailBase64.length === 0) return false;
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
      try {
        await writeProjectThumbnailFile(directory, next.id, item.thumbnailBase64);
        next.hasThumbnail = true;
        next.thumbnailVersion = next.thumbnailVersion || String(Date.now());
        migrated = true;
      } catch {
        // Keep inline thumbnail intact if migration fails so no thumbnail is lost.
        next.thumbnailBase64 = item.thumbnailBase64;
      }
    }
    cleaned.push(next);
  }
  if (migrated) {
    const catalogPath = path.join(directory, 'catalog.json');
    await atomicWriteWithBackup(catalogPath, Buffer.from(JSON.stringify(cleaned), 'utf8'));
    lastCatalogWriteAt = Date.now();
  }
  return cleaned;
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
    const catalogPath = path.join(directory, 'catalog.json');
    let failed = null;
    for (const candidate of [catalogPath, `${catalogPath}.bak`]) {
      try {
        const parsed = JSON.parse(await fs.readFile(candidate, 'utf8'));
        if (!Array.isArray(parsed)) throw new Error('项目目录不是有效列表');
        const cleaned = await migrateInlineThumbnailsIfNeeded(directory, parsed);
        projectCatalogCache = cleaned;
        return cleaned;
      } catch (error) {
        if (error.code !== 'ENOENT') failed = error;
      }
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

async function mutateProjectCatalog(updater) {
  return queueCatalogOp(async () => {
    const current = await readProjectCatalogUnlocked();
    const next = await updater(current);
    if (next === null || next === undefined) return current;
    const snapshot = Array.isArray(next) ? next.slice() : [];
    const directory = await projectDirectory();
    await atomicWriteWithBackup(
      path.join(directory, 'catalog.json'),
      Buffer.from(JSON.stringify(snapshot), 'utf8'),
    );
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
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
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

async function runStartupStorageHousekeeping() {
  try {
    const directory = await projectDirectory();
    const now = Date.now();
    await cleanStaleTempFilesInDir(app.getPath('userData'), now);
    await cleanStaleTempFilesInDir(directory, now);
    const rootEntries = await fs.readdir(directory, { withFileTypes: true });
    for (const entry of rootEntries) {
      if (entry.isDirectory()) {
        const projDir = path.join(directory, entry.name);
        await cleanStaleTempFilesInDir(projDir, now);
        const assetsDir = path.join(projDir, 'assets');
        await cleanStaleTempFilesInDir(assetsDir, now);
        await cleanStaleTempFilesInDir(path.join(projDir, 'images'), now);
        try {
          const assetEntries = await fs.readdir(assetsDir, { withFileTypes: true });
          const historyFiles = assetEntries
            .filter((e) => e.isFile() && /^history-version-.+\.bin$/.test(e.name))
            .map((e) => e.name);
          if (historyFiles.length <= 20) continue;
          const keep = new Set();
          for (const catName of ['history-catalog.bin', 'history-catalog-backup.bin']) {
            try {
              const raw = JSON.parse(await fs.readFile(path.join(assetsDir, catName), 'utf8'));
              if (raw && Array.isArray(raw.versions)) {
                for (const v of raw.versions) {
                  if (v && typeof v.id === 'string' && v.id) {
                    const cleanId = storageName(v.id);
                    const fileName = cleanId.startsWith('version-')
                      ? `history-${cleanId}.bin`
                      : `history-version-${cleanId}.bin`;
                    keep.add(fileName);
                  }
                }
              }
            } catch {
              // Missing or unreadable catalog; skip deleting unless at least one catalog parsed.
            }
          }
          if (keep.size === 0) continue;
          // Defensive invariant: if valid catalog entries do not intersect any
          // on-disk history file at all, abort cleanup rather than wiping history.
          const hasIntersection = historyFiles.some((fileName) => keep.has(fileName));
          if (!hasIntersection) continue;
          for (const fileName of historyFiles) {
            if (!keep.has(fileName)) {
              await fs.rm(path.join(assetsDir, fileName), { force: true }).catch(() => {});
            }
          }
        } catch {
          // No assets folder for this project.
        }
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

async function waitForPendingDiskWrites(timeoutMs = 5000) {
  const pending = [catalogMutationQueue, settingsWriteQueue, ...pathWriteQueues.values()];
  if (pending.length === 0) return;
  await Promise.race([
    Promise.allSettled(pending),
    new Promise((resolve) => setTimeout(resolve, timeoutMs)),
  ]);
}

async function atomicWriteWithBackup(filePath, bytes) {
  return queuePathWrite(filePath, async () => {
    atomicWriteSeq = (atomicWriteSeq + 1) % 1000000;
    const temporaryPath = `${filePath}.tmp-${process.pid}-${Date.now()}-${atomicWriteSeq}`;
    try {
      await fs.writeFile(temporaryPath, bytes);
      try {
        await retryWindowsFs(() => fs.copyFile(filePath, `${filePath}.bak`));
      } catch (error) {
        if (error.code !== 'ENOENT') throw error;
      }
      await retryWindowsFs(() => fs.rename(temporaryPath, filePath));
    } catch (error) {
      await fs.rm(temporaryPath, { force: true }).catch(() => {});
      throw error;
    }
  });
}

async function readJsonArtifact(filePath, expectedFormat) {
  let failed = null;
  for (const candidate of [filePath, `${filePath}.bak`]) {
    try {
      const bytes = await fs.readFile(candidate);
      const parsed = JSON.parse(bytes.toString('utf8'));
      if (parsed && parsed.format === expectedFormat) return bytes;
      throw new Error(`项目数据格式无效：${expectedFormat}`);
    } catch (error) {
      if (error.code !== 'ENOENT') failed = error;
      // Fall through to the previous complete generation.
    }
  }
  if (failed) {
    throw new Error(`项目主数据及备份均不可读取，原数据未覆盖：${filePath} · ${failed.message}`);
  }
  return null;
}

function storageName(value) {
  const cleaned = String(value || '')
    .replace(/[^A-Za-z0-9_.-]/g, '_')
    .replace(/[. ]+$/g, '');
  if (
    !cleaned
    || cleaned === '.'
    || cleaned === '..'
    || cleaned.includes('..')
    || /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)/i.test(cleaned)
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
    if (mcpBridge && typeof mcpBridge.rejectAllPending === 'function') {
      mcpBridge.rejectAllPending('桌面端渲染进程异常重启，MCP 指令已取消');
    }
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
    await fs.writeFile(filePath, requestBuffer(request));
    return filePath;
  }
  const result = await dialog.showSaveDialog({
    title: request.title || t('saveFile'),
    defaultPath: directory ? path.join(directory, safeName) : safeName,
    filters,
  });
  if (result.canceled || !result.filePath) return null;
  await fs.writeFile(result.filePath, requestBuffer(request));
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
      if (parsed && parsed.format === 'langbai-sticker-library') return raw;
    } catch {
      // Try the previous complete library generation.
    }
  }
  return null;
});

function hasExpectedJsonFormat(raw, expectedFormat) {
  const head = raw.slice(0, 512);
  if (head.includes(`"format":"${expectedFormat}"`) || head.includes(`"format": "${expectedFormat}"`)) {
    const trimmedEnd = raw.trimEnd();
    return trimmedEnd.endsWith('}');
  }
  const parsed = JSON.parse(raw);
  return Boolean(parsed && parsed.format === expectedFormat);
}

function hasValidParsedJsonFormat(raw, expectedFormat) {
  const parsed = JSON.parse(raw);
  return Boolean(parsed && parsed.format === expectedFormat);
}

ipcMain.handle('desktop:save-sticker-library', async (_event, request) => {
  const raw = String(request.json || '');
  if (!hasExpectedJsonFormat(raw, 'langbai-sticker-library')) {
    throw new Error('表情包库格式无效');
  }
  await atomicWriteWithBackup(
    path.join(app.getPath('userData'), 'sticker-library.json'),
    Buffer.from(raw, 'utf8'),
  );
  return 'ok';
});

ipcMain.handle('desktop:load-custom-bubble-library', async () => {
  const filePath = path.join(app.getPath('userData'), 'custom-bubble-library.json');
  for (const candidate of [filePath, `${filePath}.bak`]) {
    try {
      const raw = await fs.readFile(candidate, 'utf8');
      if (hasValidParsedJsonFormat(raw, 'langbai-custom-bubble-library')) return raw;
    } catch {
      // Try previous generation backup.
    }
  }
  return null;
});

ipcMain.handle('desktop:save-custom-bubble-library', async (_event, request) => {
  const raw = String(request.json || '');
  if (!hasExpectedJsonFormat(raw, 'langbai-custom-bubble-library')) {
    throw new Error('自定义气泡库格式无效');
  }
  await atomicWriteWithBackup(
    path.join(app.getPath('userData'), 'custom-bubble-library.json'),
    Buffer.from(raw, 'utf8'),
  );
  return 'ok';
});

ipcMain.handle('desktop:load-custom-tail-library', async () => {
  const filePath = path.join(app.getPath('userData'), 'custom-tail-library.json');
  for (const candidate of [filePath, `${filePath}.bak`]) {
    try {
      const raw = await fs.readFile(candidate, 'utf8');
      if (hasValidParsedJsonFormat(raw, 'langbai-custom-tail-library')) return raw;
    } catch {
      // Try backup generation.
    }
  }
  return null;
});

ipcMain.handle('desktop:save-custom-tail-library', async (_event, request) => {
  const raw = String(request.json || '');
  if (!hasExpectedJsonFormat(raw, 'langbai-custom-tail-library')) {
    throw new Error('自定义尾巴库格式无效');
  }
  await atomicWriteWithBackup(
    path.join(app.getPath('userData'), 'custom-tail-library.json'),
    Buffer.from(raw, 'utf8'),
  );
  return 'ok';
});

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
  const projects = await readProjectCatalog();
  projects.sort((a, b) => String(b.updatedAt).localeCompare(String(a.updatedAt)));
  return JSON.stringify(projects);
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
  const directory = await projectDirectory();
  try {
    const bytes = await fs.readFile(projectThumbnailPath(directory, request.id));
    return new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  } catch (error) {
    if (error && error.code === 'ENOENT') return null;
    throw error;
  }
});

ipcMain.handle('desktop:load-project-data', async (_event, request) => {
  const directory = await projectDirectory();
  const safeId = storageName(request.id);
  const bytes = await readJsonArtifact(
    safeChildPath(directory, `${safeId}.bcs.json`),
    'bubble-caption-studio',
  );
  return bytes == null
    ? null
    : new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
});

ipcMain.handle('desktop:load-project-manifest', async (_event, request) => {
  const directory = await projectDirectory();
  const safeId = storageName(request.id);
  const bytes = await readJsonArtifact(
    safeChildPath(directory, safeId, 'manifest.json'),
    'bubble-caption-studio-manifest',
  );
  return bytes == null
    ? null
    : new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
});

ipcMain.handle('desktop:load-project-image', async (_event, request) => {
  const directory = await projectDirectory();
  try {
    const bytes = await fs.readFile(
      safeChildPath(
        directory,
        storageName(request.id),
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
  const directory = await projectDirectory();
  try {
    const bytes = await fs.readFile(
      safeChildPath(
        directory,
        storageName(request.id),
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
  const directory = await projectDirectory();
  const target = safeChildPath(
    directory,
    storageName(request.id),
    'assets',
    `${storageName(request.assetId)}.bin`,
  );
  await fs.rm(target, { force: true });
  await fs.rm(`${target}.bak`, { force: true });
  return 'ok';
});

ipcMain.handle('desktop:save-project-image', async (_event, request) => {
  if (deletedProjectIds.has(String(request.id))) return 'deleted';
  const directory = await projectDirectory();
  const imageDirectory = safeChildPath(directory, storageName(request.id), 'images');
  await fs.mkdir(imageDirectory, { recursive: true });
  const target = safeChildPath(imageDirectory, `${storageName(request.pageId)}.bin`);
  const payload = requestBuffer(request);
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

ipcMain.handle('desktop:save-project-asset', async (_event, request) => {
  if (deletedProjectIds.has(String(request.id))) return 'deleted';
  const directory = await projectDirectory();
  const assetDirectory = safeChildPath(directory, storageName(request.id), 'assets');
  await fs.mkdir(assetDirectory, { recursive: true });
  const safeAssetId = storageName(request.assetId);
  const target = safeChildPath(assetDirectory, `${safeAssetId}.bin`);
  const payload = requestBuffer(request);
  if (safeAssetId.includes('history-catalog')) {
    await atomicWriteWithBackup(target, payload);
  } else {
    await atomicWriteFile(target, payload);
  }
  return 'ok';
});

async function updateProjectCatalogAfterSave(directory, request, { coalesceRecentEdits = false } = {}) {
  if (deletedProjectIds.has(String(request.id))) return;
  const hasNewThumb = typeof request.thumbnailBase64 === 'string' && request.thumbnailBase64.length > 0;
  if (hasNewThumb) {
    await writeProjectThumbnailFile(directory, request.id, request.thumbnailBase64);
  }
  await mutateProjectCatalog((catalog) => {
    if (deletedProjectIds.has(String(request.id))) return null;
    const previous = catalog.find((project) => project.id === request.id);
    if (
      coalesceRecentEdits
      && !hasNewThumb
      && previous
      && catalog[0]?.id === request.id
      && previous.name === String(request.name)
      && previous.hasData === true
      && Date.now() - lastCatalogWriteAt < 5000
    ) {
      return null;
    }
    const updated = {
      id: String(request.id),
      name: String(request.name),
      updatedAt: new Date().toISOString(),
      hasData: true,
      hasThumbnail: hasNewThumb || Boolean(previous?.hasThumbnail),
      thumbnailVersion: hasNewThumb ? String(Date.now()) : (previous?.thumbnailVersion || undefined),
    };
    return [updated, ...catalog.filter((project) => project.id !== request.id)];
  });
}

ipcMain.handle('desktop:save-project-manifest', async (_event, request) => {
  if (deletedProjectIds.has(String(request.id))) return 'deleted';
  const directory = await projectDirectory();
  const safeId = storageName(request.id);
  const projectPath = safeChildPath(directory, safeId);
  await fs.mkdir(projectPath, { recursive: true });
  await atomicWriteWithBackup(
    safeChildPath(projectPath, 'manifest.json'),
    requestBuffer(request),
  );
  await updateProjectCatalogAfterSave(directory, request);
  return 'ok';
});

ipcMain.handle('desktop:save-project-data', async (_event, request) => {
  if (deletedProjectIds.has(String(request.id))) return 'deleted';
  const directory = await projectDirectory();
  const safeId = storageName(request.id);
  await atomicWriteWithBackup(
    safeChildPath(directory, `${safeId}.bcs.json`),
    requestBuffer(request),
  );
  await updateProjectCatalogAfterSave(directory, request);
  return 'ok';
});

ipcMain.handle('desktop:load-project-edits', async (_event, request) => {
  const directory = await projectDirectory();
  const safeId = storageName(request.id);
  const bytes = await readJsonArtifact(
    safeChildPath(directory, `${safeId}.edits.json`),
    'bubble-caption-studio-edits',
  );
  return bytes == null
    ? null
    : new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength);
});

ipcMain.handle('desktop:save-project-edits', async (_event, request) => {
  if (deletedProjectIds.has(String(request.id))) return 'deleted';
  const directory = await projectDirectory();
  const safeId = storageName(request.id);
  await atomicWriteWithBackup(
    safeChildPath(directory, `${safeId}.edits.json`),
    requestBuffer(request),
  );
  await updateProjectCatalogAfterSave(directory, request, { coalesceRecentEdits: true });
  return 'ok';
});

ipcMain.handle('desktop:delete-project', async (_event, request) => {
  const projectId = String(request.id || '');
  deletedProjectIds.add(projectId);
  const directory = await projectDirectory();
  const safeId = storageName(projectId);
  await mutateProjectCatalog((catalog) => catalog.filter((project) => project.id !== projectId));
  await retryWindowsFs(() => fs.rm(safeChildPath(directory, `${safeId}.bcs.json`), { force: true }));
  await retryWindowsFs(() => fs.rm(safeChildPath(directory, `${safeId}.bcs.json.bak`), { force: true }));
  await retryWindowsFs(() => fs.rm(safeChildPath(directory, `${safeId}.edits.json`), { force: true }));
  await retryWindowsFs(() => fs.rm(safeChildPath(directory, `${safeId}.edits.json.bak`), { force: true }));
  await retryWindowsFs(() => fs.rm(safeChildPath(directory, safeId), { recursive: true, force: true }));
  return 'ok';
});

ipcMain.handle('desktop:get-settings', async () => JSON.stringify(await readSettings()));

ipcMain.handle('desktop:save-settings', async (_event, request) => queueSettingsOp(async () => {
  const existing = await readSettings();
  let incoming = {};
  try {
    const parsed = JSON.parse(String(request.json || '{}'));
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
      incoming = parsed;
    }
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
  );
  return 'ok';
}));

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

  app.whenReady().then(() => {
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
        );
      }),
    });
    void mcpBridge.start();
    void createWindow();
    setTimeout(() => { void runStartupStorageHousekeeping(); }, 4000);
    app.on('activate', () => {
      if (BrowserWindow.getAllWindows().length === 0) void createWindow();
    });
  });

  app.on('before-quit', (event) => {
    if (isQuitting) return;
    isQuitting = true;
    event.preventDefault();
    const stopBridge = mcpBridge ? mcpBridge.stop().catch(() => {}) : Promise.resolve();
    Promise.allSettled([stopBridge, waitForPendingDiskWrites(5000)]).finally(() => {
      app.quit();
    });
  });

  app.on('window-all-closed', () => {
    if (process.platform !== 'darwin') app.quit();
  });
}
