<script setup lang="ts">
import { Check, ChevronDown, FolderOpen, Minus, Plus } from 'lucide-vue-next'
import { computed, ref, watch } from 'vue'
import {
  members,
  roster,
  type Chat,
  type ChatOptions,
  type Effort,
  type Environment,
  type Member,
  type Message,
  type Settings,
} from '../lib/types'

const props = defineProps<{
  mode: 'chat' | 'verdict' | 'branch' | 'settings'
  settings: Settings
  environment: Environment
  source?: Chat
  point?: Message
  pickFolder: () => Promise<string | null>
}>()

const emit = defineEmits<{
  close: []
  submit: [options: ChatOptions, question: string]
}>()

const copy = {
  chat: { title: 'New chat', action: 'Start chat' },
  verdict: { title: 'Ask the council', action: 'Ask the council' },
  branch: { title: 'Branch from here', action: 'Create branch' },
  settings: { title: 'Chat settings', action: 'Save changes' },
}
const efforts: { value: Effort; label: string }[] = [
  { value: 'low', label: 'Low' },
  { value: 'medium', label: 'Medium' },
  { value: 'high', label: 'High' },
  { value: 'xhigh', label: 'Extra high' },
]
const roundOptions = [1, 2, 3]
const title = ref('')
const question = ref('')
const folder = ref('')
const selected = ref<Member[]>([])
const writer = ref<Member | ''>('')
const effort = ref<Effort>(props.settings.effort)
const budget = ref<number | string>(props.settings.budget)
const lean = ref(false)
const moderator = ref<Member | ''>('')
const rounds = ref(1)
const anonymous = ref(false)
const rosterEdited = ref(false)
const choosingFolder = ref(false)
const folderError = ref('')

const installed = computed(() => roster.filter((member) => props.environment[member]?.available))
const offline = computed(() => roster.filter((member) => !props.environment[member]?.available))
const choices = computed(() =>
  [...installed.value, ...offline.value].filter(
    (member) => props.mode !== 'branch' || !props.source?.members.includes(member),
  ),
)
const selectedMembers = computed(() => choices.value.filter((member) => selected.value.includes(member)))
const writerChoices = computed(() => selectedMembers.value.filter((member) => installed.value.includes(member)))
const writerMissing = computed(() => !!writer.value && !writerChoices.value.includes(writer.value))
const settingsMembers = computed(() =>
  props.mode === 'settings' ? (props.source?.members ?? []) : selectedMembers.value,
)
const branchNumber = computed(() => {
  if (!props.source || !props.point) return 0
  return props.source.messages.findIndex((message) => message.id === props.point?.id) + 1
})
const branchName = computed(() =>
  props.source && branchNumber.value ? `${props.source.title} · Branch ${branchNumber.value}` : '',
)
const projectFolder = computed(() =>
  folder.value
    .trim()
    .replace(/^"(.*)"$/, '$1')
    .trim(),
)
const verdictQuestion = computed(() => question.value.trim())
const replyBudget = computed(() => Number(budget.value))
const validBudget = computed(
  () => Number.isInteger(replyBudget.value) && replyBudget.value >= 1 && replyBudget.value <= 99,
)

const description = computed(() => {
  switch (props.mode) {
    case 'chat':
      return 'Members work in the project folder you choose.'
    case 'verdict':
      return 'Members answer independently. The moderator combines their answers into a verdict.'
    case 'branch':
      return 'The branch includes the conversation through this message.'
    case 'settings':
      return props.source?.title ?? ''
  }
})

const rosterDescription = computed(() => {
  if (props.mode === 'verdict') return 'Choose at least two installed members to answer your question.'
  const details: string[] = []
  if (writer.value) {
    details.push(
      props.mode === 'branch'
        ? `Only ${members[writer.value].label} can edit. New members join as reviewers.`
        : 'Only the writer can edit project files. Other members can review changes.',
    )
  }
  if (props.mode === 'chat' && offline.value.length) {
    details.push('Offline members can be selected for reading and drafting.')
  }
  return details.join(' ')
})

const formIssue = computed(() => {
  if (props.mode === 'branch') {
    if (!branchNumber.value) return 'Choose a message from the original chat.'
    if (!projectFolder.value) return 'Set a project folder in the original chat first.'
    return ''
  }
  if (props.mode === 'settings' && !props.source) return 'Open a chat to edit its settings.'
  if (props.mode === 'verdict' && !verdictQuestion.value) return 'Enter a question.'
  if (!projectFolder.value) return 'Choose a project folder.'
  if (props.mode === 'verdict') {
    if (installed.value.length < 2) return 'Install at least two members to run a verdict.'
    if (selectedMembers.value.length < 2) return 'Pick at least two members.'
    if (!moderator.value || !installed.value.includes(moderator.value)) return 'Choose a moderator.'
  }
  if (props.mode === 'chat') {
    if (!selectedMembers.value.length) return 'Pick at least one member.'
    if (writerMissing.value) return 'Choose an installed writer from the selected members.'
    if (writer.value && selectedMembers.value.length < 2) return 'Select another member to review.'
  }
  if (props.mode === 'chat' || props.mode === 'settings') {
    if (!validBudget.value) return 'Enter a whole reply budget from 1 to 99.'
  }
  return ''
})

const footerNote = computed(() => {
  if (formIssue.value) return formIssue.value
  if (props.mode === 'branch') return 'Members start when you send.'
  if (props.mode === 'chat')
    return selectedMembers.value.some((member) => installed.value.includes(member))
      ? 'Members start when you send.'
      : 'Ready for offline drafting.'
  if (props.mode === 'verdict')
    return `${rounds.value} ${rounds.value === 1 ? 'round' : 'rounds'} · starts immediately`
  return ''
})

function defaultSelection() {
  if (props.mode === 'branch' || props.mode === 'settings') return []
  const remembered = installed.value.filter((member) => props.settings.lastMembers.includes(member))
  return remembered.length >= (props.mode === 'verdict' ? 2 : 1) ? remembered : installed.value.slice(0, 2)
}

watch(
  () => [props.mode, props.source?.id, props.point?.id],
  () => {
    const source = props.mode === 'branch' || props.mode === 'settings' ? props.source : undefined
    title.value = props.mode === 'branch' ? branchName.value : (source?.title ?? '')
    question.value = ''
    folder.value = source?.folder ?? props.settings.lastFolder
    rosterEdited.value = false
    selected.value = defaultSelection()
    writer.value = source?.writer ?? ''
    lean.value = source?.lean ?? props.settings.lean
    effort.value = source?.effort ?? props.settings.effort
    budget.value = source?.budget ?? props.settings.budget
    moderator.value = installed.value[0] ?? ''
    rounds.value = 1
    anonymous.value = false
    folderError.value = ''
  },
  { immediate: true },
)

watch(installed, (available) => {
  if (!rosterEdited.value) selected.value = defaultSelection()
  if (props.mode !== 'verdict') return
  selected.value = selected.value.filter((member) => available.includes(member))
  if (!moderator.value || !available.includes(moderator.value)) moderator.value = available[0] ?? ''
})

function toggleMember(member: Member, event: Event) {
  const checked = (event.target as HTMLInputElement).checked
  rosterEdited.value = true
  selected.value = checked ? [...selected.value, member] : selected.value.filter((choice) => choice !== member)
}

async function browse() {
  if (choosingFolder.value) return
  choosingFolder.value = true
  folderError.value = ''
  try {
    const picked = await props.pickFolder()
    if (picked) folder.value = picked
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error)
    folderError.value = message || 'Couldn’t open the folder picker.'
  } finally {
    choosingFolder.value = false
  }
}

function stepBudget(change: number) {
  const value = Number.isFinite(replyBudget.value) ? Math.trunc(replyBudget.value) : 1
  budget.value = Math.max(1, Math.min(99, value + change))
}

function submit() {
  if (formIssue.value || choosingFolder.value) return
  const { mode, source } = props
  const options: ChatOptions = {
    title: title.value.trim() || 'Untitled chat',
    folder: projectFolder.value,
    members: [...selectedMembers.value],
    mode: 'chat',
    writer: writer.value || undefined,
    lean: lean.value,
    effort: effort.value,
    budget: replyBudget.value,
  }
  if (mode === 'branch' && source) {
    options.title = title.value.trim() || branchName.value
    options.members = [...source.members, ...selectedMembers.value]
  } else if (mode === 'settings' && source) {
    options.title = title.value.trim() || source.title
    options.mode = source.mode
    options.members = [...source.members]
    options.moderator = source.moderator
    options.rounds = source.rounds
    options.anonymous = source.anonymous
  } else if (mode === 'verdict' && moderator.value) {
    const label = verdictQuestion.value.replace(/\s+/g, ' ')
    const characters = Array.from(label)
    options.title = characters.length > 72 ? `${characters.slice(0, 71).join('').trimEnd()}…` : label
    options.mode = 'verdict'
    options.moderator = moderator.value
    options.rounds = rounds.value
    options.anonymous = anonymous.value
  }
  emit('submit', options, mode === 'verdict' ? verdictQuestion.value : '')
}
</script>

<template>
  <form class="chat-sheet" novalidate @submit.prevent="submit">
    <div class="sheet-body">
      <header class="sheet-heading">
        <h2 id="chat-sheet-title">{{ copy[mode].title }}</h2>
        <p v-if="description" id="chat-sheet-description">{{ description }}</p>
      </header>

      <section v-if="mode === 'branch' && source && point" class="sheet-group" aria-label="Branch point">
        <div class="sheet-card">
          <div class="branch-preview">
            <div class="branch-mark" aria-hidden="true"><span></span></div>
            <div class="branch-story">
              <div class="branch-meta">
                <span :title="source.title">{{ source.title }}</span>
                <span v-if="branchNumber">Message {{ branchNumber }}</span>
              </div>
              <strong>{{ point.from === 'user' ? 'You' : members[point.from].label }}</strong>
              <p>{{ point.text.slice(0, 500) }}</p>
            </div>
          </div>
          <div class="sheet-row field-row name-row">
            <label for="sheet-chat-name">Branch name</label>
            <input
              id="sheet-chat-name"
              v-model="title"
              type="text"
              :placeholder="branchName"
              autocomplete="off"
              autofocus
            />
          </div>
          <div class="sheet-row current-members" aria-label="Current members">
            <span class="member-stack" aria-hidden="true">
              <img
                v-for="member in source.members"
                :key="member"
                :src="`/brand/${member}.png`"
                alt=""
                width="23"
                height="23"
              />
            </span>
            <span>{{ source.members.map((member) => members[member].label).join(', ') }}</span>
          </div>
        </div>
      </section>

      <section v-if="mode !== 'branch'" class="sheet-group">
        <label v-if="mode === 'verdict'" class="section-heading" for="sheet-question">Question</label>
        <textarea
          v-if="mode === 'verdict'"
          id="sheet-question"
          v-model="question"
          class="question-field"
          placeholder="What should the council decide?"
          rows="3"
          aria-required="true"
          autofocus
        ></textarea>
        <div class="sheet-card">
          <div v-if="mode !== 'verdict'" class="sheet-row field-row name-row">
            <label for="sheet-chat-name">Name</label>
            <input
              id="sheet-chat-name"
              v-model="title"
              type="text"
              :placeholder="source?.title || 'Untitled chat'"
              autocomplete="off"
              autofocus
            />
          </div>
          <div class="sheet-row field-row folder-row">
            <label for="sheet-project-folder">Project folder</label>
            <div class="folder-control">
              <input
                id="sheet-project-folder"
                v-model="folder"
                type="text"
                placeholder="Choose or paste a folder path"
                autocomplete="off"
                spellcheck="false"
                aria-required="true"
                :aria-describedby="folderError ? 'sheet-folder-error' : undefined"
                @input="folderError = ''"
              />
              <button class="secondary browse-button" type="button" :disabled="choosingFolder" @click="browse">
                <FolderOpen :size="15" aria-hidden="true" /> Browse…
              </button>
            </div>
          </div>
          <p v-if="folderError" id="sheet-folder-error" class="folder-error" role="alert">{{ folderError }}</p>
        </div>
      </section>

      <section
        v-if="mode !== 'settings' && choices.length"
        class="sheet-group"
        aria-labelledby="sheet-member-heading"
      >
        <div class="section-heading">
          <div class="section-title">
            <h3 id="sheet-member-heading">{{ mode === 'branch' ? 'Add members' : 'Members' }}</h3>
            <span class="section-count" aria-live="polite">
              {{
                mode === 'branch'
                  ? `${selectedMembers.length} selected`
                  : `${selectedMembers.length} of ${choices.length} selected`
              }}
            </span>
          </div>
          <p v-if="rosterDescription">{{ rosterDescription }}</p>
        </div>
        <div class="sheet-card">
          <div v-if="mode === 'chat'" class="sheet-row select-row">
            <label for="sheet-writer">Who can edit files</label>
            <div class="select-control">
              <select id="sheet-writer" v-model="writer" :disabled="selectedMembers.length < 2 && !writer">
                <option value="">All members</option>
                <option v-if="writerMissing" :value="writer" disabled>Choose a writer…</option>
                <option v-for="member in writerChoices" :key="member" :value="member">
                  Only {{ members[member].label }}
                </option>
              </select>
              <ChevronDown :size="14" aria-hidden="true" />
            </div>
          </div>
          <label
            v-for="member in choices"
            :key="member"
            class="sheet-row member-row"
            :title="environment[member]?.available ? undefined : environment[member]?.detail"
          >
            <input
              type="checkbox"
              class="choice-input"
              :value="member"
              :checked="selected.includes(member)"
              :disabled="mode === 'verdict' && !environment[member]?.available"
              @change="toggleMember(member, $event)"
            />
            <img class="member-avatar" :src="`/brand/${member}.png`" alt="" width="30" height="30" />
            <span class="member-copy">
              <strong>{{ members[member].label }}</strong>
              <small>{{ mode === 'branch' ? `@${member}` : members[member].detail }}</small>
            </span>
            <span v-if="!environment[member]?.available" class="member-role">Offline</span>
            <span v-else-if="mode === 'chat' && writer === member" class="member-role">Writer</span>
            <span class="choice-box" aria-hidden="true"><Check :size="13" :stroke-width="2.6" /></span>
          </label>
        </div>
      </section>

      <section
        v-if="mode === 'chat' || mode === 'settings'"
        class="sheet-group"
        aria-labelledby="sheet-options-heading"
      >
        <div class="section-heading">
          <h3 id="sheet-options-heading">Member options</h3>
        </div>
        <div class="sheet-card">
          <label v-if="settingsMembers.includes('claude')" class="sheet-row toggle-row">
            <input v-model="lean" class="choice-input" type="checkbox" role="switch" />
            <span class="option-copy">
              <span>Lean Claude launch</span>
              <small>Skip MCP servers from personal and project settings.</small>
            </span>
            <span class="toggle-control" aria-hidden="true"></span>
          </label>
          <div
            v-if="settingsMembers.includes('claude') || settingsMembers.includes('codex')"
            class="sheet-row select-row"
          >
            <label class="option-copy" for="sheet-effort">
              <span>Reasoning effort</span>
              <small>Applies to Claude and Codex.</small>
            </label>
            <div class="select-control">
              <select id="sheet-effort" v-model="effort">
                <option v-for="option in efforts" :key="option.value" :value="option.value">
                  {{ option.label }}
                </option>
              </select>
              <ChevronDown :size="14" aria-hidden="true" />
            </div>
          </div>
          <div class="sheet-row select-row">
            <label class="option-copy" for="sheet-budget">
              <span>Follow-ups per member</span>
              <small>Limits exchanges between members after each question.</small>
            </label>
            <div class="budget-control">
              <button
                type="button"
                aria-label="Decrease reply budget"
                :disabled="replyBudget <= 1"
                @click="stepBudget(-1)"
              >
                <Minus :size="14" aria-hidden="true" />
              </button>
              <input
                id="sheet-budget"
                v-model.number="budget"
                type="number"
                min="1"
                max="99"
                step="1"
                inputmode="numeric"
              />
              <button
                type="button"
                aria-label="Increase reply budget"
                :disabled="replyBudget >= 99"
                @click="stepBudget(1)"
              >
                <Plus :size="14" aria-hidden="true" />
              </button>
            </div>
          </div>
        </div>
      </section>

      <section v-if="mode === 'verdict'" class="sheet-group" aria-labelledby="sheet-verdict-heading">
        <div class="section-heading">
          <h3 id="sheet-verdict-heading">Verdict settings</h3>
        </div>
        <div class="sheet-card">
          <div class="sheet-row select-row">
            <label for="sheet-moderator">Moderator</label>
            <div class="select-control">
              <select id="sheet-moderator" v-model="moderator" :disabled="!installed.length">
                <option v-if="!installed.length" value="">Unavailable</option>
                <option v-for="member in installed" :key="member" :value="member">
                  {{ members[member].label }}
                </option>
              </select>
              <ChevronDown :size="14" aria-hidden="true" />
            </div>
          </div>
          <div class="sheet-row select-row">
            <span class="option-copy">
              <span id="sheet-rounds-label">Rounds</span>
              <small id="sheet-rounds-help">Extra rounds let members review and revise answers.</small>
            </span>
            <div
              class="round-control"
              role="radiogroup"
              aria-labelledby="sheet-rounds-label"
              aria-describedby="sheet-rounds-help"
            >
              <label v-for="round in roundOptions" :key="round">
                <input
                  v-model="rounds"
                  class="choice-input"
                  name="council-rounds"
                  type="radio"
                  :value="round"
                />
                <span>{{ round }}</span>
              </label>
            </div>
          </div>
          <label class="sheet-row toggle-row">
            <input v-model="anonymous" class="choice-input" type="checkbox" role="switch" />
            <span class="option-copy">
              <span>Anonymous answers</span>
              <small>Members and the moderator see aliases. You see who wrote each answer.</small>
            </span>
            <span class="toggle-control" aria-hidden="true"></span>
          </label>
        </div>
      </section>
    </div>

    <footer class="sheet-footer">
      <span class="footer-note" aria-live="polite">{{ footerNote }}</span>
      <div class="sheet-actions">
        <button class="secondary cancel-button" type="button" @click="emit('close')">Cancel</button>
        <button class="primary" type="submit" :disabled="!!formIssue || choosingFolder">
          {{ copy[mode].action }}
        </button>
      </div>
    </footer>
  </form>
</template>

<style scoped>
.chat-sheet {
  --sheet-margin: 40px;
  --sheet-inset: 16px;
  display: flex;
  flex-direction: column;
  min-height: 0;
  max-height: calc(100dvh - 48px);
  margin: 0;
  background: var(--panel);
  color: var(--text);
  font-size: 14px;
  line-height: 1.45;
}

.sheet-body {
  display: flex;
  flex-direction: column;
  gap: 27px;
  min-height: 0;
  padding: 32px var(--sheet-margin);
  overflow: auto;
  overscroll-behavior: contain;
}

.sheet-heading,
.section-heading {
  padding-inline: var(--sheet-inset);
}
.sheet-heading h2 {
  margin: 0;
  font-size: 24px;
  line-height: 1.2;
  font-weight: 575;
}
.sheet-heading p,
.section-heading p {
  margin: 5px 0 0;
  color: var(--muted);
}

.sheet-group {
  display: grid;
  flex: none;
  gap: 11px;
  min-width: 0;
}

.section-title {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 10px;
}
.section-heading h3,
label.section-heading {
  margin: 0;
  font-size: 15px;
  font-weight: 600;
}
.section-count,
.member-role,
.footer-note {
  color: var(--muted);
  font-size: 13px;
}
.section-count {
  flex: none;
  font-variant-numeric: tabular-nums;
}

.sheet-card {
  min-width: 0;
  background: var(--card);
  border: 1px solid var(--border);
  border-radius: 10px;
  padding-inline: var(--sheet-inset);
}

.sheet-row {
  display: flex;
  position: relative;
  align-items: center;
  gap: 12px;
  min-width: 0;
  min-height: 52px;
  padding-block: 10px;
}
.sheet-row + .sheet-row {
  border-top: 1px solid var(--border);
}

.field-row > label {
  flex: 0 0 90px;
}
.field-row > input,
.folder-control {
  flex: 1;
  min-width: 0;
}
.folder-control {
  display: flex;
  align-items: center;
  gap: 8px;
}
.folder-control input {
  width: 100%;
  min-width: 0;
}
.browse-button {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  flex: none;
  white-space: nowrap;
}
.folder-error {
  margin: 0 0 12px;
  color: var(--danger);
  font-size: 13px;
}

input:not(.choice-input),
select,
.question-field {
  box-sizing: border-box;
  min-height: 32px;
  padding: 5px 9px;
  background: var(--field);
  border: 1px solid var(--border);
  border-radius: 6px;
  color: var(--text);
  font: inherit;
}
input::placeholder,
textarea::placeholder {
  color: var(--muted);
  opacity: 1;
}
.question-field {
  width: 100%;
  min-height: 88px;
  padding: 12px var(--sheet-inset);
  border-radius: 10px;
  background: var(--card);
  resize: vertical;
}

.select-row {
  justify-content: space-between;
}
.select-row > label {
  line-height: 1.3;
}
.select-control {
  position: relative;
  min-width: 0;
  max-width: 64%;
}
.select-control select {
  appearance: none;
  width: 100%;
  max-width: 100%;
  padding-right: 28px;
  text-overflow: ellipsis;
}
.select-control svg {
  position: absolute;
  top: 50%;
  right: 8px;
  color: var(--muted);
  transform: translateY(-50%);
  pointer-events: none;
}

.member-row {
  min-height: 57px;
  cursor: pointer;
}
.member-row:has(input:not(:disabled)):hover .member-copy strong {
  color: var(--accent);
}
.member-row:has(input:disabled) {
  cursor: default;
}
.member-row:has(input:disabled) .member-avatar {
  opacity: 0.65;
}
.member-avatar,
.member-stack img {
  flex: none;
  display: block;
  border-radius: 50%;
  object-fit: cover;
}
.member-copy,
.option-copy {
  display: grid;
  gap: 2px;
  min-width: 0;
}
.member-copy {
  flex: 1;
}
.member-copy strong,
.branch-story strong {
  font-weight: 550;
}
.member-copy small,
.option-copy small {
  color: var(--muted);
  font-size: 13px;
}
.member-role {
  flex: none;
}

.choice-input {
  position: absolute;
  z-index: 1;
  right: 0;
  width: 16px;
  height: 16px;
  padding: 0;
  margin: 0;
  opacity: 0;
  cursor: inherit;
}
.choice-box {
  display: grid;
  place-items: center;
  flex: none;
  width: 16px;
  height: 16px;
  border: 1px solid var(--muted);
  border-radius: 4px;
  color: var(--accent-ink);
}
.choice-box svg {
  visibility: hidden;
}
.choice-input:checked ~ .choice-box {
  background: var(--accent);
  border-color: var(--accent);
}
.choice-input:checked ~ .choice-box svg {
  visibility: visible;
}
.choice-input:disabled ~ .choice-box {
  opacity: 0.45;
}

.toggle-row {
  justify-content: space-between;
  cursor: pointer;
}
.toggle-row .choice-input {
  width: 35px;
  height: 19px;
}
.toggle-control {
  display: flex;
  align-items: center;
  flex: none;
  width: 35px;
  height: 19px;
  padding-inline: 2px;
  border: 1px solid var(--muted);
  border-radius: 999px;
  background: var(--field);
}
.toggle-control::before {
  content: '';
  width: 13px;
  height: 13px;
  border-radius: 50%;
  background: var(--muted);
}
.choice-input:checked ~ .toggle-control {
  background: var(--accent);
  border-color: var(--accent);
}
.choice-input:checked ~ .toggle-control::before {
  transform: translateX(15px);
  background: var(--accent-ink);
}

.budget-control,
.round-control {
  display: flex;
  align-items: center;
  flex: none;
  overflow: visible;
  background: var(--field);
  border: 1px solid var(--border);
  border-radius: 6px;
  font-variant-numeric: tabular-nums;
}
.budget-control button,
.round-control span {
  display: grid;
  place-items: center;
  width: 29px;
  min-height: 30px;
  padding: 0;
  border: 0;
  border-radius: 5px;
  background: transparent;
  color: var(--text);
}
.budget-control button:not(:disabled):hover,
.round-control label:hover span {
  background: var(--hover);
}
.budget-control button:disabled {
  color: var(--muted);
  opacity: 0.55;
}
.budget-control input {
  appearance: textfield;
  width: 36px;
  min-height: 30px;
  padding: 0;
  border: 0;
  border-inline: 1px solid var(--border);
  border-radius: 0;
  text-align: center;
  font-variant-numeric: tabular-nums;
}
.budget-control input::-webkit-inner-spin-button,
.budget-control input::-webkit-outer-spin-button {
  appearance: none;
  margin: 0;
}
.round-control label {
  position: relative;
  cursor: pointer;
}
.round-control .choice-input {
  inset: 0;
  width: 100%;
  height: 100%;
}
.round-control input:checked + span {
  background: var(--accent);
  color: var(--accent-ink);
  font-weight: 650;
}
.choice-input:focus-visible ~ .choice-box,
.choice-input:focus-visible ~ .toggle-control,
.round-control input:focus-visible + span,
.chat-sheet :is(button, select, input:not(.choice-input), textarea):focus-visible {
  outline: 2px solid var(--accent);
  outline-offset: 2px;
}

.branch-preview {
  display: flex;
  gap: 12px;
  min-width: 0;
  padding-block: 17px;
}
.branch-mark {
  display: flex;
  flex: 0 0 9px;
  align-items: center;
  flex-direction: column;
  padding-block: 4px 3px;
}
.branch-mark::after {
  content: '';
  flex: 1;
  width: 1px;
  background: var(--accent);
}
.branch-mark span {
  width: 9px;
  height: 9px;
  border: 1.5px solid var(--accent);
  border-radius: 50%;
}
.branch-story {
  display: grid;
  flex: 1;
  gap: 4px;
  min-width: 0;
}
.branch-meta {
  display: flex;
  justify-content: space-between;
  gap: 10px;
  color: var(--muted);
  font-size: 13px;
}
.branch-meta span:first-child {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.branch-meta span:last-child {
  flex-shrink: 0;
}
.branch-story p {
  display: -webkit-box;
  -webkit-box-orient: vertical;
  -webkit-line-clamp: 3;
  margin: 0;
  overflow: hidden;
  overflow-wrap: anywhere;
  white-space: pre-line;
}
.branch-preview + .sheet-row {
  border-top: 1px solid var(--border);
}
.current-members {
  color: var(--muted);
  font-size: 13px;
}
.member-stack {
  display: flex;
  flex: none;
  padding-left: 1px;
}
.member-stack img {
  box-shadow: 0 0 0 1px var(--card);
}
.member-stack img + img {
  margin-left: -5px;
}

.sheet-footer {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex: none;
  gap: 12px;
  padding: 16px var(--sheet-margin);
  border-top: 1px solid var(--border);
}
.sheet-actions {
  display: flex;
  justify-content: flex-end;
  flex: none;
  gap: 8px;
  margin-left: auto;
}
.sheet-actions button {
  white-space: nowrap;
}
.cancel-button {
  background-color: transparent;
  border-color: transparent;
}
.cancel-button:hover {
  background-color: var(--hover);
}

@media (max-width: 600px) {
  .chat-sheet {
    --sheet-margin: 20px;
    --sheet-inset: 13px;
  }
  .sheet-body {
    padding-block: 23px;
  }
}
@media (max-width: 420px) {
  .chat-sheet {
    --sheet-margin: 12px;
  }
  .field-row {
    align-items: stretch;
    flex-direction: column;
    gap: 6px;
  }
  .field-row > label {
    flex: none;
  }
  .sheet-footer {
    align-items: stretch;
    flex-direction: column;
    gap: 8px;
  }
  .footer-note:empty {
    display: none;
  }
}
</style>
