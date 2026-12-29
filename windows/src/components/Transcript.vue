<script lang="ts">
import type { Message } from '../lib/types'

export interface TranscriptAction {
  type:
    | 'quote'
    | 'check'
    | 'branch'
    | 'bookmark'
    | 'decision'
    | 'revision'
    | 'retry'
    | 'reply'
    | 'copy'
    | 'open-link'
    | 'reveal'
    | 'inspect'
  message: Message
  text?: string
}

interface ScrollPosition {
  top: number
  anchor?: string
  offset?: number
  latest: boolean
}

const chatPositions = new Map<string, ScrollPosition>()
</script>

<script setup lang="ts">
import {
  AlertCircle,
  ArrowDown,
  ArrowUpLeft,
  Bookmark,
  ChevronDown,
  CircleCheck,
  Clipboard,
  Ellipsis,
  GitBranch,
  Gavel,
  List,
  MessageSquareWarning,
  Quote,
  Reply,
  RotateCcw,
  Scan,
  UserRound,
} from 'lucide-vue-next'
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { members } from '../lib/types'
import { reportPreview } from '../lib/markdown'
import type { Chat } from '../lib/types'
import MessageBody from './MessageBody.vue'

const props = defineProps<{ chat: Chat; busy: boolean }>()
const emit = defineEmits<{ action: [action: TranscriptAction] }>()

const root = ref<HTMLElement>()
const viewport = ref<HTMLElement>()
const list = ref<HTMLElement>()
const rail = ref<HTMLElement>()
const previewCard = ref<HTMLElement>()
const menuElement = ref<HTMLElement>()
const following = ref(true)
const active = ref('')
const highlighted = ref('')
const preview = ref('')
const keyboardRail = ref(false)
const selection = ref<{ id: string; text: string; x: number; y: number }>()
const menu = ref<{ id: string; text?: string; x: number; y: number; above: boolean; height: number }>()
const expandedReports = ref(new Set<string>())
const ready = ref(false)
const hoverTop = ref(0)
let hoveredTick = false
let hoveredCard = false
let highlightTimer: ReturnType<typeof setTimeout> | undefined
let previewTimer: ReturnType<typeof setTimeout> | undefined
let resizeObserver: ResizeObserver | undefined
let frame = 0
let menuTrigger: HTMLElement | undefined
let currentChat = ''

const dateFormatter = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium' })
const timeFormatter = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' })
const layouts = computed(() => {
  const byId = new Map(props.chat.messages.map((message) => [message.id, message]))
  const firstReply = new Map<string, Message>()
  const checks = new Map<string, Message[]>()
  let currentQuestion: Message | undefined
  let lastDay = ''
  const rows = props.chat.messages.map((message) => {
    const user = message.from === 'user'
    if (user && message.kind === 'question') currentQuestion = message
    const question = (message.questionId ? byId.get(message.questionId) : undefined) ?? currentQuestion
    const date = new Date(message.at)
    const day = Number.isFinite(date.valueOf()) ? dateFormatter.format(date) : ''
    const divider = day && lastDay && day !== lastDay ? day : ''
    if (day) lastDay = day
    const quiet = message.kind === 'quiet' || message.text.trim() === '[NO_REPLY]'
    if (!user && !quiet && message.kind !== 'error' && question && !firstReply.has(question.id)) {
      firstReply.set(question.id, message)
    }
    if (message.sourceId && (message.kind === 'check' || message.kind === 'revision')) {
      const existing = checks.get(message.sourceId)
      if (existing) existing.push(message)
      else checks.set(message.sourceId, [message])
    }
    return {
      message,
      user,
      question,
      quiet,
      divider,
      source: message.sourceId ? byId.get(message.sourceId) : undefined,
      reportLead: message.kind === 'summary' || message.kind === 'challenge' ? reportPreview(message.text) : '',
      time: day ? timeFormatter.format(date) : '',
      iso: day ? date.toISOString() : undefined,
    }
  })
  return { byId, rows, firstReply, checks, moments: rows.filter((row) => !row.quiet) }
})

const previewRow = computed(() => layouts.value.moments.find((row) => row.message.id === preview.value))
const previewReply = computed(() => {
  const row = previewRow.value
  return row?.user ? layouts.value.firstReply.get(row.message.id) : row?.message
})
const previewTime = computed(() => {
  const reply = previewReply.value
  if (!reply) return previewRow.value?.time
  const date = new Date(reply.at)
  return Number.isFinite(date.valueOf()) ? timeFormatter.format(date) : undefined
})
const menuMessage = computed(() => (menu.value ? layouts.value.byId.get(menu.value.id) : undefined))
const selectedMessage = computed(() =>
  selection.value ? layouts.value.byId.get(selection.value.id) : undefined,
)
const kindLabels: Partial<Record<Message['kind'], string>> = {
  wrap: 'Wrap-up',
  check: 'Cross-check',
  revision: 'Revision',
  review: 'Review',
  verdict: 'Verdict',
}
const revisionLabels = { revised: 'Revised', unchanged: 'Unchanged', uncertain: 'Uncertain' }

function author(message: Message): string {
  return message.from === 'user' ? 'You' : (members[message.from]?.label ?? message.from)
}

function excerpt(message: Message): string {
  return message.text.slice(0, 320).replace(/\s+/g, ' ').trim() || author(message)
}

function rowElement(id: string): HTMLElement | undefined {
  return list.value?.querySelector<HTMLElement>(`[data-message-id="${CSS.escape(id)}"]`) ?? undefined
}

function tickElement(id: string): HTMLElement | undefined {
  return rail.value?.querySelector<HTMLElement>(`[data-tick="${CSS.escape(id)}"]`) ?? undefined
}

function visibleRow(): HTMLElement | undefined {
  if (!viewport.value || !list.value) return
  const elements = list.value.children
  if (!elements.length) return
  const top = viewport.value.getBoundingClientRect().top + 12
  let lo = 0
  let hi = elements.length
  while (lo < hi) {
    const middle = Math.floor((lo + hi) / 2)
    if (elements[middle]!.getBoundingClientRect().bottom > top) hi = middle
    else lo = middle + 1
  }
  return elements[Math.min(lo, elements.length - 1)] as HTMLElement
}

function refreshActive() {
  if (!following.value) {
    let row = visibleRow()
    while (row?.dataset.quiet === 'true') row = row.nextElementSibling as HTMLElement | undefined
    const id = row?.dataset.messageId
    if (id) {
      active.value = id
      return
    }
  }
  active.value = layouts.value.moments.at(-1)?.message.id ?? ''
}

function recordPosition(id: string) {
  const scroller = viewport.value
  if (!id || !scroller) return
  const row = visibleRow()
  chatPositions.set(id, {
    top: scroller.scrollTop,
    anchor: row?.dataset.messageId,
    offset: row && row.getBoundingClientRect().top - scroller.getBoundingClientRect().top,
    latest: following.value,
  })
}

function scrollLatest() {
  const scroller = viewport.value
  if (!scroller) return
  scroller.scrollTop = scroller.scrollHeight
  refreshActive()
}

function restorePosition(id: string) {
  const scroller = viewport.value
  if (!scroller) return
  const place = chatPositions.get(id)
  following.value = place?.latest ?? true
  if (following.value) {
    scrollLatest()
  } else if (place) {
    const anchor = place.anchor && rowElement(place.anchor)
    scroller.scrollTop = anchor
      ? scroller.scrollTop +
        anchor.getBoundingClientRect().top -
        scroller.getBoundingClientRect().top -
        (place.offset ?? 0)
      : place.top
    refreshActive()
  }
}

function onScroll() {
  const scroller = viewport.value
  if (!scroller || !ready.value) return
  following.value = scroller.scrollHeight - scroller.clientHeight - scroller.scrollTop < 26
  refreshActive()
  updateSelection()
  closeMenu()
}

async function jump(id: string) {
  const chatId = props.chat.id
  await nextTick()
  const scroller = viewport.value
  const row = rowElement(id)
  if (!scroller || !row || chatId !== props.chat.id) return
  closePreview()
  closeMenu()
  highlighted.value = id
  clearTimeout(highlightTimer)
  highlightTimer = setTimeout(() => {
    highlighted.value = ''
  }, 1400)
  scroller.scrollTop += row.getBoundingClientRect().top - scroller.getBoundingClientRect().top - 12
  row.focus({ preventScroll: true })
  onScroll()
}

async function bottom() {
  following.value = true
  highlighted.value = ''
  closePreview()
  await nextTick()
  scrollLatest()
}

defineExpose({ jump, bottom })

function jumpReference(position: number) {
  const source = props.chat.messages[position - 1]
  if (source) void jump(source.id)
}

function keepTickVisible(id: string) {
  const scroller = rail.value
  const tick = tickElement(id)
  if (!scroller || !tick) return
  const area = scroller.getBoundingClientRect()
  const button = tick.getBoundingClientRect()
  if (button.top < area.top) scroller.scrollTop -= area.top - button.top
  if (button.bottom > area.bottom) scroller.scrollTop += button.bottom - area.bottom
}

function placePreview() {
  const area = root.value?.getBoundingClientRect()
  const tick = tickElement(preview.value)?.getBoundingClientRect()
  const card = previewCard.value
  if (!area || !tick || !card) return
  if (tick.bottom < area.top || tick.top > area.bottom) {
    closePreview()
    return
  }
  hoverTop.value = Math.max(
    6,
    Math.min(
      tick.top + tick.height / 2 - area.top - card.offsetHeight / 2,
      area.height - card.offsetHeight - 6,
    ),
  )
}

function showPreview(id: string) {
  clearTimeout(previewTimer)
  preview.value = id
  void nextTick(placePreview)
}

function closePreview() {
  clearTimeout(previewTimer)
  preview.value = ''
  keyboardRail.value = false
  hoveredTick = false
  hoveredCard = false
}

function leaveRail() {
  keyboardRail.value = false
  keepPreview()
}

function hoverMoment(id?: string) {
  hoveredTick = !!id
  if (!id) return keepPreview()
  keyboardRail.value = false
  showPreview(id)
}

function hoverPreview(hovered: boolean) {
  hoveredCard = hovered
  keepPreview()
}

function keepPreview() {
  clearTimeout(previewTimer)
  if (!hoveredTick && !hoveredCard && !keyboardRail.value) previewTimer = setTimeout(closePreview, 160)
}

function onRailKey(event: KeyboardEvent) {
  if (event.altKey || event.ctrlKey || event.metaKey) return
  const moments = layouts.value.moments
  if (!moments.length) return
  const here = Math.max(
    0,
    moments.findIndex((row) => row.message.id === (preview.value || active.value)),
  )
  const current = moments[here]!.message
  let next = here
  switch (event.key) {
    case 'ArrowUp':
      next = Math.max(0, here - 1)
      break
    case 'ArrowDown':
      next = Math.min(moments.length - 1, here + 1)
      break
    case 'Home':
      next = 0
      break
    case 'End':
      next = moments.length - 1
      break
    case 'Enter':
    case ' ':
      void jump(current.id)
      break
    case 'b':
    case 'B':
      emitAction('bookmark', current)
      break
    case 'Escape':
      closePreview()
      break
    default:
      return
  }
  event.preventDefault()
  if (event.key === 'Escape' || event.key === 'Enter' || event.key === ' ') return
  keyboardRail.value = true
  const id = moments[next]!.message.id
  keepTickVisible(id)
  showPreview(id)
}

function updateSelection() {
  const range = window.getSelection()
  const area = root.value?.getBoundingClientRect()
  if (!range || range.isCollapsed || !range.rangeCount || !area) {
    selection.value = undefined
    return
  }
  const start = range.anchorNode instanceof Element ? range.anchorNode : range.anchorNode?.parentElement
  const end = range.focusNode instanceof Element ? range.focusNode : range.focusNode?.parentElement
  const body = start?.closest('.message-body')
  const row = body?.closest<HTMLElement>('[data-message-id]')
  const id = row?.dataset.messageId
  if (!id || !row || !body || !end || !body.contains(end) || !root.value?.contains(row)) {
    selection.value = undefined
    return
  }
  const rect = range.getRangeAt(0).getBoundingClientRect()
  const text = range.toString().trim()
  if (!text || !rect.width || rect.bottom <= area.top || rect.top >= area.bottom) {
    selection.value = undefined
    return
  }
  selection.value = {
    id,
    text,
    x: Math.max(8, Math.min(rect.left - area.left, area.width - 176)),
    y:
      rect.top >= area.top + 42
        ? rect.top - area.top - 38
        : Math.min(rect.bottom - area.top + 6, area.height - 38),
  }
}

function selectedText(message: Message) {
  return selection.value?.id === message.id ? selection.value.text : undefined
}

function emitAction(type: TranscriptAction['type'], message: Message, text?: string) {
  emit('action', { type, message, text })
}

function passageAction(type: TranscriptAction['type'], message: Message, text = selectedText(message)) {
  closeMenu()
  emitAction(type, message, text)
  if (text && type !== 'copy') window.getSelection()?.removeAllRanges()
}

function openMenu(event: MouseEvent, message: Message, trigger?: HTMLElement) {
  const area = root.value?.getBoundingClientRect()
  if (!area) return
  if (menu.value?.id === message.id) {
    closeMenu()
    return
  }
  menuTrigger = trigger
  const button = trigger?.getBoundingClientRect()
  const pointY = (button?.bottom ?? event.clientY) - area.top
  const pointX = (button?.right ?? event.clientX) - area.left
  const above = area.height - pointY < 215 && pointY > area.height / 2
  const y = above ? (button?.top ?? event.clientY) - area.top - 4 : pointY + 4
  menu.value = {
    id: message.id,
    text: selectedText(message),
    above,
    y,
    x: Math.max(6, Math.min(pointX - (button ? 184 : 0), area.width - 192)),
    height: Math.max(40, (above ? y : area.height - y) - 6),
  }
  void nextTick(() =>
    menuElement.value?.querySelector<HTMLElement>('button:not(:disabled)')?.focus({ preventScroll: true }),
  )
}

function closeMenu(returnFocus = false) {
  if (!menu.value) return
  menu.value = undefined
  if (returnFocus) menuTrigger?.focus({ preventScroll: true })
  menuTrigger = undefined
}

function menuAction(type: TranscriptAction['type'], message: Message) {
  const text = ['check', 'quote', 'copy', 'decision'].includes(type) ? menu.value?.text : undefined
  closeMenu(true)
  emitAction(type, message, text)
  if (text && type !== 'copy') window.getSelection()?.removeAllRanges()
}

function onMenuKey(event: KeyboardEvent) {
  if (event.key === 'Escape') {
    event.preventDefault()
    closeMenu(true)
  } else if (event.key === 'Tab') {
    closeMenu(true)
  } else if (
    event.key === 'ArrowDown' ||
    event.key === 'ArrowUp' ||
    event.key === 'Home' ||
    event.key === 'End'
  ) {
    const buttons = [...(menuElement.value?.querySelectorAll<HTMLButtonElement>('button:not(:disabled)') ?? [])]
    if (!buttons.length) return
    const index = buttons.indexOf(document.activeElement as HTMLButtonElement)
    const move = event.key === 'ArrowUp' ? -1 : 1
    const next =
      event.key === 'Home'
        ? 0
        : event.key === 'End'
          ? buttons.length - 1
          : (index + move + buttons.length) % buttons.length
    event.preventDefault()
    buttons[next]?.focus()
  }
}

function onOutsidePointer(event: PointerEvent) {
  if (
    menu.value &&
    event.target instanceof Node &&
    !menuElement.value?.contains(event.target) &&
    !menuTrigger?.contains(event.target)
  )
    closeMenu()
}

function showSelectionMenu(event: MouseEvent, message: Message) {
  updateSelection()
  if (!selectedText(message)) return
  event.preventDefault()
  openMenu(event, message)
}

function toggleReport(id: string) {
  const reports = expandedReports.value
  if (reports.has(id)) reports.delete(id)
  else reports.add(id)
}

watch(
  () => props.chat.id,
  async (id) => {
    recordPosition(currentChat)
    currentChat = id
    ready.value = false
    closePreview()
    closeMenu()
    selection.value = undefined
    expandedReports.value.clear()
    highlighted.value = ''
    active.value = ''
    await nextTick()
    if (currentChat !== id) return
    restorePosition(id)
    ready.value = true
  },
  { flush: 'pre' },
)

watch(
  active,
  (id) => {
    if (!preview.value) keepTickVisible(id)
  },
  { flush: 'post' },
)

onMounted(() => {
  currentChat = props.chat.id
  restorePosition(currentChat)
  ready.value = true
  document.addEventListener('selectionchange', updateSelection)
  document.addEventListener('pointerdown', onOutsidePointer)
  resizeObserver = new ResizeObserver(() => {
    cancelAnimationFrame(frame)
    frame = requestAnimationFrame(() => {
      if (following.value) scrollLatest()
      else refreshActive()
      if (preview.value) placePreview()
      updateSelection()
    })
  })
  if (viewport.value) resizeObserver.observe(viewport.value)
  if (list.value) resizeObserver.observe(list.value)
})

onBeforeUnmount(() => {
  recordPosition(currentChat)
  document.removeEventListener('selectionchange', updateSelection)
  document.removeEventListener('pointerdown', onOutsidePointer)
  resizeObserver?.disconnect()
  cancelAnimationFrame(frame)
  clearTimeout(highlightTimer)
  clearTimeout(previewTimer)
})
</script>

<template>
  <section
    ref="root"
    class="transcript"
    aria-label="Conversation"
    :class="{ 'has-moments': layouts.moments.length }"
  >
    <div ref="viewport" class="transcript-scroll" @scroll.passive="onScroll">
      <div ref="list" class="transcript-list">
        <article
          v-for="row in layouts.rows"
          :key="row.message.id"
          :data-message-id="row.message.id"
          :data-quiet="row.quiet"
          :aria-label="author(row.message)"
          tabindex="-1"
          class="transcript-row"
        >
          <div v-if="row.divider" class="day-divider">{{ row.divider }}</div>
          <div v-if="row.quiet" class="quiet-row">
            <span>{{ author(row.message) }} had nothing to add</span>
            <time v-if="row.time" :datetime="row.iso">{{ row.time }}</time>
          </div>
          <div
            v-else
            class="message-card"
            :class="{
              question: row.user,
              error: row.message.kind === 'error',
              verdict: row.message.kind === 'verdict',
              highlighted: highlighted === row.message.id,
            }"
            @contextmenu="showSelectionMenu($event, row.message)"
          >
            <header class="message-header">
              <span v-if="row.user" class="avatar user-avatar" aria-hidden="true"
                ><UserRound :size="15"
              /></span>
              <img
                v-else
                class="avatar"
                :src="`/brand/${row.message.from}.png`"
                alt=""
                width="24"
                height="24"
                draggable="false"
              />
              <span class="message-author">{{ author(row.message) }}</span>
              <time v-if="row.time" :datetime="row.iso">{{ row.time }}</time>
              <span v-if="kindLabels[row.message.kind]" class="message-label">
                <Gavel v-if="row.message.kind === 'verdict'" :size="12" />
                {{ kindLabels[row.message.kind] }}
              </span>
              <span v-if="row.message.round != null" class="message-label">Round {{ row.message.round }}</span>
              <span v-if="row.message.independent && row.user" class="message-label">Independent</span>
              <span v-if="row.message.revision" class="message-label">{{
                revisionLabels[row.message.revision]
              }}</span>
              <div class="message-controls">
                <button
                  v-if="row.message.bookmarked"
                  class="icon marked"
                  type="button"
                  title="Remove bookmark"
                  aria-label="Remove bookmark"
                  @click="emitAction('bookmark', row.message)"
                >
                  <Bookmark :size="15" fill="currentColor" />
                </button>
                <template v-if="row.message.kind !== 'error' && !row.user">
                  <button
                    class="icon quick-action"
                    type="button"
                    title="Cross-check reply"
                    aria-label="Cross-check reply"
                    :disabled="busy"
                    @pointerdown.prevent
                    @click="passageAction('check', row.message)"
                  >
                    <Scan :size="15" />
                  </button>
                  <button
                    v-if="chat.mode === 'chat'"
                    class="icon quick-action"
                    type="button"
                    title="Quote reply"
                    aria-label="Quote reply"
                    @pointerdown.prevent
                    @click="passageAction('quote', row.message)"
                  >
                    <Reply :size="16" />
                  </button>
                </template>
                <button
                  class="icon"
                  type="button"
                  aria-label="More message actions"
                  title="More message actions"
                  aria-haspopup="menu"
                  :aria-expanded="menu?.id === row.message.id"
                  @pointerdown.prevent
                  @click="openMenu($event, row.message, $event.currentTarget as HTMLElement)"
                >
                  <Ellipsis :size="17" />
                </button>
              </div>
            </header>

            <button v-if="row.source" class="source-pill" type="button" @click="jump(row.source.id)">
              <ArrowUpLeft :size="13" />
              {{ row.message.kind === 'check' ? 'Claim by' : 'In reply to' }} {{ author(row.source) }}
            </button>
            <blockquote v-if="row.message.quote" class="quoted-source">{{ row.message.quote }}</blockquote>

            <div v-if="row.message.kind === 'error'" class="error-line">
              <AlertCircle :size="16" aria-hidden="true" />
              <div class="error-copy">{{ row.message.text || 'The reply could not be completed.' }}</div>
              <button
                class="inline-action"
                type="button"
                :disabled="busy"
                @click="emitAction('retry', row.message)"
              >
                <RotateCcw :size="13" /> Retry
              </button>
            </div>
            <template v-else-if="row.message.kind === 'summary' || row.message.kind === 'challenge'">
              <button
                class="report-toggle"
                type="button"
                :aria-expanded="expandedReports.has(row.message.id)"
                @click="toggleReport(row.message.id)"
              >
                <List v-if="row.message.kind === 'summary'" :size="17" /><MessageSquareWarning
                  v-else
                  :size="17"
                />
                <span>{{
                  row.message.kind === 'summary' ? 'Where did we land?' : 'Challenge to the consensus'
                }}</span>
                <ChevronDown :size="15" :class="{ rotated: expandedReports.has(row.message.id) }" />
              </button>
              <MessageBody
                :text="expandedReports.has(row.message.id) ? row.message.text : row.reportLead"
                :members="chat.members"
                :message-count="chat.messages.length"
                @link="emitAction('open-link', row.message, $event)"
                @reveal="emitAction('reveal', row.message, $event)"
                @reference="jumpReference"
              />
            </template>
            <MessageBody
              v-else
              :text="row.message.text"
              :members="chat.members"
              :message-count="chat.messages.length"
              @link="emitAction('open-link', row.message, $event)"
              @reveal="emitAction('reveal', row.message, $event)"
              @reference="jumpReference"
            />

            <footer
              v-if="row.message.kind === 'check' || layouts.checks.has(row.message.id)"
              class="message-footer"
            >
              <button
                v-if="row.message.kind === 'check'"
                class="inline-action"
                type="button"
                @click="emitAction('inspect', row.message)"
              >
                <Scan :size="14" /> View cross-check
              </button>
              <button
                v-for="check in layouts.checks.get(row.message.id)"
                :key="check.id"
                class="inline-action"
                type="button"
                @click="emitAction('inspect', check)"
              >
                <Scan :size="14" /> {{ check.kind === 'revision' ? 'Revision by' : 'Cross-check by' }}
                {{ author(check) }}
              </button>
            </footer>
          </div>
        </article>
      </div>
      <div v-if="!layouts.rows.length && busy" class="transcript-wait" role="status">Waiting for a reply…</div>
    </div>

    <nav
      v-if="layouts.moments.length"
      ref="rail"
      class="timeline"
      tabindex="0"
      aria-label="Conversation timeline. Arrow keys browse, Enter jumps, and B bookmarks."
      @keydown="onRailKey"
      @blur="leaveRail"
      @scroll.passive="placePreview"
    >
      <button
        v-for="row in layouts.moments"
        :key="row.message.id"
        :data-tick="row.message.id"
        type="button"
        tabindex="-1"
        class="timeline-tick"
        :class="{
          user: row.user,
          saved: row.message.bookmarked,
          current: (highlighted || active) === row.message.id,
          previewed: preview === row.message.id,
        }"
        :aria-current="(highlighted || active) === row.message.id ? 'location' : undefined"
        :aria-label="`${author(row.message)}: ${excerpt(row.message)}${row.message.bookmarked ? ', bookmarked' : ''}`"
        @pointerenter="hoverMoment(row.message.id)"
        @pointerleave="hoverMoment()"
        @click="jump(row.message.id)"
      >
        <span></span>
      </button>
    </nav>

    <aside
      v-if="previewRow"
      ref="previewCard"
      class="timeline-preview"
      :style="{ top: hoverTop + 'px' }"
      @pointerenter="hoverPreview(true)"
      @pointerleave="hoverPreview(false)"
    >
      <button class="preview-content" type="button" tabindex="-1" @click="jump(previewRow.message.id)">
        <strong>{{ excerpt(previewRow.question ?? previewRow.message) }}</strong>
        <span
          >{{ author(previewReply ?? previewRow.message) }}{{ previewTime ? ' · ' + previewTime : '' }}</span
        >
        <span v-if="previewReply && previewReply !== previewRow.question" class="preview-reply">{{
          excerpt(previewReply)
        }}</span>
      </button>
      <button
        class="icon"
        :class="{ marked: previewRow.message.bookmarked }"
        type="button"
        tabindex="-1"
        :aria-label="previewRow.message.bookmarked ? 'Remove bookmark' : 'Bookmark message'"
        :title="previewRow.message.bookmarked ? 'Remove bookmark (B)' : 'Bookmark message (B)'"
        @click="emitAction('bookmark', previewRow.message)"
      >
        <Bookmark :size="15" :fill="previewRow.message.bookmarked ? 'currentColor' : 'none'" />
      </button>
    </aside>

    <span class="timeline-announcement" aria-live="polite">
      {{ keyboardRail && previewRow ? author(previewRow.message) + ': ' + excerpt(previewRow.message) : '' }}
    </span>

    <button v-if="!following && layouts.rows.length" class="jump-latest" type="button" @click="bottom">
      <ArrowDown :size="15" /> Jump to latest
    </button>

    <div
      v-if="selection && selectedMessage && !menu"
      class="selection-bar"
      role="group"
      aria-label="Selected passage actions"
      :style="{ left: selection.x + 'px', top: selection.y + 'px' }"
      @pointerdown.prevent
    >
      <button
        v-if="selectedMessage.from !== 'user'"
        type="button"
        :disabled="busy"
        @click="passageAction('check', selectedMessage)"
      >
        <Scan :size="14" /> Check
      </button>
      <button v-if="chat.mode === 'chat'" type="button" @click="passageAction('quote', selectedMessage)">
        <Quote :size="13" /> Quote
      </button>
      <button
        type="button"
        aria-label="Copy selection"
        title="Copy selection"
        @click="passageAction('copy', selectedMessage)"
      >
        <Clipboard :size="13" />
      </button>
    </div>

    <div
      v-if="menu && menuMessage"
      ref="menuElement"
      class="message-menu"
      role="menu"
      aria-label="Message actions"
      :class="{ 'opens-above': menu.above }"
      :style="{ top: menu.y + 'px', left: menu.x + 'px', maxHeight: menu.height + 'px' }"
      @keydown="onMenuKey"
    >
      <template v-if="menuMessage.kind !== 'error'">
        <button
          v-if="chat.mode === 'chat'"
          role="menuitem"
          type="button"
          @click="menuAction('quote', menuMessage)"
        >
          <Quote :size="15" /> {{ menu.text ? 'Quote selection' : 'Quote message' }}
        </button>
        <template v-if="menuMessage.from !== 'user'">
          <button
            v-if="chat.mode === 'chat'"
            role="menuitem"
            type="button"
            @click="menuAction('reply', menuMessage)"
          >
            <Reply :size="15" /> Reply to member
          </button>
          <button role="menuitem" type="button" :disabled="busy" @click="menuAction('check', menuMessage)">
            <Scan :size="15" /> {{ menu.text ? 'Cross-check selection' : 'Cross-check reply' }}
          </button>
          <button
            v-if="menuMessage.kind === 'check'"
            role="menuitem"
            type="button"
            :disabled="busy"
            @click="menuAction('revision', menuMessage)"
          >
            <RotateCcw :size="15" /> Request revision
          </button>
        </template>
        <button role="menuitem" type="button" @click="menuAction('decision', menuMessage)">
          <CircleCheck :size="15" /> Save decision…
        </button>
        <button role="menuitem" type="button" @click="menuAction('branch', menuMessage)">
          <GitBranch :size="15" /> Branch from here…
        </button>
      </template>
      <button v-else role="menuitem" type="button" :disabled="busy" @click="menuAction('retry', menuMessage)">
        <RotateCcw :size="15" /> Retry reply
      </button>
      <button role="menuitem" type="button" @click="menuAction('bookmark', menuMessage)">
        <Bookmark :size="15" :fill="menuMessage.bookmarked ? 'currentColor' : 'none'" />
        {{ menuMessage.bookmarked ? 'Remove bookmark' : 'Bookmark message' }}
      </button>
      <button role="menuitem" type="button" @click="menuAction('copy', menuMessage)">
        <Clipboard :size="15" /> {{ menu.text ? 'Copy selection' : 'Copy message' }}
      </button>
    </div>
  </section>
</template>

<style scoped>
.transcript {
  position: relative;
  flex: 1 1 0;
  min-height: 0;
  min-width: 0;
}

.transcript-scroll {
  position: absolute;
  inset: 0;
  overflow: hidden auto;
  overscroll-behavior-y: contain;
  scrollbar-gutter: stable;
  padding: 0 20px 0 28px;
}

.has-moments .transcript-scroll {
  padding-left: 40px;
}

.transcript-list {
  display: grid;
  gap: 12px;
  max-width: 760px;
  margin: 0 auto;
  padding: 12px 0 14px;
}

.transcript-row {
  min-width: 0;
}
.transcript-row:focus {
  outline: none;
}
.transcript-row:focus-visible .message-card {
  outline: 2px solid var(--accent);
  outline-offset: 2px;
}

.message-card {
  min-width: 0;
  padding: 12px 14px 13px;
  background: var(--card);
  border: 1px solid transparent;
  border-radius: 15px;
  color: var(--text);
}

.message-card.highlighted {
  border-color: var(--accent);
  box-shadow: 0 0 0 2px color-mix(in srgb, var(--accent) 16%, transparent);
}

.question {
  color: #241d00;
  background: var(--gold, #e5b900);
  --md-link: #164540;
  --md-code: rgb(36 29 0 / 10%);
  --md-border: rgb(36 29 0 / 24%);
}

.question.highlighted {
  border-color: #3f3200;
  box-shadow: inset 0 0 0 1px #3f3200;
}
.verdict {
  border-color: color-mix(in srgb, var(--accent) 33%, var(--border));
}
.error {
  border-color: color-mix(in srgb, var(--danger) 33%, var(--border));
}

.message-header {
  display: flex;
  align-items: center;
  column-gap: 8px;
  row-gap: 3px;
  margin-bottom: 5px;
}

.avatar {
  display: grid;
  flex: none;
  width: 24px;
  height: 24px;
  place-items: center;
  object-fit: cover;
  border-radius: 50%;
}

.user-avatar {
  background: rgb(36 29 0 / 12%);
}
.message-author {
  font-size: 13.5px;
  font-weight: 700;
  line-height: 1.2;
}

time,
.message-label {
  color: var(--muted);
  font-size: 11.5px;
  line-height: 1.2;
  white-space: nowrap;
}

.question time,
.question .message-label {
  color: #4d3d00;
}

.message-label {
  display: inline-flex;
  align-items: center;
  gap: 4px;
  background: var(--field);
  border-radius: 5px;
  padding: 3px 5px;
}

.question .message-label {
  background: var(--md-code);
}
.verdict .message-label {
  color: var(--accent);
}

.message-controls {
  flex: none;
  display: flex;
  align-items: center;
  gap: 1px;
  margin-left: auto;
  margin-right: -4px;
}

.message-controls .icon,
.timeline-preview .icon {
  display: grid;
  place-items: center;
  width: 25px;
  height: 25px;
  padding: 0;
  background: transparent;
  border: 0;
  border-radius: 6px;
  color: var(--muted);
}

.question .message-controls .icon {
  color: #483900;
}
.message-controls .icon:hover,
.timeline-preview .icon:hover {
  color: var(--text);
  background: var(--hover);
}
.question .message-controls .icon:hover {
  color: #241d00;
  background: var(--md-code);
}
.message-controls .marked,
.timeline-preview .marked {
  color: var(--accent);
}
.question .message-controls .marked {
  color: #164540;
}
.message-controls .icon:disabled {
  cursor: default;
  opacity: 0.45;
}

.quiet-row,
.day-divider,
.transcript-wait {
  text-align: center;
  font-size: 12px;
  color: var(--muted);
}

.quiet-row {
  display: flex;
  justify-content: center;
  align-items: baseline;
  gap: 8px;
  padding: 2px 0;
}
.day-divider {
  margin: 7px 0 13px;
}
.transcript-wait {
  padding-top: 20px;
}

.source-pill,
.inline-action,
.report-toggle {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  padding: 0;
  background: transparent;
  border: none;
  color: var(--md-link, var(--accent));
  font-size: 12px;
  font-weight: 630;
  text-align: left;
}

.source-pill {
  margin: 2px 0 6px;
}
.source-pill:hover,
.inline-action:hover {
  text-decoration: underline;
  text-underline-offset: 3px;
}
.inline-action:disabled {
  opacity: 0.45;
  cursor: default;
}

.quoted-source {
  display: -webkit-box;
  -webkit-box-orient: vertical;
  -webkit-line-clamp: 3;
  overflow: hidden;
  overflow-wrap: anywhere;
  border-left: 2px solid var(--md-link, var(--accent));
  padding-left: 9px;
  margin: 2px 0 9px;
  color: inherit;
  opacity: 0.83;
  font-size: 13px;
  line-height: 1.4;
}

.message-footer {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px 12px;
  margin-top: 7px;
}

.report-toggle {
  display: flex;
  width: 100%;
  gap: 8px;
  margin-bottom: 6px;
  color: var(--text);
  font-size: 15px;
  font-weight: 710;
}

.report-toggle svg:first-child {
  color: var(--accent);
}
.report-toggle svg:last-child {
  margin-left: auto;
  color: var(--muted);
}
.rotated {
  transform: rotate(180deg);
}

.error-line {
  display: flex;
  align-items: start;
  gap: 8px;
  font-size: 13px;
}
.error-line > svg {
  flex: none;
  color: var(--danger);
  margin-top: 2px;
}
.error-copy {
  overflow-wrap: anywhere;
  white-space: pre-wrap;
}
.error-line .inline-action {
  flex: none;
  margin-left: auto;
}

.timeline {
  position: absolute;
  inset: 4px auto 4px 2px;
  width: 32px;
  padding: 0 3px;
  overflow: hidden auto;
  overscroll-behavior-y: contain;
  scrollbar-width: none;
}

.timeline::-webkit-scrollbar {
  display: none;
}
.timeline:focus-visible {
  border-radius: 6px;
  outline-offset: -2px;
}

.timeline-announcement {
  position: absolute;
  width: 1px;
  height: 1px;
  overflow: hidden;
  clip-path: inset(50%);
  white-space: nowrap;
}

.timeline-tick {
  display: flex;
  align-items: center;
  width: 100%;
  height: 17px;
  margin: 0;
  padding: 0 0 0 2px;
  border: 0;
  background: transparent;
  text-align: left;
}

.timeline-tick span {
  width: 6px;
  height: 1px;
  border-radius: 2px;
  background: var(--muted);
  opacity: 0.58;
  transition:
    width 120ms ease,
    opacity 120ms ease;
}

.timeline-tick.user span {
  width: 14px;
  opacity: 0.8;
}
.timeline-tick.saved span {
  width: 17px;
  background: var(--accent);
  opacity: 1;
}
.timeline-tick.current span,
.timeline-tick.previewed span {
  width: 23px;
  height: 2px;
  background: var(--text);
  opacity: 1;
}

.timeline-preview {
  position: absolute;
  z-index: 2;
  left: 35px;
  display: grid;
  grid-template-columns: minmax(0, 1fr) auto;
  align-items: start;
  gap: 6px;
  width: min(278px, calc(100% - 44px));
  box-sizing: border-box;
  padding: 9px 8px 9px 11px;
  background: var(--panel);
  border: 1px solid var(--border);
  border-radius: 12px;
  box-shadow: 0 8px 24px rgb(0 0 0 / 25%);
}

.preview-content {
  display: grid;
  gap: 4px;
  min-width: 0;
  padding: 1px 0;
  background: transparent;
  border: 0;
  color: var(--text);
  text-align: left;
}

.preview-content strong,
.preview-reply {
  display: -webkit-box;
  -webkit-line-clamp: 3;
  -webkit-box-orient: vertical;
  overflow: hidden;
  overflow-wrap: anywhere;
  line-height: 1.32;
}

.preview-content > span {
  color: var(--muted);
  font-size: 11.5px;
}
.preview-content .preview-reply {
  font-size: 13px;
}
.preview-content strong {
  font-size: 13px;
}

.jump-latest,
.selection-bar,
.message-menu {
  position: absolute;
  background: var(--panel);
  border: 1px solid var(--border);
  color: var(--text);
  box-shadow: 0 5px 17px rgb(0 0 0 / 23%);
}

.jump-latest {
  z-index: 1;
  bottom: 9px;
  left: 50%;
  display: inline-flex;
  align-items: center;
  gap: 6px;
  transform: translateX(-50%);
  border-radius: 999px;
  padding: 6px 11px;
  font-size: 12px;
  font-weight: 630;
  white-space: nowrap;
}

.jump-latest:hover {
  background: var(--hover);
}
.jump-latest svg {
  color: var(--accent);
}
.selection-bar {
  z-index: 3;
  display: flex;
  align-items: center;
  padding: 3px;
  border-radius: 8px;
}

.selection-bar button,
.message-menu button {
  display: flex;
  align-items: center;
  gap: 7px;
  padding: 5px 7px;
  color: inherit;
  background: transparent;
  border: 0;
  border-radius: 5px;
  text-align: left;
  white-space: nowrap;
}

.selection-bar button {
  font-size: 11.5px;
}
.selection-bar button:hover:not(:disabled),
.message-menu button:hover:not(:disabled) {
  background: var(--hover);
}
.selection-bar button:disabled,
.message-menu button:disabled {
  opacity: 0.45;
  cursor: default;
}

.message-menu {
  z-index: 4;
  width: 184px;
  border-radius: 10px;
  padding: 4px;
  overflow-y: auto;
  font-size: 12px;
  box-sizing: border-box;
}

.message-menu.opens-above {
  transform: translateY(-100%);
}
.message-menu button {
  width: 100%;
  min-height: 27px;
}
.message-menu svg {
  flex: none;
  color: var(--muted);
}

@media (max-width: 700px) {
  .transcript-scroll {
    padding-right: 10px;
  }
  .has-moments .transcript-scroll {
    padding-left: 32px;
  }
  .timeline {
    width: 27px;
  }
  .timeline-preview {
    left: 30px;
  }
  .message-header {
    flex-wrap: wrap;
  }
  .quick-action {
    display: none !important;
  }
}

@media (prefers-reduced-motion: reduce) {
  .timeline-tick span {
    transition: none;
  }
}
</style>
