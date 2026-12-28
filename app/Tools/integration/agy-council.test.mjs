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

function fixture(t, scenario, resume = false, permissions = 'ask', scopes) {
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
    let promptID;
    const update = update => send({method:'session/update', params:{sessionId, update}});
    const chunk = text => update({sessionUpdate:'agent_message_chunk', content:{type:'text',text}});
    const options = level => [{id:'model', currentValue:mode === 'other' ? 'other' : 'gemini-4-neon'},
                              {id:'thought_level', currentValue:level}];
    require('node:readline').createInterface({input:process.stdin}).on('line', line => {
      const {id,method,params,result} = JSON.parse(line);
      log('requests', {method,params,result});
      if ((id === 101 || id === 102) && result) {
        update({sessionUpdate:'tool_call_update',toolCallId:id === 101 ? 'cmd' : 'next',status:'completed'});
        if (id === 101 && mode === 'queued') return;
        chunk('Finished');
        send({id:promptID,result:{stopReason:'end_turn'}});
        return;
      }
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
        if (['permission', 'once', 'queued', 'invalid'].includes(mode)) {
          promptID = id;
          const title = 'echo terminal-only-detail';
          const toolCall = {toolCallId:'cmd', kind:'execute', title, rawInput:{CommandLine:title}};
          update({sessionUpdate:'tool_call', ...toolCall});
          const choices = [{kind:'allow_once',optionId:'one'},{kind:'reject_once',optionId:'deny'}];
          const once = choices.slice();
          if (mode !== 'once') choices.push(...(JSON.parse(process.env.SCOPES) ??
            [{kind:'allow_always',optionId:'persistent',name:'Remember this command'}]));
          send({id:101,method:'session/request_permission',params:{sessionId,toolCall:{toolCallId:'cmd'},
            options:mode === 'invalid' ? null : choices}});
          if (mode === 'queued') {
            const next = {toolCallId:'next',title:'echo second',kind:'execute'};
            update({sessionUpdate:'tool_call', ...next});
            send({id:102,method:'session/request_permission',params:{sessionId,toolCall:next,options:once}});
          }
          return;
        }
        if (mode === 'lookup') {
          update({sessionUpdate:'tool_call',toolCallId:'file',title:'File /full/path/Absent.swift',kind:'read'});
          update({sessionUpdate:'tool_call_update',toolCallId:'file',status:'failed'});
        }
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
    cwd:dir, env:{HOME:dir, PATH:process.env.PATH, COUNCIL_CHAT:dir, COUNCIL_AS:'gemini',
      COUNCIL_AGY_PERMISSIONS:permissions, SCENARIO:scenario, SCOPES:JSON.stringify(scopes ?? null)},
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
  async function waitFor(hook, occurrence = 1) {
    for (let i = 0; i < 200; i++) {
      const event = lines('events.jsonl').filter(e => e.hook === hook)[occurrence - 1];
      if (event) return event;
      await delay(20);
    }
    assert.fail('Missing ' + hook + ' in ' + output);
  }
  const prompt = () => child.stdin.write('\x1e' + JSON.stringify('Read the file.') + '\n');
  return {lines, waitFor, prompt, output:() => output, type:text => child.stdin.write(text)};
}

for (const resume of [false, true]) {
  test('YOLO uses the native permission flag on ' + (resume ? 'resume' : 'startup'), async t => {
    const f = fixture(t, 'ok', resume, 'yolo');
    await f.waitFor('SessionStart');
    assert.deepEqual(f.lines('args'), [['acp','--process-per-session','--disable-telemetry','--dangerously-skip-permissions']]);
    assert.match(f.output(), /YOLO/);
    f.prompt();
    await f.waitFor('Stop');
    assert.equal(f.lines('posts').length, 1);
  });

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

for (const [mode, policy, choice] of [
  ['permission', 'ask', 'persistent'], ['permission', 'review', 'deny'], ['once', 'ask', 'one'],
]) {
  test('manual permission for ' + mode + ' with ' + policy + ' chooses ' + choice, async t => {
    const f = fixture(t, mode, false, policy);
    await f.waitFor('SessionStart');
    assert.ok(!f.lines('args')[0].includes('--dangerously-skip-permissions'));
    f.prompt();
    const blocked = await f.waitFor('PermissionRequest');
    assert.equal(blocked.payload.tool_name, 'shell');
    assert.ok(f.output().includes('terminal-only-detail'));
    assert.equal(f.output().includes('Shift+A'), choice === 'persistent');
    f.type('\x1e"A"\n');
    await delay(50);
    assert.ok(!f.lines('requests').some(r => r.result));
    f.type('A');
    if (choice !== 'persistent') {
      await delay(50);
      assert.ok(!f.lines('requests').some(r => r.result));
      f.type(choice === 'deny' ? 'N' : 'Y');
    }
    await f.waitFor('Stop');
    assert.deepEqual(f.lines('requests').filter(r => r.result).map(r => r.result.outcome.optionId), [choice]);
    assert.doesNotMatch(JSON.stringify(f.lines('events.jsonl')), /terminal-only-detail/);
  });
}

const scope = (optionId, name) => ({kind:'allow_always', optionId, name});

test('a missing or blank permission label leaves only Y/N', async t => {
  const f = fixture(t, 'permission', false, 'ask', [
    scope('absent'), scope('blank', '  \t '), scope('number', 42), scope('format', '\u200B'),
  ]);
  await f.waitFor('SessionStart');
  f.prompt();
  await f.waitFor('PermissionRequest');
  assert.doesNotMatch(f.output(), /Shift\+A/);
  f.type('A');
  await delay(50);
  assert.ok(!f.lines('requests').some(r => r.result));
  f.type('Y');
  await f.waitFor('Stop');
  assert.deepEqual(f.lines('requests').filter(r => r.result).map(r => r.result.outcome.optionId), ['one']);
});

test('ambiguous labels leave Y/N available and duplicate permission IDs are rejected', async t => {
  const f = fixture(t, 'permission', false, 'ask', [
    scope('first', 'Remember this'), scope('second', ' Remember this '),
  ]);
  await f.waitFor('SessionStart');
  f.prompt();
  await f.waitFor('PermissionRequest');
  assert.doesNotMatch(f.output(), /Shift\+A/);
  f.type('N');
  await f.waitFor('Stop');
  assert.deepEqual(f.lines('requests').filter(r => r.result).map(r => r.result.outcome.optionId), ['deny']);

  const duplicate = fixture(t, 'permission', false, 'ask', [scope('one', 'Use the same ID as allow once')]);
  await duplicate.waitFor('SessionStart');
  duplicate.prompt();
  await duplicate.waitFor('Stop');
  assert.deepEqual(duplicate.lines('requests').filter(r => r.result).map(r => r.result.outcome), [{outcome:'cancelled'}]);
  assert.ok(!duplicate.lines('events.jsonl').some(e => e.hook === 'PermissionRequest'));
});

test('the displayed label and the chosen permission always use the same option', async t => {
  const f = fixture(t, 'permission', false, 'ask', [
    scope('hidden'), scope('local', '  Allow for this conversation  '),
  ]);
  await f.waitFor('SessionStart');
  f.prompt();
  await f.waitFor('PermissionRequest');
  assert.match(f.output(), /Shift\+A.*Allow for this conversation/);
  f.type('A');
  await f.waitFor('Stop');
  assert.deepEqual(f.lines('requests').filter(r => r.result).map(r => r.result.outcome.optionId), ['local']);
  assert.doesNotMatch(JSON.stringify(f.lines('events.jsonl')), /Allow for this conversation/);
});

test('multiple scopes require an explicit choice and cannot be selected by a chat frame', async t => {
  const f = fixture(t, 'permission', false, 'ask', [
    scope('settings', 'Save to settings'), scope('here', 'Only this conversation'),
  ]);
  await f.waitFor('SessionStart');
  f.prompt();
  await f.waitFor('PermissionRequest');
  assert.match(f.output(), /1 .*Save to settings/);
  assert.match(f.output(), /2 .*Only this conversation/);
  for (const key of ['2', 'A', '\x1e"1"\n', '3']) {
    f.type(key);
    await delay(35);
    assert.ok(!f.lines('requests').some(r => r.result));
  }
  f.type('2');
  await f.waitFor('Stop');
  assert.deepEqual(f.lines('requests').filter(r => r.result).map(r => r.result.outcome.optionId), ['here']);
  assert.doesNotMatch(JSON.stringify(f.lines('events.jsonl')), /Save to settings|Only this conversation/);
});

test('each queued command needs its own decision and the turn unblocks only once', async t => {
  const f = fixture(t, 'queued');
  await f.waitFor('SessionStart');
  f.prompt();
  await f.waitFor('PermissionRequest');
  f.type('A');
  await f.waitFor('PermissionRequest', 2);
  assert.ok(!f.lines('events.jsonl').some(e => e.hook === 'Notification'));
  f.type('A');
  await delay(50);
  assert.equal(f.lines('requests').filter(r => r.result).length, 1);
  f.type('N');
  await f.waitFor('Stop');
  assert.deepEqual(f.lines('requests').filter(r => r.result).map(r => r.result.outcome.optionId), ['persistent','deny']);
  assert.equal(f.lines('events.jsonl').filter(e => e.hook === 'Notification').length, 1);
});

test('a malformed permission request is cancelled without approving a tool', async t => {
  const f = fixture(t, 'invalid');
  await f.waitFor('SessionStart');
  f.prompt();
  await f.waitFor('Stop');
  assert.deepEqual(f.lines('requests').filter(r => r.result).map(r => r.result.outcome), [{outcome:'cancelled'}]);
  assert.ok(!f.lines('events.jsonl').some(e => e.hook === 'PermissionRequest'));
});

test('a failed lookup shows the file in the terminal without losing the final reply', async t => {
  const f = fixture(t, 'lookup');
  await f.waitFor('SessionStart');
  f.prompt();
  await f.waitFor('Stop');
  assert.match(f.output(), /failed · File \/full\/path\/Absent.swift/);
  assert.deepEqual(f.lines('events.jsonl').find(e => e.hook === 'PreToolUse').payload,
    {tool_name:'read',tool_input:{path:'Absent.swift'}});
  assert.doesNotMatch(JSON.stringify(f.lines('events.jsonl')), /full\/path/);
  assert.equal(f.lines('posts').length, 1);
});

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
