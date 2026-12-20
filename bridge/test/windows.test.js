'use strict';
// 在 Windows 实测里发现的问题：选错网卡、跨连接重放、loadSession 失败清空记录、中文文件名、根目录工作区、端口被占用。
const path = require('path');
const os = require('os');
const fs = require('fs');
const net = require('net');
const assert = require('assert');
const { spawn, execFileSync } = require('child_process');
const WebSocket = require('ws');
const { seal, Opener, fromB64url } = require('../src/crypto');
const { guessLanAddress, parsePorcelainZ, isInside } = require('../src/bridge');

// ---------- 纯函数
const v4 = (address) => [{ family: 'IPv4', internal: false, address }];
assert.strictEqual(guessLanAddress({
  xray_tun: v4('172.18.0.1'), 'vEthernet (WSL)': v4('172.25.192.1'), '以太网 2': v4('169.254.10.2'),
  'WLAN 2': v4('192.168.50.32'), Loopback: [{ family: 'IPv4', internal: true, address: '127.0.0.1' }],
}), '192.168.50.32', '要跳过 tun / WSL / 169.254，选 WLAN');
assert.strictEqual(guessLanAddress({ eth0: v4('192.168.1.5'), Tailscale: v4('100.101.102.103') }), '100.101.102.103');
assert.strictEqual(guessLanAddress({ eth0: v4('192.168.1.5'), ppp0: v4('100.20.0.1') }), '192.168.1.5', '100.x 但不在 100.64/10 或不是 Tailscale 网卡');
assert.strictEqual(guessLanAddress({ docker0: v4('172.17.0.1') }), '127.0.0.1');

assert.deepStrictEqual(parsePorcelainZ(' M 中文文件.txt\0R  new name.txt\0old name.txt\0?? a b/c.txt\0'), [
  { status: 'M', path: '中文文件.txt' },
  { status: 'R', path: 'new name.txt', from: 'old name.txt' },
  { status: '??', path: 'a b/c.txt' },
]);
if (process.platform !== 'win32') {
  assert.ok(isInside('/', '/tmp'), '工作区是根目录时子目录要能访问');
  assert.ok(!isInside('/home/a', '/home/ab'));
}

// ---------- 起一个真的桥接
const port = 25765 + Math.floor(Math.random() * 1000);
const cfg = fs.mkdtempSync(path.join(os.tmpdir(), 'orbit-win-'));
const ws0 = fs.mkdtempSync(path.join(os.tmpdir(), 'orbit-winws-'));
const mock = path.join(__dirname, 'mock-agent.js');
const waitFor = (pred, ms = 15000) => new Promise((res, rej) => {
  const t0 = Date.now();
  const tick = () => { const v = pred(); if (v) return res(v); if (Date.now() - t0 > ms) return rej(new Error('timeout')); setTimeout(tick, 50); };
  tick();
});
const bridgeArgs = (p, extra = []) => [path.join(__dirname, '..', 'src', 'bridge.js'),
  '--port', String(p), '--no-qr', '--config-dir', cfg, '-w', ws0, '--agent-cmd', `"${process.execPath}" "${mock}"`, ...extra];

let b;
async function open(key) {
  const ws = new WebSocket(`ws://127.0.0.1:${port}`);
  const opener = new Opener(key);
  const inbox = [];
  ws.on('message', (d) => inbox.push(opener.open(d.toString())));
  await new Promise((r, j) => { ws.on('open', r); ws.on('error', j); });
  const closed = new Promise((r) => ws.on('close', r));
  const next = (pred) => waitFor(() => { const i = inbox.findIndex(pred); return i >= 0 ? inbox.splice(i, 1)[0] : null; });
  return { ws, next, closed, inbox };
}

(async () => {
  try {
    // 中文文件名的 git 仓库
    execFileSync('git', ['init', '-q'], { cwd: ws0 });
    fs.writeFileSync(path.join(ws0, '中文文件.txt'), 'hi\n');

    b = spawn(process.execPath, bridgeArgs(port, ['--host', '127.0.0.1']), { stdio: ['ignore', 'pipe', 'inherit'] });
    b.out = ''; b.stdout.on('data', (d) => { b.out += d; });
    const link = await waitFor(() => (b.out.match(/orbit:\/\/pair\?\S+/) || [])[0]);
    const key = fromB64url(link.split('#k=')[1]);

    // 1. 同一帧换个连接重发要被拒绝
    const frame = seal(key, { type: 'ping', rid: 1 });
    const a = await open(key);
    a.ws.send(frame);
    await a.next((m) => m.type === 'pong');
    const c2 = await open(key);
    c2.ws.send(frame);
    await c2.closed;
    assert.ok(!c2.inbox.some((m) => m.type === 'pong'), '重放的帧在新连接上不该被执行');

    // 2. loadSession 失败时不能清空电脑上的记录
    const sid = 'fail_abc';
    fs.mkdirSync(path.join(cfg, 'history'), { recursive: true });
    const line = JSON.stringify({ kind: 'update', update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '旧内容' } }, at: 1 });
    fs.writeFileSync(path.join(cfg, 'history', sid + '.jsonl'), line + '\n');
    const send = (m) => a.ws.send(seal(key, m));
    send({ type: 'hello', rid: 2 });
    await a.next((m) => m.type === 'welcome');
    send({ type: 'loadSession', sessionId: sid, workspace: ws0, rid: 3 });
    const err = await a.next((m) => m.type === 'error' && m.rid === 3);
    assert.match(err.message, /not found/);
    send({ type: 'history', sessionId: sid, rid: 4 });
    const h = await a.next((m) => m.type === 'history' && m.rid === 4);
    assert.strictEqual(h.events.length, 1, 'load 失败后记录应该原样保留');
    assert.strictEqual(fs.readFileSync(path.join(cfg, 'history', sid + '.jsonl'), 'utf8').trim(), line);

    // 3. 没有本地记录的会话 load 成功后，重放的内容要记下来
    send({ type: 'loadSession', sessionId: 'sess_remote', workspace: ws0, rid: 5 });
    await a.next((m) => m.type === 'sessionLoaded' && m.rid === 5);
    send({ type: 'history', sessionId: 'sess_remote', rid: 6 });
    const h2 = await a.next((m) => m.type === 'history' && m.rid === 6);
    assert.ok(h2.events.some((e) => e.update && e.update.content && e.update.content.text === '（重放的旧记录）'));

    // 4. 中文文件名不被转义
    send({ type: 'gitChanges', workspace: ws0, rid: 7 });
    const g = await a.next((m) => m.type === 'gitChanges' && m.rid === 7);
    assert.deepStrictEqual(g.files, [{ status: '??', path: '中文文件.txt' }]);

    // 5. 端口被占用时，监听 0.0.0.0 要报错退出
    const p2 = port + 1;
    const blocker = net.createServer().listen(p2, '127.0.0.1');
    await new Promise((r) => blocker.once('listening', r));
    const b2 = spawn(process.execPath, bridgeArgs(p2), { stdio: ['ignore', 'pipe', 'pipe'] });
    let err2 = ''; b2.stderr.on('data', (d) => { err2 += d; });
    const code = await new Promise((r) => b2.once('exit', r));
    blocker.close();
    assert.strictEqual(code, 1);
    assert.match(err2, /端口已经被别的程序占用/);

    console.log('Windows 问题回归测试通过 ✔');
    b.kill(); process.exit(0);
  } catch (e) {
    console.error('Windows 问题回归测试失败：', e, b && b.out); if (b) b.kill(); process.exit(1);
  }
})();
