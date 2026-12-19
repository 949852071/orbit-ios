'use strict';
// TLS 模式测试：用自签证书起 wss，确认配对链接带 u=wss://，加密握手能走通。
const path = require('path');
const os = require('os');
const fs = require('fs');
const assert = require('assert');
const { spawn, execFileSync } = require('child_process');
const WebSocket = require('ws');
const { seal, Opener, fromB64url } = require('../src/crypto');

let openssl = true;
try { execFileSync('openssl', ['version'], { stdio: 'ignore' }); } catch (_) { openssl = false; }
if (!openssl) { console.log('没有 openssl，跳过 TLS 测试'); process.exit(0); }

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'orbit-tls-'));
const cert = path.join(dir, 'cert.pem');
const key = path.join(dir, 'key.pem');
execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', key, '-out', cert,
  '-days', '1', '-subj', '/CN=localhost'], { stdio: 'ignore' });

const port = 20765 + Math.floor(Math.random() * 1000);
const mock = path.join(__dirname, 'mock-agent.js');
const bridge = spawn(process.execPath, [path.join(__dirname, '..', 'src', 'bridge.js'),
  '--port', String(port), '--host', '127.0.0.1', '--no-qr', '--config-dir', dir, '-w', dir,
  '--tls-cert', cert, '--tls-key', key, '--agent-cmd', `"${process.execPath}" "${mock}"`], { stdio: ['ignore', 'pipe', 'inherit'] });
let out = '';
bridge.stdout.on('data', (d) => { out += d; });
const waitFor = (pred, ms = 8000) => new Promise((res, rej) => {
  const t0 = Date.now();
  const tick = () => { const v = pred(); if (v) return res(v); if (Date.now() - t0 > ms) return rej(new Error('timeout')); setTimeout(tick, 50); };
  tick();
});

(async () => {
  try {
    const link = await waitFor(() => (out.match(/orbit:\/\/pair\?\S+/) || [])[0]);
    const q = new URL(link.replace('orbit://', 'http://')).searchParams;
    assert.strictEqual(q.get('u'), `wss://127.0.0.1:${port}`);
    const k = fromB64url(link.split('#k=')[1]);
    const ws = new WebSocket(q.get('u'), { rejectUnauthorized: false });
    const opener = new Opener(k);
    const got = new Promise((res) => ws.on('message', (d) => res(opener.open(d.toString()))));
    await new Promise((r) => ws.on('open', r));
    ws.send(seal(k, { type: 'hello', rid: 1 }));
    const w = await got;
    assert.strictEqual(w.type, 'welcome');
    console.log('TLS 测试通过 ✔');
    bridge.kill(); process.exit(0);
  } catch (e) {
    console.error('TLS 测试失败：', e, out); bridge.kill(); process.exit(1);
  }
})();
