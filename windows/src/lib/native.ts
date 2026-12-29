import { Channel, invoke } from '@tauri-apps/api/core'
import { getCurrentWindow } from '@tauri-apps/api/window'
import type { Chat, Decision, Environment, Progress, Reply, Settings, Turn } from './types'

export type Snapshot = { chats: Chat[]; decisions: Decision[]; settings: Settings | null }
export interface Transport {
  run(turn: Turn, progress: (event: Progress) => void): Promise<Reply>
  stop(id: string): Promise<void>
  decide(id: string, request: string, choice: string): Promise<void>
}

export const transport: Transport = {
  run(turn, progress) {
    const onEvent = new Channel<Progress>()
    onEvent.onmessage = progress
    return invoke('run_turn', { turn, onEvent })
  },
  stop: (id) => invoke('cancel_turn', { id }),
  decide: (id, request, choice) => invoke('decide', { id, request, choice }),
}

export const native = {
  load: () => invoke<Snapshot>('load_state'),
  environment: () => invoke<Environment>('environment'),
  put: (kind: 'chat' | 'decision' | 'settings', value: Chat | Decision | Settings) =>
    invoke<void>('save_record', { kind, value }),
  remove: (kind: 'chat' | 'decision', id: string) => invoke<void>('remove_record', { kind, id }),
  folder: () => invoke<string | null>('pick_folder'),
  validateFolder: (path: string) => invoke<string>('project_folder', { path }),
  open: (href: string) => invoke<void>('open_link', { href }),
  reveal: (folder: string, path: string) => invoke<void>('reveal_file', { folder, path }),
  export: (name: string, content: string, format: 'md' | 'html') =>
    invoke<boolean>('export_chat', { name, content, format }),
  theme: (theme: Settings['theme']) => getCurrentWindow().setTheme(theme === 'system' ? null : theme),
}
