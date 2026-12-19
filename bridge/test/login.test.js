'use strict';
// 手机上完成 agy login --no-browser：桥接把链接推给手机，手机把授权码写回去。
const path = require('path');
const os = require('os');
const fs = require('fs');
const assert = require('assert');
const { spawn } = require('child_process');
const WebSocket = require('ws');
const { seal, Opener, fromB64url } = require('../src/crypto');

if (process.platform === 'win32') { console.log('Windows 上跳过登录测试'); process.exit(0); }
try { fs.unlinkSync(path.join(os.tmpdir(), 'orbit-fake-agy-login')); } catch (_) { /* 没有就算了 */ }
const port = 22765 + Math.floor(Math.random() * 1000);
const cfg = fs.mkdtempSync(path.join(os.tmpdir(), 'orbit-login-'));
const mock = path.join(__dirname, 'mock-agent.js');
const fakeAgy = path.join(__dirname, 'fake-agy.js');
const bridge = spawn(process.execPath, [path.join(__dirname, '..', 'src', 'bridge.js'),
  '--port', String(port), '--host', '127.0.0.1', '--no-qr', '--config-dir', cfg, '-w', cfg, '--agy-bin', fakeAgy,
  '--agent-cmd', `"${process.execPath}" "${mock}"`], { stdio: ['ignore', 'pipe', 'inherit'] });
let out = '';
bridge.stdout.on('data', (d) => { out += d; });
const waitFor = (pred, ms = 15000) => new Promise((res, rej) => {
  const t0 = Date.now();
  const tick = () => { const v = pred(); if (v) return res(v); if (Date.now() - t0 > ms) return rej(new Error('timeout')); setTimeout(tick, 50); };
  tick();
});
(async () => {
  try {
    const link = await waitFor(() => (out.match(/orbit:\/\/pair\?\S+/) || [])[0]);
    const key = fromB64url(link.split('#k=')[1]);
    const ws = new WebSocket(`ws://127.0.0.1:${port}`);
    const opener = new Opener(key);
    const inbox = [];
    ws.on('message', (d) => inbox.push(opener.open(d.toString())));
    await new Promise((r) => ws.on('open', r));
    const send = (m) => ws.send(seal(key, m));
    const next = (pred) => waitFor(() => { const i = inbox.findIndex(pred); return i >= 0 ? inbox.splice(i, 1)[0] : null; });
    send({ type: 'hello', rid: 1 });
    const w = await next((m) => m.type === 'welcome');
    assert.strictEqual(w.features.phoneLogin, true);
    send({ type: 'loginStatus', rid: 2 });
    assert.strictEqual((await next((m) => m.type === 'loginStatus')).signedIn, false);
    send({ type: 'loginStart', rid: 3 });
    await next((m) => m.type === 'loginStarted');
    await waitFor(() => inbox.filter((m) => m.type === 'loginOutput').map((m) => m.data).join('').includes('https://accounts.example.com'));
    send({ type: 'loginInput', text: 'GOODCODE', rid: 4 });
    const exit = await next((m) => m.type === 'loginExit');
    assert.strictEqual(exit.code, 0);
    send({ type: 'loginStatus', rid: 5 });
    assert.strictEqual((await next((m) => m.type === 'loginStatus' && m.rid === 5)).signedIn, true);
    console.log('手机登录测试通过 ✔');
    bridge.kill(); process.exit(0);
  } catch (e) {
    console.error('手机登录测试失败：', e, out); bridge.kill(); process.exit(1);
  }
})();
