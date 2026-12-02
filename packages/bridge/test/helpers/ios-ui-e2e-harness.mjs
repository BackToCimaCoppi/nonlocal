#!/usr/bin/env node
import { execFile, spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { chmodSync, mkdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const THIS_SCRIPT = fileURLToPath(import.meta.url);

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function parseArg(flag) {
  const idx = process.argv.indexOf(flag);
  if (idx === -1 || idx + 1 >= process.argv.length) return null;
  return process.argv[idx + 1];
}

function readRequestBody(req) {
  return new Promise((resolve) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', () => resolve(''));
  });
}

function httpPostJson(urlString, bodyObj = {}) {
  return new Promise((resolve, reject) => {
    const u = new URL(urlString);
    const payload = JSON.stringify(bodyObj);
    const req = http.request(
      {
        hostname: u.hostname,
        port: u.port,
        path: `${u.pathname}${u.search}`,
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'Content-Length': Buffer.byteLength(payload),
        },
        timeout: 10_000,
      },
      (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          let json = null;
          try {
            json = text ? JSON.parse(text) : null;
          } catch {
            json = null;
          }
          resolve({ statusCode: res.statusCode || 0, text, json });
        });
      }
    );
    req.on('timeout', () => {
      req.destroy(new Error(`HTTP timeout calling ${urlString}`));
    });
    req.on('error', reject);
    req.end(payload);
  });
}

function extractPromptText(params) {
  const prompt = params?.prompt;
  if (typeof prompt === 'string') return prompt;
  if (!Array.isArray(prompt)) return '';
  const parts = [];
  for (const item of prompt) {
    if (typeof item === 'string') {
      parts.push(item);
    } else if (item && typeof item === 'object') {
      if (typeof item.text === 'string') parts.push(item.text);
      else if (item.content && typeof item.content.text === 'string') parts.push(item.content.text);
    }
  }
  return parts.join('\n');
}

function buildInitialModes() {
  return {
    currentModeId: 'accept-edits',
    availableModes: [
      { id: 'accept-edits', name: 'Accept Edits' },
      { id: 'auto', name: 'Auto' },
      { id: 'plan', name: 'Plan' },
      { id: 'default', name: 'Default' },
    ],
  };
}

function buildInitialModels() {
  return {
    currentModelId: 'gemini-4-hydrogen-xhigh',
    availableModels: [
      { modelId: 'gemini-4-hydrogen-xhigh', name: 'Gemini 4 Hydrogen (XHigh)' },
      { modelId: 'gpt-5', name: 'GPT-5' },
    ],
  };
}

function buildInitialConfigOptions() {
  return [
    {
      id: 'model',
      name: 'Model',
      category: 'model',
      type: 'select',
      currentValue: 'gemini-4-hydrogen-xhigh',
      options: [
        { value: 'gemini-4-hydrogen-xhigh', name: 'Gemini 4 Hydrogen (XHigh)' },
        { value: 'gpt-5', name: 'GPT-5' },
      ],
    },
    {
      id: 'thought_level',
      name: 'Thinking',
      type: 'select',
      currentValue: 'xhigh',
      options: [
        { value: 'xhigh', name: 'XHigh' },
        { value: 'high', name: 'High' },
        { value: 'low', name: 'Low' },
      ],
    },
  ];
}

function buildShortModelEmptyThoughtConfigOptions() {
  return [
    {
      id: 'model',
      name: 'Model',
      category: 'model',
      type: 'select',
      currentValue: 'gpt-5',
      options: [
        { value: 'gemini-4-hydrogen-xhigh', name: 'Gemini 4 Hydrogen (XHigh)' },
        { value: 'gpt-5', name: 'GPT-5' },
      ],
    },
  ];
}

function buildAvailableCommands() {
  return [
    { name: 'goal-charter', description: 'Create a goal execution charter' },
    { name: 'plan-goal', description: 'Plan and execute a lightweight goal' },
    { name: 'compact', description: 'Compact the current conversation' },
  ];
}

function buildMultiScreenMermaidReply() {
  const paragraphs = [];
  for (let i = 1; i <= 25; i++) {
    const num = String(i).padStart(2, '0');
    paragraphs.push(
      `PARAGRAPH_${num}: Detailed technical walkthrough section ${num} for multi-screen iOS UI verification. ` +
        `This block intentionally carries sufficient prose across multiple wrapped lines so the rendered chat list extends well beyond several mobile screen heights.`
    );
  }
  const mermaidBlock = [
    '```mermaid',
    'graph TD',
    'A[Start] --> B[End]',
    '```',
  ].join('\n');
  const tail =
    'MERMAID_TAIL_MARKER: Closing markdown paragraph rendered beneath the Mermaid diagram while streaming remains active.';
  return `${paragraphs.join('\n\n')}\n\n${mermaidBlock}\n\n${tail}`;
}

// ============================================================================
// Mode 1: Fake Controllable ACP Stdio Worker (--acp-stdio-worker)
// ============================================================================
async function runAcpStdioWorker() {
  const parentControlUrl = parseArg('--control-url');
  let promptMode = 'default';
  let activeSessionId = null;
  let sessionSeq = 0;

  /** @type {Map<string, { sessionId: string, cwd: string, updatedAt: string, modes: any, models: any, configOptions: any[], history: Array<{ kind: 'user' | 'agent', text: string }> }>} */
  const sessions = new Map();

  /** @type {{ id: any, sessionId: string, accumulated: string } | null} */
  let pendingDropPrompt = null;

  /** @type {{ id: any, sessionId: string, accumulated: string } | null} */
  let pendingStreamingPrompt = null;

  function sendJson(obj) {
    process.stdout.write(`${JSON.stringify(obj)}\n`);
  }

  function emitSessionUpdate(sessionId, update) {
    sendJson({
      jsonrpc: '2.0',
      method: 'session/update',
      params: {
        sessionId,
        update,
      },
    });
  }

  function getTargetSession() {
    if (activeSessionId && sessions.has(activeSessionId)) {
      return sessions.get(activeSessionId);
    }
    const iter = sessions.values();
    let last = null;
    for (const s of iter) last = s;
    return last;
  }

  function createSessionRecord(sessionId, cwd) {
    const rec = {
      sessionId,
      cwd: cwd || process.cwd(),
      updatedAt: new Date().toISOString(),
      modes: buildInitialModes(),
      models: buildInitialModels(),
      configOptions: buildInitialConfigOptions(),
      history: [],
    };
    sessions.set(sessionId, rec);
    activeSessionId = sessionId;
    return rec;
  }

  // Start worker-local HTTP control endpoint
  const workerServer = http.createServer(async (req, res) => {
    const url = new URL(req.url || '/', 'http://127.0.0.1');
    const rawBody = await readRequestBody(req);
    let body = {};
    try {
      body = rawBody ? JSON.parse(rawBody) : {};
    } catch {
      body = {};
    }

    const sendRes = (statusCode, payload) => {
      const json = JSON.stringify(payload);
      res.writeHead(statusCode, {
        'Content-Type': 'application/json',
        'Content-Length': Buffer.byteLength(json),
      });
      res.end(json);
    };

    if (req.method === 'POST' && url.pathname === '/_worker/set-mode') {
      if (typeof body.mode === 'string') {
        promptMode = body.mode;
      }
      sendRes(200, { ok: true, mode: promptMode });
      return;
    }

    if (req.method === 'POST' && url.pathname === '/_worker/set-short-model-and-empty-thought') {
      const sess = getTargetSession();
      if (!sess) {
        sendRes(200, { ok: true, handled: false });
        return;
      }
      sess.configOptions = buildShortModelEmptyThoughtConfigOptions();
      sess.models = {
        ...sess.models,
        currentModelId: 'gpt-5',
      };
      emitSessionUpdate(sess.sessionId, {
        sessionUpdate: 'config_option_update',
        configOptions: sess.configOptions,
      });
      sendRes(200, { ok: true, handled: true, sessionId: sess.sessionId });
      return;
    }

    if (req.method === 'POST' && url.pathname === '/_worker/emit-usage-update') {
      const sess = getTargetSession();
      if (!sess) {
        sendRes(200, { ok: true, handled: false });
        return;
      }
      emitSessionUpdate(sess.sessionId, {
        sessionUpdate: 'usage_update',
        used: 42000,
        size: 100000,
        cost: {
          amount: 0.0012,
          currency: 'USD',
        },
      });
      sendRes(200, { ok: true, handled: true, sessionId: sess.sessionId });
      return;
    }

    if (req.method === 'POST' && url.pathname === '/_worker/finish-drop-buffer') {
      if (!pendingDropPrompt) {
        sendRes(200, { ok: true, handled: false });
        return;
      }
      const held = pendingDropPrompt;
      pendingDropPrompt = null;
      const sess = sessions.get(held.sessionId);

      const seg2 = 'SEG2_BUFFERED_OFFLINE\n';
      const seg3 = 'SEG3_AFTER_RESUME\n';
      emitSessionUpdate(held.sessionId, {
        sessionUpdate: 'agent_message_chunk',
        content: { type: 'text', text: seg2 },
      });
      await sleep(80);
      emitSessionUpdate(held.sessionId, {
        sessionUpdate: 'agent_message_chunk',
        content: { type: 'text', text: seg3 },
      });
      if (sess) {
        sess.history.push({ kind: 'agent', text: held.accumulated + seg2 + seg3 });
        sess.updatedAt = new Date().toISOString();
      }
      sendJson({
        jsonrpc: '2.0',
        id: held.id,
        result: { stopReason: 'end_turn' },
      });
      sendRes(200, { ok: true, handled: true, sessionId: held.sessionId });
      return;
    }

    if (req.method === 'POST' && url.pathname === '/_worker/stream-append-and-finish') {
      if (!pendingStreamingPrompt) {
        sendRes(200, { ok: true, handled: false });
        return;
      }
      const held = pendingStreamingPrompt;
      pendingStreamingPrompt = null;
      const sess = sessions.get(held.sessionId);

      const extras = [
        '\n\nSTREAM_EXTRA_1: First appended streaming paragraph while scrolled away from bottom.\n',
        '\nSTREAM_EXTRA_2: Second appended streaming paragraph verifying auto-scroll stays paused.\n',
        '\nSTREAM_EXTRA_3: Third appended streaming paragraph immediately before turn completion.\n',
      ];
      let appended = '';
      for (const chunk of extras) {
        emitSessionUpdate(held.sessionId, {
          sessionUpdate: 'agent_message_chunk',
          content: { type: 'text', text: chunk },
        });
        appended += chunk;
        await sleep(60);
      }
      if (sess) {
        sess.history.push({ kind: 'agent', text: held.accumulated + appended });
        sess.updatedAt = new Date().toISOString();
      }
      sendJson({
        jsonrpc: '2.0',
        id: held.id,
        result: { stopReason: 'end_turn' },
      });
      sendRes(200, { ok: true, handled: true, sessionId: held.sessionId });
      return;
    }

    sendRes(404, { ok: false, error: 'Not found' });
  });

  await new Promise((resolve, reject) => {
    workerServer.once('error', reject);
    workerServer.listen(0, '127.0.0.1', () => resolve());
  });
  const workerAddr = workerServer.address();
  const workerPort = typeof workerAddr === 'object' && workerAddr ? workerAddr.port : 0;

  if (parentControlUrl) {
    try {
      const reg = await httpPostJson(`${parentControlUrl}/_internal/register-worker`, {
        port: workerPort,
        pid: process.pid,
        cwd: process.cwd(),
      });
      if (reg.json && typeof reg.json.mode === 'string') {
        promptMode = reg.json.mode;
      }
    } catch {
      // ignore if parent exited
    }
  }

  function handleLine(line) {
    let msg;
    try {
      msg = JSON.parse(line);
    } catch {
      return;
    }

    if (msg.method === 'initialize') {
      sendJson({
        jsonrpc: '2.0',
        id: msg.id,
        result: {
          protocolVersion: 1,
          agentInfo: { name: 'nonlocal-ui-e2e-agent', version: '1.0.0' },
          agentCapabilities: {
            loadSession: true,
            promptCapabilities: { image: true },
          },
        },
      });
      return;
    }

    if (msg.method === 'session/new' || msg.method === 'session/create') {
      sessionSeq += 1;
      const sid = msg.params?.forcedId || `e2e-sess-${process.pid}-${sessionSeq}`;
      const rec = createSessionRecord(sid, msg.params?.cwd || process.cwd());
      sendJson({
        jsonrpc: '2.0',
        id: msg.id,
        result: {
          sessionId: rec.sessionId,
          cwd: rec.cwd,
          modes: rec.modes,
          models: rec.models,
          configOptions: rec.configOptions,
        },
      });
      // Emit available_commands_update shortly after session/new (do NOT emit usage_update yet for AC-54).
      setTimeout(() => {
        emitSessionUpdate(rec.sessionId, {
          sessionUpdate: 'available_commands_update',
          availableCommands: buildAvailableCommands(),
        });
      }, 30);
      return;
    }

    if (msg.method === 'session/load' || msg.method === 'session/resume') {
      const sid = msg.params?.sessionId || `e2e-load-${Date.now()}`;
      const rec = sessions.get(sid) || createSessionRecord(sid, msg.params?.cwd || process.cwd());
      activeSessionId = rec.sessionId;
      for (const entry of rec.history) {
        emitSessionUpdate(rec.sessionId, {
          sessionUpdate: entry.kind === 'user' ? 'user_message_chunk' : 'agent_message_chunk',
          content: { type: 'text', text: entry.text },
        });
      }
      sendJson({
        jsonrpc: '2.0',
        id: msg.id,
        result: {
          sessionId: rec.sessionId,
          cwd: rec.cwd,
          modes: rec.modes,
          models: rec.models,
          configOptions: rec.configOptions,
        },
      });
      setTimeout(() => {
        emitSessionUpdate(rec.sessionId, {
          sessionUpdate: 'available_commands_update',
          availableCommands: buildAvailableCommands(),
        });
      }, 30);
      return;
    }

    if (msg.method === 'session/list') {
      const list = Array.from(sessions.values()).map((s) => ({
        sessionId: s.sessionId,
        cwd: s.cwd,
        updatedAt: s.updatedAt,
      }));
      sendJson({
        jsonrpc: '2.0',
        id: msg.id,
        result: { sessions: list },
      });
      return;
    }

    if (msg.method === 'session/set_mode') {
      const sid = msg.params?.sessionId;
      const modeId = msg.params?.modeId;
      const rec = sid ? sessions.get(sid) : null;
      if (rec && typeof modeId === 'string' && modeId) {
        rec.modes = { ...rec.modes, currentModeId: modeId };
        emitSessionUpdate(rec.sessionId, {
          sessionUpdate: 'current_mode_update',
          currentModeId: modeId,
        });
      }
      if (msg.id !== undefined) sendJson({ jsonrpc: '2.0', id: msg.id, result: {} });
      return;
    }

    if (msg.method === 'session/set_config_option') {
      const sid = msg.params?.sessionId;
      const configId = msg.params?.configId;
      const value = msg.params?.value;
      const rec = sid ? sessions.get(sid) : null;
      if (rec && typeof configId === 'string') {
        rec.configOptions = rec.configOptions.map((opt) =>
          opt.id === configId ? { ...opt, currentValue: value } : opt
        );
        emitSessionUpdate(rec.sessionId, {
          sessionUpdate: 'config_option_update',
          configOptions: rec.configOptions,
        });
      }
      if (msg.id !== undefined) sendJson({ jsonrpc: '2.0', id: msg.id, result: {} });
      return;
    }

    if (msg.method === 'session/set_model') {
      const sid = msg.params?.sessionId;
      const modelId = msg.params?.modelId;
      const rec = sid ? sessions.get(sid) : null;
      if (rec && typeof modelId === 'string') {
        rec.models = { ...rec.models, currentModelId: modelId };
      }
      if (msg.id !== undefined) sendJson({ jsonrpc: '2.0', id: msg.id, result: {} });
      return;
    }

    if (msg.method === 'session/cancel') {
      if (pendingStreamingPrompt && pendingStreamingPrompt.sessionId === msg.params?.sessionId) {
        const held = pendingStreamingPrompt;
        pendingStreamingPrompt = null;
        sendJson({ jsonrpc: '2.0', id: held.id, result: { stopReason: 'cancelled' } });
      }
      if (pendingDropPrompt && pendingDropPrompt.sessionId === msg.params?.sessionId) {
        const held = pendingDropPrompt;
        pendingDropPrompt = null;
        sendJson({ jsonrpc: '2.0', id: held.id, result: { stopReason: 'cancelled' } });
      }
      if (msg.id !== undefined) sendJson({ jsonrpc: '2.0', id: msg.id, result: {} });
      return;
    }

    if (msg.method === 'session/prompt') {
      const sid = msg.params?.sessionId || activeSessionId;
      if (sid) activeSessionId = sid;
      const rec = sid ? sessions.get(sid) : null;
      const promptText = extractPromptText(msg.params);

      // Mode: inject-send-failure -> return JSON-RPC error while keeping WS online (AC-59)
      if (promptMode === 'inject-send-failure') {
        sendJson({
          jsonrpc: '2.0',
          id: msg.id,
          error: {
            code: -32000,
            message: 'Injected E2E send failure',
          },
        });
        return;
      }

      if (rec) {
        rec.history.push({ kind: 'user', text: promptText });
        rec.updatedAt = new Date().toISOString();
      }

      // Mode: streaming-mermaid -> multi-screen prose + Mermaid + tail, hold turn active (AC-57 / AC-58)
      if (promptMode === 'streaming-mermaid') {
        const fullInitial = buildMultiScreenMermaidReply();
        emitSessionUpdate(sid, {
          sessionUpdate: 'agent_message_chunk',
          content: { type: 'text', text: fullInitial },
        });
        pendingStreamingPrompt = {
          id: msg.id,
          sessionId: sid,
          accumulated: fullInitial,
        };
        return;
      }

      // Reconnect/buffer flow triggered by "Verify reconnect flow"
      if (promptText.includes('Verify reconnect flow')) {
        emitSessionUpdate(sid, {
          sessionUpdate: 'session_info_update',
          title: 'E2E Session 1',
        });
        emitSessionUpdate(sid, {
          sessionUpdate: 'agent_thought_chunk',
          content: { type: 'text', text: 'Hidden E2E thought' },
        });
        emitSessionUpdate(sid, {
          sessionUpdate: 'tool_call',
          toolCallId: 'tc-e2e-hidden',
          title: 'Hidden E2E tool',
          status: 'completed',
        });
        const seg1 = 'SEG1_BEFORE_DROP\n';
        emitSessionUpdate(sid, {
          sessionUpdate: 'agent_message_chunk',
          content: { type: 'text', text: seg1 },
        });
        pendingDropPrompt = {
          id: msg.id,
          sessionId: sid,
          accumulated: seg1,
        };
        return;
      }

      // Default immediate reply
      const reply = `E2E_REPLY: ${promptText}`;
      emitSessionUpdate(sid, {
        sessionUpdate: 'agent_message_chunk',
        content: { type: 'text', text: reply },
      });
      if (rec) {
        rec.history.push({ kind: 'agent', text: reply });
        rec.updatedAt = new Date().toISOString();
      }
      sendJson({
        jsonrpc: '2.0',
        id: msg.id,
        result: { stopReason: 'end_turn' },
      });
      return;
    }

    if (msg.method === 'session/close') {
      if (msg.id !== undefined) sendJson({ jsonrpc: '2.0', id: msg.id, result: {} });
      return;
    }

    if (msg.id !== undefined) {
      sendJson({ jsonrpc: '2.0', id: msg.id, result: {} });
    }
  }

  let reqBuf = Buffer.alloc(0);
  process.stdin.on('data', (chunk) => {
    reqBuf = Buffer.concat([reqBuf, chunk]);
    let idx = reqBuf.indexOf(0x0a);
    while (idx !== -1) {
      const line = reqBuf.subarray(0, idx).toString('utf8').trim();
      reqBuf = reqBuf.subarray(idx + 1);
      if (line) handleLine(line);
      idx = reqBuf.indexOf(0x0a);
    }
  });

  const shutdownWorker = () => {
    try {
      workerServer.closeAllConnections?.();
      workerServer.close();
    } catch {
      // ignore
    }
    process.exit(0);
  };
  process.once('SIGTERM', shutdownWorker);
  process.once('SIGINT', shutdownWorker);
  process.stdin.on('end', shutdownWorker);
}

// ============================================================================
// Mode 2: Harness Controller + Real packages/bridge NonlocalGateway Host
// ============================================================================
async function runHarnessController() {
  const { createDefaultConfig } = await import('../../dist/config/schema.js');
  const { BaseAcpAdapter } = await import('../../dist/adapter/base-acp-adapter.js');
  const { WsServerTransport } = await import('../../dist/transport/ws-server-transport.js');
  const { NonlocalGateway } = await import('../../dist/gateway/gateway.js');
  const { StateStore } = await import('../../dist/store/state-store.js');
  const { SanitizedLogger } = await import('../../dist/log/logger.js');

  const simUdid = parseArg('--sim-udid') || process.env.NONLOCAL_UI_E2E_SIM_UDID || process.env.SIM_UDID || '';
  const explicitScreenshotDir = parseArg('--screenshot-dir') || process.env.NONLOCAL_UI_E2E_SCREENSHOT_DIR || '';
  const explicitCwd = parseArg('--cwd') || '';

  const randSuffix = randomBytes(4).toString('hex');
  const rootDir = join('/tmp', `nonlocal-ui-e2e-${process.pid}-${randSuffix}`);
  mkdirSync(rootDir, { recursive: true, mode: 0o700 });

  const stateDir = join(rootDir, 'state');
  mkdirSync(stateDir, { recursive: true, mode: 0o700 });

  let workspaceDir;
  if (explicitCwd) {
    mkdirSync(explicitCwd, { recursive: true });
    workspaceDir = realpathSync(explicitCwd);
  } else {
    const rawWorkspace = join(rootDir, 'workspace');
    mkdirSync(rawWorkspace, { recursive: true, mode: 0o700 });
    writeFileSync(join(rawWorkspace, 'README.md'), '# Isolated UI E2E Workspace\n', 'utf8');
    workspaceDir = realpathSync(rawWorkspace);
  }

  const screenshotDir = explicitScreenshotDir || join(rootDir, 'screenshots');
  mkdirSync(screenshotDir, { recursive: true, mode: 0o700 });

  // Dynamic random >=32B Bearer token with 0600 permissions
  const token = randomBytes(32).toString('hex');
  const tokenFile = join(rootDir, 'bearer.token');
  writeFileSync(tokenFile, `${token}\n`, { encoding: 'utf8', mode: 0o600 });
  chmodSync(tokenFile, 0o600);

  let currentMode = 'default';
  /** @type {Array<{ port: number, pid: number, cwd: string }>} */
  const registeredWorkers = [];
  let activeClientConn = null;
  let activeClientCloseResolve = null;

  async function forwardToWorkers(path, body = {}, requireHandled = false) {
    const candidates = [...registeredWorkers].reverse();
    let lastError = null;
    for (const worker of candidates) {
      try {
        const resp = await httpPostJson(`http://127.0.0.1:${worker.port}${path}`, body);
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          if (!requireHandled || resp.json?.handled === true) {
            return resp.json || { ok: true };
          }
        }
      } catch (err) {
        lastError = err;
      }
    }
    if (requireHandled) {
      throw lastError || new Error(`No active worker handled ${path}`);
    }
    return { ok: true, workers: candidates.length };
  }

  function captureSimScreenshot(filename) {
    return new Promise((resolve, reject) => {
      if (!simUdid) {
        resolve({ ok: true, skipped: true, reason: 'no_sim_udid' });
        return;
      }
      const safeName = String(filename || '').trim();
      if (!safeName || !/^[A-Za-z0-9._-]+$/.test(safeName) || safeName.includes('..')) {
        reject(new Error(`Invalid screenshot filename: ${filename}`));
        return;
      }
      mkdirSync(screenshotDir, { recursive: true });
      const outPath = join(screenshotDir, safeName);
      execFile('xcrun', ['simctl', 'io', simUdid, 'screenshot', outPath], { timeout: 20_000 }, (err) => {
        if (err) {
          reject(err);
          return;
        }
        resolve({ ok: true, path: outPath });
      });
    });
  }

  let gatewayRef = null;
  let boundBridgePort = 0;

  // Control HTTP server on 127.0.0.1:0
  const controlServer = http.createServer(async (req, res) => {
    const url = new URL(req.url || '/', 'http://127.0.0.1');
    const rawBody = await readRequestBody(req);
    let body = {};
    try {
      body = rawBody ? JSON.parse(rawBody) : {};
    } catch {
      body = {};
    }

    const sendRes = (statusCode, payload) => {
      const json = JSON.stringify(payload);
      res.writeHead(statusCode, {
        'Content-Type': 'application/json',
        'Content-Length': Buffer.byteLength(json),
      });
      res.end(json);
    };

    try {
      if (req.method === 'GET' && url.pathname === '/health') {
        sendRes(200, {
          ok: true,
          mode: currentMode,
          bridgePort: boundBridgePort,
          workers: registeredWorkers.length,
        });
        return;
      }

      if (req.method === 'POST' && url.pathname === '/_internal/register-worker') {
        if (typeof body.port === 'number' && body.port > 0) {
          registeredWorkers.push({
            port: body.port,
            pid: Number(body.pid) || 0,
            cwd: String(body.cwd || ''),
          });
        }
        sendRes(200, { ok: true, mode: currentMode });
        return;
      }

      if (req.method === 'POST' && url.pathname === '/set-short-model-and-empty-thought') {
        const result = await forwardToWorkers('/_worker/set-short-model-and-empty-thought', {}, true);
        sendRes(200, result);
        return;
      }

      if (req.method === 'POST' && url.pathname === '/emit-usage-update') {
        const result = await forwardToWorkers('/_worker/emit-usage-update', {}, true);
        sendRes(200, result);
        return;
      }

      if (req.method === 'POST' && url.pathname === '/capture-toolbar-screenshot') {
        const result = await captureSimScreenshot('toolbar.png');
        sendRes(200, result);
        return;
      }

      if (req.method === 'POST' && url.pathname === '/capture-slash-suggestions-screenshot') {
        const result = await captureSimScreenshot('slash-suggestions.png');
        sendRes(200, result);
        return;
      }

      if (req.method === 'POST' && url.pathname === '/clear-sim-pasteboard') {
        if (!simUdid) {
          sendRes(200, { ok: true, skipped: true });
          return;
        }
        await new Promise((resolve, reject) => {
          const proc = spawn('xcrun', ['simctl', 'pbcopy', simUdid], { stdio: ['pipe', 'ignore', 'pipe'] });
          proc.on('error', reject);
          proc.on('close', (code) => {
            if (code === 0) resolve();
            else reject(new Error(`simctl pbcopy exited with code ${code}`));
          });
          proc.stdin.end('');
        });
        sendRes(200, { ok: true });
        return;
      }

      if (req.method === 'GET' && url.pathname === '/read-sim-pasteboard') {
        if (!simUdid) {
          sendRes(200, { ok: true, skipped: true, text: '' });
          return;
        }
        const text = await new Promise((resolve, reject) => {
          execFile('xcrun', ['simctl', 'pbpaste', simUdid], { timeout: 10_000, maxBuffer: 4 * 1024 * 1024 }, (err, stdout) => {
            if (err) reject(err);
            else resolve(stdout ?? '');
          });
        });
        sendRes(200, { ok: true, text });
        return;
      }

      if (req.method === 'POST' && url.pathname === '/capture-named-screenshot') {
        const name = url.searchParams.get('name') || '';
        const result = await captureSimScreenshot(name);
        sendRes(200, result);
        return;
      }

      if (req.method === 'POST' && url.pathname === '/drop-and-buffer') {
        await dropActiveClient();
        const result = await forwardToWorkers('/_worker/finish-drop-buffer', {}, true);
        // Allow gateway stdout reader + SessionSyncManager to ingest buffered offline events
        await sleep(120);
        sendRes(200, result);
        return;
      }

      if (req.method === 'POST' && url.pathname === '/mode/streaming-mermaid') {
        currentMode = 'streaming-mermaid';
        for (const w of registeredWorkers) {
          await httpPostJson(`http://127.0.0.1:${w.port}/_worker/set-mode`, { mode: currentMode }).catch(() => {});
        }
        sendRes(200, { ok: true, mode: currentMode });
        return;
      }

      if (req.method === 'POST' && url.pathname === '/stream-append-and-finish') {
        const result = await forwardToWorkers('/_worker/stream-append-and-finish', {}, true);
        await sleep(100);
        sendRes(200, result);
        return;
      }

      if (req.method === 'POST' && url.pathname === '/mode/inject-send-failure') {
        currentMode = 'inject-send-failure';
        for (const w of registeredWorkers) {
          await httpPostJson(`http://127.0.0.1:${w.port}/_worker/set-mode`, { mode: currentMode }).catch(() => {});
        }
        sendRes(200, { ok: true, mode: currentMode });
        return;
      }

      if (req.method === 'POST' && url.pathname === '/mode/default') {
        currentMode = 'default';
        for (const w of registeredWorkers) {
          await httpPostJson(`http://127.0.0.1:${w.port}/_worker/set-mode`, { mode: currentMode }).catch(() => {});
        }
        sendRes(200, { ok: true, mode: currentMode });
        return;
      }

      sendRes(404, { ok: false, error: `Unknown control endpoint: ${url.pathname}` });
    } catch (err) {
      sendRes(500, { ok: false, error: err instanceof Error ? err.message : String(err) });
    }
  });

  await new Promise((resolve, reject) => {
    controlServer.once('error', reject);
    controlServer.listen(0, '127.0.0.1', () => resolve());
  });
  const controlAddr = controlServer.address();
  const controlPort = typeof controlAddr === 'object' && controlAddr ? controlAddr.port : 0;
  const controlURL = `http://127.0.0.1:${controlPort}`;

  const cfg = createDefaultConfig(process.env, workspaceDir);
  cfg.server.host = '127.0.0.1';
  cfg.server.port = 0;
  cfg.server.allowNonLoopback = false;
  cfg.state.dir = stateDir;
  cfg.state.logFile = join(stateDir, 'bridge.log');
  cfg.security.tokenFile = tokenFile;
  cfg.adapter.type = 'generic-acp';
  cfg.adapter.command = process.execPath;
  cfg.adapter.args = [THIS_SCRIPT, '--acp-stdio-worker', '--control-url', controlURL];
  cfg.adapter.fallbackCwd = workspaceDir;
  cfg.adapter.defaultModel = '';
  cfg.adapter.defaultThoughtLevel = '';
  cfg.titleSummary.enabled = false;

  const logger = new SanitizedLogger({
    logFile: cfg.state.logFile,
    redactSecrets: [token],
  });
  const store = new StateStore({ stateDir: cfg.state.dir });
  const adapter = new BaseAcpAdapter({
    adapterConfig: cfg.adapter,
    syncConfig: cfg.sync,
    logger,
  });

  const realTransport = new WsServerTransport({
    host: '127.0.0.1',
    port: 0,
    allowNonLoopback: false,
    expectedToken: token,
    maxFrameBytes: cfg.server.maxFrameBytes,
    pingIntervalMs: cfg.server.pingIntervalMs,
    pongTimeoutMs: cfg.server.pongTimeoutMs,
    rateLimit: cfg.security.rateLimit,
    getHealthState: () => gatewayRef?.getHealthState() ?? { childAlive: adapter.isHealthy(), activeClient: false },
    logger,
  });

  const trackingTransport = {
    start: () => realTransport.start(),
    stop: () => realTransport.stop(),
    onConnection(handler) {
      realTransport.onConnection((conn) => {
        activeClientConn = conn;
        conn.onClose(() => {
          if (activeClientConn === conn) {
            activeClientConn = null;
          }
          if (activeClientCloseResolve) {
            const resolveFn = activeClientCloseResolve;
            activeClientCloseResolve = null;
            resolveFn();
          }
        });
        handler(conn);
      });
    },
  };

  async function dropActiveClient() {
    const conn = activeClientConn;
    if (!conn || !conn.isOpen()) return;
    const closedPromise = new Promise((resolve) => {
      activeClientCloseResolve = resolve;
    });
    try {
      conn.close(1001, 'e2e_drop_and_buffer');
    } catch {
      // ignore
    }
    // Backgrounded simulator sockets may suspend close handshake; hard terminate after short grace window
    const timer = setTimeout(() => {
      if (conn.isOpen()) {
        try {
          conn.ws?.terminate?.();
        } catch {
          // ignore
        }
      }
    }, 80);
    await Promise.race([closedPromise, sleep(400)]);
    clearTimeout(timer);
    if (conn.isOpen()) {
      try {
        conn.ws?.terminate?.();
      } catch {
        // ignore
      }
      await sleep(50);
    }
  }

  const gateway = new NonlocalGateway({
    config: cfg,
    transport: trackingTransport,
    adapter,
    store,
    logger,
  });
  gatewayRef = gateway;

  let cleaningUp = false;
  const cleanup = async (signalName, exitCode = 0) => {
    if (cleaningUp) return;
    cleaningUp = true;
    try {
      controlServer.closeAllConnections?.();
      controlServer.close();
    } catch {
      // ignore
    }
    try {
      await gateway.stop(signalName);
    } catch {
      // ignore
    }
    try {
      rmSync(rootDir, { recursive: true, force: true });
    } catch {
      // ignore
    }
    process.exit(exitCode);
  };

  process.once('SIGTERM', () => void cleanup('SIGTERM', 0));
  process.once('SIGINT', () => void cleanup('SIGINT', 0));
  process.once('uncaughtException', (err) => {
    process.stderr.write(`ios-ui-e2e-harness uncaughtException: ${err?.stack || err}\n`);
    void cleanup('uncaughtException', 1);
  });
  process.once('unhandledRejection', (err) => {
    process.stderr.write(`ios-ui-e2e-harness unhandledRejection: ${err?.stack || err}\n`);
    void cleanup('unhandledRejection', 1);
  });

  const bound = await gateway.start();
  boundBridgePort = bound.port;

  const output = {
    host: `127.0.0.1:${bound.port}`,
    token,
    cwd: workspaceDir,
    controlURL,
    wsUrl: `ws://127.0.0.1:${bound.port}/acp`,
    stateDir,
    screenshotDir,
  };
  process.stdout.write(`${JSON.stringify(output)}\n`);
}

if (process.argv.includes('--acp-stdio-worker')) {
  await runAcpStdioWorker();
} else {
  await runHarnessController();
}
