import { describe, expect, it } from 'vitest'
import { markdownTarget, replyMarkup, reportPreview } from '../src/lib/markdown'

describe('transcript markdown', () => {
  it('renders Markdown, keeps raw HTML inert, and shows only image alt text', () => {
    const html = replyMarkup(
      [
        '## Reply',
        '**Bold** and <img src="https://images.test/pixel" onerror="alert(1)">.',
        '![A diagram](https://images.test/diagram.svg)',
        '<svg onload="alert(1)"></svg>',
        '',
        '```html',
        '<iframe src="https://images.test/page"></iframe>',
        '```',
      ].join('\n'),
      [],
      0,
    )
    expect(html).toContain('<h2>Reply</h2>')
    expect(html).toContain('<strong>Bold</strong>')
    expect(html).toContain('&lt;img')
    expect(html).toContain('A diagram')
    expect(html).not.toContain('diagram.svg')
    expect(html).toContain('<pre><code')
    expect(html).not.toMatch(/<(img|svg|iframe)\b/)
  })

  it('links existing citations, keeps invalid and escaped citations as text, and highlights mentions in prose', () => {
    const html = replyMarkup(
      '@claude [#2], [#9], \\[#1], \x60[#1] @codex\x60, @unknown, @dsh.\n\n> @codex',
      ['claude', 'codex', 'deepseek'],
      2,
    )
    expect(html).toContain('data-reference="2"')
    expect(html).not.toContain('data-reference="9"')
    expect(html).not.toContain('data-reference="1"')
    expect(html).toContain('<code>[#1] @codex</code>')
    expect(html).toContain('<span class="md-mention">@claude</span>')
    expect(html).toContain('<span class="md-mention">@dsh</span>')
    expect(html).not.toContain('<span class="md-mention">@codex</span>')
    expect(html).not.toContain('<span class="md-mention">@unknown</span>')
  })

  it('renders approved destinations as explicit actions without native navigation', () => {
    const html = replyMarkup(
      '[A [#1]](https://Example.test/a?x=1&y=2) [src](src/file.ts#L2) [bad](javascript:alert%281%29)',
      [],
      2,
    )
    expect(html).toContain('data-url="https://example.test/a?x=1&amp;y=2"')
    expect(html).toContain('data-file="src/file.ts"')
    expect(html).not.toContain('data-reference')
    expect(html).not.toMatch(/\bhref=|javascript:/)
  })

  it('uses the first substantive section as a report preview', () => {
    expect(reportPreview('## Recommendation\n\nUse four shows [#2].\n\n## Objections\n\nNone.')).toBe(
      'Use four shows [#2].',
    )
    expect(reportPreview('## Objections\n\n- Scheduling.\n- Ticket counts.')).toBe('- Scheduling.')
  })

  it('wraps Markdown tables in a horizontal scroll region', () => {
    const html = replyMarkup('| Column |\n| --- |\n| Cell |', [], 0)
    expect(html).toContain('class="md-table"')
    expect(html).toContain('<th>Column</th>')
    expect(html).toContain('<td>Cell</td>')
  })
})

describe('allowed Markdown destinations', () => {
  it('normalizes web URLs and paths without line metadata', () => {
    expect(markdownTarget('HTTPS://Example.test')).toEqual({ kind: 'link', value: 'https://example.test/' })
    expect(markdownTarget('./notes/Road%20map.md:9:2')).toEqual({ kind: 'file', value: 'notes/Road map.md' })
    expect(markdownTarget('C:/Projects/council/README.md#L8-L14')).toEqual({
      kind: 'file',
      value: 'C:/Projects/council/README.md',
    })
  })

  it.each([
    '//example.test/docs',
    '\\\\server\\docs\\file.md',
    'file:///C:/folder/secret.txt',
    'https://user:pass@example.test/',
    'https:///bad',
    'https://example.test\\@elsewhere.test/',
    'data:text/html,hello',
    'javascript%3Aalert%281%29',
    'council:open',
    '../secrets.txt',
    './other/%2e%2e/file.md',
    './folder/.. /file.md',
    'report.md:Zone.Identifier',
  ])('keeps %s inert', (target) => {
    expect(markdownTarget(target)).toBeUndefined()
  })
})
