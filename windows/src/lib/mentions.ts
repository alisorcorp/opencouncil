type Range = { start: number; end: number }
type MentionSpan = Range & { name: string }
type LineKind = 'continuation' | 'item' | 'separate' | 'hidden'

const itemMarker = /([-+*]|[0-9]{1,9}[.)])(?:[ \t]+|$)/y
const underline = /(?:=+|-+)[ \t]*$/y
const blockBreak =
  /#{1,6}(?=[ \t]|$)|\*(?:[ \t]*\*){2}[* \t]*$|_(?:[ \t]*_){2}[_ \t]*$|-(?:[ \t]*-){2}[- \t]*$/y
const fenceMarker = /`{3,}(?=[^`]*$)|~{3,}/y

function matchAt(pattern: RegExp, line: string, offset: number): RegExpExecArray | null {
  pattern.lastIndex = offset
  return pattern.exec(line)
}

class MarkdownBlocks {
  private indents = [0]
  private paragraph = false
  private emptyItem = false
  private fence = ''

  private get indent(): number {
    return this.indents[this.indents.length - 1]!
  }

  private leaveItems(column: number): void {
    while (column < this.indent) this.indents.pop()
  }

  private containerAt(column: number): number {
    if (column >= this.indent) return this.indent
    let low = 0
    let high = this.indents.length - 1
    while (high - low > 1) {
      const middle = Math.floor((low + high) / 2)
      if (this.indents[middle]! <= column) low = middle
      else high = middle
    }
    return this.indents[low]!
  }

  classify(line: string): LineKind {
    let pos = 0
    let column = 0
    const skipSpaces = () => {
      while (line[pos] === ' ' || line[pos] === '\t') {
        column += line[pos] === '\t' ? 4 - (column % 4) : 1
        pos++
      }
    }

    skipSpaces()
    if (this.fence) {
      if (pos === line.length || column >= this.indent) {
        if (column < this.indent + 4 && line.startsWith(this.fence, pos)) {
          let end = pos + this.fence.length
          while (line[end] === this.fence[0]) end++
          if (!/[^ \t]/.test(line.slice(end))) this.fence = ''
        }
        return 'hidden'
      }
      this.fence = ''
    }
    if (pos === line.length) {
      if (this.emptyItem && column < this.indent) {
        this.indents.pop()
        this.emptyItem = false
      }
      this.paragraph = false
      return 'separate'
    }
    this.emptyItem = false

    if (!this.paragraph) this.leaveItems(column)
    let container = this.containerAt(column)
    let previous: string | undefined
    while (column < container + 4) {
      const item = matchAt(itemMarker, line, pos)
      if (!item) break
      const marker = item[1]!
      if (marker !== previous && matchAt(blockBreak, line, pos)) break
      if (this.paragraph && column >= this.indent) {
        if (pos + item[0].length === line.length) break
        if (marker.length > 1 && Number(marker.slice(0, -1)) !== 1) break
      }
      this.leaveItems(column)
      this.paragraph = false
      previous = marker
      pos += marker.length
      column += marker.length
      const end = column
      skipSpaces()
      container = pos < line.length && column - end <= 4 ? column : end + 1
      this.indents.push(container)
    }

    if (pos === line.length) {
      this.emptyItem = true
      return 'separate'
    }
    if (column >= container + 4) return this.paragraph ? 'continuation' : 'hidden'
    const fence = matchAt(fenceMarker, line, pos)
    if (line[pos] === '>' || fence) {
      this.leaveItems(column)
      this.fence = fence?.[0] ?? ''
      this.paragraph = false
      return 'hidden'
    }
    const setext = this.paragraph && column >= this.indent && matchAt(underline, line, pos)
    if (setext || matchAt(blockBreak, line, pos)) {
      this.leaveItems(column)
      this.paragraph = false
      return 'separate'
    }
    this.paragraph = true
    return previous === undefined ? 'continuation' : 'item'
  }
}

const lines = /([^\r\n\u2028\u2029]*)(?:\r\n|[\r\n\u2028\u2029]|$)/g
const ticks = /`+/g

// Mask code and blockquotes with non-whitespace, keeping offsets and line breaks.
function prose(text: string): string {
  if (!/[`>\t]|~~~| {4}/.test(text)) return text
  const blocks = new MarkdownBlocks()
  const hidden: Range[] = []
  const runs: Range[] = []
  const finishInline = () => {
    if (runs.length === 0) return
    const left = new Map<number, number>()
    for (const { start, end } of runs) {
      const length = end - start
      left.set(length, (left.get(length) ?? 0) + 1)
    }
    let opening: Range | undefined
    for (const { start, end } of runs) {
      const length = end - start
      left.set(length, left.get(length)! - 1)
      if (opening) {
        if (length === opening.end - opening.start) {
          hidden.push({ start: opening.start, end })
          opening = undefined
        }
        continue
      }
      let backslash = start
      while (text[backslash - 1] === '\\') backslash--
      const openingStart = start + ((start - backslash) % 2)
      if (left.get(end - openingStart)) opening = { start: openingStart, end }
    }
    runs.length = 0
  }

  for (const row of text.matchAll(lines)) {
    if (!row[0]) break
    const line = row[1]!
    const kind = blocks.classify(line)
    if (kind !== 'continuation') finishInline()
    if (kind === 'hidden') {
      hidden.push({ start: row.index, end: row.index + line.length })
      continue
    }
    for (const run of line.matchAll(ticks)) {
      const start = row.index + run.index
      runs.push({ start, end: start + run[0].length })
    }
    if (kind === 'separate') finishInline()
  }
  finishInline()
  if (hidden.length === 0) return text
  const parts: string[] = []
  let pos = 0
  for (const { start, end } of hidden) {
    const mask = text.slice(start, end).replace(/[^\r\n\u2028\u2029]+/g, (value) => '#'.repeat(value.length))
    parts.push(text.slice(pos, start), mask)
    pos = end
  }
  parts.push(text.slice(pos))
  return parts.join('')
}

const scan = /(?<!\P{White_Space})@([a-zA-Z0-9_-]*)(?![a-zA-Z0-9_/-])|(["'“”‘’])|[\r\n]+/gu
const wordBefore = /(?<=[\p{Alphabetic}\p{Mark}\p{Nd}\p{Pc}\u200c\u200d])/uy
const wordAfter = /[\p{Alphabetic}\p{Mark}\p{Nd}\p{Pc}\u200c\u200d]/uy
const closing = new Map([
  ['"', '"'],
  ["'", "'"],
  ['“', '”'],
  ['‘', '’'],
])

/** Offsets address the original UTF-16 string. A bare @ is an autocomplete span. */
export function mentionSpans(text: string): MentionSpan[] {
  if (!text.includes('@')) return []
  const visible = prose(text)
  const found: MentionSpan[] = []
  // A quote excludes tokens only once its closing mark appears on the same line.
  const pending: { mark: string; count: number }[] = []
  for (const match of visible.matchAll(scan)) {
    const [, name, mark] = match
    const start = match.index
    if (name !== undefined) {
      found.push({ start, end: start + match[0].length, name })
      continue
    }
    if (!mark) {
      pending.length = 0
      continue
    }
    const afterWord = matchAt(wordBefore, visible, start) !== null
    const open = pending.findIndex((entry) => entry.mark === mark)
    if (open >= 0) {
      if ((mark === "'" || mark === '’') && matchAt(wordAfter, visible, start + 1)) {
        if (afterWord) continue
        pending.splice(open, 1)
      } else {
        found.length = pending[open]!.count
        pending.length = open
        continue
      }
    }
    const end = closing.get(mark)
    if (!afterWord && end && !pending.some((entry) => entry.mark === end)) {
      pending.push({ mark: end, count: found.length })
    }
  }
  return found
}

const broadcast = new Set(['all', 'everyone'])

function memberNames(roster: readonly string[]): Map<string, string> {
  const names = new Map<string, string>()
  for (const member of roster) {
    const name = member.toLowerCase()
    if (!names.has(name)) names.set(name, member)
  }
  const deepseek = names.get('deepseek')
  if (deepseek && !names.has('dsh')) names.set('dsh', deepseek)
  return names
}

function resolve(text: string, roster: readonly string[]) {
  const spans = mentionSpans(text)
  const found = new Set<string>()
  const unknown: string[] = []
  if (spans.length === 0) return { found, unknown }

  const names = memberNames(roster)
  names.set('user', 'user')
  let expanded = false
  for (const { name } of spans) {
    const key = name.toLowerCase()
    if (broadcast.has(key)) {
      if (!expanded) {
        for (const member of roster) found.add(member)
        expanded = true
      }
    } else {
      const member = names.get(key)
      if (member) found.add(member)
      else unknown.push(name)
    }
  }
  return { found, unknown }
}

export function addresses(text: string, roster: readonly string[]): string[] {
  return [...resolve(text, roster).found]
}

export function routing(text: string, roster: readonly string[], muted: readonly string[]) {
  const { found, unknown } = resolve(text, roster)
  const direct = found.size > 0
  const mutedNames = new Set(muted.map((name) => name.toLowerCase()))
  const to: string[] = []
  const blocked: string[] = []
  for (const member of direct ? found : new Set(roster)) {
    const name = member.toLowerCase()
    if (name === 'user') continue
    ;(mutedNames.has(name) ? blocked : to).push(member)
  }
  return { to, unknown, muted: blocked, direct }
}

const peerAddress =
  /^( {0,3}(?:[-+*][ \t]+)?)(\*\*|__|)([a-z][a-z0-9_-]*?(?: harness| neon)?)\2(?:[,:][ \t]+|[ \t]*[—–][ \t]*|[ \t]+-[ \t]+)(\S+)/i

/** Convert line-opening direct addresses in an ordinary member reply. */
export function peerTags(text: string, roster: readonly string[], author: string): string {
  const names = memberNames(roster)
  if (names.size === 0) return text
  const sender = author.toLowerCase()
  const deepseek = names.get('deepseek')
  const gemini = names.get('gemini')
  if (deepseek) names.set('deepseek harness', deepseek)
  if (gemini) names.set('gemini neon', gemini)

  const parts: string[] = []
  let visible: string | undefined
  let previous = 0
  for (const row of text.matchAll(lines)) {
    if (!row[0]) break
    const match = peerAddress.exec(row[1]!)
    if (!match) continue
    const [, prefix, emphasis, name, following] = match
    const peer = names.get(name.toLowerCase())
    if (!peer) continue
    const handle = peer.toLowerCase()
    if (handle === sender || handle === 'user' || handle === 'system' || broadcast.has(handle)) continue
    const nextWord = following.replace(/^[@*_:,]+|(?<![@*_:,])[@*_:,]+$/g, '').toLowerCase()
    if (names.has(nextWord) || nextWord === 'and' || nextWord === 'or') continue

    visible ??= prose(text)
    const start = row.index + prefix.length
    if (!visible.startsWith(name, start + emphasis.length)) continue
    parts.push(text.slice(previous, start), '@' + peer)
    previous = start + emphasis.length * 2 + name.length
  }
  if (parts.length === 0) return text
  parts.push(text.slice(previous))
  return parts.join('')
}

function singleEdit(left: string, right: string): boolean {
  if (Math.abs(left.length - right.length) > 1 || left === right) return false
  let first = 0
  while (first < left.length && left[first] === right[first]) first++
  if (left.length > right.length) return left.slice(first + 1) === right.slice(first)
  if (left.length < right.length) return left.slice(first) === right.slice(first + 1)
  return (
    left.slice(first + 1) === right.slice(first + 1) ||
    (left[first] === right[first + 1] &&
      left[first + 1] === right[first] &&
      left.slice(first + 2) === right.slice(first + 2))
  )
}

export function suggest(name: string, roster: readonly string[]): string | undefined {
  const spelling = name.toLowerCase()
  if (
    spelling.length < 2 ||
    spelling === 'user' ||
    broadcast.has(spelling) ||
    memberNames(roster).has(spelling)
  ) {
    return undefined
  }
  let candidate: string | undefined
  for (const member of roster) {
    const key = member.toLowerCase()
    if (key === 'user' || key === 'system' || broadcast.has(key) || !singleEdit(spelling, key)) continue
    if (candidate !== undefined) return undefined
    candidate = member
  }
  return candidate
}
