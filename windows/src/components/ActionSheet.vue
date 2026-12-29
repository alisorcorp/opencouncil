<script lang="ts">
import type { Chat, Decision, Member, Message, CheckMode, Environment, Settings } from '../lib/types'
export type ActionMode =
  | 'summary'
  | 'challenge'
  | 'check'
  | 'revision'
  | 'redo'
  | 'decision'
  | 'decisions'
  | 'usage'
  | 'environment'
  | 'rename'
  | 'delete'
  | 'quit'
export interface Selection {
  member: Member
  mode: CheckMode
  feedback: string
  decision: Decision
  title: string
}
</script>
<script setup lang="ts">
import { computed, reactive, ref } from 'vue'
import { BookCheck, Check, ChevronRight, ExternalLink, RefreshCw, Trash2 } from 'lucide-vue-next'
import { members, roster, uid, isMember } from '../lib/types'
import { asText } from '../lib/library'
const props = defineProps<{
  mode: ActionMode
  chat?: Chat
  target?: Message
  excerpt?: string
  settings: Settings
  environment: Environment
  decisions: Decision[]
  submitting: boolean
}>()
const emit = defineEmits<{
  close: []
  submit: [selection: Selection]
  insert: [decision: Decision]
  forget: [decision: Decision]
  jump: [chatId: string, messageId: string]
  refresh: []
  theme: [value: Settings['theme']]
  yolo: [value: boolean]
  link: [url: string]
}>()
const details = {
  summary: [
    'Where did we land?',
    'Choose one member to summarize the discussion, disagreements and next steps.',
    'Request summary',
  ],
  challenge: [
    'Challenge the consensus',
    'Get the strongest objection to the recommendation and what would settle it.',
    'Request challenge',
  ],
  check: ['Cross-check', 'Choose another member and how to verify this passage.', 'Run check'],
  revision: [
    'Ask the author to reconsider',
    'The original author will see the check and explain whether it changed their answer.',
    'Request revision',
  ],
  redo: [
    'Redo verdict',
    'Choose a moderator to review the saved answers. Both verdicts will stay in your history.',
    'Run moderator',
  ],
  decision: [
    'Save decision',
    'Keep this decision with the current project so you can bring it into other chats.',
    'Save decision',
  ],
  decisions: [
    'Project decisions',
    'Insert a decision into the draft, or follow it back to the conversation.',
    'Done',
  ],
  usage: [
    'Member usage',
    'Only reported counts and costs are included. Inherited messages are excluded.',
    'Done',
  ],
  environment: [
    'Environment',
    'Council uses the CLI accounts on this PC. It checks for installed tools here and verifies sign-in when a member connects.',
    'Done',
  ],
  rename: ['Rename', 'Give this conversation a new name.', 'Save'],
  delete: [
    'Delete conversation?',
    'This removes this conversation and its messages from this PC. Your project files and other branches stay in place.',
    'Delete',
  ],
  quit: [
    'Stop members and quit?',
    'Council will save your chats and drafts before closing. Members will stop and any unfinished replies will be lost.',
    'Save and quit',
  ],
}
const text = computed(() => details[props.mode])
const displayOnly = computed(() => ['decisions', 'usage', 'environment'].includes(props.mode))
const hasMember = computed(() => ['summary', 'challenge', 'check', 'revision', 'redo'].includes(props.mode))
const options = computed(() => {
  if (props.mode === 'redo') return roster
  if (props.mode === 'revision') {
    const original = props.chat?.messages.find((m) => m.id === props.target?.sourceId)
    return original && isMember(original.from) ? [original.from] : []
  }
  return props.chat?.members.filter((id) => props.mode !== 'check' || id !== props.target?.from) || []
})
const available = (id: Member) => props.environment[id]?.available && !props.chat?.muted.includes(id)
const member = ref<Member>(options.value.find(available) || options.value[0] || 'claude')
const checkMode = ref<CheckMode>('reasoning')
const feedback = ref('')
const title = ref(props.chat?.title || '')
const content = props.excerpt || props.target?.text || ''
const decision = reactive<Decision>({
  id: uid(),
  at: Date.now(),
  title:
    content
      .split('\n')
      .find((t) => t.trim())
      ?.replace(/^#+\s*/, '')
      .slice(0, 100) || '',
  folder: props.chat?.folder || '',
  chatId: props.chat?.id || '',
  messageId: props.target?.id || '',
  rationale: content,
  objections: '',
})
const confirming = ref('')
const canSubmit = computed(() => {
  if (props.submitting) return false
  if (hasMember.value) return options.value.includes(member.value) && available(member.value)
  if (props.mode === 'decision') return !!decision.title.trim()
  if (props.mode === 'rename') return !!title.value.trim()
  return true
})
function submit() {
  if (!canSubmit.value) return
  if (displayOnly.value) emit('close')
  else
    emit('submit', {
      member: member.value,
      mode: checkMode.value,
      feedback: feedback.value.trim(),
      decision: { ...decision },
      title: title.value.trim(),
    })
}
const usage = computed(() => {
  const all = props.chat?.messages.filter((m) => m.usage && m.kind !== 'error' && !m.inherited) || []
  return roster
    .filter((id) => props.chat?.members.includes(id) || props.chat?.moderator === id)
    .map((id) => {
      const rows = all.filter((m) => m.from === id).map((m) => m.usage!)
      const count = (key: 'input' | 'output' | 'cached') => {
        const numbers = rows.map((r) => r[key]).filter((v): v is number => typeof v === 'number')
        return numbers.length ? numbers.reduce((sum, v) => sum + v, 0).toLocaleString() : '—'
      }
      const costs = new Map<string, number>()
      for (const row of rows)
        if (typeof row.cost === 'number' && row.currency)
          costs.set(row.currency, (costs.get(row.currency) || 0) + row.cost)
      const last = rows.findLast((r) => r.contextSize && r.contextUsed != null)
      return {
        id,
        input: count('input'),
        output: count('output'),
        cached: count('cached'),
        cost:
          [...costs]
            .map(
              ([currency, sum]) => currency + ' ' + sum.toLocaleString(undefined, { maximumFractionDigits: 5 }),
            )
            .join(' · ') || '—',
        context: last ? Math.round((last.contextUsed! * 100) / last.contextSize!) + '%' : '—',
      }
    })
})
const help: Record<Member, string> = {
  claude: 'https://code.claude.com/docs/en/quickstart',
  codex: 'https://developers.openai.com/codex/windows/',
  deepseek: 'https://github.com/alisorcorp/opencouncil#deepseek',
  gemini: 'https://antigravity.google/docs/getting-started/?tab=cli',
}
</script>
<template>
  <form @submit.prevent="submit">
    <div class="sheet-content">
      <header>
        <h2 id="action-title">{{ text[0] }}</h2>
        <p>{{ text[1] }}</p>
      </header>
      <template v-if="hasMember">
        <section v-if="target">
          <div class="eyebrow">{{ asText(target) }}</div>
          <blockquote class="quote">{{ content }}</blockquote>
        </section>
        <section>
          <h3>{{ mode === 'redo' ? 'Moderator' : 'Member' }}</h3>
          <div class="card" v-if="options.length">
            <label class="card-row pick" v-for="id in options" :key="id" :class="{ disabled: !available(id) }">
              <img :src="'/brand/' + id + '.png'" alt="" class="avatar" />
              <span
                ><b>{{ members[id].label }}</b
                ><small>{{
                  chat?.muted.includes(id)
                    ? 'Muted'
                    : !environment[id]?.available
                      ? 'CLI unavailable'
                      : '@' + id
                }}</small></span
              >
              <input type="radio" v-model="member" :value="id" :disabled="!available(id)" />
            </label>
          </div>
          <p class="muted" v-else>Branch this chat with another member to get a second opinion.</p>
          <p class="muted" v-if="options.length && !options.some(available)">
            Enable an available member to continue.
          </p>
        </section>
        <label class="label" v-if="mode === 'check'"
          >Check against
          <select v-model="checkMode">
            <option value="reasoning">Independent reasoning</option>
            <option value="files">Project files</option>
            <option value="web">Web sources</option>
          </select>
        </label>
        <label v-if="mode !== 'redo'" class="label"
          >Additional direction
          <textarea rows="3" v-model="feedback" placeholder="Optional focus or question"></textarea>
        </label>
      </template>
      <template v-if="mode === 'decision'">
        <label class="label"
          >Decision<input data-focus v-model="decision.title" required maxlength="250"
        /></label>
        <label class="label">Rationale<textarea rows="5" v-model="decision.rationale"></textarea></label>
        <label class="label"
          >Objections<textarea
            rows="2"
            v-model="decision.objections"
            placeholder="Any points still in dispute"
          ></textarea>
        </label>
      </template>
      <template v-if="mode === 'decisions'">
        <div class="empty" v-if="!decisions.length">
          <BookCheck :size="24" />Choose “Save decision” from a message menu to get started.
        </div>
        <section class="card saved" v-for="d in decisions" :key="d.id">
          <h3>{{ d.title }}</h3>
          <p>{{ d.rationale }}</p>
          <p v-if="d.objections">Objections — {{ d.objections }}</p>
          <div class="saved-actions">
            <button
              class="icon"
              type="button"
              title="Remove decision"
              aria-label="Remove decision"
              @click="confirming = d.id"
            >
              <Trash2 :size="16" />
            </button>
            <button class="subtle" type="button" v-if="confirming === d.id" @click="$emit('forget', d)">
              Confirm removal
            </button>
            <button type="button" class="link" @click="$emit('jump', d.chatId, d.messageId)">
              Open source
            </button>
            <button type="button" class="secondary" @click="$emit('insert', d)">
              Insert into draft <ChevronRight :size="14" />
            </button>
          </div>
        </section>
      </template>
      <label v-if="mode === 'rename'" class="label"
        >Title<input data-focus v-model="title" required maxlength="180"
      /></label>
      <p v-if="mode === 'delete'" class="quote">{{ chat?.title }}</p>
      <template v-if="mode === 'environment'">
        <section>
          <div class="line">
            <h3>Members</h3>
            <button type="button" class="subtle" @click="emit('refresh')">
              <RefreshCw :size="14" />Check again
            </button>
          </div>
          <div class="card">
            <div class="card-row" v-for="id in roster" :key="id">
              <img :src="'/brand/' + id + '.png'" alt="" class="avatar" />
              <span
                ><b>{{ members[id].label }}</b
                ><small :title="environment[id]?.detail">{{
                  environment[id]?.available ? members[id].command + ' · Installed' : environment[id]?.detail
                }}</small></span
              >
              <button type="button" class="link" @click="emit('link', help[id])">
                {{ environment[id]?.available ? 'Setup' : 'Install' }}<ExternalLink :size="13" />
              </button>
            </div>
          </div>
        </section>
        <section>
          <h3>Preferences</h3>
          <div class="card">
            <div class="card-row">
              <span>Appearance</span>
              <select
                aria-label="Appearance"
                :value="settings.theme"
                @change="emit('theme', ($event.target as HTMLSelectElement).value as Settings['theme'])"
              >
                <option value="dark">Dark</option>
                <option value="light">Light</option>
                <option value="system">System</option>
              </select>
            </div>
            <label class="card-row pick">
              <span
                >Gemini YOLO<small
                  >Allow Gemini to run commands and change files without asking during regular chats. Excludes
                  reviewers and verdicts. Applies from the next turn on this PC.</small
                ></span
              >
              <input
                type="checkbox"
                :checked="settings.geminiYolo"
                @change="emit('yolo', ($event.target as HTMLInputElement).checked)"
              />
            </label>
          </div>
        </section>
      </template>
      <template v-if="mode === 'usage'">
        <section v-for="item in usage" :key="item.id" class="card meter">
          <div class="line">
            <img class="avatar" :src="'/brand/' + item.id + '.png'" alt="" /><b>{{ members[item.id].label }}</b>
          </div>
          <div class="counts">
            <span
              >Input<b>{{ item.input }}</b></span
            ><span
              >Output<b>{{ item.output }}</b></span
            ><span
              >Cached<b>{{ item.cached }}</b></span
            ><span
              >Context<b>{{ item.context }}</b></span
            ><span
              >Cost<b>{{ item.cost }}</b></span
            >
          </div>
        </section>
      </template>
    </div>
    <footer class="sheet-footer">
      <button v-if="!displayOnly" class="subtle" type="button" @click="$emit('close')">Cancel</button>
      <button class="primary" :class="{ destructive: mode === 'delete' }" :disabled="!canSubmit" type="submit">
        {{ text[2] }}
      </button>
    </footer>
  </form>
</template>
<style scoped>
.pick {
  cursor: pointer;
}
.pick:hover {
  background: var(--hover);
}
.disabled {
  opacity: 0.6;
  cursor: default;
}
.line,
.saved-actions,
.empty {
  display: flex;
  align-items: center;
  gap: 10px;
}
.line button,
.saved-actions .secondary {
  margin-left: auto;
}
.empty {
  color: var(--muted);
  padding: 18px 0;
  justify-content: center;
}
.saved,
.meter {
  padding: 18px;
}
.saved p {
  white-space: pre-wrap;
  user-select: text;
  overflow-wrap: anywhere;
  max-height: 210px;
  overflow: auto;
}
.saved-actions {
  margin-top: 12px;
}
.counts {
  display: grid;
  grid-template-columns: repeat(4, 1fr) 1.4fr;
  gap: 8px;
  color: var(--muted);
  font-size: 12px;
  font-variant-numeric: tabular-nums;
}
.counts b {
  display: block;
  color: var(--text);
  margin-top: 3px;
  font-size: 13px;
}
.destructive {
  background: #bd493a;
  color: white;
}
</style>
