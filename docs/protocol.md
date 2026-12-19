# Orbit 手机 ↔ 桥接程序协议（v1）

## 传输

- WebSocket（`ws://主机:端口`），每个文本帧是 `base64( nonce(12) | ciphertext | tag(16) )`。
- AES-256-GCM，密钥是配对链接里 `#k=` 后的 32 字节（base64url），AAD 固定为 `orbit-v1`。
- 明文是 JSON：`{ "ts": 毫秒时间戳, "msg": {...} }`。收方拒绝 |时间差| > 300 秒或 nonce 重复的帧。
- 第一帧能解开就算认证通过；10 秒内没有有效帧，或任何一帧解不开，连接以 1008 关闭。

## 配对链接

`orbit://pair?h=<主机>&p=<端口>&n=<电脑名>#k=<base64url 密钥>`

## 手机 → 电脑（`msg`）

带 `rid`（整数）的消息会收到带同一 `rid` 的回复，失败时回复 `{type:"error", rid, message, code?}`。

| type | 字段 | 回复 |
| --- | --- | --- |
| `hello` | | `welcome`：bridge、agent（running、info、capabilities、authMethods、error）、workspaces、sessions、pendingPermissions |
| `ping` | | `pong` |
| `listSessions` | | `sessions`：sessions（本桥记录的）、remote（代理 `session/list` 返回、且在允许工作区内的） |
| `newSession` | workspace（编号或绝对路径） | `sessionCreated`：session、modes、configOptions |
| `loadSession` | sessionId、workspace | `sessionLoaded`（历史会以 `update` 事件推送） |
| `history` | sessionId | `history`：events、busy |
| `prompt` | sessionId、text、images?[{mimeType,data(base64)}] | `promptAccepted`，之后推送 `turnStarted` / `update` / `turnEnded` |
| `cancel` | sessionId | `cancelSent` |
| `permission` | requestId、optionId（省略表示取消） | 无（广播 `permissionResolved`） |
| `authenticate` | methodId | `authenticated` |
| `logout` | | `loggedOut` |
| `setMode` | sessionId、modeId | `modeSet` |
| `agentLog` | | `agentLog`：lines |
| `restartAgent` | | `agentStatus` |

## 电脑 → 手机（广播事件）

| type | 字段 |
| --- | --- |
| `update` | sessionId、update（原样转发 ACP `session/update` 的 `update`），local（桥自己补的用户消息） |
| `turnStarted` | sessionId |
| `turnEnded` | sessionId、stopReason（ACP 的值，或 `error`）、message? |
| `permissionRequest` | requestId（桥生成）、sessionId、toolCall、options[{optionId,name,kind}] |
| `permissionResolved` | requestId、optionId? |
| `agentStatus` | running、exitCode? |
| `sessionsChanged` | |
| `agentNotification` | method、params（其他 ACP 通知） |

## 与 ACP 的对应

- 桥启动 `agy acp`，发 `initialize`（protocolVersion 1，不提供 fs/terminal 能力，让代理用自己的工具）。
- `newSession` → `session/new {cwd, mcpServers: []}`；`prompt` → `session/prompt`；`cancel` → `session/cancel` 通知，并把这个会话所有没答复的审批回成 `cancelled`。
- 代理的 `session/request_permission` 请求挂起，转成 `permissionRequest` 等手机答复，再回 `{outcome:{outcome:"selected",optionId}}` 或 `{outcome:{outcome:"cancelled"}}`。
- 代理发来的其他客户端请求（fs/*、terminal/*、elicitation）回 -32601。
