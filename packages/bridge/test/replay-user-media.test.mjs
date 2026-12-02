import test from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, mkdtempSync, mkdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  AntigravityAdapter,
  defaultGenerateThumbnail,
  parseTranscriptUserTurns,
  enrichReplayEventsWithUserImages,
  ReplayUserMediaEnricher,
} from '../dist/adapter/antigravity-adapter.js';
import { createDefaultConfig } from '../dist/config/schema.js';
import { WsServerTransport } from '../dist/transport/ws-server-transport.js';
import { NonlocalGateway } from '../dist/gateway/gateway.js';
import { StateStore } from '../dist/store/state-store.js';
import { SanitizedLogger } from '../dist/log/logger.js';
import { connectWs } from './helpers/ws-client.mjs';
import { createTestToken, makeTempDir, rmTempDir } from './helpers/test-utils.mjs';

// Minimal valid 1x1 red PNG
const TINY_PNG = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC',
  'base64'
);

function makeSessionUpdateEvent(sessionId, update) {
  return {
    kind: 'notification',
    sessionId,
    canonicalCwd: '/tmp',
    replayInFlight: true,
    suppressConfigUpdate: false,
    suppressNotification: false,
    message: {
      jsonrpc: '2.0',
      method: 'session/update',
      params: {
        sessionId,
        update,
      },
    },
  };
}

test('parseTranscriptUserTurns extracts leading pure-image, text+image, consecutive pure-image turns and ignores system messages', () => {
  const jsonl = [
    JSON.stringify({
      step_index: 0,
      source: 'USER_EXPLICIT',
      type: 'USER_INPUT',
      content: '<USER_REQUEST>\n\n</USER_REQUEST>\n<ADDITIONAL_METADATA>ts</ADDITIONAL_METADATA>',
      media: [
        { mime_type: 'image/png', uri: '/tmp/brain/s1/.user_uploaded/a.png' },
        { mime_type: 'image/jpeg', uri: '/tmp/brain/s1/.user_uploaded/b.jpg' },
      ],
    }),
    JSON.stringify({ step_index: 1, type: 'PLANNER_RESPONSE', thinking: 'hmm', tool_calls: [{ name: 'read' }] }),
    JSON.stringify({ step_index: 2, type: 'PLANNER_RESPONSE', thinking: 'ok', content: 'Looks like two screenshots.' }),
    JSON.stringify({
      step_index: 3,
      source: 'SYSTEM',
      type: 'USER_INPUT',
      content: '<CONTEXT_SUMMARY>compacted</CONTEXT_SUMMARY>',
    }),
    JSON.stringify({
      step_index: 4,
      source: 'USER_EXPLICIT',
      type: 'USER_INPUT',
      content: '<USER_REQUEST>\nCheck this crab\n</USER_REQUEST>',
      media: [{ mime_type: 'image/jpeg', uri: '/tmp/brain/s1/.user_uploaded/crab.jpg' }],
    }),
    JSON.stringify({ step_index: 5, type: 'PLANNER_RESPONSE', content: 'Delicious crab!' }),
    JSON.stringify({
      step_index: 6,
      source: 'USER_EXPLICIT',
      type: 'USER_INPUT',
      content: '<USER_REQUEST>\n\n</USER_REQUEST>',
      media: [{ mime_type: 'image/png', uri: '/tmp/brain/s1/.user_uploaded/c.png' }],
    }),
    JSON.stringify({ step_index: 7, type: 'PLANNER_RESPONSE', content: 'Reply to pure image 2' }),
  ].join('\n');

  const turns = parseTranscriptUserTurns(jsonl);
  assert.equal(turns.length, 3);

  assert.equal(turns[0].userText, '');
  assert.equal(turns[0].media.length, 2);
  assert.equal(turns[0].assistantMessageCount, 1);
  assert.equal(turns[0].assistantThoughtCount, 2);
  assert.equal(turns[0].toolCallCount, 1);

  assert.equal(turns[1].userText, 'Check this crab');
  assert.equal(turns[1].media.length, 1);
  assert.equal(turns[1].assistantMessageCount, 1);

  assert.equal(turns[2].userText, '');
  assert.equal(turns[2].media.length, 1);
  assert.equal(turns[2].assistantMessageCount, 1);
});

test('enrichReplayEventsWithUserImages injects leading pure-image, text+image, and consecutive trailing pure-image turns in exact order', () => {
  const sid = 'sess-media-1';
  const turns = [
    // Turn 0: leading pure-image (like real agy acp omitting step 0)
    {
      userText: '',
      media: [{ mimeType: 'image/jpeg', uri: '/x/0.jpg' }],
      assistantMessageCount: 1,
      assistantThoughtCount: 1,
      toolCallCount: 0,
      assistantMessagePrefixes: ['Reply 0'],
    },
    // Turn 1: text + image
    {
      userText: 'Explain this photo',
      media: [{ mimeType: 'image/jpeg', uri: '/x/1.jpg' }],
      assistantMessageCount: 1,
      assistantThoughtCount: 0,
      toolCallCount: 0,
      assistantMessagePrefixes: ['Reply 1'],
    },
    // Turn 2: pure-image #1 after text turn
    {
      userText: '',
      media: [{ mimeType: 'image/jpeg', uri: '/x/2.jpg' }],
      assistantMessageCount: 1,
      assistantThoughtCount: 1,
      toolCallCount: 0,
      assistantMessagePrefixes: ['Reply 2'],
    },
    // Turn 3: pure-image #2 right after pure-image #1
    {
      userText: '',
      media: [{ mimeType: 'image/jpeg', uri: '/x/3.jpg' }],
      assistantMessageCount: 1,
      assistantThoughtCount: 0,
      toolCallCount: 0,
      assistantMessagePrefixes: ['Reply 3'],
    },
  ];

  // Upstream agy acp drops ALL images and omits user_message_chunk for Turns 0, 2, 3
  const rawEvents = [
    makeSessionUpdateEvent(sid, { sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: 't0' } }),
    makeSessionUpdateEvent(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Reply 0' } }),
    makeSessionUpdateEvent(sid, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'Explain this photo' } }),
    makeSessionUpdateEvent(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Reply 1' } }),
    makeSessionUpdateEvent(sid, { sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: 't2' } }),
    makeSessionUpdateEvent(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Reply 2' } }),
    makeSessionUpdateEvent(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Reply 3' } }),
  ];

  const resolved = new Map([
    [0, [{ mimeType: 'image/jpeg', data: 'THUMB_0' }]],
    [1, [{ mimeType: 'image/jpeg', data: 'THUMB_1' }]],
    [2, [{ mimeType: 'image/jpeg', data: 'THUMB_2' }]],
    [3, [{ mimeType: 'image/jpeg', data: 'THUMB_3' }]],
  ]);

  const enriched = enrichReplayEventsWithUserImages(rawEvents, turns, resolved, sid, '/tmp');
  const summary = enriched.map((ev) => {
    const u = ev.message.params.update;
    const c = u.content;
    return `${u.sessionUpdate}:${c.type}:${c.data ?? c.text ?? ''}`;
  });

  assert.deepEqual(summary, [
    'user_message_chunk:image:THUMB_0',
    'agent_thought_chunk:text:t0',
    'agent_message_chunk:text:Reply 0',
    'user_message_chunk:text:Explain this photo',
    'user_message_chunk:image:THUMB_1',
    'agent_message_chunk:text:Reply 1',
    'user_message_chunk:image:THUMB_2',
    'agent_thought_chunk:text:t2',
    'agent_message_chunk:text:Reply 2',
    'user_message_chunk:image:THUMB_3',
    'agent_message_chunk:text:Reply 3',
  ]);
});

test('enrichReplayEventsWithUserImages is idempotent when upstream already emits image blocks', () => {
  const sid = 'sess-idempotent';
  const turns = [
    {
      userText: 'With native image',
      media: [{ mimeType: 'image/jpeg', uri: '/x/1.jpg' }],
      assistantMessageCount: 1,
      assistantThoughtCount: 0,
      toolCallCount: 0,
      assistantMessagePrefixes: ['Done'],
    },
  ];
  const rawEvents = [
    makeSessionUpdateEvent(sid, {
      sessionUpdate: 'user_message_chunk',
      content: [
        { type: 'text', text: 'With native image' },
        { type: 'image', mimeType: 'image/jpeg', data: 'NATIVE_IMG' },
      ],
    }),
    makeSessionUpdateEvent(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Done' } }),
  ];
  const resolved = new Map([[0, [{ mimeType: 'image/jpeg', data: 'INJECTED' }]]]);
  const enriched = enrichReplayEventsWithUserImages(rawEvents, turns, resolved, sid, '/tmp');
  assert.equal(enriched.length, rawEvents.length);
});

test('ReplayUserMediaEnricher enforces strict brain-dir containment, caches thumbnails, and falls back safely', async () => {
  const root = mkdtempSync(join(tmpdir(), 'nonlocal-replay-media-test-'));
  try {
    const sid = 'sess-safe-1';
    const brainDir = join(root, 'brain', sid);
    const uploadDir = join(brainDir, '.user_uploaded');
    const logsDir = join(brainDir, '.system_generated', 'logs');
    mkdirSync(uploadDir, { recursive: true });
    mkdirSync(logsDir, { recursive: true });

    const validImg = join(uploadDir, 'valid.jpg');
    writeFileSync(validImg, Buffer.from([0xff, 0xd8, 0xff, 0xd9]));

    const outsideSecret = join(root, 'outside-secret.jpg');
    writeFileSync(outsideSecret, Buffer.from('SECRET_OUTSIDE_FILE'));

    const escapeLink = join(uploadDir, 'escape.jpg');
    symlinkSync(outsideSecret, escapeLink);

    const transcriptPath = join(logsDir, 'transcript.jsonl');
    writeFileSync(
      transcriptPath,
      [
        JSON.stringify({
          step_index: 0,
          source: 'USER_EXPLICIT',
          type: 'USER_INPUT',
          content: '<USER_REQUEST>\n\n</USER_REQUEST>',
          media: [
            { mime_type: 'image/jpeg', uri: validImg },
            { mime_type: 'image/jpeg', uri: escapeLink },
            { mime_type: 'image/jpeg', uri: outsideSecret },
          ],
        }),
      ].join('\n')
    );

    let generatorCalls = 0;
    const enricher = new ReplayUserMediaEnricher(async (filePath) => {
      generatorCalls += 1;
      assert.ok(filePath.endsWith('valid.jpg'), `generator must never be called for outside path: ${filePath}`);
      return { mimeType: 'image/jpeg', data: 'MOCK_THUMB_B64' };
    });

    const found = enricher.readTurnsWithMedia([root], sid);
    assert.ok(found);
    assert.equal(found.turns.length, 1);

    const firstMap = await enricher.resolveMediaBlocks(found.turns, found.sessionBrainRealDir);
    const blocks = firstMap.get(0);
    assert.ok(blocks);
    assert.equal(blocks.length, 3);
    assert.equal(blocks[0].data, 'MOCK_THUMB_B64');
    assert.equal(blocks[1].data, undefined, 'symlink escape must fall back to placeholder without reading');
    assert.equal(blocks[2].data, undefined, 'outside path must fall back to placeholder without reading');
    assert.equal(generatorCalls, 1);

    // Second resolve hits LRU cache without re-invoking generator
    const secondMap = await enricher.resolveMediaBlocks(found.turns, found.sessionBrainRealDir);
    assert.equal(secondMap.get(0)[0].data, 'MOCK_THUMB_B64');
    assert.equal(generatorCalls, 1);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test('End-to-end AntigravityAdapter session/load enriches omitted user images with real compressed thumbnails before RPC response', async () => {
  const root = makeTempDir('nonlocal-replay-media-e2e-');
  const sid = 'sess-e2e-media-1';
  const agyDataDir = join(root, 'agy-data');
  const uploadDir = join(agyDataDir, 'brain', sid, '.user_uploaded');
  const logsDir = join(agyDataDir, 'brain', sid, '.system_generated', 'logs');
  mkdirSync(uploadDir, { recursive: true });
  mkdirSync(logsDir, { recursive: true });

  const img1 = join(uploadDir, 'shot1.png');
  const img2 = join(uploadDir, 'shot2.png');
  writeFileSync(img1, TINY_PNG);
  writeFileSync(img2, TINY_PNG);

  // Verify real thumbnail generator produces decodable image data
  const directThumb = await defaultGenerateThumbnail(img1, 'image/png');
  assert.ok(directThumb.data && directThumb.data.length > 0, 'thumbnail generator should return base64 data');

  writeFileSync(
    join(logsDir, 'transcript.jsonl'),
    [
      JSON.stringify({
        step_index: 0,
        source: 'USER_EXPLICIT',
        type: 'USER_INPUT',
        content: '<USER_REQUEST>\n\n</USER_REQUEST>',
        media: [{ mime_type: 'image/png', uri: img1 }],
      }),
      JSON.stringify({ step_index: 1, type: 'PLANNER_RESPONSE', content: 'Saw image 1' }),
      JSON.stringify({
        step_index: 2,
        source: 'USER_EXPLICIT',
        type: 'USER_INPUT',
        content: '<USER_REQUEST>\nWhat is this?\n</USER_REQUEST>',
        media: [{ mime_type: 'image/png', uri: img2 }],
      }),
      JSON.stringify({ step_index: 3, type: 'PLANNER_RESPONSE', content: 'Saw image 2 with text' }),
    ].join('\n')
  );

  // Tiny fake ACP worker that drops ALL images during session/load (mirrors real agy acp)
  const fakeWorkerPath = join(root, 'fake-acp-worker.mjs');
  writeFileSync(
    fakeWorkerPath,
    `#!/usr/bin/env node
import readline from 'node:readline';
const rl = readline.createInterface({ input: process.stdin });
function send(obj) { process.stdout.write(JSON.stringify(obj) + '\\n'); }
rl.on('line', (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);
  if (msg.method === 'initialize') {
    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 1, agentInfo: { name: 'Fake', version: '1.0' }, agentCapabilities: { loadSession: true } } });
  } else if (msg.method === 'session/load') {
    const sid = msg.params.sessionId;
    send({ jsonrpc: '2.0', method: 'session/update', params: { sessionId: sid, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Saw image 1' } } } });
    send({ jsonrpc: '2.0', method: 'session/update', params: { sessionId: sid, update: { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'What is this?' } } } });
    send({ jsonrpc: '2.0', method: 'session/update', params: { sessionId: sid, update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Saw image 2 with text' } } } });
    send({ jsonrpc: '2.0', id: msg.id, result: { sessionId: sid } });
  }
});
`
  );
  chmodSync(fakeWorkerPath, 0o755);

  const token = createTestToken(64);
  const cfg = createDefaultConfig(process.env, root);
  cfg.state.dir = join(root, 'state');
  cfg.state.logFile = join(root, 'state', 'bridge.log');
  cfg.adapter.type = 'antigravity';
  cfg.adapter.command = fakeWorkerPath;
  cfg.adapter.args = [];
  cfg.adapter.fallbackCwd = root;
  cfg.adapter.antigravity.dataDirs = [agyDataDir];
  cfg.sync.loadSettleQuietMs = 20;
  cfg.sync.loadSettleMaxMs = 200;

  const store = new StateStore({ stateDir: cfg.state.dir });
  store.recordCreated({ sessionId: sid, cwd: root, title: 'Media Session' });
  const logger = new SanitizedLogger({ logFile: cfg.state.logFile, redactSecrets: [token] });
  const adapter = new AntigravityAdapter({ adapterConfig: cfg.adapter, syncConfig: cfg.sync, logger });
  const transport = new WsServerTransport({
    host: '127.0.0.1',
    port: 0,
    allowNonLoopback: false,
    expectedToken: token,
    maxFrameBytes: cfg.server.maxFrameBytes,
    pingIntervalMs: 25000,
    pongTimeoutMs: 60000,
    rateLimit: cfg.security.rateLimit,
    getHealthState: () => ({ childAlive: adapter.isHealthy(), activeClient: true }),
    logger,
  });
  const gw = new NonlocalGateway({ config: cfg, transport, adapter, store, logger });

  try {
    const { port } = await gw.start();
    const client = await connectWs(`ws://127.0.0.1:${port}/acp`, token);
    try {
      client.sendJson({
        jsonrpc: '2.0',
        id: 1,
        method: 'initialize',
        params: { protocolVersion: 1, clientCapabilities: {}, clientInfo: { name: 'test', version: '1.0' } },
      });
      const initRes = await client.waitFor((m) => m.id === 1);
      assert.ok(initRes.result);

      client.messages.length = 0;
      client.sendJson({
        jsonrpc: '2.0',
        id: 2,
        method: 'session/load',
        params: { sessionId: sid, cwd: root, mcpServers: [] },
      });
      const loadRes = await client.waitFor((m) => m.id === 2);
      assert.ok(loadRes.result);

      const updatesBeforeResponse = client.messages
        .filter((m) => m.method === 'session/update' && m.params?.sessionId === sid)
        .map((m) => m.params.update);

      const sequence = updatesBeforeResponse.map((u) => {
        const c = u.content;
        if (c?.type === 'image') {
          return `user_image:${c.mimeType}:${c.data ? 'has_data' : 'no_data'}`;
        }
        return `${u.sessionUpdate}:${c?.text ?? ''}`;
      });

      assert.deepEqual(sequence, [
        `user_image:${directThumb.mimeType}:has_data`,
        'agent_message_chunk:Saw image 1',
        'user_message_chunk:What is this?',
        `user_image:${directThumb.mimeType}:has_data`,
        'agent_message_chunk:Saw image 2 with text',
      ]);
    } finally {
      client.close();
      await client.waitForClose();
    }
  } finally {
    await gw.stop();
    store.close();
    rmTempDir(root);
  }
});
