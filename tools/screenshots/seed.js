#!/usr/bin/env node
'use strict';
// 文档截图用：像手机一样连上桥接程序，建几个示例会话，最后一个停在等你审批。
// 用法：node seed.js 'orbit://pair?...'
const path = require('path');
const root = path.join(__dirname, '..', '..', 'bridge');
const WebSocket = require(path.join(root, 'node_modules', 'ws'));
const { seal, Opener, fromB64url } = require(path.join(root, 'src', 'crypto'));

const link = process.argv[2];
const u = new URL(link.replace('orbit://', 'http://'));
const key = fromB64url(link.split('#k=')[1]);
const ws = new WebSocket(`ws://127.0.0.1:${u.searchParams.get('p')}`);
const opener = new Opener(key);
const inbox = [];
ws.on('message', (d) => inbox.push(opener.open(d.toString())));
const send = (m) => ws.send(seal(key, m));
const next = (pred, ms = 15000) => new Promise((res, rej) => {
  const t0 = Date.now();
  const tick = () => {
    const i = inbox.findIndex(pred);
    if (i >= 0) return res(inbox.splice(i, 1)[0]);
    if (Date.now() - t0 > ms) return rej(new Error('timeout'));
    setTimeout(tick, 50);
  };
  tick();
});

async function session(title, prompt, wait) {
  send({ type: 'newSession', workspace: 0, rid: 1 });
  const sid = (await next((m) => m.type === 'sessionCreated')).session.sessionId;
  send({ type: 'updateSession', sessionId: sid, title, rid: 2 });
  await next((m) => m.type === 'sessionUpdated');
  send({ type: 'prompt', sessionId: sid, text: prompt, rid: 3 });
  if (wait === 'permission') await next((m) => m.type === 'permissionRequest');
  else await next((m) => m.type === 'turnEnded' && m.sessionId === sid);
  await new Promise((r) => setTimeout(r, 1200));
}

ws.on('open', async () => {
  try {
    send({ type: 'hello', rid: 0 });
    await next((m) => m.type === 'welcome');
    await session('修复登录页样式', '登录页的按钮在手机上显示不全，帮我修一下');
    await session('看看项目怎么启动', '这个项目怎么启动？');
    await session('把服务端口改成 8080', '把服务端口改成 8080', 'permission');
    console.log('示例会话准备好了');
    ws.close();
    process.exit(0);
  } catch (e) {
    console.error('准备示例会话失败：', e.message, JSON.stringify(inbox.slice(-5)));
    process.exit(1);
  }
});
