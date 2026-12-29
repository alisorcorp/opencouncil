import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { basename } from 'node:path'
import { createInterface } from 'node:readline'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { setTimeout as delay } from 'node:timers/promises'

const SESSION = '00000000-0000-4000-8000-000000000001'
const TOOL_TITLE = 'Review fixture command'
const TOOL_INPUT = { command: 'fixture-only' }
const CODEX_TURN = 'fixture-turn'

function emit(message) {
  process.stdout.write(JSON.stringify(message) + '\n')
}

function option(args, flag) {
  const index = args.indexOf(flag)
  return index < 0 ? undefined : args[index + 1]
}

function verifyPrompt(prompt, args) {
  assert.equal(typeof prompt, 'string')
  assert.ok(prompt.trim())
  assert.ok(!args.includes(prompt), 'the prompt belongs on stdin')
  if (process.env.STANDIN_EXPECT_PROMPT !== undefined) {
    assert.equal(prompt, process.env.STANDIN_EXPECT_PROMPT)
  }
}

function verifyCwd(path) {
  assert.equal(realpathSync(path), realpathSync(process.cwd()))
}

function answer(member, resume, approved) {
  return `${member} fixture ${resume ? 'follow-up' : 'reply'} · ${approved ? 'allowed' : 'denied'} ☀`
}

async function claude(receive, args) {
  const mode = option(args, '--permission-mode')
  const readOnly = mode === 'manual'
  const resume = option(args, '--resume')
  if (resume !== undefined) assert.equal(resume, SESSION)
  assert.equal(mode, readOnly ? 'manual' : 'acceptEdits')
  assert.equal(option(args, '--input-format'), 'stream-json')
  assert.equal(option(args, '--output-format'), 'stream-json')
  assert.equal(option(args, '--permission-prompt-tool'), 'stdio')
  assert.equal(option(args, '--model'), 'claude-opus-5-6')
  if (readOnly) {
    assert.ok(args.includes('--safe-mode'))
    assert.equal(option(args, '--tools'), 'Read,Glob,Grep,WebSearch,WebFetch')
  }

  const init = await receive()
  assert.equal(init.type, 'control_request')
  assert.equal(init.request.subtype, 'initialize')
  emit({
    type: 'control_response',
    response: {
      subtype: 'success',
      request_id: init.request_id,
      response: { current_permission_mode: mode },
    },
  })
  const user = await receive()
  assert.equal(user.type, 'user')
  assert.equal(user.session_id, resume ?? '')
  verifyPrompt(user.message.content, args)
  emit({
    type: 'system',
    subtype: 'init',
    session_id: SESSION,
    model: 'claude-opus-5-6',
    permissionMode: mode,
  })
  emit({
    type: 'stream_event',
    event: {
      type: 'content_block_start',
      content_block: { type: 'tool_use', id: 'fixture-tool', name: 'Bash' },
    },
  })
  emit({
    type: 'control_request',
    request_id: 'fixture-approval',
    request: { subtype: 'can_use_tool', tool_name: 'Bash', input: TOOL_INPUT },
  })
  const decision = await receive()
  assert.equal(decision.type, 'control_response')
  assert.equal(decision.response.request_id, 'fixture-approval')
  const outcome = decision.response.response
  assert.ok(['allow', 'deny'].includes(outcome.behavior))
  const approved = outcome.behavior === 'allow'
  if (readOnly) assert.equal(approved, false)
  if (approved) assert.deepEqual(outcome.updatedInput, TOOL_INPUT)

  const result = answer('claude', resume, approved)
  emit({
    type: 'stream_event',
    event: { type: 'content_block_delta', delta: { type: 'text_delta', text: result } },
  })
  emit({
    type: 'result',
    subtype: 'success',
    session_id: SESSION,
    result,
    usage: { input_tokens: 10, output_tokens: 3, cache_read_input_tokens: 2 },
  })
}

async function codex(receive, args) {
  assert.deepEqual(args.slice(0, 3), ['app-server', '--listen', 'stdio://'])
  const init = await receive('initialize')
  emit({ id: init.id, result: { platformFamily: 'windows' } })
  await receive('initialized')
  const sandbox = await receive('windowsSandbox/readiness')
  emit({ id: sandbox.id, result: { status: 'ready' } })

  let open = await receive()
  const readOnly = open.method === 'config/read'
  if (readOnly) {
    verifyCwd(open.params.cwd)
    emit({ id: open.id, result: { config: { mcp_servers: { fixture: { enabled: true } } } } })
    open = await receive()
    assert.equal(open.params.config.mcp_servers.fixture.enabled, false)
  }
  const resume = open.method === 'thread/resume'
  assert.ok(resume || open.method === 'thread/start')
  verifyCwd(open.params.cwd)
  if (resume) assert.equal(open.params.threadId, SESSION)
  assert.equal(open.params.model, 'gpt-6.3-astra')
  assert.equal(open.params.sandbox, readOnly ? 'read-only' : 'workspace-write')
  assert.equal(open.params.approvalPolicy, readOnly ? 'never' : 'on-request')
  assert.equal(open.params.approvalsReviewer, 'user')
  emit({
    id: open.id,
    result: {
      thread: { id: SESSION },
      model: open.params.model,
      sandbox: { type: readOnly ? 'readOnly' : 'workspaceWrite', networkAccess: false },
      approvalPolicy: open.params.approvalPolicy,
      approvalsReviewer: 'user',
    },
  })
  const turn = await receive('turn/start')
  assert.equal(turn.params.threadId, SESSION)
  verifyPrompt(turn.params.input[0].text, args)
  emit({ id: turn.id, result: { turn: { id: CODEX_TURN } } })
  const current = { threadId: SESSION, turnId: CODEX_TURN }
  const notify = (method, params) => emit({ method, params: { ...current, ...params } })
  notify('item/started', { item: { type: 'commandExecution' } })
  emit({
    id: 'fixture-approval',
    method: 'item/commandExecution/requestApproval',
    params: { ...current, ...TOOL_INPUT },
  })
  const decision = await receive()
  assert.equal(decision.id, 'fixture-approval')
  assert.ok(['accept', 'decline'].includes(decision.result.decision))
  const approved = decision.result.decision === 'accept'
  if (readOnly) assert.equal(approved, false)

  const text = answer('codex', resume, approved)
  notify('item/agentMessage/delta', { itemId: 'fixture-answer', delta: text })
  notify('thread/tokenUsage/updated', {
    tokenUsage: { last: { inputTokens: 12, outputTokens: 3, cachedInputTokens: 2 } },
  })
  notify('turn/completed', {
    turn: {
      id: CODEX_TURN,
      status: 'completed',
      items: [
        { type: 'agentMessage', phase: 'commentary', text: 'Fixture progress' },
        { type: 'agentMessage', phase: 'final_answer', text },
      ],
    },
  })
}

async function acp(member, receive, args) {
  const deepseek = member === 'deepseek'
  const send = (message) => emit({ jsonrpc: '2.0', ...message })
  const result = (id, value) => send({ id, result: value })
  const update = (payload) =>
    send({
      method: 'session/update',
      params: { sessionId: SESSION, update: payload },
    })
  const init = await receive('initialize')
  assert.equal(init.params.protocolVersion, 1)
  result(init.id, { protocolVersion: 1 })
  const open = await receive()
  const resume = open.method === 'session/resume'
  assert.ok(resume || open.method === 'session/new')
  if (resume) assert.equal(open.params.sessionId, SESSION)
  verifyCwd(open.params.cwd)
  if (deepseek) {
    assert.deepEqual(args.slice(0, 3), ['--profile', 'acp', '--patch'])
    assert.equal(basename(args[3]), 'dsh-openrouter.yml')
    assert.ok(['read-only', 'workspace-write'].includes(process.env.DSH_PERMISSION_MODE))
    assert.equal(open.params.mcpServers.length, 1)
    const [web] = open.params.mcpServers
    assert.equal(web.name, 'web')
    assert.equal(basename(web.command).toLowerCase(), process.platform === 'win32' ? 'node.exe' : 'node')
    assert.ok(web.args[0].startsWith('--env-file-if-exists='))
    assert.equal(basename(web.args[1]), 'mcp-cli.js')
    result(open.id, {
      sessionId: SESSION,
      configOptions: [
        { id: 'model', currentValue: JSON.stringify(['openrouter', '~deepseek/deepseek-flash-latest']) },
      ],
    })
  } else {
    assert.deepEqual(args.slice(0, 3), ['acp', '--process-per-session', '--disable-telemetry'])
    assert.deepEqual(open.params.mcpServers, [])
    result(open.id, { sessionId: SESSION, _meta: { antigravity: { tier: { id: 'g1-pro-tier' } } } })
    const select = await receive('session/set_config_option')
    assert.deepEqual(select.params, { sessionId: SESSION, configId: 'model', value: 'gemini-4-neon-xhigh' })
    result(select.id, {
      configOptions: [
        { id: 'model', currentValue: 'gemini-4-neon' },
        { id: 'thought_level', currentValue: 'xhigh' },
      ],
    })
  }
  const prompt = await receive('session/prompt')
  assert.equal(prompt.params.sessionId, SESSION)
  verifyPrompt(prompt.params.prompt[0].text, args)
  const chunk = (messageId, text) =>
    update({
      sessionUpdate: 'agent_message_chunk',
      messageId,
      content: { type: 'text', text },
    })
  const toolCall = { toolCallId: 'fixture-tool', kind: 'execute', title: TOOL_TITLE, rawInput: TOOL_INPUT }
  chunk('progress', 'Fixture progress')
  update({ sessionUpdate: 'tool_call', ...toolCall })
  send({
    id: 'fixture-approval',
    method: 'session/request_permission',
    params: {
      sessionId: SESSION,
      toolCall,
      options: [
        { kind: 'allow_once', optionId: 'fixture-yes' },
        { kind: 'reject_once', optionId: 'fixture-no' },
      ],
    },
  })
  const decision = await receive()
  assert.equal(decision.id, 'fixture-approval')
  assert.equal(decision.result.outcome.outcome, 'selected')
  assert.ok(['fixture-yes', 'fixture-no'].includes(decision.result.outcome.optionId))
  const approved = decision.result.outcome.optionId === 'fixture-yes'
  if (
    (deepseek && process.env.DSH_PERMISSION_MODE === 'read-only') ||
    process.env.STANDIN_EXPECT_READ_ONLY === '1'
  )
    assert.equal(approved, false)
  update({ sessionUpdate: 'tool_call_update', toolCallId: 'fixture-tool', status: 'completed' })
  update({
    sessionUpdate: 'usage_update',
    used: 12,
    size: 100,
    _meta: { antigravity: { turnUsage: { totalTokens: 15, outputTokens: 3, cachedReadTokens: 2 } } },
  })
  chunk('answer', answer(member, resume, approved))
  result(prompt.id, {
    stopReason: 'end_turn',
    usage: { inputTokens: 10, totalTokens: 15, outputTokens: 3, cacheReadTokens: 2 },
  })
}

function report(error) {
  const file = process.env.STANDIN_ERROR_FILE
  if (file) writeFileSync(file, String(error.stack ?? error))
  console.error(error)
}

export async function serve(member, args = process.argv.slice(2)) {
  const input = createInterface({ input: process.stdin, crlfDelay: Infinity })[Symbol.asyncIterator]()
  const receive = async (method) => {
    const event = await input.next()
    assert.equal(event.done, false, 'input closed during the fixture protocol')
    const message = JSON.parse(event.value)
    if (method !== undefined) assert.equal(message.method, method)
    return message
  }
  const watchdog = setTimeout(
    () => {
      report(new Error('The fixture did not finish its protocol.'))
      process.exit(1)
    },
    Number(process.env.STANDIN_TIMEOUT_MS ?? 120_000),
  )

  try {
    assert.ok(['claude', 'codex', 'deepseek', 'gemini'].includes(member))
    if (process.env.STANDIN_EXPECT_CLEAN_ENV === '1') {
      assert.equal(process.env.OPENROUTER_API_KEY, member === 'deepseek' ? 'fixture-provider' : undefined)
      assert.equal(process.env.VALYU_API_KEY, member === 'deepseek' ? 'fixture-search' : undefined)
      for (const name of ['COUNCIL_CHAT', 'NODE_OPTIONS', 'CODEX_THREAD_ID', 'CLAUDECODE']) {
        assert.equal(process.env[name], undefined, `${name} leaked into the child`)
      }
    }
    const pids = process.env.STANDIN_PIDS_FILE
    if (pids) {
      const child = spawn(process.execPath, [fileURLToPath(import.meta.url), '--idle'], {
        stdio: 'ignore',
      })
      await new Promise((resolve, reject) => {
        child.once('spawn', resolve)
        child.once('error', reject)
      })
      writeFileSync(pids, JSON.stringify([process.pid, child.pid]))
    }
    if (member === 'claude') await claude(receive, args)
    else if (member === 'codex') await codex(receive, args)
    else await acp(member, receive, args)
    assert.equal((await input.next()).done, true, 'input stayed open after the final reply')
    if (process.env.STANDIN_EOF_FILE) writeFileSync(process.env.STANDIN_EOF_FILE, 'closed')
  } catch (error) {
    report(error)
    process.exitCode = 1
    process.stdin.destroy()
  } finally {
    clearTimeout(watchdog)
  }
}

function running(pid) {
  try {
    process.kill(pid, 0)
  } catch (error) {
    if (error.code === 'ESRCH') return false
    throw error
  }
  if (process.platform === 'linux') {
    try {
      const stat = readFileSync(`/proc/${pid}/stat`, 'utf8')
      return stat.slice(stat.lastIndexOf(')') + 2, stat.lastIndexOf(')') + 3) !== 'Z'
    } catch (error) {
      if (error.code === 'ENOENT') return false
      throw error
    }
  }
  return true
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const [member, ...args] = process.argv.slice(2)
  if (member === '--idle') {
    setInterval(() => {}, 1_000)
  } else if (member === '--assert-exited') {
    const pids = JSON.parse(readFileSync(args[0], 'utf8'))
    for (let attempt = 0; attempt < 50 && pids.some(running); attempt++) await delay(20)
    assert.deepEqual(pids.filter(running), [], 'fixture processes still running')
  } else {
    await serve(member, args)
  }
}
