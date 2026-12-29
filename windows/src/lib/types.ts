export const roster = ['claude', 'codex', 'deepseek', 'gemini'] as const
export type Member = (typeof roster)[number]
export const members: Record<Member, { label: string; detail: string; command: string }> = {
  claude: { label: 'Claude Opus 5.6', detail: 'Claude Code', command: 'claude' },
  codex: { label: 'Codex GPT-6.3 Astra', detail: 'Codex CLI', command: 'codex' },
  deepseek: { label: 'DeepSeek', detail: 'OpenRouter · Flash Latest · Web search', command: 'dsh' },
  gemini: { label: 'Gemini Neon', detail: 'Google AI Pro · Extra High', command: 'agy' },
}
export type Effort = 'low' | 'medium' | 'high' | 'xhigh'
export type Mode = 'chat' | 'verdict'
export interface MemberStatus {
  available: boolean
  detail: string
}
export type Environment = Record<Member, MemberStatus>
export interface Settings {
  theme: 'dark' | 'light' | 'system'
  geminiYolo: boolean
  lastFolder: string
  lastMembers: Member[]
  lean: boolean
  effort: Effort
  budget: number
}
export interface Usage {
  input?: number | null
  output?: number | null
  cached?: number | null
  cost?: number | null
  currency?: string | null
  contextUsed?: number | null
  contextSize?: number | null
}
export type MessageKind =
  | 'question'
  | 'answer'
  | 'wrap'
  | 'summary'
  | 'challenge'
  | 'check'
  | 'revision'
  | 'review'
  | 'verdict'
  | 'error'
  | 'quiet'
export type CheckMode = 'reasoning' | 'files' | 'web'
export interface Message {
  id: string
  at: number
  from: Member | 'user'
  text: string
  kind: MessageKind
  to?: Member[]
  questionId?: string
  sourceId?: string
  quote?: string
  checkMode?: CheckMode
  usage?: Usage
  independent?: boolean
  round?: number
  retry?: Pick<import('./prompts').PromptJob, 'kind' | 'independent' | 'feedback'>
  inherited?: boolean
  bookmarked?: boolean
  revision?: 'revised' | 'unchanged' | 'uncertain'
}
export interface ChatOptions {
  title: string
  folder: string
  members: Member[]
  mode: Mode
  writer?: Member
  lean: boolean
  effort: Effort
  budget: number
  moderator?: Member
  rounds?: number
  anonymous?: boolean
}
export interface Chat extends ChatOptions {
  id: string
  created: number
  updated: number
  muted: Member[]
  messages: Message[]
  sessions: Partial<Record<Member, string>>
  origin?: { id: string; title: string; messageId: string }
  independentId?: string
  archived?: boolean
  draft?: string
  draftQuote?: { messageId: string; text: string }
  unread?: number
}
export interface Decision {
  id: string
  folder: string
  at: number
  chatId: string
  messageId: string
  title: string
  rationale: string
  objections: string
}
export interface Turn {
  id: string
  member: Member
  cwd: string
  prompt: string
  resume?: string
  readOnly: boolean
  webCheck?: boolean
  lean: boolean
  yolo: boolean
  effort: Effort
}
export interface Reply {
  text: string
  session?: string
  usage?: Usage
}
export interface Permission {
  id: string
  description: string
  choices: { id: string; label: string }[]
}
export type Progress =
  | { type: 'status' | 'delta'; text: string }
  | { type: 'permission'; permission: Permission }
  | { type: 'dismiss'; id: string }
export const uid = () => crypto.randomUUID()
export const isMember = (m: unknown): m is Member => roster.some((key) => key === m)
export function defaultSettings(): Settings {
  return {
    theme: 'dark',
    geminiYolo: false,
    lastFolder: '',
    lastMembers: ['claude', 'codex'],
    lean: false,
    effort: 'high',
    budget: 12,
  }
}
export function createChat(options: ChatOptions): Chat {
  return {
    ...options,
    id: uid(),
    created: Date.now(),
    updated: Date.now(),
    muted: [],
    messages: [],
    sessions: {},
  }
}
