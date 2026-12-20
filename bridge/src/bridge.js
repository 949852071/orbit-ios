#!/usr/bin/env node
'use strict';
/*
 * Orbit Bridge — 电脑端桥接程序
 *
 * 它在电脑上启动 Antigravity CLI 的官方 ACP 服务（`agy acp`，JSON-RPC over stdio），
 * 再开一个 WebSocket 端口，让 iPhone 上的 Orbit App 通过 AES-256-GCM 加密的消息
 * 新建/恢复会话、发送提示、实时看代理输出、批准或拒绝工具调用、取消运行、触发登录。
 *
 * 用法见 ../README.md。
 */
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { spawn, execFile } = require('child_process');
const https = require('https');
const net = require('net');
const { StringDecoder } = require('string_decoder');
const { WebSocketServer } = require('ws');
const { seal, Opener, b64url } = require('./crypto');

const VERSION = require('../package.json').version;
// 手机和电脑之间消息格式的版本。改了不兼容的地方就加 1，App 发现不一致会提示更新。
const PROTOCOL = 3; // v0.4 只加了会话记录存盘，格式没变

// ---------------------------------------------------------------- 参数
function parseArgs(argv) {
  const opts = {
    port: Number(process.env.ORBIT_PORT || 8765),
    host: process.env.ORBIT_HOST || '0.0.0.0',
    name: process.env.ORBIT_NAME || os.hostname(),
    workspaces: [],
    agentCmd: process.env.ORBIT_AGENT_CMD || 'agy acp',
    advertise: process.env.ORBIT_ADVERTISE_HOST || '',
    publicUrl: process.env.ORBIT_PUBLIC_URL || '',
    tlsCert: process.env.ORBIT_TLS_CERT || '',
    tlsKey: process.env.ORBIT_TLS_KEY || '',
    configDir: process.env.ORBIT_CONFIG_DIR || path.join(os.homedir(), '.orbit-bridge'),
    rotateKey: false,
    noQr: false,
    allowTerminal: process.env.ORBIT_ALLOW_TERMINAL === '1',
    printPair: false,
    agyBin: process.env.ORBIT_AGY_BIN || '',
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const next = () => {
      if (i + 1 >= argv.length) die(`${a} 需要一个值`);
      return argv[++i];
    };
    switch (a) {
      case '-p': case '--port': opts.port = Number(next()); break;
      case '--host': opts.host = next(); break;
      case '-n': case '--name': opts.name = next(); break;
      case '-w': case '--workspace': opts.workspaces.push(next()); break;
      case '--agent-cmd': opts.agentCmd = next(); break;
      case '--advertise': opts.advertise = next(); break;
      case '--public-url': opts.publicUrl = next(); break;
      case '--tls-cert': opts.tlsCert = next(); break;
      case '--tls-key': opts.tlsKey = next(); break;
      case '--config-dir': opts.configDir = next(); break;
      case '--rotate-key': opts.rotateKey = true; break;
      case '--no-qr': opts.noQr = true; break;
      case '--allow-terminal': opts.allowTerminal = true; break;
      case '--print-pair': opts.printPair = true; break;
      case '--agy-bin': opts.agyBin = next(); break;
      case '-v': case '--version': console.log(VERSION); process.exit(0); break;
      case '-h': case '--help': printHelp(); process.exit(0); break;
      default: die(`不认识的参数：${a}（用 --help 查看用法）`);
    }
  }
  if (process.env.ORBIT_WORKSPACES && opts.workspaces.length === 0) {
    opts.workspaces = process.env.ORBIT_WORKSPACES.split(path.delimiter).filter(Boolean);
  }
  if (opts.workspaces.length === 0) opts.workspaces.push(process.cwd());
  opts.workspaces = opts.workspaces.map((w) => path.resolve(w.replace(/^~(?=$|\/|\\)/, os.homedir())));
  for (const w of opts.workspaces) {
    if (!fs.existsSync(w) || !fs.statSync(w).isDirectory()) die(`工作区不存在或不是文件夹：${w}`);
  }
  if (!Number.isInteger(opts.port) || opts.port < 1 || opts.port > 65535) die('端口无效');
  if (!!opts.tlsCert !== !!opts.tlsKey) die('--tls-cert 和 --tls-key 要一起给');
  for (const f of [opts.tlsCert, opts.tlsKey]) if (f && !fs.existsSync(f)) die(`找不到证书文件：${f}`);
  if (opts.publicUrl && !/^wss?:\/\/[^/\s]+/i.test(opts.publicUrl)) die('--public-url 要以 ws:// 或 wss:// 开头');
  if (!opts.agyBin) {
    const first = splitCommand(opts.agentCmd)[0] || '';
    if (/^agy(\.exe|\.cmd)?$/i.test(path.basename(first))) opts.agyBin = first;
  }
  return opts;
}

function printHelp() {
  console.log(`Orbit Bridge ${VERSION} — 用 iPhone 远程控制 Antigravity CLI（agy acp）

用法：orbit-bridge [选项]

  -w, --workspace <目录>   允许手机打开的工作区，可写多次（默认当前目录）
  -p, --port <端口>        监听端口（默认 8765）
      --host <地址>        监听地址（默认 0.0.0.0；只在本机用可写 127.0.0.1）
  -n, --name <名字>        在手机上显示的电脑名（默认主机名）
      --advertise <地址>   写进配对二维码的地址，例如 Tailscale 的 100.x.x.x 或 MagicDNS 名
      --public-url <地址>  手机实际连接的完整地址，例如反向代理后的 wss://example.com/orbit
      --tls-cert <文件>    直接用 TLS 证书提供 wss://（配合 --tls-key，例如 Let's Encrypt 的 fullchain.pem）
      --tls-key <文件>     证书私钥（例如 privkey.pem）
      --agent-cmd <命令>   启动 ACP 代理的命令（默认 "agy acp"）
      --rotate-key         换一把新的配对密钥，旧手机全部失效
      --no-qr              不在终端里画二维码，只打印配对链接
      --allow-terminal     允许手机在工作区里直接运行终端命令（默认关闭，每次运行手机上还要确认）
      --print-pair         只显示配对二维码和链接，不启动（后台服务模式下重新配对用）
  -h, --help               显示帮助`);
}

function die(msg) {
  console.error(`错误：${msg}`);
  process.exit(1);
}

// ---------------------------------------------------------------- 密钥
function loadKey(opts) {
  fs.mkdirSync(opts.configDir, { recursive: true, mode: 0o700 });
  const file = path.join(opts.configDir, 'pairing.key');
  if (!opts.rotateKey && fs.existsSync(file)) {
    const key = Buffer.from(fs.readFileSync(file, 'utf8').trim(), 'base64');
    if (key.length === 32) return key;
  }
  const key = crypto.randomBytes(32);
  fs.writeFileSync(file, key.toString('base64') + '\n', { mode: 0o600 });
  try { fs.chmodSync(file, 0o600); } catch (_) { /* Windows */ }
  return key;
}

// 虚拟网卡、VPN/代理的 tun 网卡：手机一般连不到这些地址
const VIRTUAL_IFACE = /(^|[^a-z])(tun|tap|utun|wg|zt|veth|virbr|docker|br-|vethernet|wsl|hyper-v|vmware|vmnet|virtualbox|vbox|loopback|npcap|xray|clash|sing-?box|v2ray|wintun|meta|openvpn|anyconnect|forti|nordlynx)/i;
const PHYSICAL_IFACE = /^(en|eth|wl|wlan|wi-?fi|ethernet)|以太网|无线|wlan|wi-?fi|ethernet/i;

function ipv4ToInt(a) { return a.split('.').reduce((n, x) => (n << 8) + Number(x), 0) >>> 0; }
function inCidr(a, base, bits) {
  const mask = bits === 0 ? 0 : (~0 << (32 - bits)) >>> 0;
  return (ipv4ToInt(a) & mask) === (ipv4ToInt(base) & mask);
}
function isPrivateLan(a) {
  return inCidr(a, '192.168.0.0', 16) || inCidr(a, '10.0.0.0', 8) || inCidr(a, '172.16.0.0', 12);
}
function isTailscale(name, a) {
  return inCidr(a, '100.64.0.0', 10) && (/tailscale/i.test(name) || (process.platform === 'darwin' && /^utun/.test(name)));
}

/** 猜一个手机能连到的地址：Tailscale > 物理网卡上的局域网地址 > 其他局域网地址。 */
function guessLanAddress(ifaces = os.networkInterfaces()) {
  let best = null;
  for (const [name, list] of Object.entries(ifaces)) {
    for (const i of list || []) {
      if (i.family !== 'IPv4' && i.family !== 4) continue;
      if (i.internal || inCidr(i.address, '169.254.0.0', 16) || inCidr(i.address, '127.0.0.0', 8)) continue;
      let score;
      if (isTailscale(name, i.address)) score = 100;
      else if (VIRTUAL_IFACE.test(name)) continue;
      else if (isPrivateLan(i.address)) score = PHYSICAL_IFACE.test(name) ? 50 : 40;
      else score = 10;
      if (!best || score > best.score) best = { score, address: i.address };
    }
  }
  return best ? best.address : '127.0.0.1';
}

/** Windows 上路径不区分大小写。 */
function samePath(a, b) {
  return process.platform === 'win32' ? a.toLowerCase() === b.toLowerCase() : a === b;
}
function isInside(root, target) {
  if (samePath(root, target)) return true;
  const prefix = root.endsWith(path.sep) ? root : root + path.sep;
  return process.platform === 'win32'
    ? target.toLowerCase().startsWith(prefix.toLowerCase())
    : target.startsWith(prefix);
}

/** Windows 上 .cmd/.bat 不能直接 execFile（新版 Node 会报 EINVAL），要交给 cmd.exe。 */
function agySpawn(bin, args) {
  if (process.platform === 'win32' && /\.(cmd|bat)$/i.test(bin)) {
    return { file: `"${bin}" ${args.join(' ')}`, args: [], shell: true };
  }
  return { file: bin, args, shell: false };
}

/** git status --porcelain=v1 -z 的输出：每条 "XY 路径\0"，重命名/复制后面再跟一个 "旧路径\0"。 */
function parsePorcelainZ(out) {
  const parts = String(out || '').split('\0');
  const files = [];
  for (let i = 0; i < parts.length; i++) {
    const e = parts[i];
    if (e.length < 4) continue;
    const xy = e.slice(0, 2);
    const f = { status: xy.trim(), path: e.slice(3) };
    if (/[RC]/.test(xy)) { f.from = parts[i + 1] || ''; i++; }
    files.push(f);
  }
  return files;
}

/** 看本机这个端口是不是已经有别的程序在听（Windows 上 0.0.0.0 和 127.0.0.1 可以同时绑上，不会报错）。 */
function portInUse(port, host = '127.0.0.1') {
  return new Promise((resolve) => {
    const sock = net.connect({ port, host });
    const done = (v) => { sock.destroy(); resolve(v); };
    sock.setTimeout(800, () => done(false));
    sock.once('connect', () => done(true));
    sock.once('error', () => done(false));
  });
}

function splitCommand(cmd) {
  // 简单拆分，支持双引号包住带空格的路径
  const out = [];
  const re = /"([^"]*)"|(\S+)/g;
  let m;
  while ((m = re.exec(cmd))) out.push(m[1] !== undefined ? m[1] : m[2]);
  return out;
}

// ---------------------------------------------------------------- ACP 代理
/** 结束一个子进程和它拉起的所有进程。 */
function killTree(proc, signal = 'SIGTERM', group = false) {
  if (!proc || !proc.pid) return;
  if (process.platform === 'win32') {
    if (proc.exitCode === null && proc.signalCode === null) {
      execFile('taskkill', ['/PID', String(proc.pid), '/T', '/F'], { windowsHide: true }, () => {});
    }
    return;
  }
  // 代理在自己的进程组里：即使它本身已经退出，组里留下的子进程也要一起结束
  if (group) { try { process.kill(-proc.pid, signal); return; } catch (_) { /* 组里没人了 */ } }
  if (proc.exitCode !== null || proc.signalCode !== null) return;
  try { proc.kill(signal); } catch (_) { /* 已经退出了 */ }
}

class AcpAgent {
  constructor(cmdline, handlers) {
    this.cmdline = cmdline;
    this.handlers = handlers; // { onNotification, onRequest, onExit, onStderr }
    this.proc = null;
    this.nextId = 1;
    this.pending = new Map();
    this.buffer = '';
    this.init = null;
    this.starting = null;
  }

  get running() { return !!this.proc; }

  async ensureStarted() {
    if (this.proc && this.init) return this.init;
    if (this.starting) return this.starting;
    this.starting = this._start().finally(() => { this.starting = null; });
    return this.starting;
  }

  async _start() {
    const [cmd, ...args] = splitCommand(this.cmdline);
    if (!cmd) throw new Error('agent 命令为空');
    // Windows 上 agy 可能是 .cmd/.ps1 包装，交给 cmd.exe 解析整条命令（引号由调用方写好）
    const isWin = process.platform === 'win32';
    const proc = isWin
      ? spawn(this.cmdline, [], { stdio: ['pipe', 'pipe', 'pipe'], shell: true, env: process.env, windowsHide: true })
      : spawn(cmd, args, { stdio: ['pipe', 'pipe', 'pipe'], env: process.env, detached: true }); // 自己一个进程组，停的时候连子进程一起停
    this.proc = proc;
    this.buffer = '';
    proc.stdout.setEncoding('utf8');
    proc.stdout.on('data', (chunk) => this._onData(chunk));
    proc.stderr.setEncoding('utf8');
    proc.stderr.on('data', (s) => this.handlers.onStderr && this.handlers.onStderr(s));
    const exited = new Promise((resolve) => proc.once('exit', resolve));
    proc.once('error', (err) => {
      this._teardown(new Error(`无法启动 "${this.cmdline}"：${err.message}`));
    });
    proc.once('exit', (code, signal) => {
      this._teardown(new Error(`代理进程已退出（code=${code}, signal=${signal}）`));
      this.handlers.onExit && this.handlers.onExit(code, signal);
    });
    const initP = this.request('initialize', {
      protocolVersion: 1,
      clientCapabilities: {
        fs: { readTextFile: false, writeTextFile: false },
        terminal: false,
      },
      clientInfo: { name: 'orbit-bridge', title: 'Orbit Bridge', version: VERSION },
    });
    let timer;
    const guard = new Promise((_, rej) => {
      timer = setTimeout(() => rej(new Error('initialize 超时（30 秒）')), 30000);
      exited.then(() => rej(new Error(`"${this.cmdline}" 启动后退出了，请先在终端里运行一次确认能用`)));
    });
    guard.catch(() => {}); // 成功之后它再失败也不要紧
    try {
      const result = await Promise.race([initP, guard]);
      this.init = result || {};
      return this.init;
    } catch (e) {
      this.stop();
      throw e;
    } finally {
      clearTimeout(timer);
    }
  }

  _teardown(err) {
    if (!this.proc) return;
    this.proc = null;
    this.init = null;
    for (const { reject } of this.pending.values()) reject(err);
    this.pending.clear();
  }

  stop() {
    const proc = this.proc;
    if (!proc) return;
    killTree(proc, 'SIGTERM', true);
    // 代理或它的子进程不理 SIGTERM 的话，1.5 秒后强制结束，免得服务停不下来
    setTimeout(() => killTree(proc, 'SIGKILL', true), 1500).unref();
  }

  _onData(chunk) {
    this.buffer += chunk;
    let idx;
    while ((idx = this.buffer.indexOf('\n')) >= 0) {
      const line = this.buffer.slice(0, idx).trim();
      this.buffer = this.buffer.slice(idx + 1);
      if (!line) continue;
      let msg;
      try { msg = JSON.parse(line); } catch (_) {
        this.handlers.onStderr && this.handlers.onStderr(`[非 JSON 输出] ${line}\n`);
        continue;
      }
      this._dispatch(msg);
    }
  }

  _dispatch(msg) {
    if (msg.method && msg.id !== undefined && msg.id !== null) {
      // 代理发给客户端的请求
      Promise.resolve()
        .then(() => this.handlers.onRequest(msg.method, msg.params || {}, msg.id))
        .then((result) => this._write({ jsonrpc: '2.0', id: msg.id, result: result === undefined ? null : result }))
        .catch((err) => this._write({
          jsonrpc: '2.0', id: msg.id,
          error: { code: err.code || -32603, message: err.message || String(err) },
        }));
    } else if (msg.method) {
      this.handlers.onNotification(msg.method, msg.params || {});
    } else if (msg.id !== undefined) {
      const p = this.pending.get(msg.id);
      if (!p) return;
      this.pending.delete(msg.id);
      if (msg.error) {
        const e = new Error(msg.error.message || 'agent error');
        e.code = msg.error.code;
        e.data = msg.error.data;
        p.reject(e);
      } else p.resolve(msg.result);
    }
  }

  _write(obj) {
    if (!this.proc) return;
    this.proc.stdin.write(JSON.stringify(obj) + '\n');
  }

  request(method, params) {
    if (!this.proc) return Promise.reject(new Error('代理未运行'));
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this._write({ jsonrpc: '2.0', id, method, params });
    });
  }

  notify(method, params) {
    this._write({ jsonrpc: '2.0', method, params });
  }
}

// ---------------------------------------------------------------- 桥
class Bridge {
  constructor(opts, key) {
    this.opts = opts;
    this.key = key;
    // 所有连接共用一份 nonce 记录：截获的消息换个新连接重发也会被拒绝
    this.opener = new Opener(key);
    this.clients = new Set();
    this.sessions = new Map(); // sessionId -> { sessionId, workspace, title, busy, history: [] , updatedAt }
    this.permissions = new Map(); // requestId -> { resolve, sessionId, toolCall, options }
    this.failures = new Map(); // ip -> { count, until }
    this.agentLog = [];
    this.runs = new Map(); // runId -> child process（手机发起的终端命令）
    this.login = null;     // 正在进行的 agy login --no-browser
    this.metaFile = path.join(opts.configDir, 'sessions.json');
    this.historyDir = path.join(opts.configDir, 'history');
    this.imageDir = path.join(opts.configDir, 'images');
    for (const d of [this.historyDir, this.imageDir]) {
      try { fs.mkdirSync(d, { recursive: true, mode: 0o700 }); } catch (_) { /* 只读就算了 */ }
    }
    this.meta = {};
    try { this.meta = JSON.parse(fs.readFileSync(this.metaFile, 'utf8')) || {}; } catch (_) { this.meta = {}; }
    for (const [sid, m] of Object.entries(this.meta)) {
      if (m.workspace && !opts.workspaces.includes(m.workspace)) continue;
      this.sessions.set(sid, {
        sessionId: sid, workspace: m.workspace || null, title: m.title || '', busy: false, history: [],
        updatedAt: m.updatedAt || Date.now(), pinned: !!m.pinned, archived: !!m.archived, preview: m.preview || '',
        stale: true, // 桥接重启前的会话，要先 session/load 才能继续
      });
    }
    this.agent = new AcpAgent(opts.agentCmd, {
      onNotification: (m, p) => this.onAgentNotification(m, p),
      onRequest: (m, p) => this.onAgentRequest(m, p),
      onExit: (code) => this.onAgentExit(code),
      onStderr: (s) => this.onAgentStderr(s),
    });
  }

  // ---------- 代理事件
  onAgentStderr(s) {
    process.stderr.write(`[agent] ${s}`);
    for (const line of s.split('\n')) {
      if (!line.trim()) continue;
      this.agentLog.push(line);
      if (this.agentLog.length > 200) this.agentLog.shift();
    }
  }

  onAgentExit(code) {
    for (const s of this.sessions.values()) s.busy = false;
    for (const [rid, p] of this.permissions) {
      p.resolve({ outcome: { outcome: 'cancelled' } });
      this.permissions.delete(rid);
    }
    this.broadcast({ type: 'agentStatus', running: false, exitCode: code });
  }

  onAgentNotification(method, params) {
    if (method === 'session/update' && params.sessionId) {
      const s = this.ensureSession(params.sessionId);
      const update = params.update || {};
      // 桥接重启后自动恢复会话时，代理会把旧记录重放一遍；硬盘上已经有了，就不再重复记录和推送
      if (s.replaying) return;
      if (s.collecting) { s.collecting.push(params); return; }
      if (update.content && update.content.type === 'image' && update.content.data) {
        update.content = this.storeImageBlock(update.content);
      }
      if (update.sessionUpdate === 'session_info_update' && typeof update.title === 'string') {
        s.title = update.title;
      }
      if (update.sessionUpdate === 'agent_message_chunk' && update.content && typeof update.content.text === 'string') {
        s.previewBuf = ((s.previewBuf || '') + update.content.text).slice(-400);
      }
      if (update.sessionUpdate === 'usage_update') {
        const u = Object.assign({}, update); delete u.sessionUpdate;
        s.usage = u;
      }
      if (update.sessionUpdate === 'current_mode_update' && update.currentModeId) {
        this.applyModeId(s, update.currentModeId);
        this.broadcastConfig(s);
      }
      if (update.sessionUpdate === 'config_option_update' && Array.isArray(update.configOptions)) {
        s.configOptions = update.configOptions;
        this.broadcastConfig(s);
      }
      this.record(s, { kind: 'update', update });
      this.broadcast({ type: 'update', sessionId: s.sessionId, update });
    } else {
      this.broadcast({ type: 'agentNotification', method, params });
    }
  }

  onAgentRequest(method, params) {
    if (method === 'session/request_permission') {
      const requestId = crypto.randomUUID();
      const s = params.sessionId ? this.ensureSession(params.sessionId) : null;
      return new Promise((resolve) => {
        this.permissions.set(requestId, {
          resolve, sessionId: params.sessionId, toolCall: params.toolCall, options: params.options || [],
        });
        const evt = {
          type: 'permissionRequest', requestId, sessionId: params.sessionId,
          toolCall: params.toolCall || {}, options: params.options || [],
        };
        if (s) this.record(s, { kind: 'permission', requestId, toolCall: evt.toolCall, options: evt.options });
        this.broadcast(evt);
      });
    }
    const err = new Error(`客户端不支持 ${method}`);
    err.code = -32601;
    throw err;
  }

  ensureSession(sessionId, workspace) {
    let s = this.sessions.get(sessionId);
    if (!s) {
      s = { sessionId, workspace: workspace || null, title: '', busy: false, history: [], updatedAt: Date.now(),
        pinned: false, archived: false, preview: '' };
      this.sessions.set(sessionId, s);
      this.saveMeta();
    } else if (workspace && !s.workspace) { s.workspace = workspace; this.saveMeta(); }
    return s;
  }

  saveMeta() {
    clearTimeout(this.metaTimer);
    this.metaTimer = setTimeout(() => {
      const out = {};
      for (const s of this.sessions.values()) {
        out[s.sessionId] = { workspace: s.workspace, title: s.title, pinned: !!s.pinned, archived: !!s.archived,
          updatedAt: s.updatedAt, preview: s.preview || '' };
      }
      try { fs.writeFileSync(this.metaFile, JSON.stringify(out, null, 1), { mode: 0o600 }); } catch (_) { /* 写不进去就算了 */ }
    }, 500);
  }

  record(s, event) {
    event.at = Date.now();
    this.loadHistoryFromDisk(s);
    s.history.push(event);
    if (s.history.length > 3000) s.history.splice(0, s.history.length - 3000);
    s.updatedAt = event.at;
    s.historyLines = (s.historyLines || 0) + 1;
    const file = this.historyFile(s.sessionId);
    if (s.historyLines > 6000) {
      // 文件太长时只留最近 3000 条
      s.historyLines = s.history.length;
      // 用同步写，保证顺序；异步 appendFile 在 Windows 上会打乱先后
      try { fs.writeFileSync(file, s.history.map((e) => JSON.stringify(e)).join('\n') + '\n', { mode: 0o600 }); } catch (_) { /* 忽略 */ }
    } else {
      try { fs.appendFileSync(file, JSON.stringify(event) + '\n', { mode: 0o600 }); } catch (_) { /* 忽略 */ }
    }
  }

  /** 把图片存到 ~/.orbit-bridge/images，记录里只留编号，避免记录文件和推送变得很大。 */
  storeImage(base64, mimeType) {
    const buf = Buffer.from(String(base64 || ''), 'base64');
    if (!buf.length) return null;
    const id = crypto.createHash('sha256').update(buf).digest('hex');
    const file = path.join(this.imageDir, id);
    if (!fs.existsSync(file)) {
      try { fs.writeFileSync(file, buf, { mode: 0o600 }); } catch (_) { return null; }
    }
    return { id, mimeType: mimeType || 'image/jpeg', size: buf.length };
  }

  storeImageBlock(block) {
    const saved = this.storeImage(block.data, block.mimeType);
    if (!saved) return { type: 'text', text: '[图片]' };
    return { type: 'image', mimeType: saved.mimeType, imageId: saved.id };
  }

  historyFile(sessionId) {
    return path.join(this.historyDir, String(sessionId).replace(/[^A-Za-z0-9._-]/g, '_') + '.jsonl');
  }

  /** 桥接重启后第一次用到某个会话时，从硬盘读回它的记录。 */
  loadHistoryFromDisk(s) {
    if (s.diskLoaded) return;
    s.diskLoaded = true;
    if (s.history.length) return;
    let text = '';
    try { text = fs.readFileSync(this.historyFile(s.sessionId), 'utf8'); } catch (_) { return; }
    const lines = text.split('\n').filter(Boolean);
    s.historyLines = lines.length;
    const events = [];
    for (const l of lines.slice(-3000)) { try { events.push(JSON.parse(l)); } catch (_) { /* 坏行跳过 */ } }
    s.history = events;
  }

  /** 桥接重启前的会话，发消息前先让代理恢复它。 */
  async resumeIfStale(s) {
    if (!s.stale) return;
    const caps = (this.agent.init && this.agent.init.agentCapabilities) || {};
    if (!caps.loadSession) {
      throw new Error('电脑重启后代理没法恢复这个旧会话，记录还能看，要继续请新建一个会话');
    }
    this.loadHistoryFromDisk(s);
    s.replaying = s.history.length > 0;
    try {
      const res = await this.agent.request('session/load', { sessionId: s.sessionId, cwd: s.workspace || this.opts.workspaces[0], mcpServers: [] });
      this.applyNewSessionResult(s, res);
      s.stale = false;
    } finally {
      s.replaying = false;
    }
  }

  applyModeId(s, modeId) {
    if (s.modes) s.modes = Object.assign({}, s.modes, { currentModeId: modeId });
    if (Array.isArray(s.configOptions)) {
      s.configOptions = s.configOptions.map((o) => (o.category === 'mode' ? Object.assign({}, o, { currentValue: modeId }) : o));
    }
  }

  applyNewSessionResult(s, res) {
    if (!res) return;
    if (res.modes) s.modes = res.modes;
    if (Array.isArray(res.configOptions)) s.configOptions = res.configOptions;
    if (res.models) s.models = res.models;
  }

  sessionConfig(s) {
    return { modes: s.modes || null, configOptions: s.configOptions || null, models: s.models || null };
  }

  broadcastConfig(s) {
    this.broadcast(Object.assign({ type: 'sessionConfig', sessionId: s.sessionId }, this.sessionConfig(s)));
  }

  sessionSummary(s) {
    return {
      sessionId: s.sessionId, workspace: s.workspace, title: s.title, busy: s.busy, updatedAt: s.updatedAt,
      pinned: !!s.pinned, archived: !!s.archived, preview: s.preview || '', usage: s.usage || null, stale: !!s.stale,
    };
  }

  // ---------- 文件、Git、终端（都限制在允许的工作区里）
  safePath(workspace, rel) {
    const root = fs.realpathSync(this.resolveWorkspace(workspace));
    const target = path.resolve(root, String(rel || '.'));
    let real;
    try { real = fs.realpathSync(target); } catch (_) { throw new Error('文件不存在'); }
    if (!isInside(root, real)) throw new Error('不能访问工作区以外的文件');
    return { root, real };
  }

  runGit(cwd, args) {
    return new Promise((resolve) => {
      execFile('git', args, { cwd, maxBuffer: 4 * 1024 * 1024, windowsHide: true }, (err, stdout) => {
        resolve(err ? null : String(stdout));
      });
    });
  }

  // ---------- 网络
  broadcast(msg) {
    for (const c of this.clients) this.send(c, msg);
  }

  send(client, msg) {
    if (client.ws.readyState !== 1) return;
    client.ws.send(seal(this.key, msg));
  }

  isBanned(ip) {
    const f = this.failures.get(ip);
    return !!(f && f.until > Date.now());
  }

  noteFailure(ip) {
    const f = this.failures.get(ip) || { count: 0, until: 0 };
    f.count += 1;
    if (f.count >= 10) { f.until = Date.now() + 10 * 60 * 1000; f.count = 0; }
    this.failures.set(ip, f);
  }

  listen() {
    const maxPayload = 32 * 1024 * 1024;
    const onError = (e) => die(`监听 ${this.opts.host}:${this.opts.port} 失败：${e.message}`);
    let wss;
    if (this.opts.tlsCert) {
      const server = https.createServer({
        cert: fs.readFileSync(this.opts.tlsCert),
        key: fs.readFileSync(this.opts.tlsKey),
      });
      wss = new WebSocketServer({ server, maxPayload });
      server.on('error', onError);
      server.listen(this.opts.port, this.opts.host, () => this.printPairing());
      this.server = server;
    } else {
      wss = new WebSocketServer({ host: this.opts.host, port: this.opts.port, maxPayload });
      wss.on('listening', () => this.printPairing());
      wss.on('error', onError);
    }
    wss.on('connection', (ws, req) => this.onConnection(ws, req));
    this.wss = wss;
  }

  connectUrl(host) {
    if (this.opts.publicUrl) return this.opts.publicUrl;
    if (this.opts.tlsCert) {
      const h = host.includes(':') && !host.startsWith('[') ? `[${host}]` : host;
      return `wss://${h}:${this.opts.port}`;
    }
    return '';
  }

  onConnection(ws, req) {
    const ip = req.socket.remoteAddress || '?';
    if (this.isBanned(ip)) { ws.close(1008, 'banned'); return; }
    const client = { ws, ip, authed: false };
    const authTimer = setTimeout(() => { if (!client.authed) ws.close(1008, 'auth timeout'); }, 10000);
    ws.on('message', (data) => {
      let msg;
      try {
        msg = this.opener.open(data.toString());
      } catch (e) {
        this.noteFailure(ip);
        ws.close(1008, 'bad frame');
        return;
      }
      if (!client.authed) {
        client.authed = true;
        clearTimeout(authTimer);
        this.clients.add(client);
        this.failures.delete(ip);
        console.log(`[orbit] 手机已连接：${ip}`);
      }
      this.handleClient(client, msg).catch((e) => {
        this.send(client, { type: 'error', rid: msg && msg.rid, message: e.message, code: e.code, data: e.data });
      });
    });
    ws.on('close', () => {
      clearTimeout(authTimer);
      if (this.clients.delete(client)) console.log(`[orbit] 手机已断开：${ip}`);
    });
    ws.on('error', () => {});
  }

  resolveWorkspace(ws) {
    if (ws === undefined || ws === null || ws === '') return this.opts.workspaces[0];
    if (typeof ws === 'number') {
      const w = this.opts.workspaces[ws];
      if (!w) throw new Error('工作区编号无效');
      return w;
    }
    const abs = path.resolve(String(ws));
    const hit = this.opts.workspaces.find((w) => samePath(w, abs));
    if (!hit) throw new Error('这个文件夹不在允许的工作区列表里');
    return hit;
  }

  async handleClient(client, msg) {
    if (!msg || typeof msg.type !== 'string') throw new Error('消息格式不对');
    const rid = msg.rid;
    const reply = (obj) => this.send(client, Object.assign({ rid }, obj));
    switch (msg.type) {
      case 'hello': {
        let init = null; let agentError = null;
        try { init = await this.agent.ensureStarted(); } catch (e) { agentError = e.message; }
        reply({
          type: 'welcome',
          bridge: { name: this.opts.name, version: VERSION, protocol: PROTOCOL, platform: process.platform },
          agent: {
            running: this.agent.running && !!init,
            error: agentError,
            info: init && init.agentInfo,
            capabilities: init && init.agentCapabilities,
            authMethods: (init && init.authMethods) || [],
          },
          workspaces: this.opts.workspaces,
          features: { terminal: !!this.opts.allowTerminal, files: true, git: true, phoneLogin: !!this.opts.agyBin },
          sessions: [...this.sessions.values()].map((s) => this.sessionSummary(s)),
          pendingPermissions: [...this.permissions.entries()].map(([requestId, p]) => ({
            requestId, sessionId: p.sessionId, toolCall: p.toolCall || {}, options: p.options,
          })),
        });
        return;
      }
      case 'ping':
        reply({ type: 'pong' });
        return;
      case 'getImage': {
        const id = String(msg.imageId || '');
        if (!/^[0-9a-f]{64}$/.test(id)) throw new Error('图片编号不对');
        let data;
        try { data = fs.readFileSync(path.join(this.imageDir, id)); } catch (_) { throw new Error('电脑上找不到这张图片'); }
        reply({ type: 'image', imageId: id, data: data.toString('base64') });
        return;
      }
      case 'agentLog':
        reply({ type: 'agentLog', lines: this.agentLog.slice(-100) });
        return;
      case 'restartAgent':
        this.agent.stop();
        await new Promise((r) => setTimeout(r, 500));
        await this.agent.ensureStarted();
        reply({ type: 'agentStatus', running: true });
        return;
      case 'authenticate': {
        await this.agent.ensureStarted();
        const res = await this.agent.request('authenticate', { methodId: String(msg.methodId || '') });
        reply({ type: 'authenticated', result: res || {} });
        return;
      }
      case 'logout': {
        await this.agent.ensureStarted();
        const res = await this.agent.request('logout', {});
        reply({ type: 'loggedOut', result: res || {} });
        return;
      }
      case 'listSessions': {
        const init = await this.agent.ensureStarted();
        let remote = [];
        const caps = (init && init.agentCapabilities) || {};
        if (caps.sessionCapabilities && caps.sessionCapabilities.list) {
          try {
            const res = await this.agent.request('session/list', {});
            remote = (res && res.sessions) || [];
          } catch (_) { remote = []; }
        }
        reply({
          type: 'sessions',
          sessions: [...this.sessions.values()].map((s) => this.sessionSummary(s)),
          remote: remote.filter((r) => !r.cwd || this.opts.workspaces.some((w) => samePath(w, path.resolve(r.cwd)))),
        });
        return;
      }
      case 'newSession': {
        await this.agent.ensureStarted();
        const cwd = this.resolveWorkspace(msg.workspace);
        const res = await this.agent.request('session/new', { cwd, mcpServers: [] });
        const s = this.ensureSession(res.sessionId, cwd);
        this.applyNewSessionResult(s, res);
        reply(Object.assign({ type: 'sessionCreated', session: this.sessionSummary(s) }, this.sessionConfig(s)));
        this.broadcast({ type: 'sessionsChanged' });
        return;
      }
      case 'loadSession': {
        await this.agent.ensureStarted();
        const cwd = this.resolveWorkspace(msg.workspace);
        const s = this.ensureSession(String(msg.sessionId), cwd);
        // 电脑上已经有记录就保留它（比代理重放的更全），重放的内容丢掉；
        // 没有记录才用重放的内容，而且要等 session/load 成功后再记下来，失败了什么都不动
        this.loadHistoryFromDisk(s);
        const keepLocal = s.history.length > 0;
        if (keepLocal) s.replaying = true; else s.collecting = [];
        let res;
        let collected = [];
        try {
          res = await this.agent.request('session/load', { sessionId: s.sessionId, cwd, mcpServers: [] });
        } finally {
          collected = s.collecting || [];
          s.replaying = false;
          s.collecting = null;
        }
        s.stale = false;
        this.applyNewSessionResult(s, res);
        for (const p of collected) this.onAgentNotification('session/update', p);
        reply(Object.assign({ type: 'sessionLoaded', session: this.sessionSummary(s) }, this.sessionConfig(s)));
        return;
      }
      case 'history': {
        const s = this.sessions.get(String(msg.sessionId));
        if (!s) throw new Error('找不到这个会话');
        this.loadHistoryFromDisk(s);
        reply(Object.assign({ type: 'history', sessionId: s.sessionId, events: s.history, busy: s.busy }, this.sessionConfig(s)));
        return;
      }
      case 'prompt': {
        await this.agent.ensureStarted();
        const s = this.sessions.get(String(msg.sessionId));
        if (!s) throw new Error('找不到这个会话');
        if (s.busy) throw new Error('代理还在处理上一条，先等它结束或取消');
        await this.resumeIfStale(s);
        const blocks = [];
        if (msg.text) blocks.push({ type: 'text', text: String(msg.text) });
        for (const img of msg.images || []) {
          blocks.push({ type: 'image', mimeType: String(img.mimeType || 'image/jpeg'), data: String(img.data || '') });
        }
        if (blocks.length === 0) throw new Error('提示是空的');
        s.busy = true;
        const userEvts = [];
        if (msg.text) userEvts.push({ sessionUpdate: 'user_message_chunk', content: { type: 'text', text: String(msg.text) } });
        for (const img of msg.images || []) {
          userEvts.push({ sessionUpdate: 'user_message_chunk', content: this.storeImageBlock(img) });
        }
        for (const userEvt of userEvts) {
          this.record(s, { kind: 'update', update: userEvt, local: true });
          this.broadcast({ type: 'update', sessionId: s.sessionId, update: userEvt, local: true });
        }
        this.broadcast({ type: 'turnStarted', sessionId: s.sessionId });
        reply({ type: 'promptAccepted', sessionId: s.sessionId });
        this.agent.request('session/prompt', { sessionId: s.sessionId, prompt: blocks })
          .then((res) => {
            s.busy = false;
            if (s.previewBuf) { s.preview = s.previewBuf.trim().slice(-160); s.previewBuf = ''; }
            s.updatedAt = Date.now();
            this.saveMeta();
            const stopReason = (res && res.stopReason) || 'end_turn';
            this.record(s, { kind: 'turnEnded', stopReason });
            this.broadcast({ type: 'turnEnded', sessionId: s.sessionId, stopReason });
          })
          .catch((e) => {
            s.busy = false;
            this.record(s, { kind: 'turnEnded', stopReason: 'error', message: e.message });
            this.broadcast({ type: 'turnEnded', sessionId: s.sessionId, stopReason: 'error', message: e.message, code: e.code });
          });
        return;
      }
      case 'cancel': {
        const sid = String(msg.sessionId);
        this.agent.notify('session/cancel', { sessionId: sid });
        for (const [requestId, p] of this.permissions) {
          if (p.sessionId === sid) {
            p.resolve({ outcome: { outcome: 'cancelled' } });
            this.permissions.delete(requestId);
            this.broadcast({ type: 'permissionResolved', requestId, outcome: 'cancelled' });
          }
        }
        reply({ type: 'cancelSent', sessionId: sid });
        return;
      }
      case 'permission': {
        const p = this.permissions.get(String(msg.requestId));
        if (!p) throw new Error('这条审批已经处理过或已失效');
        this.permissions.delete(String(msg.requestId));
        let outcome;
        if (msg.optionId && p.options.some((o) => o.optionId === msg.optionId)) {
          outcome = { outcome: { outcome: 'selected', optionId: msg.optionId } };
        } else {
          outcome = { outcome: { outcome: 'cancelled' } };
        }
        p.resolve(outcome);
        const s = p.sessionId && this.sessions.get(p.sessionId);
        if (s) this.record(s, { kind: 'permissionResolved', requestId: msg.requestId, optionId: msg.optionId || null });
        this.broadcast({ type: 'permissionResolved', requestId: msg.requestId, optionId: msg.optionId || null });
        return;
      }
      case 'setMode': {
        await this.agent.ensureStarted();
        const s = this.sessions.get(String(msg.sessionId));
        if (!s) throw new Error('找不到这个会话');
        await this.agent.request('session/set_mode', { sessionId: s.sessionId, modeId: String(msg.modeId) });
        this.applyModeId(s, String(msg.modeId));
        reply(Object.assign({ type: 'sessionConfig', sessionId: s.sessionId }, this.sessionConfig(s)));
        this.broadcastConfig(s);
        return;
      }
      case 'setConfigOption': {
        await this.agent.ensureStarted();
        const s = this.sessions.get(String(msg.sessionId));
        if (!s) throw new Error('找不到这个会话');
        const params = { sessionId: s.sessionId, configId: String(msg.configId), value: msg.value };
        if (typeof msg.value === 'boolean') params.type = 'boolean';
        const res = await this.agent.request('session/set_config_option', params);
        if (res && Array.isArray(res.configOptions)) s.configOptions = res.configOptions;
        reply(Object.assign({ type: 'sessionConfig', sessionId: s.sessionId }, this.sessionConfig(s)));
        this.broadcastConfig(s);
        return;
      }
      case 'setModel': {
        await this.agent.ensureStarted();
        const s = this.sessions.get(String(msg.sessionId));
        if (!s) throw new Error('找不到这个会话');
        await this.agent.request('session/set_model', { sessionId: s.sessionId, modelId: String(msg.modelId) });
        if (s.models) s.models = Object.assign({}, s.models, { currentModelId: String(msg.modelId) });
        reply(Object.assign({ type: 'sessionConfig', sessionId: s.sessionId }, this.sessionConfig(s)));
        this.broadcastConfig(s);
        return;
      }
      case 'updateSession': {
        const s = this.sessions.get(String(msg.sessionId));
        if (!s) throw new Error('找不到这个会话');
        if (typeof msg.title === 'string') {
          s.title = msg.title.slice(0, 200);
          const caps = (this.agent.init && this.agent.init.agentCapabilities) || {};
          if (caps.sessionCapabilities && caps.sessionCapabilities.setTitle) {
            this.agent.request('session/set_title', { sessionId: s.sessionId, title: s.title }).catch(() => {});
          }
        }
        if (typeof msg.pinned === 'boolean') s.pinned = msg.pinned;
        if (typeof msg.archived === 'boolean') s.archived = msg.archived;
        this.saveMeta();
        reply({ type: 'sessionUpdated', session: this.sessionSummary(s) });
        this.broadcast({ type: 'sessionsChanged' });
        return;
      }
      case 'listFiles': {
        const { root, real } = this.safePath(msg.workspace, msg.path);
        const st = fs.statSync(real);
        if (!st.isDirectory()) throw new Error('这不是文件夹');
        const entries = [];
        for (const d of fs.readdirSync(real, { withFileTypes: true }).slice(0, 2000)) {
          let size = 0; let mtime = 0; let isDir = d.isDirectory();
          try {
            const s2 = fs.statSync(path.join(real, d.name));
            size = s2.size; mtime = s2.mtimeMs; isDir = s2.isDirectory();
          } catch (_) { /* 坏链接 */ }
          entries.push({ name: d.name, dir: isDir, size, mtime });
        }
        entries.sort((a, b) => (a.dir === b.dir ? a.name.localeCompare(b.name) : a.dir ? -1 : 1));
        reply({ type: 'files', path: path.relative(root, real).split(path.sep).join('/'), entries });
        return;
      }
      case 'readFile': {
        const { root, real } = this.safePath(msg.workspace, msg.path);
        const st = fs.statSync(real);
        if (!st.isFile()) throw new Error('这不是文件');
        const limit = 512 * 1024;
        const fd = fs.openSync(real, 'r');
        const buf = Buffer.alloc(Math.min(st.size, limit));
        fs.readSync(fd, buf, 0, buf.length, 0);
        fs.closeSync(fd);
        const binary = buf.includes(0);
        reply({
          type: 'fileContent', path: path.relative(root, real).split(path.sep).join('/'), size: st.size,
          truncated: st.size > limit, binary, content: binary ? '' : buf.toString('utf8'),
        });
        return;
      }
      case 'gitChanges': {
        const cwd = fs.realpathSync(this.resolveWorkspace(msg.workspace));
        // core.quotePath=false：中文文件名原样输出，不变成 \344\270... 这样的转义
        const q = ['-c', 'core.quotePath=false'];
        const status = await this.runGit(cwd, [...q, 'status', '--porcelain=v1', '-z', '-uall']);
        if (status === null) { reply({ type: 'gitChanges', isRepo: false, files: [], diff: '' }); return; }
        const files = parsePorcelainZ(status);
        let diff = (await this.runGit(cwd, [...q, 'diff', '--no-color', 'HEAD'])) || (await this.runGit(cwd, [...q, 'diff', '--no-color'])) || '';
        const truncated = diff.length > 800 * 1024;
        if (truncated) diff = diff.slice(0, 800 * 1024);
        reply({ type: 'gitChanges', isRepo: true, files, diff, truncated });
        return;
      }
      case 'runCommand': {
        if (!this.opts.allowTerminal) throw new Error('电脑端没有开启终端功能（启动时加 --allow-terminal）');
        const cwd = fs.realpathSync(this.resolveWorkspace(msg.workspace));
        const command = String(msg.command || '').trim();
        if (!command) throw new Error('命令是空的');
        const runId = crypto.randomUUID();
        console.log(`[orbit] 手机在 ${cwd} 运行命令：${command}`);
        const isWin = process.platform === 'win32';
        const child = isWin
          // Windows PowerShell 5.1 默认按系统代码页（中文系统是 GBK）输出，这里统一成 UTF-8
          ? spawn('powershell.exe', ['-NoProfile', '-Command',
            '[Console]::OutputEncoding=[Text.Encoding]::UTF8;$OutputEncoding=[Text.Encoding]::UTF8;' + command], { cwd, windowsHide: true })
          : spawn(process.env.SHELL || '/bin/sh', ['-lc', command], { cwd });
        this.runs.set(runId, child);
        const timer = setTimeout(() => child.kill(), 30 * 60 * 1000);
        // 一个汉字可能被拆在两块数据里，用 StringDecoder 接好再发
        const forward = (stream) => {
          const dec = new StringDecoder('utf8');
          child[stream].on('data', (d) => { const t = dec.write(d); if (t) this.broadcast({ type: 'terminalOutput', runId, stream, data: t }); });
          child[stream].on('end', () => { const t = dec.end(); if (t) this.broadcast({ type: 'terminalOutput', runId, stream, data: t }); });
        };
        forward('stdout');
        forward('stderr');
        child.on('error', (e) => this.broadcast({ type: 'terminalOutput', runId, stream: 'stderr', data: e.message + '\n' }));
        child.on('close', (code, signal) => {
          clearTimeout(timer);
          this.runs.delete(runId);
          this.broadcast({ type: 'terminalExit', runId, code, signal });
        });
        reply({ type: 'commandStarted', runId });
        return;
      }
      case 'killCommand': {
        const child = this.runs.get(String(msg.runId));
        if (child) child.kill();
        reply({ type: 'commandKilled', runId: msg.runId });
        return;
      }
      case 'loginStatus': {
        if (!this.opts.agyBin) throw new Error('不知道 agy 在哪里，没法检查登录状态');
        const code = await new Promise((resolve) => {
          const c = agySpawn(this.opts.agyBin, ['login', '--status']);
          execFile(c.file, c.args, { timeout: 20000, windowsHide: true, shell: c.shell }, (err) => resolve(err ? (err.code || 1) : 0));
        });
        reply({ type: 'loginStatus', signedIn: code === 0 });
        return;
      }
      case 'loginStart': {
        if (!this.opts.agyBin) throw new Error('不知道 agy 在哪里，请在电脑上运行 agy login --no-browser');
        if (this.login) { try { this.login.kill(); } catch (_) { /* 已结束 */ } }
        // agy 读授权码时可能要求终端，Linux/macOS 上用 script 给它一个伪终端
        let child;
        const useScript = process.platform !== 'win32' && fs.existsSync('/usr/bin/script');
        if (useScript) {
          const quoted = `'${this.opts.agyBin.replace(/'/g, "'\\''")}' login --no-browser`;
          const args = process.platform === 'darwin' ? ['-q', '/dev/null', 'sh', '-c', quoted] : ['-qfc', quoted, '/dev/null'];
          child = spawn('/usr/bin/script', args, { env: Object.assign({}, process.env, { TERM: 'dumb' }) });
        } else {
          const c = agySpawn(this.opts.agyBin, ['login', '--no-browser']);
          child = spawn(c.file, c.args, { windowsHide: true, shell: c.shell });
        }
        this.login = child;
        const strip = (s) => s.replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '').replace(/\r/g, '');
        for (const stream of ['stdout', 'stderr']) {
          const dec = new StringDecoder('utf8');
          child[stream].on('data', (d) => { const t = dec.write(d); if (t) this.broadcast({ type: 'loginOutput', data: strip(t) }); });
        }
        child.on('error', (e) => this.broadcast({ type: 'loginOutput', data: `启动 agy login 失败：${e.message}\n` }));
        child.on('close', (code) => {
          if (this.login === child) this.login = null;
          this.broadcast({ type: 'loginExit', code });
          if (code === 0) {
            // 新凭据要让代理重新读一次
            this.agent.stop();
            setTimeout(() => this.agent.ensureStarted().then(() => this.broadcast({ type: 'agentStatus', running: true })).catch(() => {}), 800);
          }
        });
        reply({ type: 'loginStarted' });
        return;
      }
      case 'loginInput': {
        if (!this.login) throw new Error('登录流程已经结束，请重新开始');
        this.login.stdin.write(String(msg.text || '').trim() + '\n');
        reply({ type: 'loginInputSent' });
        return;
      }
      case 'loginCancel': {
        if (this.login) this.login.kill();
        reply({ type: 'loginCancelled' });
        return;
      }
      case 'agentSettings': {
        const file = path.join(os.homedir(), '.gemini', 'antigravity-cli', 'settings.json');
        let settings = null;
        try {
          const all = JSON.parse(fs.readFileSync(file, 'utf8'));
          settings = {};
          for (const k of ['agentMode', 'permissions', 'model', 'modelProvider', 'sandbox']) {
            if (all[k] !== undefined) settings[k] = all[k];
          }
        } catch (_) { settings = null; }
        reply({ type: 'agentSettings', file, settings });
        return;
      }
      default:
        throw new Error(`不支持的操作：${msg.type}`);
    }
  }

  printPairing() {
    const host = this.opts.advertise || (this.opts.host === '0.0.0.0' ? guessLanAddress() : this.opts.host);
    const params = new URLSearchParams({ h: host, p: String(this.opts.port), n: this.opts.name });
    const url = this.connectUrl(host);
    if (url) params.set('u', url);
    const link = `orbit://pair?${params.toString()}#k=${b64url(this.key)}`;
    console.log(`\nOrbit Bridge ${VERSION} 正在监听 ${this.opts.host}:${this.opts.port}${this.opts.tlsCert ? '（TLS）' : ''}`);
    console.log(`手机连接地址：${url || `ws://${host}:${this.opts.port}`}`);
    console.log(`代理命令：${this.opts.agentCmd}`);
    console.log(`工作区：\n  ${this.opts.workspaces.join('\n  ')}`);
    console.log('\n用 Orbit App 的「添加电脑」扫这个二维码，或把下面的链接粘贴进去：');
    console.log(`\n  ${link}\n`);
    if (!this.opts.noQr) {
      try { require('qrcode-terminal').generate(link, { small: true }); } catch (_) { /* 没装就算了 */ }
    }
    console.log('这条链接里有密钥，谁拿到谁就能控制这台电脑上的代理，别发给别人。');
    console.log('怀疑泄露时用 --rotate-key 重启，旧配对全部作废。\n');
  }
}

// ---------------------------------------------------------------- 入口
if (require.main === module) {
  const opts = parseArgs(process.argv.slice(2));
  const key = loadKey(opts);
  const bridge = new Bridge(opts, key);
  if (opts.printPair) {
    bridge.printPairing();
    process.exit(0);
  }
  const bindsAll = opts.host === '0.0.0.0' || opts.host === '::';
  (bindsAll ? portInUse(opts.port) : Promise.resolve(false)).then((busy) => {
    if (busy) die(`本机 ${opts.port} 端口已经被别的程序占用了（连 127.0.0.1:${opts.port} 有人应答）。换个端口：--port 8766，或者先关掉那个程序`);
    bridge.listen();
  });
  bridge.agent.ensureStarted()
    .then((init) => {
      const info = init.agentInfo || {};
      console.log(`[orbit] 代理已就绪：${info.title || info.name || '未知'} ${info.version || ''}`);
      if ((init.authMethods || []).length) {
        console.log(`[orbit] 代理提供的登录方式：${init.authMethods.map((m) => m.id || m.name).join(', ')}`);
      }
    })
    .catch((e) => console.error(`[orbit] 代理暂时没起来：${e.message}（手机连上后会再试）`));
  let stopping = false;
  const shutdown = () => {
    if (stopping) return;
    stopping = true;
    const proc = bridge.agent.proc;
    bridge.agent.stop();
    if (bridge.login) killTree(bridge.login, 'SIGKILL');
    const finish = () => { killTree(proc, 'SIGKILL', true); process.exit(0); };
    if (!proc) process.exit(0);
    if (proc.exitCode !== null || proc.signalCode !== null) return setTimeout(finish, 300);
    proc.once('exit', () => setTimeout(finish, 300));
    setTimeout(finish, 2000);
  };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

module.exports = { Bridge, AcpAgent, parseArgs, guessLanAddress, parsePorcelainZ, isInside, samePath, agySpawn };
