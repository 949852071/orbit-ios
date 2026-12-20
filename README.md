# Orbit：在 iPhone 上远程控制 Antigravity

Orbit 是一个独立的第三方 iOS App，加上一个跑在电脑上的小桥接程序 `orbit-bridge`。
它不是 Google 的产品，界面和图标都是原创的。Antigravity 是 Google 的商标。

```
iPhone (Orbit App)  ──加密 WebSocket──►  电脑 (orbit-bridge)  ──stdin/stdout──►  agy acp（官方 ACP 服务）
        │
        └── 官方网页 Tab：在 Safari 视图里打开 Antigravity 官方 Remote Control 网页
```

## 快速开始

**图文步骤见 [使用指南](docs/guide.md)。** 电脑端只要一行命令，再运行一次就是更新：

Linux：

```bash
curl -fsSL https://raw.githubusercontent.com/949852071/orbit-ios/main/install.sh | bash
```

Windows（PowerShell）：

```powershell
irm https://raw.githubusercontent.com/949852071/orbit-ios/main/install.ps1 | iex
```

然后从 [Releases](https://github.com/949852071/orbit-ios/releases/latest) 下载 IPA 装到 iPhone，扫电脑上显示的二维码就能用。

<img src="docs/images/app-session.png" width="260" alt="Orbit 会话页示例"> <img src="docs/images/app-machine.png" width="260" alt="Orbit 电脑详情页示例">

## 为什么这么设计

查过的情况（2026 年 12 月）：

- **官方远程控制只有网页版。** 在桌面版 Antigravity 设置里打开 Enable Remote Control，或在命令行用 `agy --remote-control`，然后在手机浏览器里用同一个 Google 账号打开官方仪表盘。文档没有公开它背后的接口，所以第三方 App 没法直接接它。
  来源：[Remote Control 文档](https://antigravity.google/docs/remote-control/)、[官方博客](https://antigravity.google/blog/remote-control-for-antigravity/)
- **官方公开的程序接口是 ACP。** `agy acp` 用 stdin/stdout 上的 JSON-RPC 说 [Agent Client Protocol](https://agentclientprotocol.com/)，本来是给 Zed、JetBrains 这类编辑器接入用的。登录用 `agy acp --login`（个人 Google 账号），之后复用缓存的凭据。
  来源：[ACP 文档](https://antigravity.google/docs/cli/acp/)
- **Google 账号登录不能放进 App 里自己做。** Google 不允许在内嵌网页里登录，Antigravity 也没有给第三方用的 OAuth 客户端。所以：
  - 「我的电脑」里的登录，是让电脑上的 `agy` 自己走官方登录流程（会在电脑上打开浏览器），手机只是按下按钮。
  - 「官方网页」里的登录，在系统的 Safari 视图里完成，App 碰不到你的密码和凭据。

社区里也有别的做法（读 Language Server 的内部 RPC、用 Chrome 调试端口读界面、PTY 包一层等）。它们依赖没有公开的内部细节，Antigravity 一升级就可能失效，所以这里没有用。

## 功能

- 扫码配对电脑，配对密钥只存在 iPhone 钥匙串里
- 选工作区新建会话，恢复代理里已有的会话（代理支持时）
- 实时看代理的回复、思考过程、计划和每一步工具调用，代码修改按行显示差异
- 一键「允许 / 拒绝」代理要执行的工具调用
- 随时取消正在跑的一轮
- 发送文字，代理支持时还能发截图
- 从手机触发电脑上的 Antigravity 账号登录和退出
- 查看代理日志、重启代理
- 在会话里切换审批模式、模型和思考强度
- 毛玻璃界面，iOS 26 上用系统的 Liquid Glass
- 「官方网页」页：打开官方 Remote Control 网页并登录（配合 `agy --remote-control`）

## 目录

| 路径 | 内容 |
| --- | --- |
| `ios/Orbit.xcodeproj` | Xcode 工程，直接双击打开 |
| `ios/Orbit/` | SwiftUI 源码（iOS 17+） |
| `install.sh` / `install.ps1` | 一行命令安装和更新（Linux / Windows） |
| `start-bridge.sh` | Linux 一键安装并启动电脑端 |
| `start-bridge.ps1` / `start-bridge.cmd` | Windows 一键安装并启动电脑端 |
| `scripts/orbit-watch.ps1` | Windows 后台看守程序，跟着 Antigravity 启动和停止桥接 |
| `bridge/` | 电脑端桥接程序（Node.js 18+） |
| `scripts/build_unsigned_ipa.sh` | 在 Mac 上打未签名 IPA |
| `.github/workflows/build-ipa.yml` | GitHub Actions：用 macOS 机器自动打 IPA |
| `tools/gen_xcodeproj.rb` | 重新生成 Xcode 工程（加删源文件后用） |
| `docs/guide.md` | 配图的使用指南 |
| `docs/protocol.md` | 手机和桥接程序之间的消息格式 |
| `tools/screenshots/` | 生成指南配图用的示例代理和脚本 |

## 电脑端详解（Linux）

推荐用上面的一行命令，它会下载到 `~/orbit-ios` 并装成后台服务。也可以自己 clone 后运行脚本：

```bash
git clone https://github.com/949852071/orbit-ios.git && bash orbit-ios/start-bridge.sh
```

脚本会自动做完这些事，缺什么装什么：

1. 用发行版自带的包管理器（apt、dnf、yum、pacman、zypper、apk）装 curl、tar、xz，这一步可能会让你输入 sudo 密码。
2. 系统里没有 Node.js 18 以上的版本时，从 nodejs.org 下载官方二进制包，校验 SHA-256 后放到 `~/.orbit-bridge/node`，不动系统目录。
3. 没装 Antigravity CLI 时，用官方命令安装：`curl -fsSL https://antigravity.google/cli/install.sh | bash`（装到 `~/.local/bin/agy`）。
4. 装好 orbit-bridge 的依赖（只装在 bridge 文件夹里）。
5. 用 `agy login --status` 检查是否已登录，没登录就带你用 Google 账号登录。没有图形界面的服务器会用 `agy login --no-browser`，在手机上打开链接登录后，把授权码粘贴回来。
6. 第一次会问你允许手机打开哪些项目目录，之后记住。
7. 装了 Tailscale 的话，二维码里自动写 Tailscale 地址，出门在外也能连。
8. 启动桥接程序，在终端显示配对二维码。

以后再启动只要 `bash orbit-ios/start-bridge.sh`。常用参数：

| 参数 | 作用 |
| --- | --- |
| `-w <目录>` | 指定允许手机打开的工作区，可写多次，会被记住 |
| `--reset` | 忘掉记住的工作区，重新选 |
| `--check` | 只安装和检查，不启动 |
| `--port <端口>` | 换监听端口（默认 8765） |
| `--advertise <地址>` | 手动指定二维码里的地址 |
| `--rotate-key` | 换新密钥，旧的手机配对全部失效 |

配对密钥存在 `~/.orbit-bridge/pairing.key`（权限 600）。不要把 8765 端口直接映射到公网，出门用 Tailscale 这类私有网络。

想让它常驻，可以用 tmux 或 systemd 跑这个脚本。

### 让桥接一直在后台运行（Linux）

推荐装成 systemd 服务，开机自动启动，出错自动重启，关掉终端也不会停：

```bash
bash orbit-ios/start-bridge.sh --install-service
```

第一次会先走完安装、登录和选目录，然后装好服务并显示配对二维码。常用命令：

| 命令 | 作用 |
| --- | --- |
| `bash orbit-ios/start-bridge.sh --status` | 看服务状态和最近日志（完整日志：`journalctl -u orbit-bridge -f`） |
| `bash orbit-ios/start-bridge.sh --pair` | 重新显示配对二维码 |
| `bash orbit-ios/start-bridge.sh --pair --rotate-key` | 换新密钥并重启服务，旧配对全部作废 |
| `bash orbit-ios/start-bridge.sh --stop` | 停止后台运行 |
| `bash orbit-ios/start-bridge.sh --uninstall-service` | 删除服务 |
| `curl -fsSL https://raw.githubusercontent.com/949852071/orbit-ios/main/install.sh \| bash` | 更新到最新版并重启 |

想换工作区或端口，带上新参数再跑一次 `--install-service` 就会覆盖旧服务。

没有 systemd 的系统（某些容器、OpenRC 等）用后备方式：`bash orbit-ios/start-bridge.sh --daemon`。它用 nohup 在后台运行，日志写在 `~/.orbit-bridge/bridge.log`，`--status`、`--pair`、`--stop` 一样能用，只是重启电脑后要再运行一次。

## 电脑端详解（Windows）

推荐用上面的一行命令，它会下载到 `%USERPROFILE%\orbit-ios` 并设置成跟着 Antigravity 启动。也可以自己 clone 后运行脚本（前台运行，关掉窗口就停）：

```powershell
git clone https://github.com/949852071/orbit-ios.git; powershell -ExecutionPolicy Bypass -File orbit-ios\start-bridge.ps1
```

没装 git 的话，可以在仓库页面点 Code → Download ZIP，解压后双击 `start-bridge.cmd`。

Windows 版会做这些事：

1. 没有 Node.js 18 以上的版本时，从 nodejs.org 下载官方 zip 包，校验 SHA-256 后放到 `%USERPROFILE%\.orbit-bridge\node`，不需要管理员权限。
2. 没装 Antigravity CLI 时，用官方命令安装：`irm https://antigravity.google/cli/install.ps1 | iex`（装到 `%LOCALAPPDATA%\agy\bin\agy.exe`，刚装完不用重开终端）。
3. 装好 orbit-bridge 的依赖，用 `agy login --status` 检查登录，没登录就打开浏览器登录。
4. 问你允许手机打开哪些目录（多个用英文分号隔开），记住后启动，显示配对二维码。二维码里的地址取有默认网关的物理网卡，会跳过 VPN / 代理的 tun 网卡、WSL、Hyper-V、Docker 等虚拟网卡；选得不对就加 `--advertise 192.168.x.x`。
5. 检查 Windows 防火墙：发现有规则在拦截 node.exe 的入站连接（以前在弹窗里点过取消就会留下），或者网络被标成了「公用网络」，会提示原因和修复命令（要管理员权限，脚本不替你改）。第一次运行防火墙可能会弹窗，允许「专用网络」就行。

参数：`-Workspace D:\code\a,D:\code\b`、`-Reset`、`-Check`，其余（`--port`、`--rotate-key`、`--public-url` 等）原样传给桥接程序。

### 跟着 Antigravity 自动启动（Windows）

```powershell
powershell -ExecutionPolicy Bypass -File orbit-ios\start-bridge.ps1 -InstallAutostart
```

装好以后，每次登录 Windows 都会在后台悄悄运行一个看守程序，不弹窗口：

- Antigravity 桌面版（`Antigravity.exe`）或命令行 `agy` 开着时，自动启动 orbit-bridge，手机就能连上。
- 完全退出 15 秒后，自动停掉 orbit-bridge。注意 Antigravity 桌面版只关窗口不算退出，它还在后台运行，要在任务栏右下角的托盘图标里选「退出」。
- orbit-bridge 意外退出会自动重启。

不需要管理员权限。能注册计划任务就用计划任务，不行就放进「启动」文件夹。

| 命令 | 作用 |
| --- | --- |
| `-InstallAutostart -Always` | 不看 Antigravity，登录后一直运行 |
| `-InstallAutostart -WatchProcess 程序名` | 改成跟着别的程序，比如 `-WatchProcess Antigravity,agy` |
| `-Status` | 看后台状态和最近的记录 |
| `-Pair` | 再显示一次配对二维码（加 `--rotate-key` 换新密钥） |
| `-Stop` | 停掉后台，下次登录还会自动启动 |
| `-UninstallAutostart` | 取消开机自启 |

记录在 `%USERPROFILE%\.orbit-bridge\watcher.log`，桥接程序自己的输出在同目录的 `bridge.out.log` 和 `bridge.err.log`。改了项目目录或其他参数后，再运行一次 `-InstallAutostart` 就会更新。

## 审批模式和模型

在 App 的会话页顶部，可以直接切换：

- **审批模式：** 对应 agy 的四种执行模式。
  - 每次都问（default）：改文件和跑命令前都先问你。
  - 自动接受改文件（accept-edits）：工作区里改文件不问，跑命令前还会问。
  - 自动（auto）：改文件和安全命令不问，不可撤销的操作还会问。只在个人账号、并且终端沙箱可用时出现。
  - 先出计划（plan）：先分析并列出步骤，再动手。
- **模型：** 列出你的账号能用的模型。
- **思考强度：** 当前模型支持时才出现。

这些选项都由 agy 在新建会话时报给 App，账号不支持的选项不会显示。你在 agy 里配置的 `/permissions` 允许、拒绝规则始终优先。完全跳过审批的 `--dangerously-skip-permissions` 没有放进 App，因为它会让代理不经确认执行任何操作。真要用，可以在电脑上用 `--agent-cmd "agy acp --dangerously-skip-permissions"` 启动桥接，官方建议只在沙箱或一次性环境里这么做。

## 会话管理、审阅、文件和终端

- **会话列表：** 可以按「全部 / 正在运行 / 已置顶 / 未读 / 已归档」筛选，按标题和对话内容搜索，下拉或点刷新按钮更新。左滑置顶或标为未读，右滑归档，长按可以重命名或复制会话 ID。名字、置顶和归档保存在电脑的 `~/.orbit-bridge/sessions.json`，换手机也在。未读状态只记在这台 iPhone 上。
- **会话菜单：** 重命名、置顶、标为未读、归档，复制整段对话、最后一条回复或会话 ID，查看用量。
- **审阅：** 列出代理在这个会话里改过的文件和改动，还有工作区里 Git 未提交的改动，按文件看差异。
- **文件：** 浏览工作区里的文件夹，打开文本文件（只读，最多显示 512 KB），可以复制全文。手机只能看 `-w` 允许的目录，越界的路径会被拒绝。
- **终端：** 默认用「交给代理运行」，命令会作为一条消息发给代理，按当前审批模式先问你。电脑端用 `--allow-terminal` 启动后，才会出现「直接运行」：每次都要在手机上确认，命令在工作区里立刻执行，不经过代理，30 分钟没结束会被停掉。
- **用量：** 显示代理报告的这个会话的用量。账号额度 ACP 接口不提供，要在电脑上的 agy 里输入 `/usage` 看。

## 版本号和下载

- 每次构建版本号都会变：App 版本是 `0.2.<构建编号>`，构建号就是 GitHub Actions 的运行编号，设置 → 关于里能看到。
- App 和桥接程序会核对消息格式版本，一边旧了会在电脑页面提示你更新哪一边。
- main 上每次构建成功，都会自动发一个 Release，把 `Orbit-<版本>-unsigned.ipa` 直接挂上去：https://github.com/949852071/orbit-ios/releases 。不用登录 GitHub，手机浏览器打开就能下载。

## 会话记录的缓存

- **电脑上：** 每个会话的记录存在 `~/.orbit-bridge/history/`（每个会话最多保留最近 3000 条），桥接或电脑重启后，旧会话照样在列表里，内容也能看。往旧会话发消息时，桥接会先让代理恢复这个会话，再接着聊，代理重放的旧内容不会重复出现。恢复失败也不会动电脑上已有的记录。
- **手机上：** 会话列表和对话记录缓存在这台 iPhone 上。没连上电脑、重开 App 时都能直接看，页面上会提示你看的是缓存。电脑上的记录更全时以电脑为准，电脑那边没有了就保留手机上的。
- 设置 → 通用里可以清除手机上的缓存，电脑上的记录不受影响。
- **图片：** 会话里发出的图片显示成缩略图，点一下全屏看，能双指缩放、双击还原、分享或存到相册。图片存在电脑的 `~/.orbit-bridge/images/` 和手机的缓存里，换手机或清掉缓存后，连上电脑会自动取回。
- **复制一段文字：** 对话里长按消息，拖动两端的把手选中想要的部分再点「复制」。工具输出和终端输出也一样。会话菜单里的「复制」还能复制整段对话或最后一条回复。

## 用域名和 wss 连接（推荐公网服务器这么做）

App 可以用两种方式连接：

- **ws 直连：** `ws://服务器:8765`。每条消息本身都用配对密钥做了 AES-256-GCM 加密，内容别人看不到，但连接本身是明文，别人能看出你在连这个端口。为了这种方式能用，App 在 Info.plist 里允许了非 HTTPS 连接（`NSAllowsArbitraryLoads`）。
- **wss（TLS）：** 外面再套一层 TLS，看起来和普通 HTTPS 一样，适合放在公网服务器上。iPhone 只信任正规证书（比如 Let's Encrypt），自签证书连不上。

**方法一：Caddy 反向代理（最省事，自动申请证书）**

```
n.example.com {
    reverse_proxy /orbit* 127.0.0.1:8765
}
```

桥接程序只监听本机，并告诉手机实际地址：

```bash
bash start-bridge.sh --host 127.0.0.1 --public-url wss://n.example.com/orbit
```

**方法二：nginx 反向代理（已有证书时）**

```nginx
location /orbit {
    proxy_pass http://127.0.0.1:8765;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_read_timeout 1d;
}
```

启动命令同上。

**方法三：桥接程序直接用证书**

```bash
bash start-bridge.sh --tls-cert /etc/letsencrypt/live/n.example.com/fullchain.pem \
                     --tls-key  /etc/letsencrypt/live/n.example.com/privkey.pem \
                     --advertise n.example.com
```

运行桥接程序的用户要能读这两个文件。

已经配对过的电脑不用重新扫码：在 App 里进入这台电脑 →「修改连接地址」，填 `wss://n.example.com/orbit`。

## 第二步：拿到 IPA

云端没有 Xcode，所以这里给的是源码加自动打包方案。两种方式任选：

### 方式 A：从 Release 直接下载（推荐）

打开 https://github.com/949852071/orbit-ios/releases ，下载最新版本里的 `Orbit-<版本>-unsigned.ipa`。每次往 main 推代码，GitHub Actions 都会自动打新版本并发布。

### 方式 B：在自己的 Mac 上打

```bash
./scripts/build_unsigned_ipa.sh        # 产物在 dist/Orbit-unsigned.ipa
```

或者直接用 Xcode 打开 `ios/Orbit.xcodeproj`，在 Signing & Capabilities 里选你的 Team，改一下 Bundle Identifier（默认 `com.example.orbitremote`），连上 iPhone 点运行。

### 安装未签名 IPA

未签名的 IPA 要重签才能装到手机上：

- **Sideloadly / AltStore**：用你的 Apple ID 重签安装。免费 Apple ID 签的 App 7 天过期，要定期重签；付费开发者账号是一年。
- **自己的证书**：有企业证书或开发证书的话，用 `zsign`、`ios-app-signer` 之类工具重签。
- 第一次打开前，要在 iOS 设置 → 通用 → VPN 与设备管理里信任开发者。iOS 16 以上还要在设置 → 隐私与安全性里打开开发者模式。

## 服务器没有图形界面时怎么登录

在 App 里进入这台电脑，点「在手机上登录 Google 账号」：电脑会运行 `agy login --no-browser`，把登录链接发到手机。你在手机上登录后，把页面给的授权码粘贴进 App，电脑登录成功后会自动重启代理。也可以直接在电脑上运行 `agy login --no-browser` 完成同样的步骤。

## 第三步：配对和使用

1. 打开 Orbit → 我的电脑 → 右上角 +，扫电脑终端里的二维码。也可以用系统相机扫，会直接跳进 App。
2. 进入电脑，状态变成「已连接」后，选一个工作区新建会话，开始和代理对话。
3. 代理要改文件或跑命令时，会出现「允许 / 拒绝」卡片。
4. 「Antigravity 账号」里可以从手机触发电脑上的登录。

## 安全

- 每条消息都用 32 字节的配对密钥做 AES-256-GCM 加密，带时间戳和随机数，电脑端拒绝密钥不对、时间差超过 5 分钟或重复的消息（换一个连接重发也算重复），连续失败 10 次的地址封 10 分钟。
- 配对链接等于这台电脑上代理的控制权，只在自己的设备之间传。怀疑泄露就用 `--rotate-key` 重启。
- 手机只能在 `-w` 列出的目录里开会话。代理本身能做什么，还要看 agy 的权限设置。
- 因为消息自带加密，App 允许连接非 HTTPS 的地址（局域网、Tailscale 地址、ws:// 直连）。放在公网上更推荐用 wss，见上面「用域名和 wss 连接」。

## 已知限制

- **后台：** iOS 会在 App 退到后台后很快断开连接，所以离开 App 时的提醒不一定能到。需要可靠的推送，用「官方网页」页把官方网页加到主屏幕，它自带推送。
- **管的是 orbit-bridge 自己开的会话：** 桥接程序另外启动一个 `agy acp`，和你在终端里交互运行的 `agy` 是两个会话，不能直接接管终端里正在跑的那个。代理支持恢复会话时，「我的电脑」里会列出能恢复的旧会话。想接管终端里正在跑的会话，用 `agy --remote-control` 启动，再从「官方网页」页进去。
- **没有在真机上编译验证：** 代码是在没有 Xcode 的环境里写的。桥接程序用模拟代理跑过端到端测试；iOS 部分还需要在 Xcode 或 GitHub Actions 里第一次编译确认，有报错把日志发给我。
- ACP 各家实现支持的能力不同，比如会话列表、恢复会话、图片，Orbit 会按代理在 `initialize` 里报的能力显示。

## 开发

```bash
cd bridge && npm install && npm test   # 用 test/mock-agent.js 模拟代理，走一遍配对、登录、对话、审批、重放拦截
gem install xcodeproj && ruby tools/gen_xcodeproj.rb ios   # 加删 Swift 文件后重新生成工程
```
