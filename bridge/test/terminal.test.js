'use strict';
// 开了 --allow-terminal 时，命令在工作区里运行并把输出推给手机。
const path = require('path');
const os = require('os');
const fs = require('fs');
const assert = require('assert');
const { spawn } = require('child_process');
const WebSocket = require('ws');
const { seal, Opener, fromB64url } = require('../src/crypto');

const port = 21765 + Math.floor(Math.random() * 1000);
const cfg = fs.mkdtempSync(path.join(os.tmpdir(), 'orbit-term-'));
const ws0 = fs.mkdtempSync(path.join(os.tmpdir(), 'orbit-termws-'));
fs.writeFileSync(path.join(ws0, 'marker.txt'), 'x');
const mock = path.join(__dirname, 'mock-agent.js');
const bridge = spawn(process.execPath, [path.join(__dirname, '..', 'src', 'bridge.js'),
  '--port', String(port), '--host', '127.0.0.1', '--no-qr', '--config-dir', cfg, '-w', ws0, '--allow-terminal',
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
    assert.strictEqual(w.features.terminal, true);
    const cmd = process.platform === 'win32' ? 'Get-ChildItem -Name' : 'ls';
    send({ type: 'runCommand', workspace: 0, command: cmd, rid: 2 });
    const started = await next((m) => m.type === 'commandStarted');
    await next((m) => m.type === 'terminalExit' && m.runId === started.runId);
    const text = inbox.filter((m) => m.type === 'terminalOutput').map((m) => m.data).join('');
    assert.match(text, /marker\.txt/);
    console.log('终端测试通过 ✔');
    bridge.kill(); process.exit(0);
  } catch (e) {
    console.error('终端测试失败：', e, out); bridge.kill(); process.exit(1);
  }
})();
