'use strict';
// 端到端测试：起桥接程序（用 mock-agent），用加密 WebSocket 当作手机走一遍完整流程。
const path = require('path');
const os = require('os');
const fs = require('fs');
const assert = require('assert');
const { spawn } = require('child_process');
const WebSocket = require('ws');
const { seal, Opener, fromB64url } = require('../src/crypto');

const port = 18765 + Math.floor(Math.random() * 1000);
const cfg = fs.mkdtempSync(path.join(os.tmpdir(), 'orbit-test-'));
const ws0 = fs.mkdtempSync(path.join(os.tmpdir(), 'orbit-ws-'));
const mock = path.join(__dirname, 'mock-agent.js');
const bridge = spawn(process.execPath, [path.join(__dirname, '..', 'src', 'bridge.js'),
  '--port', String(port), '--host', '127.0.0.1', '--no-qr', '--config-dir', cfg, '-w', ws0,
  '--agent-cmd', `"${process.execPath}" "${mock}"`], { stdio: ['ignore', 'pipe', 'pipe'] });

let out = '';
bridge.stdout.on('data', (d) => { out += d; });
bridge.stderr.on('data', (d) => process.stderr.write(d));

function waitFor(pred, ms = 8000) {
  return new Promise((res, rej) => {
    const t0 = Date.now();
    const tick = () => { const v = pred(); if (v) return res(v); if (Date.now() - t0 > ms) return rej(new Error('timeout')); setTimeout(tick, 50); };
    tick();
  });
}

(async () => {
  try {
    const link = await waitFor(() => (out.match(/orbit:\/\/pair\?\S+/) || [])[0]);
    const key = fromB64url(link.split('#k=')[1]);
    assert.strictEqual(key.length, 32);

    // 1. 错误密钥要被拒绝
    await new Promise((res) => {
      const bad = new WebSocket(`ws://127.0.0.1:${port}`);
      bad.on('open', () => bad.send(seal(Buffer.alloc(32, 7), { type: 'hello' })));
      bad.on('close', (code) => { assert.strictEqual(code, 1008); res(); });
    });

    // 2. 正确密钥走完整流程
    const ws = new WebSocket(`ws://127.0.0.1:${port}`);
    const opener = new Opener(key);
    const inbox = [];
    ws.on('message', (d) => inbox.push(opener.open(d.toString())));
    await new Promise((r) => ws.on('open', r));
    const send = (m) => ws.send(seal(key, m));
    const next = (pred) => waitFor(() => { const i = inbox.findIndex(pred); return i >= 0 ? inbox.splice(i, 1)[0] : null; });

    send({ type: 'hello', rid: 1 });
    const welcome = await next((m) => m.type === 'welcome');
    assert.ok(welcome.agent.running, 'agent running');
    assert.strictEqual(welcome.agent.info.name, 'mock-agent');
    assert.strictEqual(welcome.agent.authMethods[0].id, 'google');

    send({ type: 'authenticate', methodId: 'google', rid: 2 });
    await next((m) => m.type === 'authenticated');

    send({ type: 'newSession', workspace: 0, rid: 3 });
    const created = await next((m) => m.type === 'sessionCreated');
    const sid = created.session.sessionId;
    assert.strictEqual(created.modes.currentModeId, 'default');
    assert.strictEqual(created.configOptions.find((o) => o.category === 'model').currentValue, 'm-fast');

    // 切换审批模式和模型
    send({ type: 'setMode', sessionId: sid, modeId: 'accept-edits', rid: 31 });
    const afterMode = await next((m) => m.type === 'sessionConfig' && m.rid === 31);
    assert.strictEqual(afterMode.modes.currentModeId, 'accept-edits');
    assert.strictEqual(afterMode.configOptions.find((o) => o.category === 'mode').currentValue, 'accept-edits');
    send({ type: 'setConfigOption', sessionId: sid, configId: 'model', value: 'm-big', rid: 32 });
    const afterModel = await next((m) => m.type === 'sessionConfig' && m.rid === 32);
    assert.strictEqual(afterModel.configOptions.find((o) => o.category === 'model').currentValue, 'm-big');
    assert.ok(afterModel.configOptions.some((o) => o.category === 'thought_level'));
    inbox.length = 0; // 丢掉广播副本

    // 不在白名单的目录要被拒绝
    send({ type: 'newSession', workspace: '/etc', rid: 4 });
    const err = await next((m) => m.type === 'error' && m.rid === 4);
    assert.match(err.message, /不在允许/);

    send({ type: 'prompt', sessionId: sid, text: '你好', rid: 5 });
    await next((m) => m.type === 'promptAccepted');
    const perm = await next((m) => m.type === 'permissionRequest');
    assert.strictEqual(perm.options.length, 2);
    send({ type: 'permission', requestId: perm.requestId, optionId: 'allow' });
    const ended = await next((m) => m.type === 'turnEnded');
    assert.strictEqual(ended.stopReason, 'end_turn');

    send({ type: 'history', sessionId: sid, rid: 6 });
    const hist = await next((m) => m.type === 'history');
    const texts = hist.events.filter((e) => e.kind === 'update' && e.update.sessionUpdate === 'agent_message_chunk').map((e) => e.update.content.text).join('');
    assert.strictEqual(texts, '收到：你好。我来改一下文件。改好了。');
    assert.ok(hist.events.some((e) => e.kind === 'update' && e.update.sessionUpdate === 'tool_call_update' && e.update.status === 'completed'));

    // 3. 重放同一帧要被拒绝
    const frame = seal(key, { type: 'ping' });
    ws.send(frame);
    await next((m) => m.type === 'pong');
    const closed = new Promise((r) => ws.on('close', (c) => r(c)));
    ws.send(frame);
    assert.strictEqual(await closed, 1008);

    console.log('全部通过 ✔');
    bridge.kill();
    process.exit(0);
  } catch (e) {
    console.error('测试失败：', e);
    console.error(out);
    bridge.kill();
    process.exit(1);
  }
})();
