#!/usr/bin/env node
'use strict';
// 一个假的 ACP 代理，只用来测试桥接程序（不需要装 agy）。
// 行为：initialize → session/new → session/prompt 时先流式回几段文字，
// 再发一次工具调用并请求权限，根据结果回复，最后 end_turn。
const readline = require('readline');
const rl = readline.createInterface({ input: process.stdin });
let nextId = 1000;
const waiting = new Map();
const send = (o) => process.stdout.write(JSON.stringify(o) + '\n');
const update = (sessionId, u) => send({ jsonrpc: '2.0', method: 'session/update', params: { sessionId, update: u } });
const ask = (method, params) => new Promise((res) => { const id = nextId++; waiting.set(id, res); send({ jsonrpc: '2.0', id, method, params }); });
const cancelled = new Set();

rl.on('line', async (line) => {
  const m = JSON.parse(line);
  if (m.id !== undefined && !m.method) { const r = waiting.get(m.id); waiting.delete(m.id); r && r(m.result); return; }
  const reply = (result) => send({ jsonrpc: '2.0', id: m.id, result });
  switch (m.method) {
    case 'initialize':
      return reply({ protocolVersion: 1, agentInfo: { name: 'mock-agent', title: 'Mock Agent', version: '0.0.1' },
        agentCapabilities: { loadSession: true, promptCapabilities: { image: true } }, authMethods: [{ id: 'google', name: 'Google 账号' }] });
    case 'authenticate': return reply({});
    case 'session/load':
      update(m.params.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: '（重放的旧记录）' } });
      // 测试 load 失败：会话 ID 以 fail_ 开头时，重放一半后报错
      if (String(m.params.sessionId).startsWith('fail_')) {
        return send({ jsonrpc: '2.0', id: m.id, error: { code: -32002, message: 'session not found' } });
      }
      return reply({});
    case 'session/new': return reply({
      sessionId: 'sess_' + Math.random().toString(36).slice(2, 8),
      modes: { currentModeId: 'default', availableModes: [
        { id: 'default', name: 'Default' }, { id: 'accept-edits', name: 'Accept edits' }, { id: 'plan', name: 'Plan' }] },
      configOptions: [
        { id: 'mode', name: 'Mode', category: 'mode', type: 'select', currentValue: 'default',
          options: [{ value: 'default', name: 'Default' }, { value: 'accept-edits', name: 'Accept edits' }, { value: 'plan', name: 'Plan' }] },
        { id: 'model', name: 'Model', category: 'model', type: 'select', currentValue: 'm-fast',
          options: [{ value: 'm-fast', name: 'Fast' }, { value: 'm-big', name: 'Big' }] },
      ],
    });
    case 'session/set_mode':
      update(m.params.sessionId, { sessionUpdate: 'current_mode_update', currentModeId: m.params.modeId });
      return reply({});
    case 'session/set_config_option':
      return reply({ configOptions: [
        { id: 'mode', name: 'Mode', category: 'mode', type: 'select', currentValue: 'default', options: [{ value: 'default', name: 'Default' }] },
        { id: 'model', name: 'Model', category: 'model', type: 'select', currentValue: m.params.value,
          options: [{ value: 'm-fast', name: 'Fast' }, { value: 'm-big', name: 'Big' }] },
        { id: 'effort', name: 'Thinking', category: 'thought_level', type: 'select', currentValue: 'low',
          options: [{ value: 'low', name: 'Low' }, { value: 'high', name: 'High' }] },
      ] });
    case 'session/cancel': cancelled.add(m.params.sessionId); return;
    case 'session/prompt': {
      const sid = m.params.sessionId;
      const text = m.params.prompt.map((b) => b.text || '').join('');
      update(sid, { sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: '想一想…' } });
      for (const part of ['收到：', text, '。我来改一下文件。']) update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: part } });
      update(sid, { sessionUpdate: 'tool_call', toolCallId: 'call_1', title: '编辑 README.md', kind: 'edit', status: 'pending' });
      const res = await ask('session/request_permission', { sessionId: sid, toolCall: { toolCallId: 'call_1', title: '编辑 README.md', kind: 'edit' },
        options: [{ optionId: 'allow', name: '允许一次', kind: 'allow_once' }, { optionId: 'deny', name: '拒绝', kind: 'reject_once' }] });
      const ok = res && res.outcome && res.outcome.outcome === 'selected' && res.outcome.optionId === 'allow';
      update(sid, { sessionUpdate: 'tool_call_update', toolCallId: 'call_1', status: ok ? 'completed' : 'failed',
        content: [{ type: 'content', content: { type: 'text', text: ok ? '已修改' : '用户拒绝' } }] });
      update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: ok ? '改好了。' : '好的，没改。' } });
      return reply({ stopReason: cancelled.has(sid) ? 'cancelled' : 'end_turn' });
    }
    default:
      if (m.id !== undefined) send({ jsonrpc: '2.0', id: m.id, error: { code: -32601, message: 'not found' } });
  }
});
