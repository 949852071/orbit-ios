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

    // 会话管理：重命名、置顶、归档，并写进 sessions.json
    send({ type: 'updateSession', sessionId: sid, title: '改个名', pinned: true, archived: true, rid: 40 });
    const upd = await next((m) => m.type === 'sessionUpdated' && m.rid === 40);
    assert.strictEqual(upd.session.title, '改个名');
    assert.ok(upd.session.pinned && upd.session.archived);
    assert.strictEqual(welcome.bridge.protocol, 3);

    // 文件：列目录、读文件、禁止越界
    fs.mkdirSync(path.join(ws0, 'src'));
    fs.writeFileSync(path.join(ws0, 'src', 'a.txt'), 'hello 世界');
    send({ type: 'listFiles', workspace: 0, path: '', rid: 41 });
    const ls = await next((m) => m.type === 'files' && m.rid === 41);
    assert.ok(ls.entries.some((e) => e.name === 'src' && e.dir));
    send({ type: 'readFile', workspace: 0, path: 'src/a.txt', rid: 42 });
    const rf = await next((m) => m.type === 'fileContent' && m.rid === 42);
    assert.strictEqual(rf.content, 'hello 世界');
    send({ type: 'readFile', workspace: 0, path: '../../../../etc/hostname', rid: 43 });
    const esc = await next((m) => m.type === 'error' && m.rid === 43);
    assert.match(esc.message, /工作区以外|不存在/);

    // 终端默认关闭
    send({ type: 'runCommand', workspace: 0, command: 'echo hi', rid: 44 });
    const term = await next((m) => m.type === 'error' && m.rid === 44);
    assert.match(term.message, /allow-terminal/);

    // Git：不是仓库时返回 isRepo=false
    send({ type: 'gitChanges', workspace: 0, rid: 45 });
    const gc = await next((m) => m.type === 'gitChanges' && m.rid === 45);
    assert.strictEqual(typeof gc.isRepo, 'boolean');
    await new Promise((r) => setTimeout(r, 700));
    const meta = JSON.parse(fs.readFileSync(path.join(cfg, 'sessions.json'), 'utf8'));
    assert.strictEqual(meta[sid].title, '改个名');

    // 图片：发出去后记录里只留编号，能按编号取回
    const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64');
    send({ type: 'prompt', sessionId: sid, text: '看图', images: [{ mimeType: 'image/png', data: png.toString('base64') }], rid: 50 });
    const imgUpd = await next((m) => m.type === 'update' && m.update.content && m.update.content.type === 'image');
    const imageId = imgUpd.update.content.imageId;
    assert.match(imageId, /^[0-9a-f]{64}$/);
    assert.ok(!imgUpd.update.content.data, '记录里不该带图片数据');
    const p3 = await next((m) => m.type === 'permissionRequest');
    send({ type: 'permission', requestId: p3.requestId, optionId: 'allow' });
    await next((m) => m.type === 'turnEnded');
    send({ type: 'getImage', imageId, rid: 51 });
    const got = await next((m) => m.type === 'image' && m.rid === 51);
    assert.strictEqual(Buffer.from(got.data, 'base64').equals(png), true);
    send({ type: 'getImage', imageId: '../../etc/passwd', rid: 52 });
    await next((m) => m.type === 'error' && m.rid === 52);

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
