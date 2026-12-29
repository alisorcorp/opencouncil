<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import {
  ArrowUpRight,
  ArrowLeft,
  BookOpenCheck,
  Check,
  CircleHelp,
  GitCompare,
  PencilLine,
  SquareTerminal,
  Volume2,
  VolumeX,
  X,
} from 'lucide-vue-next'
import { asText } from '../lib/library'
import { members, type Chat, type Member, type Message } from '../lib/types'
import type { Activity } from '../lib/council'

const props = defineProps<{
  chat: Chat
  panel: 'checks' | 'activity' | 'changes'
  member?: Member
  activity?: Activity
  busy: boolean
  selected?: string
}>()
defineEmits<{
  close: []
  jump: [id: string]
  revise: [message: Message]
  check: [message: Message]
  mute: [member: Member]
  stop: [member: Member]
  decision: [message: Message]
  permit: [activity: Activity, id: string]
  reset: [member: Member]
}>()
const questions = computed(() => props.chat.messages.filter((m) => m.kind === 'question'))
const question = ref('')
const log = ref<HTMLElement>()
watch(
  () => props.chat.id,
  () => (question.value = questions.value.at(-1)?.id || ''),
  { immediate: true },
)
watch(
  () => [props.activity?.stream, props.activity?.log.length],
  () => {
    if (log.value && log.value.scrollHeight - log.value.clientHeight - log.value.scrollTop < 100)
      log.value.scrollTop = log.value.scrollHeight
  },
  { flush: 'post' },
)
const changes = computed(() => {
  const rows = props.chat.messages.filter((m) => m.questionId === question.value)
  return props.chat.members.flatMap((member) => {
    const first = rows.find((m) => m.from === member && m.kind === 'answer')
    if (!first) return []
    const last = rows.findLast((m) => m.from === member && m.kind === 'revision')
    return [{ member, first, last }]
  })
})
const checks = computed(() =>
  props.chat.messages
    .filter((m) => m.kind === 'check')
    .reverse()
    .map((m) => ({
      message: m,
      source: props.chat.messages.find((s) => s.id === m.sourceId),
      revision: props.chat.messages.findLast((s) => s.kind === 'revision' && s.sourceId === m.id),
    })),
)
watch(
  () => props.selected,
  (id) => {
    if (id)
      requestAnimationFrame(() => document.getElementById('check-' + id)?.scrollIntoView({ block: 'nearest' }))
  },
  { immediate: true },
)
</script>
<template>
  <aside class="details" :class="{ comparison: panel === 'changes' }">
    <header>
      <button v-if="panel === 'changes'" class="subtle" @click="$emit('close')">
        <ArrowLeft :size="15" />Conversation
      </button>
      <template v-else-if="panel === 'activity' && member"
        ><SquareTerminal :size="17" />
        <h3>Member activity</h3></template
      >
      <template v-else
        ><GitCompare :size="17" />
        <h3>Cross-checks</h3></template
      >
      <div style="flex: 1"></div>
      <button v-if="panel !== 'changes'" aria-label="Close panel" class="icon" @click="$emit('close')">
        <X :size="17" />
      </button>
    </header>
    <div v-if="panel === 'changes'" class="report">
      <h2>What changed</h2>
      <label class="muted" for="choose-question">Question</label>
      <select v-if="questions.length" id="choose-question" v-model="question">
        <option v-for="q in questions" :key="q.id" :value="q.id">{{ q.text.slice(0, 150) }}</option>
      </select>
      <div v-for="item in changes" :key="item.member" class="response">
        <div class="name">
          <img class="avatar" :src="'/brand/' + item.member + '.png'" alt="" />{{ members[item.member].label
          }}<span v-if="item.last?.revision" class="label">{{ item.last.revision }}</span>
        </div>
        <div class="versions">
          <div class="card version">
            <button class="link" @click="$emit('jump', item.first.id)">
              Original answer <ArrowUpRight :size="14" />
            </button>
            <p>{{ item.first.text }}</p>
          </div>
          <div class="card version" v-if="item.last">
            <button class="link" @click="$emit('jump', item.last.id)">
              After reconsidering <ArrowUpRight :size="14" />
            </button>
            <p>{{ item.last.text }}</p>
          </div>
          <div class="card version waiting" v-else>
            <CircleHelp :size="21" /><span>Awaiting a second look</span>
            <p>Ask another member to check the answer, then invite the author to reconsider.</p>
            <button class="secondary" :disabled="busy" @click="$emit('check', item.first)">Cross-check</button>
          </div>
        </div>
      </div>
      <div v-if="!changes.length" class="empty">Answers will appear here after the first round.</div>
    </div>
    <div v-else-if="panel === 'checks'" class="panel-body">
      <div class="empty" v-if="!checks.length">
        <BookOpenCheck :size="25" /><b>Check a claim</b>
        Select a passage in a reply or open its message menu to ask another member to verify it.
      </div>
      <section
        v-for="item in checks"
        :key="item.message.id"
        class="card check-card"
        :class="{ chosen: item.message.id === selected }"
        :id="'check-' + item.message.id"
      >
        <button v-if="item.source" class="link" @click="$emit('jump', item.source.id)">
          From {{ asText(item.source) }} <ArrowUpRight :size="14" />
        </button>
        <p class="claim">{{ item.message.quote || item.source?.text }}</p>
        <div class="name">
          <img class="avatar" :src="'/brand/' + item.message.from + '.png'" alt="" />{{ asText(item.message) }}
          <small class="muted">{{ item.message.checkMode }}</small>
        </div>
        <p class="excerpt">{{ item.message.text }}</p>
        <button class="link" @click="$emit('jump', item.message.id)">
          Read check <ArrowUpRight :size="14" />
        </button>
        <button v-if="item.revision" class="secondary" @click="$emit('jump', item.revision.id)">
          <Check :size="13" />{{ item.revision.revision || 'View revision' }}
        </button>
        <button
          v-else-if="item.source"
          class="secondary"
          :disabled="busy"
          @click="$emit('revise', item.message)"
        >
          <PencilLine :size="13" />Ask author to reconsider
        </button>
      </section>
    </div>
    <div class="panel-body" v-else-if="member" :key="member">
      <div class="name">
        <img class="avatar" :src="'/brand/' + member + '.png'" alt="" />{{ members[member].label }}
      </div>
      <div class="muted path">{{ chat.folder }}</div>
      <section class="card activity">
        <div class="status">
          {{ activity?.status || (chat.sessions[member] ? 'Session saved' : 'Ready when you send') }}
        </div>
        <div class="monitor" ref="log">
          <template v-if="activity">
            <div v-for="(line, i) in activity.log" :key="i">› {{ line }}</div>
            <div v-if="activity.stream" class="stream">{{ activity.stream }}</div>
            <div v-else-if="!activity.log.length">
              {{ activity.ended ? 'Turn complete.' : 'Waiting for activity…' }}
            </div>
          </template>
          <span v-else>Tool activity and approval requests will appear here.</span>
        </div>
      </section>
      <div class="permission card" v-if="activity?.permission">
        <b>{{ members[member].label }} requests permission</b>
        <pre>{{ activity.permission.description }}</pre>
        <p v-if="activity.permission.choices.some((c) => c.label.includes('Always'))">
          An “Always allow” choice may apply beyond this chat.
        </p>
        <button
          v-for="(choice, i) in activity.permission.choices"
          :key="choice.id"
          :class="i === 0 ? 'primary' : 'secondary'"
          @click="$emit('permit', activity, choice.id)"
        >
          {{ choice.label }}
        </button>
      </div>
      <div class="actions">
        <button class="secondary" v-if="chat.mode === 'chat'" @click="$emit('mute', member)">
          <Volume2 v-if="chat.muted.includes(member)" :size="15" /><VolumeX v-else :size="15" />
          {{ chat.muted.includes(member) ? 'Unmute' : 'Mute' }}
        </button>
        <button v-if="activity && !activity.ended" class="secondary" @click="$emit('stop', member)">
          Stop member
        </button>
        <button
          v-else-if="chat.sessions[member]"
          title="Next turn starts a new CLI session with this chat’s history"
          class="subtle"
          :disabled="busy"
          @click="$emit('reset', member)"
        >
          Start fresh next turn
        </button>
      </div>
    </div>
  </aside>
</template>
<style scoped>
.details {
  min-height: 0;
  display: flex;
  flex-direction: column;
  border: 1px solid var(--border);
  background: var(--panel);
  border-radius: 13px;
  margin: 4px 16px 16px 0;
  width: clamp(272px, 27vw, 384px);
  max-width: 42%;
  flex-shrink: 0;
}
header,
.name,
.actions {
  display: flex;
  gap: 9px;
  align-items: center;
}
header {
  padding: 13px 14px 9px 18px;
}
.name {
  font-weight: 650;
  font-size: 13px;
}
.name .label {
  margin-left: auto;
  font-size: 12px;
  font-weight: 600;
  text-transform: capitalize;
  color: var(--accent);
}
.panel-body,
.report {
  display: flex;
  flex-direction: column;
  gap: 13px;
  min-height: 0;
  overflow: auto;
  padding: 12px 16px 18px;
  font-size: 13px;
}
.panel-body > * {
  flex-shrink: 0;
}
.path {
  overflow-wrap: anywhere;
  user-select: text;
}
.status {
  font-weight: 600;
  padding: 10px 12px;
  border-bottom: 1px solid var(--border);
}
.monitor,
.permission pre {
  font:
    12px/1.5 'Cascadia Mono',
    Consolas,
    monospace;
  white-space: pre-wrap;
  overflow-wrap: anywhere;
  max-height: 35vh;
  overflow: auto;
  user-select: text;
}
.monitor {
  padding: 12px;
  color: var(--muted);
  min-height: 100px;
}
.stream {
  color: var(--text);
  margin-top: 9px;
}
.actions {
  flex-wrap: wrap;
}
.permission,
.check-card {
  padding: 14px;
  display: flex;
  flex-direction: column;
  gap: 12px;
}
.permission {
  border-color: var(--gold);
  order: -1;
}
.permission button {
  overflow-wrap: anywhere;
}
.permission pre {
  margin: 0;
  max-height: 245px;
}
.check-card.chosen {
  border-color: var(--accent);
}
.claim,
.excerpt {
  display: -webkit-box;
  -webkit-box-orient: vertical;
  -webkit-line-clamp: 5;
  white-space: pre-wrap;
  overflow-wrap: anywhere;
  overflow: hidden;
  user-select: text;
}
.claim {
  border-left: 2px solid var(--accent);
  padding-left: 10px;
  color: var(--muted);
}
.comparison {
  flex: 1;
  max-width: none;
  margin: 0;
  border: none;
  background: transparent;
}
.comparison header {
  display: none;
}
.report {
  width: min(100%, 1150px);
  margin: auto;
  padding: 14px 34px 32px;
  flex: 1;
}
.report select {
  max-width: 100%;
}
.response {
  margin-top: 13px;
}
.versions {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 12px;
  margin-top: 12px;
}
.version {
  padding: 18px;
}
.version p {
  margin: 12px 0 0;
  font-size: 14px;
  line-height: 1.55;
  overflow-wrap: anywhere;
  white-space: pre-wrap;
  user-select: text;
}
.waiting,
.empty {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  text-align: center;
  gap: 12px;
  color: var(--muted);
  padding: 25px;
}
.waiting span,
.empty b {
  font-size: 15px;
  color: var(--text);
  font-weight: 600;
}
.waiting p {
  max-width: 285px;
  margin: 0;
}
@media (max-width: 1040px) {
  .versions {
    grid-template-columns: 1fr;
  }
  .details:not(.comparison) {
    position: absolute;
    z-index: 6;
    top: 0;
    right: 0;
    bottom: 0;
    max-width: calc(100% - 32px);
    width: 340px;
    box-shadow: var(--shadow);
  }
}
</style>
