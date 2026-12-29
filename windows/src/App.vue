<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch, watchEffect } from 'vue'
import { getCurrentWindow } from '@tauri-apps/api/window'
import {
  Archive,
  ArchiveRestore,
  ArrowUpRight,
  Bell,
  BookMarked,
  Bookmark,
  ChartNoAxesColumn,
  ChevronLeft,
  CircleAlert,
  Ellipsis,
  FileDown,
  FileText,
  GitBranch,
  MessageSquareText,
  MessagesSquare,
  Monitor,
  Moon,
  PanelLeft,
  PanelRight,
  Pencil,
  RefreshCw,
  Search,
  Settings2,
  Square,
  SquarePen,
  Sun,
  Terminal,
  Trash2,
  VolumeX,
  X,
} from 'lucide-vue-next'
import ChatSheet from './components/ChatSheet.vue'
import ActionSheet, { type ActionMode, type Selection } from './components/ActionSheet.vue'
import Composer from './components/Composer.vue'
import SidePanel from './components/SidePanel.vue'
import Transcript, { type TranscriptAction } from './components/Transcript.vue'
import Welcome from './components/Welcome.vue'
import {
  createChat,
  members,
  isMember,
  roster,
  type Chat,
  type ChatOptions,
  type Member,
  type Message,
  type Decision,
} from './lib/types'
import { branch, lastQuestion, redoVerdict, usableAnswer } from './lib/council'
import { asText, createLibrary, exportText, searchLibrary } from './lib/library'
import { native } from './lib/native'

type Sheet = 'chat' | 'verdict' | 'branch' | 'settings'
type Modal = Sheet | ActionMode | 'search'
const {
  chats,
  settings,
  environment,
  current,
  chat,
  sorted,
  ready,
  bootError,
  notice,
  saveError,
  warn,
  save,
  council,
  busy,
  active,
  attention,
  projectDecisions,
  saveSettings,
  refresh,
  load,
  retry,
  putDecision,
  removeDecision,
  draft,
  remove,
  add,
  select,
  finish,
  setTheme,
} = createLibrary()
const themeQuery = window.matchMedia('(prefers-color-scheme: dark)')
const prefersDark = ref(themeQuery.matches)
function themeChanged() {
  prefersDark.value = themeQuery.matches
}
const collapsed = ref(false)
const archived = ref(false)
const showMenu = ref(false)
const menuArea = ref<HTMLElement>()
const transcript = ref<InstanceType<typeof Transcript>>()
const composer = ref<InstanceType<typeof Composer>>()
const dialog = ref<HTMLDialogElement>()
const panel = ref<'activity' | 'checks' | 'changes'>()
const agent = ref<Member>()
const viewedCheck = ref('')
const modal = ref<Modal>()
const point = ref<Message>()
const excerpt = ref('')
const submitting = ref(false)
const error = ref('')
const query = ref('')
const highlight = ref(0)
const searchInput = ref<HTMLInputElement>()
const hits = computed(() => searchLibrary(sorted.value, query.value))
const visible = computed(() => sorted.value.filter((c) => !!c.archived === archived.value))
const sheet = computed(() =>
  modal.value && ['chat', 'verdict', 'branch', 'settings'].includes(modal.value)
    ? (modal.value as Sheet)
    : undefined,
)
const bookmarks = computed(() => chat.value?.messages.filter((m) => m.bookmarked) || [])
const original = computed(() => chats.value.find((c) => c.id === chat.value?.origin?.id))
const attending = computed(() => (agent.value ? council.activity[current.value]?.[agent.value] : undefined))
const rosterInView = computed(() => {
  const c = chat.value
  if (!c) return []
  return c.moderator && !c.members.includes(c.moderator) ? [...c.members, c.moderator] : c.members
})
const canReview = computed(() => {
  const c = chat.value
  return (
    !!c?.writer &&
    c.members.some((m) => m !== c.writer && !c.muted.includes(m)) &&
    c.messages.some((m) => m.from === c.writer && m.kind === 'answer')
  )
})
const canDiscuss = computed(() => {
  const c = chat.value
  if (!c?.independentId) return false
  return (
    new Set(
      c.messages
        .filter((m) => usableAnswer(m, c.independentId!) && isMember(m.from) && !c.muted.includes(m.from))
        .map((m) => m.from),
    ).size >= 2
  )
})
const needsSetup = computed(() => ready.value && !roster.some((m) => environment.value[m].available))
const verdictDone = computed(() => chat.value?.messages.some((m) => m.kind === 'verdict'))
const hasVoters = computed(() => {
  const c = chat.value
  return (
    !!c &&
    new Set(c.messages.filter((m) => usableAnswer(m, lastQuestion(c)?.id || '')).map((m) => m.from)).size >= 2
  )
})

function perform(action: Promise<unknown>) {
  void action.catch(warn)
}
function showChat(id = '', messageId?: string) {
  if (id && !chats.value.some((c) => c.id === id)) {
    warn('The original conversation is no longer in your library.')
    return
  }
  close()
  showMenu.value = false
  panel.value = undefined
  agent.value = undefined
  select(id)
  archived.value = !!chat.value?.archived
  if (messageId) void nextTick(() => transcript.value?.jump(messageId))
}
function goToMessage(id: string) {
  if (panel.value === 'changes' || window.innerWidth <= 1040) panel.value = undefined
  void nextTick(() => transcript.value?.jump(id))
}
function openApproval(member: Member) {
  agent.value = member
  panel.value = 'activity'
}

function clearQuote(c: Chat) {
  delete c.draftQuote
  perform(save(c))
}

function setGeminiYolo(enabled: boolean) {
  settings.geminiYolo = enabled
  perform(saveSettings())
}

function showMember(id: Member) {
  panel.value = panel.value === 'activity' && agent.value === id ? undefined : 'activity'
  agent.value = id
}
function showChecks(id = '') {
  viewedCheck.value = id
  panel.value = panel.value === 'checks' && !id ? undefined : 'checks'
}
function titleStatus(id: Member) {
  const activity = chat.value && council.task(chat.value, id)
  if (activity?.permission) return 'Needs attention'
  if (activity) return activity.status
  if (chat.value?.muted.includes(id)) return 'Muted'
  if (!environment.value[id]?.available) return 'CLI unavailable'
  if (chat.value?.writer) return chat.value.writer === id ? 'Writer' : 'Reviewer'
  return ''
}
function toggleMute(id: Member) {
  const c = chat.value
  if (!c) return
  if (c.muted.includes(id)) c.muted = c.muted.filter((m) => m !== id)
  else {
    council.stop(c, id)
    c.muted.push(id)
  }
  perform(save(c))
}
function clearSession(id: Member) {
  const c = chat.value
  if (!c || busy.value) return
  delete c.sessions[id]
  delete council.activity[c.id]?.[id]
  perform(save(c))
  warn('The next turn will start a new session with this chat’s history.')
}

function close() {
  if (dialog.value?.open) dialog.value.close()
  modal.value = undefined
  point.value = undefined
  error.value = ''
}
function open(mode: Modal, message?: Message, text = '') {
  showMenu.value = false
  error.value = ''
  point.value = message
  excerpt.value = text || ''
  modal.value = mode
  if (mode === 'search') {
    query.value = ''
    highlight.value = 0
  }
  if (mode === 'environment') perform(refresh())
  void nextTick(() => {
    if (!dialog.value?.open) dialog.value?.showModal()
    const input = dialog.value?.querySelector<HTMLInputElement>(
      '[data-focus],[autofocus],input[type="search"],input[type="text"]',
    )
    input?.focus()
    if (mode === 'rename' || mode === 'branch') input?.select()
  })
}
async function attempt(job: () => Promise<void>) {
  if (submitting.value) return
  submitting.value = true
  error.value = ''
  try {
    await job()
  } catch (e) {
    if (modal.value) error.value = e instanceof Error ? e.message : String(e)
    else warn(e)
  } finally {
    submitting.value = false
  }
}

function applySheet(options: ChatOptions, question: string) {
  void attempt(async () => {
    const kind = sheet.value
    const source = chat.value
    options.folder = await native.validateFolder(options.folder)
    if (!kind || kind !== sheet.value) return
    if (kind === 'settings' && source) {
      if (busy.value) throw new Error('Stop the active round before changing its settings.')
      if (source.folder !== options.folder || source.lean !== options.lean || source.effort !== options.effort)
        source.sessions = {}
      Object.assign(source, options)
      await save(source)
      close()
      return
    }
    const fresh =
      kind === 'branch' && source && point.value ? branch(source, point.value, options) : createChat(options)
    const row = await add(fresh)
    showChat(row.id)
    Object.assign(settings, {
      lastFolder: row.folder,
      lastMembers: row.members.slice(),
      lean: row.lean,
      effort: row.effort,
      budget: row.budget,
    })
    perform(saveSettings())
    if (kind === 'verdict') perform(council.verdict(row, question))
    else
      void nextTick(() => {
        transcript.value?.bottom()
        composer.value?.focus()
      })
  })
}

function applyAction(selection: Selection) {
  void attempt(async () => {
    const c = chat.value
    const kind = modal.value
    const source = point.value
    if (kind === 'quit') {
      await retry()
      await finish()
      return
    }
    if (!c) return
    if (kind === 'rename') {
      c.title = selection.title
      await save(c)
    }
    if (kind === 'delete') {
      await remove(c)
      showChat()
      return
    }
    if (kind === 'decision') {
      await putDecision(selection.decision)
      warn('Saved to project decisions.')
    }
    if (kind === 'redo') {
      const copy = await add(redoVerdict(c, selection.member))
      showChat(copy.id)
      perform(council.verdict(copy))
      return
    }
    if (kind === 'summary' || kind === 'challenge' || kind === 'check' || kind === 'revision') {
      const job = {
        kind,
        source,
        feedback: selection.feedback,
        quote: kind === 'check' ? excerpt.value || source?.text : undefined,
        checkMode: kind === 'check' ? selection.mode : undefined,
      } as const
      panel.value = undefined
      perform(council.special(c, [selection.member], job))
    }
    close()
  })
}
function insertDecision(d: Decision) {
  close()
  panel.value = undefined
  const block = ['Project decision — ' + d.title, d.rationale, d.objections && 'Objections — ' + d.objections]
    .filter(Boolean)
    .join('\n')
  void nextTick(() => composer.value?.insert(block + '\n'))
}
function doAction(action: TranscriptAction) {
  const c = chat.value
  if (!c) return
  const m = action.message
  const text = action.text || m.text
  switch (action.type) {
    case 'quote':
      c.draftQuote = { messageId: m.id, text }
      perform(save(c))
      composer.value?.focus()
      return
    case 'reply':
      composer.value?.insert('@' + m.from + ' ')
      return
    case 'inspect':
      showChecks(m.id)
      return
    case 'revision':
      open('revision', m)
      return
    case 'branch':
      open('branch', m)
      return
    case 'check':
      open('check', m, text)
      return
    case 'decision':
      open('decision', m, text)
      return
    case 'bookmark':
      m.bookmarked = !m.bookmarked
      perform(save(c))
      return
    case 'copy':
      perform(navigator.clipboard.writeText(text).then(() => warn('Copied.')))
      return
    case 'open-link':
      perform(native.open(text))
      return
    case 'reveal':
      perform(native.reveal(c.folder, text))
      return
    case 'retry':
      perform(council.retry(c, m))
      return
  }
}
function composeAction(kind: 'summary' | 'challenge' | 'review' | 'discuss' | 'settings' | 'stop') {
  const c = chat.value
  if (!c) return
  if (kind === 'stop') return council.stop(c)
  if (kind === 'discuss') return perform(council.discuss(c))
  if (kind === 'review') {
    const source = c.messages.findLast((m) => m.kind === 'answer' && m.from === c.writer)
    return perform(
      council.special(
        c,
        c.members.filter((m) => m !== c.writer),
        { kind: 'review', source },
      ),
    )
  }
  open(kind)
}
function send(separate: boolean) {
  const c = chat.value
  if (!c || busy.value) return
  perform(council.send(c, separate))
  void nextTick(() => transcript.value?.bottom())
}
function exportFile(format: 'md' | 'html') {
  const c = chat.value
  showMenu.value = false
  if (!c) return
  perform(
    native.export(c.title, exportText(c, format === 'html'), format).then((saved) => {
      if (saved) warn('Conversation exported.')
    }),
  )
}
function archive() {
  const c = chat.value
  if (!c) return
  c.archived = !c.archived
  perform(save(c))
  showChat()
}
function switchTheme() {
  setTheme(settings.theme === 'dark' ? 'light' : settings.theme === 'light' ? 'system' : 'dark')
}
function searchKeys(event: KeyboardEvent) {
  if (event.isComposing) return
  if (event.key === 'Enter') {
    const hit = hits.value[highlight.value]
    if (hit) showChat(hit.chat.id, hit.message?.id)
    event.preventDefault()
  } else if (event.key === 'ArrowUp' || event.key === 'ArrowDown') {
    event.preventDefault()
    highlight.value = Math.max(
      0,
      Math.min(hits.value.length - 1, highlight.value + (event.key === 'ArrowUp' ? -1 : 1)),
    )
    document.getElementById('hit-' + highlight.value)?.scrollIntoView({ block: 'nearest' })
  }
}
function globalKey(event: KeyboardEvent) {
  if (event.defaultPrevented || event.isComposing || modal.value || !ready.value) return
  if (event.key === 'Escape') {
    if (showMenu.value) showMenu.value = false
    else panel.value = undefined
    return
  }
  if (!event.ctrlKey && !event.metaKey) return
  const key = event.key.toLowerCase()
  if (key === 'n') open(event.shiftKey ? 'verdict' : 'chat')
  else if (key === 'f' || (key === 'k' && !event.shiftKey)) open('search')
  else if (key === 'b') collapsed.value = !collapsed.value
  else if (key === ',') open('environment')
  else if (key === 'k' && chat.value) showChecks()
  else if (key === 'd' && event.shiftKey && chat.value?.mode === 'chat') open('decisions')
  else if (key === 'e' && chat.value) exportFile('md')
  else return
  event.preventDefault()
}
function dismissMenu(e: MouseEvent) {
  if (!menuArea.value?.contains(e.target as Node)) showMenu.value = false
}
let unlisten: (() => void) | undefined
onMounted(async () => {
  themeQuery.addEventListener('change', themeChanged)
  document.addEventListener('keydown', globalKey)
  document.addEventListener('pointerdown', dismissMenu)
  await load()
  try {
    unlisten = await getCurrentWindow().onCloseRequested(async (event) => {
      event.preventDefault()
      if (Object.keys(council.rounds).length || saveError.value) open('quit')
      else perform(finish())
    })
  } catch (e) {
    warn(e)
  }
})
onBeforeUnmount(() => {
  unlisten?.()
  themeQuery.removeEventListener('change', themeChanged)
  document.removeEventListener('keydown', globalKey)
  document.removeEventListener('pointerdown', dismissMenu)
})
watchEffect(() => {
  const mode = settings.theme === 'system' ? (prefersDark.value ? 'dark' : 'light') : settings.theme
  document.documentElement.dataset.theme = mode
  if (ready.value) perform(native.theme(mode))
})
watch(query, () => (highlight.value = 0))
</script>

<template>
  <div v-if="!ready" class="startup" role="status">
    <template v-if="bootError">
      <CircleAlert :size="24" />
      <h2>Couldn’t open your chats</h2>
      <p class="muted">{{ bootError }}</p>
      <button class="secondary" @click="load">Try again</button>
    </template>
    <span v-else class="muted">Opening your chats…</span>
  </div>
  <div v-else class="workspace">
    <aside v-show="!collapsed" class="sidebar" aria-label="Library">
      <div class="branding">
        <button aria-label="Council home" @click="showChat()">
          <img class="brand-dark" src="/brand/council-dark.svg" alt="Council" />
          <img class="brand-light" src="/brand/council-light.svg" alt="Council" />
        </button>
        <button class="icon" aria-label="Hide sidebar" title="Hide sidebar (Ctrl+B)" @click="collapsed = true">
          <PanelLeft :size="17" />
        </button>
      </div>
      <div class="sidebar-header">
        <button v-if="archived" aria-label="Back to chats" class="icon" @click="archived = false">
          <ChevronLeft :size="17" />
        </button>
        <h3>{{ archived ? 'Archived' : 'Chats' }}</h3>
        <button
          class="icon"
          title="Search chats and messages (Ctrl+F)"
          aria-label="Search chats and messages"
          @click="open('search')"
        >
          <Search :size="16" />
        </button>
        <button
          class="icon"
          title="Ask for a verdict (Ctrl+Shift+N)"
          aria-label="Ask for a verdict"
          @click="open('verdict')"
        >
          <MessageSquareText :size="16" />
        </button>
        <button class="icon" title="New chat (Ctrl+N)" aria-label="New chat" @click="open('chat')">
          <SquarePen :size="16" />
        </button>
      </div>
      <nav class="chat-list" aria-label="Chat history">
        <button
          v-for="row in visible"
          :key="row.id"
          class="nav-row"
          :title="row.title"
          :aria-current="row.id === current ? 'page' : undefined"
          @click="showChat(row.id)"
        >
          <component
            :is="row.mode === 'verdict' ? MessageSquareText : row.origin ? GitBranch : MessagesSquare"
            :size="17"
          />
          <span class="ellipsis">{{ row.title }}</span>
          <Bell
            v-if="Object.values(council.rounds[row.id]?.tasks || {}).some((task) => task?.permission)"
            class="waiting-bell"
            :size="14"
            aria-label="Permission needed"
          />
          <span v-else-if="row.unread" class="count">{{ row.unread }}</span>
          <span v-else-if="council.busy(row)" class="live" aria-label="Running"></span>
        </button>
        <p v-if="!visible.length" class="list-note">
          {{ archived ? 'No archived chats' : 'New conversations will appear here.' }}
        </p>
        <button
          v-if="!archived && chats.some((c) => c.archived)"
          class="nav-row archive"
          @click="archived = true"
        >
          <Archive :size="15" />Archived chats
        </button>
      </nav>
      <div v-if="chat" class="lower-sidebar">
        <div class="sidebar-header"><h3>Members</h3></div>
        <div
          v-for="id in rosterInView"
          :key="id"
          class="member-wrap"
          :class="{ silenced: chat.muted.includes(id) }"
        >
          <button
            class="nav-row member"
            :title="members[id].label + ' · View activity'"
            :aria-pressed="panel === 'activity' && agent === id"
            @click="showMember(id)"
          >
            <span class="portrait"
              ><img class="avatar" :src="'/brand/' + id + '.png'" alt="" />
              <i
                v-if="council.task(chat, id)"
                class="live"
                :class="{ attention: council.task(chat, id)?.permission }"
              ></i>
            </span>
            <span class="member-name ellipsis"
              >{{ members[id].label }}
              <small v-if="titleStatus(id)" class="ellipsis">{{ titleStatus(id) }}</small>
              <small v-else-if="id === chat.moderator">Moderator</small>
            </span>
          </button>
          <button
            v-if="chat.mode === 'chat'"
            class="icon mute"
            :title="(chat.muted.includes(id) ? 'Unmute ' : 'Mute ') + members[id].label"
            :aria-label="(chat.muted.includes(id) ? 'Unmute ' : 'Mute ') + members[id].label"
            @click="toggleMute(id)"
          >
            <VolumeX :size="16" />
          </button>
        </div>
        <div class="sidebar-header bookmarks"><h3>Bookmarks</h3></div>
        <small v-if="!bookmarks.length" class="list-note">No bookmarks yet</small>
        <button
          v-for="m in bookmarks"
          :key="m.id"
          class="nav-row bookmark"
          :title="asText(m) + ' · ' + m.text.slice(0, 250)"
          @click="goToMessage(m.id)"
        >
          <Bookmark :size="14" /><span class="ellipsis">{{ m.text }}</span>
        </button>
      </div>
      <div class="sidebar-footer">
        <button
          class="icon"
          :aria-label="'Appearance · ' + settings.theme"
          :title="'Appearance · ' + settings.theme"
          @click="switchTheme"
        >
          <component
            :is="settings.theme === 'dark' ? Moon : settings.theme === 'light' ? Sun : Monitor"
            :size="16"
          />
        </button>
        <button class="subtle" @click="open('environment')" title="Environment (Ctrl+,)">
          <Settings2 :size="15" />Environment
        </button>
        <button
          class="icon"
          aria-label="Refresh member status"
          title="Refresh member status"
          @click="perform(refresh().then(() => warn('Member availability refreshed.')))"
        >
          <RefreshCw :size="15" />
        </button>
      </div>
    </aside>
    <main>
      <div v-if="saveError" class="banner save-warning" role="alert">
        <CircleAlert :size="18" /><span>{{ saveError }}</span
        ><button class="secondary" @click="perform(retry())">Retry save</button>
      </div>
      <template v-if="!chat">
        <div v-if="collapsed" class="collapsed-actions">
          <button
            class="icon"
            aria-label="Show sidebar"
            title="Show sidebar (Ctrl+B)"
            @click="collapsed = false"
          >
            <PanelLeft :size="18" />
          </button>
          <button
            class="icon"
            aria-label="Search chats and messages"
            title="Search (Ctrl+F)"
            @click="open('search')"
          >
            <Search :size="17" />
          </button>
        </div>
        <Welcome @create="open('chat')" @verdict="open('verdict')" />
        <button v-if="needsSetup" class="setup link" @click="open('environment')">
          Set up your members <ArrowUpRight :size="14" />
        </button>
      </template>
      <template v-else>
        <header class="chat-header">
          <div class="header-line">
            <button
              v-if="collapsed"
              class="icon"
              aria-label="Show sidebar"
              title="Show sidebar (Ctrl+B)"
              @click="collapsed = false"
            >
              <PanelLeft :size="18" />
            </button>
            <h1 class="ellipsis" :title="chat.title" @dblclick="open('rename')">{{ chat.title }}</h1>
            <button
              class="secondary cross"
              :aria-pressed="panel === 'checks'"
              title="Cross-checks (Ctrl+Shift+K)"
              @click="showChecks()"
            >
              <PanelRight :size="16" />Cross-check
            </button>
            <div class="more" ref="menuArea">
              <button
                class="icon"
                aria-label="Chat options"
                :aria-expanded="showMenu"
                @click="showMenu = !showMenu"
              >
                <Ellipsis :size="19" />
              </button>
              <div v-if="showMenu" class="menu">
                <button @click="open('rename')"><Pencil />Rename</button>
                <button v-if="chat.mode === 'chat'" :disabled="busy" @click="open('settings')">
                  <Settings2 />Chat settings
                </button>
                <button @click="open('environment')"><Terminal />Environment</button>
                <hr />
                <button @click="exportFile('md')"><FileDown />Export Markdown</button>
                <button @click="exportFile('html')"><FileText />Export HTML</button>
                <hr />
                <button @click="archive()" :disabled="busy">
                  <component :is="chat.archived ? ArchiveRestore : Archive" />{{
                    chat.archived ? 'Restore' : 'Archive'
                  }}
                </button>
                <button :disabled="busy" class="danger" @click="open('delete')"><Trash2 />Delete chat…</button>
              </div>
            </div>
          </div>
          <button
            v-if="chat.origin"
            class="link origin"
            :disabled="!original"
            @click="showChat(chat.origin.id, chat.origin.messageId)"
          >
            <GitBranch :size="14" /><span class="ellipsis"
              >From {{ original?.title || chat.origin.title }}</span
            >
          </button>
          <div class="header-line tabs">
            <template
              v-if="
                chat.mode === 'chat' || chat.messages.some((m) => m.kind === 'check' || m.kind === 'revision')
              "
            >
              <button class="subtle" :aria-pressed="panel !== 'changes'" @click="panel = undefined">
                {{ chat.mode === 'chat' ? 'Conversation' : 'Verdict' }}
              </button>
              <button class="subtle" :aria-pressed="panel === 'changes'" @click="panel = 'changes'">
                What changed
              </button>
            </template>
            <span v-else class="eyebrow"
              ><MessageSquareText :size="16" />Verdict · {{ chat.rounds || 1 }}
              {{ chat.rounds === 1 ? 'round' : 'rounds' }}{{ chat.anonymous ? ' · Anonymous' : '' }}</span
            >
            <div class="space"></div>
            <button class="icon" aria-label="Member usage" title="Member usage" @click="open('usage')">
              <ChartNoAxesColumn :size="18" />
            </button>
            <button
              v-if="chat.mode === 'chat'"
              class="icon"
              aria-label="Project decisions"
              title="Project decisions (Ctrl+Shift+D)"
              @click="open('decisions')"
            >
              <BookMarked :size="17" />
            </button>
            <button v-if="busy" class="subtle stop" @click="council.stop(chat)">
              <Square :size="10" fill="currentColor" />Stop
            </button>
            <template v-else-if="chat.mode === 'verdict' && hasVoters">
              <button v-if="verdictDone" class="secondary" @click="open('redo')">Redo verdict</button>
              <button v-else class="secondary" @click="perform(council.verdict(chat))">Run moderator</button>
            </template>
          </div>
        </header>
        <div v-if="attention[0]" class="banner" role="status">
          <Bell :size="17" />
          <span v-if="attention.length === 1" class="ellipsis"
            >{{ members[attention[0].member].label }} is waiting for you</span
          >
          <template v-else>
            <span>{{ attention.length }} members need approval</span>
            <div class="approval-list">
              <button
                v-for="task in attention"
                :key="task!.id"
                :aria-label="'Review ' + members[task!.member].label + ' request'"
                :aria-pressed="panel === 'activity' && agent === task!.member"
                :title="members[task!.member].label"
                @click="openApproval(task!.member)"
              >
                <img class="avatar" :src="'/brand/' + task!.member + '.png'" alt="" />
              </button>
            </div>
          </template>
          <button
            class="secondary"
            @click="openApproval(attention[0].member)"
          >
            Review request
          </button>
        </div>
        <div class="content">
          <section v-show="panel !== 'changes'" class="thread">
            <div v-if="!chat.messages.length && !busy" class="unstarted">
              <div class="stack">
                <img
                  v-for="id in chat.members"
                  :key="id"
                  :src="'/brand/' + id + '.png'"
                  class="avatar"
                  alt=""
                />
              </div>
              <h2>Ask the council</h2>
              <p v-if="chat.members.length > 1">
                Message everyone or type <strong>@</strong> to choose who replies.
              </p>
              <p v-else>Send your first message to {{ members[chat.members[0]].label }}.</p>
              <small class="ellipsis" :title="chat.folder">{{ chat.folder }}</small>
            </div>
            <Transcript ref="transcript" :chat :busy @action="doAction" />
            <div v-if="active.length" class="run-line" aria-label="Active members">
              <button
                v-for="task in active"
                :key="task!.id"
                :title="task!.status"
                @click="showMember(task!.member)"
              >
                <i class="live"></i><b>{{ members[task!.member].label }}</b
                ><span class="ellipsis">{{ task!.status }}</span>
              </button>
            </div>
            <Composer
              v-if="chat.mode === 'chat'"
              :key="chat.id"
              ref="composer"
              :chat
              :busy
              :allow-discuss="canDiscuss"
              :allow-review="canReview"
              @draft="draft(chat, $event)"
              @clear-quote="clearQuote(chat)"
              @send="send"
              @action="composeAction"
            />
          </section>
          <SidePanel
            v-if="panel"
            :chat
            :panel
            :member="agent"
            :activity="attending"
            :busy
            :selected="viewedCheck"
            @close="panel = undefined"
            @jump="goToMessage"
            @revise="open('revision', $event)"
            @check="open('check', $event)"
            @mute="toggleMute"
            @stop="council.stop(chat, $event)"
            @decision="open('decision', $event)"
            @permit="(task, id) => perform(council.decide(task, id))"
            @reset="clearSession"
          />
        </div>
      </template>
      <div v-if="notice" class="toast" role="status">
        <span>{{ notice }}</span
        ><button class="icon" aria-label="Dismiss" @click="notice = ''"><X :size="15" /></button>
      </div>
    </main>
  </div>

  <dialog
    ref="dialog"
    class="dialog"
    :aria-labelledby="modal === 'search' ? 'search-title' : sheet ? 'chat-sheet-title' : 'action-title'"
    @cancel.prevent="close"
  >
    <p v-if="error" class="error-note" role="alert">{{ error }}</p>
    <template v-if="modal === 'search'">
      <div class="search-bar">
        <Search :size="19" /><label id="search-title" for="search-field" class="visually-hidden"
          >Search chats and messages</label
        >
        <input
          id="search-field"
          ref="searchInput"
          type="search"
          autocomplete="off"
          placeholder="Search chats and messages…"
          v-model="query"
          @keydown="searchKeys"
        />
        <button class="icon" aria-label="Close search" @click="close"><X :size="17" /></button>
      </div>
      <div class="results">
        <p v-if="!hits.length" class="list-note">{{ query ? 'No results found.' : 'No chats yet.' }}</p>
        <button
          v-for="(hit, i) in hits"
          :id="'hit-' + i"
          :key="hit.chat.id + (hit.message?.id || '')"
          class="search-hit"
          :class="{ highlight: i === highlight }"
          @pointermove="highlight = i"
          @click="showChat(hit.chat.id, hit.message?.id)"
        >
          <component :is="hit.message ? MessageSquareText : MessagesSquare" :size="17" />
          <span class="ellipsis"
            ><b>{{ hit.chat.title }}</b
            >{{ hit.message ? ' · ' + asText(hit.message) : ''
            }}<small class="ellipsis">{{ hit.snippet }}</small></span
          >
        </button>
      </div>
    </template>
    <ChatSheet
      v-else-if="sheet"
      :key="sheet"
      :mode="sheet"
      :settings
      :environment
      :source="chat"
      :point
      :pick-folder="native.folder"
      @submit="applySheet"
      @close="close"
    />
    <ActionSheet
      v-else-if="modal"
      :key="modal"
      :mode="modal as ActionMode"
      :chat
      :target="point"
      :excerpt
      :decisions="projectDecisions"
      :settings
      :environment
      :submitting
      @close="close"
      @submit="applyAction"
      @insert="insertDecision"
      @forget="perform(removeDecision($event))"
      @jump="showChat"
      @refresh="perform(refresh())"
      @theme="setTheme"
      @yolo="setGeminiYolo"
      @link="perform(native.open($event))"
    />
  </dialog>
</template>

<style scoped>
.workspace {
  display: flex;
  gap: 8px;
  height: 100%;
  padding: 8px;
}
.startup {
  height: 100%;
  display: flex;
  flex-direction: column;
  gap: 14px;
  align-items: center;
  justify-content: center;
  text-align: center;
}
.startup p {
  user-select: text;
  max-width: 560px;
}
.sidebar {
  width: clamp(233px, 20vw, 286px);
  display: flex;
  flex-direction: column;
  min-height: 0;
  flex: none;
}
.branding,
.sidebar-header,
.sidebar-footer,
.header-line,
.member-wrap,
.banner,
.search-bar,
.search-hit {
  display: flex;
  align-items: center;
}
.branding {
  justify-content: space-between;
  padding: 15px 5px 13px 12px;
}
.branding img {
  width: 110px;
}
.sidebar-header {
  padding: 4px 4px 4px 12px;
  min-height: 36px;
  color: var(--muted);
}
.sidebar-header h3 {
  font-size: 13px;
  font-weight: 650;
  margin-right: auto;
}
.chat-list {
  flex: 1;
  min-height: 70px;
  overflow: auto;
  padding: 0 6px 4px 0;
}
.nav-row {
  display: flex;
  gap: 10px;
  align-items: center;
  width: 100%;
  padding: 10px 11px;
  font-size: 14px;
  color: var(--muted);
  font-weight: 550;
  min-height: 36px;
  margin: 2px 0;
  text-align: left;
}
.nav-row:hover,
.nav-row[aria-current],
.member-wrap:hover,
.member-wrap:has([aria-pressed='true']) {
  background: var(--hover);
  color: var(--text);
}
.nav-row[aria-current] {
  font-weight: 650;
}
.nav-row[aria-current] > svg,
.bookmark > svg {
  color: var(--accent);
}
.count,
.live {
  flex-shrink: 0;
  border-radius: 50px;
  background: var(--accent);
  color: var(--accent-ink);
  margin-left: auto;
}
.count {
  padding: 2px 6px;
  min-width: 17px;
  text-align: center;
  font-weight: 700;
  font-size: 11px;
}
.live {
  width: 6px;
  height: 6px;
  display: inline-block;
}
.live.attention {
  background: var(--gold);
}
.waiting-bell {
  color: var(--gold) !important;
  margin-left: auto;
}
.list-note {
  display: block;
  color: var(--muted);
  font-size: 12.5px;
  line-height: 1.5;
  margin: 3px 12px 14px;
}
.archive {
  font-size: 13px;
}
.lower-sidebar {
  overflow: auto;
  min-height: 0;
  max-height: 51%;
  padding: 5px 6px 3px 0;
}
.member-wrap {
  position: relative;
  border-radius: 8px;
}
.member {
  padding: 8px 32px 8px 11px;
  min-height: 41px;
  color: var(--text);
  margin: 0;
}
.member:hover {
  background: transparent;
}
.portrait {
  position: relative;
  flex: none;
}
.portrait i {
  position: absolute;
  right: -2px;
  bottom: -1px;
  border: 2px solid var(--bg);
  height: 10px;
  width: 10px;
}
.member-name {
  font-weight: 620;
  font-size: 13.5px;
}
.member-name small {
  display: block;
  color: var(--muted);
  margin-top: 2px;
  font-size: 11px;
  font-weight: 500;
}
.mute {
  position: absolute;
  right: 4px;
  opacity: 0;
}
.member-wrap:hover .mute,
.member-wrap:focus-within .mute,
.silenced .mute {
  opacity: 1;
}
.silenced .member {
  opacity: 0.57;
}
.bookmarks {
  margin-top: 8px;
}
.bookmark {
  min-height: 30px;
  padding-block: 7px;
  font-size: 13px;
}
.sidebar-footer {
  justify-content: space-between;
  padding: 7px 6px 1px 4px;
}
.sidebar-footer .subtle {
  font-size: 12px;
}
main {
  background: var(--surface);
  position: relative;
  border-radius: 16px;
  border: 1px solid var(--border);
  border-top-color: color-mix(in srgb, var(--line) 85%, var(--text) 15%);
  overflow: hidden;
  display: flex;
  flex-direction: column;
  flex: 1;
  min-width: 0;
}
.collapsed-actions {
  position: absolute;
  z-index: 2;
  left: 18px;
  top: 20px;
}
.setup {
  position: absolute;
  top: 22px;
  right: 24px;
}
.chat-header {
  padding: 17px 18px 11px 26px;
}
.header-line {
  gap: 8px;
}
.header-line h1 {
  margin-right: auto;
  user-select: text;
}
.header-line .cross {
  font-size: 12.5px;
  padding-inline: 12px;
}
.header-line .cross[aria-pressed='true'] {
  border-color: var(--accent);
}
.origin {
  margin-top: 8px;
  max-width: 100%;
  font-size: 12px;
}
.more {
  position: relative;
}
.more .menu {
  right: 0;
  top: calc(100% + 5px);
}
.danger {
  color: var(--danger);
}
.tabs {
  margin-top: 12px;
  gap: 4px;
}
.tabs .subtle {
  font-size: 13px;
  border-radius: 22px;
  min-height: 31px;
  padding: 6px 12px;
}
.tabs .subtle[aria-pressed='true'] {
  color: var(--text);
  background: var(--card);
  border-color: var(--line);
}
.space {
  flex: 1;
}
.tabs .stop {
  padding-inline: 8px;
}
.banner {
  gap: 12px;
  padding: 9px 14px;
  margin: 6px 16px;
  border-radius: 10px;
  border: 1px solid color-mix(in srgb, var(--gold) 43%, transparent);
  background: color-mix(in srgb, var(--gold) 10%, transparent);
  font-size: 13px;
  font-weight: 550;
}
.banner > svg {
  flex: none;
  color: var(--gold);
}
.approval-list {
  display: flex;
  gap: 5px;
}
.approval-list button {
  border-radius: 50%;
  padding: 2px;
  border: 1px solid transparent;
}
.approval-list button:hover,
.approval-list button[aria-pressed='true'] {
  border-color: var(--gold);
}
.approval-list .avatar {
  width: 20px;
  height: 20px;
}
.banner .secondary {
  font-size: 12px;
  min-height: 27px;
  padding: 4px 10px;
  margin-left: auto;
}
.save-warning {
  color: var(--danger);
  overflow-wrap: anywhere;
  user-select: text;
}
.content,
.thread {
  display: flex;
  flex: 1;
  min-height: 0;
  min-width: 0;
  position: relative;
}
.thread {
  flex-direction: column;
}
.unstarted {
  position: absolute;
  inset: 0 5% 15%;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 10px;
  text-align: center;
  pointer-events: none;
}
.unstarted h2 {
  font-weight: 650;
}
.unstarted p,
.unstarted small {
  color: var(--muted);
  max-width: 95%;
}
.unstarted strong {
  color: var(--accent);
}
.stack {
  display: flex;
  justify-content: center;
  margin-bottom: 8px;
}
.stack .avatar {
  width: 38px;
  height: 38px;
  border: 2px solid var(--panel);
  margin-left: -6px;
}
.stack .avatar:first-child {
  margin: 0;
}
.run-line {
  display: flex;
  flex-wrap: wrap;
  gap: 5px 12px;
  align-items: center;
  justify-content: center;
  padding: 6px 16px;
  color: var(--muted);
  font-size: 11px;
}
.run-line button {
  display: flex;
  gap: 5px;
  align-items: center;
  max-width: 240px;
  padding: 3px;
}
.run-line b {
  flex-shrink: 0;
  color: var(--text);
}
.run-line button:hover {
  background: var(--hover);
}
.toast {
  position: absolute;
  z-index: 15;
  top: 14px;
  left: 50%;
  transform: translateX(-50%);
  display: flex;
  align-items: center;
  gap: 8px;
  max-width: min(490px, 88%);
  background: var(--card);
  border: 1px solid var(--line);
  border-radius: 12px;
  padding: 7px 7px 7px 16px;
  box-shadow: var(--shadow);
  font-size: 13px;
  overflow-wrap: anywhere;
  user-select: text;
}
.search-bar {
  padding: 16px 19px;
  gap: 7px;
  border-bottom: 1px solid var(--border);
  color: var(--muted);
}
.search-bar input {
  font-size: 16px;
  flex: 1;
  background: transparent;
  color: var(--text);
  border: none;
  outline: none;
}
.visually-hidden {
  position: absolute;
  width: 1px;
  height: 1px;
  overflow: hidden;
  clip-path: inset(50%);
}
.results {
  max-height: 60dvh;
  overflow: auto;
  padding: 10px;
}
.search-hit {
  width: 100%;
  gap: 13px;
  padding: 12px 14px;
  text-align: left;
}
.search-hit.highlight {
  background: var(--hover);
}
.search-hit svg,
.search-hit small {
  color: var(--muted);
}
.search-hit.highlight svg {
  color: var(--accent);
}
.search-hit small {
  display: block;
  margin-top: 4px;
  font-size: 13px;
}
@media (max-height: 660px) {
  .branding {
    padding-block: 6px;
  }
  .chat-header {
    padding-block: 10px 6px;
  }
  .tabs {
    margin-top: 6px;
  }
  .member {
    min-height: 34px;
    padding-block: 5px;
  }
  .sidebar-header {
    min-height: 27px;
  }
  .lower-sidebar {
    max-height: 50%;
  }
}
@media (max-width: 960px) {
  .sidebar {
    width: 218px;
  }
  .workspace {
    gap: 5px;
    padding: 5px;
  }
  .chat-header {
    padding-inline: 20px 10px;
  }
  .header-line h1 {
    font-size: 22px;
  }
  .header-line .cross {
    padding-inline: 9px;
  }
  .member-name {
    font-size: 12.5px;
  }
  .tabs .subtle {
    padding-inline: 9px;
  }
}
</style>
