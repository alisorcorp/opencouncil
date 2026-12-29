import DOMPurify from 'dompurify'
import { Marked, Renderer, type Tokens } from 'marked'
import { mentionSpans } from './mentions'

export type MarkdownTarget = { kind: 'link' | 'file'; value: string }

const citation = /\[#([1-9]\d*)\]/g
const escapeHTML = (value: string): string =>
  value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;')

export function markdownTarget(href: string): MarkdownTarget | undefined {
  if (/[\u0000-\u001f\u007f]/u.test(href)) return
  if (/^https?:\/\//i.test(href)) {
    if (!/^https?:\/\/[^/\\]/i.test(href) || href.includes('\\')) return
    try {
      const url = new URL(href)
      if (url.hostname && !url.username && !url.password) {
        return { kind: 'link', value: url.href }
      }
    } catch {
      return
    }
    return
  }

  let path: string
  try {
    path = decodeURIComponent(href).replaceAll('\\', '/')
  } catch {
    return
  }
  path = path.replace(/(?:#L\d+(?:C\d+)?(?:-L\d+(?:C\d+)?)?|:\d+(?::\d+)?)$/i, '').replace(/^\.\//, '')
  const drive = /^[a-z]:\//i.exec(path)?.[0] ?? ''
  const segments = path.slice(drive.length).split('/')
  if (!drive && segments.length < 2 && !/\.[\p{L}\p{N}]/u.test(path)) return
  if (segments.some((part) => !/^[\p{L}\p{M}\p{N} _().+@,'-]+$/u.test(part) || /[. ]$/.test(part))) return
  return { kind: 'file', value: path }
}

class MessageRenderer extends Renderer {
  private inLink = false
  private inQuote = false

  constructor(
    private readonly handles: ReadonlySet<string>,
    private readonly messageCount: number,
  ) {
    super()
  }

  html(token: Tokens.HTML | Tokens.Tag): string {
    return escapeHTML(token.text)
  }

  image(token: Tokens.Image): string {
    return escapeHTML(token.text)
  }

  blockquote(token: Tokens.Blockquote): string {
    const wasInQuote = this.inQuote
    this.inQuote = true
    const quote = super.blockquote(token)
    this.inQuote = wasInQuote
    return quote
  }

  link(token: Tokens.Link): string {
    this.inLink = true
    const label = this.parser.parseInline(token.tokens)
    this.inLink = false
    const target = markdownTarget(token.href)
    if (!target) return label
    const title = escapeHTML(token.title || target.value)
    const type = target.kind === 'link' ? 'data-url' : 'data-file'
    return `<button type="button" role="link" class="md-link" ${type}="${escapeHTML(target.value)}" title="${title}">${label}</button>`
  }

  table(token: Tokens.Table): string {
    return `<div class="md-table" role="region" aria-label="Markdown table" tabindex="0">${super.table(token)}</div>`
  }

  text(token: Tokens.Text | Tokens.Escape): string {
    if (token.type === 'escape' || token.tokens || token.escaped || this.inLink) return super.text(token)

    const spans: { start: number; end: number; tag: string }[] = []
    if (!this.inQuote) {
      for (const { start, end, name } of mentionSpans(token.text)) {
        if (this.handles.has(name.toLowerCase())) {
          spans.push({ start, end, tag: '<span class="md-mention">' })
        }
      }
    }
    for (const match of token.text.matchAll(citation)) {
      const number = Number(match[1])
      if (number <= this.messageCount) {
        spans.push({
          start: match.index,
          end: match.index + match[0].length,
          tag: `<button type="button" class="md-reference" data-reference="${number}" aria-label="Jump to message ${number}">`,
        })
      }
    }
    if (!spans.length) return super.text(token)

    let from = 0
    let result = ''
    const fragment = (start: number, end?: number) =>
      super.text({ ...token, text: token.text.slice(start, end) })
    for (const { start, end, tag } of spans.sort((a, b) => a.start - b.start)) {
      result += fragment(from, start) + tag + fragment(start, end)
      result += tag.startsWith('<span') ? '</span>' : '</button>'
      from = end
    }
    return result + fragment(from)
  }
}

export function replyMarkup(source: string, members: readonly string[], messageCount: number): string {
  const handles = new Set([...members.map((member) => member.toLowerCase()), 'user', 'all', 'everyone'])
  if (handles.has('deepseek')) handles.add('dsh')
  const renderer = new MessageRenderer(handles, messageCount)
  try {
    return new Marked().parse(source, { renderer, gfm: true, breaks: true, async: false })
  } catch {
    return `<p>${escapeHTML(source)}</p>`
  }
}

export function renderReply(source: string, members: readonly string[], messageCount: number): string {
  return DOMPurify.sanitize(replyMarkup(source, members, messageCount), {
    ALLOWED_TAGS: [
      'p',
      'div',
      'br',
      'hr',
      'strong',
      'em',
      'del',
      'blockquote',
      'pre',
      'code',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'ul',
      'ol',
      'li',
      'input',
      'span',
      'button',
      'table',
      'thead',
      'tbody',
      'tr',
      'td',
      'th',
    ],
    ALLOWED_ATTR: [
      'class',
      'type',
      'disabled',
      'checked',
      'start',
      'align',
      'title',
      'role',
      'tabindex',
      'aria-label',
      'data-url',
      'data-file',
      'data-reference',
    ],
    ALLOW_DATA_ATTR: false,
    ALLOW_ARIA_ATTR: false,
  })
}

export function reportPreview(source: string): string {
  const lexer = new Marked()
  const lead = lexer
    .lexer(source)
    .find((token) => token.type === 'paragraph' || token.type === 'list' || token.type === 'blockquote')
  if (!lead) return source
  if (lead.type === 'list') {
    const list = lead as Tokens.List
    return list.items[0]?.raw.trim() || source
  }
  return lead.raw.trim()
}
