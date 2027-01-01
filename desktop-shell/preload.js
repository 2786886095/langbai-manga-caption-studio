const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('desktopBridge', {
  saveFile: (request) => ipcRenderer.invoke('desktop:save-file', request),
  openProject: () => ipcRenderer.invoke('desktop:open-project'),
  openCustomBubblePack: () => ipcRenderer.invoke('desktop:open-custom-bubble-pack'),
  pickImagePaths: (request) => ipcRenderer.invoke('desktop:pick-image-paths', request),
  readImageFile: (request) => ipcRenderer.invoke('desktop:read-image-file', request),
  loadStickerLibrary: () => ipcRenderer.invoke('desktop:load-sticker-library'),
  saveStickerLibrary: (request) => ipcRenderer.invoke('desktop:save-sticker-library', request),
  loadCustomBubbleLibrary: () => ipcRenderer.invoke('desktop:load-custom-bubble-library'),
  saveCustomBubbleLibrary: (request) => ipcRenderer.invoke('desktop:save-custom-bubble-library', request),
  loadCustomTailLibrary: () => ipcRenderer.invoke('desktop:load-custom-tail-library'),
  saveCustomTailLibrary: (request) => ipcRenderer.invoke('desktop:save-custom-tail-library', request),
  getMcpStatus: () => ipcRenderer.invoke('desktop:get-mcp-status'),
  setMcpConfig: (request) => ipcRenderer.invoke('desktop:set-mcp-config', request),
  getAgentActivity: (request) => ipcRenderer.invoke('desktop:get-agent-activity', request),
  clearAgentActivity: () => ipcRenderer.invoke('desktop:clear-agent-activity'),
  notifyMcpReady: () => ipcRenderer.send('desktop:mcp-ready'),
  onBeforeClose: (callback) => {
    const listener = (_event, payload) => callback(String(payload?.id || ''));
    ipcRenderer.on('desktop:before-close', listener);
    return () => ipcRenderer.removeListener('desktop:before-close', listener);
  },
  onCloseCancelled: (callback) => {
    const listener = (_event, payload) => callback(String(payload?.id || ''));
    ipcRenderer.on('desktop:close-cancelled', listener);
    return () => ipcRenderer.removeListener('desktop:close-cancelled', listener);
  },
  sendBeforeCloseAck: (id, ok = true, error = '') => ipcRenderer.send(
    'desktop:before-close-ack',
    { id, ok: Boolean(ok), error: error ? String(error) : '' },
  ),
  onMcpCommand: (callback) => {
    const listener = (_event, payload) => callback(JSON.stringify(payload));
    ipcRenderer.on('desktop:mcp-command', listener);
    return () => ipcRenderer.removeListener('desktop:mcp-command', listener);
  },
  sendMcpCommandResult: (id, payloadJson) => ipcRenderer.send('desktop:mcp-command-result', { id, payloadJson }),
  onMcpActivity: (callback) => {
    const listener = (_event, payload) => callback(JSON.stringify(payload));
    ipcRenderer.on('desktop:mcp-activity', listener);
    return () => ipcRenderer.removeListener('desktop:mcp-activity', listener);
  },
  onMcpStatus: (callback) => {
    const listener = (_event, payload) => callback(JSON.stringify(payload));
    ipcRenderer.on('desktop:mcp-status', listener);
    return () => ipcRenderer.removeListener('desktop:mcp-status', listener);
  },
  listProjects: () => ipcRenderer.invoke('desktop:list-projects'),
  createProject: (request) => ipcRenderer.invoke('desktop:create-project', request),
  loadProjectThumbnail: (request) => ipcRenderer.invoke('desktop:load-project-thumbnail', request),
  loadProjectData: (request) => ipcRenderer.invoke('desktop:load-project-data', request),
  loadProjectManifest: (request) => ipcRenderer.invoke('desktop:load-project-manifest', request),
  loadProjectImage: (request) => ipcRenderer.invoke('desktop:load-project-image', request),
  loadProjectAsset: (request) => ipcRenderer.invoke('desktop:load-project-asset', request),
  deleteProjectAsset: (request) => ipcRenderer.invoke('desktop:delete-project-asset', request),
  saveProjectImage: (request) => ipcRenderer.invoke('desktop:save-project-image', request),
  saveProjectAsset: (request) => ipcRenderer.invoke('desktop:save-project-asset', request),
  saveProjectManifest: (request) => ipcRenderer.invoke('desktop:save-project-manifest', request),
  saveProjectData: (request) => ipcRenderer.invoke('desktop:save-project-data', request),
  loadProjectEdits: (request) => ipcRenderer.invoke('desktop:load-project-edits', request),
  inspectProjectMaxRevision: (request) => ipcRenderer.invoke('desktop:inspect-project-max-revision', request),
  saveProjectEdits: (request) => ipcRenderer.invoke('desktop:save-project-edits', request),
  deleteProject: (request) => ipcRenderer.invoke('desktop:delete-project', request),
  getSettings: () => ipcRenderer.invoke('desktop:get-settings'),
  saveSettings: (request) => ipcRenderer.invoke('desktop:save-settings', request),
  chooseExportDirectory: () => ipcRenderer.invoke('desktop:choose-export-directory'),
  chooseImageExportDirectory: (request) => ipcRenderer.invoke('desktop:choose-image-export-directory', request),
  exportImageExists: (request) => ipcRenderer.invoke('desktop:export-image-exists', request),
  writeExportImage: (request) => ipcRenderer.invoke('desktop:write-export-image', request),
  checkForUpdates: (request) => ipcRenderer.invoke('desktop:check-for-updates', request),
  downloadUpdate: (request) => ipcRenderer.invoke('desktop:download-update', request),
  cancelUpdateDownload: () => ipcRenderer.invoke('desktop:cancel-update-download'),
  getUpdateStatus: () => ipcRenderer.invoke('desktop:get-update-status'),
  setUpdateSource: (request) => ipcRenderer.invoke('desktop:set-update-source', request),
  installUpdate: () => ipcRenderer.invoke('desktop:install-update'),
  openUpdatePage: (request) => ipcRenderer.invoke('desktop:open-update-page', request),
  platform: process.platform,
});
