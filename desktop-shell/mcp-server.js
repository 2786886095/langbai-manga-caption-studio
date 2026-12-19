#!/usr/bin/env node
/**
 * 浪白漫画字幕工坊 · 官方 MCP Stdio 服务入口（零外部依赖）
 *
 * 自动连接正在运行的「浪白漫画字幕工坊」桌面端本地桥接服务（127.0.0.1），
 * 向 Claude Desktop / Antigravity / Cursor / Codex 等外部 Agent 提供完整控制能力。
 */
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const readline = require('node:readline');

const DEFAULT_PORT = 41835;
const BRIDGE_META_PATH = process.env.LANGBAI_MCP_BRIDGE_FILE
  || path.join(__dirname, 'bridge.json');
const TOOLS_META_PATH = path.join(__dirname, 'tools.json');

let clientName = 'stdio-mcp-client';

function readJsonSafe(filePath) {
  try {
    return JSON.parse(fs.readFileSync(filePath, 'utf8'));
  } catch {
    return null;
  }
}

let cachedBridgeEndpoint = null;
let cachedBridgeAt = 0;

function resolveBridgeEndpoint() {
  if (process.env.LANGBAI_MCP_URL) {
    return process.env.LANGBAI_MCP_URL;
  }
  const now = Date.now();
  if (cachedBridgeEndpoint && now - cachedBridgeAt < 3000) {
    return cachedBridgeEndpoint;
  }
  const meta = readJsonSafe(BRIDGE_META_PATH);
  let endpoint;
  if (meta && typeof meta.url === 'string' && meta.url) {
    endpoint = meta.url;
  } else {
    const port = meta && Number.isInteger(meta.port) ? meta.port : DEFAULT_PORT;
    endpoint = `http://127.0.0.1:${port}/mcp`;
  }
  cachedBridgeEndpoint = endpoint;
  cachedBridgeAt = now;
  return endpoint;
}

function postJsonRpc(endpointUrl, payload) {
  return new Promise((resolve, reject) => {
    const parsed = new URL(endpointUrl);
    const body = Buffer.from(JSON.stringify(payload), 'utf8');
    const req = http.request(
      {
        hostname: parsed.hostname,
        port: parsed.port || 80,
        path: parsed.pathname + parsed.search,
        method: 'POST',
        timeout: 130000,
        headers: {
          'Content-Type': 'application/json; charset=utf-8',
          'Content-Length': body.length,
          'X-MCP-Client': clientName,
        },
      },
      (res) => {
        const chunks = [];
        res.on('data', (chunk) => chunks.push(chunk));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8').trim();
          const status = res.statusCode || 0;
          if (status >= 400) {
            if (text) {
              try {
                const parsed = JSON.parse(text);
                if (parsed && parsed.jsonrpc === '2.0') return resolve(parsed);
                return reject(new Error(`Desktop MCP bridge HTTP ${status}: ${parsed.error || text}`));
              } catch {
                // Fall through to generic status error.
              }
            }
            return reject(new Error(`Desktop MCP bridge HTTP ${status}`));
          }
          if (!text) return resolve(null);
          try {
            resolve(JSON.parse(text));
          } catch (error) {
            reject(new Error(`Invalid JSON response from desktop bridge: ${error.message}`));
          }
        });
      },
    );
    req.on('timeout', () => {
      req.destroy(new Error('Desktop MCP bridge request timed out'));
    });
    req.on('error', reject);
    req.write(body);
    req.end();
  });
}

function writeResponse(message) {
  if (message === null || message === undefined) return;
  try {
    process.stdout.write(`${JSON.stringify(message)}\n`);
  } catch {
    // Ignore closed stdout pipe.
  }
}

process.stdout.on('error', (error) => {
  if (error && error.code === 'EPIPE') process.exit(0);
});

function readCatalogSafe(userDataDir) {
  const catalogPath = path.join(userDataDir, 'projects', 'catalog.json');
  for (const candidate of [catalogPath, `${catalogPath}.bak`]) {
    const parsed = readJsonSafe(candidate);
    if (Array.isArray(parsed)) {
      return parsed
        .filter((p) => p && typeof p === 'object')
        .map((p) => ({
          id: p.id,
          name: p.name,
          updatedAt: p.updatedAt,
          hasData: Boolean(p.hasData),
          hasThumbnail: Boolean(p.hasThumbnail || p.thumbnailBase64),
        }))
        .sort((a, b) => String(b.updatedAt || '').localeCompare(String(a.updatedAt || '')));
    }
  }
  return [];
}

function offlineFallback(request) {
  const { id, method, params } = request;
  const cached = readJsonSafe(TOOLS_META_PATH);
  const version = cached?.serverVersion || '1.4.3';

  if (method === 'initialize') {
    const protocolVersion = typeof params?.protocolVersion === 'string' && params.protocolVersion
      ? params.protocolVersion
      : '2025-03-26';
    return {
      jsonrpc: '2.0',
      id,
      result: {
        protocolVersion,
        capabilities: {
          tools: { listChanged: false },
          resources: { listChanged: false },
        },
        serverInfo: {
          name: 'langbai-manga-caption-studio',
          version,
        },
        instructions:
          '浪白漫画字幕工坊 MCP 服务已就绪；调用修改工具前请确保桌面端窗口已打开。',
      },
    };
  }
  if (method === 'ping') {
    return { jsonrpc: '2.0', id, result: {} };
  }
  if (method === 'tools/list') {
    return {
      jsonrpc: '2.0',
      id,
      result: { tools: Array.isArray(cached?.tools) ? cached.tools : [] },
    };
  }
  if (method === 'resources/list') {
    return {
      jsonrpc: '2.0',
      id,
      result: { resources: Array.isArray(cached?.resources) ? cached.resources : [] },
    };
  }
  if (method === 'resources/read') {
    const uri = params?.uri;
    const meta = readJsonSafe(BRIDGE_META_PATH);
    if (uri === 'langbai://activity-log' && meta?.userDataDir) {
      const raw = readJsonSafe(path.join(meta.userDataDir, 'agent-activity.json'));
      const entries = Array.isArray(raw?.entries) ? raw.entries : [];
      return {
        jsonrpc: '2.0',
        id,
        result: {
          contents: [{
            uri,
            mimeType: 'application/json',
            text: JSON.stringify(entries, null, 2),
          }],
        },
      };
    }
    if (uri === 'langbai://custom-bubble-spec') {
      const candidates = [
        path.join(__dirname, 'custom-bubble-spec.md'),
        path.join(__dirname, '..', '自定义气泡样式导入规范.md'),
      ];
      let text = '# 自定义气泡样式导入规范\n\n支持导入透明背景 PNG/WebP（九宫格 nineSlice 或 stretch），或导入标准 `langbai-custom-bubble-pack` JSON 分享包。';
      for (const candidate of candidates) {
        try {
          text = fs.readFileSync(candidate, 'utf8');
          break;
        } catch {
          // Try next.
        }
      }
      return {
        jsonrpc: '2.0',
        id,
        result: {
          contents: [{ uri, mimeType: 'text/markdown', text }],
        },
      };
    }
    return {
      jsonrpc: '2.0',
      id,
      error: { code: -32002, message: `未知资源 URI：${uri}` },
    };
  }
  if (method === 'tools/call') {
    const tool = params?.name;
    const meta = readJsonSafe(BRIDGE_META_PATH);
    if (tool === 'list_projects' && meta?.userDataDir) {
      const catalog = readCatalogSafe(meta.userDataDir);
      return {
        jsonrpc: '2.0',
        id,
        result: {
          content: [{
            type: 'text',
            text: JSON.stringify({
              offlineRead: true,
              note: '桌面端当前未运行，已离线读取本地工程目录；打开软件后可执行全部编辑操作。',
              projects: catalog,
            }, null, 2),
          }],
          isError: false,
        },
      };
    }
    if (tool === 'get_agent_activity_log' && meta?.userDataDir) {
      const raw = readJsonSafe(path.join(meta.userDataDir, 'agent-activity.json'));
      const allEntries = Array.isArray(raw?.entries) ? raw.entries : [];
      const limit = Math.max(1, Math.min(500, Number(params?.arguments?.limit || 50)));
      const onlyMutations = params?.arguments?.onlyMutations === true;
      const filterTool = params?.arguments?.tool ? String(params.arguments.tool) : null;
      const filtered = allEntries
        .filter((entry) => (!onlyMutations || entry.isMutation) && (!filterTool || entry.tool === filterTool))
        .slice(0, limit);
      return {
        jsonrpc: '2.0',
        id,
        result: {
          content: [{
            type: 'text',
            text: JSON.stringify({
              offlineRead: true,
              total: allEntries.length,
              returned: filtered.length,
              entries: filtered,
            }, null, 2),
          }],
          isError: false,
        },
      };
    }
    return {
      jsonrpc: '2.0',
      id,
      result: {
        content: [{
          type: 'text',
          text:
            '错误：无法连接到「浪白漫画字幕工坊」桌面端（本地 MCP 桥接未启动）。\n'
            + '请先打开「浪白漫画字幕工坊」桌面应用，并确认「设置 → AI / MCP 外部 Agent 接入」已开启后重试。',
        }],
        isError: true,
      },
    };
  }
  return {
    jsonrpc: '2.0',
    id: id ?? null,
    error: {
      code: -32001,
      message: '浪白漫画字幕工坊桌面端未运行，请先启动软件后重试。',
    },
  };
}

async function handleLine(line) {
  const trimmed = line.trim();
  if (!trimmed) return;
  let request;
  try {
    request = JSON.parse(trimmed);
  } catch (error) {
    writeResponse({
      jsonrpc: '2.0',
      id: null,
      error: { code: -32700, message: `Invalid JSON: ${error.message}` },
    });
    return;
  }

  if (request?.method === 'initialize' && request?.params?.clientInfo?.name) {
    clientName = String(request.params.clientInfo.name);
  }
  if (
    request?.method === 'notifications/initialized'
    || request?.method === 'notifications/cancelled'
    || (request?.id === undefined && String(request?.method || '').startsWith('notifications/'))
  ) {
    return;
  }

  const correlateResponse = (response) => {
    if (
      response
      && typeof response === 'object'
      && !Array.isArray(response)
      && request.id !== undefined
      && (response.id === null || response.id === undefined)
    ) {
      return { ...response, id: request.id };
    }
    return response;
  };

  const endpoint = resolveBridgeEndpoint();
  try {
    const response = await postJsonRpc(endpoint, request);
    if (response !== null && request.id !== undefined) {
      writeResponse(correlateResponse(response));
    }
  } catch (error) {
    const code = error?.code || '';
    const isOffline = code === 'ECONNREFUSED' || code === 'ENOENT';
    if (isOffline) {
      // Refresh bridge.json once in case the desktop app changed MCP port within the 3s cache window.
      // Only retry safe non-mutating requests or before any connection was established (ECONNREFUSED).
      cachedBridgeEndpoint = null;
      cachedBridgeAt = 0;
      const refreshedEndpoint = resolveBridgeEndpoint();
      if (refreshedEndpoint !== endpoint) {
        try {
          const retryResponse = await postJsonRpc(refreshedEndpoint, request);
          if (retryResponse !== null && request.id !== undefined) {
            writeResponse(correlateResponse(retryResponse));
          }
          return;
        } catch {
          cachedBridgeEndpoint = null;
          cachedBridgeAt = 0;
        }
      }
      if (request.id !== undefined) {
        writeResponse(offlineFallback(request));
      }
      return;
    }
    if (request.id !== undefined) {
      writeResponse({
        jsonrpc: '2.0',
        id: request.id,
        error: {
          code: -32000,
          message: `MCP 桥接调用失败：${error?.message || error}`,
        },
      });
    }
  }
}

const rl = readline.createInterface({
  input: process.stdin,
  crlfDelay: Infinity,
});

// Serialize requests in arrival order to keep stdio framing deterministic.
let chain = Promise.resolve();
rl.on('line', (line) => {
  chain = chain.then(() => handleLine(line)).catch((error) => {
    process.stderr.write(`[langbai-mcp] ${error?.message || error}\n`);
  });
});

rl.on('close', () => {
  chain.finally(() => process.exit(0));
});
