// Offline protocol tests. Use a temporary home, a fake ACP server and a post
// recorder. No CLI, search provider or user's credentials are accessed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdirSync, mkdtempSync, writeFileSync, readFileSync, rmSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import * as zlib from 'node:zlib';

const adapter = fileURLToPath(new URL('../../Resources/dsh-council.mjs', import.meta.url));
const model = '~deepseek/deepseek-flash-latest';

function fixture(t, resume = false, selected = model) {
  const dir = mkdtempSync(join(tmpdir(), 'council-acp-'));
  const search = join(dir, '.pi/agent/npm/node_modules/pi-web-access/dist/mcp-cli.js');
  mkdirSync(dirname(search), { recursive: true });
  writeFileSync(search, '');
  const fake = (name, text) => {
    const path = join(dir, name);
    writeFileSync(path, '#!/usr/bin/env node\n' + text, { mode: 0o700 });
    return path;
  };
  const post = fake('post', `
    const fs = require('node:fs');
    fs.appendFileSync("posts", JSON.stringify([process.argv.slice(2), fs.readFileSync(0, "utf8")]) + "\\n");
  `);
  const acp = fake('acp', `
    const send = fields => console.log(JSON.stringify({jsonrpc: '2.0', ...fields}));
    const sessionId = "original";
    const update = u => send({ method:'session/update', params:{sessionId,update:u} });
    const chunk = text => update({sessionUpdate:'agent_message_chunk', content:{type:'text',text}});
    require('node:readline').createInterface({input:process.stdin}).on('line', line => {
      const {id,method,params,result} = JSON.parse(line);
      require('node:fs').appendFileSync('requests', line + "\\n");
      if (method === 'initialize') send({id, result:{protocolVersion:1}});
      else if (method === 'session/new' || method === 'session/resume') {
        send({id, result:{sessionId, configOptions:[{id:'model', currentValue:JSON.stringify(['openrouter',process.env.MODEL])}]}});
      } else if (method === 'session/prompt') {
        chunk('private progress');
        update({sessionUpdate:'agent_thought_chunk', content:{type:'text',text:'private thought'}});
        update({sessionUpdate:'tool_call',toolCallId:'t',title:'mcp__web__web_search'});
        if (params.prompt[0].text === 'provider error') {
          send({id,error:{code:-32000,message:'untrusted provider detail'}}); return;
        }
        if (params.prompt[0].text.startsWith('approve')) {
          send({id:44,method:'session/request_permission',params:{sessionId,toolCall:{toolCallId:'t'},
            options:[{kind:'allow_once',optionId:'yes'},{kind:'reject_once',optionId:'no'}]}});
          return;
        }
        update({sessionUpdate:'tool_call_update',toolCallId:'t',status:'completed'});
        const text = params.prompt[0].text;
        if (text.startsWith('usage')) {
          update({sessionUpdate:'usage_update',used:40,size:200});
          update({sessionUpdate:'usage_update',used:52,size:200,cost:{amount:0.0009,currency:'USD',_meta:'secret'}});
          send({method:'session/update',params:{sessionId:'wrong',update:{sessionUpdate:'usage_update',used:100,size:100}}});
          if (text.startsWith('usage log')) {
            const fs = require('node:fs'), path = require('node:path');
            const project = '--' + process.cwd().split('/').filter(Boolean).join('-') + '--';
            const folder = path.join(process.env.HOME,'.dsh','sessions',project,sessionId);
            fs.mkdirSync(folder, {recursive:true});
            const compressed = text.endsWith('zstd');
            function record(row) {
              const data = JSON.stringify(row) + "\\n";
              const write = () => fs.appendFileSync(path.join(folder, 'session.v4.jsonl' + (compressed ? '.zstd' : '')),
                compressed ? require('node:zlib').zstdCompressSync(data) : data);
              if (text.endsWith('delayed')) setTimeout(write, 190);
              else write();
            }
            record({type:'session',id:sessionId});
            for (const [turn,mid] of [[1,'old'],[2,'tool'],[2,'answer']]) {
              record({type:'assistant/message',data:{turn,message:{id:mid,content:'secret'},
                usage:{inputTokens:12,cacheReadTokens:5,outputTokens:4,totalTokens:21}}});
            }
          }
          const messageId = text.endsWith('wrong') ? 'unrelated' : 'answer';
          update({sessionUpdate:'agent_message_chunk',messageId,content:{type:'text',text:'safe output'}});
          const usage = text === 'usage direct'
            ? {inputTokens:22,outputTokens:7,totalTokens:29,thoughtTokens:4,_meta:'secret'} : undefined;
          send({id,result:{stopReason:'end_turn',usage}}); return;
        }
        chunk('Final: '); chunk(params.prompt[0].text); send({id,result:{stopReason:'end_turn'}});
      } else if (id === 44) {
        chunk('[NO_REPLY]'); send({id:3,result:{stopReason:'end_turn'}});
      }
    });
  `);
  const child = spawn(process.execPath, [adapter, acp, post, 'openrouter', model, ...(resume ? ['--resume','original'] : [])],
    {cwd:dir, env:{HOME:dir, PATH:process.env.PATH, COUNCIL_CHAT:dir, COUNCIL_AS:'deepseek', MODEL:selected}});
  child.stdout.resume();
  t.after(async () => {
    if (child.exitCode === null && child.signalCode === null) {
      const exited = once(child, 'exit');
      child.stdin.end();
      await exited;
    }
    rmSync(dir, { recursive:true, force:true });
  });
  const lines = name => existsSync(join(dir,name)) ? readFileSync(join(dir,name),'utf8').trim().split('\n').filter(Boolean).map(JSON.parse) : [];
  async function waitFor(hook) {
    for (let i = 0; i < 200; i++) {
      const event = lines('events.jsonl').find(e => e.hook === hook);
      if (event) return event;
      await delay(20);
    }
    assert.fail('Missing hook ' + hook);
  }
  const prompt = text => child.stdin.write('\x1e' + JSON.stringify(text) + '\n');
  return {child, lines, waitFor, prompt, search};
}

for (const resume of [false, true]) {
  test('search and one literal post on ' + (resume ? 'resume' : 'startup'), async t => {
    const {lines,waitFor,prompt,search} = fixture(t, resume);
    const start = await waitFor('SessionStart');
    assert.equal(start.payload.model, model);
    const session = lines('requests')[1];
    assert.equal(session.method, resume ? 'session/resume' : 'session/new');
    if (resume) assert.equal(session.params.sessionId, 'original');
    assert.equal(session.params.mcpServers[0].args.at(-1), search);
    const text = "A dollar $x, apostrophe ', ↩\nsecond line\x1e";
    prompt(text);
    await waitFor('Stop');
    assert.deepEqual(lines('posts'), [[['post', '--as', 'deepseek', '-'], 'Final: ' + text]]);
    assert.equal(lines('events.jsonl').find(e => e.hook === 'PostToolUse').payload.tool_name, 'mcp__web__web_search');
  });
}

test('reject wrong model before any prompt', async t => {
  const {lines,waitFor,prompt} = fixture(t, false, 'wrong-model');
  await waitFor('StopFailure');
  prompt('no');
  await delay(80);
  assert.equal(lines('requests').length, 2);
  assert.deepEqual(lines('posts'), []);
});

for (const [source, tokens] of [
  ['direct', {input:22,output:7}],
  ['log', {input:34,output:8}],
  ['log delayed', {input:34,output:8}],
  ['log wrong', undefined],
  ['context only', undefined],
  ...(zlib.zstdCompressSync ? [['log zstd', {input:34,output:8}]] : []),
]) {
  test('meter reports only correlated, numeric usage · ' + source, async t => {
    const {lines,waitFor,prompt} = fixture(t);
    await waitFor('SessionStart');
    prompt('usage ' + source);
    const event = await waitFor('Stop');
    assert.deepEqual(event.payload, {
      session_id:'original', context:{used:52,size:200}, cost:{amount:0.0009,currency:'USD'},
      ...(tokens ? {tokens} : {}),
    });
    assert.doesNotMatch(JSON.stringify(lines('events.jsonl')), /secret|private thought/);
    assert.equal(lines('posts')[0][1], 'safe output');
  });
}

test('provider error details stay out of the event log', async t => {
  const {lines,waitFor,prompt} = fixture(t);
  await waitFor('SessionStart');
  prompt('provider error');
  const event = await waitFor('StopFailure');
  assert.match(event.payload.error, /-32000/);
  assert.doesNotMatch(event.payload.error, /untrusted provider detail/);
  assert.deepEqual(lines('posts'), []);
});

test('a literal answer is preserved on a direct turn', async t => {
  const {child,lines,waitFor,prompt} = fixture(t);
  await waitFor('SessionStart');
  prompt('approve');
  await waitFor('PermissionRequest');
  child.stdin.write('y');
  await waitFor('Stop');
  assert.equal(lines('requests').at(-1).result.outcome.optionId, 'yes');
  assert.equal(lines('posts')[0][1], '[NO_REPLY]');
});

test('a framed prompt cannot approve a tool, and silence stays private', async t => {
  const {child,lines,waitFor,prompt} = fixture(t);
  await waitFor('SessionStart');
  prompt('approve. Otherwise respond exactly [NO_REPLY].');
  await waitFor('PermissionRequest');
  prompt('y');
  await delay(100);
  assert.equal(lines('requests').length, 3);
  child.stdin.write('n');
  await waitFor('Stop');
  assert.equal(lines('requests').at(-1).result.outcome.optionId, 'no');
  assert.deepEqual(lines('posts'), []);
});
