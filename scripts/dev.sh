#!/usr/bin/env bash
# zig build dev 的 POSIX 实现（Linux / macOS；模板跨平台 dev）——
# 与 src/tools/dev.zig（Windows）同一编排语义：
#   1. spawn frontend dev_command（cwd = frontend dir）
#   2. TCP 直连 127.0.0.1 探测等待 dev_url（规避 getaddrinfo localhost 双栈歧义）
#   3. 注入 ZILT_DEV_URL（或 ZILT_DEV_PROXY=反代模式）后拉起应用；
#      同时注入 ZILT_DEV_STATE=1，并在直连 URL 上附加 ?zilt_dev=1（热重载状态保留）
#   4. ZILT_DEV_WATCH=1：盯 src/**.zig 与 build.zig* 的 mtime → 先杀应用
#      → 等 zig build --watch 写出新 exe → 拉起；`zig build --watch` 的重建/错误
#      输出直接在控制台
# 参数（由 build.zig 的 dev step 注入，与 dev.zig 相同顺序）：
#   dev.sh <exe-path> <dev-command|-> <dev-url|-> <wait-timeout-secs> <frontend-dir> [proxy-flag]
set -u
# 调试：ZILT_DEV_DEBUG=1 时把执行轨迹打到 stderr（CI 排障用，不影响正常输出）
[ "${ZILT_DEV_DEBUG:-0}" = "1" ] && set -x
EXE="$1"; DEV_CMD="$2"; DEV_URL="$3"; WAIT_SECS="${4:-90}"; FRONTEND_DIR="$5"; PROXY_FLAG="${6:--}"

log() { echo "[dev] $*"; }
DEV_PID=""; WATCH_PID=""; APP_PID=""
MARKER="${TMPDIR:-/tmp}/.zilt-dev-marker-$$"
# 递归终止进程树：dev 命令常再派生 node/npm/vite 子进程，只杀父进程会留下孤儿
# （孤儿继承 stdout/stderr 会让 CI step 管道迟迟不 EOF，表现为步骤挂到超时）。
kill_tree() {
  local pid="$1" child
  if command -v pgrep >/dev/null 2>&1; then
    for child in $(pgrep -P "$pid" 2>/dev/null); do
      kill_tree "$child"
    done
  fi
  kill "$pid" 2>/dev/null
}
cleanup() {
  [ -n "$APP_PID" ] && kill_tree "$APP_PID"
  [ -n "$WATCH_PID" ] && kill_tree "$WATCH_PID"
  [ -n "$DEV_PID" ] && kill_tree "$DEV_PID"
  rm -f "$MARKER" 2>/dev/null
  wait 2>/dev/null
}
trap cleanup EXIT INT TERM

# bash 内建 /dev/tcp 直连探测（仅在子 shell 内打开，退出自动关闭，不在父 shell exec 关 fd——
# macOS bash 3.2 下父 shell 关未开启的 fd 会直接终止脚本）；无 /dev/tcp 特性时退回 nc -z。
tcp_probe() {
  local port="$1"
  if (exec 3<>"/dev/tcp/127.0.0.1/$port") >/dev/null 2>&1; then
    return 0
  fi
  if command -v nc >/dev/null 2>&1; then
    nc -z 127.0.0.1 "$port" >/dev/null 2>&1 && return 0
  fi
  return 1
}

# 文件 mtime（秒）：GNU stat -c / BSD(macOS) stat -f
file_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %Y "$1" 2>/dev/null || echo 0
}

# ---- 1) spawn dev 命令 ----
if [ -n "$DEV_CMD" ] && [ "$DEV_CMD" != "-" ]; then
  log "frontend dev command: $DEV_CMD"
  (cd "$FRONTEND_DIR" && exec sh -c "$DEV_CMD") &
  DEV_PID=$!
  log "pid=$DEV_PID"
fi

# ---- 2) TCP 等待 dev_url ----
hostport() {
  # http://127.0.0.1:5173 → 5173（探测只对 127.0.0.1：与 dev.zig 同语义）
  printf '%s' "$1" | sed -E 's#^[a-z]+://[^/]*:([0-9]+).*#\1#'
}
if [ -n "$DEV_URL" ] && [ "$DEV_URL" != "-" ]; then
  PORT="$(hostport "$DEV_URL")"
  if [ -z "$PORT" ]; then log "cannot parse dev url: $DEV_URL"; exit 2; fi
  MAX=$(( WAIT_SECS / 2 ))
  [ "$MAX" -lt 1 ] && MAX=1
  log "waiting for frontend dev server on $DEV_URL (port $PORT) ..."
  OK=0
  i=0
  while [ "$i" -lt "$MAX" ]; do
    if tcp_probe "$PORT"; then OK=1; break; fi
    sleep 2
    i=$((i + 1))
  done
  if [ "$OK" != "1" ]; then log "dev server not reachable after ${WAIT_SECS}s"; exit 3; fi
  log "dev server ready"
fi

# ---- 3) 注入环境并拉起应用 ----
# 热重载状态保留（与 dev.zig 对齐）：前端 dev_state.js 在 ?zilt_dev=1 时恢复 tab/滚动/焦点/草稿
export ZILT_DEV_STATE=1
if [ -n "$DEV_URL" ] && [ "$DEV_URL" != "-" ]; then
  if [ "$PROXY_FLAG" = "1" ]; then
    export ZILT_DEV_PROXY="$DEV_URL"
    log "ZILT_DEV_PROXY=${DEV_URL}（反代模式：应用保持自身 origin）"
  else
    case "$DEV_URL" in
      *\?*) DEV_STATE_URL="$DEV_URL" ;;
      *) DEV_STATE_URL="${DEV_URL}?zilt_dev=1" ;;
    esac
    export ZILT_DEV_URL="$DEV_STATE_URL"
    # 变量后紧跟非 ASCII 字符（全角括号）时必须加花括号：macOS bash 3.2 会把多字节字符吞进变量名
    log "ZILT_DEV_URL=${DEV_STATE_URL}（热重载状态保留已启用）"
  fi
fi
if [ ! -x "$EXE" ]; then
  log "app binary is not executable: $EXE"
  exit 4
fi
log "launching app: $EXE"
"$EXE" &
APP_PID=$!

# ---- 4) 热重启（ZILT_DEV_WATCH=1）----
WATCH="${ZILT_DEV_WATCH:-0}"
RESTARTS=0
if [ "$WATCH" = "1" ]; then
  log "hot-restart enabled (ZILT_DEV_WATCH=1): watching src/**.zig + build.zig*"
  touch "$MARKER"
  zig build --watch &
  WATCH_PID=$!
  sleep 1
  while kill -0 "$WATCH_PID" 2>/dev/null && kill -0 "$APP_PID" 2>/dev/null; do
    BEFORE="$(find src build.zig -name '*.zig' -newer "$MARKER" 2>/dev/null | head -1)"
    if [ -z "$BEFORE" ]; then sleep 1; continue; fi
    touch "$MARKER"
    RESTARTS=$((RESTARTS + 1))
    log "source changed -> restarting app (restart #$RESTARTS)"
    kill "$APP_PID" 2>/dev/null; wait "$APP_PID" 2>/dev/null
    # 等构建器写入新 exe（最长 120s）
    PRE="$(file_mtime "$EXE")"
    WAITED=0
    while [ "$WAITED" -lt 120 ]; do
      CUR="$(file_mtime "$EXE")"
      if [ "$CUR" -gt "$PRE" ]; then log "rebuild finished -> relaunching"; break; fi
      sleep 1; WAITED=$((WAITED + 1))
    done
    "$EXE" &
    APP_PID=$!
  done
fi

# 非 watch：等应用退出
if [ "$WATCH" != "1" ]; then
  wait "$APP_PID"
fi
log "app exited (restarts=$RESTARTS)"
