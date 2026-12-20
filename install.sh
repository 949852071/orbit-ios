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

REPO_URL="${ORBIT_REPO_URL:-https://github.com/949852071/orbit-ios.git}"
BRANCH="${ORBIT_BRANCH:-main}"
TARBALL_URL="${ORBIT_TARBALL_URL:-https://codeload.github.com/949852071/orbit-ios/tar.gz/refs/heads/$BRANCH}"
DIR="${ORBIT_DIR:-$HOME/orbit-ios}"
MODE="${ORBIT_MODE:-}"

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
info() { printf '  \033[36m…\033[0m %s\n' "$*"; }
die()  { printf '  \033[31m✗\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == "Linux" ]] || die "这个脚本只支持 Linux，Windows 请看 README 里的 PowerShell 命令。"

printf '\nOrbit 一行安装 / 更新\n---------------------\n'

# ------------------------------------------------------------ 下载或更新代码
if [[ -d "$DIR/.git" ]] && command -v git >/dev/null 2>&1; then
  info "更新 $DIR"
  git -C "$DIR" pull --ff-only -q origin "$BRANCH" || die "更新失败。$DIR 里有你改过的文件的话，先处理掉再运行。"
elif [[ -e "$DIR" && ! -f "$DIR/start-bridge.sh" && -n "$(ls -A "$DIR" 2>/dev/null)" ]]; then
  die "$DIR 已经存在，但不是 Orbit。换个位置：ORBIT_DIR=~/别的目录 再运行。"
elif command -v git >/dev/null 2>&1 && [[ ! -e "$DIR" ]]; then
  info "下载 Orbit 到 $DIR"
  git clone -q --branch "$BRANCH" "$REPO_URL" "$DIR"
else
  command -v curl >/dev/null 2>&1 || die "需要 curl 或 git。"
  command -v tar >/dev/null 2>&1 || die "需要 tar。"
  info "下载 Orbit 到 $DIR（没有 git，用压缩包）"
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL "$TARBALL_URL" -o "$tmp/src.tgz"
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

# 从 curl | bash 运行时，让后面的提问（项目目录、登录）能读到键盘
if [[ ! -t 0 ]] && (exec </dev/tty) 2>/dev/null; then exec </dev/tty; fi

case "$MODE" in
  service) bash "$DIR/start-bridge.sh" --stop >/dev/null 2>&1 || true
           exec bash "$DIR/start-bridge.sh" --install-service "$@" ;;
  daemon)  bash "$DIR/start-bridge.sh" --stop >/dev/null 2>&1 || true
           exec bash "$DIR/start-bridge.sh" --daemon "$@" ;;
  run)     exec bash "$DIR/start-bridge.sh" "$@" ;;
  check)   exec bash "$DIR/start-bridge.sh" --check "$@" ;;
  *)       die "ORBIT_MODE 只能是 service、daemon、run 或 check。" ;;
esac
