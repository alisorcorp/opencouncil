// One DeepSeek Harness ACP connection per member. SwiftTerm owns this process.
// Prompts arrive as RS + a JSON string + LF. Only a separate keystroke can
// answer an approval. The model never needs shell access to post its answer.
import { spawn, spawnSync } from 'node:child_process';
import { appendFileSync, existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { recordMeter, sessionPosition, usageReport } from './dsh-usage.mjs';

const [dsh, council, provider, model, flag, savedId] = process.argv.slice(2);
const { COUNCIL_CHAT: chat, COUNCIL_AS: member } = process.env;
const home = process.env.DSH_HOME || join(homedir(), '.dsh');
const patch = fileURLToPath(new URL('./dsh-openrouter.yml', import.meta.url));
const search = join(homedir(), '.pi/agent/npm/node_modules/pi-web-access/dist/mcp-cli.js');
const resuming = flag === '--resume' && !!savedId;

function event(hook, payload = {}) {
  const ts = new Date().toISOString();
  appendFileSync(join(chat, 'events.jsonl'), JSON.stringify({ ts, member, backend: 'dsh', hook, payload }) + '\n');
}

// Terminal output is untrusted text. Don't let a tool result or model output
// emit control sequences. Only the final message ever goes to the shared log.
function plain(s) {
  return String(s).replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, '');
}

function show(text) {
  process.stdout.write(plain(text).replaceAll('\n', '\r\n') + '\r\n');
}

const child = spawn(dsh, ['--profile', 'acp', '--patch', patch], { stdio: 'pipe' });
let closing = false;
let sessionId, turn;
let nextId = 1;
const pending = new Map();
const approvals = [];
const tools = new Map();

function shutdown(code) {
  if (closing) return;
  closing = true;
  process.stdin.pause();
  child.stdin.end();
  if (child.exitCode != null || child.signalCode || !child.pid) process.exit(code);
  child.once('exit', () => process.exit(code));
  setTimeout(() => child.kill('SIGTERM'), 1500).unref();
  setTimeout(() => child.kill('SIGKILL'), 3000).unref();
}
for (const sig of ['SIGTERM', 'SIGINT', 'SIGHUP']) process.on(sig, () => shutdown(0));
process.stdin.on('end', () => shutdown(0));
process.stdout.on('error', () => shutdown(1));
child.stdin.on('error', () => shutdown(1));
child.on('error', () => { show('Could not start dsh. Check Council’s Environment window.'); shutdown(1); });
child.on('exit', code => {
  if (!closing) {
    show('DeepSeek Harness disconnected. Check your DSH installation and profile.');
    shutdown(code || 1);
  }
});
// Keep diagnostics local. Never forward raw provider errors or credentials into a chat.
child.stderr.on('data', () => {});

function send(fields) {
  child.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...fields }) + '\n');
}

function request(method, params) {
  return new Promise((resolve, reject) => {
    const id = nextId++;
    pending.set(id, { resolve, reject });
    send({ id, method, params });
  });
}

function promptApproval() {
  const { params } = approvals[0];
  const tool = { ...tools.get(params.toolCall.toolCallId), ...params.toolCall };
  show('Permission requested · ' + (tool.title ?? 'tool'));
  show(JSON.stringify(tool.rawInput ?? {}));
  show('Allow once? Press Y to allow or N to deny.');
  event('PermissionRequest', { tool_name: tool.title ?? 'a tool' });
}

function decide(allow) {
  const { id, params } = approvals.shift();
  const kind = allow ? 'allow_once' : 'reject_once';
  const option = params.options.find(o => o.kind === kind);
  const outcome = option ? { outcome: 'selected', optionId: option.optionId } : { outcome: 'cancelled' };
  send({ id, result: { outcome } });
  show(allow && option ? 'Allowed once.' : 'Denied.');
  if (approvals.length) promptApproval();
  else event('Notification', { notification_type: 'elicitation_complete' });
}

function update(u) {
  if (!turn) return;
  switch (u.sessionUpdate) {
    case 'usage_update':
      recordMeter(turn, u);
      break;
    case 'agent_message_chunk':
      if (u.content.type !== 'text') return;
      if (turn.messageId !== u.messageId) turn.text = '';
      turn.messageId = u.messageId;
      turn.text += u.content.text;
      break;
    case 'tool_call':
      // Assistant text before a tool is progress, not the answer.
      turn.text = '';
      tools.set(u.toolCallId, u);
      show('› ' + u.title);
      event('PreToolUse', { tool_name: u.title });
      break;
    case 'tool_call_update':
      if (!['completed', 'failed'].includes(u.status)) return;
      const name = tools.get(u.toolCallId)?.title ?? 'tool';
      tools.delete(u.toolCallId);
      show('  ' + u.status);
      event(u.status === 'failed' ? 'PostToolUseFailure' : 'PostToolUse', { tool_name: name });
      break;
  }
}

createInterface({ input: child.stdout }).on('line', line => {
  let msg;
  try { msg = JSON.parse(line); } catch { return; }
  if (msg.method === 'session/update' && msg.params.sessionId === sessionId) {
    update(msg.params.update);
  } else if (msg.method === 'session/request_permission' && turn && msg.params.sessionId === sessionId) {
    approvals.push(msg);
    if (approvals.length === 1) promptApproval();
  } else if (msg.method && msg.id != null) {
    send({ id: msg.id, error: { code: -32601, message: 'Unsupported request' } });
  } else if (!msg.method && pending.has(msg.id)) {
    const { resolve, reject } = pending.get(msg.id);
    pending.delete(msg.id);
    // The provider can echo credentials, request bodies or arbitrary tool
    // output in its error. Only local descriptions belong in events.jsonl.
    if (msg.error) {
      const code = Number.isInteger(msg.error.code) ? ' (' + msg.error.code + ')' : '';
      reject(new Error('DSH request failed' + code + '. Check the OpenRouter profile, credentials and connection.'));
    }
    else resolve(msg.result);
  }
});

function failure(error) {
  const message = plain(error.message).replace(/sk-[\w-]+/gi, '[redacted]').slice(0, 300);
  show('DeepSeek Harness · ' + message);
  event('StopFailure', { error: message, ...turnReport() });
}

function turnReport() {
  if (turn) return usageReport(home, sessionId, turn);
}

async function submit(text) {
  if (!sessionId || turn || closing || !text.trim()) return;
  turn = { text: '', start: sessionPosition(home, sessionId) };
  event('UserPromptSubmit', { session_id: sessionId });
  show('\nThinking…');
  try {
    const result = await request('session/prompt', { sessionId, prompt: [{ type: 'text', text }] });
    turn.usage = result?.usage;
    if (closing) return;
    if (result.stopReason !== 'end_turn') throw new Error('Turn stopped: ' + result.stopReason);
    const answer = turn.text.trim();
    if (!answer) throw new Error('No final answer from DSH. Check the OpenRouter credentials in DeepSeek Harness.');
    const optional = text.endsWith('Otherwise respond exactly [NO_REPLY].');
    if (!optional || answer !== '[NO_REPLY]') {
      const post = spawnSync(council, ['post', '--as', member, '-'], { input: answer, timeout: 15000 });
      if (post.status !== 0) throw new Error('Could not post the reply. Check the council command and chat folder.');
      show(answer);
    } else show('Nothing to add.');
    let report = turnReport();
    // DSH may still have its final message in a 200 ms persistence batch.
    // The answer is already posted. Allow one bounded retry for that message.
    if (!report.tokens && turn.start && turn.messageId) {
      await delay(260);
      if (closing) return;
      report = turnReport();
    }
    event('Stop', report);
  } catch (error) {
    failure(error);
  } finally {
    turn = undefined;
    tools.clear();
    approvals.length = 0;
  }
}

if (process.stdin.isTTY) process.stdin.setRawMode(true);
let frame = '';
process.stdin.setEncoding('utf8').on('data', chunk => {
  if (!frame && !chunk.includes('\x1e')) {
    if (approvals.length && /^[yYnN]$/.test(chunk)) decide(chunk.toLowerCase() === 'y');
    if (turn && chunk === '\x03') send({ method: 'session/cancel', params: { sessionId } });
    return;
  }
  frame += chunk;
  let end;
  while ((end = frame.indexOf('\n')) !== -1) {
    const line = frame.slice(0, end);
    frame = frame.slice(end + 1);
    const start = line.lastIndexOf('\x1e');
    if (start < 0) continue;
    let text;
    try { text = JSON.parse(line.slice(start + 1)); } catch { continue; }
    if (typeof text === 'string') void submit(text);
  }
});

try {
  if (!existsSync(search)) throw new Error('Install pi-web-access in ~/.pi/agent/npm to enable DSH web search.');
  await request('initialize', { protocolVersion: 1, clientCapabilities: {} });
  // Use the same Valyu setup as DSH Desktop. Only the search process loads
  // its .env file. No keys in argv, Council settings or saved transcripts.
  const web = {
    name: 'web', command: process.execPath,
    args: ['--env-file-if-exists=' + join(home, '.env'), search],
    env: [{ name: 'PI_CODING_AGENT_DIR', value: join(home, 'web-search') }],
  };
  const params = { cwd: process.cwd(), mcpServers: [web] };
  if (resuming) params.sessionId = savedId;
  const session = await request(resuming ? 'session/resume' : 'session/new', params);
  const route = session.configOptions?.find(option => option.id === 'model')?.currentValue;
  if (route !== JSON.stringify([provider, model])) {
    throw new Error('DSH did not select ' + provider + ' / ' + model + '. Check the OpenRouter profile.');
  }
  sessionId = resuming ? savedId : session.sessionId;
  if (!sessionId) throw new Error('DSH did not return a session ID.');
  show('DeepSeek Harness · ' + provider + ' · ' + model + '\nWeb search connected. Use the chat to send messages.');
  event('SessionStart', { session_id: sessionId, source: resuming ? 'resume' : 'startup', provider, model });
} catch (error) {
  if (resuming) shutdown(1); // Council will retry once with a fresh session.
  else failure(error);
}
