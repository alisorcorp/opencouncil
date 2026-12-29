<script setup lang="ts">
import {
  AlignLeft,
  ArrowUp,
  AtSign,
  Files,
  MessageCircleWarning,
  MessagesSquare,
  Quote,
  SlidersHorizontal,
  Square,
  TriangleAlert,
  Users,
  X,
} from 'lucide-vue-next'
import { computed, onBeforeUnmount, onMounted, ref, useId, watch } from 'vue'
import { addresses, mentionSpans, routing, suggest } from '../lib/mentions'
import { members, type Chat, type Member } from '../lib/types'

type Action = 'summary' | 'challenge' | 'review' | 'discuss' | 'settings' | 'stop'
type Mention = ReturnType<typeof mentionSpans>[number]
type Picker = { range: Mention; prefix: string } | 'roster'
type Choice = { handle: Member | 'all'; label: string; muted: boolean }

const props = defineProps<{
  chat: Chat
  busy: boolean
  allowDiscuss: boolean
  allowReview: boolean
}>()

const emit = defineEmits<{
  draft: [text: string]
  clearQuote: []
  send: [independent: boolean]
  action: [kind: Action]
}>()

const editor = ref<HTMLTextAreaElement>()
const pickerId = useId()
const audienceId = useId()
const warningId = useId()
const picker = ref<Picker>()
const highlighted = ref(0)
const composing = ref(false)
const independent = ref(false)
const draft = computed({
  get: () => props.chat.draft ?? '',
  set: (text: string) => emit('draft', text),
})
const message = computed(() => draft.value.trim())
const route = computed(() => routing(message.value, props.chat.members, props.chat.muted))
const mentionRanges = computed(() => mentionSpans(message.value))
const hasAnswers = computed(() => props.chat.messages.some(({ kind }) => kind === 'answer'))
const canAskIndependently = computed(() => route.value.to.length >= 2)
const handles = (names: readonly string[]) => names.map((name) => `@${name}`).join(', ')

const onlyHandles = computed(() => {
  if (mentionRanges.value.length === 0) return false
  const separators = /^[\p{White_Space}\p{Punctuation}]*$/u
  let offset = 0
  for (const { start, end } of mentionRanges.value) {
    if (!separators.test(message.value.slice(offset, start))) return false
    offset = end
  }
  return separators.test(message.value.slice(offset))
})

const issue = computed(() => {
  if (!route.value.to.length) return 'Choose an unmuted member to reply.'
  if (onlyHandles.value) return 'Add a message after the names.'
  if (independent.value && !canAskIndependently.value) return 'Ask independently needs at least two recipients.'
  return ''
})
const ready = computed(() => !!message.value && !issue.value && !props.busy && !composing.value)
const unknown = computed(() => [...new Set(route.value.unknown)])
const corrections = computed(() => {
  const fixes: { name: string; replacement: string }[] = []
  for (const name of unknown.value) {
    const replacement = suggest(name, props.chat.members)
    if (replacement && !props.chat.muted.some((member) => member === replacement))
      fixes.push({ name, replacement })
  }
  return fixes
})

const choices = computed<Choice[]>(() => {
  const current = picker.value
  if (!current) return []
  const prefix = current === 'roster' ? '' : current.prefix
  const options: Choice[] = []
  if ('all'.startsWith(prefix) || 'everyone'.startsWith(prefix)) {
    options.push({
      handle: 'all',
      label: 'Everyone',
      muted: props.chat.members.every((member) => props.chat.muted.includes(member)),
    })
  }
  for (const member of props.chat.members) {
    const { label } = members[member]
    const matchesAlias = member === 'deepseek' && 'dsh'.startsWith(prefix)
    if (matchesAlias || member.startsWith(prefix) || label.toLowerCase().startsWith(prefix)) {
      options.push({ handle: member, label, muted: props.chat.muted.includes(member) })
    }
  }
  return options
})
const activeChoice = computed(() => choices.value[highlighted.value])
const pickerOpen = computed(() => choices.value.length > 0)
const warning = computed(() => {
  if (pickerOpen.value && unknown.value.every((name) => name === '')) return ''
  const names = unknown.value.filter(Boolean)
  if (names.length) return `Unknown ${handles(names)}`
  return unknown.value.length ? 'Incomplete @mention' : ''
})

let observer: ResizeObserver | undefined
let editorWidth = 0
let dismissedMention: Mention | undefined

function resize() {
  const field = editor.value
  if (!field) return
  const scrollTop = field.scrollTop
  field.style.height = '0px'
  field.style.height = `${field.scrollHeight}px`
  field.scrollTop = scrollTop
}

onMounted(() => {
  const field = editor.value
  if (!field) return
  resize()
  observer = new ResizeObserver(([entry]) => {
    if (!entry || entry.contentRect.width === editorWidth) return
    editorWidth = entry.contentRect.width
    resize()
  })
  observer.observe(field)
  void document.fonts.ready.then(resize)
})
onBeforeUnmount(() => observer?.disconnect())
watch(
  draft,
  (text, previous) => {
    resize()
    if (text === '' && previous !== '') {
      closePicker()
      independent.value = false
    }
  },
  { flush: 'post' },
)
watch(
  () => props.chat.id,
  () => {
    independent.value = false
    composing.value = false
    closePicker()
  },
)
watch(choices, (options) => {
  highlighted.value = options.findIndex((choice) => !choice.muted)
})

function focus() {
  editor.value?.focus({ preventScroll: true })
}

function replace(start: number, end: number, text: string) {
  const field = editor.value
  if (!field || composing.value) return
  field.setRangeText(text, start, end, 'end')
  draft.value = field.value
  closePicker()
  focus()
  resize()
}

function insert(text: string) {
  const field = editor.value
  if (field) replace(field.selectionStart, field.selectionEnd, text)
}

defineExpose({ focus, insert })

function closePicker(dismiss = false) {
  const current = picker.value
  dismissedMention = dismiss && current && current !== 'roster' ? current.range : undefined
  picker.value = undefined
}

function composition(active: boolean) {
  composing.value = active
  if (active) closePicker()
  else refreshPicker(true)
}

function refreshPicker(typed = false) {
  const field = editor.value
  if (!field || document.activeElement !== field || composing.value) return
  if (typed) dismissedMention = undefined
  if (picker.value === 'roster' && !typed) return
  const caret = field.selectionStart
  const range =
    field.selectionEnd === caret
      ? mentionSpans(field.value).find((span) => span.start < caret && caret <= span.end)
      : undefined
  if (!range) {
    closePicker()
    return
  }
  if (dismissedMention?.start === range.start && dismissedMention?.end === range.end) return
  const prefix = field.value.slice(range.start + 1, caret).toLowerCase()
  const previous = picker.value
  if (
    previous &&
    previous !== 'roster' &&
    previous.range.start === range.start &&
    previous.range.end === range.end &&
    previous.prefix === prefix
  )
    return
  picker.value = { range, prefix }
}

function togglePicker() {
  if (picker.value === 'roster') {
    closePicker()
    focus()
    return
  }
  picker.value = 'roster'
  focus()
}

function complete(choice: Choice) {
  const field = editor.value
  const current = picker.value
  if (!field || !current || choice.muted) return
  if (current === 'roster') {
    const directed = addresses(field.value.trim(), props.chat.members)
    const alreadyAddressed =
      choice.handle === 'all'
        ? props.chat.members.every((member) => directed.includes(member))
        : directed.includes(choice.handle)
    if (alreadyAddressed) {
      closePicker()
      focus()
      return
    }
    replace(0, 0, `@${choice.handle} `)
    return
  }
  const { start, end, name } = current.range
  const addressed = addresses(`@${name}`, props.chat.members)
  const alias =
    choice.handle === 'all'
      ? ['all', 'everyone'].includes(name.toLowerCase())
      : addressed.length === 1 && addressed[0] === choice.handle
  const after = field.value[end]
  const space = after === undefined || /[\p{Letter}\p{Number}]/u.test(after) ? ' ' : ''
  replace(start, end, `@${alias ? name : choice.handle}${space}`)
}

function correct(name: string, replacement: string) {
  const field = editor.value
  if (!field) return
  const range = mentionRanges.value.find((span) => span.name === name)
  if (!range) return
  const offset = field.value.length - field.value.trimStart().length
  replace(range.start + offset, range.end + offset, `@${replacement}`)
}

function stepPicker(direction: number) {
  const available = choices.value.flatMap((choice, index) => (choice.muted ? [] : [index]))
  if (!available.length) return
  const current = available.indexOf(highlighted.value)
  const next = (current + direction + available.length) % available.length
  highlighted.value = available[next]
}

function handleKey(event: KeyboardEvent) {
  if (composing.value || event.isComposing || event.keyCode === 229) return
  if (pickerOpen.value) {
    switch (event.key) {
      case 'Escape':
        event.preventDefault()
        event.stopPropagation()
        closePicker(true)
        return
      case 'ArrowUp':
      case 'ArrowDown':
        if (event.shiftKey || event.ctrlKey || event.metaKey || event.altKey) break
        event.preventDefault()
        stepPicker(event.key === 'ArrowUp' ? -1 : 1)
        return
      case 'Tab':
      case 'Enter':
        if (event.shiftKey || event.ctrlKey || event.metaKey || event.altKey || !activeChoice.value) break
        event.preventDefault()
        if (!event.repeat) complete(activeChoice.value)
        return
    }
  }
  if (event.key === 'Enter' && !event.shiftKey && !event.altKey && !event.metaKey && !event.ctrlKey) {
    event.preventDefault()
    if (!event.repeat) submit()
  }
}

function handleCaret(event: KeyboardEvent) {
  if (
    ['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Home', 'End', 'PageUp', 'PageDown'].includes(event.key)
  ) {
    refreshPicker()
  }
}

function submit(confirmed = false) {
  if (!ready.value || (unknown.value.length > 0 && !confirmed)) return
  closePicker()
  focus()
  emit('send', independent.value)
}

function removeQuote() {
  emit('clearQuote')
  focus()
}
</script>

<template>
  <div class="composer">
    <div v-if="hasAnswers || allowDiscuss" class="conversation-actions" aria-label="Conversation actions">
      <button
        v-if="hasAnswers"
        type="button"
        class="action-link"
        :disabled="busy"
        @click="emit('action', 'summary')"
      >
        <AlignLeft :size="14" aria-hidden="true" /> Where did we land?
      </button>
      <button
        v-if="hasAnswers"
        type="button"
        class="action-link"
        :disabled="busy"
        @click="emit('action', 'challenge')"
      >
        <MessageCircleWarning :size="14" aria-hidden="true" /> Challenge the consensus
      </button>
      <button
        v-if="hasAnswers && allowReview"
        type="button"
        class="action-link"
        :disabled="busy"
        @click="emit('action', 'review')"
      >
        <Files :size="14" aria-hidden="true" /> Review file changes
      </button>
      <button
        v-if="allowDiscuss"
        type="button"
        class="secondary discuss-button"
        :disabled="busy"
        @click="emit('action', 'discuss')"
      >
        <MessagesSquare :size="14" aria-hidden="true" /> Discuss
      </button>
    </div>

    <form class="compose-card" aria-label="Message composer" @submit.prevent="submit()">
      <div v-if="pickerOpen" :id="pickerId" class="mention-picker" role="listbox" aria-label="Recipients">
        <button
          v-for="(choice, index) in choices"
          :id="`${pickerId}-${index}`"
          :key="choice.handle"
          type="button"
          role="option"
          tabindex="-1"
          :disabled="choice.muted"
          :aria-selected="index === highlighted"
          class="mention-option"
          @pointermove="!choice.muted && (highlighted = index)"
          @pointerdown.prevent
          @click="complete(choice)"
        >
          <span v-if="choice.handle === 'all'" class="everyone-avatar"
            ><Users :size="15" aria-hidden="true"
          /></span>
          <img v-else :src="`/brand/${choice.handle}.png`" alt="" width="23" height="23" />
          <span class="mention-label">{{ choice.label }}</span>
          <span class="mention-detail">{{ choice.muted ? 'Muted' : `@${choice.handle}` }}</span>
        </button>
      </div>

      <div v-if="chat.draftQuote" class="draft-quote">
        <Quote :size="14" aria-hidden="true" />
        <span :title="chat.draftQuote.text">{{ chat.draftQuote.text }}</span>
        <button
          type="button"
          class="icon quote-remove"
          aria-label="Remove quote"
          title="Remove quote"
          @click="removeQuote"
        >
          <X :size="14" aria-hidden="true" />
        </button>
      </div>

      <div class="editor-row">
        <button
          type="button"
          class="icon composer-icon mention-trigger"
          :class="{ 'is-open': pickerOpen }"
          aria-label="Choose who replies"
          title="Choose who replies"
          aria-haspopup="listbox"
          :aria-controls="pickerOpen ? pickerId : undefined"
          :aria-expanded="pickerOpen"
          :disabled="composing"
          @pointerdown.prevent
          @click="togglePicker"
        >
          <AtSign :size="18" aria-hidden="true" />
        </button>
        <textarea
          ref="editor"
          v-model="draft"
          rows="1"
          class="draft-field"
          aria-label="Message the council"
          :aria-describedby="warning ? `${audienceId} ${warningId}` : audienceId"
          aria-autocomplete="list"
          :aria-controls="pickerOpen ? pickerId : undefined"
          :aria-activedescendant="pickerOpen && activeChoice ? `${pickerId}-${highlighted}` : undefined"
          placeholder="Message the council…"
          @input="refreshPicker(true)"
          @click="refreshPicker()"
          @keydown="handleKey"
          @keyup="handleCaret"
          @blur="closePicker()"
          @compositionstart="composition(true)"
          @compositionend="composition(false)"
        ></textarea>
        <button
          type="button"
          class="icon composer-icon"
          aria-label="Chat settings"
          title="Chat settings"
          @click="emit('action', 'settings')"
        >
          <SlidersHorizontal :size="16" aria-hidden="true" />
        </button>
        <button
          v-if="busy"
          type="button"
          class="secondary composer-icon stop-button"
          aria-label="Stop response"
          title="Stop response"
          @click="emit('action', 'stop')"
        >
          <Square :size="13" fill="currentColor" aria-hidden="true" />
        </button>
        <button
          v-else
          type="submit"
          class="primary composer-icon send-button"
          aria-label="Send message"
          title="Enter to send · Shift+Enter for a new line"
          :disabled="!ready || unknown.length > 0"
        >
          <ArrowUp :size="18" :stroke-width="2.4" aria-hidden="true" />
        </button>
      </div>

      <div class="audience-row">
        <div :id="audienceId" class="audience">
          {{
            route.to.length ? `${unknown.length ? 'Would ask' : 'Asks'} ${handles(route.to)}` : 'No recipients'
          }}
          <span v-if="route.muted.length" class="muted-recipients"> · Muted {{ handles(route.muted) }}</span>
        </div>
        <label
          class="independent-toggle"
          :title="
            canAskIndependently
              ? 'Each member answers before seeing other replies'
              : 'Choose at least two unmuted recipients'
          "
        >
          <input v-model="independent" type="checkbox" :disabled="!canAskIndependently && !independent" />
          <span>Ask independently</span>
        </label>
      </div>

      <div v-if="warning" :id="warningId" class="routing-warning">
        <TriangleAlert :size="14" aria-hidden="true" />
        <span role="status">{{ warning }}</span>
        <button
          v-for="fix in corrections"
          :key="fix.name"
          type="button"
          class="inline-link"
          :aria-label="`Replace @${fix.name} with @${fix.replacement}`"
          :disabled="composing"
          @click="correct(fix.name, fix.replacement)"
        >
          Use @{{ fix.replacement }}
        </button>
        <button
          v-if="ready"
          type="button"
          class="inline-link confirm-send"
          :title="`Keep your text and ask ${handles(route.to)}`"
          @click="submit(true)"
        >
          {{
            route.direct
              ? 'Send as written'
              : route.muted.length
                ? 'Send to unmuted members'
                : 'Send to everyone'
          }}
        </button>
      </div>
      <div
        v-if="issue && (message || !route.to.length) && !(onlyHandles && pickerOpen)"
        class="routing-issue"
        role="status"
      >
        {{ issue }}
      </div>
    </form>
  </div>
</template>

<style scoped>
.composer {
  box-sizing: border-box;
  width: calc(100% - 40px);
  max-width: 760px;
  min-width: 0;
  margin-inline: auto;
  padding-block: 4px 15px;
}

.conversation-actions {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 3px 7px;
  margin-bottom: 9px;
  padding-inline: 4px;
}

.action-link,
.discuss-button {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  min-height: 28px;
  font-size: 12px;
  font-weight: 630;
}

.action-link,
.inline-link {
  padding: 4px 7px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--muted);
}

.action-link:hover:not(:disabled),
.inline-link:hover:not(:disabled) {
  background: var(--hover);
  color: var(--accent);
}
.action-link:disabled,
.inline-link:disabled {
  opacity: 0.5;
}
.discuss-button {
  margin-left: auto;
  color: var(--accent);
}

.compose-card {
  position: relative;
  display: grid;
  gap: 5px;
  margin: 0;
  padding: 9px;
  border: 1px solid var(--border);
  border-radius: 14px;
  background: linear-gradient(180deg, var(--card), var(--panel));
}

.compose-card:has(textarea:focus) {
  border-color: color-mix(in srgb, var(--accent) 38%, var(--border));
}

.editor-row {
  display: grid;
  grid-template-columns: auto minmax(0, 1fr) auto auto;
  align-items: end;
  gap: 6px;
}

.editor-row .composer-icon {
  display: grid;
  place-items: center;
  width: 32px;
  height: 32px;
  min-height: 0;
  padding: 0;
  border-radius: 8px;
}

.editor-row .mention-trigger {
  background: var(--field);
}
.editor-row .mention-trigger:hover,
.editor-row .mention-trigger.is-open {
  background: var(--hover);
  color: var(--accent);
}
.editor-row .send-button {
  color: var(--accent-ink);
}
.editor-row .stop-button {
  color: var(--danger);
}

.draft-field {
  box-sizing: border-box;
  display: block;
  width: 100%;
  min-width: 0;
  min-height: 32px;
  max-height: min(190px, 34dvh);
  padding: 5px 3px;
  border: 0;
  outline: 0;
  background: transparent;
  color: var(--text);
  font: inherit;
  font-size: 14px;
  line-height: 22px;
  overflow-y: auto;
  overscroll-behavior: contain;
  resize: none;
  user-select: text;
}

.draft-field::placeholder {
  color: var(--muted);
  opacity: 1;
}
.draft-quote,
.audience-row,
.routing-warning {
  display: flex;
  align-items: center;
  min-width: 0;
}

.draft-quote {
  gap: 7px;
  min-height: 27px;
  padding: 1px 4px 1px 8px;
  border-left: 2px solid var(--accent);
  border-radius: 5px;
  background: var(--field);
  color: var(--accent);
  font-size: 12px;
}

.draft-quote > span {
  flex: 1;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.draft-quote > svg {
  flex: none;
}
.draft-quote .quote-remove {
  width: 23px;
  height: 23px;
  padding: 0;
}

.audience-row {
  flex-wrap: wrap;
  justify-content: space-between;
  gap: 3px 10px;
  padding-inline: 3px;
  color: var(--muted);
  font-size: 11px;
  line-height: 1.4;
}

.audience {
  flex: 1 1 190px;
  min-width: 0;
  overflow-wrap: anywhere;
}
.muted-recipients {
  color: var(--muted);
}
.independent-toggle {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  margin-left: auto;
  font-weight: 660;
  white-space: nowrap;
  cursor: pointer;
}
.independent-toggle input {
  width: 13px;
  height: 13px;
  margin: 0;
  accent-color: var(--accent);
}
.independent-toggle:has(input:checked) {
  color: var(--accent);
}
.independent-toggle:has(input:disabled) {
  opacity: 0.65;
  cursor: default;
}

.routing-warning,
.routing-issue {
  padding: 4px 3px 1px;
  font-size: 12px;
  line-height: 1.35;
}

.routing-warning {
  flex-wrap: wrap;
  gap: 3px 6px;
  border-top: 1px solid var(--border);
  color: var(--gold);
}
.routing-warning > span {
  min-width: 0;
  overflow-wrap: anywhere;
}
.routing-warning > svg {
  flex: none;
}
.routing-issue {
  color: var(--muted);
}
.inline-link {
  color: var(--accent);
  font: inherit;
  font-weight: 650;
}
.confirm-send {
  margin-left: auto;
}

.mention-picker {
  position: absolute;
  z-index: 5;
  bottom: calc(100% + 6px);
  left: 8px;
  display: grid;
  gap: 2px;
  width: min(324px, calc(100% - 16px));
  max-height: min(235px, 46dvh);
  padding: 5px;
  overflow: auto;
  border: 1px solid var(--border);
  border-radius: 10px;
  background: var(--panel);
  box-shadow: 0 10px 26px color-mix(in srgb, var(--bg) 40%, transparent);
}

.mention-option {
  display: flex;
  align-items: center;
  gap: 8px;
  width: 100%;
  min-width: 0;
  min-height: 35px;
  padding: 5px 7px;
  border: 0;
  border-radius: 6px;
  background: transparent;
  color: var(--text);
  font: inherit;
  font-size: 13px;
  text-align: left;
}
.mention-option[aria-selected='true'] {
  background: var(--hover);
}
.mention-option:disabled {
  opacity: 0.5;
}
.mention-option img,
.everyone-avatar {
  flex: none;
  border-radius: 50%;
}
.everyone-avatar {
  display: grid;
  place-items: center;
  width: 23px;
  height: 23px;
  background: var(--field);
  color: var(--accent);
}
.mention-label {
  flex: 1;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}
.mention-detail {
  flex: none;
  color: var(--muted);
  font-size: 11px;
}
.composer :is(button, input):focus-visible {
  outline: 2px solid var(--accent);
  outline-offset: 2px;
}

@media (max-width: 480px) {
  .composer {
    padding-bottom: 9px;
  }
  .conversation-actions {
    gap: 2px;
    padding-inline: 0;
  }
  .action-link {
    padding-inline: 5px;
  }
}
</style>
