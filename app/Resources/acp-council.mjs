// SwiftTerm sends each prompt as RS + a JSON string + LF. Only a separate
// keystroke can answer a permission request. The adapter owns council post.
import { spawn, spawnSync } from 'node:child_process';
import { appendFileSync } from 'node:fs';
import { join } from 'node:path';
import { createInterface } from 'node:readline';

const count = n => Number.isSafeInteger(n) && n >= 0;

function recordMeter(turn, { used, size, cost }) {
  if (count(used) && count(size) && size > 0) turn.context = { used, size };
  if (Number.isFinite(cost?.amount) && cost.amount >= 0 && typeof cost.currency === 'string'
      && /^[A-Z]{3}$/.test(cost.currency)) {
    turn.cost = { amount: cost.amount, currency: cost.currency };
  }
}

export async function runACP(adapter) {
  const { backend, title, command, args } = adapter;
  const [cli, council, provider, model, flag, savedId] = process.argv.slice(2);
  const { COUNCIL_CHAT: chat, COUNCIL_AS: member } = process.env;
  const resuming = flag === '--resume' && !!savedId;

  function event(hook, payload = {}) {
    const ts = new Date().toISOString();
    appendFileSync(join(chat, 'events.jsonl'), JSON.stringify({ ts, member, backend, hook, payload }) + '\n');
  }

  // Terminal output is untrusted text. Don't let a tool result or model output
  // emit control sequences. Only the final message ever goes to the shared log.
  function plain(s) {
    return String(s).replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, '');
  }

  function show(text) {
    process.stdout.write(plain(text).replaceAll('\n', '\r\n') + '\r\n');
  }

  const child = spawn(cli, args, { stdio: 'pipe' });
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
  child.on('error', () => { show('Could not start ' + command + '. Check Council’s Environment window.'); shutdown(1); });
  child.on('exit', code => {
    if (!closing) {
      show(title + ' disconnected. Check your ' + command + ' installation and sign-in.');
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

  function describe(tool) {
    return adapter.describeTool?.(tool) ?? { tool_name: tool.title ?? 'tool' };
  }

  // Keep the exact ID next to the text shown to the user. Two grants of the same
  // kind can have very different scopes. Never guess the scope of an unnamed one.
  function alwaysOptions(options) {
    if (!adapter.allowAlways) return [];
    const choices = [];
    const names = new Set();
    for (const option of options) {
      if (option.kind !== 'allow_always' || typeof option.name !== 'string') continue;
      const name = option.name.trim();
      if (!name || /[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(name)) continue;
      // Fall back to Y/N if labels repeat or the numbered choices would need two digits.
      if (names.has(name) || choices.length === 9) return [];
      names.add(name);
      choices.push({ kind: option.kind, name, optionId: option.optionId });
    }
    return choices;
  }

  function promptApproval() {
    const { params, choices } = approvals[0];
    const tool = { ...tools.get(params.toolCall.toolCallId), ...params.toolCall };
    show('Permission requested · ' + (tool.title ?? 'tool'));
    show(JSON.stringify(tool.rawInput ?? {}));
    show('Press Y to allow once or N to deny.');
    if (choices.length === 1) {
      show('Press Shift+A to always allow · ' + choices[0].name);
    } else if (choices.length > 1) {
      show('To always allow, press Shift+A, then choose a number:');
      choices.forEach((option, i) => show('  ' + (i + 1) + ' · ' + option.name));
    }
    event('PermissionRequest', describe(tool));
  }

  function decide(key) {
    const approval = approvals[0];
    const { id, params, choices } = approval;
    let option;
    if (/^[yYnN]$/.test(key)) {
      const kind = key.toLowerCase() === 'y' ? 'allow_once' : 'reject_once';
      option = params.options.find(o => o.kind === kind);
    } else if (key === 'A' && choices.length > 1) {
      approval.choosing = true;
      show('Choose a scope (1–' + choices.length + '), Y to allow once, or N to deny.');
      return;
    } else {
      if (key === 'A') option = choices[0];
      else if (approval.choosing) option = choices[Number(key) - 1];
      if (!option) return;
    }
    approvals.shift();
    const outcome = option ? { outcome: 'selected', optionId: option.optionId } : { outcome: 'cancelled' };
    send({ id, result: { outcome } });
    if (option?.kind === 'allow_always') show('Always allowed · ' + option.name);
    else show(option?.kind === 'allow_once' ? 'Allowed once.' : 'Denied.');
    if (approvals.length) promptApproval();
    else event('Notification', { notification_type: 'elicitation_complete' });
  }

  function update(u) {
    if (!turn || !u) return;
    switch (u.sessionUpdate) {
      case 'usage_update':
        recordMeter(turn, u);
        adapter.onUsage?.(turn, u);
        break;
      case 'agent_message_chunk':
        if (u.content?.type !== 'text' || typeof u.content.text !== 'string') return;
        if (turn.messageId !== u.messageId) turn.text = '';
        turn.messageId = u.messageId;
        turn.text += u.content.text;
        break;
      case 'tool_call':
        // Assistant text before a tool is progress, not the answer.
        turn.text = '';
        tools.set(u.toolCallId, u);
        show('› ' + u.title);
        event('PreToolUse', describe(u));
        break;
      case 'tool_call_update':
        if (!['completed', 'failed'].includes(u.status)) return;
        const tool = tools.get(u.toolCallId) ?? u;
        tools.delete(u.toolCallId);
        show('  ' + u.status + (u.status === 'failed' && tool.title ? ' · ' + tool.title : ''));
        event(u.status === 'failed' ? 'PostToolUseFailure' : 'PostToolUse', describe(tool));
        break;
    }
  }

  createInterface({ input: child.stdout }).on('line', line => {
    let msg;
    try { msg = JSON.parse(line); } catch { return; }
    if (!msg) return;
    if (msg.method === 'session/update' && msg.params?.sessionId === sessionId) {
      update(msg.params.update);
    } else if (msg.method === 'session/request_permission' && turn && msg.params?.sessionId === sessionId) {
      if (!msg.params.toolCall?.toolCallId || !Array.isArray(msg.params.options)
          || msg.params.options.some(o => typeof o?.optionId !== 'string' || !o.optionId.trim() || !o.kind)
          || new Set(msg.params.options.map(o => o.optionId)).size !== msg.params.options.length) {
        send({ id: msg.id, result: { outcome: { outcome: 'cancelled' } } });
        return;
      }
      approvals.push({ id: msg.id, params: msg.params, choices: alwaysOptions(msg.params.options), choosing: false });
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
        reject(new Error(command + ' request failed' + code + '. ' + adapter.failureHint(msg.error.code)));
      }
      else resolve(msg.result);
    }
  });

  function failure(error) {
    const message = plain(error.message).replace(/sk-[\w-]+/gi, '[redacted]').slice(0, 300);
    show(title + ' · ' + message);
    event('StopFailure', { error: message, ...turnReport() });
  }

  function turnReport() {
    if (turn) return adapter.usage(sessionId, turn);
  }

  async function submit(text) {
    if (!sessionId || turn || closing || !text.trim()) return;
    turn = { text: '', start: adapter.position?.(sessionId) };
    event('UserPromptSubmit', { session_id: sessionId });
    show('\nThinking…');
    try {
      const result = await request('session/prompt', { sessionId, prompt: [{ type: 'text', text }] });
      turn.usage = result?.usage ?? turn.usage;
      if (closing) return;
      if (result.stopReason !== 'end_turn') throw new Error('Turn stopped: ' + result.stopReason);
      const answer = turn.text.trim();
      if (!answer) throw new Error('No final answer from ' + title + '. ' + adapter.failureHint());
      const optional = text.endsWith('Otherwise respond exactly [NO_REPLY].');
      if (!optional || answer !== '[NO_REPLY]') {
        const post = spawnSync(council, ['post', '--as', member, '-'], { input: answer, timeout: 15000 });
        if (post.status !== 0) throw new Error('Could not post the reply. Check the council command and chat folder.');
        show(answer);
      } else show('Nothing to add.');
      const report = await adapter.finalUsage?.(sessionId, turn) ?? turnReport();
      if (!closing) event('Stop', report);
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
      if (approvals.length && /^[yYnNA1-9]$/.test(chunk)) decide(chunk);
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
    const mcpServers = adapter.servers?.() ?? [];
    await request('initialize', { protocolVersion: 1, clientCapabilities: {} });
    const params = { cwd: process.cwd(), mcpServers };
    if (resuming) params.sessionId = savedId;
    const session = await request(resuming ? 'session/resume' : 'session/new', params);
    const id = resuming ? savedId : session?.sessionId;
    if (!id || (resuming && session?.sessionId && session.sessionId !== id)) {
      throw new Error(command + ' did not return the expected session.');
    }
    // No prompt is accepted until the provider confirms the requested route.
    const details = await adapter.configure({ session, sessionId: id, provider, model, request });
    sessionId = id;
    show(title + ' · ' + details + '\nUse the chat to send messages.');
    event('SessionStart', { session_id: id, source: resuming ? 'resume' : 'startup', provider, model });
  } catch (error) {
    if (resuming) shutdown(1); // Council retries a stale session once with a fresh session.
    else failure(error);
  }
}
