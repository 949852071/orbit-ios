#!/usr/bin/env node
'use strict';
// 文档截图用的示例代理：说 ACP 协议，回复固定的示例内容，不连任何服务。
const readline = require('readline');
const rl = readline.createInterface({ input: process.stdin });
let nextId = 1000;
const waiting = new Map();
const send = (o) => process.stdout.write(JSON.stringify(o) + '\n');
const update = (sessionId, u) => send({ jsonrpc: '2.0', method: 'session/update', params: { sessionId, update: u } });
const ask = (method, params) => new Promise((res) => { const id = nextId++; waiting.set(id, res); send({ jsonrpc: '2.0', id, method, params }); });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const say = async (sid, text) => {
  for (const part of text.match(/[\s\S]{1,24}/g)) { update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: part } }); await sleep(5); }
};

const modes = { currentModeId: 'default', availableModes: [
  { id: 'default', name: '每次询问' }, { id: 'accept-edits', name: '自动改文件' }, { id: 'auto', name: '全自动' }, { id: 'plan', name: '只做计划' }] };
const configOptions = (model = 'pro') => [
  { id: 'mode', name: '审批', category: 'mode', type: 'select', currentValue: 'default',
    options: modes.availableModes.map((m) => ({ value: m.id, name: m.name })) },
  { id: 'model', name: '模型', category: 'model', type: 'select', currentValue: model,
    options: [{ value: 'pro', name: '示例模型 Pro' }, { value: 'flash', name: '示例模型 Flash' }] },
];

rl.on('line', async (line) => {
  const m = JSON.parse(line);
  if (m.id !== undefined && !m.method) { const r = waiting.get(m.id); waiting.delete(m.id); r && r(m.result); return; }
  const reply = (result) => send({ jsonrpc: '2.0', id: m.id, result });
  switch (m.method) {
    case 'initialize':
      return reply({ protocolVersion: 1, agentInfo: { name: 'demo-agent', title: '示例代理', version: '1.0.0' },
        agentCapabilities: { loadSession: true, promptCapabilities: { image: true } }, authMethods: [] });
    case 'session/new':
      return reply({ sessionId: 'demo_' + Math.random().toString(36).slice(2, 8), modes, configOptions: configOptions() });
    case 'session/load': return reply({ modes, configOptions: configOptions() });
    case 'session/set_mode':
      update(m.params.sessionId, { sessionUpdate: 'current_mode_update', currentModeId: m.params.modeId });
      return reply({});
    case 'session/set_config_option': return reply({ configOptions: configOptions(m.params.value) });
    case 'session/cancel': return;
    case 'session/prompt': {
      const sid = m.params.sessionId;
      const text = m.params.prompt.map((b) => b.text || '').join('');
      if (text.includes('端口')) {
        update(sid, { sessionUpdate: 'plan', entries: [
          { content: '找到读取端口的地方', status: 'completed', priority: 'high' },
          { content: '把默认端口改成 8080', status: 'in_progress', priority: 'high' },
          { content: '更新 README 里的说明', status: 'pending', priority: 'medium' }] });
        await say(sid, '端口写在 `src/server.js` 第 3 行。我准备把默认值从 3000 改成 8080，环境变量 `PORT` 仍然优先。');
        const tool = { toolCallId: 'edit_1', title: '编辑 src/server.js', kind: 'edit', status: 'pending',
          locations: [{ path: 'src/server.js', line: 3 }] };
        update(sid, { sessionUpdate: 'tool_call', ...tool });
        const res = await ask('session/request_permission', { sessionId: sid, toolCall: tool, options: [
          { optionId: 'allow', name: '允许', kind: 'allow_once' }, { optionId: 'always', name: '总是允许', kind: 'allow_always' },
          { optionId: 'deny', name: '拒绝', kind: 'reject_once' }] });
        const ok = res && res.outcome && res.outcome.outcome === 'selected' && res.outcome.optionId !== 'deny';
        update(sid, { sessionUpdate: 'tool_call_update', toolCallId: 'edit_1', status: ok ? 'completed' : 'failed' });
        await say(sid, ok ? '改好了，重启服务后就会监听 8080。' : '好的，没有改。');
        return reply({ stopReason: 'end_turn' });
      }
      update(sid, { sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: '先看看 package.json 里的脚本。' } });
      update(sid, { sessionUpdate: 'tool_call', toolCallId: 'read_1', title: '读取 package.json', kind: 'read', status: 'completed' });
      if (text.includes('启动')) {
        await say(sid, '这个项目用 npm 启动：\n\n```bash\nnpm install\nnpm start\n```\n\n默认监听 **3000** 端口，打开 http://localhost:3000 就能看到首页。');
      } else {
        await say(sid, '登录页的按钮在窄屏上被挤出去了。我把容器改成了自动换行，已经在 `src/login.css` 里改好。');
        update(sid, { sessionUpdate: 'tool_call', toolCallId: 'edit_0', title: '编辑 src/login.css', kind: 'edit', status: 'completed' });
      }
      return reply({ stopReason: 'end_turn' });
    }
    default:
      if (m.id !== undefined) send({ jsonrpc: '2.0', id: m.id, error: { code: -32601, message: 'not found' } });
  }
});
