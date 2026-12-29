import { ref, reactive, computed, nextTick } from 'vue'
import { getCurrentWindow } from '@tauri-apps/api/window'
import { Council } from './council'
import { native, transport } from './native'
import {
  defaultSettings,
  isMember,
  members,
  roster,
  type Chat,
  type Decision,
  type Environment,
  type Message,
  type Settings,
} from './types'

export function createLibrary() {
  const chats = ref<Chat[]>([])
  const decisions = ref<Decision[]>([])
  const settings = reactive(defaultSettings())
  const environment = ref<Environment>(
    Object.fromEntries(roster.map((id) => [id, { available: false, detail: 'Checking…' }])) as Environment,
  )
  const current = ref('')
  const chat = computed(() => chats.value.find((c) => c.id === current.value))
  const sorted = computed(() => chats.value.slice().sort((a, b) => b.updated - a.updated))
  const bootError = ref('')
  const ready = ref(false)
  const notice = ref('')
  const saveError = ref('')
  const unsaved = new Map<string, () => Promise<void>>()
  let dismiss: ReturnType<typeof setTimeout>
  function warn(text: unknown) {
    notice.value = text instanceof Error ? text.message : String(text)
    clearTimeout(dismiss)
    dismiss = setTimeout(() => (notice.value = ''), 6500)
  }

  // Async IPC commands can finish out of order. Chain mutations so a delayed
  // draft cannot replace a saved answer or recreate a deleted conversation.
  let writes: Promise<void> = Promise.resolve()
  function queue(key: string, operation: () => Promise<void>, mode: 'edit' | 'once' | 'retry' = 'edit') {
    const result = writes.then(async () => {
      // A queued deletion or a newer edit may have superseded this retry.
      if (mode === 'retry' && unsaved.get(key) !== operation) return
      try {
        await operation()
        unsaved.delete(key)
        if (!unsaved.size) saveError.value = ''
      } catch (e) {
        // Only retry edits already reflected in the UI. New chats, deletions
        // and decisions take effect only once their writes have succeeded.
        if (mode !== 'once') {
          unsaved.set(key, operation)
          saveError.value = 'Couldn’t save changes. ' + String(e)
        }
        throw e
      }
    })
    // Keep the chain alive while propagating the error to the caller.
    writes = result.catch(() => {})
    return result
  }
  function save(c: Chat, m?: Message) {
    if (m && c.id !== current.value && isMember(m.from) && m.kind !== 'quiet') c.unread = (c.unread || 0) + 1
    return queue('chat:' + c.id, () => native.put('chat', c))
  }
  const council = new Council(transport, { changed: save, yolo: () => settings.geminiYolo, warn })
  const busy = computed(() => !!chat.value && council.busy(chat.value))
  const enabled = computed(() => chat.value?.members.filter((m) => !chat.value?.muted.includes(m)) || [])
  const active = computed(() => Object.values(council.rounds[current.value]?.tasks || {}))
  const attention = computed(() => active.value.filter((a) => a?.permission))
  const projectDecisions = computed(() =>
    decisions.value.filter((d) => chat.value && d.folder.toLowerCase() === chat.value.folder.toLowerCase()),
  )

  function saveSettings() {
    return queue('settings', () => native.put('settings', settings))
  }
  async function refresh() {
    environment.value = await native.environment()
  }
  async function load() {
    bootError.value = ''
    try {
      const data = await native.load()
      chats.value = data.chats
      decisions.value = data.decisions
      if (data.settings) Object.assign(settings, data.settings)
      ready.value = true
      await refresh()
    } catch (e) {
      if (ready.value) warn(e)
      else bootError.value = String(e)
    }
  }

  async function retry() {
    await writes
    for (const [key, fn] of Array.from(unsaved.entries())) await queue(key, fn, 'retry')
  }
  async function putDecision(d: Decision) {
    await queue('decision:' + d.id, () => native.put('decision', d), 'once')
    decisions.value = [d, ...decisions.value.filter((item) => item.id !== d.id)]
  }
  async function removeDecision(d: Decision) {
    await queue('decision:' + d.id, () => native.remove('decision', d.id), 'once')
    decisions.value = decisions.value.filter((item) => item.id !== d.id)
  }
  const drafts = new Map<string, ReturnType<typeof setTimeout>>()
  function draft(c: Chat, text: string) {
    c.draft = text
    clearTimeout(drafts.get(c.id))
    drafts.set(
      c.id,
      setTimeout(() => flushDraft(c), 450),
    )
  }
  function flushDraft(c: Chat) {
    if (!drafts.has(c.id)) return
    clearTimeout(drafts.get(c.id))
    drafts.delete(c.id)
    void save(c).catch(warn)
  }
  async function remove(c: Chat) {
    if (council.busy(c)) throw new Error('Stop the running members before deleting this chat.')
    flushDraft(c)
    await queue('chat:' + c.id, () => native.remove('chat', c.id), 'once')
    delete council.activity[c.id]
    chats.value = chats.value.filter((row) => row.id !== c.id)
    if (current.value === c.id) current.value = ''
  }
  async function add(c: Chat) {
    await queue('chat:' + c.id, () => native.put('chat', c), 'once')
    chats.value.unshift(c)
    current.value = c.id
    await nextTick()
    return chat.value!
  }
  function select(id: string) {
    if (chat.value) flushDraft(chat.value)
    current.value = id
    const row = chat.value
    if (row?.unread) {
      row.unread = 0
      void save(row).catch(warn)
    }
  }
  async function finish() {
    for (const c of chats.value) {
      if (council.busy(c)) council.stop(c)
      flushDraft(c)
    }
    await writes
    if (saveError.value) throw new Error(saveError.value)
    await getCurrentWindow().destroy()
  }
  function setTheme(theme: Settings['theme']) {
    settings.theme = theme
    void saveSettings().catch(warn)
  }
  return {
    chats,
    decisions,
    settings,
    environment,
    current,
    chat,
    sorted,
    bootError,
    ready,
    notice,
    saveError,
    warn,
    save,
    council,
    busy,
    enabled,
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
    flushDraft,
    remove,
    add,
    select,
    finish,
    setTheme,
  }
}

export function searchLibrary(chats: Chat[], raw: string) {
  const query = raw.trim().toLowerCase()
  const hits: { chat: Chat; message?: Message; snippet: string }[] = []
  for (const chat of chats) {
    if (!query || chat.title.toLowerCase().includes(query)) {
      hits.push({ chat, snippet: chat.folder })
      if (hits.length >= 100) return hits
    }
    if (query)
      for (let i = chat.messages.length - 1; i >= 0; i--) {
        const message = chat.messages[i]
        const pos = message.text.toLowerCase().indexOf(query)
        if (pos < 0) continue
        hits.push({
          chat,
          message,
          snippet:
            (pos > 40 ? '…' : '') + message.text.slice(Math.max(0, pos - 40), pos + 105).replace(/\s+/g, ' '),
        })
        if (hits.length >= 100) return hits
      }
  }
  return hits
}

export function asText(m: Message) {
  return m.from === 'user' ? 'You' : members[m.from].label
}
export function exportText(c: Chat, html: boolean) {
  const rows = c.messages.filter((m) => m.kind !== 'quiet')
  const escape = (s: string) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
  const label = (m: Message) => asText(m) + ' · ' + new Date(m.at).toLocaleString()
  if (!html)
    return (
      '# ' +
      c.title +
      '\n\n' +
      rows
        .map(
          (m) =>
            '## ' +
            label(m) +
            '\n\n' +
            (m.quote ? '> ' + m.quote.replaceAll('\n', '\n> ') + '\n\n' : '') +
            m.text,
        )
        .join('\n\n') +
      '\n'
    )
  const title = escape(c.title)
  return (
    '<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>' +
    title +
    '</title><style>body{max-width:780px;margin:auto;padding:32px 20px;background:#101011;color:#f5f5f6;font:16px/1.6 system-ui}article{border-radius:15px;margin:14px 0;background:#1b1b1d;padding:20px;white-space:pre-wrap;overflow-wrap:anywhere}article.user{background:#e5b900;color:#141414}header{font-weight:bold;font-size:14px;margin-bottom:10px}blockquote{border-left:2px solid;padding-left:18px;margin-left:0}</style><h1>' +
    title +
    '</h1>' +
    rows
      .map(
        (m) =>
          '<article class="' +
          (m.from === 'user' ? 'user' : 'reply') +
          '"><header>' +
          escape(label(m)) +
          '</header>' +
          (m.quote ? '<blockquote>' + escape(m.quote) + '</blockquote>' : '') +
          escape(m.text) +
          '</article>',
      )
      .join('') +
    '</html>'
  )
}
