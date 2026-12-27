// Exercise the subscription and model checks against a disposable ACP server.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const adapter = fileURLToPath(new URL('../../Resources/agy-council.mjs', import.meta.url));
const model = 'gemini-4-neon-xhigh';

function fixture(t, scenario, resume = false) {
  const dir = mkdtempSync(join(tmpdir(), 'council-neon-'));
  const tool = (name, source) => {
    const path = join(dir, name);
    writeFileSync(path, '#!/usr/bin/env node\n' + source, { mode: 0o700 });
    return path;
  };
  const post = tool('post', `
    const fs = require('node:fs');
    fs.appendFileSync('posts', JSON.stringify([process.argv.slice(2), fs.readFileSync(0, 'utf8')]) + '\\n');
  `);
  const agy = tool('agy', `
    const { SCENARIO: mode } = process.env;
    const log = (file, data) => require('node:fs').appendFileSync(file, JSON.stringify(data) + '\\n');
    log('args', process.argv.slice(2));
    const send = msg => console.log(JSON.stringify({jsonrpc: '2.0', ...msg}));
    const sessionId = 'original';
    const update = update => send({method:'session/update', params:{sessionId, update}});
    const chunk = text => update({sessionUpdate:'agent_message_chunk', content:{type:'text',text}});
    const options = level => [{id:'model', currentValue:mode === 'other' ? 'other' : 'gemini-4-neon'},
                              {id:'thought_level', currentValue:level}];
    require('node:readline').createInterface({input:process.stdin}).on('line', line => {
      const {id,method,params} = JSON.parse(line);
      log('requests', {method,params});
      if (method === 'initialize') send({id,result:{protocolVersion:1}});
      if (method === 'session/new' || method === 'session/resume') {
        if (mode === 'login') return send({id,error:{code:-32000,message:'sensitive upstream error'}});
        const tier = mode === 'free' ? 'free' : 'g1-pro-tier';
        send({id,result:{sessionId, configOptions:options('high'),
          _meta:mode === 'missing' ? {} : {antigravity:{tier:{id:tier}}}}});
      }
      if (method === 'session/set_config_option') {
        send({id,result:{configOptions:options(mode === 'lower' ? 'high' : 'xhigh')}});
      }
      if (method === 'session/prompt') {
        chunk('private progress');
        update({sessionUpdate:'agent_thought_chunk', content:{type:'text',text:'private thought'}});
        update({sessionUpdate:'tool_call',toolCallId:'t',title:'Read file'});
        update({sessionUpdate:'tool_call_update',toolCallId:'t',status:'completed'});
        const usage = {totalTokens:91,outputTokens:21,thoughtTokens:9,cachedReadTokens:38};
        update({sessionUpdate:'usage_update',used:65,size:200,
          _meta:mode === 'meter' ? {antigravity:{turnUsage:usage}} : {}});
        chunk('Orchid'); chunk(' 43');
        send({id,result:{stopReason:'end_turn',usage:mode === 'meter' ? undefined : usage}});
      }
    });
  `);
  const child = spawn(process.execPath, [adapter, agy, post, 'google-ai-pro', model,
    ...(resume ? ['--resume','original'] : [])], {
    cwd:dir, env:{HOME:dir, PATH:process.env.PATH, COUNCIL_CHAT:dir, COUNCIL_AS:'gemini', SCENARIO:scenario},
  });
  let output = '';
  for (const stream of [child.stdout,child.stderr]) stream.on('data', data => { output += data; });
  t.after(async () => {
    if (child.exitCode === null && child.signalCode === null) {
      const exited = once(child, 'exit');
      child.stdin.end();
      await exited;
    }
    rmSync(dir, {recursive:true, force:true});
  });
  const lines = name => existsSync(join(dir,name))
    ? readFileSync(join(dir,name),'utf8').trim().split('\n').filter(Boolean).map(JSON.parse) : [];
  async function waitFor(hook) {
    for (let i = 0; i < 200; i++) {
      const event = lines('events.jsonl').find(e => e.hook === hook);
      if (event) return event;
      await delay(20);
    }
    assert.fail('Missing ' + hook + ' in ' + output);
  }
  const prompt = () => child.stdin.write('\x1e' + JSON.stringify('Read the file.') + '\n');
  return {lines, waitFor, prompt, output:() => output};
}

for (const resume of [false, true]) {
  test('Neon selects Extra High before the first prompt on ' + (resume ? 'resume' : 'startup'), async t => {
    const f = fixture(t, resume ? 'meter' : 'ok', resume);
    const start = await f.waitFor('SessionStart');
    assert.equal(start.backend, 'agy');
    assert.equal(start.member, 'gemini');
    assert.deepEqual(start.payload, {session_id:'original', source:resume ? 'resume' : 'startup',
      provider:'google-ai-pro', model});
    assert.deepEqual(f.lines('args'), [['acp','--process-per-session','--disable-telemetry']]);
    const setup = f.lines('requests');
    assert.deepEqual(setup.map(r => r.method), ['initialize',resume ? 'session/resume' : 'session/new',
      'session/set_config_option']);
    assert.deepEqual(setup[1].params.mcpServers, []);
    assert.equal(setup[1].params.sessionId, resume ? 'original' : undefined);
    assert.deepEqual(setup[2].params, {sessionId:'original', configId:'model', value:model});
    f.prompt();
    const stop = await f.waitFor('Stop');
    assert.deepEqual(stop.payload, {session_id:'original', tokens:{input:70,output:21}, context:{used:65,size:200}});
    assert.deepEqual(f.lines('posts'), [[['post','--as','gemini','-'],'Orchid 43']]);
    assert.doesNotMatch(f.output() + JSON.stringify(f.lines('events.jsonl')), /private/);
  });
}

for (const [scenario, hint] of [['free', /Pro was not confirmed/], ['missing', /Pro was not confirmed/],
  ['login', /agy login/], ['lower', /Extra High/], ['other', /Extra High/]]) {
  test('Neon blocks prompts on ' + scenario + ' without leaking provider details', async t => {
    const f = fixture(t, scenario);
    const failure = await f.waitFor('StopFailure');
    assert.match(failure.payload.error, hint);
    assert.doesNotMatch(f.output() + JSON.stringify(f.lines('events.jsonl')), /sensitive upstream/);
    assert.equal(f.lines('events.jsonl').some(e => e.hook === 'SessionStart'), false);
    f.prompt();
    await delay(60);
    assert.equal(f.lines('requests').some(r => r.method === 'session/prompt'), false);
    assert.deepEqual(f.lines('posts'), []);
  });
}
