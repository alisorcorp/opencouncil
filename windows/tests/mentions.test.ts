import { describe, expect, it } from 'vitest'
import examples from '../../app/CouncilCore/Tests/CouncilCoreTests/Fixtures/mentions.json'
import { addresses, mentionSpans, peerTags, routing, suggest } from '../src/lib/mentions'

const roster = ['claude', 'codex', 'deepseek']

describe('addresses', () => {
  it.each(examples)('matches the shared recipients for $text', ({ text, fillCount, members, to }) => {
    const expanded = text.replaceAll('{fill}', 'x'.repeat(fillCount ?? 0))
    expect(addresses(expanded, members ?? roster)).toEqual(to)
    expect(addresses(expanded.replaceAll('\n', '\r\n'), members ?? roster)).toEqual(to)
  })

  it('scans long quotations, repeated quote marks and nested list markers', () => {
    for (const text of [
      '"' + 'x'.repeat(4_000_000) + ' @all" @codex',
      '‘' + 'isn’t '.repeat(120_000) + ' @all’ @codex',
      '“ '.repeat(20_000) + '@codex',
      '- '.repeat(12_000) + 'Use `foo\n- @codex and `bar`',
    ]) {
      expect(addresses(text, roster)).toEqual(['codex'])
    }
  })
})

describe('mentionSpans', () => {
  it('keeps original spelling and UTF-16 offsets after emoji and masked text', () => {
    const text = '👩‍💻 `🌙 @all`\u00a0@DsH,\r\n> @user\r\n‘skip @codex’ @Miss_1 and @'
    const expected = ['@DsH', '@Miss_1', '@']
    const spans = mentionSpans(text)
    expect(spans.map(({ start, end }) => text.slice(start, end))).toEqual(expected)
    expect(spans.map(({ name }) => name)).toEqual(['DsH', 'Miss_1', ''])
    expect(spans[0]?.start).toBe(text.indexOf('@DsH'))
    expect(spans.at(-1)?.end).toBe(text.length)
  })

  it('does not split a handle inside a path, email or URL', () => {
    expect(mentionSpans('@codex/path a@claude.io https://site/@deepseek')).toEqual([])
  })
})

describe('routing', () => {
  it('previews the unmuted roster when a draft has no resolved addresses', () => {
    expect(routing('Check `@all` and @CodXe', roster, ['CODEX'])).toEqual({
      to: ['claude', 'deepseek'],
      unknown: ['CodXe'],
      muted: ['codex'],
      direct: false,
    })
  })

  it('preserves explicit recipient order and separates muted and unknown names', () => {
    expect(routing('@DSH, @everyone, @all, @codex and @Other', roster, ['codex'])).toEqual({
      to: ['deepseek', 'claude'],
      unknown: ['Other'],
      muted: ['codex'],
      direct: true,
    })
  })

  it('keeps an explicit delivery empty when every address is muted or points to the user', () => {
    expect(routing('@CoDeX, @user, check this', roster, ['codex'])).toEqual({
      to: [],
      unknown: [],
      muted: ['codex'],
      direct: true,
    })
    expect(routing('@user please decide', roster, []).to).toEqual([])
  })
})

describe('peerTags', () => {
  it('tags line-opening addresses and preserves delimiters, casing of handles, and line endings', () => {
    const text =
      'Codex mentioned it.\r\n\r\n- **CODEX**, please check.\r\nDSH — reproduce it.\r\n@deepseek, thanks.'
    const tagged = peerTags(text, ['claude', 'Codex', 'deepseek'], 'claude')
    expect(tagged).toBe(
      'Codex mentioned it.\r\n\r\n- @Codex, please check.\r\n@deepseek — reproduce it.\r\n@deepseek, thanks.',
    )
    expect(addresses(tagged, ['claude', 'Codex', 'deepseek'])).toEqual(['Codex', 'deepseek'])
  })

  it('preserves self-references, lists of members, literal code and quotations', () => {
    const text = [
      'Claude, this is my own note.',
      'Codex, DeepSeek and I checked it.',
      'All, here is an update.',
      '> Codex, quoted words.',
      '‘Codex, quoted words.’',
      '',
      '    Codex, indented code.',
      '- ~~~text',
      '      ~~~',
      '  Codex, part of a fenced sample.',
      '  ~~~',
      'Use `your example',
      'Codex, a literal name` here. @dsh, thoughts?',
    ].join('\n')
    expect(peerTags(text, roster, 'CLAUDE')).toBe(text)
  })

  it('lets an exact member own its alias, including in self-addresses', () => {
    const members = [...roster, 'dsh', 'gemini']
    expect(peerTags('DSH, please check.', members, 'claude')).toBe('@dsh, please check.')
    expect(peerTags('DSH, please check.', members, 'dsh')).toBe('DSH, please check.')
    expect(peerTags('DeepSeek Harness: test it.\nGemini Neon – confirm.', members, 'claude')).toBe(
      '@deepseek: test it.\n@gemini – confirm.',
    )
  })
})

describe('suggest', () => {
  it('offers an unambiguous member one insertion, deletion, replacement or transposition away', () => {
    for (const spelling of ['Codx', 'codexx', 'codax', 'codxe']) {
      expect(suggest(spelling, roster)).toBe('codex')
    }
  })

  it('skips ambiguous corrections, group aliases and already valid handles', () => {
    expect(suggest('cadz', ['cad', 'cadzx'])).toBeUndefined()
    expect(suggest('al', ['all'])).toBeUndefined()
    expect(suggest('DSH', roster)).toBeUndefined()
    expect(suggest('nope', roster)).toBeUndefined()
    expect(suggest('c', roster)).toBeUndefined()
  })
})
