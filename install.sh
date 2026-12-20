#!/usr/bin/env bash
# Orbit 一行安装 / 更新（Linux）
#
#   curl -fsSL https://raw.githubusercontent.com/949852071/orbit-ios/main/install.sh | bash
#
# 第一次运行：下载 Orbit 到 ~/orbit-ios，装好依赖和 Antigravity CLI，引导登录，
#             装成后台服务（开机自启、崩溃重启），最后显示配对二维码。
# 再运行一次：更新到最新版并重启后台服务，配对不变。
#
# 要指定手机能打开的项目目录：curl -fsSL …/install.sh | bash -s -- -w ~/code/a -w ~/code/b
# 其余参数原样交给 start-bridge.sh。可选的环境变量：
#   ORBIT_DIR    装到哪里（默认 ~/orbit-ios）
#   ORBIT_MODE   service（有 systemd 时的默认）/ daemon（没有 systemd 时的默认）/ run（前台运行）/ check（只安装和检查）
set -euo pipefail

# 整个脚本包在函数里：curl | bash 时 bash 是从管道一边读一边执行的，
# 先把整段读完再执行，后面的命令改了标准输入也不会把剩下的脚本读丢。
main() {

  REPO_URL="${ORBIT_REPO_URL:-https://github.com/949852071/orbit-ios.git}"
  BRANCH="${ORBIT_BRANCH:-main}"
  TARBALL_URL="${ORBIT_TARBALL_URL:-https://codeload.github.com/949852071/orbit-ios/tar.gz/refs/heads/$BRANCH}"
  DIR="${ORBIT_DIR:-$HOME/orbit-ios}"
  MODE="${ORBIT_MODE:-}"

  ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
  warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }
  info() { printf '  \033[36m…\033[0m %s\n' "$*"; }
  die()  { printf '  \033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }

  [[ "$(uname -s)" == "Linux" ]] || die "这个脚本只支持 Linux，Windows 请看 README 里的 PowerShell 命令。"

  printf '\nOrbit 一行安装 / 更新\n---------------------\n'

  # ------------------------------------------------------------ 下载或更新代码
  if [[ -d "$DIR/.git" ]] && command -v git >/dev/null 2>&1; then
    info "更新 $DIR"
    GIT_TERMINAL_PROMPT=0 timeout 120 git -C "$DIR" pull --ff-only -q origin "$BRANCH" </dev/null || die "更新失败。$DIR 里有你改过的文件的话，先处理掉再运行。"
  elif [[ -e "$DIR" && ! -f "$DIR/start-bridge.sh" && -n "$(ls -A "$DIR" 2>/dev/null)" ]]; then
    die "$DIR 已经存在，但不是 Orbit。换个位置：ORBIT_DIR=~/别的目录 再运行。"
  elif command -v git >/dev/null 2>&1 && [[ ! -e "$DIR" ]]; then
    info "下载 Orbit 到 $DIR"
    GIT_TERMINAL_PROMPT=0 timeout 300 git clone -q --branch "$BRANCH" "$REPO_URL" "$DIR" </dev/null || die "下载失败，检查一下网络。"
  else
    command -v curl >/dev/null 2>&1 || die "需要 curl 或 git。"
    command -v tar >/dev/null 2>&1 || die "需要 tar。"
    info "下载 Orbit 到 $DIR（没有 git，用压缩包）"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL --connect-timeout 15 --retry 2 --max-time 300 "$TARBALL_URL" -o "$tmp/src.tgz" || die "下载失败，检查一下网络。"
    mkdir -p "$DIR"
    tar -xzf "$tmp/src.tgz" -C "$DIR" --strip-components=1
  fi
  ok "代码已是最新：$DIR"

  # ------------------------------------------------------------ 选运行方式
  if [[ -z "$MODE" ]]; then
    if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1 && { [[ $(id -u) -eq 0 ]] || command -v sudo >/dev/null 2>&1; }; then
      MODE=service
    else
      MODE=daemon
    fi
  fi

  # 从 curl | bash 运行时，标准输入是脚本本身。后面的提问（项目目录、登录）改从终端读；
  # 没有终端时给后面的命令接上 /dev/null，用默认值继续，不会停下来等输入。
  IN=/dev/stdin
  if [[ ! -t 0 ]]; then
    if [[ -t 1 ]] && (: </dev/tty) 2>/dev/null; then
      IN=/dev/tty
    else
      IN=/dev/null
      warn "没有可交互的终端，需要提问的地方都用默认值，不会停下来等输入。"
    fi
  fi

  # 停掉旧的 nohup 后台进程（systemd 服务不用停，下面会直接重启）
  CONF_DIR="${ORBIT_CONFIG_DIR:-$HOME/.orbit-bridge}"
  if [[ -f "$CONF_DIR/bridge.pid" ]] && kill -0 "$(cat "$CONF_DIR/bridge.pid" 2>/dev/null)" 2>/dev/null; then
    info "停止旧的后台进程"
    bash "$DIR/start-bridge.sh" --stop <"$IN" | sed -n '/✓\|!/p' || true
  fi

  case "$MODE" in
    service) info "接下来检查依赖，然后装成后台服务"
             exec bash "$DIR/start-bridge.sh" --install-service "$@" <"$IN" ;;
    daemon)  info "接下来检查依赖，然后在后台运行"
             exec bash "$DIR/start-bridge.sh" --daemon "$@" <"$IN" ;;
    run)     exec bash "$DIR/start-bridge.sh" "$@" <"$IN" ;;
    check)   exec bash "$DIR/start-bridge.sh" --check "$@" <"$IN" ;;
    *)       die "ORBIT_MODE 只能是 service、daemon、run 或 check。" ;;
  esac
}

main "$@"
