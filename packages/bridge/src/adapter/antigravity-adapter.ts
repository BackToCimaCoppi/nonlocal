import { execFile, spawn, type ChildProcess } from 'node:child_process';
import {
  existsSync,
  lstatSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { extname, join, resolve as resolvePath, sep } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { pathToFileURL } from 'node:url';
import { AdapterRpcError, BaseAcpAdapter, type BaseAcpAdapterOptions } from './base-acp-adapter.js';
import type {
  AdapterOutboundEvent,
  DeleteUpstreamOptions,
  DeleteUpstreamResult,
  UpstreamSessionInfo,
  UsageBucket,
  UsageFetchOutcome,
  UsageGroup,
} from './types.js';
import { expandHome } from '../config/paths.js';
import type { SanitizedLogger } from '../log/logger.js';

const MAX_BFS_DEPTH = 8;
const MAX_SUBAGENTS = 100;
const MAX_CLI_BUFFER_BYTES = 512 * 1024;
const SAFE_SESSION_ID_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
const AUTH_REQUIRED_RE = /(?:please\s+(?:log\s*in|sign\s*in|authenticate)|authentication\s+required|not\s+authenticated|not\s+logged\s+in|run\s+`?agy\s+login)/i;

const DELETE_RPC_ERRORS = {
  SESSION_ACTIVE: -32021,
  DB_BUSY: -32022,
  DELETE_FAILED: -32023,
} as const;

function stripAnsi(text: string): string {
  return text.replace(/\x1b\[[0-9;?]*[ -/]*[@-~]/g, '');
}

function killProcessGroup(pid: number | undefined, signal: NodeJS.Signals): void {
  if (!pid || !Number.isInteger(pid) || pid <= 0) return;
  try {
    process.kill(-pid, signal);
  } catch {
    try {
      process.kill(pid, signal);
    } catch {
      // already exited
    }
  }
}

function isContainedIn(rootRealPath: string, candidatePath: string): boolean {
  const normalizedRoot = rootRealPath.endsWith(sep) ? rootRealPath.slice(0, -1) : rootRealPath;
  return candidatePath === normalizedRoot || candidatePath.startsWith(`${normalizedRoot}${sep}`);
}

function safeRealpath(targetPath: string): string | null {
  try {
    return realpathSync(targetPath);
  } catch {
    return null;
  }
}

function hasNonEmptyWal(dbPath: string): boolean {
  try {
    const walPath = `${dbPath}-wal`;
    if (!existsSync(walPath)) return false;
    return statSync(walPath).size > 0;
  } catch {
    return false;
  }
}

function openReadOnlyDb(dbPath: string, logger?: SanitizedLogger, allowMutableRead: boolean = false): DatabaseSync {
  if (allowMutableRead) {
    const db = new DatabaseSync(dbPath, { readOnly: true });
    db.exec('PRAGMA busy_timeout = 1000;');
    return db;
  }
  const immutableUri = `${pathToFileURL(dbPath).href}?immutable=1`;
  if (!hasNonEmptyWal(dbPath)) {
    return new DatabaseSync(immutableUri, { readOnly: true });
  }
  try {
    return new DatabaseSync(dbPath, { readOnly: true });
  } catch (err) {
    logger?.log('warn', 'agy_readonly_wal_fallback', {
      reason: 'readonly_open_failed_fallback_immutable',
      detail: err instanceof Error ? err.message : 'open failed',
    });
    return new DatabaseSync(immutableUri, { readOnly: true });
  }
}

function getTableColumns(db: DatabaseSync, tableName: string, strict: boolean): Set<string> {
  try {
    const rows = db.prepare(`PRAGMA table_info(${tableName})`).all() as Array<{ name?: unknown }>;
    return new Set(rows.map((r) => String(r.name || '')));
  } catch (err) {
    if (strict) throw err;
    return new Set();
  }
}

function listTableNames(db: DatabaseSync): Set<string> {
  const rows = db
    .prepare("SELECT name FROM sqlite_master WHERE type IN ('table', 'view')")
    .all() as Array<{ name?: unknown }>;
  return new Set(rows.map((r) => String(r.name || '')));
}

function readGraphFromDb(
  db: DatabaseSync,
  strict: boolean
): { titles: Map<string, string>; childrenByParent: Map<string, Set<string>> } {
  const titles = new Map<string, string>();
  const childrenByParent = new Map<string, Set<string>>();

  const tables = listTableNames(db);
  if (tables.has('conversation_summaries')) {
    const cols = getTableColumns(db, 'conversation_summaries', strict);
    const idCol = cols.has('conversation_id') ? 'conversation_id' : cols.has('id') ? 'id' : null;
    const titleCol = cols.has('title') ? 'title' : cols.has('summary') ? 'summary' : null;
    const hasParentCol = cols.has('parent_conversation_id');
    if (idCol) {
      const selectCols = [idCol];
      if (titleCol) selectCols.push(titleCol);
      if (hasParentCol) selectCols.push('parent_conversation_id');
      const rows = db
        .prepare(`SELECT ${selectCols.join(', ')} FROM conversation_summaries`)
        .all() as Array<Record<string, unknown>>;
      for (const row of rows) {
        const cid = typeof row[idCol] === 'string' ? row[idCol].trim() : '';
        if (!cid) continue;
        if (titleCol && typeof row[titleCol] === 'string' && row[titleCol].trim()) {
          titles.set(cid, row[titleCol].trim());
        }
        if (hasParentCol && typeof row.parent_conversation_id === 'string' && row.parent_conversation_id.trim()) {
          const pid = row.parent_conversation_id.trim();
          if (!childrenByParent.has(pid)) childrenByParent.set(pid, new Set());
          childrenByParent.get(pid)!.add(cid);
        }
      }
    }
  }

  if (tables.has('conversation_parents')) {
    const parentCols = getTableColumns(db, 'conversation_parents', strict);
    if (parentCols.has('conversation_id') && parentCols.has('parent_id')) {
      const pRows = db
        .prepare('SELECT conversation_id, parent_id FROM conversation_parents')
        .all() as Array<{ conversation_id?: unknown; parent_id?: unknown }>;
      for (const row of pRows) {
        const cid = typeof row.conversation_id === 'string' ? row.conversation_id.trim() : '';
        const pid = typeof row.parent_id === 'string' ? row.parent_id.trim() : '';
        if (!cid || !pid) continue;
        if (!childrenByParent.has(pid)) childrenByParent.set(pid, new Set());
        childrenByParent.get(pid)!.add(cid);
      }
    }
  }

  return { titles, childrenByParent };
}

function collectBfsSubagents(
  sessionId: string,
  childrenByParent: Map<string, Set<string>>,
  titles: Map<string, string>
): Array<{ sessionId: string; upstreamTitle: string | null; depth: number }> {
  const visited = new Set<string>([sessionId]);
  const queue: Array<{ id: string; depth: number }> = [{ id: sessionId, depth: 0 }];
  const subagents: Array<{ sessionId: string; upstreamTitle: string | null; depth: number }> = [];

  while (queue.length > 0 && subagents.length < MAX_SUBAGENTS) {
    const current = queue.shift()!;
    if (current.depth >= MAX_BFS_DEPTH) continue;
    const children = childrenByParent.get(current.id);
    if (!children || children.size === 0) continue;
    for (const childId of Array.from(children).sort()) {
      if (visited.has(childId) || childId.startsWith('agy-p-')) continue;
      visited.add(childId);
      const nextDepth = current.depth + 1;
      subagents.push({
        sessionId: childId,
        upstreamTitle: titles.get(childId) ?? null,
        depth: nextDepth,
      });
      if (subagents.length >= MAX_SUBAGENTS) break;
      if (nextDepth < MAX_BFS_DEPTH) {
        queue.push({ id: childId, depth: nextDepth });
      }
    }
  }
  return subagents;
}

function assertSubdirContained(rootRealPath: string, dataDir: string, subdirName: string): string | null {
  const subdirPath = join(dataDir, subdirName);
  let st;
  try {
    st = lstatSync(subdirPath);
  } catch (err) {
    if ((err as NodeJS.ErrnoException)?.code === 'ENOENT') return null;
    throw err;
  }
  if (st.isSymbolicLink()) {
    throw new AdapterRpcError(DELETE_RPC_ERRORS.DELETE_FAILED, `Symlinked directory not permitted: ${subdirName}`);
  }
  const realSub = realpathSync(subdirPath);
  if (!isContainedIn(rootRealPath, realSub)) {
    throw new AdapterRpcError(DELETE_RPC_ERRORS.DELETE_FAILED, `Symlink escape detected in ${subdirName}`);
  }
  return st.isDirectory() ? subdirPath : null;
}

function safeRemoveTarget(targetPath: string, recursive: boolean = false): boolean {
  let st;
  try {
    st = lstatSync(targetPath);
  } catch (err) {
    if ((err as NodeJS.ErrnoException)?.code === 'ENOENT') return false;
    throw err;
  }
  if (st.isSymbolicLink()) {
    unlinkSync(targetPath);
    return true;
  }
  if (st.isDirectory()) {
    if (!recursive) {
      throw new AdapterRpcError(DELETE_RPC_ERRORS.DELETE_FAILED, 'Unexpected directory at target');
    }
    rmSync(targetPath, { recursive: true, force: false });
    return true;
  }
  unlinkSync(targetPath);
  return true;
}

function deleteIdsFromSummariesDb(db: DatabaseSync, targetIds: string[]): void {
  if (targetIds.length === 0) return;
  const tables = listTableNames(db);
  const placeholders = targetIds.map(() => '?').join(', ');

  if (tables.has('conversation_summaries')) {
    const cols = getTableColumns(db, 'conversation_summaries', true);
    const idCol = cols.has('conversation_id') ? 'conversation_id' : cols.has('id') ? 'id' : null;
    if (idCol) {
      db.prepare(`DELETE FROM conversation_summaries WHERE ${idCol} IN (${placeholders})`).run(...targetIds);
    }
  }

  if (tables.has('conversation_parents')) {
    const cols = getTableColumns(db, 'conversation_parents', true);
    if (cols.has('conversation_id') && cols.has('parent_id')) {
      db.prepare(
        `DELETE FROM conversation_parents WHERE conversation_id IN (${placeholders}) OR parent_id IN (${placeholders})`
      ).run(...targetIds, ...targetIds);
    } else if (cols.has('conversation_id')) {
      db.prepare(`DELETE FROM conversation_parents WHERE conversation_id IN (${placeholders})`).run(...targetIds);
    }
  }

  if (tables.has('conversations_fts')) {
    const cols = getTableColumns(db, 'conversations_fts', true);
    const ftsIdCol = cols.has('conversation_id') ? 'conversation_id' : cols.has('id') ? 'id' : null;
    if (ftsIdCol) {
      db.prepare(`DELETE FROM conversations_fts WHERE ${ftsIdCol} IN (${placeholders})`).run(...targetIds);
    }
  }
}

function atomicWriteJson(filePath: string, data: unknown): void {
  const tmpPath = `${filePath}.tmp.${process.pid}.${Date.now()}.${Math.random().toString(16).slice(2, 8)}`;
  try {
    writeFileSync(tmpPath, `${JSON.stringify(data, null, 2)}\n`, 'utf8');
    renameSync(tmpPath, filePath);
  } catch (err) {
    try {
      unlinkSync(tmpPath);
    } catch {
      // ignore
    }
    throw err;
  }
}

function isSqliteBusyError(err: unknown): boolean {
  if (!err || typeof err !== 'object') return false;
  const rec = err as { errcode?: unknown; code?: unknown; message?: unknown };
  const code = String(rec.errcode ?? rec.code ?? '');
  const msg = String(rec.message ?? '').toLowerCase();
  return (
    code === '5' ||
    code === '6' ||
    code === 'SQLITE_BUSY' ||
    code === 'SQLITE_LOCKED' ||
    msg.includes('database is locked') ||
    msg.includes('database is busy') ||
    msg.includes('database table is locked')
  );
}

function normalizeBucketWindow(rawWindow: unknown, bucketName: string, bucketId: string): string {
  const w = typeof rawWindow === 'string' ? rawWindow.trim() : '';
  const hint = `${w} ${bucketName} ${bucketId}`.toLowerCase();
  if (hint.includes('week') || hint.includes('7d')) return 'weekly';
  if (hint.includes('5h') || hint.includes('5 hour') || hint.includes('5-hour')) return '5h';
  return w || '5h';
}

function normalizeRemainingFraction(raw: unknown): number | null {
  if (typeof raw === 'number' && Number.isFinite(raw)) {
    if (raw > 1 && raw <= 100) return Math.max(0, Math.min(1, raw / 100));
    return Math.max(0, Math.min(1, raw));
  }
  if (typeof raw === 'string' && raw.trim()) {
    const num = Number(raw.trim());
    if (Number.isFinite(num)) {
      if (num > 1 && num <= 100) return Math.max(0, Math.min(1, num / 100));
      return Math.max(0, Math.min(1, num));
    }
  }
  return null;
}

export function parseUsageCliJson(stdoutText: string): { groups: UsageGroup[] } | null {
  const cleaned = stripAnsi(String(stdoutText ?? '')).trim();
  if (!cleaned) return null;
  let parsed: Record<string, unknown> | null = null;
  try {
    parsed = JSON.parse(cleaned) as Record<string, unknown>;
  } catch {
    const lines = cleaned.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
    for (let i = lines.length - 1; i >= 0; i--) {
      if (lines[i].startsWith('{')) {
        try {
          parsed = JSON.parse(lines[i]) as Record<string, unknown>;
          break;
        } catch {
          // continue
        }
      }
    }
  }
  if (!parsed || typeof parsed !== 'object') return null;

  const rawGroups =
    ((parsed.command as { data?: { groups?: unknown } } | undefined)?.data?.groups ??
      (parsed.data as { groups?: unknown } | undefined)?.groups ??
      parsed.groups) as unknown;
  if (!Array.isArray(rawGroups)) return null;

  const groups: UsageGroup[] = [];
  for (const g of rawGroups) {
    if (!g || typeof g !== 'object') continue;
    const gObj = g as Record<string, unknown>;
    const name = typeof gObj.name === 'string' && gObj.name.trim() ? gObj.name.trim() : null;
    if (!name) continue;
    const rawBuckets = Array.isArray(gObj.buckets) ? gObj.buckets : [];
    const buckets: UsageBucket[] = [];
    for (let idx = 0; idx < rawBuckets.length; idx++) {
      const b = rawBuckets[idx];
      if (!b || typeof b !== 'object') continue;
      const bObj = b as Record<string, unknown>;
      const frac = normalizeRemainingFraction(
        bObj.remaining_fraction ?? bObj.remainingFraction ?? bObj.remaining ?? bObj.percentRemaining
      );
      if (frac === null) continue;
      const bId =
        typeof bObj.id === 'string' && bObj.id.trim()
          ? bObj.id.trim()
          : `${name.toLowerCase().replace(/[^a-z0-9]+/g, '_')}_${idx}`;
      const bName = typeof bObj.name === 'string' && bObj.name.trim() ? bObj.name.trim() : bId;
      const bucket: UsageBucket = {
        id: bId,
        name: bName,
        window: normalizeBucketWindow(bObj.window, bName, bId),
        remainingFraction: frac,
        ...(typeof (bObj.reset_time ?? bObj.resetTime) === 'string' &&
        String(bObj.reset_time ?? bObj.resetTime).trim()
          ? { resetTime: String(bObj.reset_time ?? bObj.resetTime).trim() }
          : {}),
      };
      buckets.push(bucket);
    }
    const groupObj: UsageGroup = {
      name,
      buckets,
      ...(typeof gObj.description === 'string' && gObj.description.trim()
        ? { description: gObj.description.trim() }
        : {}),
    };
    groups.push(groupObj);
  }
  return { groups };
}

function makeSanitizedUsageError(code: string, failedAt: string) {
  const safeMessages: Record<string, string> = {
    timeout: 'Usage query timed out',
    auth_required: 'Authentication required before querying usage',
    parse_error: 'Failed parsing structured usage output',
    cli_failed: 'Failed running upstream usage command',
  };
  return {
    code,
    message: safeMessages[code] || safeMessages.cli_failed,
    failedAt,
  };
}

export class AntigravityAdapter extends BaseAcpAdapter {
  private readonly dataDirs: string[];
  private readonly usageTimeoutMs: number;
  private readonly activeUsageChildren = new Set<ChildProcess>();
  private usageInFlight: Promise<UsageFetchOutcome> | null = null;
  private readonly replayMediaEnricher = new ReplayUserMediaEnricher();

  constructor(opts: BaseAcpAdapterOptions) {
    const ag = opts.adapterConfig.antigravity;
    const dirs = ag.disableDataDirs
      ? []
      : Array.from(new Set(ag.dataDirs.map((d) => resolvePath(expandHome(d))).filter(Boolean)));
    const hasDisk = dirs.length > 0;

    super(opts, 'antigravity', {
      usage: true,
      sessionInfo: true,
      deleteSession: true,
      diskPresence: hasDisk,
    });

    this.dataDirs = dirs;
    this.usageTimeoutMs = Math.max(50, ag.usageTimeoutMs || 15_000);
  }

  protected override getCommandAndArgs(): { command: string; args: string[] } {
    const cmd = this.adapterConfig.command.trim() || 'agy';
    const args = this.adapterConfig.args.length > 0 ? [...this.adapterConfig.args] : ['acp'];
    return { command: cmd, args };
  }

  protected override onUpstreamMessageHook(msg: Record<string, unknown>): void {
    const result = msg.result as { _meta?: { antigravity?: { tier?: unknown } } } | undefined;
    const tier = result?._meta?.antigravity?.tier;
    if (tier && typeof tier === 'object' && !Array.isArray(tier)) {
      const tObj = tier as { name?: unknown; id?: unknown };
      if (typeof tObj.name === 'boolean' || typeof tObj.id === 'boolean') return;
      const name = typeof tObj.name === 'string' && tObj.name.trim() ? tObj.name.trim() : undefined;
      const id = typeof tObj.id === 'string' && tObj.id.trim() ? tObj.id.trim() : undefined;
      if (name || id) {
        this.host.onUsageTierObserved({ ...(name ? { name } : {}), ...(id ? { id } : {}) });
      }
    }
  }

  protected override shouldBufferExplicitLoadReplay(sessionId: string): boolean {
    if (!this.isSafeSessionId(sessionId) || this.dataDirs.length === 0) {
      return false;
    }
    return this.replayMediaEnricher.readTurnsWithMedia(this.dataDirs, sessionId) !== null;
  }

  protected override async enrichExplicitLoadReplay(
    sessionId: string,
    canonicalCwd: string,
    events: AdapterOutboundEvent[]
  ): Promise<AdapterOutboundEvent[]> {
    if (!this.isSafeSessionId(sessionId) || this.dataDirs.length === 0) {
      return events;
    }
    const found = this.replayMediaEnricher.readTurnsWithMedia(this.dataDirs, sessionId);
    if (!found) {
      return events;
    }
    const resolvedMedia = await this.replayMediaEnricher.resolveMediaBlocks(
      found.turns,
      found.sessionBrainRealDir
    );
    return enrichReplayEventsWithUserImages(
      events,
      found.turns,
      resolvedMedia,
      sessionId,
      canonicalCwd
    );
  }

  // Block 2: Usage CLI runner (single-flight, -pid cleanup, zero stdout/stderr leak)
  async fetchUsage(): Promise<UsageFetchOutcome> {
    if (this.usageInFlight) {
      return this.usageInFlight;
    }
    this.usageInFlight = this.runUsageOnce().finally(() => {
      this.usageInFlight = null;
    });
    return this.usageInFlight;
  }

  abortUsage(): void {
    for (const child of Array.from(this.activeUsageChildren)) {
      killProcessGroup(child.pid, 'SIGTERM');
      const pid = child.pid;
      setTimeout(() => {
        if (child.exitCode === null && child.signalCode === null) {
          killProcessGroup(pid, 'SIGKILL');
        }
      }, 50).unref?.();
    }
    this.activeUsageChildren.clear();
  }

  private runUsageOnce(): Promise<UsageFetchOutcome> {
    return new Promise((resolve) => {
      const startedAt = Date.now();
      let settled = false;
      let stdoutBuf = '';
      let stderrBuf = '';
      let child: ChildProcess;

      const agyBin = this.adapterConfig.command.trim() || 'agy';
      const fallbackCwd = existsSync(this.adapterConfig.fallbackCwd) ? this.adapterConfig.fallbackCwd : process.cwd();

      try {
        child = spawn(agyBin, ['-p', '/usage', '--output-format', 'json'], {
          cwd: fallbackCwd,
          detached: true,
          stdio: ['ignore', 'pipe', 'pipe'],
          env: this.getSpawnEnv(),
        });
      } catch {
        const failedAt = new Date().toISOString();
        this.logger.log('warn', 'usage_cli_done', { errorCode: 'cli_failed', durationMs: Date.now() - startedAt });
        resolve({ ok: false, error: makeSanitizedUsageError('cli_failed', failedAt) });
        return;
      }

      this.activeUsageChildren.add(child);
      const finish = (outcome: UsageFetchOutcome) => {
        if (settled) return;
        settled = true;
        clearTimeout(timeoutTimer);
        this.activeUsageChildren.delete(child);
        resolve(outcome);
      };

      const terminateChild = (forceDelayMs: number = 100) => {
        if (child.exitCode !== null || child.signalCode !== null) return;
        killProcessGroup(child.pid, 'SIGTERM');
        setTimeout(() => {
          if (child.exitCode === null && child.signalCode === null) {
            killProcessGroup(child.pid, 'SIGKILL');
          }
        }, forceDelayMs).unref?.();
      };

      const timeoutTimer = setTimeout(() => {
        terminateChild(100);
        const failedAt = new Date().toISOString();
        this.logger.log('warn', 'usage_cli_done', { errorCode: 'timeout', durationMs: Date.now() - startedAt });
        finish({ ok: false, error: makeSanitizedUsageError('timeout', failedAt) });
      }, this.usageTimeoutMs);
      timeoutTimer.unref?.();

      const checkAuthPrompt = (extra: string) => {
        if (settled) return;
        const combined = stripAnsi(`${stdoutBuf}\n${stderrBuf}\n${extra}`);
        if (AUTH_REQUIRED_RE.test(combined)) {
          terminateChild(100);
          const failedAt = new Date().toISOString();
          this.logger.log('warn', 'usage_cli_done', {
            errorCode: 'auth_required',
            durationMs: Date.now() - startedAt,
          });
          finish({ ok: false, error: makeSanitizedUsageError('auth_required', failedAt) });
        }
      };

      child.stdout?.on('data', (chunk: Buffer) => {
        const str = chunk.toString('utf8');
        if (Buffer.byteLength(stdoutBuf, 'utf8') < MAX_CLI_BUFFER_BYTES) stdoutBuf += str;
        checkAuthPrompt(str);
      });

      child.stderr?.on('data', (chunk: Buffer) => {
        const str = chunk.toString('utf8');
        if (Buffer.byteLength(stderrBuf, 'utf8') < MAX_CLI_BUFFER_BYTES) stderrBuf += str;
        checkAuthPrompt(str);
      });

      child.on('error', () => {
        const failedAt = new Date().toISOString();
        this.logger.log('warn', 'usage_cli_done', { errorCode: 'cli_failed', durationMs: Date.now() - startedAt });
        finish({ ok: false, error: makeSanitizedUsageError('cli_failed', failedAt) });
      });

      child.on('close', (code) => {
        if (settled) return;
        const parsed = parseUsageCliJson(stdoutBuf);
        if (parsed && parsed.groups.length >= 0 && code === 0) {
          this.logger.log('info', 'usage_cli_done', {
            count: parsed.groups.length,
            durationMs: Date.now() - startedAt,
          });
          finish({
            ok: true,
            fetchedAt: new Date().toISOString(),
            groups: parsed.groups,
          });
          return;
        }
        const errCode = AUTH_REQUIRED_RE.test(stripAnsi(`${stdoutBuf}\n${stderrBuf}`))
          ? 'auth_required'
          : code === 0
            ? 'parse_error'
            : 'cli_failed';
        const failedAt = new Date().toISOString();
        this.logger.log('warn', 'usage_cli_done', {
          code: code ?? undefined,
          errorCode: errCode,
          durationMs: Date.now() - startedAt,
        });
        finish({ ok: false, error: makeSanitizedUsageError(errCode, failedAt) });
      });
    });
  }

  // Block 3: Read-only conversation_summaries.db reader + disk presence check
  override checkSessionDiskPresence(sessionId: string): boolean {
    if (!this.isSafeSessionId(sessionId) || this.dataDirs.length === 0) return false;
    for (const dir of this.dataDirs) {
      const candidates = [
        join(dir, 'conversations', `${sessionId}.pb`),
        join(dir, 'conversations', `${sessionId}.db`),
      ];
      if (candidates.some((p) => existsSync(p))) {
        return true;
      }
      const dbPath = join(dir, 'conversation_summaries.db');
      if (existsSync(dbPath)) {
        let db: DatabaseSync | null = null;
        try {
          db = openReadOnlyDb(dbPath, this.logger, false);
          const { titles, childrenByParent } = readGraphFromDb(db, false);
          if (titles.has(sessionId) || childrenByParent.has(sessionId)) {
            return true;
          }
          for (const kids of childrenByParent.values()) {
            if (kids.has(sessionId)) return true;
          }
        } catch {
          // ignore unreadable db
        } finally {
          try {
            db?.close();
          } catch {
            // ignore
          }
        }
      }
    }
    return false;
  }

  readSessionInfo(sessionId: string, opts: { strict?: boolean } = {}): UpstreamSessionInfo {
    const strict = Boolean(opts.strict);
    const mergedTitles = new Map<string, string>();
    const mergedChildren = new Map<string, Set<string>>();

    for (const dir of this.dataDirs) {
      const dbPath = join(dir, 'conversation_summaries.db');
      if (!existsSync(dbPath)) continue;
      let db: DatabaseSync | null = null;
      try {
        db = openReadOnlyDb(dbPath, this.logger, false);
        const { titles, childrenByParent } = readGraphFromDb(db, strict);
        for (const [k, v] of titles.entries()) {
          if (!mergedTitles.has(k)) mergedTitles.set(k, v);
        }
        for (const [pid, kids] of childrenByParent.entries()) {
          if (!mergedChildren.has(pid)) mergedChildren.set(pid, new Set());
          const bucket = mergedChildren.get(pid)!;
          for (const k of kids) bucket.add(k);
        }
      } catch (err) {
        if (strict) {
          throw new AdapterRpcError(
            DELETE_RPC_ERRORS.DELETE_FAILED,
            `Failed inspecting session metadata: ${err instanceof Error ? err.message : 'unknown'}`
          );
        }
      } finally {
        try {
          db?.close();
        } catch {
          // ignore
        }
      }
    }

    return {
      upstreamTitle: mergedTitles.get(sessionId) ?? null,
      subagents: collectBfsSubagents(sessionId, mergedChildren, mergedTitles),
    };
  }

  isSafeSessionId(sessionId: string): boolean {
    if (typeof sessionId !== 'string') return false;
    if (!SAFE_SESSION_ID_RE.test(sessionId)) return false;
    if (sessionId === '.' || sessionId === '..' || sessionId.includes('..')) return false;
    return true;
  }

  // Block 4: Multi-DB atomic cascade delete & cache cleanup
  cleanUpstreamCacheEntries(sessionIds: string[]): string[] {
    const warnings: string[] = [];
    const safeIds = sessionIds.filter((id) => this.isSafeSessionId(id));
    if (safeIds.length === 0) return warnings;
    const idSet = new Set(safeIds);

    for (const dir of this.dataDirs) {
      const realRoot = safeRealpath(dir);
      if (!realRoot) continue;
      let cacheDir: string | null = null;
      try {
        cacheDir = assertSubdirContained(realRoot, dir, 'cache');
      } catch (err) {
        warnings.push(`cache dir skipped: ${err instanceof Error ? err.message : 'invalid'}`);
        continue;
      }
      if (!cacheDir) continue;

      const metaPath = join(cacheDir, 'conversation_metadata.json');
      if (existsSync(metaPath)) {
        try {
          const st = lstatSync(metaPath);
          if (!st.isSymbolicLink() && st.isFile()) {
            const parsed = JSON.parse(readFileSync(metaPath, 'utf8')) as {
              conversations?: Record<string, unknown>;
            };
            if (parsed?.conversations && typeof parsed.conversations === 'object') {
              let changed = false;
              for (const id of safeIds) {
                if (Object.hasOwn(parsed.conversations, id)) {
                  delete parsed.conversations[id];
                  changed = true;
                }
              }
              if (changed) atomicWriteJson(metaPath, parsed);
            }
          }
        } catch {
          warnings.push('cache/conversation_metadata.json cleanup failed');
        }
      }

      const lastPath = join(cacheDir, 'last_conversations.json');
      if (existsSync(lastPath)) {
        try {
          const st = lstatSync(lastPath);
          if (!st.isSymbolicLink() && st.isFile()) {
            const parsed = JSON.parse(readFileSync(lastPath, 'utf8')) as Record<string, unknown>;
            if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
              let changed = false;
              for (const [k, v] of Object.entries(parsed)) {
                if (typeof v === 'string' && idSet.has(v)) {
                  delete parsed[k];
                  changed = true;
                }
              }
              if (changed) atomicWriteJson(lastPath, parsed);
            }
          }
        } catch {
          warnings.push('cache/last_conversations.json cleanup failed');
        }
      }
    }

    return warnings;
  }

  deleteUpstreamSession(sessionId: string, opts: DeleteUpstreamOptions): DeleteUpstreamResult {
    if (!this.isSafeSessionId(sessionId)) {
      throw new AdapterRpcError(-32602, 'Invalid params: sessionId contains forbidden path characters');
    }

    // Pre-validate containment before opening write transactions so symlink escapes never mutate DBs
    for (const dir of this.dataDirs) {
      const realRoot = safeRealpath(dir);
      if (!realRoot) continue;
      for (const sub of ['brain', 'conversations', 'annotations', 'presence', 'cache']) {
        assertSubdirContained(realRoot, dir, sub);
      }
    }

    const safeExtraSubagents = (opts.pendingSubagentIds ?? []).filter(
      (id) => this.isSafeSessionId(id) && id !== sessionId
    );
    const dbPaths = this.dataDirs
      .map((dir) => join(dir, 'conversation_summaries.db'))
      .filter((p) => existsSync(p));

    const openHandles: Array<{ db: DatabaseSync; inTx: boolean }> = [];
    let allSubagentIds: string[] = [];

    try {
      for (const dbPath of dbPaths) {
        const db = new DatabaseSync(dbPath);
        db.exec('PRAGMA busy_timeout = 1000;');
        openHandles.push({ db, inTx: false });
      }

      for (const h of openHandles) {
        h.db.exec('BEGIN IMMEDIATE');
        h.inTx = true;
      }

      const mergedTitles = new Map<string, string>();
      const mergedChildren = new Map<string, Set<string>>();
      for (const h of openHandles) {
        const { titles, childrenByParent } = readGraphFromDb(h.db, true);
        for (const [k, v] of titles.entries()) {
          if (!mergedTitles.has(k)) mergedTitles.set(k, v);
        }
        for (const [pid, kids] of childrenByParent.entries()) {
          if (!mergedChildren.has(pid)) mergedChildren.set(pid, new Set());
          const bucket = mergedChildren.get(pid)!;
          for (const k of kids) bucket.add(k);
        }
      }

      const lockedSubagents = collectBfsSubagents(sessionId, mergedChildren, mergedTitles)
        .map((s) => s.sessionId)
        .filter((id) => this.isSafeSessionId(id) && id !== sessionId);

      allSubagentIds = Array.from(new Set([...safeExtraSubagents, ...lockedSubagents]));
      const allTargets = [...allSubagentIds, sessionId];

      for (const tid of allTargets) {
        if (opts.isSessionProtected(tid)) {
          throw new AdapterRpcError(
            DELETE_RPC_ERRORS.SESSION_ACTIVE,
            'Session or subagent is active or awaiting approval'
          );
        }
      }

      const hadDbPresence = allTargets.some(
        (tid) => mergedTitles.has(tid) || mergedChildren.has(tid) || Array.from(mergedChildren.values()).some((s) => s.has(tid))
      );

      opts.onResolvedSubagents?.(allSubagentIds);

      for (const h of openHandles) {
        deleteIdsFromSummariesDb(h.db, allTargets);
      }

      for (const h of openHandles) {
        h.db.exec('COMMIT');
        h.inTx = false;
      }

      const diskExistsBefore = this.dataDirs.some((dir) =>
        allTargets.some(
          (tid) =>
            existsSync(join(dir, 'brain', tid)) ||
            existsSync(join(dir, 'conversations', `${tid}.pb`)) ||
            existsSync(join(dir, 'conversations', `${tid}.db`))
        )
      );

      // Phase 2: Core disk deletion — subagents first, main session last
      for (const tid of allTargets) {
        for (const dir of this.dataDirs) {
          const realRoot = safeRealpath(dir);
          if (!realRoot) continue;
          const brainDir = assertSubdirContained(realRoot, dir, 'brain');
          if (brainDir) {
            safeRemoveTarget(join(brainDir, tid), true);
          }
          const convDir = assertSubdirContained(realRoot, dir, 'conversations');
          if (convDir) {
            for (const f of [`${tid}.pb-wal`, `${tid}.pb-shm`, `${tid}.db-wal`, `${tid}.db-shm`, `${tid}.db`, `${tid}.pb`]) {
              safeRemoveTarget(join(convDir, f), false);
            }
          }
        }
      }

      // Phase 3: Auxiliary best-effort cleanup
      const warnings: string[] = [];
      for (const tid of allTargets) {
        for (const dir of this.dataDirs) {
          const realRoot = safeRealpath(dir);
          if (!realRoot) continue;
          for (const [sub, file] of [
            ['annotations', `${tid}.pbtxt`],
            ['presence', `${tid}.lock`],
          ] as const) {
            try {
              const subDir = assertSubdirContained(realRoot, dir, sub);
              if (subDir) safeRemoveTarget(join(subDir, file), false);
            } catch {
              warnings.push(`${sub}/${file} cleanup failed`);
            }
          }
        }
      }
      warnings.push(...this.cleanUpstreamCacheEntries(allTargets));

      const alreadyAbsent = !hadDbPresence && !diskExistsBefore;
      return {
        sessionId,
        deleted: true,
        alreadyAbsent,
        deletedSubagentIds: allSubagentIds,
        deletedSubagentCount: allSubagentIds.length,
        warnings,
      };
    } catch (err) {
      for (const h of openHandles) {
        if (h.inTx) {
          try {
            h.db.exec('ROLLBACK');
          } catch {
            // ignore
          }
          h.inTx = false;
        }
      }
      if (err instanceof AdapterRpcError) {
        throw err;
      }
      if (isSqliteBusyError(err)) {
        this.logger.log('warn', 'session_delete_db_busy', { sessionId });
        throw new AdapterRpcError(DELETE_RPC_ERRORS.DB_BUSY, 'Host conversation database is busy; please retry');
      }
      throw new AdapterRpcError(
        DELETE_RPC_ERRORS.DELETE_FAILED,
        `Failed deleting upstream session: ${err instanceof Error ? err.message : 'unknown error'}`
      );
    } finally {
      for (const h of openHandles) {
        try {
          h.db.close();
        } catch {
          // ignore
        }
      }
    }
  }
}

// MARK: - Antigravity Session Load User-Media Replay Enrichment (B2)

export interface TranscriptUserMediaItem {
  readonly mimeType: string;
  readonly uri: string;
}

export interface TranscriptUserTurn {
  readonly userText: string;
  readonly media: readonly TranscriptUserMediaItem[];
  readonly assistantMessageCount: number;
  readonly assistantThoughtCount: number;
  readonly toolCallCount: number;
  readonly assistantMessagePrefixes: readonly string[];
}

export interface ResolvedReplayImageBlock {
  readonly mimeType: string;
  readonly data?: string;
}

export type ThumbnailGeneratorFn = (
  filePath: string,
  mimeType: string
) => Promise<ResolvedReplayImageBlock>;

const IMAGE_EXT_MIME: Record<string, string> = {
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.png': 'image/png',
  '.webp': 'image/webp',
  '.heic': 'image/heic',
  '.heif': 'image/heif',
  '.gif': 'image/gif',
  '.bmp': 'image/bmp',
};

const MAX_REPLAY_THUMBNAIL_COUNT = 40;
const MAX_REPLAY_THUMBNAIL_TOTAL_BASE64_BYTES = 2 * 1024 * 1024;
const MAX_RAW_FALLBACK_BYTES = 64 * 1024;
const THUMBNAIL_MAX_PIXEL_SIZE = 240;
const THUMBNAIL_JPEG_QUALITY = 70;
const THUMBNAIL_CONCURRENCY = 4;
const THUMBNAIL_CACHE_MAX_ENTRIES = 128;
const SIPS_TIMEOUT_MS = 3_000;

function inferImageMimeType(rawMime: unknown, uri: string): string | null {
  if (typeof rawMime === 'string') {
    const trimmed = rawMime.trim().toLowerCase();
    if (trimmed.startsWith('image/')) {
      return trimmed;
    }
  }
  const ext = extname(uri).toLowerCase();
  return IMAGE_EXT_MIME[ext] ?? null;
}

function extractUserRequestText(rawContent: unknown): { text: string; isSystemInjected: boolean } {
  if (typeof rawContent !== 'string') {
    return { text: '', isSystemInjected: false };
  }
  const trimmed = rawContent.trim();
  if (!trimmed) {
    return { text: '', isSystemInjected: false };
  }
  if (trimmed.startsWith('<CONTEXT_SUMMARY>') || trimmed.startsWith('<SYSTEM_MESSAGE>')) {
    return { text: '', isSystemInjected: true };
  }
  const openTag = '<USER_REQUEST>';
  const closeTag = '</USER_REQUEST>';
  const openIdx = rawContent.indexOf(openTag);
  if (openIdx !== -1) {
    const start = openIdx + openTag.length;
    const closeIdx = rawContent.indexOf(closeTag, start);
    const extracted = closeIdx !== -1 ? rawContent.slice(start, closeIdx) : rawContent.slice(start);
    return { text: extracted.trim(), isSystemInjected: false };
  }
  return { text: trimmed, isSystemInjected: false };
}

export function parseTranscriptUserTurns(jsonlText: string): TranscriptUserTurn[] {
  const turns: Array<{
    userText: string;
    media: TranscriptUserMediaItem[];
    assistantMessageCount: number;
    assistantThoughtCount: number;
    toolCallCount: number;
    assistantMessagePrefixes: string[];
  }> = [];

  const lines = jsonlText.split(/\r?\n/);
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line || !line.startsWith('{')) continue;

    let obj: Record<string, unknown>;
    try {
      const parsed = JSON.parse(line);
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) continue;
      obj = parsed as Record<string, unknown>;
    } catch {
      continue;
    }

    const type = typeof obj.type === 'string' ? obj.type : '';
    if (type === 'USER_INPUT') {
      const source = typeof obj.source === 'string' ? obj.source : undefined;
      if (source !== undefined && source !== 'USER_EXPLICIT') {
        continue;
      }
      const { text, isSystemInjected } = extractUserRequestText(obj.content);
      if (isSystemInjected) {
        continue;
      }
      const mediaItems: TranscriptUserMediaItem[] = [];
      if (Array.isArray(obj.media)) {
        for (const item of obj.media) {
          if (!item || typeof item !== 'object') continue;
          const rec = item as Record<string, unknown>;
          const uri = typeof rec.uri === 'string' ? rec.uri.trim() : '';
          if (!uri) continue;
          const mimeType = inferImageMimeType(rec.mime_type ?? rec.mimeType, uri);
          if (!mimeType) continue;
          mediaItems.push({ mimeType, uri });
        }
      }
      if (!text && mediaItems.length === 0) {
        continue;
      }
      turns.push({
        userText: text,
        media: mediaItems,
        assistantMessageCount: 0,
        assistantThoughtCount: 0,
        toolCallCount: 0,
        assistantMessagePrefixes: [],
      });
      continue;
    }

    if (type === 'PLANNER_RESPONSE' && turns.length > 0) {
      const currentTurn = turns[turns.length - 1]!;
      const contentStr =
        typeof obj.content === 'string'
          ? obj.content.trim()
          : typeof obj.response === 'string'
            ? obj.response.trim()
            : '';
      if (contentStr.length > 0) {
        currentTurn.assistantMessageCount += 1;
        currentTurn.assistantMessagePrefixes.push(contentStr.slice(0, 64));
      }
      if (typeof obj.thinking === 'string' && obj.thinking.trim().length > 0) {
        currentTurn.assistantThoughtCount += 1;
      }
      if (Array.isArray(obj.tool_calls) && obj.tool_calls.length > 0) {
        currentTurn.toolCallCount += obj.tool_calls.length;
      }
    }
  }

  return turns;
}

function getUpdateRecord(event: AdapterOutboundEvent): Record<string, unknown> | null {
  if (event.kind !== 'notification' || event.message.method !== 'session/update') {
    return null;
  }
  const params = event.message.params;
  if (!params || typeof params !== 'object') return null;
  const update = (params as Record<string, unknown>).update;
  if (!update || typeof update !== 'object') return null;
  return update as Record<string, unknown>;
}

function getUpdateType(event: AdapterOutboundEvent): string {
  const update = getUpdateRecord(event);
  if (!update) return '';
  const raw = update.sessionUpdate ?? update.type;
  return typeof raw === 'string' ? raw : '';
}

function extractAgentMessageText(event: AdapterOutboundEvent): string {
  const update = getUpdateRecord(event);
  if (!update) return '';
  const c = update.content;
  if (typeof c === 'string') return c;
  if (c && typeof c === 'object' && !Array.isArray(c)) {
    const obj = c as Record<string, unknown>;
    if (typeof obj.text === 'string') return obj.text;
    if (obj.content && typeof obj.content === 'object') {
      const nested = obj.content as Record<string, unknown>;
      if (typeof nested.text === 'string') return nested.text;
    }
  }
  return '';
}

function extractUserChunkInfo(event: AdapterOutboundEvent): { text: string; hasImage: boolean } | null {
  const update = getUpdateRecord(event);
  if (!update) return null;
  const uType = update.sessionUpdate ?? update.type;
  if (uType !== 'user_message_chunk') return null;

  const content = update.content;
  if (typeof content === 'string') {
    return { text: content, hasImage: false };
  }
  if (Array.isArray(content)) {
    let text = '';
    let hasImage = false;
    for (const block of content) {
      if (typeof block === 'string') {
        text += block;
      } else if (block && typeof block === 'object') {
        const bObj = block as Record<string, unknown>;
        if (bObj.type === 'image') {
          hasImage = true;
        } else if (typeof bObj.text === 'string') {
          text += bObj.text;
        } else if (bObj.content && typeof bObj.content === 'object') {
          const nested = bObj.content as Record<string, unknown>;
          if (nested.type === 'image') hasImage = true;
          if (typeof nested.text === 'string') text += nested.text;
        }
      }
    }
    return { text, hasImage };
  }
  if (content && typeof content === 'object') {
    const obj = content as Record<string, unknown>;
    let hasImage = obj.type === 'image';
    let text = typeof obj.text === 'string' ? obj.text : '';
    if (obj.content && typeof obj.content === 'object') {
      const nested = obj.content as Record<string, unknown>;
      if (nested.type === 'image') hasImage = true;
      if (!text && typeof nested.text === 'string') text = nested.text;
    }
    return { text, hasImage };
  }
  return { text: '', hasImage: false };
}

function isAssistantActivityUpdate(updateType: string): boolean {
  return (
    updateType === 'agent_message_chunk' ||
    updateType === 'agent_thought_chunk' ||
    updateType === 'tool_call' ||
    updateType === 'tool_call_update' ||
    updateType === 'plan'
  );
}

function userTextsMatch(spanText: string, turnText: string): boolean {
  const a = spanText.trim();
  const b = turnText.trim();
  if (!a || !b) return false;
  if (a === b) return true;
  const minPrefix = Math.min(80, a.length, b.length);
  if (minPrefix >= 16 && a.slice(0, minPrefix) === b.slice(0, minPrefix)) {
    return true;
  }
  if (a.length > b.length && a.startsWith(b)) return true;
  if (b.length > a.length && b.startsWith(a)) return true;
  return false;
}

function makeUserImageReplayEvent(
  sessionId: string,
  canonicalCwd: string,
  block: ResolvedReplayImageBlock
): AdapterOutboundEvent {
  const content: Record<string, unknown> = {
    type: 'image',
    mimeType: block.mimeType,
    ...(block.data ? { data: block.data } : {}),
  };
  return {
    kind: 'notification',
    sessionId,
    canonicalCwd,
    replayInFlight: true,
    suppressConfigUpdate: false,
    suppressNotification: false,
    message: {
      jsonrpc: '2.0',
      method: 'session/update',
      params: {
        sessionId,
        update: {
          sessionUpdate: 'user_message_chunk',
          content,
        },
      },
    },
  };
}

function advancePastTurnAssistantEvents(
  events: readonly AdapterOutboundEvent[],
  startCursor: number,
  limit: number,
  turn: TranscriptUserTurn,
  nextTurn?: TranscriptUserTurn
): number {
  let cursor = startCursor;
  if (turn.assistantMessageCount > 0) {
    let seenMessageRuns = 0;
    let inMessageRun = false;
    let accumulatedRunText = '';
    const nextFirstPrefix = nextTurn?.assistantMessagePrefixes[0] ?? '';

    while (cursor < limit) {
      const uType = getUpdateType(events[cursor]!);
      if (uType === 'agent_message_chunk') {
        const chunkText = extractAgentMessageText(events[cursor]!).trim();
        if (!inMessageRun) {
          inMessageRun = true;
          seenMessageRuns += 1;
          accumulatedRunText = chunkText;
          cursor += 1;
          continue;
        }
        // Consecutive agent_message_chunk: split immediately if current run already satisfied
        // this turn's final expected reply prefix or if next chunk starts the following turn.
        if (seenMessageRuns >= turn.assistantMessageCount) {
          const expectedPrefix = turn.assistantMessagePrefixes[seenMessageRuns - 1] ?? '';
          const fulfilledCurrent =
            expectedPrefix.length > 0 && accumulatedRunText.startsWith(expectedPrefix);
          const matchesNext =
            nextFirstPrefix.length > 0 && chunkText.startsWith(nextFirstPrefix);
          if (fulfilledCurrent || matchesNext) {
            return cursor;
          }
        }
        accumulatedRunText = accumulatedRunText ? `${accumulatedRunText}${chunkText}` : chunkText;
        cursor += 1;
        continue;
      }
      if (inMessageRun) {
        inMessageRun = false;
        accumulatedRunText = '';
        if (seenMessageRuns >= turn.assistantMessageCount) {
          while (cursor < limit && getUpdateType(events[cursor]!) === 'usage_update') {
            cursor += 1;
          }
          return cursor;
        }
      }
      cursor += 1;
    }
    return cursor;
  }

  let remainingThoughts = turn.assistantThoughtCount;
  let remainingTools = turn.toolCallCount;
  while (cursor < limit && (remainingThoughts > 0 || remainingTools > 0)) {
    const uType = getUpdateType(events[cursor]!);
    if (uType === 'agent_thought_chunk' && remainingThoughts > 0) {
      remainingThoughts -= 1;
    } else if (uType === 'tool_call' && remainingTools > 0) {
      remainingTools -= 1;
    }
    cursor += 1;
  }
  return cursor;
}

export function enrichReplayEventsWithUserImages(
  events: readonly AdapterOutboundEvent[],
  turns: readonly TranscriptUserTurn[],
  resolvedMediaByTurnIndex: ReadonlyMap<number, readonly ResolvedReplayImageBlock[]>,
  sessionId: string,
  canonicalCwd: string
): AdapterOutboundEvent[] {
  if (turns.length === 0 || resolvedMediaByTurnIndex.size === 0) {
    return [...events];
  }

  interface UserChunkSpan {
    startIdx: number;
    endIdx: number;
    text: string;
    hasImage: boolean;
  }
  const userSpans: UserChunkSpan[] = [];
  for (let i = 0; i < events.length; i++) {
    const info = extractUserChunkInfo(events[i]!);
    if (!info) continue;
    const prev = userSpans[userSpans.length - 1];
    if (prev && prev.endIdx === i - 1) {
      prev.endIdx = i;
      prev.text += info.text;
      prev.hasImage = prev.hasImage || info.hasImage;
    } else {
      userSpans.push({
        startIdx: i,
        endIdx: i,
        text: info.text,
        hasImage: info.hasImage,
      });
    }
  }

  const anchorSpanByTurn = new Map<number, UserChunkSpan>();
  let nextSpanSearch = 0;
  for (let ti = 0; ti < turns.length; ti++) {
    const turn = turns[ti]!;
    if (!turn.userText) continue;
    for (let si = nextSpanSearch; si < userSpans.length; si++) {
      const span = userSpans[si]!;
      if (userTextsMatch(span.text, turn.userText)) {
        anchorSpanByTurn.set(ti, span);
        nextSpanSearch = si + 1;
        break;
      }
    }
  }

  const insertionsBefore = new Map<number, AdapterOutboundEvent[]>();
  const addInsertions = (eventIdx: number, blocks: readonly ResolvedReplayImageBlock[]) => {
    if (blocks.length === 0) return;
    let bucket = insertionsBefore.get(eventIdx);
    if (!bucket) {
      bucket = [];
      insertionsBefore.set(eventIdx, bucket);
    }
    for (const block of blocks) {
      bucket.push(makeUserImageReplayEvent(sessionId, canonicalCwd, block));
    }
  };

  for (const [ti, span] of anchorSpanByTurn.entries()) {
    if (span.hasImage) continue;
    const blocks = resolvedMediaByTurnIndex.get(ti);
    if (blocks && blocks.length > 0) {
      addInsertions(span.endIdx + 1, blocks);
    }
  }

  const anchoredTurnIndices = Array.from(anchorSpanByTurn.keys()).sort((a, b) => a - b);
  const segments: Array<{ prevTurnIdx: number; nextTurnIdx: number; segStart: number; segEnd: number }> = [];

  let prevTi = -1;
  let prevEventPos = 0;
  for (const anchoredTi of anchoredTurnIndices) {
    const span = anchorSpanByTurn.get(anchoredTi)!;
    segments.push({
      prevTurnIdx: prevTi,
      nextTurnIdx: anchoredTi,
      segStart: prevEventPos,
      segEnd: span.startIdx,
    });
    prevTi = anchoredTi;
    prevEventPos = span.endIdx + 1;
  }
  segments.push({
    prevTurnIdx: prevTi,
    nextTurnIdx: turns.length,
    segStart: prevEventPos,
    segEnd: events.length,
  });

  for (const seg of segments) {
    const segmentAlreadyHasImageSpan = userSpans.some(
      (s) => s.hasImage && s.startIdx >= seg.segStart && s.endIdx < seg.segEnd
    );
    if (segmentAlreadyHasImageSpan) continue;

    const pureTurnIndices: number[] = [];
    for (let ti = seg.prevTurnIdx + 1; ti < seg.nextTurnIdx; ti++) {
      if (!turns[ti]!.userText && resolvedMediaByTurnIndex.has(ti)) {
        pureTurnIndices.push(ti);
      }
    }
    if (pureTurnIndices.length === 0) continue;

    let cursor = seg.segStart;

    if (seg.prevTurnIdx >= 0) {
      cursor = advancePastTurnAssistantEvents(
        events,
        cursor,
        seg.segEnd,
        turns[seg.prevTurnIdx]!,
        turns[pureTurnIndices[0]!]
      );
    } else {
      let firstAssistant = cursor;
      while (firstAssistant < seg.segEnd && !isAssistantActivityUpdate(getUpdateType(events[firstAssistant]!))) {
        firstAssistant += 1;
      }
      cursor = firstAssistant < seg.segEnd ? firstAssistant : seg.segStart;
    }

    for (let idx = 0; idx < pureTurnIndices.length; idx++) {
      const ti = pureTurnIndices[idx]!;
      const blocks = resolvedMediaByTurnIndex.get(ti);
      if (blocks && blocks.length > 0) {
        addInsertions(cursor, blocks);
      }
      if (idx + 1 < pureTurnIndices.length) {
        cursor = advancePastTurnAssistantEvents(
          events,
          cursor,
          seg.segEnd,
          turns[ti]!,
          turns[pureTurnIndices[idx + 1]!]
        );
      }
    }
  }

  const result: AdapterOutboundEvent[] = [];
  for (let i = 0; i < events.length; i++) {
    const before = insertionsBefore.get(i);
    if (before) {
      result.push(...before);
    }
    result.push(events[i]!);
  }
  const atEnd = insertionsBefore.get(events.length);
  if (atEnd) {
    result.push(...atEnd);
  }
  return result;
}

function runSipsThumbnail(filePath: string): Promise<Buffer | null> {
  if (process.platform !== 'darwin' || !existsSync('/usr/bin/sips')) {
    return Promise.resolve(null);
  }
  return new Promise((resolve) => {
    let tempDir: string | null = null;
    try {
      tempDir = mkdtempSync(join(tmpdir(), 'nonlocal-thumb-'));
      const outPath = join(tempDir, 'thumb.jpg');
      execFile(
        '/usr/bin/sips',
        [
          '-Z',
          String(THUMBNAIL_MAX_PIXEL_SIZE),
          '-s',
          'format',
          'jpeg',
          '-s',
          'formatOptions',
          String(THUMBNAIL_JPEG_QUALITY),
          filePath,
          '--out',
          outPath,
        ],
        { timeout: SIPS_TIMEOUT_MS, maxBuffer: 256 * 1024 },
        (err) => {
          try {
            if (err || !existsSync(outPath)) {
              resolve(null);
              return;
            }
            const buf = readFileSync(outPath);
            resolve(buf.length > 0 ? buf : null);
          } catch {
            resolve(null);
          } finally {
            if (tempDir) {
              try {
                rmSync(tempDir, { recursive: true, force: true });
              } catch {
                // ignore
              }
            }
          }
        }
      );
    } catch {
      if (tempDir) {
        try {
          rmSync(tempDir, { recursive: true, force: true });
        } catch {
          // ignore
        }
      }
      resolve(null);
    }
  });
}

export async function defaultGenerateThumbnail(
  filePath: string,
  mimeType: string
): Promise<ResolvedReplayImageBlock> {
  const thumbBuf = await runSipsThumbnail(filePath);
  if (thumbBuf && thumbBuf.length > 0) {
    return {
      mimeType: 'image/jpeg',
      data: thumbBuf.toString('base64'),
    };
  }
  try {
    const st = statSync(filePath);
    if (st.isFile() && st.size > 0 && st.size <= MAX_RAW_FALLBACK_BYTES) {
      const raw = readFileSync(filePath);
      if (raw.length > 0) {
        return {
          mimeType,
          data: raw.toString('base64'),
        };
      }
    }
  } catch {
    // fallback to placeholder
  }
  return { mimeType };
}

export class ReplayUserMediaEnricher {
  private readonly thumbnailCache = new Map<string, ResolvedReplayImageBlock>();
  private readonly thumbnailGenerator: ThumbnailGeneratorFn;

  constructor(thumbnailGenerator: ThumbnailGeneratorFn = defaultGenerateThumbnail) {
    this.thumbnailGenerator = thumbnailGenerator;
  }

  locateTranscriptForSession(
    dataDirs: readonly string[],
    sessionId: string
  ): { transcriptPath: string; sessionBrainRealDir: string } | null {
    for (const dir of dataDirs) {
      const brainDir = join(dir, 'brain', sessionId);
      const transcriptPath = join(brainDir, '.system_generated', 'logs', 'transcript.jsonl');
      if (!existsSync(transcriptPath)) continue;
      const sessionBrainRealDir = safeRealpath(brainDir);
      if (!sessionBrainRealDir) continue;
      return { transcriptPath, sessionBrainRealDir };
    }
    return null;
  }

  readTurnsWithMedia(
    dataDirs: readonly string[],
    sessionId: string
  ): { turns: TranscriptUserTurn[]; sessionBrainRealDir: string } | null {
    const located = this.locateTranscriptForSession(dataDirs, sessionId);
    if (!located) return null;
    try {
      const raw = readFileSync(located.transcriptPath, 'utf8');
      const turns = parseTranscriptUserTurns(raw);
      if (!turns.some((t) => t.media.length > 0)) {
        return null;
      }
      return { turns, sessionBrainRealDir: located.sessionBrainRealDir };
    } catch {
      return null;
    }
  }

  async resolveMediaBlocks(
    turns: readonly TranscriptUserTurn[],
    sessionBrainRealDir: string
  ): Promise<Map<number, ResolvedReplayImageBlock[]>> {
    interface WorkItem {
      turnIndex: number;
      mediaIndex: number;
      item: TranscriptUserMediaItem;
    }
    const workItems: WorkItem[] = [];
    for (let ti = turns.length - 1; ti >= 0; ti--) {
      const media = turns[ti]!.media;
      for (let mi = media.length - 1; mi >= 0; mi--) {
        workItems.push({ turnIndex: ti, mediaIndex: mi, item: media[mi]! });
      }
    }

    const resultByTurn = new Map<number, Array<ResolvedReplayImageBlock | undefined>>();
    for (let ti = 0; ti < turns.length; ti++) {
      if (turns[ti]!.media.length > 0) {
        resultByTurn.set(ti, new Array<ResolvedReplayImageBlock | undefined>(turns[ti]!.media.length));
      }
    }

    let thumbnailsWithData = 0;
    let totalBase64Bytes = 0;
    let nextWork = 0;

    const runWorker = async () => {
      while (nextWork < workItems.length) {
        const idx = nextWork++;
        const work = workItems[idx]!;
        const fallback: ResolvedReplayImageBlock = { mimeType: work.item.mimeType };

        if (
          thumbnailsWithData >= MAX_REPLAY_THUMBNAIL_COUNT ||
          totalBase64Bytes >= MAX_REPLAY_THUMBNAIL_TOTAL_BASE64_BYTES
        ) {
          resultByTurn.get(work.turnIndex)![work.mediaIndex] = fallback;
          continue;
        }

        const realFile = safeRealpath(work.item.uri);
        if (!realFile || !isContainedIn(sessionBrainRealDir, realFile)) {
          resultByTurn.get(work.turnIndex)![work.mediaIndex] = fallback;
          continue;
        }

        let fileStat;
        try {
          const lst = lstatSync(realFile);
          if (!lst.isFile()) {
            resultByTurn.get(work.turnIndex)![work.mediaIndex] = fallback;
            continue;
          }
          fileStat = statSync(realFile);
        } catch {
          resultByTurn.get(work.turnIndex)![work.mediaIndex] = fallback;
          continue;
        }

        const cacheKey = `${realFile}:${fileStat.mtimeMs}:${fileStat.size}`;
        let resolved = this.thumbnailCache.get(cacheKey);
        if (!resolved) {
          resolved = await this.thumbnailGenerator(realFile, work.item.mimeType);
          if (this.thumbnailCache.size >= THUMBNAIL_CACHE_MAX_ENTRIES) {
            const oldestKey = this.thumbnailCache.keys().next().value;
            if (oldestKey !== undefined) {
              this.thumbnailCache.delete(oldestKey);
            }
          }
          this.thumbnailCache.set(cacheKey, resolved);
        }

        if (resolved.data) {
          if (
            thumbnailsWithData < MAX_REPLAY_THUMBNAIL_COUNT &&
            totalBase64Bytes + resolved.data.length <= MAX_REPLAY_THUMBNAIL_TOTAL_BASE64_BYTES
          ) {
            thumbnailsWithData += 1;
            totalBase64Bytes += resolved.data.length;
            resultByTurn.get(work.turnIndex)![work.mediaIndex] = resolved;
          } else {
            resultByTurn.get(work.turnIndex)![work.mediaIndex] = fallback;
          }
        } else {
          resultByTurn.get(work.turnIndex)![work.mediaIndex] = fallback;
        }
      }
    };

    const workers = Array.from(
      { length: Math.min(THUMBNAIL_CONCURRENCY, workItems.length) },
      () => runWorker()
    );
    await Promise.all(workers);

    const finalized = new Map<number, ResolvedReplayImageBlock[]>();
    for (const [ti, arr] of resultByTurn.entries()) {
      finalized.set(
        ti,
        arr.map((b, mi) => b ?? { mimeType: turns[ti]!.media[mi]!.mimeType })
      );
    }
    return finalized;
  }
}
