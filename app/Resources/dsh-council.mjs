// Only the DeepSeek member loads the OpenRouter patch and search server.
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { runACP } from './acp-council.mjs';
import { sessionPosition, usageReport } from './dsh-usage.mjs';

const home = process.env.DSH_HOME || join(homedir(), '.dsh');
const patch = fileURLToPath(new URL('./dsh-openrouter.yml', import.meta.url));
const search = join(homedir(), '.pi/agent/npm/node_modules/pi-web-access/dist/mcp-cli.js');
const usage = (sessionId, turn) => usageReport(home, sessionId, turn);

await runACP({
  backend: 'dsh', title: 'DeepSeek Harness', command: 'dsh',
  args: ['--profile', 'acp', '--patch', patch],
  failureHint: () => 'Check the OpenRouter profile, credentials and connection.',
  servers() {
    if (!existsSync(search)) throw new Error('Install pi-web-access in ~/.pi/agent/npm to enable DSH web search.');
    // Only the search process loads its .env file. Never put keys in argv or transcripts.
    return [{
      name: 'web', command: process.execPath,
      args: ['--env-file-if-exists=' + join(home, '.env'), search],
      env: [{ name: 'PI_CODING_AGENT_DIR', value: join(home, 'web-search') }],
    }];
  },
  configure({ session, provider, model }) {
    const route = session.configOptions?.find(option => option.id === 'model')?.currentValue;
    if (route !== JSON.stringify([provider, model])) {
      throw new Error('DSH did not select ' + provider + ' / ' + model + '. Check the OpenRouter profile.');
    }
    return provider + ' · ' + model + '\nWeb search connected.';
  },
  position: id => sessionPosition(home, id),
  usage,
  async finalUsage(id, turn) {
    const report = usage(id, turn);
    // DSH may still have the posted message in its 200 ms persistence batch.
    if (report.tokens || !turn.start || !turn.messageId) return report;
    await delay(260);
    return usage(id, turn);
  },
});
