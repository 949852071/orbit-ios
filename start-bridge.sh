#!/usr/bin/env bash
# Orbit 电脑端一键安装 + 启动（Linux）
#
#   bash start-bridge.sh                 缺什么装什么，然后启动并显示配对二维码
#   bash start-bridge.sh -w ~/code/a     指定允许手机打开的项目目录（可写多个 -w），会记住
#   bash start-bridge.sh --reset         忘掉记住的目录，重新选
#   bash start-bridge.sh --check         只安装和检查，不启动
#   bash start-bridge.sh --install-service   装成 systemd 后台服务（开机自启、崩溃自动重启）
#   bash start-bridge.sh --pair          服务模式下重新显示配对二维码（加 --rotate-key 换新密钥并重启服务）
#   bash start-bridge.sh --status        查看后台服务状态和最近日志
#   bash start-bridge.sh --uninstall-service  删除后台服务
#   bash start-bridge.sh --daemon        没有 systemd 时的后备：用 nohup 在后台跑，日志写到 ~/.orbit-bridge/bridge.log
#   bash start-bridge.sh --stop          停掉后台运行的桥接（--daemon 或 systemd 服务都行）
#
# 其他参数（--port、--rotate-key、--advertise 等）原样交给 orbit-bridge。
#
# 会自动安装的东西，都只来自官方渠道：
#   - curl、tar、xz、ca-certificates：用你发行版自己的包管理器（apt / dnf / yum / pacman / zypper / apk），需要 sudo
#   - Node.js：系统里没有 18 以上的版本时，从 nodejs.org 下载官方二进制包，校验 SHA-256 后
#              放到 ~/.orbit-bridge/node，不动系统目录，不需要 sudo
#   - Antigravity CLI：用官方安装命令 curl -fsSL https://antigravity.google/cli/install.sh | bash
#   - orbit-bridge 的 npm 依赖：只装在 bridge 文件夹里
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BRIDGE_DIR="$SCRIPT_DIR/bridge"
CONF_DIR="${ORBIT_CONFIG_DIR:-$HOME/.orbit-bridge}"
WS_FILE="$CONF_DIR/workspaces"
NODE_HOME="$CONF_DIR/node"
NODE_LINE="${ORBIT_NODE_LINE:-latest-v22.x}"
AGY_INSTALL_URL="https://antigravity.google/cli/install.sh"
INVOKED_FROM=$(pwd)

say()  { printf '%s\n' "$*"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
info() { printf '  \033[36m…\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
die()  { printf '  \033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }
interactive() { [[ -t 0 && -t 1 ]]; }
# 给可能卡住的命令加超时：tmo 秒数 命令...
tmo() { local t=$1; shift; if command -v timeout >/dev/null 2>&1; then timeout "$t" "$@"; else "$@"; fi; }
CURL=(curl -fsSL --connect-timeout 15 --retry 2)

[[ "$(uname -s)" == "Linux" ]] || die "这个脚本只支持 Linux。"

# ------------------------------------------------------------ 参数
CHECK_ONLY=0
RESET=0
MODE=run   # run / install / uninstall / status / pair / daemon / stop
SERVICE=orbit-bridge
UNIT_FILE="${ORBIT_UNIT_FILE:-/etc/systemd/system/$SERVICE.service}"
WS_CLI=()
PASS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) CHECK_ONLY=1 ;;
    --reset) RESET=1 ;;
    --install-service) MODE=install ;;
    --uninstall-service) MODE=uninstall ;;
    --status) MODE=status ;;
    --pair) MODE=pair ;;
    --daemon) MODE=daemon ;;
    --stop) MODE=stop ;;
    -w|--workspace)
      [[ $# -ge 2 ]] || die "$1 后面要跟一个目录"
      WS_CLI+=("$2"); shift ;;
    *) PASS+=("$1") ;;
  esac
  shift
done

say ""
say "Orbit 电脑端一键安装 + 启动"
say "---------------------------"

# ------------------------------------------------------------ 服务管理（不需要装依赖的几个命令）
SUDO=""
if [[ $(id -u) -ne 0 ]] && command -v sudo >/dev/null 2>&1; then SUDO="sudo"; fi

if [[ "$MODE" == "uninstall" ]]; then
  command -v systemctl >/dev/null 2>&1 || die "这台机器没有 systemd。"
  $SUDO systemctl disable --now "$SERVICE" 2>/dev/null || true
  $SUDO rm -f "$UNIT_FILE"
  $SUDO systemctl daemon-reload
  ok "后台服务已删除。配对密钥和记住的工作区还在 $CONF_DIR 里。"
  exit 0
fi
PID_FILE="$CONF_DIR/bridge.pid"
LOG_FILE="$CONF_DIR/bridge.log"
daemon_pid() {
  [[ -f "$PID_FILE" ]] || return 1
  local pid
  pid=$(cat "$PID_FILE" 2>/dev/null)
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null && { echo "$pid"; return 0; }
  return 1
}
if [[ "$MODE" == "status" ]]; then
  if command -v systemctl >/dev/null 2>&1 && [[ -f "$UNIT_FILE" ]]; then
    systemctl --no-pager status "$SERVICE" || true
    say ""
    say "最近的日志（完整日志：journalctl -u $SERVICE -f）："
    $SUDO journalctl -u "$SERVICE" -n 30 --no-pager || true
  elif pid=$(daemon_pid); then
    ok "桥接正在后台运行（进程 $pid）"
    say "最近的日志（完整日志：tail -f $LOG_FILE）："
    tail -n 30 "$LOG_FILE" 2>/dev/null || true
  else
    warn "桥接没有在后台运行。"
  fi
  exit 0
fi
if [[ "$MODE" == "stop" ]]; then
  stopped=0
  if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$SERVICE" 2>/dev/null; then
    info "正在停止 systemd 服务 $SERVICE（最多等 20 秒）"
    if ! tmo 20 $SUDO systemctl stop "$SERVICE"; then
      warn "服务 20 秒内没停下来，强制结束"
      $SUDO systemctl kill -s KILL "$SERVICE" 2>/dev/null || true
      tmo 10 $SUDO systemctl stop "$SERVICE" 2>/dev/null || true
    fi
    stopped=1
    ok "已停止 systemd 服务（开机还会自动启动，不想要就用 --uninstall-service）"
  fi
  if pid=$(daemon_pid); then
    kill "$pid" && stopped=1
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null
    rm -f "$PID_FILE"
    ok "已停止后台进程 $pid"
  fi
  [[ "$stopped" == "1" ]] || warn "没有在后台运行的桥接。"
  exit 0
fi

# ------------------------------------------------------------ 系统包
if [[ $(id -u) -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then SUDO="sudo"; fi
fi

PKG=""
for p in apt-get dnf yum pacman zypper apk; do
  if command -v "$p" >/dev/null 2>&1; then PKG="$p"; break; fi
done

pkg_install() {
  # 用法：pkg_install 包名...
  [[ -n "$PKG" ]] || die "认不出你的包管理器，请手动安装：$*"
  if [[ $(id -u) -ne 0 && -z "$SUDO" ]]; then
    die "需要 root 权限安装 $*，但没找到 sudo。请用 root 先装好这些包再运行。"
  fi
  info "用 $PKG 安装：$*（可能会让你输入 sudo 密码）"
  case "$PKG" in
    apt-get) $SUDO apt-get update -qq && $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" ;;
    dnf)     $SUDO dnf install -y -q "$@" ;;
    yum)     $SUDO yum install -y -q "$@" ;;
    pacman)  $SUDO pacman -Sy --noconfirm --needed "$@" ;;
    zypper)  $SUDO zypper --non-interactive install "$@" ;;
    apk)     $SUDO apk add --no-cache "$@" ;;
  esac
}

need_cmd() {
  # 用法：need_cmd 命令 apt包 dnf包 pacman包 zypper包 apk包
  local cmd=$1; shift
  command -v "$cmd" >/dev/null 2>&1 && return 0
  local pkg
  case "$PKG" in
    apt-get) pkg=$1 ;; dnf|yum) pkg=$2 ;; pacman) pkg=$3 ;; zypper) pkg=$4 ;; apk) pkg=$5 ;; *) pkg=$1 ;;
  esac
  pkg_install "$pkg"
  command -v "$cmd" >/dev/null 2>&1 || die "装完还是找不到 $cmd，请手动检查。"
}

need_cmd curl curl curl curl curl curl
need_cmd tar  tar  tar  tar  tar  tar
need_cmd xz   xz-utils xz xz xz xz
if [[ ! -s /etc/ssl/certs/ca-certificates.crt && ! -s /etc/pki/tls/certs/ca-bundle.crt && ! -s /etc/ssl/ca-bundle.pem ]]; then
  pkg_install ca-certificates || true
fi
ok "基础工具：curl、tar、xz"

# ------------------------------------------------------------ Node.js
node_ok() {
  command -v node >/dev/null 2>&1 || return 1
  local major
  major=$(node -p "process.versions.node.split('.')[0]" 2>/dev/null || echo 0)
  [[ "$major" -ge 18 ]]
}

install_node() {
  local arch
  case "$(uname -m)" in
    x86_64|amd64) arch=x64 ;;
    aarch64|arm64) arch=arm64 ;;
    armv7l) arch=armv7l ;;
    ppc64le) arch=ppc64le ;;
    s390x) arch=s390x ;;
    *) die "不支持的 CPU 架构：$(uname -m)，请手动安装 Node.js 18 以上。" ;;
  esac
  local base="https://nodejs.org/dist/$NODE_LINE"
  local tmp
  tmp=$(mktemp -d)
  info "从 nodejs.org 下载 Node.js（$NODE_LINE，linux-$arch）"
  "${CURL[@]}" "$base/SHASUMS256.txt" -o "$tmp/SHASUMS256.txt" || die "下载 Node.js 校验文件失败，检查一下网络。"
  local file
  file=$(grep -oE "node-v[0-9.]+-linux-$arch\.tar\.xz" "$tmp/SHASUMS256.txt" | head -n1)
  [[ -n "$file" ]] || die "nodejs.org 上没有 linux-$arch 的包。"
  curl -fL --connect-timeout 15 --retry 2 --max-time 900 --progress-bar "$base/$file" -o "$tmp/$file" || die "下载 Node.js 失败，检查一下网络。"
  (cd "$tmp" && grep " $file\$" SHASUMS256.txt | sha256sum -c --status) || die "Node.js 安装包校验不通过，已停止。"
  rm -rf "$NODE_HOME"
  mkdir -p "$NODE_HOME"
  tar -xJf "$tmp/$file" -C "$NODE_HOME" --strip-components=1
  rm -rf "$tmp"
  ok "Node.js 已装到 $NODE_HOME"
}

mkdir -p "$CONF_DIR"
chmod 700 "$CONF_DIR" 2>/dev/null || true
[[ -x "$NODE_HOME/bin/node" ]] && export PATH="$NODE_HOME/bin:$PATH"
if ! node_ok; then
  if command -v node >/dev/null 2>&1; then
    warn "系统里的 Node.js 是 $(node -v)，太旧了，另装一份新的（不影响系统那份）。"
  fi
  install_node
  export PATH="$NODE_HOME/bin:$PATH"
  node_ok || die "Node.js 安装后还是不可用。"
fi
ok "Node.js $(node -v)（$(command -v node)）"

# ------------------------------------------------------------ Antigravity CLI
export PATH="$HOME/.local/bin:$PATH"   # 官方安装脚本默认装到 ~/.local/bin/agy
if [[ -n "${ORBIT_AGENT_CMD:-}" ]]; then
  AGENT_CMD="$ORBIT_AGENT_CMD"
  ok "代理命令：$AGENT_CMD（来自 ORBIT_AGENT_CMD）"
else
  if ! command -v agy >/dev/null 2>&1; then
    info "没找到 agy，用官方安装命令安装 Antigravity CLI：$AGY_INSTALL_URL"
    "${CURL[@]}" "$AGY_INSTALL_URL" | bash || die "Antigravity CLI 安装失败。可以手动运行：curl -fsSL $AGY_INSTALL_URL | bash"
    hash -r
    command -v agy >/dev/null 2>&1 || die "装完还是找不到 agy，请确认 ~/.local/bin 在 PATH 里。"
  fi
  info "检查 Antigravity CLI"
  tmo 30 agy acp --help >/dev/null 2>&1 </dev/null || die "这个版本的 agy 不支持 acp，请先升级：curl -fsSL $AGY_INSTALL_URL | bash"
  ok "Antigravity CLI：$(tmo 15 agy --version 2>/dev/null </dev/null | head -n1)（$(command -v agy)）"
  AGENT_CMD="$(command -v agy) acp"
fi

# ------------------------------------------------------------ npm 依赖
if [[ ! -d "$BRIDGE_DIR/node_modules/ws" || ! -d "$BRIDGE_DIR/node_modules/qrcode-terminal" ]]; then
  info "安装 orbit-bridge 的依赖（只装在 bridge 文件夹里）"
  (cd "$BRIDGE_DIR" && tmo 900 npm install --omit=dev --no-audit --no-fund --loglevel=error --no-update-notifier </dev/null) \
    || die "依赖安装失败。网络不好的话可以先换镜像：npm config set registry https://registry.npmmirror.com"
fi
ok "orbit-bridge 依赖已就绪"

# ------------------------------------------------------------ 登录
if [[ -z "${ORBIT_AGENT_CMD:-}" ]]; then
  info "检查 Antigravity 登录状态"
  if tmo 30 agy login --status >/dev/null 2>&1 </dev/null; then
    ok "Antigravity 已登录"
  elif interactive; then
    say ""
    say "  还没登录 Antigravity。现在用你的 Google 账号登录："
    if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
      say "  浏览器会打开登录页，登录完回到这里。"
      agy login || true
    else
      say "  这台机器没有图形界面。下面会显示一个链接，在手机或别的电脑上打开登录，再把授权码粘贴回来。"
      agy login --no-browser || true
    fi
    if tmo 30 agy login --status >/dev/null 2>&1 </dev/null; then ok "登录成功"; else warn "还没登录成功，之后也可以在手机 App 里点「登录」，或者运行 agy login"; fi
  else
    warn "Antigravity 还没登录（现在没有可交互的终端，没法带你登录）。之后在手机 App 里点「登录」，或者运行 agy login（没有图形界面用 agy login --no-browser）"
  fi
fi

if [[ "$CHECK_ONLY" == "1" ]]; then
  say ""
  say "安装和检查都完成了。去掉 --check 就会启动。"
  exit 0
fi

# ------------------------------------------------------------ 工作区
[[ "$RESET" == "1" ]] && rm -f "$WS_FILE"
WS=()
abs_dir() { (cd "$1" 2>/dev/null && pwd); }
if [[ ${#WS_CLI[@]} -gt 0 ]]; then
  for d in "${WS_CLI[@]}"; do
    d="${d/#\~/$HOME}"
    a=$(abs_dir "$d") || die "目录不存在：$d"
    WS+=("$a")
  done
elif [[ -s "$WS_FILE" ]]; then
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    if [[ -d "$d" ]]; then WS+=("$d"); else warn "记住的目录不见了，已跳过：$d"; fi
  done < "$WS_FILE"
  [[ ${#WS[@]} -gt 0 ]] || die "记住的目录都不存在了，用 --reset 重新选。"
else
  DEFAULT_WS="$INVOKED_FROM"
  [[ "$DEFAULT_WS" == "$SCRIPT_DIR" ]] && DEFAULT_WS="$HOME"
  if interactive; then
    say ""
    say "  手机只能在你允许的项目目录里开会话。"
    say "  输入一个或多个目录，用空格分开（直接回车就用 $DEFAULT_WS）："
    read -r -p "  > " line || line=""
    [[ -n "$line" ]] || line="$DEFAULT_WS"
    read -r -a picks <<< "$line"
    for d in "${picks[@]}"; do
      d="${d/#\~/$HOME}"
      if a=$(abs_dir "$d"); then WS+=("$a"); else warn "跳过不存在的目录：$d"; fi
    done
    [[ ${#WS[@]} -gt 0 ]] || die "没有可用的目录。"
  else
    WS+=("$DEFAULT_WS")
    warn "没有可交互的终端，项目目录先用 $DEFAULT_WS。要换的话加上 -w 目录 再运行一次。"
  fi
fi
printf '%s\n' "${WS[@]}" > "$WS_FILE"
ok "工作区：${WS[*]}"

WS_ARGS=()
for d in "${WS[@]}"; do WS_ARGS+=(-w "$d"); done

# ------------------------------------------------------------ Tailscale
ADV_ARGS=()
if [[ " ${PASS[*]+${PASS[*]}} " != *" --advertise "* ]] && command -v tailscale >/dev/null 2>&1; then
  TS_IP=$(tmo 5 tailscale ip -4 2>/dev/null | head -n1 || true)
  if [[ -n "$TS_IP" ]]; then
    ADV_ARGS=(--advertise "$TS_IP")
    ok "检测到 Tailscale，二维码里用 $TS_IP，出门在外也能连"
  fi
fi

# ------------------------------------------------------------ 启动
NODE_BIN=$(command -v node)
ROTATE=0
SVC_PASS=()
for a in ${PASS[@]+"${PASS[@]}"}; do
  if [[ "$a" == "--rotate-key" ]]; then ROTATE=1; else SVC_PASS+=("$a"); fi
done
BRIDGE_ARGS=("$BRIDGE_DIR/src/bridge.js" --agent-cmd "$AGENT_CMD" ${ADV_ARGS[@]+"${ADV_ARGS[@]}"} "${WS_ARGS[@]}" ${SVC_PASS[@]+"${SVC_PASS[@]}"})
[[ -n "${ORBIT_CONFIG_DIR:-}" ]] && BRIDGE_ARGS+=(--config-dir "$CONF_DIR")

service_active() { command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$SERVICE" 2>/dev/null; }

if [[ "$MODE" == "pair" ]]; then
  if [[ "$ROTATE" == "1" ]]; then
    "$NODE_BIN" "${BRIDGE_ARGS[@]}" --rotate-key --print-pair
    if service_active; then
      tmo 30 $SUDO systemctl restart "$SERVICE" || $SUDO systemctl kill -s KILL "$SERVICE"
      ok "已换新密钥并重启后台服务，旧的手机配对已作废，请在 App 里删掉旧的再扫上面的码。"
    elif pid=$(daemon_pid); then
      kill "$pid"; sleep 1
      setsid nohup "$NODE_BIN" "${BRIDGE_ARGS[@]}" --no-qr >> "$LOG_FILE" 2>&1 < /dev/null &
      echo $! > "$PID_FILE"
      ok "已换新密钥并重启后台进程，旧的手机配对已作废，请在 App 里删掉旧的再扫上面的码。"
    fi
  else
    "$NODE_BIN" "${BRIDGE_ARGS[@]}" --print-pair
  fi
  exit 0
fi

if [[ "$MODE" == "install" ]]; then
  command -v systemctl >/dev/null 2>&1 || die "这台机器没有 systemd，没法装成后台服务。可以用 tmux 或 screen 跑这个脚本。"
  [[ "$ROTATE" == "1" ]] && "$NODE_BIN" "${BRIDGE_ARGS[@]}" --rotate-key --print-pair --no-qr >/dev/null
  sd_quote() {
    local v=$1
    v=${v//\\/\\\\}; v=${v//\"/\\\"}; v=${v//%/%%}; v=${v//\$/\$\$}
    printf '"%s"' "$v"
  }
  EXEC="$(sd_quote "$NODE_BIN")"
  for a in "${BRIDGE_ARGS[@]}"; do EXEC+=" $(sd_quote "$a")"; done
  RUN_USER=$(id -un)
  UNIT=$(cat <<UNIT
[Unit]
Description=Orbit Bridge（让 iPhone 远程控制 Antigravity CLI）
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$RUN_USER
Environment=HOME=$HOME
Environment=PATH=$(dirname "$NODE_BIN"):$HOME/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
WorkingDirectory=$BRIDGE_DIR
ExecStart=$EXEC --no-qr
Restart=always
RestartSec=3
TimeoutStopSec=10

[Install]
WantedBy=multi-user.target
UNIT
)
  info "写入 $UNIT_FILE"
  printf '%s\n' "$UNIT" | $SUDO tee "$UNIT_FILE" >/dev/null
  $SUDO systemctl daemon-reload
  $SUDO systemctl enable "$SERVICE" >/dev/null 2>&1
  info "正在启动后台服务（最多等 30 秒）"
  if ! tmo 30 $SUDO systemctl restart "$SERVICE"; then
    warn "旧的服务 30 秒内没停下来，强制结束后再启动"
    $SUDO systemctl kill -s KILL "$SERVICE" 2>/dev/null || true
    tmo 30 $SUDO systemctl restart "$SERVICE" || warn "服务还是没能重启，看看日志：journalctl -u $SERVICE -n 50"
  fi
  for _ in 1 2 3 4 5; do systemctl is-active --quiet "$SERVICE" && break; sleep 1; done
  if systemctl is-active --quiet "$SERVICE"; then
    ok "后台服务已启动，开机会自动运行，出错会自动重启。"
  else
    warn "服务没有起来，看看日志：journalctl -u $SERVICE -n 50"
  fi
  say ""
  "$NODE_BIN" "${BRIDGE_ARGS[@]}" --print-pair
  say "常用命令："
  say "  查看状态和日志：bash $SCRIPT_DIR/start-bridge.sh --status"
  say "  重新显示二维码：bash $SCRIPT_DIR/start-bridge.sh --pair"
  say "  换新密钥：      bash $SCRIPT_DIR/start-bridge.sh --pair --rotate-key"
  say "  更新并重启：    bash $SCRIPT_DIR/install.sh"
  say "  删除服务：      bash $SCRIPT_DIR/start-bridge.sh --uninstall-service"
  exit 0
fi

if service_active; then
  warn "后台服务 $SERVICE 正在运行，再启动一个会抢同一个端口。要看二维码用 --pair，要停就用 --stop。"
  exit 1
fi
if pid=$(daemon_pid); then
  warn "桥接已经在后台运行（进程 $pid）。要看二维码用 --pair，要停就用 --stop。"
  exit 1
fi

if [[ "$MODE" == "daemon" ]]; then
  [[ "$ROTATE" == "1" ]] && "$NODE_BIN" "${BRIDGE_ARGS[@]}" --rotate-key --print-pair --no-qr >/dev/null
  if command -v setsid >/dev/null 2>&1; then
    setsid nohup "$NODE_BIN" "${BRIDGE_ARGS[@]}" --no-qr >> "$LOG_FILE" 2>&1 < /dev/null &
  else
    nohup "$NODE_BIN" "${BRIDGE_ARGS[@]}" --no-qr >> "$LOG_FILE" 2>&1 < /dev/null &
  fi
  echo $! > "$PID_FILE"
  sleep 2
  if daemon_pid >/dev/null; then
    ok "桥接已在后台运行（进程 $(cat "$PID_FILE")），关掉终端也不会停。重启电脑后需要再运行一次 --daemon。"
  else
    die "后台进程没有起来，看看日志：tail -n 50 $LOG_FILE"
  fi
  say ""
  "$NODE_BIN" "${BRIDGE_ARGS[@]}" --print-pair
  say "常用命令：--status 看状态和日志，--pair 重新显示二维码，--stop 停止。"
  exit 0
fi

say ""
say "正在启动 orbit-bridge，用 Orbit App 扫下面的二维码配对。按 Ctrl+C 停止。"
cd "$BRIDGE_DIR"
[[ "$ROTATE" == "1" ]] && BRIDGE_ARGS+=(--rotate-key)
exec "$NODE_BIN" "${BRIDGE_ARGS[@]}"
