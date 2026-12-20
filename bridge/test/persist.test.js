'use strict';
// 桥接重启后：会话还在列表里，记录从硬盘读回，再发消息会先自动恢复，且不重复记录重放的内容。
const path = require('path');
const os = require('os');
const fs = require('fs');
const assert = require('assert');
const { spawn } = require('child_process');
const WebSocket = require('ws');
const { seal, Opener, fromB64url } = require('../src/crypto');

const port = 23765 + Math.floor(Math.random() * 1000);
const cfg = fs.mkdtempSync(path.join(os.tmpdir(), 'orbit-persist-'));
const ws0 = fs.mkdtempSync(path.join(os.tmpdir(), 'orbit-persistws-'));
const mock = path.join(__dirname, 'mock-agent.js');
const waitFor = (pred, ms = 15000) => new Promise((res, rej) => {
  const t0 = Date.now();
  const tick = () => { const v = pred(); if (v) return res(v); if (Date.now() - t0 > ms) return rej(new Error('timeout')); setTimeout(tick, 50); };
  tick();
});

function startBridge() {
  const p = spawn(process.execPath, [path.join(__dirname, '..', 'src', 'bridge.js'),
    '--port', String(port), '--host', '127.0.0.1', '--no-qr', '--config-dir', cfg, '-w', ws0,
    '--agent-cmd', `"${process.execPath}" "${mock}"`], { stdio: ['ignore', 'pipe', 'inherit'] });
  p.out = '';
  p.stdout.on('data', (d) => { p.out += d; });
  return p;
}

async function connect(p) {
  const link = await waitFor(() => (p.out.match(/orbit:\/\/pair\?\S+/) || [])[0]);
  const key = fromB64url(link.split('#k=')[1]);
  const ws = new WebSocket(`ws://127.0.0.1:${port}`);
  const opener = new Opener(key);
  const inbox = [];
  ws.on('message', (d) => inbox.push(opener.open(d.toString())));
  await new Promise((r) => ws.on('open', r));
  const send = (m) => ws.send(seal(key, m));
  const next = (pred) => waitFor(() => { const i = inbox.findIndex(pred); return i >= 0 ? inbox.splice(i, 1)[0] : null; });
  return { ws, send, next, inbox };
}

const agentText = (events) => events.filter((e) => e.kind === 'update' && e.update.sessionUpdate === 'agent_message_chunk')
  .map((e) => e.update.content.text).join('');

(async () => {
  let b = startBridge();
  try {
    let c = await connect(b);
    c.send({ type: 'hello', rid: 1 });
    await c.next((m) => m.type === 'welcome');
    c.send({ type: 'newSession', workspace: 0, rid: 2 });
    const sid = (await c.next((m) => m.type === 'sessionCreated')).session.sessionId;
    c.send({ type: 'prompt', sessionId: sid, text: '第一句', rid: 3 });
    const perm = await c.next((m) => m.type === 'permissionRequest');
    c.send({ type: 'permission', requestId: perm.requestId, optionId: 'allow' });
    await c.next((m) => m.type === 'turnEnded');
    await new Promise((r) => setTimeout(r, 800));
    c.ws.close();
    b.kill();
    await new Promise((r) => b.once('exit', r));

    // 重启
    b = startBridge();
    c = await connect(b);
    c.send({ type: 'hello', rid: 10 });
    const w = await c.next((m) => m.type === 'welcome');
    const s = w.sessions.find((x) => x.sessionId === sid);
    assert.ok(s, '重启后会话还在列表里');
    assert.ok(s.stale);
    c.send({ type: 'history', sessionId: sid, rid: 11 });
    const h = await c.next((m) => m.type === 'history' && m.rid === 11);
    assert.strictEqual(agentText(h.events), '收到：第一句。我来改一下文件。改好了。');

    // 再发一条：先自动恢复，重放的内容不重复出现
    c.send({ type: 'prompt', sessionId: sid, text: '第二句', rid: 12 });
    const perm2 = await c.next((m) => m.type === 'permissionRequest');
    c.send({ type: 'permission', requestId: perm2.requestId, optionId: 'allow' });
    await c.next((m) => m.type === 'turnEnded');
    c.send({ type: 'history', sessionId: sid, rid: 13 });
    const h2 = await c.next((m) => m.type === 'history' && m.rid === 13);
    const text = agentText(h2.events);
    assert.ok(!text.includes('重放的旧记录'), '重放内容不该被重复记录');
    assert.ok(text.includes('收到：第一句') && text.includes('收到：第二句'));
    console.log('会话持久化测试通过 ✔');
    b.kill(); process.exit(0);
  } catch (e) {
    console.error('会话持久化测试失败：', e, b.out); b.kill(); process.exit(1);
  }
})();
