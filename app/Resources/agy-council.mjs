// Antigravity owns sign-in, tools and session storage. No API keys, model
// proxies or copies of Google credentials are needed in a Council chat.
import { runACP } from './acp-council.mjs';
import { basename } from 'node:path';

const loginHint = 'Run agy login with your Google AI Pro account, then restart this member.';
const modelHint = 'Gemini Neon · Extra High is unavailable. Check agy models and your Google AI Pro plan.';
const permissions = process.env.COUNCIL_AGY_PERMISSIONS;
delete process.env.COUNCIL_AGY_PERMISSIONS;
const yolo = permissions === 'yolo';

await runACP({
  backend: 'agy', title: 'Gemini Neon', command: 'agy',
  args: ['acp', '--process-per-session', '--disable-telemetry', ...(yolo ? ['--dangerously-skip-permissions'] : [])],
  allowAlways: permissions === 'ask',
  // Tool titles can contain a complete command. Keep that text in the terminal
  // and send only a short activity description to cards, logs and notifications.
  describeTool(tool) {
    if (tool.kind === 'execute' || typeof tool.rawInput?.CommandLine === 'string') return { tool_name: 'shell' };
    const fileTitle = typeof tool.title === 'string' && tool.title.startsWith('File ');
    if (['read', 'edit'].includes(tool.kind) || (!tool.kind && fileTitle)) {
      const file = fileTitle ? basename(tool.title.slice(5)).replace(/\s+/g, ' ').slice(0, 48) : '';
      return { tool_name: tool.kind || 'read', ...(file && { tool_input: { path: file } }) };
    }
    const name = ['search', 'fetch', 'delete', 'move', 'think'].includes(tool.kind) ? tool.kind : 'tool';
    return { tool_name: name };
  },
  failureHint(code) {
    return code === -32000 ? loginHint : 'Check agy login --status, agy models and agy usage.';
  },
  async configure({ session, sessionId, provider, model, request }) {
    if (provider !== 'google-ai-pro' || session?._meta?.antigravity?.tier?.id !== 'g1-pro-tier') {
      throw new Error('Google AI Pro was not confirmed. ' + loginHint);
    }
    if (model !== 'gemini-4-neon-xhigh') throw new Error(modelHint);
    // A resumed session can return to High. The CLI accepts the combined ID
    // and reports its selection as two distinct ACP configuration options.
    const selected = await request('session/set_config_option', { sessionId, configId: 'model', value: model });
    const current = id => selected?.configOptions?.find(item => item.id === id)?.currentValue;
    if (current('model') !== 'gemini-4-neon' || current('thought_level') !== 'xhigh') {
      throw new Error(modelHint);
    }
    return 'Extra High · Google AI Pro' + (yolo ? ' · YOLO' : '');
  },
  onUsage(turn, update) {
    const report = update._meta?.antigravity?.turnUsage;
    if (report) turn.usage = report;
  },
  usage(sessionId, { usage, context }) {
    // These are per-turn totals. Output already includes thoughtTokens.
    const { totalTokens: total, outputTokens: output } = usage ?? {};
    const tokens = Number.isSafeInteger(total) && Number.isSafeInteger(output) && total >= output && output >= 0
      ? { input: total - output, output } : undefined;
    return { session_id: sessionId, tokens, context };
  },
});
