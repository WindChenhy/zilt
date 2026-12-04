#!/usr/bin/env bash
# v0.7.7 插件分发/运维/监督 E2E（DESIGN_v0.7.7-v0.8 §1.4 验收项）。
#
# 覆盖：
#   1. add（本地 git）→ lock 生成 → verify 通过
#   2. 篡改文件 → verify 失败（tree_mismatch）
#   3. update 权限变化 → 未 --yes 中止且磁盘未改 → --yes 落位
#   4. remove → 被 Config.plugins 引用时拒绝 → --force 删除
#   5. registry v1：search / info / add（本地 registry.json，离线）
#   6. 崩溃监督：kill 插件进程 → 自动重启 → 连续 kill 超预算 → disabled
#      （headless 模式，无 GUI 依赖；state.json 供 CLI 读取）
#
# 退出码：0 全通；非 0 = 失败项数（脚本内 fail 计数）。
set -u
cd "$(dirname "$0")/../.."
ROOT="$PWD"
pick_bin() { for c in "$@"; do [ -x "$c" ] && { echo "$c"; return; }; done; }
ZILT="$(pick_bin "$ROOT/zig-out/bin/zilt" "$ROOT/zig-out/bin/zilt.exe")"
APP_GUI="$(pick_bin "$ROOT/zig-out/bin/zilt-app.exe" "$ROOT/zig-out/bin/zilt-app")"
# 随机端口：CI 上残留实例占端口会让后续调用打到旧进程（实测误判）
PORT="${ZILT_PLUGIN_E2E_PORT:-$(( 9000 + RANDOM % 800 ))}"
fail=0
ok() { echo "  PASS $*"; }
bad() { echo "  FAIL $*"; fail=$((fail + 1)); }

[ -n "$ZILT" ] || { echo "missing zig-out/bin/zilt (run: zig build)"; exit 1; }

# 临时目录放项目内（.zilt-probe）：路径形态对 bash / python / Windows 一致
TMP="$ROOT/.zilt-probe/plugin-e2e"
rm -rf "$TMP"
mkdir -p "$TMP"
# MSYS/Git Bash：转成 Windows 原生路径（git.exe / 原生 zilt.exe 不认 /d/... 形态）
if TMP_W="$(cd "$TMP" && pwd -W 2>/dev/null)"; then
  case "$TMP_W" in [A-Za-z]:*) TMP="$TMP_W" ;; esac
fi
trap 'rm -rf "$TMP"; [ -n "${APP_PID:-}" ] && kill "$APP_PID" 2>/dev/null' EXIT

# ---------------------------------------------------------------------------
# 1) add → lock → verify
# ---------------------------------------------------------------------------
echo "== 1. add / lock / verify =="
"$ZILT" plugin new e2e-plug --dir="$TMP/src" >/dev/null 2>&1
( cd "$TMP/src" && git init -q . && git add -A && git -c user.email=ci@zilt -c user.name=ci commit -qm v1 )
mkdir -p "$TMP/proj" && cd "$TMP/proj"
"$ZILT" plugin add "$TMP/src" >/dev/null 2>&1 || bad "plugin add"
[ -f plugins.lock.json ] && ok "lock 已生成" || bad "lock 缺失"
grep -q '"tree_sha256"' plugins.lock.json && ok "lock 含 tree_sha256" || bad "lock 字段"
"$ZILT" plugin verify >/dev/null 2>&1 && ok "verify 通过" || bad "verify 应通过"
"$ZILT" plugin list --json | grep -q '"name":"e2e-plug"' && ok "list --json 可解析" || bad "list --json"

# ---------------------------------------------------------------------------
# 2) 篡改 → verify 失败
# ---------------------------------------------------------------------------
echo "== 2. 篡改检测 =="
echo "tamper" >> plugins/e2e-plug/bin/demo2.mjs
"$ZILT" plugin verify >/dev/null 2>&1 && bad "verify 应失败（被篡改）" || ok "verify 检出 tree_mismatch"
"$ZILT" plugin verify --json | grep -q 'tree_mismatch' && ok "verify --json 含 tree_mismatch" || bad "verify --json 字段"

# ---------------------------------------------------------------------------
# 3) update 权限变更门禁
# ---------------------------------------------------------------------------
echo "== 3. update 权限 diff =="
( cd "$TMP/src" && python3 - <<'PY'
import io, json
p = 'zilt-plugin.json'
d = json.load(io.open(p, encoding='utf-8'))
d['version'] = '0.2.0'
d['permissions'] = {'fs': ['appData/**']}
io.open(p, 'w', encoding='utf-8').write(json.dumps(d, indent=2, ensure_ascii=False))
PY
  git add -A && git -c user.email=ci@zilt -c user.name=ci commit -qm "v0.2.0 + fs perm" )
"$ZILT" plugin update e2e-plug >/dev/null 2>&1 && bad "update 无 --yes 应中止" || ok "update 权限变化需 --yes"
grep -q '"version": "0.1.0"' plugins/e2e-plug/zilt-plugin.json && ok "未 --yes 时磁盘未改" || bad "未 --yes 却改了磁盘"
"$ZILT" plugin update e2e-plug --yes >/dev/null 2>&1 && ok "update --yes 落位" || bad "update --yes"
grep -q '"version": "0.2.0"' plugins/e2e-plug/zilt-plugin.json && ok "版本已升到 0.2.0" || bad "版本未升"
grep -q 'appData' plugins.lock.json && ok "lock 权限快照已更新" || bad "lock 权限未更新"
"$ZILT" plugin verify >/dev/null 2>&1 && ok "升级后 verify 通过" || bad "升级后 verify"

# ---------------------------------------------------------------------------
# 4) remove 引用检查
# ---------------------------------------------------------------------------
echo "== 4. remove =="
mkdir -p src
printf 'pub const app_id = "app.zilt.desktop";\nconst p = .{ .path = "plugins/e2e-plug" };\n' > src/project.zig
"$ZILT" plugin remove e2e-plug >/dev/null 2>&1 && bad "remove 应拒绝（仍被引用）" || ok "引用检查生效"
"$ZILT" plugin remove e2e-plug --force >/dev/null 2>&1 && ok "remove --force" || bad "remove --force"
[ -d plugins/e2e-plug ] && bad "目录未删除" || ok "目录已删除"
grep -q 'e2e-plug' plugins.lock.json && bad "lock 条目未删" || ok "lock 条目已删"

# ---------------------------------------------------------------------------
# 5) registry v1（本地静态 JSON，离线）
# ---------------------------------------------------------------------------
echo "== 5. registry v1 =="
cat > "$TMP/registry.json" <<JSON
{
  "version": 1,
  "updated_at": "2026-12-01T00:00:00Z",
  "plugins": [
    {
      "name": "reg-plug",
      "description": "registry E2E",
      "repo": "$TMP/src",
      "categories": ["test"],
      "versions": [
        {"version": "0.2.0", "rev": "master", "permissions": {"fs": ["appData/**"]}}
      ]
    }
  ]
}
JSON
export ZILT_PLUGIN_REGISTRY="$TMP/registry.json"
"$ZILT" plugin search reg >/dev/null 2>&1 && ok "search" || bad "search"
"$ZILT" plugin info reg-plug --json | grep -q '"versions"' && ok "info --json" || bad "info --json"
"$ZILT" plugin add reg-plug >/dev/null 2>&1 && bad "registry add 无 --yes 应要求确认" || ok "registry add 权限需确认"
"$ZILT" plugin add reg-plug --yes >/dev/null 2>&1 && ok "registry add --yes" || bad "registry add --yes"
"$ZILT" plugin verify >/dev/null 2>&1 && ok "registry 安装后 verify 通过" || bad "registry 安装后 verify"

# ---------------------------------------------------------------------------
# 6) 崩溃监督（headless：无 GUI 依赖）
# ---------------------------------------------------------------------------
echo "== 6. 崩溃重启 / 禁用 =="
if [ -z "$APP_GUI" ]; then
  echo "  SKIP 无 zilt-app（仅工具链构建）"
else
  export XDG_DATA_HOME="$TMP/data"
  mkdir -p "$XDG_DATA_HOME"
  # 各平台 appData 根（Windows 用 LOCALAPPDATA，app 不读 XDG_*）
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) APP_DATA="$LOCALAPPDATA/app.zilt.desktop" ;;
    Darwin) APP_DATA="$HOME/Library/Application Support/app.zilt.desktop" ;;
    *) APP_DATA="$XDG_DATA_HOME/app.zilt.desktop" ;;
  esac
  # 各平台 appData 根（Windows 用 LOCALAPPDATA，app 不读 XDG_*）
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) APP_DATA="$LOCALAPPDATA/app.zilt.desktop" ;;
    Darwin) APP_DATA="$HOME/Library/Application Support/app.zilt.desktop" ;;
    *) APP_DATA="$XDG_DATA_HOME/app.zilt.desktop" ;;
  esac
  # 应用侧只装载仓库内的 demo 插件（zig-out/plugins/demo）
  ( cd "$ROOT" && ZILT_HEADLESS=1 ZILT_HEADLESS_PORT="$PORT" "$APP_GUI" >/dev/null 2>&1 & echo $! > "$TMP/app.pid" )
  APP_PID="$(cat "$TMP/app.pid")"
  ready=0
  for _ in $(seq 1 80); do
    if curl -s -m 1 "http://127.0.0.1:$PORT/zilt/health" 2>/dev/null | grep -q '^ok$'; then ready=1; break; fi
    sleep 0.5
  done
  if [ "$ready" != "1" ]; then
    bad "headless 启动失败"
  else
    call() { curl -s -m 8 -X POST "http://127.0.0.1:$PORT/zilt/ipc" -d '{"method":"demo.echo","args":{"msg":"e2e"}}'; }
    call | grep -q 'e2e' && ok "首次调用" || bad "首次调用"

    # 跨平台杀插件进程（Linux: pgrep/kill；Windows: taskkill）
    kill_plugin() {
      if command -v pgrep >/dev/null 2>&1; then
        pid="$(pgrep -f 'demo-plugin' 2>/dev/null | head -1)"
        [ -n "$pid" ] && kill -9 "$pid" 2>/dev/null && return 0
        return 1
      fi
      if command -v taskkill >/dev/null 2>&1; then
        taskkill //F //IM demo-plugin.exe >/dev/null 2>&1 && return 0
      fi
      return 1
    }

    k=0
    for attempt in 1 2 3; do
      kill_plugin || echo "  note: kill#$attempt 未找到插件进程"
      k=$((k + 1))
      sleep "$(( (1 << (attempt - 1)) + 1 ))"
      call | grep -q 'e2e' && ok "kill#$k 后自动重启" || bad "kill#$k 后未恢复"
    done
    # 第 4 次 kill：窗口内预算耗尽 → disabled
    kill_plugin || echo "  note: 第 4 次 kill 未找到插件进程"
    sleep 3
    call | grep -q 'e2e' && bad "超预算仍可用（应 disabled）" || ok "连续崩溃后 disabled"

    STATE="$APP_DATA/plugins/state.json"
    [ -f "$STATE" ] && ok "state.json 已生成" || bad "state.json 缺失"
    grep -q '"state":"disabled"' "$STATE" && ok "state.json 记录 disabled" || bad "state 未 disabled"
    grep -q '"restarts":3' "$STATE" && ok "state.json 记录 restarts=3" || bad "restarts 计数"
    [ -f "$APP_DATA/plugins/demo.log" ] && ok "插件日志已生成" || bad "插件日志缺失"
    # CLI 读同一快照
    "$ZILT" plugin status --json | grep -q '"state":"disabled"' && ok "plugin status --json" || bad "plugin status"
    kill "$APP_PID" 2>/dev/null
    wait "$APP_PID" 2>/dev/null
    APP_PID=""
  fi
fi

# ---------------------------------------------------------------------------
# 7) 开发/测试回路（v0.7.8-c）：plugin test（zilt-plugin.test.json）+ dev --no-watch
# ---------------------------------------------------------------------------
echo "== 7. plugin dev / test =="
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    # Git Bash 的 PATH 是 POSIX 形态（/c/...），Windows 子进程（cmd/node）解析不到；
    # 本段在 Windows 上跳过，由 CI 的 Linux/macOS 作业严格覆盖。
    echo "  SKIP Windows（Git Bash PATH 形态）；由 Linux/macOS CI 覆盖"
    ;;
  *)
if ! command -v node >/dev/null 2>&1; then
  echo "  SKIP 无 node（dev/test 需要 Node 插件入口）"
else
  "$ZILT" plugin new devplug --dir="$TMP/devplug" >/dev/null 2>&1
  # 模板 hello 的返回是 {"hello":"<name>"}（见 plugin_node_entry.zig）
  cat > "$TMP/devplug/zilt-plugin.test.json" <<'JSON'
{"calls":[{"name":"hello","arguments":{"name":"zilt"},"expect":{"text":"{\"hello\":\"zilt\"}"}}]}
JSON
  "$ZILT" plugin test "$TMP/devplug" >/dev/null 2>&1 && ok "plugin test 通过" || bad "plugin test"
  # 期望值错误 → 必须 exit 1（负例）
  cat > "$TMP/devplug/zilt-plugin.test.json" <<'JSON'
{"calls":[{"name":"hello","arguments":{"name":"zilt"},"expect":{"text":"definitely-wrong"}}]}
JSON
  "$ZILT" plugin test "$TMP/devplug" >/dev/null 2>&1 && bad "plugin test 负例应失败" || ok "plugin test 负例 exit 1"
  "$ZILT" plugin dev "$TMP/devplug" --no-watch --call 'hello={"name":"zilt"}' 2>&1 | grep -q '"hello"' \
    && ok "plugin dev --call 回环" || bad "plugin dev --call"
fi
    ;;
esac

# ---------------------------------------------------------------------------
# 8) 沙箱模式上报（v0.8.0）：auto 下按平台能力如实报 bwrap/job/cooperative
# ---------------------------------------------------------------------------
echo "== 8. 沙箱模式 =="
# v0.8.4：宿主 detect() 是「实测可用」而非「文件存在」——这里的期望值必须同口径，
# 否则容器里（bwrap 建 netns 失败 / sandbox-exec 一用就 Abort）会误报。
case "$(uname -s)" in
  Linux*)
    if command -v bwrap >/dev/null 2>&1 && bwrap --ro-bind / / --unshare-net /usr/bin/true >/dev/null 2>&1; then
      expect_mode="bwrap"
    else
      expect_mode="cooperative"
    fi
    ;;
  Darwin*)
    if [ -x /usr/bin/sandbox-exec ] && sandbox-exec -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1; then
      expect_mode="sandbox-exec"
    else
      expect_mode="cooperative"
    fi
    ;;
  *) expect_mode="job" ;;
esac
if [ -n "${APP_DATA:-}" ] && [ -f "$APP_DATA/plugins/state.json" ]; then
  # 上一段的 state.json 就是 auto 档产物（Config.plugin_sandbox 默认 auto）
  actual=$(sed -n 's/.*"sandboxMode":"\([^"]*\)".*/\1/p' "$APP_DATA/plugins/state.json" | head -1)
  if [ "$actual" = "$expect_mode" ] || { [ "$expect_mode" = "cooperative" ] && [ "$actual" = "cooperative" ]; }; then
    ok "sandboxMode=${actual}（期望 ${expect_mode}）"
  else
    bad "sandboxMode=${actual}（期望 ${expect_mode}）"
  fi
else
  echo "  SKIP 无状态快照"
fi

# ---------------------------------------------------------------------------
# 9) 运行时权限（v0.8.1）：deny → ScopeDenied；grant 后放行（headless 无 exec →
#    ScopeUnavailable 也算"授权已通过"）；revoke 后再次拒绝；ACL 文件落盘
# ---------------------------------------------------------------------------
echo "== 9. 运行时权限 =="
if [ -z "${APP_GUI:-}" ]; then
  echo "  SKIP 无 zilt-app"
else
  P2=$(( PORT + 1 ))
  export XDG_DATA_HOME="$TMP/data2"
  mkdir -p "$XDG_DATA_HOME"
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) AD2="$LOCALAPPDATA/app.zilt.desktop" ;;
    Darwin) AD2="$HOME/Library/Application Support/app.zilt.desktop" ;;
    *) AD2="$XDG_DATA_HOME/app.zilt.desktop" ;;
  esac
  ( cd "$ROOT" && ZILT_HEADLESS=1 ZILT_HEADLESS_PORT="$P2" ZILT_PLUGIN_PERMISSIONS=deny "$APP_GUI" >/dev/null 2>&1 & echo $! > "$TMP/app2.pid" )
  APP_PID="$(cat "$TMP/app2.pid")"
  ready2=0
  for _ in $(seq 1 80); do
    if curl -s -m 1 "http://127.0.0.1:$P2/zilt/health" 2>/dev/null | grep -q '^ok$'; then ready2=1; break; fi
    sleep 0.5
  done
  if [ "$ready2" != "1" ]; then
    bad "权限段 headless 启动失败"
  else
    ipc2() { curl -s -m 10 -X POST "http://127.0.0.1:$P2/zilt/ipc" -d "$1"; }
    # 首次调用启动插件，且 fs 写被策略拒绝
    r1=$(ipc2 '{"method":"demo.hostFs","args":{"op":"write","scope":"appData","path":"perm/a.txt","data_b64":"YWJj"}}')
    echo "$r1" | grep -q 'ScopeDenied' && ok "policy=deny 拒绝未授权 fs" || bad "deny 未拒绝（${r1}）"
    # grant 后不再 ScopeDenied
    ipc2 '{"method":"__zilt.plugins","args":{"action":"permissions.grant","plugin":"demo","kind":"fs","pattern":"appData/**"}}' >/dev/null
    r2=$(ipc2 '{"method":"demo.hostFs","args":{"op":"write","scope":"appData","path":"perm/b.txt","data_b64":"YWJj"}}')
    echo "$r2" | grep -q 'ScopeDenied' && bad "grant 后仍拒绝（${r2}）" || ok "grant 后授权通过"
    [ -f "$AD2/plugin-acl.json" ] && ok "plugin-acl.json 已落盘" || bad "ACL 文件缺失"
    # revoke 后再次拒绝
    ipc2 '{"method":"__zilt.plugins","args":{"action":"permissions.revoke","plugin":"demo","kind":"fs","pattern":"appData/**"}}' >/dev/null
    r3=$(ipc2 '{"method":"demo.hostFs","args":{"op":"write","scope":"appData","path":"perm/c.txt","data_b64":"YWJj"}}')
    echo "$r3" | grep -q 'ScopeDenied' && ok "revoke 后重新拒绝" || bad "revoke 未生效（${r3}）"
    kill "$APP_PID" 2>/dev/null
    wait "$APP_PID" 2>/dev/null
    APP_PID=""
  fi
fi

# ---------------------------------------------------------------------------
# 10) 设置存储 / 反向 zilt/settings（v0.8.2）
# ---------------------------------------------------------------------------
echo "== 10. 设置存储 / 反向 zilt/settings =="
if [ -z "${APP_GUI:-}" ]; then
  echo "  SKIP 无 zilt-app"
else
  P3=$(( PORT + 2 ))
  export XDG_DATA_HOME="$TMP/data3"
  mkdir -p "$XDG_DATA_HOME"
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) AD3="$LOCALAPPDATA/app.zilt.desktop" ;;
    Darwin) AD3="$HOME/Library/Application Support/app.zilt.desktop" ;;
    *) AD3="$XDG_DATA_HOME/app.zilt.desktop" ;;
  esac
  rm -rf "$AD3/plugins/demo/settings.json"
  ( cd "$ROOT" && ZILT_HEADLESS=1 ZILT_HEADLESS_PORT="$P3" "$APP_GUI" >/dev/null 2>&1 & echo $! > "$TMP/app3.pid" )
  APP_PID="$(cat "$TMP/app3.pid")"
  ready3=0
  for _ in $(seq 1 80); do
    if curl -s -m 1 "http://127.0.0.1:$P3/zilt/health" 2>/dev/null | grep -q '^ok$'; then ready3=1; break; fi
    sleep 0.5
  done
  if [ "$ready3" != "1" ]; then
    bad "设置段 headless 启动失败"
  else
    ipc3() { curl -s -m 10 -X POST "http://127.0.0.1:$P3/zilt/ipc" -d "$1"; }
    # 默认值：schema + values（含多种类型）；读取不落盘
    r=$(ipc3 '{"method":"__zilt.plugins","args":{"action":"settings","name":"demo"}}')
    echo "$r" | grep -q '"greeting": "hello"' && ok "settings 返回 schema 默认值" || bad "settings 默认值（${r}）"
    echo "$r" | grep -q '"tags"' && echo "$r" | grep -q '"mode": "safe"' && ok "settings 覆盖 array/enum" || bad "settings 类型面"
    [ -f "$AD3/plugins/demo/settings.json" ] && bad "只读默认值不应落盘" || ok "默认值不落盘"
    # setSetting 持久化（前端约定 value 为 JSON 文本）
    r=$(ipc3 '{"method":"__zilt.plugins","args":{"action":"setSetting","name":"demo","key":"count","value":"7"}}')
    echo "$r" | grep -q '^7$' && ok "setSetting 返回写入值" || bad "setSetting 返回（${r}）"
    [ -f "$AD3/plugins/demo/settings.json" ] && ok "settings.json 已落盘" || bad "settings.json 缺失"
    grep -q '"count": 7' "$AD3/plugins/demo/settings.json" && ok "settings.json 记录 count=7" || bad "settings.json 内容"
    # 未知键 / 类型错误
    r=$(ipc3 '{"method":"__zilt.plugins","args":{"action":"setSetting","name":"demo","key":"nope","value":"1"}}')
    echo "$r" | grep -q 'UnknownSettingKey' && ok "未知键拒绝" || bad "未知键未拒绝（${r}）"
    r=$(ipc3 '{"method":"__zilt.plugins","args":{"action":"setSetting","name":"demo","key":"count","value":"\"bad\""}}')
    echo "$r" | grep -q 'InvalidSettingValue' && ok "类型错误拒绝" || bad "类型错误未拒绝（${r}）"
    # 插件内反向 zilt/settings 回环
    r=$(ipc3 '{"method":"demo.settingsAll","args":{}}')
    echo "$r" | grep -q '"settings"' && echo "$r" | grep -q '"count"' && ok "插件内 settingsAll 回环" || bad "settingsAll 回环（${r}）"
    r=$(ipc3 '{"method":"demo.settingsSet","args":{"key":"count","value":9}}')
    echo "$r" | grep -q '"value":9' && ok "插件内 settingsSet 回环" || bad "settingsSet 回环（${r}）"
    # 重启后持久化仍生效
    kill "$APP_PID" 2>/dev/null
    wait "$APP_PID" 2>/dev/null
    APP_PID=""
    ( cd "$ROOT" && ZILT_HEADLESS=1 ZILT_HEADLESS_PORT="$P3" "$APP_GUI" >/dev/null 2>&1 & echo $! > "$TMP/app3.pid" )
    APP_PID="$(cat "$TMP/app3.pid")"
    ready3=0
    for _ in $(seq 1 80); do
      if curl -s -m 1 "http://127.0.0.1:$P3/zilt/health" 2>/dev/null | grep -q '^ok$'; then ready3=1; break; fi
      sleep 0.5
    done
    if [ "$ready3" != "1" ]; then
      bad "设置段重启失败"
    else
      r=$(ipc3 '{"method":"__zilt.plugins","args":{"action":"settings","name":"demo"}}')
      echo "$r" | grep -q '"count": 9' && ok "重启后读取持久值" || bad "重启后持久化（${r}）"
      kill "$APP_PID" 2>/dev/null
      wait "$APP_PID" 2>/dev/null
      APP_PID=""
    fi
  fi
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "plugin E2E: all passed"
  exit 0
fi
echo "plugin E2E: $fail failure(s)"
exit "$fail"
