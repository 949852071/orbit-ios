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
const { spawn } = require('child_process');
const https = require('https');
const { WebSocketServer } = require('ws');
const { seal, Opener, b64url } = require('./crypto');

const VERSION = '0.1.0';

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

function guessLanAddress() {
  const ifaces = os.networkInterfaces();
  let fallback = '';
  for (const list of Object.values(ifaces)) {
    for (const i of list || []) {
      if (i.family !== 'IPv4' || i.internal) continue;
      if (i.address.startsWith('100.')) return i.address; // 多半是 Tailscale
      if (!fallback) fallback = i.address;
    }
  }
  return fallback || '127.0.0.1';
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
      : spawn(cmd, args, { stdio: ['pipe', 'pipe', 'pipe'], env: process.env });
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
    if (this.proc) this.proc.kill();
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
    this.clients = new Set();
    this.sessions = new Map(); // sessionId -> { sessionId, workspace, title, busy, history: [] , updatedAt }
    this.permissions = new Map(); // requestId -> { resolve, sessionId, toolCall, options }
    this.failures = new Map(); // ip -> { count, until }
    this.agentLog = [];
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
      if (update.sessionUpdate === 'session_info_update' && typeof update.title === 'string') {
        s.title = update.title;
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
      s = { sessionId, workspace: workspace || null, title: '', busy: false, history: [], updatedAt: Date.now() };
      this.sessions.set(sessionId, s);
    } else if (workspace && !s.workspace) s.workspace = workspace;
    return s;
  }

  record(s, event) {
    event.at = Date.now();
    s.history.push(event);
    if (s.history.length > 3000) s.history.splice(0, s.history.length - 3000);
    s.updatedAt = event.at;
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
    return { sessionId: s.sessionId, workspace: s.workspace, title: s.title, busy: s.busy, updatedAt: s.updatedAt };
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
    const client = { ws, ip, opener: new Opener(this.key), authed: false };
    const authTimer = setTimeout(() => { if (!client.authed) ws.close(1008, 'auth timeout'); }, 10000);
    ws.on('message', (data) => {
      let msg;
      try {
        msg = client.opener.open(data.toString());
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
    if (!this.opts.workspaces.includes(abs)) throw new Error('这个文件夹不在允许的工作区列表里');
    return abs;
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
          bridge: { name: this.opts.name, version: VERSION, platform: process.platform },
          agent: {
            running: this.agent.running && !!init,
            error: agentError,
            info: init && init.agentInfo,
            capabilities: init && init.agentCapabilities,
            authMethods: (init && init.authMethods) || [],
          },
          workspaces: this.opts.workspaces,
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
          remote: remote.filter((r) => !r.cwd || this.opts.workspaces.includes(path.resolve(r.cwd))),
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
        s.history = [];
        const res = await this.agent.request('session/load', { sessionId: s.sessionId, cwd, mcpServers: [] });
        this.applyNewSessionResult(s, res);
        reply(Object.assign({ type: 'sessionLoaded', session: this.sessionSummary(s) }, this.sessionConfig(s)));
        return;
      }
      case 'history': {
        const s = this.sessions.get(String(msg.sessionId));
        if (!s) throw new Error('找不到这个会话');
        reply(Object.assign({ type: 'history', sessionId: s.sessionId, events: s.history, busy: s.busy }, this.sessionConfig(s)));
        return;
      }
      case 'prompt': {
        await this.agent.ensureStarted();
        const s = this.sessions.get(String(msg.sessionId));
        if (!s) throw new Error('找不到这个会话');
        if (s.busy) throw new Error('代理还在处理上一条，先等它结束或取消');
        const blocks = [];
        if (msg.text) blocks.push({ type: 'text', text: String(msg.text) });
        for (const img of msg.images || []) {
          blocks.push({ type: 'image', mimeType: String(img.mimeType || 'image/jpeg'), data: String(img.data || '') });
        }
        if (blocks.length === 0) throw new Error('提示是空的');
        s.busy = true;
        const userEvt = { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: String(msg.text || '[图片]') } };
        this.record(s, { kind: 'update', update: userEvt, local: true });
        this.broadcast({ type: 'update', sessionId: s.sessionId, update: userEvt, local: true });
        this.broadcast({ type: 'turnStarted', sessionId: s.sessionId });
        reply({ type: 'promptAccepted', sessionId: s.sessionId });
        this.agent.request('session/prompt', { sessionId: s.sessionId, prompt: blocks })
          .then((res) => {
            s.busy = false;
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
  bridge.listen();
  bridge.agent.ensureStarted()
    .then((init) => {
      const info = init.agentInfo || {};
      console.log(`[orbit] 代理已就绪：${info.title || info.name || '未知'} ${info.version || ''}`);
      if ((init.authMethods || []).length) {
        console.log(`[orbit] 代理提供的登录方式：${init.authMethods.map((m) => m.id || m.name).join(', ')}`);
      }
    })
    .catch((e) => console.error(`[orbit] 代理暂时没起来：${e.message}（手机连上后会再试）`));
  const shutdown = () => { bridge.agent.stop(); process.exit(0); };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

module.exports = { Bridge, AcpAgent, parseArgs };
