// Synthetic conversations for desktop layout tests and documentation.
export function sampleChats(folder) {
  const now = Date.UTC(2026, 8, 8, 18, 10)
  const titles = [
    'Observatory opening night',
    'Tide pool field guide',
    'Museum audio tour',
    'Mountain trail map',
    'Indie festival schedule',
    'Library wayfinding',
    'Radio telescope kit',
  ]
  const chat = (title, i) => ({
    id: 'demo-' + i,
    title,
    folder,
    members: ['claude', 'codex', 'deepseek', 'gemini'],
    created: now - 360000,
    updated: Date.now() + 10000 - i * 100,
    lean: false,
    effort: 'high',
    budget: 12,
    mode: 'chat',
    messages: [],
    sessions: {},
    muted: [],
  })
  const rows = titles.map(chat)
  rows[0].messages = [
    [
      'user',
      'The observatory has 30 minutes to win over a room of first-time visitors. How should we open the show?',
    ],
    [
      'claude',
      'Start in darkness. **Ask everyone to point north.** Then light up the sky as it looks from the front steps and give them a moment to see how close they were.',
    ],
    [
      'codex',
      'I’d give the audience a choice halfway through. Here’s a running order that leaves room for questions.\n\n- **0–15 min** · Find Polaris and follow the summer sky to the Milky Way.\n- **15–25 min** · Let the audience choose a star cluster or a nebula.\n- **25–30 min** · Return to the view outside.',
    ],
    [
      'deepseek',
      '@codex I’d put both objects on the dome first. Let visitors vote on what they see, even if they’ve never heard of either one.',
    ],
    [
      'gemini',
      'End with the same patch of sky you opened with. Turn off the constellation lines and ask everyone to find north again. **That’s the part they can take home.**',
    ],
  ].map(([from, text], i) => ({
    id: 'sky-' + i,
    from,
    kind: i ? 'answer' : 'question',
    text,
    at: now + i * 60000,
    ...(i ? { questionId: 'sky-0' } : {}),
    bookmarked: i === 2,
  }))
  rows[1].members = ['claude', 'codex']
  rows[1].messages = Array.from({ length: 132 }, (_, i) => ({
    id: 'moment-' + i,
    from: i % 3 ? (i % 3 === 1 ? 'claude' : 'codex') : 'user',
    text:
      i % 3
        ? 'Station ' +
          i +
          ' · **Tide log**\n\n' +
          'Watch the waterline as the swell recedes. '.repeat(6 + (i % 21))
        : 'Observation ' + i + ' · What changed at this station?',
    kind: i % 3 ? 'answer' : 'question',
    at: now + i * 60000,
    ...(i % 3 ? { questionId: 'moment-' + (i - (i % 3)) } : {}),
  }))
  return rows
}
