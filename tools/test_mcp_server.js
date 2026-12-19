const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const fs = require('node:fs/promises');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const readline = require('node:readline');

const { createMcpBridge, MCP_TOOLS } = require('../desktop-shell/mcp-bridge');

// Minimal valid 1x1 transparent PNG
const SAMPLE_PNG_BASE64 =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

function httpPostJson(url, body, headers = {}) {
  return new Promise((resolve, reject) => {
    const parsed = new URL(url);
    const buf = Buffer.from(JSON.stringify(body), 'utf8');
    const req = http.request(
      {
        hostname: parsed.hostname,
        port: parsed.port,
        path: parsed.pathname,
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Content-Length': buf.length,
          ...headers,
        },
      },
      (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          resolve({ statusCode: res.statusCode, body: text ? JSON.parse(text) : null });
        });
      },
    );
    req.on('error', reject);
    req.write(buf);
    req.end();
  });
}

function httpGetJson(url) {
  return new Promise((resolve, reject) => {
    http.get(url, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        resolve({ statusCode: res.statusCode, body: JSON.parse(Buffer.concat(chunks).toString('utf8')) });
      });
    }).on('error', reject);
  });
}

class StdioMcpClient {
  constructor(scriptPath, env = {}) {
    this.proc = spawn(process.execPath, [scriptPath], {
      env: { ...process.env, ...env },
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    this.pending = new Map();
    this.nextId = 1;
    this.rl = readline.createInterface({ input: this.proc.stdout });
    this.rl.on('line', (line) => {
      if (!line.trim()) return;
      const msg = JSON.parse(line);
      const entry = this.pending.get(msg.id);
      if (entry) {
        this.pending.delete(msg.id);
        entry.resolve(msg);
      }
    });
    this.stderr = '';
    this.proc.stderr.on('data', (d) => { this.stderr += d.toString('utf8'); });
  }

  request(method, params = {}) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`Stdio MCP timeout for ${method}; stderr=${this.stderr}`));
      }, 10000);
      this.pending.set(id, {
        resolve: (msg) => {
          clearTimeout(timer);
          resolve(msg);
        },
      });
      this.proc.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', id, method, params })}\n`);
    });
  }

  notify(method, params = {}) {
    this.proc.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', method, params })}\n`);
  }

  async close() {
    this.proc.stdin.end();
    await new Promise((resolve) => this.proc.once('exit', resolve));
  }
}

async function run() {
  const tempRoot = await fs.mkdtemp(path.join(os.tmpdir(), 'langbai-mcp-test-'));
  const userDataDir = path.join(tempRoot, 'userData');
  const ioDir = path.join(tempRoot, 'io');
  await fs.mkdir(ioDir, { recursive: true });
  const sampleImgPath = path.join(ioDir, 'panel-01.png');
  await fs.writeFile(sampleImgPath, Buffer.from(SAMPLE_PNG_BASE64, 'base64'));

  const pushedActivities = [];
  const receivedRendererCalls = [];

  let bridge;
  bridge = createMcpBridge({
    userDataDir,
    appVersion: '1.4.0',
    sourceDir: path.join(__dirname, '..', 'desktop-shell'),
    dispatchToRenderer: (payload) => {
      receivedRendererCalls.push(payload);
      setImmediate(() => {
        const { id, activityId, tool, args } = payload;
        if (tool !== 'get_agent_activity_log') {
          assert.ok(
            typeof activityId === 'string' && activityId.startsWith('act-'),
            `Expected activityId on ${tool}, got ${activityId}`,
          );
        }
        if (tool === 'get_app_state') {
          bridge.resolveRendererCommand(id, {
            ok: true,
            data: { screen: 'workspace', projectName: '测试漫画', pageCount: 2, summary: '工作区「测试漫画」共 2 页' },
          });
        } else if (tool === 'import_images') {
          assert.equal(args.files.length, 1);
          assert.equal(args.files[0].name, 'panel-01.png');
          bridge.resolveRendererCommand(id, {
            ok: true,
            data: { projectName: '测试漫画', addedCount: 1, totalPages: 3, summary: '批量导入了 1 张图片（共 3 张）' },
          });
        } else if (tool === 'render_page_preview') {
          bridge.resolveRendererCommand(id, {
            ok: true,
            data: {
              projectName: '测试漫画',
              pageIndex: 0,
              width: 1,
              height: 1,
              pngBase64: SAMPLE_PNG_BASE64,
              summary: '已渲染第 1 页预览图',
            },
          });
        } else if (tool === 'export_bcs_script') {
          bridge.resolveRendererCommand(id, {
            ok: true,
            data: {
              projectName: '测试漫画',
              version: 3,
              script: '@格式=BCS顺序字幕脚本\n@版本=3\n@坐标单位=px\n',
              summary: '已导出 BCS v3 脚本',
            },
          });
        } else if (tool === 'export_rendered_pages') {
          if (args.namingTemplate === '{1}{S}') {
            bridge.resolveRendererCommand(id, {
              ok: true,
              data: {
                projectName: '测试漫画',
                alreadyWritten: true,
                exportedCount: 2,
                renderedFiles: [
                  { pageIndex: 0, pageId: 'p1', fileName: '1.png', sizeBytes: 128, alreadyWritten: true },
                  { pageIndex: 1, pageId: 'p2', fileName: '2.png', sizeBytes: 256, alreadyWritten: true },
                ],
                summary: '已渲染导出 2 张高清 PNG 成图',
              },
            });
          } else {
            bridge.resolveRendererCommand(id, {
              ok: true,
              data: {
                projectName: '测试漫画',
                renderedFiles: [
                  { pageIndex: 0, pageId: 'p1', fileName: '0001-captioned-p1.png', pngBase64: SAMPLE_PNG_BASE64 },
                ],
                summary: '已渲染导出 1 张高清 PNG 成图',
              },
            });
          }
        } else if (tool === 'update_bubble') {
          bridge.resolveRendererCommand(id, {
            ok: true,
            data: {
              projectName: '测试漫画',
              bubble: {
                bubbleId: args.bubbleId,
                tailStyle: args.tailStyle,
                customTailStyleId: args.customTailStyleId,
                tailLength: args.tailLength,
              },
              summary: `已修改气泡 ${args.bubbleId} 尾巴样式与长度`,
            },
          });
        } else if (tool === 'preview_custom_bubble') {
          bridge.resolveRendererCommand(id, {
            ok: true,
            data: {
              styleId: args.styleId,
              name: '自动抠底气泡',
              width: 640,
              height: 380,
              pngBase64: SAMPLE_PNG_BASE64,
              summary: '已渲染自定义气泡预览图',
            },
          });
        } else if (tool === 'create_custom_tail') {
          bridge.resolveRendererCommand(id, {
            ok: true,
            data: {
              tailStyleId: 'ct-heart-1',
              name: args.name,
              kind: 'vector',
              mode: args.mode || 'beadChain',
              summary: `已创建自定义尾巴「${args.name}」`,
            },
          });
        } else if (tool === 'update_custom_tail') {
          bridge.resolveRendererCommand(id, {
            ok: true,
            data: {
              tailStyleId: args.tailStyleId,
              name: args.name || '爱心串尾（精调）',
              kind: 'image',
              rootAnchorX: args.rootAnchorX ?? 0.5,
              rootAnchorY: args.rootAnchorY ?? 0.12,
              tipAnchorX: args.tipAnchorX ?? 0.5,
              tipAnchorY: args.tipAnchorY ?? 0.92,
              summary: `已更新自定义尾巴 ${args.tailStyleId}`,
            },
          });
        } else if (tool === 'preview_custom_tail') {
          bridge.resolveRendererCommand(id, {
            ok: true,
            data: {
              tailStyleId: args.tailStyleId,
              name: '爱心串尾',
              width: 520,
              height: 420,
              pngBase64: SAMPLE_PNG_BASE64,
              summary: '已渲染自定义尾巴实装预览图',
            },
          });
        } else if (tool === 'export_custom_tail_pack') {
          bridge.resolveRendererCommand(id, {
            ok: true,
            data: {
              exportedCount: 1,
              tailStyleIds: ['ct-heart-1'],
              packJson: '{"format":"langbai-custom-tail-pack","styles":[]}',
              summary: '已导出 1 款自定义尾巴分享包',
            },
          });
        } else {
          bridge.resolveRendererCommand(id, { ok: false, error: `Unexpected mock tool: ${tool}` });
        }
      });
      return true;
    },
    onActivityUpdate: (entry) => pushedActivities.push(entry),
    readSettings: async () => ({ mcpEnabled: true, mcpPort: 42917 }),
    saveSettings: async () => {},
    readProjectCatalog: async () => [],
  });

  try {
    const status = await bridge.start();
    assert.equal(status.running, true);
    assert.equal(status.port, 42917);
    assert.equal(status.toolCount, MCP_TOOLS.length);
    assert.equal(MCP_TOOLS.length, 52, `Expected 52 MCP tools, got ${MCP_TOOLS.length}`);
    for (const requiredTool of [
      'import_custom_bubble_image',
      'update_custom_bubble',
      'preview_custom_bubble',
      'list_custom_tails',
      'create_custom_tail',
      'import_custom_tail_image',
      'update_custom_tail',
      'preview_custom_tail',
      'import_custom_tail_pack',
      'export_custom_tail_pack',
      'delete_custom_tail',
    ]) {
      assert.ok(
        MCP_TOOLS.some((t) => t.name === requiredTool),
        `Missing MCP tool schema: ${requiredTool}`,
      );
    }

    // 1. Streamable HTTP health + initialize + tools/list + resources + security guards
    const health = await httpGetJson(`http://127.0.0.1:${status.port}/health`);
    assert.equal(health.statusCode, 200);
    assert.equal(health.body.ok, true);

    // Non-JSON Content-Type -> 415
    const badCtResp = await httpPostJson(
      status.url,
      { jsonrpc: '2.0', id: 901, method: 'ping' },
      { 'Content-Type': 'text/plain' },
    );
    assert.equal(badCtResp.statusCode, 415);

    // Cross-site Origin -> 403
    const badOriginResp = await httpPostJson(
      status.url,
      { jsonrpc: '2.0', id: 902, method: 'ping' },
      { Origin: 'https://evil.example' },
    );
    assert.equal(badOriginResp.statusCode, 403);

    // Non-loopback Host header (DNS rebinding guard) -> 403
    const badHostResp = await httpPostJson(
      status.url,
      { jsonrpc: '2.0', id: 903, method: 'ping' },
      { Host: 'evil.example:42917' },
    );
    assert.equal(badHostResp.statusCode, 403);

    // Relative outputDir must be rejected BEFORE dispatching to renderer
    const relDirResp = await httpPostJson(status.url, {
      jsonrpc: '2.0',
      id: 904,
      method: 'tools/call',
      params: { name: 'export_rendered_pages', arguments: { outputDir: 'relative/out' } },
    });
    assert.equal(relDirResp.statusCode, 200);
    assert.equal(relDirResp.body.result.isError, true);
    assert.ok(relDirResp.body.result.content[0].text.includes('绝对路径'));

    const initResp = await httpPostJson(status.url, {
      jsonrpc: '2.0',
      id: 1,
      method: 'initialize',
      params: { protocolVersion: '2025-03-26', clientInfo: { name: 'http-test' } },
    });
    assert.equal(initResp.statusCode, 200);
    assert.equal(initResp.body.result.serverInfo.name, 'langbai-manga-caption-studio');

    const specResp = await httpPostJson(status.url, {
      jsonrpc: '2.0',
      id: 2,
      method: 'resources/read',
      params: { uri: 'langbai://custom-bubble-spec' },
    });
    assert.ok(specResp.body.result.contents[0].text.includes('langbai-custom-bubble-pack'));

    // 2. HTTP tools/call with file I/O (import_images, render_page_preview, export_bcs_script, export_rendered_pages)
    const importResp = await httpPostJson(status.url, {
      jsonrpc: '2.0',
      id: 3,
      method: 'tools/call',
      params: { name: 'import_images', arguments: { filePaths: [sampleImgPath] } },
    }, { 'X-MCP-Client': 'http-tester' });
    assert.equal(importResp.body.result.isError, false);
    assert.equal(JSON.parse(importResp.body.result.content[0].text).addedCount, 1);

    const previewOutPath = path.join(ioDir, 'preview.png');
    const previewResp = await httpPostJson(status.url, {
      jsonrpc: '2.0',
      id: 4,
      method: 'tools/call',
      params: { name: 'render_page_preview', arguments: { pageIndex: 0, outputPath: previewOutPath } },
    });
    assert.equal(previewResp.body.result.isError, false);
    assert.equal(previewResp.body.result.content.length, 2);
    assert.equal(previewResp.body.result.content[1].type, 'image');
    assert.equal(previewResp.body.result.content[1].mimeType, 'image/png');
    const savedPreview = await fs.readFile(previewOutPath);
    assert.equal(savedPreview.toString('base64'), SAMPLE_PNG_BASE64);

    const scriptOutPath = path.join(ioDir, 'script.txt');
    const scriptResp = await httpPostJson(status.url, {
      jsonrpc: '2.0',
      id: 5,
      method: 'tools/call',
      params: { name: 'export_bcs_script', arguments: { version: 3, outputPath: scriptOutPath } },
    });
    assert.equal(scriptResp.body.result.isError, false);
    assert.ok((await fs.readFile(scriptOutPath, 'utf8')).includes('@版本=3'));

    const exportDir = path.join(ioDir, 'exported');
    const batchExportResp = await httpPostJson(status.url, {
      jsonrpc: '2.0',
      id: 6,
      method: 'tools/call',
      params: { name: 'export_rendered_pages', arguments: { outputDir: exportDir } },
    });
    assert.equal(batchExportResp.body.result.isError, false);
    const exportedStat = await fs.stat(path.join(exportDir, '0001-captioned-p1.png'));
    assert.ok(exportedStat.size > 0);

    // Desktop direct-to-disk streaming branch (alreadyWritten: true) must populate files & exportedCount!
    const directExportResp = await httpPostJson(status.url, {
      jsonrpc: '2.0',
      id: 61,
      method: 'tools/call',
      params: {
        name: 'export_rendered_pages',
        arguments: { outputDir: exportDir, namingTemplate: '{1}{S}' },
      },
    });
    assert.equal(directExportResp.body.result.isError, false);
    const directPayload = JSON.parse(directExportResp.body.result.content[0].text);
    assert.equal(directPayload.exportedCount, 2);
    assert.equal(directPayload.files.length, 2);
    assert.equal(directPayload.files[0].fileName, '1.png');
    assert.equal(directPayload.files[1].path, path.join(exportDir, '2.png'));

    // 3. Real stdio MCP process deployed into userData/mcp/server.js!
    const client = new StdioMcpClient(status.stdioScriptPath);
    const stdioInit = await client.request('initialize', {
      protocolVersion: '2025-03-26',
      clientInfo: { name: 'antigravity-e2e-agent', version: '1.0.0' },
    });
    assert.equal(stdioInit.result.serverInfo.name, 'langbai-manga-caption-studio');
    client.notify('notifications/initialized', {});

    const stdioTools = await client.request('tools/list');
    assert.equal(stdioTools.result.tools.length, MCP_TOOLS.length);

    const stdioCall = await client.request('tools/call', {
      name: 'update_bubble',
      arguments: {
        bubbleId: 'p1-b1',
        tailStyle: 'custom',
        customTailStyleId: 'ct-heart-1',
        tailLength: 1.85,
      },
    });
    assert.equal(stdioCall.result.isError, false);
    assert.equal(JSON.parse(stdioCall.result.content[0].text).bubble.tailStyle, 'custom');
    assert.equal(JSON.parse(stdioCall.result.content[0].text).bubble.customTailStyleId, 'ct-heart-1');

    // Verify preview_custom_bubble returns both JSON metadata + PNG image block + saves outputPath
    const bubblePreviewOut = path.join(ioDir, 'bubble-preview.png');
    const bubblePreviewCall = await client.request('tools/call', {
      name: 'preview_custom_bubble',
      arguments: { styleId: 'cb-auto-1', outputPath: bubblePreviewOut },
    });
    assert.equal(bubblePreviewCall.result.isError, false);
    assert.equal(bubblePreviewCall.result.content.length, 2);
    assert.equal(bubblePreviewCall.result.content[1].type, 'image');
    assert.equal(bubblePreviewCall.result.content[1].mimeType, 'image/png');
    assert.equal((await fs.readFile(bubblePreviewOut)).toString('base64'), SAMPLE_PNG_BASE64);

    // Verify create_custom_tail + update_custom_tail + preview_custom_tail + export_custom_tail_pack
    const tailCreateCall = await client.request('tools/call', {
      name: 'create_custom_tail',
      arguments: { name: '爱心串尾', preset: 'heartChain' },
    });
    assert.equal(tailCreateCall.result.isError, false);
    const tailUpdateCall = await client.request('tools/call', {
      name: 'update_custom_tail',
      arguments: {
        tailStyleId: 'ct-heart-1',
        name: '爱心串尾（精调）',
        rootAnchorX: 0.48,
        tipAnchorY: 0.94,
      },
    });
    assert.equal(tailUpdateCall.result.isError, false);
    assert.equal(JSON.parse(tailUpdateCall.result.content[0].text).rootAnchorX, 0.48);

    const tailPreviewOut = path.join(ioDir, 'tail-preview.png');
    const tailPreviewCall = await client.request('tools/call', {
      name: 'preview_custom_tail',
      arguments: { tailStyleId: 'ct-heart-1', outputPath: tailPreviewOut },
    });
    assert.equal(tailPreviewCall.result.isError, false);
    assert.equal(tailPreviewCall.result.content.length, 2);
    assert.equal(tailPreviewCall.result.content[1].type, 'image');
    assert.equal(tailPreviewCall.result.content[1].mimeType, 'image/png');
    assert.equal((await fs.readFile(tailPreviewOut)).toString('base64'), SAMPLE_PNG_BASE64);

    const tailPackOut = path.join(ioDir, 'tails.bcs-tail.json');
    const tailExportCall = await client.request('tools/call', {
      name: 'export_custom_tail_pack',
      arguments: { outputPath: tailPackOut },
    });
    assert.equal(tailExportCall.result.isError, false);
    assert.ok((await fs.readFile(tailPackOut, 'utf8')).includes('langbai-custom-tail-pack'));

    // Verify persistent activity log recorded client name & mutations
    const activities = await bridge.getActivities();
    assert.ok(activities.length >= 8);
    assert.equal(activities[0].tool, 'export_custom_tail_pack');
    assert.equal(activities[0].category, 'custom_tail');
    assert.equal(activities[0].client, 'antigravity-e2e-agent');
    assert.equal(activities[0].isMutation, true);
    assert.ok(pushedActivities.length >= 8);

    const persistedLog = JSON.parse(await fs.readFile(status.activityLogPath, 'utf8'));
    assert.equal(persistedLog.format, 'langbai-agent-activity-log');
    assert.equal(persistedLog.entries[0].tool, 'export_custom_tail_pack');

    // R27: Oversized HTTP 413 (>64MB) error forwarded through stdio MUST preserve original request ID!
    const hugeRes = await client.request('tools/call', {
      name: 'import_bcs_script',
      arguments: { script: 'A'.repeat(65 * 1024 * 1024) },
    });
    assert.ok(hugeRes.error && hugeRes.error.code === -32600, `Expected correlated 413 JSON-RPC error, got: ${JSON.stringify(hugeRes)}`);
    assert.ok(hugeRes.id != null, 'Response id must match caller request id (not null)');

    // 4. Stop desktop bridge and verify stdio offline fallback stays resilient!
    await bridge.stop();

    const offlineTools = await client.request('tools/list');
    assert.equal(offlineTools.result.tools.length, MCP_TOOLS.length);

    const offlineLog = await client.request('tools/call', {
      name: 'get_agent_activity_log',
      arguments: { limit: 10 },
    });
    assert.equal(offlineLog.result.isError, false);
    const parsedOfflineLog = JSON.parse(offlineLog.result.content[0].text);
    assert.equal(parsedOfflineLog.offlineRead, true);
    assert.ok(parsedOfflineLog.entries.length >= 5);

    const offlineMutation = await client.request('tools/call', {
      name: 'add_bubble',
      arguments: { text: '测试' },
    });
    assert.equal(offlineMutation.result.isError, true);
    assert.ok(offlineMutation.result.content[0].text.includes('桌面端'));

    await client.close();
    console.log(`MCP_E2E_TEST_PASSED (${MCP_TOOLS.length} tools verified over HTTP + stdio + offline fallback)`);
  } finally {
    await bridge.stop().catch(() => {});
    await fs.rm(tempRoot, { recursive: true, force: true }).catch(() => {});
  }
}

run().catch((err) => {
  console.error('MCP_E2E_TEST_FAILED:', err);
  process.exitCode = 1;
});
