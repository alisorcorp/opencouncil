// ACP usage_update.used is current context occupancy. Only a prompt result's
// usage or the harness's committed assistant records can supply spent tokens.
import { closeSync, constants, fstatSync, lstatSync, openSync, readSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import * as zlib from 'node:zlib';

const count = n => Number.isSafeInteger(n) && n >= 0;

export function recordMeter(turn, { used, size, cost }) {
  if (count(used) && count(size) && size > 0) turn.context = { used, size };
  if (Number.isFinite(cost?.amount) && cost.amount >= 0 && typeof cost.currency === 'string'
      && /^[A-Z]{3}$/.test(cost.currency)) {
    turn.cost = { amount: cost.amount, currency: cost.currency };
  }
}

function counts(u) {
  if (!count(u?.inputTokens) || !count(u.outputTokens) || !count(u.totalTokens)
      || u.totalTokens < u.inputTokens + u.outputTokens) return;
  // The harness's pi-ai route reports uncached input, with cache reads and
  // writes counted separately in the total. Reasoning is already in output.
  return { input: u.totalTokens - u.outputTokens, output: u.outputTokens };
}

// The DSH ACP profile currently returns only stopReason. Bookmark its exact
// session file before the request. Never search the user's other sessions.
export function sessionPosition(home, sessionId) {
  if (typeof sessionId !== 'string' || !/^[a-zA-Z0-9_-]+$/.test(sessionId)) return;
  const cwd = process.cwd().replace(/[\\/:]+/g, '-').replace(/^-+/, '')
    .replace(/[^a-zA-Z0-9._-]/g, c => '~' + c.charCodeAt(0).toString(16).toUpperCase().padStart(4, '0'));
  const project = join(home, 'sessions', '--' + (cwd || 'root').slice(0, 251) + '--');
  const dir = join(project, sessionId);
  try {
    if (lstatSync(project).isSymbolicLink() || !lstatSync(dir).isDirectory()) return;
    const logs = readdirSync(dir).map(file => /^session(?:\.v([1-9]\d*))?\.jsonl(?:\.zstd)?$/.exec(file))
      .filter(Boolean).sort((a, b) => Number(b[1] ?? 0) - Number(a[1] ?? 0));
    if (!logs.length) return { offset: 0 };
    const path = join(dir, logs[0][0]);
    const stat = lstatSync(path);
    if (stat.isFile()) return { path, inode: stat.ino, offset: stat.size };
  } catch (error) {
    // The harness materializes a new session lazily.
    if (error.code === 'ENOENT') return { offset: 0 };
  }
}

function loggedCounts(home, sessionId, { start, messageId }) {
  if (!start || typeof messageId !== 'string' || !messageId) return;
  const end = sessionPosition(home, sessionId);
  if (!end?.path || (start.path && (start.inode !== end.inode || start.path !== end.path))) return;
  const length = end.offset - start.offset;
  // Never stall a reply over a huge tool result, a partial write or an
  // unsupported generation. DSH appends independent Zstandard frames.
  if (length <= 0 || length > 8 * 1024 * 1024) return;
  const fd = openSync(end.path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  const bytes = Buffer.alloc(length);
  try {
    if (fstatSync(fd).ino !== end.inode || readSync(fd, bytes, 0, length, start.offset) !== length) return;
  } finally {
    closeSync(fd);
  }
  const text = (end.path.endsWith('.zstd')
    ? zlib.zstdDecompressSync(bytes, { maxOutputLength: 16 * 1024 * 1024 }) : bytes).toString('utf8');
  const messages = new Map();
  for (const line of text.split('\n')) {
    if (!line.includes('"assistant/message"') && !line.includes('"session"')) continue;
    const { type, data, id } = JSON.parse(line);
    if (type === 'session' && id !== sessionId) return;
    if (type === 'assistant/message' && data.message?.id) messages.set(data.message.id, data);
  }
  const turn = messages.get(messageId)?.turn;
  if (!count(turn)) return;
  let input = 0, output = 0;
  for (const data of messages.values()) {
    if (data.turn !== turn) continue;
    const tokens = counts(data.usage);
    if (!tokens) return;
    input += tokens.input;
    output += tokens.output;
  }
  if (count(input) && count(output)) return { input, output };
}

export function usageReport(home, sessionId, turn) {
  const { context, cost } = turn;
  let tokens = counts(turn.usage);
  if (!tokens) {
    try { tokens = loggedCounts(home, sessionId, turn); } catch { /* optional local telemetry */ }
  }
  return { session_id: sessionId, tokens, context, cost };
}
