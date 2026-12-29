import { beforeEach, describe, expect, it, vi } from 'vitest'
import { createLibrary, exportText, searchLibrary } from '../src/lib/library'
import { createChat, type Chat, type Message } from '../src/lib/types'

const calls = vi.hoisted(() => ({
  put: vi.fn(async (_kind: string, _row: unknown) => {}),
  remove: vi.fn(async (_kind: string, _id: string) => {}),
  destroy: vi.fn(async () => {}),
}))
vi.mock('../src/lib/native', () => ({ native: calls, transport: {} }))
vi.mock('@tauri-apps/api/window', () => ({ getCurrentWindow: () => ({ destroy: calls.destroy }) }))

function row() {
  return createChat({
    title: 'Pilot',
    folder: 'C:\\Projects\\Pilot',
    members: ['gemini'],
    mode: 'chat',
    lean: false,
    effort: 'high',
    budget: 2,
  })
}
const message: Message = { id: 'a', at: 1, from: 'gemini', kind: 'answer', text: 'The plan & report' }

describe('library writes', () => {
  beforeEach(() => vi.clearAllMocks())
  it('never replays an unsuccessful deletion after it was dismissed', async () => {
    const lib = createLibrary()
    const chat = await lib.add(row())
    calls.remove.mockRejectedValueOnce(new Error('busy'))
    await expect(lib.remove(chat)).rejects.toThrow('busy')
    expect(lib.chat.value?.id).toBe(chat.id)
    await lib.retry()
    await lib.finish()
    expect(calls.remove).toHaveBeenCalledTimes(1)
    expect(calls.destroy).toHaveBeenCalledOnce()
  })

  it('never adds failed chats or decisions on retry or quit', async () => {
    const lib = createLibrary()
    const chat = row()
    calls.put.mockRejectedValueOnce(new Error('no space'))
    await expect(lib.add(chat)).rejects.toThrow('no space')
    calls.put.mockRejectedValueOnce(new Error('busy'))
    await expect(
      lib.putDecision({
        id: 'd',
        title: 'Keep it',
        rationale: 'Ready',
        objections: '',
        at: 1,
        chatId: chat.id,
        messageId: 'a',
        folder: chat.folder,
      }),
    ).rejects.toThrow('busy')
    await lib.retry()
    await lib.finish()
    expect(calls.put).toHaveBeenCalledTimes(2)
    expect(lib.chats.value).toHaveLength(0)
    expect(lib.decisions.value).toHaveLength(0)
  })

  it('keeps a failed edit in memory, refuses to close and retries the newest draft', async () => {
    const lib = createLibrary()
    const chat = await lib.add(row())
    calls.put.mockRejectedValueOnce(new Error('full'))
    lib.draft(chat, 'keep my draft')
    await expect(lib.finish()).rejects.toThrow('full')
    expect(calls.destroy).not.toHaveBeenCalled()
    chat.draft = 'new text'
    const saved: string[] = []
    calls.put.mockImplementationOnce(async (_kind, value) => {
      saved.push((value as Chat).draft!)
    })
    await lib.retry()
    await lib.finish()
    expect(saved).toEqual(['new text'])
    expect(lib.saveError.value).toBe('')
    expect(calls.destroy).toHaveBeenCalledOnce()
  })

  it('flushes drafts before removing the chat and never writes it back', async () => {
    const lib = createLibrary()
    const chat = await lib.add(row())
    const order: string[] = []
    calls.put.mockImplementationOnce(async () => {
      await Promise.resolve()
      order.push('save')
    })
    calls.remove.mockImplementationOnce(async () => {
      order.push('remove')
    })
    lib.draft(chat, 'in progress')
    await lib.remove(chat)
    await lib.retry()
    await lib.finish()
    expect(order).toEqual(['save', 'remove'])
    expect(lib.current.value).toBe('')
    expect(lib.chats.value).toHaveLength(0)
  })

  it('does not restore a removed chat if a retry landed behind the deletion', async () => {
    const lib = createLibrary()
    const chat = await lib.add(row())
    calls.put.mockRejectedValueOnce(new Error('busy'))
    await expect(lib.save(chat)).rejects.toThrow('busy')
    expect(lib.saveError.value).toContain('busy')
    const deleting = lib.remove(chat)
    const retrying = lib.retry()
    await Promise.all([deleting, retrying])
    expect(lib.chat.value).toBeUndefined()
    expect(calls.put).toHaveBeenCalledTimes(2)
  })

  it('clears an unsaved edit when a later deletion succeeds', async () => {
    const lib = createLibrary()
    const chat = await lib.add(row())
    calls.put.mockRejectedValueOnce(new Error('busy'))
    await expect(lib.save(chat)).rejects.toThrow('busy')
    await lib.remove(chat)
    await lib.retry()
    await lib.finish()
    expect(calls.put).toHaveBeenCalledTimes(2)
    expect(lib.chat.value).toBeUndefined()
  })
})

describe('history tools', () => {
  it('limits combined title and message results, including a title on the boundary', () => {
    const chats = Array.from({ length: 100 }, row)
    chats[99]!.messages.push({ ...message, text: 'pilot' })
    expect(searchLibrary(chats, ' PILOT ')).toHaveLength(100)
    expect(searchLibrary(chats, '')).toHaveLength(100)
    expect(searchLibrary(chats.slice(-1), 'Pilot')[1]?.message?.id).toBe('a')
  })
  it('escapes rich content in a portable export and omits quiet replies', () => {
    const chat = row()
    chat.title = '<title>'
    chat.messages.push(
      { ...message, quote: '<img>\n&', text: '<script>unsafe()</script>' },
      { ...message, id: 'b', kind: 'quiet', text: 'Nothing to add' },
    )
    const exported = exportText(chat, true)
    expect(exported).toContain('&lt;title&gt;')
    expect(exported).toContain('&lt;img&gt;\n&amp;')
    expect(exported).toContain('&lt;script&gt;unsafe()&lt;/script&gt;')
    expect(exported).not.toMatch(/<script>|<img>|Nothing to add/)
    expect(exportText(chat, false)).toContain('> <img>\n> &')
    expect(exportText(chat, false)).not.toContain('Nothing to add')
  })
})
