# Orbit 使用指南（配图版）

照着这一页做，十分钟左右就能在 iPhone 上控制电脑里的 Antigravity。

![Orbit 的工作方式：iPhone 上的 Orbit App 通过加密连接找到电脑上的 orbit-bridge，orbit-bridge 再去调用 Antigravity CLI](images/how-it-works.svg)

一共四步：

1. [电脑上运行一行命令](#第-1-步电脑上运行一行命令)
2. [把 App 装到 iPhone 上](#第-2-步把-app-装到-iphone-上)
3. [扫码配对](#第-3-步扫码配对)
4. [开始使用](#第-4-步开始使用)

> 图里的地址、电脑名和路径都是示例。你自己电脑上显示的二维码和链接里有密钥，不要截图发给别人。

---

## 第 1 步：电脑上运行一行命令

### Linux

打开终端，粘贴这一行：

```bash
curl -fsSL https://raw.githubusercontent.com/949852071/orbit-ios/main/install.sh | bash
```

![Linux 上运行一行安装命令的示例输出](images/term-linux-install.svg)

它会自动做完这些事：

- 把 Orbit 下载到 `~/orbit-ios`（以后再运行就是更新）
- 缺 curl、tar、xz 就用系统的包管理器装上
- 没有 Node.js 18 以上，就从 nodejs.org 下载官方包并校验，放在 `~/.orbit-bridge/node`，不动系统目录
- 没有 Antigravity CLI，就用官方命令 `curl -fsSL https://antigravity.google/cli/install.sh | bash` 装上
- 检查 Antigravity 登录，没登录就带你登录
- 问你允许手机打开哪些项目目录，之后记住
- 有 systemd 的话装成后台服务：开机自动启动，出错自动重启，关掉终端也不会停（没有 systemd 时用 nohup 在后台运行）
- 装了 Tailscale 的话，二维码里自动用 Tailscale 地址，出门在外也能连
- 最后显示配对二维码

想直接指定项目目录：

```bash
curl -fsSL https://raw.githubusercontent.com/949852071/orbit-ios/main/install.sh | bash -s -- -w ~/code/a -w ~/code/b
```

### Windows

打开 PowerShell（开始菜单里搜「PowerShell」），粘贴这一行：

```powershell
irm https://raw.githubusercontent.com/949852071/orbit-ios/main/install.ps1 | iex
```

![Windows 上运行一行安装命令的示例输出](images/term-windows-install.svg)

它会自动做完这些事：

- 把 Orbit 下载到 `C:\Users\你的用户名\orbit-ios`（没有 git 就下载压缩包；以后再运行就是更新）
- 没有 Node.js 18 以上，就从 nodejs.org 下载官方 zip 包并校验，不需要管理员权限
- 没有 Antigravity CLI，就用官方命令 `irm https://antigravity.google/cli/install.ps1 | iex` 装上；再检查登录，没登录就打开浏览器登录
- 问你允许手机打开哪些项目目录（多个用英文分号 `;` 隔开），之后记住
- 设置成**跟着 Antigravity 启动**：每次登录 Windows 后在后台悄悄等着，Antigravity 桌面版或 `agy` 开着时才运行，完全退出 15 秒后自动停（只关窗口不算，要在托盘图标里选「退出」）
- 最后显示配对二维码

想让它登录后一直运行（不看 Antigravity 开没开），先设置一个变量再运行：

```powershell
$env:ORBIT_MODE = 'always'; irm https://raw.githubusercontent.com/949852071/orbit-ios/main/install.ps1 | iex
```

### 哪些步骤还得你自己动手

| 步骤 | 为什么脚本不能替你做 |
| --- | --- |
| 用 Google 账号登录 Antigravity | 登录要你本人在浏览器里同意。没有图形界面的服务器，可以在手机上登录，见[第 4 步](#没有图形界面的服务器怎么登录) |
| 选允许手机打开的项目目录 | 这决定手机能碰哪些文件，只有你知道该开哪些 |
| Linux 上输入 sudo 密码 | 装系统包和后台服务要管理员权限 |
| Windows 防火墙弹窗时点「允许」 | 选「专用网络」就行，这是系统的安全确认。脚本发现有拦截规则或网络是「公用」时，会给出要用管理员身份运行的修复命令 |
| 把 App 装到 iPhone 上 | 需要用你自己的 Apple ID 签名，见第 2 步 |

---

## 第 2 步：把 App 装到 iPhone 上

1. 打开 [Releases 页面](https://github.com/949852071/orbit-ios/releases/latest)，下载 `Orbit-<版本号>-unsigned.ipa`。不用登录 GitHub。
2. 用 [Sideloadly](https://sideloadly.io/) 或 [AltStore](https://altstore.io/) 加上你的 Apple ID 安装。免费 Apple ID 签的 App 7 天后要重签，付费开发者账号是一年。
3. 第一次打开前，到 iPhone 的「设置 → 通用 → VPN 与设备管理」里信任你的 Apple ID。iOS 16 以上还要在「设置 → 隐私与安全性」里打开「开发者模式」。

---

## 第 3 步：扫码配对

打开 Orbit，点「我的电脑」右上角的 **+**，扫电脑上显示的二维码。也可以用系统相机扫，会直接跳进 App。

配好后，电脑会出现在列表里：

<img src="images/app-machines.png" width="300" alt="App 里的「我的电脑」列表，显示一台示例电脑">

手机和电脑要在同一个局域网，或者都装了 Tailscale。二维码找不到了，可以在电脑上重新显示（见下面的[日常命令](#日常命令)）。

---

## 第 4 步：开始使用

### 进入电脑

点进电脑，能看到连接状态、Antigravity 账号、等你批准的操作、项目目录和会话列表。点右上角的气泡按钮，或在「新会话」里选一个项目目录，就能开一个新会话。

<img src="images/app-machine.png" width="300" alt="一台电脑的详情页：连接状态、项目目录和会话列表">

### 对话和审批

在会话里直接打字发给代理。代理的回复、计划和每一步操作都会实时显示。它要改文件或运行命令时，会弹出「允许 / 拒绝」卡片，你点了它才会继续。

<img src="images/app-session.png" width="300" alt="会话页：代理给出计划，准备修改一个文件，正在等你允许"> <img src="images/app-session-dark.png" width="300" alt="同一个会话的深色模式">

会话顶部可以切换**审批模式**（比如每次询问、自动改文件、只做计划）和**模型**，可选项由电脑上的 Antigravity 提供。截图里用的是示例代理，所以模型名是「示例模型」。长按一条消息可以复制，也可以选中其中一段复制。

### 设置

外观、语音输入、键盘快捷键、默认模型和审批权限、电脑与项目目录等都在「设置」里。

<img src="images/app-settings.png" width="300" alt="设置页">

### 没有图形界面的服务器怎么登录

在 App 里进入这台电脑，点「在手机上登录 Google 账号」。电脑会把登录链接发到手机，你在手机上登录后，把页面给的授权码粘贴回 App 就行。

---

## 日常命令

更新到最新版：**再运行一次第 1 步的那一行命令**。它会拉取新代码、更新依赖并重启后台，手机上的配对不变。App 的新版本在 [Releases](https://github.com/949852071/orbit-ios/releases) 下载后重新安装。

Linux：

![Linux 上的常用命令](images/term-linux-commands.svg)

Windows：

![Windows 上的常用命令](images/term-windows-commands.svg)

---

## 常见问题

**手机连不上电脑**
- 确认手机和电脑在同一个 Wi-Fi，或者都开着 Tailscale。
- Windows 检查防火墙有没有放行 Node.js 的「专用网络」。重新运行一次 `start-bridge.ps1 -Check`，有拦截规则或网络是「公用」时会提示怎么改。
- 看二维码里的地址对不对：开着 VPN / 代理软件时可能选到它的虚拟网卡，用 `--advertise 192.168.x.x` 指定电脑在 Wi-Fi 里的地址。
- Windows 跟随模式下，Antigravity 没开时桥接是停着的，这是正常的。
- 用 `--status`（Linux）或 `-Status`（Windows）看后台在不在运行。

**想换项目目录**
- Linux：`curl -fsSL https://raw.githubusercontent.com/949852071/orbit-ios/main/install.sh | bash -s -- --reset`
- Windows：`cd ~\orbit-ios; .\start-bridge.cmd -InstallAutostart -Reset`

**二维码被别人看到了**
- 运行 `--pair --rotate-key`（Linux）或 `-Pair --rotate-key`（Windows）换新密钥，旧的配对全部作废，再用手机重新扫。

更多细节（wss 和域名、协议说明、自己在 Mac 上打包等）见 [README](../README.md)。
