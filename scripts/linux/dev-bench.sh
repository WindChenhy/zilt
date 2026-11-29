#!/usr/bin/env bash
# v0.6.4 IPC/启动基准（取代 v0.2.5 的 dev-perf.sh——断言随冒烟项数走动态 grep，
# 并补齐 headless 分发吞吐 + GUI bench 探针 + bench-gate 回归门禁）。
#
# 三段：
#   1. 构建（ReleaseSafe 计时）
#   2. headless 基准（无 GUI：启动时间 / POST /zilt/ipc 分发吞吐 / 峰值 RSS）
#   3. GUI bench 探针（ZILT_BENCH=1：Xvfb 下 invoke 延迟 + 二进制 channel 回环）
# 结果合并进 .zilt-probe/bench-result.json；阈值门禁 perf/gate.json（bench-gate.mjs）。
#
# 用法：scripts/linux/dev-bench.sh [--skip-gui]
set -eu
cd "$(dirname "$0")/../.."
PROBE=".zilt-probe"
mkdir -p "$PROBE"
LOG="$PROBE/bench.log"
RESULT="$PROBE/bench-result.json"

export ZIG_LOCAL_CACHE_DIR="${ZIG_LOCAL_CACHE_DIR:-$HOME/.zcache/zilt-linux}"
export ZIG_GLOBAL_CACHE_DIR="${ZIG_GLOBAL_CACHE_DIR:-$HOME/.zcache/zig-global}"
export GDK_BACKEND=x11
export LIBGL_ALWAYS_SOFTWARE=1
export WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1

SKIP_GUI=0
[ "${1:-}" = "--skip-gui" ] && SKIP_GUI=1

{
  echo "== build (ReleaseSafe, cached after first run) =="
  /usr/bin/time -f "build_seconds=%e" zig build -Doptimize=ReleaseSafe 2>&1 | tail -1

  echo "== headless bench =="
  rm -f zilt.log
  python3 scripts/bench_headless.py --exe ./zig-out/bin/zilt-app --out "$PROBE/bench-headless.json"
} > "$LOG" 2>&1

if [ "$SKIP_GUI" = "0" ]; then
  # GUI bench 探针需要回声服务器吗？——bench 套件只用 greet/channel 回环，不依赖 echo。
  # 但 ZILT_LINUX_SMOKE=1 注入的冒烟脚本会跑 bench-only 分支（__ZILT_BENCH_ONLY__ 抢先 return），
  # 不会触碰任何 echo 依赖项，因此不需要拉起 http_echo/ws_echo。
  echo "== gui bench probe (ZILT_BENCH=1, xvfb) ==" >> "$LOG"
  rm -f zilt.log
  set +e
  ZILT_LINUX_SMOKE=1 ZILT_BENCH=1 \
    timeout 180 xvfb-run -a --server-args="-screen 0 1280x800x24" ./zig-out/bin/zilt-app >> "$LOG" 2>&1
  gui_code=$?
  set -e
  if [ $gui_code -ne 0 ]; then
    echo "GUI bench probe failed with exit $gui_code" >> "$LOG"
  fi
fi

GATE_ARGS=(--headless "$PROBE/bench-headless.json")
if [ "$SKIP_GUI" = "0" ] && grep -aq "\[frontend\] \[bench\]" zilt.log 2>/dev/null; then
  GATE_ARGS+=(--log zilt.log)
fi

node scripts/bench-gate.mjs "${GATE_ARGS[@]}" --out "$RESULT" 2>&1 | tee -a "$LOG"
gate_code=${PIPESTATUS[0]}

echo "== summary ==" 
grep -a "build_seconds\|startup_ms\|ipc_ops_per_s\|rss_peak_mb" "$PROBE/bench-headless.json" || true
grep -a "\[frontend\] \[bench\]" zilt.log 2>/dev/null | tail -3 || true
tail -3 "$LOG"
exit $gate_code
