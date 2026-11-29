#!/usr/bin/env bash
# HiDPI 自动化（v0.6.3）：按桌面 profile 跑一次「缩放 + 原生截图尺寸」断言。
#
# 走主窗口的冒烟探针（smoke.js 的 hidpi 检查，仅 dpr > 1.5 时执行）：
#   - devicePixelRatio == 期望值
#   - captureScreenshot 的 PNG 像素尺寸 == CSS 视口 × dpr（原生侧真的按 2x 渲染）
#
# 覆盖两种桌面给 GTK 应用注入缩放的方式：
#   gnome — XDG_CURRENT_DESKTOP=GNOME，GDK_SCALE=2 / GDK_DPI_SCALE=0.5
#   kde   — XDG_CURRENT_DESKTOP=KDE，GDK_SCALE=2 / QT_SCALE_FACTOR=2
#
# 用法：scripts/linux/dev-hidpi-e2e.sh [gnome|kde|all] [app]
# 退出码：0 通过 / 1 失败 / 3 跳过（缺 Xvfb/openbox）
#
# 说明：WSLg 没有桌面 shell，这里用「桌面环境变量 + GDK_SCALE」模拟 GNOME/KDE
# 给 GTK 应用的缩放输入；真实 GNOME Session / Plasma 的观感仍需人工看一次。
set -uo pipefail

WHICH="${1:-all}"
APP="${2:-./zig-out/bin/zilt-app}"
EXPECT_DPR="${ZILT_HIDPI_DPR:-2}"
DISPLAY_NUM="${ZILT_HIDPI_DISPLAY:-:97}"

command -v Xvfb >/dev/null 2>&1 || { echo "SKIP: 缺少 Xvfb"; exit 3; }
command -v openbox >/dev/null 2>&1 || { echo "SKIP: 缺少 openbox"; exit 3; }
[ -x "$APP" ] || { echo "FAIL: 找不到 app: $APP"; exit 1; }
APP_ABS="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")"

XVFB_PID=""; OB_PID=""
cleanup() {
  [ -n "$OB_PID" ] && kill "$OB_PID" 2>/dev/null
  [ -n "$XVFB_PID" ] && kill "$XVFB_PID" 2>/dev/null
  wait 2>/dev/null
}
trap cleanup EXIT

export DISPLAY="$DISPLAY_NUM"
# 不复用别的步骤留下的 display：WebDriver E2E 的 Xvfb 是 1280x800，
# 2x 下窗口（1280x960 物理）装不下，布局/快照会挂住（CI 46229858911 两个 profile 均 124）。
pkill -f "Xvfb ${DISPLAY}" 2>/dev/null || true
sleep 0.3
rm -f "/tmp/.X${DISPLAY#:}-lock" 2>/dev/null || true
Xvfb "$DISPLAY" -screen 0 2400x1800x24 >/dev/null 2>&1 &
XVFB_PID=$!
for _ in $(seq 1 50); do xdpyinfo -display "$DISPLAY" >/dev/null 2>&1 && break; sleep 0.1; done
openbox >/dev/null 2>&1 &
OB_PID=$!
sleep 0.5

run_profile() {
  local name="$1" desktop="$2" qtscale="$3"
  local work="/tmp/zilt-hidpi-$name"
  rm -rf "$work"; mkdir -p "$work"
  echo "== profile: $name (GDK_SCALE=$EXPECT_DPR, XDG_CURRENT_DESKTOP=$desktop) =="
  # 前一步（如 WebDriver E2E）可能留下 app 实例：单实例会让新进程转交参数后
  # 立刻以 5 退出（CI 46226536847 实测 app_rc=5）
  pkill -x zilt-app 2>/dev/null || true
  sleep 0.3

  (
    cd "$work" || exit 1
    export XDG_CURRENT_DESKTOP="$desktop" XDG_SESSION_TYPE=x11 GDK_BACKEND=x11
    export GDK_SCALE="$EXPECT_DPR" GDK_DPI_SCALE=0.5
    export QT_SCALE_FACTOR="$qtscale"
    export WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1 LIBGL_ALWAYS_SOFTWARE=1
    export ZILT_LINUX_SMOKE=1
    # 只跑缩放探针（整跑 96 项在 2x 软件渲染下会超时，CI 46227852515）
    export ZILT_HIDPI_PROBE=1
    timeout 240 "$APP_ABS" >/dev/null 2>&1
    echo "app_rc=$?"
  )

  local log="$work/zilt.log"
  if [ ! -f "$log" ]; then
    echo "FAIL hidpi/$name: 没有 zilt.log（应用未启动）"; return 1
  fi
  grep -a "\[frontend\] hidpi" "$log" | tail -1
  local summary failed has_new
  summary=$(grep -a "\[linux-smoke\]" "$log" | grep -E "CHECKS PASSED|FAILED" | tail -1)
  echo "$summary"
  failed=$(printf '%s' "$summary" | sed -n 's/.*failed: \(.*\))/\1/p' | tr ',' '\n' | tr -d ' ' | sed '/^$/d')
  has_new=$(printf '%s\n' "$failed" | grep -x "hidpi" || true)
  if [ -n "$has_new" ] || ! grep -aq "\[frontend\] hidpi PASS" "$log"; then
    echo "FAIL hidpi/$name"
    grep -a "\[frontend\] hidpi" "$log" | tail -2
    return 1
  fi
  echo "PASS hidpi/$name"
  return 0
}

failed=0
case "$WHICH" in
  gnome) run_profile gnome GNOME 1 || failed=1 ;;
  kde)   run_profile kde   KDE   "$EXPECT_DPR" || failed=1 ;;
  all)
    run_profile gnome GNOME 1 || failed=1
    run_profile kde   KDE   "$EXPECT_DPR" || failed=1
    ;;
  *) echo "usage: $0 [gnome|kde|all] [app]"; exit 2 ;;
esac

if [ "$failed" -ne 0 ]; then
  echo "== HiDPI 断言失败 =="
  exit 1
fi
echo "== HiDPI 断言通过（$WHICH）=="
