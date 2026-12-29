import { describe, expect, it, vi } from 'vitest'
import { branch, Council, redoVerdict } from '../src/lib/council'
import type { Transport } from '../src/lib/native'
import {
  createChat,
  type Chat,
  type ChatOptions,
  type Message,
  type Permission,
  type Progress,
  type Reply,
  type Turn,
} from '../src/lib/types'

function pending<T>() {
  let resolve!: (value: T) => void
  let reject!: (reason: Error) => void
  const promise = new Promise<T>((done, fail) => {
    resolve = done
    reject = fail
  })
  return { promise, resolve, reject }
}

class RecordingTransport implements Transport {
  readonly turns: {
    turn: Turn
    emit: (event: Progress) => void
    reply: (value: Reply) => void
    fail: (error: Error) => void
  }[] = []
  readonly stop = vi.fn<Transport['stop']>(async () => {})
  readonly decide = vi.fn<Transport['decide']>(async () => {})

  run(turn: Turn, emit: (event: Progress) => void) {
    const result = pending<Reply>()
    this.turns.push({ turn, emit, reply: result.resolve, fail: result.reject })
    return result.promise
  }

  at(index: number) {
    return vi.waitFor(
      () => {
        expect(this.turns.length).toBeGreaterThan(index)
        return this.turns[index]!
      },
      { interval: 5, timeout: 500 },
    )
  }

  get members() {
    return this.turns.map(({ turn }) => turn.member)
  }
}

const defaults: ChatOptions = {
  title: 'Cache design',
  folder: 'C:\\Projects\\cache',
  members: ['claude', 'codex'],
  mode: 'chat',
  lean: false,
  effort: 'high',
  budget: 12,
}
const question: Message = {
  id: 'question',
  at: 1,
  from: 'user',
  kind: 'question',
  text: 'What should the cache retain?',
}
const answer: Message = {
  id: 'answer',
  at: 2,
  from: 'claude',
  kind: 'answer',
  questionId: question.id,
  text: 'Idle entries last ten minutes.',
  bookmarked: true,
}
const permission: Permission = {
  id: 'permission',
  description: 'Inspect the cache configuration',
  choices: [
    { id: 'allow', label: 'Allow once' },
    { id: 'deny', label: 'Deny' },
  ],
}

function setup(options: Partial<ChatOptions> = {}, yolo = false) {
  const chat = createChat({ ...defaults, ...options })
  const transport = new RecordingTransport()
  const changed = vi.fn<(chat: Chat, message?: Message) => Promise<void>>(async () => {})
  const warn = vi.fn<(message: string) => void>()
  const council = new Council(transport, { changed, warn, yolo: () => yolo })
  return { chat, council, transport, changed, warn }
}

describe('chat delivery', () => {
  it('routes a direct answer through peer replies and enforces each sender’s reply budget', async () => {
    const { chat, council, transport, warn } = setup({ budget: 1 })
    chat.draft = '@claude inspect the cache.'
    const running = council.send(chat, false)

    const opening = await transport.at(0)
    expect(opening.turn).toMatchObject({ member: 'claude', cwd: defaults.folder, resume: undefined })
    opening.reply({ text: 'Codex, check the TTL.', session: 'claude-session' })
    const peer = await transport.at(1)
    expect(peer.turn).toMatchObject({ member: 'codex', resume: undefined })
    expect(peer.turn.prompt).toContain(
      '## Incoming peer message\n[#2] @claude → @codex (answer)\n> @codex, check the TTL.',
    )
    peer.reply({ text: '@claude the current TTL is lower.', usage: { input: 20, output: 8 } })
    const last = await transport.at(2)
    expect(last.turn).toMatchObject({ member: 'claude', resume: 'claude-session' })
    expect(last.turn.prompt).toContain('> @claude the current TTL is lower.')
    last.reply({ text: '@codex please check this again.' })
    await running

    expect(transport.members).toEqual(['claude', 'codex', 'claude'])
    expect(chat.messages.map(({ kind }) => kind)).toEqual(['question', 'answer', 'answer', 'answer'])
    expect(chat.messages[0]).toMatchObject({ to: ['claude'], text: '@claude inspect the cache.' })
    expect(chat.messages[1]).toMatchObject({ text: '@codex, check the TTL.', to: ['codex'] })
    expect(chat.messages[2]).toMatchObject({ sourceId: chat.messages[1].id, usage: { input: 20, output: 8 } })
    expect(chat.messages.slice(1).map(({ questionId }) => questionId)).toEqual(
      Array(3).fill(chat.messages[0].id),
    )
    expect(warn).toHaveBeenCalledExactlyOnceWith(
      'Reply limit reached for @claude. Send another message to continue.',
    )
  })

  it('blocks direct sends to muted members and skips muted peer recipients', async () => {
    const { chat, council, transport, changed } = setup({ members: ['claude', 'codex', 'deepseek'] })
    chat.muted = ['codex']
    chat.draft = '@codex inspect the cache.'
    await expect(council.send(chat, false)).rejects.toThrow('Choose an unmuted member first.')
    expect(chat.draft).toBe('@codex inspect the cache.')
    expect(changed).not.toHaveBeenCalled()

    chat.draft = '@claude inspect the cache.'
    const running = council.send(chat, false)
    const opening = await transport.at(0)
    chat.muted.push('deepseek')
    opening.reply({ text: '@codex and @deepseek please verify the TTL.' })
    await running
    expect(transport.members).toEqual(['claude'])
    expect(chat.messages).toHaveLength(2)
    await expect(council.special(chat, ['codex', 'deepseek'], { kind: 'summary' })).rejects.toThrow(
      'Unmute a member first.',
    )
  })

  it('freezes independent and discussion batches and waits for Discuss before routing peer tags', async () => {
    const { chat, council, transport, changed } = setup()
    chat.messages.push(question, answer)
    chat.sessions = { claude: 'claude-history', codex: 'codex-history' }
    const draft = 'How should we invalidate idle entries?'
    chat.draft = draft
    const independent = council.send(chat, true)
    const claude = await transport.at(0)
    const codex = await transport.at(1)
    for (const { turn } of [claude, codex]) {
      expect(turn.prompt).toContain('Answer independently using the supplied snapshot.')
      expect(turn.prompt).toContain(answer.text)
      expect(turn.prompt).toContain(draft)
    }
    expect(claude.turn.resume).toBe('claude-history')
    expect(codex.turn.resume).toBe('codex-history')

    const claudeText = '@codex use a generation counter.'
    const codexText = '@claude invalidate only on writes.'
    claude.reply({ text: claudeText, session: 'claude-independent' })
    await vi.waitFor(() => expect(chat.messages.at(-1)?.text).toBe(claudeText))
    expect(codex.turn.prompt).not.toContain(claudeText)
    expect(transport.turns).toHaveLength(2)
    codex.reply({ text: codexText })
    await independent

    const active = chat.messages[2]
    expect(active.independent).toBe(true)
    expect(chat.independentId).toBe(active.id)
    expect(chat.messages.slice(3).map(({ text, to }) => [text, to])).toEqual([
      [claudeText, undefined],
      [codexText, undefined],
    ])
    expect(transport.turns).toHaveLength(2)

    const discussion = council.discuss(chat)
    const discussClaude = await transport.at(2)
    const discussCodex = await transport.at(3)
    expect(chat.independentId).toBeUndefined()
    expect(changed).toHaveBeenCalledWith(chat)
    for (const { turn } of [discussClaude, discussCodex]) {
      expect(turn.prompt).toContain('opened discussion')
      expect(turn.prompt).toContain(claudeText)
      expect(turn.prompt).toContain(codexText)
    }
    const comparison = '@codex that conflicts with the eviction policy.'
    discussClaude.reply({ text: comparison })
    await vi.waitFor(() => expect(chat.messages.at(-1)?.text).toBe(comparison))
    const comparisonId = chat.messages.at(-1)!.id
    expect(discussCodex.turn.prompt).not.toContain(comparison)
    expect(transport.turns).toHaveLength(4)
    discussCodex.reply({ text: '[NO_REPLY]' })
    const followUp = await transport.at(4)
    expect(followUp.turn.member).toBe('codex')
    expect(followUp.turn.prompt).toContain(comparison)
    followUp.reply({ text: '[NO_REPLY]' })
    await discussion

    expect(transport.members).toEqual(['claude', 'codex', 'claude', 'codex', 'codex'])
    expect(chat.messages.slice(-2)).toMatchObject([
      { kind: 'quiet', text: 'Nothing to add', questionId: active.id },
      { kind: 'quiet', text: 'Nothing to add', questionId: active.id, sourceId: comparisonId },
    ])
  })

  it('gives each member one reaction opportunity after a regular group answer', async () => {
    const { chat, council, transport } = setup()
    chat.draft = 'Choose a cache key.'
    const running = council.send(chat, false)
    const claude = await transport.at(0)
    const codex = await transport.at(1)
    claude.reply({ text: 'Use the URL as a key.' })
    codex.reply({ text: 'Include the user identifier.' })
    const claudeReaction = await transport.at(2)
    const codexReaction = await transport.at(3)
    for (const { turn } of [claudeReaction, codexReaction]) {
      expect(turn.prompt).toContain('Use the URL as a key.')
      expect(turn.prompt).toContain('Include the user identifier.')
      expect(turn.prompt).toContain('Review the other members’ replies')
      expect(turn.prompt).not.toContain('opened discussion')
      expect(turn.prompt).toContain('[NO_REPLY]')
    }
    claudeReaction.reply({ text: 'Include the user identifier for private responses.' })
    codexReaction.reply({ text: '[NO_REPLY]' })
    await running
    expect(transport.members).toEqual(['claude', 'codex', 'claude', 'codex'])
  })

  it('wraps up once per recipient even when a final answer tags another member', async () => {
    const { chat, council, transport } = setup()
    chat.messages.push({ ...question, independent: true }, answer)
    chat.independentId = question.id
    chat.draft = 'Please wrap this up!'
    const running = council.send(chat, true)
    for (const index of [0, 1]) {
      const call = await transport.at(index)
      expect(call.turn.prompt).toContain('one concise final conclusion')
      expect(call.turn.prompt).toContain(answer.text)
      call.reply({ text: '@everyone keep the TTL short.' })
    }
    await running

    expect(chat.independentId).toBeUndefined()
    expect(chat.messages.slice(2)).toMatchObject([
      { kind: 'question', independent: false, to: ['claude', 'codex'] },
      { kind: 'wrap', text: '@everyone keep the TTL short.' },
      { kind: 'wrap', text: '@everyone keep the TTL short.' },
    ])
    expect(transport.members).toEqual(['claude', 'codex'])
  })

  it('records an unexpected no-reply as a retryable error without saving the failed session', async () => {
    const { chat, council, transport } = setup()
    chat.draft = '@claude inspect the cache.'
    const running = council.send(chat, false)
    const first = await transport.at(0)
    first.reply({ text: '[NO_REPLY]', session: 'failed-session' })
    await running

    expect(chat.messages.at(-1)).toMatchObject({ kind: 'error', retry: { kind: 'answer' } })
    expect(chat.sessions.claude).toBeUndefined()
  })

  it('retries the original question in a fresh session after a resumed turn fails', async () => {
    const { chat, council, transport } = setup()
    chat.messages.push(question, answer)
    chat.sessions.claude = 'expired-session'
    chat.draft = '@claude check my cache assumption.'
    chat.draftQuote = { messageId: answer.id, text: 'ten minutes' }
    const original = council.send(chat, false)
    const interrupted = await transport.at(0)
    expect(interrupted.turn.resume).toBe('expired-session')
    interrupted.fail(new Error('Session unavailable'))
    await original

    const failed = chat.messages.at(-1)!
    expect(failed).toMatchObject({ kind: 'error', text: 'Session unavailable', retry: { kind: 'answer' } })
    expect(chat.sessions.claude).toBeUndefined()
    expect(chat.draftQuote).toBeUndefined()
    const newerQuestion = { ...question, id: 'newer', text: 'Can you benchmark lookups?' }
    chat.messages.push(newerQuestion)
    const retried = council.retry(chat, failed)
    const fresh = await transport.at(1)
    expect(fresh.turn).toMatchObject({ member: 'claude', resume: undefined })
    expect(fresh.turn.prompt).toContain(
      '## Current user request\n[#3] @user → @claude (question)\n> @claude check my cache assumption.',
    )
    expect(fresh.turn.prompt).toContain('Quoted excerpt from [#2]\n> ten minutes')
    fresh.reply({ text: 'Verified the configured duration.', session: 'fresh-session' })
    await retried

    expect(chat.messages.at(-1)).toMatchObject({ kind: 'answer', questionId: failed.questionId })
    expect(chat.sessions.claude).toBe('fresh-session')
    expect(transport.members).toEqual(['claude', 'claude'])
  })
})

describe('approval and cancellation', () => {
  it('withdraws exactly the matching request even when a decision is in flight', async () => {
    const { chat, council, transport } = setup({ members: ['claude'] })
    chat.draft = 'Check the configuration.'
    const running = council.send(chat, false)
    const turn = await transport.at(0)
    const task = council.task(chat, 'claude')!
    turn.emit({ type: 'permission', permission })
    turn.emit({ type: 'dismiss', id: 'unrelated' })
    expect(task.permission).toEqual(permission)
    turn.emit({ type: 'dismiss', id: permission.id })
    expect(task.permission).toBeUndefined()
    expect(task.status).toBe('Working…')
    const second = { ...permission, id: 'next' }
    turn.emit({ type: 'permission', permission: second })
    const decision = pending<void>()
    transport.decide.mockReturnValueOnce(decision.promise)
    const sending = council.decide(task, 'allow')
    turn.emit({ type: 'dismiss', id: second.id })
    decision.reject(new Error('No longer pending'))
    await expect(sending).rejects.toThrow('No longer pending')
    expect(task.permission).toBeUndefined()
    turn.reply({ text: 'Ready.' })
    await running
  })

  it('holds a verdict batch for approval and ignores progress and a reply after Stop', async () => {
    const { chat, council, transport } = setup({ mode: 'verdict', moderator: 'deepseek', rounds: 2 })
    chat.sessions.codex = 'previous-session'
    const running = council.verdict(chat, 'Which invalidation strategy should we use?')
    const claude = await transport.at(0)
    const codex = await transport.at(1)
    claude.reply({ text: 'Invalidate on write.' })
    codex.emit({ type: 'permission', permission })
    const task = council.task(chat, 'codex')!
    codex.emit({ type: 'status', text: 'Checking configuration' })
    codex.emit({ type: 'delta', text: 'Buffered output' })
    await vi.waitFor(() => expect(chat.messages).toHaveLength(2))
    expect(council.busy(chat)).toBe(true)
    expect(transport.turns).toHaveLength(2)
    expect(task).toMatchObject({
      status: 'Needs attention',
      permission,
      stream: 'Buffered output',
      log: ['Checking configuration'],
    })

    await council.decide(task, 'unknown-choice')
    expect(transport.decide).not.toHaveBeenCalled()
    transport.decide.mockRejectedValueOnce(new Error('Approval channel unavailable'))
    await expect(council.decide(task, 'allow')).rejects.toThrow('Approval channel unavailable')
    expect(task).toMatchObject({ permission, status: 'Needs attention' })
    await council.decide(task, 'deny')
    expect(transport.decide.mock.calls).toEqual([
      [codex.turn.id, permission.id, 'allow'],
      [codex.turn.id, permission.id, 'deny'],
    ])
    expect(task.permission).toBeUndefined()

    const laterPermission = { ...permission, id: 'later-permission' }
    codex.emit({ type: 'permission', permission: laterPermission })
    council.stop(chat)
    const permissionAtStop = task.permission
    await council.decide(task, 'allow')
    codex.emit({ type: 'delta', text: 'Ignore this output' })
    codex.emit({ type: 'permission', permission })
    codex.reply({ text: 'Late result', session: 'late-session' })
    await running

    expect(permissionAtStop).toBeUndefined()
    expect(transport.stop).toHaveBeenCalledExactlyOnceWith(codex.turn.id)
    expect(transport.decide).toHaveBeenCalledTimes(2)
    expect(task).toMatchObject({ status: 'Stopped', stream: 'Buffered output', stopped: true })
    expect(task.permission).toBeUndefined()
    expect(chat.sessions.codex).toBe('previous-session')
    expect(chat.messages.map(({ text }) => text)).toEqual([
      'Which invalidation strategy should we use?',
      'Invalidate on write.',
    ])
    expect(transport.members).toEqual(['claude', 'codex'])
    expect(council.busy(chat)).toBe(false)
  })

  it('keeps a delayed approval rejection from restoring a finished turn’s permission', async () => {
    const { chat, council, transport } = setup()
    chat.draft = '@claude check the settings.'
    const running = council.send(chat, false)
    const first = await transport.at(0)
    const deciding = pending<void>()
    transport.decide.mockReturnValueOnce(deciding.promise)
    first.emit({ type: 'permission', permission })
    const task = council.task(chat, 'claude')!
    const outcome = expect(council.decide(task, 'allow')).rejects.toThrow('Delayed approval failure')
    first.reply({ text: 'The first turn finished.' })
    await running

    chat.draft = '@claude check the defaults next.'
    const next = council.send(chat, false)
    const second = await transport.at(1)
    const nextPermission = { ...permission, id: 'next-permission' }
    second.emit({ type: 'permission', permission: nextPermission })
    first.emit({ type: 'delta', text: 'Previous turn output' })
    deciding.reject(new Error('Delayed approval failure'))
    await outcome
    expect(council.task(chat, 'claude')).toMatchObject({
      id: second.turn.id,
      permission: nextPermission,
      stream: '',
    })
    second.reply({ text: 'The second turn finished.' })
    await next

    expect(task.permission).toBeUndefined()
    expect(task.status).toBe('Finished')
  })

  it('cancels before delivery when saving the initial question is still pending', async () => {
    const { chat, council, transport, changed } = setup()
    const save = pending<void>()
    changed.mockReturnValueOnce(save.promise)
    chat.draft = 'Check the new cache key.'
    const running = council.send(chat, false)
    expect(council.busy(chat)).toBe(true)
    expect(chat.messages).toMatchObject([{ kind: 'question' }])
    council.stop(chat)
    save.resolve(undefined)
    await running

    expect(transport.turns).toHaveLength(0)
    expect(transport.stop).not.toHaveBeenCalled()
    expect(council.busy(chat)).toBe(false)
  })

  it('rejects overlapping actions in one chat and keeps another chat running', async () => {
    const { chat, council, transport } = setup()
    const other = createChat({ ...defaults, title: 'Other project', members: ['claude'] })
    chat.draft = '@claude check project A.'
    const first = council.send(chat, false)
    const firstCall = await transport.at(0)
    chat.draft = '@codex verify that afterward.'
    await expect(council.send(chat, false)).rejects.toThrow('A round is already running')
    await expect(council.special(chat, ['codex'], { kind: 'summary' })).rejects.toThrow(
      'A round is already running',
    )
    expect(chat.draft).toBe('@codex verify that afterward.')
    expect(chat.messages).toHaveLength(1)

    other.draft = 'Check project B.'
    const second = council.send(other, false)
    const secondCall = await transport.at(1)
    council.stop(chat, 'claude')
    firstCall.reply({ text: 'Discarded result', session: 'discarded-session' })
    await first
    expect(chat.messages).toHaveLength(1)
    expect(chat.sessions).toEqual({})
    expect(transport.stop).toHaveBeenCalledExactlyOnceWith(firstCall.turn.id)
    expect(council.busy(chat)).toBe(false)
    expect(council.busy(other)).toBe(true)
    secondCall.reply({ text: 'Project B verified.', session: 'other-session' })
    await second
    expect(other.messages.at(-1)).toMatchObject({ text: 'Project B verified.' })
    expect(other.sessions.claude).toBe('other-session')
    expect(council.busy(other)).toBe(false)
  })

  it('keeps the round busy until all in-flight members settle after a save failure', async () => {
    const { chat, council, transport, changed } = setup()
    changed.mockImplementation(async (_chat, message) => {
      if (message?.from === 'claude') throw new Error('Save rejected')
    })
    chat.draft = 'Check the cache configuration.'
    const running = council.send(chat, false)
    const rejected = expect(running).rejects.toThrow('Save rejected')
    const claude = await transport.at(0)
    const codex = await transport.at(1)
    claude.reply({ text: 'Claude’s answer.' })
    await vi.waitFor(() => expect(chat.messages.at(-1)?.text).toBe('Claude’s answer.'))
    expect(council.busy(chat)).toBe(true)
    expect(council.task(chat, 'codex')?.id).toBe(codex.turn.id)
    codex.reply({ text: 'Codex’s answer.' })
    await rejected
    expect(council.busy(chat)).toBe(false)
    expect(transport.turns).toHaveLength(2)
  })
})

describe('verdicts', () => {
  it('freezes critique rounds, uses earlier answers after dropouts, and redoes only the moderator turn', async () => {
    const { chat, council, transport } = setup(
      {
        mode: 'verdict',
        members: ['claude', 'codex', 'deepseek'],
        moderator: 'gemini',
        rounds: 3,
        anonymous: true,
      },
      true,
    )
    chat.sessions = { gemini: 'from-chat', claude: 'from-chat' }
    const running = council.verdict(chat, 'Choose an eviction strategy.')
    const claudeFirst = await transport.at(0)
    const codexFirst = await transport.at(1)
    const deepseekFirst = await transport.at(2)
    const priorClaude = 'Start with LRU.'
    const priorCodex = 'Track a frequency count.'
    claudeFirst.reply({ text: priorClaude, session: 'isolated-claude' })
    codexFirst.reply({ text: priorCodex })
    await vi.waitFor(() => expect(chat.messages).toHaveLength(3))
    expect(transport.turns).toHaveLength(3)
    expect(deepseekFirst.turn.prompt).toContain('Answer the question independently')
    expect(deepseekFirst.turn.prompt).not.toContain(priorClaude)
    expect(deepseekFirst.turn.prompt).not.toContain(priorCodex)
    deepseekFirst.fail(new Error('First round disconnected'))

    const claudeSecond = await transport.at(3)
    const codexSecond = await transport.at(4)
    const deepseekSecond = await transport.at(5)
    expect(claudeSecond.turn.prompt).toContain(`## Your previous answer (round 1)\n> ${priorClaude}`)
    expect(claudeSecond.turn.prompt).toContain(`## Response 1 (round 1)\n> ${priorCodex}`)
    expect(claudeSecond.turn.prompt).toContain('## Response 2\n(No usable answer recorded.)')
    const revisedClaude = 'Use segmented LRU.'
    claudeSecond.reply({ text: revisedClaude })
    expect(codexSecond.turn.prompt).not.toContain(revisedClaude)
    expect(deepseekSecond.turn.prompt).not.toContain(revisedClaude)
    codexSecond.fail(new Error('Second round disconnected'))
    deepseekSecond.reply({ text: 'Measure scan resistance.' })

    const claudeThird = await transport.at(6)
    const codexThird = await transport.at(7)
    const deepseekThird = await transport.at(8)
    expect(deepseekThird.turn.prompt).toContain(`## Response 1 (round 2)\n> ${revisedClaude}`)
    expect(deepseekThird.turn.prompt).toContain(`## Response 2 (round 1)\n> ${priorCodex}`)
    expect(deepseekThird.turn.prompt).not.toContain(priorClaude)
    claudeThird.fail(new Error('Final round disconnected'))
    codexThird.fail(new Error('Final round disconnected'))
    const revisedDeepseek = 'Protect the cache from one-time scans.'
    deepseekThird.reply({ text: revisedDeepseek })

    const moderator = await transport.at(9)
    expect(moderator.turn.member).toBe('gemini')
    expect(moderator.turn.prompt).toContain(`## Response 1 (round 2)\n> ${revisedClaude}`)
    expect(moderator.turn.prompt).toContain(`## Response 2 (round 1)\n> ${priorCodex}`)
    expect(moderator.turn.prompt).toContain(`## Response 3 (round 3)\n> ${revisedDeepseek}`)
    expect(moderator.turn.prompt).toContain('Score the available positions provisionally')
    expect(moderator.turn.prompt).not.toMatch(/@claude|@codex|@deepseek|disconnected/)
    const verdict = 'Use segmented LRU and measure scan resistance.'
    moderator.reply({ text: verdict, session: 'isolated-moderator' })
    await running

    expect(transport.turns).toHaveLength(10)
    for (const { turn } of transport.turns)
      expect(turn).toMatchObject({ readOnly: true, resume: undefined, yolo: false })
    expect(chat.sessions).toEqual({ gemini: 'from-chat', claude: 'from-chat' })
    expect(chat.messages.at(-1)).toMatchObject({
      kind: 'verdict',
      questionId: chat.messages[0].id,
      round: 3,
      text: verdict,
    })
    const redone = redoVerdict(chat, 'codex')
    expect(redone).toMatchObject({
      origin: { id: chat.id, title: chat.title, messageId: chat.messages.at(-1)!.id },
      rounds: 3,
      sessions: {},
    })
    expect(redone.id).not.toBe(chat.id)
    expect(redone.messages.map(({ kind }) => kind)).toEqual([
      'question',
      'answer',
      'answer',
      'answer',
      'answer',
      'answer',
    ])
    const newVerdict = council.verdict(redone)
    const newModerator = await transport.at(10)
    expect(newModerator.turn).toMatchObject({ member: 'codex', readOnly: true, resume: undefined })
    expect(newModerator.turn.prompt).toBe(moderator.turn.prompt)
    newModerator.reply({ text: 'Revised verdict with the benchmark caveat.' })
    await newVerdict

    expect(transport.turns).toHaveLength(11)
    expect(redone.messages.at(-1)).toMatchObject({ kind: 'verdict', from: 'codex' })
    expect(chat.messages.at(-1)?.text).toBe(verdict)
  })

  it('asks for a retry when fewer than two members answer and moderates after a successful retry', async () => {
    const { chat, council, transport } = setup({ mode: 'verdict', moderator: 'deepseek' })
    const running = council.verdict(chat, 'What is the safest default?')
    const rejected = expect(running).rejects.toThrow('The moderator needs two successful answers.')
    const claude = await transport.at(0)
    const codex = await transport.at(1)
    claude.reply({ text: 'Use a short TTL.' })
    codex.fail(new Error('Provider offline'))
    await rejected
    expect(transport.turns).toHaveLength(2)
    expect(() => redoVerdict(chat, 'gemini')).toThrow('A redo needs two saved answers.')

    const failed = chat.messages.at(-1)!
    expect(failed).toMatchObject({ kind: 'error', round: 1, retry: { kind: 'round' } })
    const retry = council.retry(chat, failed)
    const retried = await transport.at(2)
    expect(retried.turn).toMatchObject({
      member: 'codex',
      resume: undefined,
      readOnly: true,
      prompt: codex.turn.prompt,
    })
    retried.reply({ text: 'Invalidate on writes.' })
    await retry
    expect(transport.turns).toHaveLength(3)

    const moderation = council.verdict(chat)
    const moderator = await transport.at(3)
    expect(moderator.turn.prompt).toContain('Score agreement among final-round answers only')
    moderator.reply({ text: 'Combine both safeguards.' })
    await moderation
    expect(chat.messages.at(-1)).toMatchObject({ kind: 'verdict', from: 'deepseek' })
  })

  it('excludes a saved no-reply sentinel and a blank from the usable verdict answers', async () => {
    const { chat, council, transport } = setup({
      mode: 'verdict',
      moderator: 'gemini',
      members: ['claude', 'codex', 'deepseek'],
    })
    chat.messages.push(
      question,
      answer,
      { ...answer, id: 'silent', from: 'codex', text: '[NO_REPLY]' },
      { ...answer, id: 'blank', from: 'deepseek', text: '  ' },
    )
    expect(() => redoVerdict(chat, 'gemini')).toThrow('A redo needs two saved answers.')
    await expect(council.verdict(chat)).rejects.toThrow('The moderator needs two successful answers.')
    expect(transport.turns).toHaveLength(0)
  })
})

describe('branches and read-only actions', () => {
  it('copies history through the selected point and starts added reviewers with fresh sessions', async () => {
    const {
      chat: source,
      council,
      transport,
    } = setup({ members: ['claude', 'codex', 'gemini'], writer: 'codex' }, true)
    const savedCheck: Message = {
      id: 'saved-check',
      at: 3,
      from: 'codex',
      kind: 'check',
      questionId: question.id,
      sourceId: answer.id,
      checkMode: 'files',
      text: 'The default is set in cache.toml.',
    }
    source.messages.push(question, answer, savedCheck, {
      ...question,
      id: 'after-branch',
      text: 'Later investigation',
    })
    source.muted = ['gemini']
    source.sessions = { claude: 'parent-claude', codex: 'parent-codex', gemini: 'parent-gemini' }
    const copy = branch(source, savedCheck, {
      ...defaults,
      title: 'Cache branch',
      members: ['claude', 'deepseek'],
      writer: 'deepseek',
    })
    expect(copy).toMatchObject({
      origin: { id: source.id, title: source.title, messageId: savedCheck.id },
      members: ['claude', 'codex', 'gemini', 'deepseek'],
      writer: 'codex',
      muted: ['gemini'],
      messages: [question, answer, savedCheck],
      sessions: {},
      folder: source.folder,
      mode: 'chat',
    })
    expect(copy.messages).toHaveLength(3)
    copy.messages[1].bookmarked = false
    expect(source.messages[1].bookmarked).toBe(true)
    expect(() => branch(source, { ...savedCheck, text: 'Stale branch point' }, defaults)).toThrow(
      'Choose the message again',
    )

    copy.draft = '@deepseek review the inherited TTL assumption.'
    const running = council.send(copy, false)
    const reviewer = await transport.at(0)
    expect(reviewer.turn).toMatchObject({
      member: 'deepseek',
      resume: undefined,
      readOnly: true,
      cwd: source.folder,
      yolo: false,
    })
    expect(reviewer.turn.prompt).toContain('This is a branch')
    expect(reviewer.turn.prompt).toContain('Only @codex can edit')
    expect(reviewer.turn.prompt).toContain(answer.text)
    expect(reviewer.turn.prompt).toContain(savedCheck.text)
    expect(reviewer.turn.prompt).not.toContain('Later investigation')
    reviewer.reply({ text: 'The check agrees with the stated default.', session: 'branch-deepseek' })
    await running

    expect(copy.sessions).toEqual({ deepseek: 'branch-deepseek' })
    expect(source.sessions).toEqual({ claude: 'parent-claude', codex: 'parent-codex', gemini: 'parent-gemini' })
    expect(source.messages).toHaveLength(4)
  })

  it('only lets the designated writer edit and isolates independent reviews of that writer’s update', async () => {
    const { chat, council, transport } = setup(
      { members: ['claude', 'codex', 'gemini'], writer: 'codex', lean: true, effort: 'xhigh' },
      true,
    )
    chat.sessions = { claude: 'claude-chat', codex: 'codex-chat', gemini: 'gemini-chat' }
    chat.draft = '@codex update the default TTL.'
    const writing = council.send(chat, false)
    const writer = await transport.at(0)
    expect(writer.turn).toMatchObject({
      member: 'codex',
      readOnly: false,
      resume: 'codex-chat',
      lean: true,
      effort: 'xhigh',
      yolo: false,
    })
    expect(writer.turn.prompt).toContain('designated writer')
    writer.reply({ text: 'I updated the default TTL in cache.toml.', session: 'codex-after-edit' })
    await writing
    const update = chat.messages.at(-1)!

    const reviewing = council.special(chat, ['claude', 'gemini'], { kind: 'review', source: update })
    for (const index of [1, 2]) {
      const reviewer = await transport.at(index)
      expect(reviewer.turn).toMatchObject({
        readOnly: true,
        resume: undefined,
        lean: true,
        effort: 'xhigh',
        yolo: false,
      })
      expect(reviewer.turn.prompt).toContain('relevant files and diff')
      expect(reviewer.turn.prompt).toContain(`## Writer’s update\n[#2] @codex (answer)\n> ${update.text}`)
      reviewer.reply({
        text: '@codex the new value is consistent with the config schema.',
        session: 'isolated-review',
      })
    }
    await reviewing
    expect(transport.members).toEqual(['codex', 'claude', 'gemini'])
    expect(chat.messages.slice(2)).toMatchObject([
      { from: 'claude', kind: 'review', sourceId: update.id, questionId: update.questionId },
      { from: 'gemini', kind: 'review', sourceId: update.id, questionId: update.questionId },
    ])
    expect(chat.sessions).toEqual({ claude: 'claude-chat', codex: 'codex-after-edit', gemini: 'gemini-chat' })
  })

  it('links a summary, a cross-check and the author’s revision to their original evidence', async () => {
    const { chat, council, transport, changed } = setup(
      { members: ['claude', 'codex', 'gemini'], writer: 'gemini' },
      true,
    )
    const recent = { ...question, id: 'recent', text: 'Which metrics should we expose?' }
    chat.messages.push(question, answer, recent)
    chat.sessions = { claude: 'existing-claude', gemini: 'existing-gemini' }

    const summary = council.special(chat, ['gemini'], { kind: 'summary', question })
    const summaryCall = await transport.at(0)
    expect(summaryCall.turn).toMatchObject({ member: 'gemini', readOnly: true, yolo: false, resume: undefined })
    expect(summaryCall.turn.prompt).toContain('[#2] @claude (answer)')
    expect(summaryCall.turn.prompt).toContain('## Current user request\n[#1] @user (question)')
    const summaryText = '## Recommendation\nConfirm the stated retention [#2].'
    summaryCall.reply({ text: summaryText, session: 'isolated-summary' })
    await summary
    expect(chat.messages.at(-1)).toMatchObject({ kind: 'summary', questionId: question.id, text: summaryText })

    const checking = council.special(chat, ['gemini'], {
      kind: 'check',
      source: answer,
      quote: 'ten minutes',
      checkMode: 'files',
    })
    const firstCheck = await transport.at(1)
    expect(firstCheck.turn).toMatchObject({ member: 'gemini', readOnly: true, yolo: false, resume: undefined })
    expect(firstCheck.turn.prompt).toContain('## Claim to check from @claude [#2]\n> ten minutes')
    expect(firstCheck.turn.prompt).toContain('clickable file paths and line numbers')
    firstCheck.fail(new Error('Could not read configuration'))
    await checking
    const failed = chat.messages.at(-1)!
    expect(failed).toMatchObject({
      kind: 'error',
      questionId: question.id,
      sourceId: answer.id,
      quote: 'ten minutes',
      checkMode: 'files',
      retry: { kind: 'check' },
    })
    const retry = council.retry(chat, failed)
    const secondCheck = await transport.at(2)
    expect(secondCheck.turn.prompt).toContain('## Claim to check from @claude [#2]\n> ten minutes')
    const checkText = 'The configuration specifies five minutes [cache.toml:12](cache.toml#L12).'
    secondCheck.reply({ text: checkText, session: 'isolated-check', usage: { output: 22 } })
    await retry
    const check = chat.messages.at(-1)!
    expect(check).toMatchObject({
      kind: 'check',
      questionId: question.id,
      sourceId: answer.id,
      quote: 'ten minutes',
      checkMode: 'files',
      usage: { output: 22 },
    })

    const revision = council.special(chat, ['claude'], {
      kind: 'revision',
      source: check,
      feedback: 'Confirm units.',
    })
    const revisionCall = await transport.at(3)
    expect(revisionCall.turn).toMatchObject({
      member: 'claude',
      readOnly: true,
      yolo: false,
      resume: undefined,
    })
    expect(revisionCall.turn.prompt).toContain(
      `## Your original position\n[#2] @claude (answer)\n> ${answer.text}`,
    )
    expect(revisionCall.turn.prompt).toContain(
      `## Cross-check to consider\n[#6] @gemini (check)\n> ${checkText}`,
    )
    expect(revisionCall.turn.prompt).toContain('## Additional feedback\n> Confirm units.')
    revisionCall.reply({ text: 'REVISED\n\nIdle entries last five minutes.', session: 'isolated-revision' })
    await revision

    const revised = chat.messages.at(-1)!
    expect(revised).toMatchObject({
      kind: 'revision',
      questionId: question.id,
      sourceId: check.id,
      revision: 'revised',
      text: 'Idle entries last five minutes.',
    })
    expect(changed).toHaveBeenLastCalledWith(chat, revised)
    expect(chat.sessions).toEqual({ claude: 'existing-claude', gemini: 'existing-gemini' })
    expect(transport.turns).toHaveLength(4)
  })

  it.each([
    {
      label: 'enabled Gemini in an unrestricted chat',
      enabled: true,
      member: 'gemini',
      writer: undefined,
      readOnly: false,
      yolo: true,
    },
    {
      label: 'enabled Gemini as the designated writer',
      enabled: true,
      member: 'gemini',
      writer: 'gemini',
      readOnly: false,
      yolo: true,
    },
    {
      label: 'disabled Gemini',
      enabled: false,
      member: 'gemini',
      writer: undefined,
      readOnly: false,
      yolo: false,
    },
    {
      label: 'Gemini as a read-only reviewer',
      enabled: true,
      member: 'gemini',
      writer: 'codex',
      readOnly: true,
      yolo: false,
    },
    {
      label: 'another provider as the designated writer',
      enabled: true,
      member: 'codex',
      writer: 'codex',
      readOnly: false,
      yolo: false,
    },
  ] as const)('scopes approval bypass for $label', async ({ enabled, member, writer, readOnly, yolo }) => {
    const { chat, council, transport } = setup({ members: ['codex', 'gemini'], writer }, enabled)
    chat.draft = `@${member} inspect the cache configuration.`
    chat.sessions[member] = 'existing-session'
    const running = council.send(chat, false)
    const call = await transport.at(0)
    expect(call.turn).toMatchObject({ member, readOnly, yolo, resume: 'existing-session' })
    call.reply({ text: 'Configuration inspected.' })
    await running
    expect(transport.members).toEqual([member])
  })
})
