import { reactive } from 'vue'
import { addresses, peerTags, routing } from './mentions'
import { buildPrompt, parseRevision, type PromptJob } from './prompts'
import type { Transport } from './native'
import {
  createChat,
  isMember,
  uid,
  type Chat,
  type ChatOptions,
  type Member,
  type Message,
  type Permission,
  type Progress,
  type Turn,
} from './types'

export interface Activity {
  id: string
  member: Member
  status: string
  stream: string
  log: string[]
  permission?: Permission
  deciding?: string
  stopped: boolean
  ended?: boolean
}
interface Round {
  cancelled: boolean
  tasks: Partial<Record<Member, Activity>>
}
type Hooks = {
  changed: (chat: Chat, message?: Message) => Promise<void>
  yolo: () => boolean
  warn: (message: string) => void
}

export const lastQuestion = (chat: Chat) => chat.messages.findLast((m) => m.kind === 'question')
const questionFor = (chat: Chat, message?: Message) =>
  message?.questionId
    ? chat.messages.find((m) => m.id === message.questionId && m.kind === 'question')
    : lastQuestion(chat)
const answered = (r: Message | undefined): r is Message => !!r && r.kind !== 'quiet' && r.kind !== 'error'
const safeClone = <T>(obj: T): T => JSON.parse(JSON.stringify(obj))
const MAX_LOG = 80
const actionKinds = ['summary', 'challenge', 'check', 'revision', 'review', 'verdict', 'round']
export function branch(source: Chat, point: Message, options: ChatOptions): Chat {
  const index = source.messages.findIndex(
    (m) => m.id === point.id && m.from === point.from && m.text === point.text,
  )
  if (index < 0) throw new Error('Choose the message again in the original chat.')
  const copy = createChat({
    ...options,
    mode: 'chat',
    folder: source.folder,
    writer: source.writer,
    members: [...new Set([...source.members, ...options.members])],
  })
  copy.origin = { id: source.id, title: source.title, messageId: point.id }
  copy.muted = source.muted.slice()
  copy.messages = safeClone(source.messages.slice(0, index + 1))
  for (const m of copy.messages) m.inherited = true
  if (source.independentId && copy.messages.some((m) => m.id === source.independentId)) {
    copy.independentId = source.independentId
  }
  return copy
}

export const usableAnswer = (m: Message, questionId: string) =>
  m.questionId === questionId &&
  m.kind === 'answer' &&
  m.from !== 'user' &&
  !!m.text.trim() &&
  m.text.trim() !== '[NO_REPLY]'

export function redoVerdict(source: Chat, moderator: Member): Chat {
  const question = lastQuestion(source)
  if (!question || source.mode !== 'verdict') throw new Error('Open a saved verdict first.')
  const answers = source.messages.filter((m) => usableAnswer(m, question.id))
  if (new Set(answers.map((m) => m.from)).size < 2) throw new Error('A redo needs two saved answers.')
  const copy = createChat({
    mode: 'verdict',
    members: source.members.slice(),
    folder: source.folder,
    title: source.title + ' · Redo',
    moderator,
    lean: source.lean,
    budget: source.budget,
    rounds: source.rounds,
    effort: source.effort,
    anonymous: source.anonymous,
  })
  copy.messages = safeClone([question, ...answers])
  for (const m of copy.messages) m.inherited = true
  copy.origin = { id: source.id, title: source.title, messageId: source.messages.at(-1)!.id }
  return copy
}

export class Council {
  readonly rounds = reactive<Record<string, Round>>({})
  readonly activity = reactive<Record<string, Partial<Record<Member, Activity>>>>({})
  constructor(
    private transport: Transport,
    private hooks: Hooks,
  ) {}

  busy(chat: Chat) {
    return !!this.rounds[chat.id]
  }
  task(chat: Chat, member: Member) {
    return this.rounds[chat.id]?.tasks[member]
  }
  private async exclusive(chat: Chat, run: (round: Round) => Promise<void>) {
    if (this.busy(chat)) throw new Error('A round is already running in this chat.')
    this.rounds[chat.id] = { cancelled: false, tasks: {} }
    this.activity[chat.id] ??= {}
    const round = this.rounds[chat.id]
    try {
      await run(round)
    } finally {
      delete this.rounds[chat.id]
    }
  }

  private async append(chat: Chat, m: Message) {
    chat.messages.push(m)
    chat.updated = Date.now()
    await this.hooks.changed(chat, m)
  }
  stop(chat: Chat, member?: Member) {
    const round = this.rounds[chat.id]
    if (!round) return
    if (!member) round.cancelled = true
    for (const task of Object.values(round.tasks)) {
      if (task && (!member || task.member === member)) {
        task.stopped = true
        delete task.permission
        task.status = 'Stopping…'
        void this.transport.stop(task.id).catch((e) => this.hooks.warn(String(e)))
      }
    }
  }
  async decide(task: Activity, choice: string) {
    const permission = task.permission
    if (task.stopped || task.ended || !permission || !permission.choices.some((item) => item.id === choice))
      return
    delete task.permission
    task.deciding = permission.id
    task.status = 'Working…'
    try {
      await this.transport.decide(task.id, permission.id, choice)
    } catch (e) {
      if (task.deciding === permission.id && !task.permission && !task.stopped && !task.ended) {
        task.permission = permission
        task.status = 'Needs attention'
      }
      throw e
    } finally {
      if (task.deciding === permission.id) delete task.deciding
    }
  }

  private update(task: Activity, event: Progress) {
    if (task.stopped) return
    if (event.type === 'dismiss') {
      if (task.deciding === event.id) delete task.deciding
      if (task.permission?.id === event.id) {
        delete task.permission
        task.status = 'Working…'
      }
      return
    }
    if (event.type === 'permission') {
      delete task.deciding
      task.permission = event.permission
      task.status = 'Needs attention'
      return
    }
    if (event.type === 'delta') {
      task.stream = (task.stream + event.text).slice(-12000)
      if (!task.permission) task.status = 'Writing…'
      return
    }
    if (event.text && task.log.at(-1) !== event.text) {
      task.log.push(event.text)
      if (task.log.length > MAX_LOG) task.log.shift()
    }
    if (!task.permission) task.status = event.text || 'Thinking…'
  }

  private async deliver(
    chat: Chat,
    round: Round,
    member: Member,
    job: PromptJob,
  ): Promise<Message | undefined> {
    if (round.cancelled || chat.muted.includes(member)) return
    const readOnly = actionKinds.includes(job.kind) || (!!chat.writer && chat.writer !== member)
    const ordinary = !actionKinds.includes(job.kind)
    const turn: Turn = {
      id: uid(),
      member,
      cwd: chat.folder,
      prompt: buildPrompt(chat, member, job),
      resume: ordinary ? chat.sessions[member] : undefined,
      readOnly,
      lean: chat.lean,
      effort: chat.effort,
      webCheck: job.kind === 'check' && job.checkMode === 'web',
      yolo: member === 'gemini' && ordinary && !readOnly && this.hooks.yolo(),
    }
    round.tasks[member] = { id: turn.id, member, status: 'Thinking…', stream: '', log: [], stopped: false }
    const task = round.tasks[member]!
    this.activity[chat.id][member] = task
    const msg: Message = {
      id: uid(),
      from: member,
      at: Date.now(),
      text: '',
      questionId: job.question.id,
      sourceId: job.source?.id,
      checkMode: job.checkMode,
      quote: job.quote,
      round: job.round,
      kind: job.kind === 'round' || job.kind === 'discuss' || job.kind === 'peer' ? 'answer' : job.kind,
    }
    try {
      const reply = await this.transport.run(turn, (event) => {
        if (round.tasks[member]?.id === turn.id) this.update(task, event)
      })
      if (round.cancelled || task.stopped) return
      const text = reply.text.trim()
      if (!text) throw new Error('The member finished without an answer.')
      if (text === '[NO_REPLY]' && job.kind !== 'peer' && job.kind !== 'discuss')
        throw new Error('This member did not return an answer.')
      if (ordinary && reply.session) chat.sessions[member] = reply.session
      if (text === '[NO_REPLY]') {
        msg.kind = 'quiet'
        msg.text = 'Nothing to add'
      } else if (job.kind === 'revision') Object.assign(msg, parseRevision(text))
      else if (ordinary && job.kind !== 'wrap' && !job.independent) {
        msg.text = peerTags(text, chat.members, member)
        msg.to = addresses(msg.text, chat.members)
          .filter(isMember)
          .filter((m) => m !== member)
      } else msg.text = text
      msg.usage = reply.usage
      task.status = 'Finished'
    } catch (e) {
      if (round.cancelled || task.stopped) return
      msg.kind = 'error'
      msg.text = e instanceof Error ? e.message : String(e)
      msg.retry = { kind: job.kind, independent: job.independent, feedback: job.feedback }
      if (turn.resume) delete chat.sessions[member]
      task.status = 'Couldn’t reply'
    } finally {
      if (task.stopped || round.cancelled) task.status = 'Stopped'
      task.ended = true
      delete task.permission
      delete round.tasks[member]
    }
    msg.at = Date.now()
    await this.append(chat, msg)
    return msg
  }

  // All members in a batch see the same frozen snapshot. A later batch is the
  // only way to see a peer's new reply, including after an approval delay.
  private async batch(chat: Chat, round: Round, jobs: Map<Member, Omit<PromptJob, 'history'>>) {
    const history = chat.messages.slice()
    const calls = [...jobs].map(([member, job]) => this.deliver(chat, round, member, { ...job, history }))
    const settled = await Promise.allSettled(calls)
    const failed = settled.find((r) => r.status === 'rejected')
    if (failed?.status === 'rejected') throw failed.reason
    return settled.flatMap((r) => (r.status === 'fulfilled' && answered(r.value) ? [r.value] : []))
  }

  private async conversation(
    chat: Chat,
    round: Round,
    question: Message,
    targets: Member[],
    kind: 'answer' | 'discuss' | 'wrap',
  ) {
    const independent = kind === 'answer' && question.independent
    const jobs = new Map<Member, Omit<PromptJob, 'history'>>()
    for (const member of targets) jobs.set(member, { kind, question, independent })
    const spent = new Map<string, number>()
    let reactions = kind === 'answer' && targets.length > 1
    while (jobs.size && !round.cancelled) {
      const replies = await this.batch(chat, round, jobs)
      jobs.clear()
      if (independent || kind === 'wrap' || round.cancelled) break
      for (const reply of replies) {
        const to = reply.to?.filter((member) => !chat.muted.includes(member)) ?? []
        if (!to.length) continue
        const used = spent.get(reply.from) || 0
        if (used >= Math.max(1, Math.min(chat.budget, 99))) {
          this.hooks.warn('Reply limit reached for @' + reply.from + '. Send another message to continue.')
          continue
        }
        spent.set(reply.from, used + 1)
        for (const member of to) jobs.set(member, { kind: 'peer', question, source: reply })
      }
      if (reactions && replies.length > 1) {
        for (const { from } of replies) {
          if (isMember(from) && !jobs.has(from)) jobs.set(from, { kind: 'discuss', question })
        }
      }
      reactions = false
    }
  }

  async send(chat: Chat, independent: boolean) {
    const text = chat.draft?.trim() || ''
    if (!text) return
    const targets = routing(text, chat.members, chat.muted).to.filter(isMember)
    if (!targets.length) throw new Error('Choose an unmuted member first.')
    const wrap = /^(?:please\s+)?wrap (?:it |this )?up[.!?\s]*$/i.test(text)
    const separate = independent && !wrap && targets.length > 1
    const question: Message = {
      id: uid(),
      at: Date.now(),
      from: 'user',
      text,
      kind: 'question',
      to: targets,
      quote: chat.draftQuote?.text,
      sourceId: chat.draftQuote?.messageId,
      independent: separate,
    }
    await this.exclusive(chat, async (round) => {
      chat.draft = ''
      delete chat.draftQuote
      if (chat.title === 'Untitled chat' && !chat.messages.length)
        chat.title = text.replace(/\s+/g, ' ').slice(0, 64)
      if (separate) chat.independentId = question.id
      else delete chat.independentId
      await this.append(chat, question)
      await this.conversation(chat, round, question, targets, wrap ? 'wrap' : 'answer')
    })
  }

  async discuss(chat: Chat) {
    const question = chat.messages.find((m) => m.id === chat.independentId)
    if (!question) throw new Error('Select a completed independent question.')
    const targets = [
      ...new Set(
        chat.messages
          .filter((m) => m.kind === 'answer' && m.questionId === question.id)
          .map((m) => m.from)
          .filter(isMember),
      ),
    ].filter((m) => !chat.muted.includes(m))
    if (targets.length < 2) throw new Error('Two members with answers are needed for discussion.')
    await this.exclusive(chat, async (round) => {
      delete chat.independentId
      await this.hooks.changed(chat)
      await this.conversation(chat, round, question, targets, 'discuss')
    })
  }

  async special(
    chat: Chat,
    targets: Member[],
    job: Omit<PromptJob, 'history' | 'question'> & { question?: Message },
  ) {
    const question = job.question || questionFor(chat, job.source)
    if (!question) throw new Error('No question found for that message.')
    if (!targets.some((m) => !chat.muted.includes(m))) throw new Error('Unmute a member first.')
    await this.exclusive(chat, async (round) => {
      await this.batch(chat, round, new Map(targets.map((m) => [m, { ...job, question }])))
    })
  }

  async retry(chat: Chat, msg: Message) {
    if (!isMember(msg.from) || msg.kind !== 'error' || !msg.retry) return
    const question = questionFor(chat, msg)
    if (!question) throw new Error('The original question is unavailable.')
    const source = chat.messages.find((m) => m.id === msg.sourceId)
    await this.special(chat, [msg.from], {
      ...msg.retry,
      question,
      source,
      round: msg.round,
      quote: msg.quote,
      checkMode: msg.checkMode,
    })
  }

  async verdict(chat: Chat, text?: string) {
    const moderator = chat.moderator
    if (!moderator) throw new Error('Choose a moderator.')
    await this.exclusive(chat, async (round) => {
      if (text) {
        const question: Message = {
          id: uid(),
          at: Date.now(),
          kind: 'question',
          from: 'user',
          text,
          to: chat.members.slice(),
          independent: true,
        }
        await this.append(chat, question)
        for (let i = 1; i <= (chat.rounds ?? 1) && !round.cancelled; i++) {
          await this.batch(
            chat,
            round,
            new Map(chat.members.map((m) => [m, { kind: 'round', question, round: i }])),
          )
        }
      }
      const question = lastQuestion(chat)
      if (!question || round.cancelled) return
      const count = new Set(chat.messages.filter((m) => usableAnswer(m, question.id)).map((m) => m.from)).size
      if (count < 2)
        throw new Error('The moderator needs two successful answers. Retry the missing members first.')
      await this.batch(
        chat,
        round,
        new Map([[moderator, { kind: 'verdict', question, round: chat.rounds ?? 1 }]]),
      )
    })
  }
}
