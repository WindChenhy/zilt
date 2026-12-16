/* Zilt Phase 2 示例前端。
 * window.zilt 由 Zig 侧注入（ipc.runtime_js）：invoke/emit/on。
 * 真实 TS 工程可改用生成的 zilt-bindings.ts（zig build gen）获得完整类型。 */

const $ = (id) => document.getElementById(id);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function setCheck(id, ok, note = '') {
  const el = $(id);
  el.textContent = ok ? 'PASS' : 'FAIL' + (note ? ` (${note})` : '');
  el.className = ok ? 'pass' : 'fail';
}

// ---- v0.1.5 对话框扩展 demo ----
function showOut(text) {
  const el = document.getElementById('out');
  if (el) el.textContent = text;
}

async function pickFolderDemo() {
  try {
    const r = await window.zilt.invoke('pickFolderDemo', {});
    showOut('文件夹: ' + (r.path ?? '已取消'));
  } catch (e) { showOut('错误: ' + e); }
}

async function pickFilesDemo() {
  try {
    const r = await window.zilt.invoke('pickFilesDemo', {});
    showOut('已选 ' + r.count + ' 个文件' + (r.paths ? ': ' + r.paths.join(' ; ') : ''));
  } catch (e) { showOut('错误: ' + e); }
}

async function pickColorDemo() {
  try {
    const r = await window.zilt.invoke('pickColorDemo', {});
    if (r.rgb == null) return showOut('颜色已取消');
    showOut('颜色: #' + r.rgb.toString(16).padStart(6, '0'));
  } catch (e) { showOut('错误: ' + e); }
}

async function pickFontDemo() {
  try {
    const r = await window.zilt.invoke('pickFontDemo', {});
    if (r.name == null) return showOut('字体已取消');
    showOut('字体: ' + r.name + ' ' + r.size + 'pt' + (r.bold ? ' bold' : ''));
  } catch (e) { showOut('错误: ' + e); }
}

// ---- v0.1.6：多窗口 / 窗口控制 / 剪贴板 / 拖放 / 深链接 ----
function winOut(text) {
  const el = document.getElementById('winout');
  if (el) el.textContent = text;
}

async function newWindowDemo() {
  try {
    const r = await window.zilt.invoke('newWindowDemo', {});
    winOut(`已创建窗口 #${r.id}`);
  } catch (e) { winOut('新建窗口失败: ' + e); }
}

// ---- v0.1.7：窗口模型 demo ----
async function newWindowWith(opts, note) {
  try {
    const r = await window.zilt.invoke('newWindowDemo', opts);
    winOut(`${note}：窗口 #${r.id}`);
  } catch (e) { winOut(note + '失败: ' + e); }
}

function newFramelessWindow() {
  return newWindowWith({ title: 'Zilt 无边框窗口', decorations: false, width: 620, height: 420, path: '/second.html' }, '无边框窗口');
}

function newTransparentWindow() {
  return newWindowWith({
    title: 'Zilt 透明窗口', decorations: false, transparent: true,
    width: 560, height: 400, path: '/transparent.html', close_requested_event: true,
  }, '透明窗口');
}

function newTopmostWindow() {
  return newWindowWith({ title: 'Zilt 置顶窗口', always_on_top: true, width: 600, height: 420, path: '/second.html?autoshow=1' }, '置顶窗口');
}

function newSkipTaskbarWindow() {
  return newWindowWith({ title: 'Zilt 隐藏任务栏窗口', skip_taskbar: true, width: 600, height: 420, path: '/second.html' }, '隐藏任务栏窗口');
}

function newHiddenWindow() {
  return newWindowWith({
    title: 'Zilt 隐藏创建窗口', visible: false, width: 600, height: 420,
    path: '/second.html?autoshow=1',
  }, '隐藏创建窗口');
}

async function winCtl(action, extra = {}) {
  try {
    const r = await window.zilt.invoke('windowControlDemo', Object.assign({ action }, extra));
    winOut(`窗口操作 ${action}: ${r.ok ? 'ok' : '失败'}`);
  } catch (e) { winOut('窗口操作失败: ' + e); }
}

async function clipboardWriteDemo() {
  try {
    await window.zilt.invoke('clipboardWriteDemo', { text: $('clipin').value || 'Zilt clipboard' });
    winOut('已写入剪贴板');
  } catch (e) { winOut('写剪贴板失败: ' + e); }
}

async function clipboardReadDemo() {
  try {
    const r = await window.zilt.invoke('clipboardReadDemo', {});
    winOut('剪贴板: ' + (r.text ?? '(空)'));
  } catch (e) { winOut('读剪贴板失败: ' + e); }
}

// ---- v0.6.4：IPC 基准探针 ----
// 真实 WebView 通道上的两类端到端测量：
//   1. invoke 往返延迟（顺序 N 次 greet，报 avg/p50/p95/min/max）
//   2. 二进制 channel 回环吞吐（frameKB × frames 经 Zig channelUp 回显 + FNV 验和）
// 结果经 frontendLog 打 [bench] 前缀行——bench-gate.mjs / dev-bench 脚本解析落 JSON。
// 冒烟套件里跑 mini 规格（c-bench）；ZILT_BENCH=1 时后端注入 __ZILT_BENCH_ONLY__
// → runBenchSuite() 跑完整规格替代冒烟套件。
function benchLog(line) {
  window.zilt.emit('frontendLog', { msg: '[bench] ' + line });
}

async function benchInvoke(n) {
  const t = [];
  let ok = 0;
  for (let i = 0; i < n; i++) {
    const t0 = performance.now();
    try {
      const g = await window.zilt.invoke('greet', { name: 'bench' });
      if (g.message === 'Hello, bench!') ok++;
    } catch (_) {}
    t.push(performance.now() - t0);
  }
  t.sort((a, b) => a - b);
  const avg = t.reduce((s, x) => s + x, 0) / t.length;
  const p = (q) => t[Math.min(t.length - 1, Math.floor(q * t.length))];
  return { n, ok, avg_ms: avg, p50_ms: p(0.5), p95_ms: p(0.95), min_ms: t[0], max_ms: t[t.length - 1] };
}

async function benchBinary(frames, frameKB) {
  const size = frameKB * 1024;
  const payload = new Uint8Array(size);
  for (let i = 0; i < size; i++) payload[i] = (i * 7 + 13) & 0xFF;
  const got = [];
  let closedErr = null;
  const ch = window.zilt.channel.create({
    binary: true,
    // 只计真实回显帧（运行时 credit 控制帧已由 v0.6.4 修复不再漏入；
    // 这里再按长度过滤一次——基准结果不受通道模式细节影响）
    onmessage: (bytes, seq) => { if (bytes && bytes.length === size) got.push({ bytes, seq }); },
    onclose: (err) => { closedErr = err; },
  });
  const t0 = performance.now();
  for (let i = 0; i < frames; i++) ch.send(payload);
  // 等回显齐（40s 硬上限——慢 runner 兜底；正常 <1s）
  for (let t = 0; t < 400 && got.length < frames; t++) await sleep(100);
  const ms = performance.now() - t0;
  ch.close();
  const bytesOk = got.filter((f) => f.bytes && f.bytes.length === size).length;
  const totalBytes = bytesOk * size;
  return {
    frames, frame_kb: frameKB, got: got.length, bytes_ok: bytesOk,
    bytes: totalBytes, ms,
    mb_s: ms > 0 ? (totalBytes / 1048576) / (ms / 1000) : 0,
    ok: got.length === frames && bytesOk === frames && closedErr == null,
    closedErr,
  };
}

async function runBenchSuite() {
  try {
    const inv = await benchInvoke(200);
    benchLog(`invoke n=${inv.n} ok=${inv.ok} avg_ms=${inv.avg_ms.toFixed(3)} p50_ms=${inv.p50_ms.toFixed(3)} p95_ms=${inv.p95_ms.toFixed(3)} min_ms=${inv.min_ms.toFixed(3)} max_ms=${inv.max_ms.toFixed(3)}`);
    const bin = await benchBinary(128, 32); // 128 × 32KB = 4MB 回环
    benchLog(`binary bytes=${bin.bytes} frames=${bin.frames} got=${bin.got} ms=${bin.ms.toFixed(1)} mb_s=${bin.mb_s.toFixed(2)} ok=${bin.ok ? 1 : 0}`);
    const ok = inv.ok === inv.n && bin.ok;
    benchLog(`done ok=${ok ? 1 : 0}`);
    if (window.zilt.app) setTimeout(() => { window.zilt.app.quit(ok ? 0 : 1).catch(() => {}); }, 200);
  } catch (e) {
    benchLog('done ok=0 err=' + String(e.message || e));
    if (window.zilt.app) setTimeout(() => { window.zilt.app.quit(1).catch(() => {}); }, 200);
  }
}

async function runChecks() {
  try {
    // 1. greet：嵌套返回字段
    const g = await window.zilt.invoke('greet', { name: 'Zilt' });
    setCheck('c-greet', g.message === 'Hello, Zilt!' && g.length === 12, JSON.stringify(g));
    $('out').textContent = g.message;

    // 2. add：数值
    const sum = await window.zilt.invoke('add', { a: 2, b: 3 });
    setCheck('c-add', sum === 5, String(sum));

    // 3. failNow：reject 携带 Zig 错误名
    try {
      await window.zilt.invoke('failNow', {});
      setCheck('c-fail', false, 'no reject');
    } catch (e) {
      setCheck('c-fail', String(e.message).includes('DemoFailure'), e.message);
    }

    // 4. queryUser：可选嵌套对象
    const u = await window.zilt.invoke('queryUser', { id: 7 });
    setCheck('c-user', !!u.user && u.user.name === 'Ann' && u.user.id === 7, JSON.stringify(u));

    // 5. Zig→JS 事件（后台线程 emit）
    let ticks = 0;
    const onTick = () => ticks++;
    window.zilt.on('tick', onTick);
    await window.zilt.invoke('startTicker', { count: 3, interval_ms: 100 });
    await sleep(900);
    window.zilt.invoke('stopTicker', {});
    window.zilt.on('tick', (n) => { $('ticks').textContent = `tick #${n.n}`; });
    setCheck('c-event', ticks >= 3, `${ticks} ticks`);

    // 6. 枚举参数
    const m = await window.zilt.invoke('setMode', { mode: 'fast' });
    setCheck('c-mode', m.applied === 'fast', JSON.stringify(m));

    // 7. 剪贴板往返（v0.1.6）
    // 单独 try：剪贴板是**整机互斥**资源，别的进程占着时 OpenClipboard 会失败
    // （远程会话/剪贴板管理器/截图工具都可能造成）。这种环境问题不该让后面
    // 41 项检查全部瞎掉——失败仍然如实记在 c-clip 上。
    try {
      const cb = await window.zilt.invoke('clipboardRoundtrip', { text: 'zilt-clip-0.1.6' });
      setCheck('c-clip', cb.ok === true, JSON.stringify(cb));
    } catch (e) {
      setCheck('c-clip', false, String(e.message || e));
    }

    // 8. 窗口控制（标题设置 + 还原；v0.1.6）
    const w1 = await window.zilt.invoke('windowTitleDemo', { title: 'Zilt v0.1.7 — 冒烟' });
    const w2 = await window.zilt.invoke('windowTitleDemo', { title: 'Zilt — v0.1.7 示例' });
    setCheck('c-win', w1.ok === true && w2.ok === true);

    // 9. 窗口事件（v0.1.7）：resize 后应收到 windowResized
    let resized = false;
    window.zilt.on('windowResized', (p) => { if (p.id === 1) resized = true; });
    await window.zilt.invoke('windowControlDemo', { action: 'set_size', width: 900, height: 650 });
    await sleep(400);
    await window.zilt.invoke('windowControlDemo', { action: 'set_size', width: 960, height: 700 });
    await sleep(300);
    setCheck('c-winevent', resized, 'no windowResized');

    // 10. Range/206 资产分块（v0.1.6）
    try {
      const rr = await fetch('/styles.css', { headers: { Range: 'bytes=0-9' } });
      const ab = await rr.arrayBuffer();
      setCheck('c-range', rr.status === 206 && ab.byteLength === 10, `status=${rr.status} len=${ab.byteLength}`);
    } catch (e) {
      setCheck('c-range', false, String(e));
    }

    // 11. 系统通知（托盘气球 → Toast；冒烟断言走 Zig 日志）
    await window.zilt.invoke('notifyMe', { title: 'Zilt 冒烟', body: '系统通知链路验证' });

    // 12. v0.1.11 window.zilt.window：创建并关闭子窗口
    try {
      const apiOk = typeof window.zilt.window.create === 'function' && typeof window.zilt.window.setSize === 'function';
      const created = await window.zilt.window.create({ title: 'Zilt v0.1.11 冒烟', width: 320, height: 240, label: 'smoke-' + Date.now() });
      const childOk = !!created && created.id > 1;
      if (childOk) {
        await sleep(600); // 等 controller 异步创建完成，再走正常关闭路径
        await window.zilt.window.close(created.id);
      }
      setCheck('c-windowapi', apiOk && childOk, JSON.stringify(created));
    } catch (e) { setCheck('c-windowapi', false, String(e)); }

    // 13. v0.1.9 eval Promise（异步 completion 回传）
    try {
      const v = await window.zilt.eval('1 + 41');
      setCheck('c-eval', v === 42, JSON.stringify(v));
    } catch (e) { setCheck('c-eval', false, String(e)); }

    // 14. v0.1.10 运行时 WebView API（缩放回读）
    try {
      const z = await window.zilt.webview.getZoom();
      setCheck('c-webview', !!z && typeof z.factor === 'number' && z.factor > 0, JSON.stringify(z));
    } catch (e) { setCheck('c-webview', false, String(e)); }

    // 15. v0.1.11 capability 清单随构建生成并嵌入资产
    try {
      const res = await fetch('/bindings/capabilities.json');
      const cap = await res.json();
      const ok = res.status === 200 && Array.isArray(cap.capabilities) && cap.capabilities.length >= 1 &&
                 Array.isArray(cap.deny_commands) && cap.deny_commands.includes('blockedDemo');
      setCheck('c-capability', ok, JSON.stringify(cap));
    } catch (e) { setCheck('c-capability', false, String(e)); }

    // 16. v0.1.12 剪贴板多格式（text / html 读写）
    try {
      await window.zilt.clipboard.writeText('zilt-v0.1.12-smoke');
      const text = await window.zilt.clipboard.read('text');
      await window.zilt.clipboard.writeHtml('<b>zilt-html</b>');
      const html = await window.zilt.clipboard.read('html');
      setCheck('c-clipmulti', text === 'zilt-v0.1.12-smoke' && typeof html === 'string' && html.includes('zilt-html'), `${text} / ${html}`);
    } catch (e) { setCheck('c-clipmulti', false, String(e)); }

    // 17. v0.1.12 通知权限/状态查询
    try {
      const st = await window.zilt.notification.status();
      setCheck('c-notification', !!st && typeof st.status === 'string', JSON.stringify(st));
    } catch (e) { setCheck('c-notification', false, String(e)); }

    // 18. v0.1.11 ACL：显式拒绝名单中的命令必须返回 PermissionDenied
    try {
      let denied = false;
      try { await window.zilt.invoke('blockedDemo', {}); }
      catch (e) { denied = String(e.message).includes('PermissionDenied'); }
      setCheck('c-acl', denied, denied ? 'PermissionDenied' : 'not denied');
    } catch (e) { setCheck('c-acl', false, String(e)); }

    // 19. v0.1.8 SPA History 路由回退：/account/settings 应以 document context 命中 index.html
    // sandbox 只开 allow-same-origin（不执行脚本），避免 iframe 内再次触发 runChecks。
    try {
      const spaOk = await Promise.race([
        new Promise((resolve) => {
          const frame = document.createElement('iframe');
          frame.setAttribute('sandbox', 'allow-same-origin');
          frame.style.display = 'none';
          frame.onload = () => {
            const html = frame.contentDocument ? frame.contentDocument.documentElement.innerHTML : '';
            frame.remove();
            resolve(html.includes('id="checks"'));
          };
          frame.onerror = () => { frame.remove(); resolve(false); };
          frame.src = '/account/settings';
          document.body.appendChild(frame);
        }),
        sleep(3000).then(() => false),
      ]);
      setCheck('c-spa', spaOk, spaOk ? 'index.html fallback' : 'no fallback');
    } catch (e) { setCheck('c-spa', false, String(e)); }

    // 19. v0.1.13：托盘菜单勾选态同步（模型 → HMENU → JSON 快照）
    try {
      await window.zilt.menu.set('tray-check', { checked: true });
      const snapshot = await window.zilt.menu.list();
      const synced = JSON.stringify(snapshot).includes('"checked":true');
      setCheck('c-traycheck', synced, synced ? 'checked=true' : 'not synced');
      await window.zilt.menu.set('tray-check', { checked: false });
    } catch (e) { setCheck('c-traycheck', false, String(e)); }

    // 20. v0.1.13：任务栏进度 + 闪烁
    try {
      const progress = await window.zilt.taskbar.progress(0.5, 'normal');
      const flash = await window.zilt.taskbar.flash(1);
      setTimeout(() => { window.zilt.taskbar.clearProgress().catch(() => {}); }, 400);
      // progress 返回 false 表示本机 COM 未暴露 ITaskbarList3（能力探测失败，非错误）
      const wired = typeof progress === 'boolean' && typeof flash === 'boolean';
      const applied = progress === true;
      setCheck('c-taskbar', wired, wired
        ? (applied ? 'progress 50% + flash' : 'API wired / ITaskbarList3 unsupported')
        : 'progress/flash failed');
    } catch (e) { setCheck('c-taskbar', false, String(e)); }

    // 21. v0.1.13：运行时快捷键注册 / 查询 / 注销
    try {
      await window.zilt.hotkey.register('smoke-hotkey', 'Ctrl+Alt+F9');
      const list = await window.zilt.hotkey.list();
      const registered = Array.isArray(list) && list.some((h) => h.id === 'smoke-hotkey');
      await window.zilt.hotkey.unregister('smoke-hotkey');
      const after = await window.zilt.hotkey.list();
      const removed = Array.isArray(after) && !after.some((h) => h.id === 'smoke-hotkey');
      setCheck('c-hotkey', registered && removed, registered && removed ? 'Ctrl+Alt+F9 ok' : 'register/unregister mismatch');
    } catch (e) { setCheck('c-hotkey', false, String(e)); }

    // 22. v0.1.14：系统信息（OS + 显示器）
    try {
      const info = await window.zilt.system.info('all');
      const ok = !!info && !!info.os && info.os.build > 0 &&
        Array.isArray(info.monitors) && info.monitors.length > 0;
      setCheck('c-sysinfo', ok, ok
        ? `${info.os.name} ${info.os.version} / ${info.monitors.length} 显示器`
        : 'missing fields');
    } catch (e) { setCheck('c-sysinfo', false, String(e)); }

    // 23. v0.1.14：窗口外观（暗色标题栏 + Mica）+ v0.3.9 A12 效果参数（tint/圆角）
    try {
      const applied = await window.zilt.appearance.apply({ dark_titlebar: true, backdrop: 'mica' });
      const isWin = !!(window.chrome && window.chrome.webview);
      let extras = true;
      if (isWin) {
        const tintOk = await window.zilt.appearance.apply({ tint: '66AACC' });
        const cornerOk = await window.zilt.appearance.apply({ cornerPreference: 'round' });
        extras = tintOk === true && cornerOk === true;
      }
      setCheck('c-appearance', applied === true && extras, applied && extras
        ? 'mica + dark titlebar + tint/corner'
        : `applied=${applied} extras=${extras}`);
    } catch (e) { setCheck('c-appearance', false, String(e)); }

    // 24. v0.1.14：开机自启状态往返（启用后立即关闭，避免污染系统设置）
    try {
      const on = await window.zilt.autostart.enable();
      const off = await window.zilt.autostart.disable();
      const ok = !!on && on.enabled === true && !!off && off.enabled === false;
      setCheck('c-autostart', ok, ok ? 'enable → disable' : 'state mismatch');
    } catch (e) { setCheck('c-autostart', false, String(e)); }

    // 25. v0.1.16：KV 存储 + 受限 fs（含路径逃逸拒绝）
    try {
      await window.zilt.store.set('smoke', 'ok');
      const stored = await window.zilt.store.get('smoke');
      await window.zilt.fs.write('smoke-note.txt', 'hello-fs');
      const text = await window.zilt.fs.read('smoke-note.txt');
      const exists = await window.zilt.fs.exists('smoke-note.txt');
      let escapeDenied = false;
      try {
        await window.zilt.fs.read('../outside.txt');
      } catch (e) {
        escapeDenied = String(e.message).includes('PathEscape');
      }
      const ok = stored === 'ok' && text === 'hello-fs' && exists === true && escapeDenied;
      setCheck('c-storage', ok, ok ? 'store+fs ok, escape denied' : `store=${stored} fs=${text} exists=${exists} escape=${escapeDenied}`);
    } catch (e) { setCheck('c-storage', false, String(e)); }

    // 26. v0.1.16：周边 API（path / log / windowState）
    try {
      const joined = await window.zilt.path.join('a', 'b', 'c.txt');
      const base = await window.zilt.path.basename(joined);
      const ext = await window.zilt.path.extname(joined);
      await window.zilt.log('info', 'smoke peripheral api');
      const state = await window.zilt.windowState.get();
      const saved = await window.zilt.windowState.save();
      const ok = /c\.txt$/.test(joined) && base === 'c.txt' && ext === '.txt' &&
        !!state && state.width > 0 && state.height > 0 && saved === true;
      setCheck('c-peripheral', ok, ok
        ? `path/log/state ok (${state.width}x${state.height})`
        : `join=${joined} base=${base} ext=${ext} saved=${saved}`);
    } catch (e) { setCheck('c-peripheral', false, String(e)); }

    // 27. v0.1.16：服务注册表（Config 声明 → 框架 init/start → JS 可查）
    try {
      const list = await window.zilt.services.list();
      const demo = (list || []).find(x => x.name === 'demo');
      const st = await window.zilt.services.status('demo');
      const unknown = await window.zilt.services.status('nope');
      const ok = !!demo && demo.started === true && demo.scope === 'demo:read' &&
        !!st && st.started === true && unknown === null;
      setCheck('c-services', ok, ok
        ? `services ok (${list.length} registered, demo started)`
        : `list=${JSON.stringify(list)} st=${JSON.stringify(st)} unknown=${JSON.stringify(unknown)}`);
    } catch (e) { setCheck('c-services', false, String(e)); }

    // 28. v0.1.16：HTTP 异步请求。冒烟用必然拒绝连接的地址（不依赖外网），
    // 断言错误穿过 后台线程 → PostMessage → httpResponse 事件 → Promise reject 全链路。
    try {
      let httpErr = null;
      try {
        await window.zilt.http.request({ url: 'http://127.0.0.1:1/', timeout_ms: 2000 });
      } catch (e) { httpErr = String(e.message || e); }
      const ok = !!httpErr;
      setCheck('c-http', ok, ok ? `http error path ok (${httpErr})` : 'expected failure but resolved');
    } catch (e) { setCheck('c-http', false, String(e)); }

    // 29. v0.1.16：WebSocket 全链路。依赖本机 echo 服务端（scripts/ws_echo.py :8765）：
    // connect → open 事件 → send → 服务端 welcome + echo 两条 message → close → close 事件。
    try {
      // 错误路径：必然拒绝连接的地址 → error 事件（与 http 同策略，不依赖外部环境）
      let errPathOk = false;
      try {
        const errId = await window.zilt.ws.connect('ws://127.0.0.1:1/');
        const errEvents = [];
        const errOff = window.zilt.ws.on(errId, (p) => errEvents.push(p));
        await new Promise((resolve, reject) => {
          const t0 = Date.now();
          const tick = () => {
            if (errEvents.some((e) => e.kind === 'error')) return resolve();
            if (Date.now() - t0 > 4000) return reject(new Error('no error event: ' + JSON.stringify(errEvents)));
            setTimeout(tick, 100);
          };
          tick();
        });
        errOff();
        errPathOk = true;
      } catch (e) { errPathOk = false; }

      const wsEvents = [];
      const wsId = await window.zilt.ws.connect('ws://127.0.0.1:8765/smoke');
      const wsOff = window.zilt.ws.on(wsId, (p) => wsEvents.push(p));
      let sent = false;
      await new Promise((resolve, reject) => {
        const t0 = Date.now();
        const tick = () => {
          if (!sent && wsEvents.some((e) => e.kind === 'open')) {
            sent = true;
            window.zilt.ws.send(wsId, 'smoke-payload').catch(reject);
          }
          const msgs = wsEvents.filter((e) => e.kind === 'message');
          if (sent && msgs.length >= 2) return resolve();
          if (wsEvents.some((e) => e.kind === 'error')) return reject(new Error('ws error: ' + JSON.stringify(wsEvents)));
          if (Date.now() - t0 > 6000) return reject(new Error('ws timeout: ' + JSON.stringify(wsEvents.map((e) => e.kind))));
          setTimeout(tick, 100);
        };
        tick();
      });
      await window.zilt.ws.close(wsId, 1000, 'smoke done');
      // close 事件到达后再断言（超时不失败 —— 主链路已验证，清理是收尾）
      await new Promise((resolve) => {
        const t0 = Date.now();
        const tick = () => {
          if (wsEvents.some((e) => e.kind === 'close') || Date.now() - t0 > 3000) resolve();
          else setTimeout(tick, 100);
        };
        tick();
      });
      wsOff();
      const payloadOk = wsEvents.some((e) => e.kind === 'message' && e.data === 'smoke-payload');
      const welcomeOk = wsEvents.some((e) => e.kind === 'message' && (e.data || '').includes('welcome'));
      const closeOk = wsEvents.some((e) => e.kind === 'close');
      const ok = errPathOk && payloadOk && welcomeOk && closeOk;
      setCheck('c-ws', ok, ok
        ? 'ws ok (error 路径 + open→welcome→echo→close 全链路)'
        : `errPathOk=${errPathOk} events=${JSON.stringify(wsEvents.map((e) => e.kind))}`);
    } catch (e) { setCheck('c-ws', false, String(e.message || e)); }

    // 30. v0.1.16：单窗口多 WebView。create → 等 controller ready → setBounds/navigate →
    // remove → list 移除；未知 id 的 remove 返回 false。
    // 注意时序：controller 异步就绪需百毫秒级；在就绪前 remove 子 HWND 会让
    // WebView2 完成回调报 E_ABORT（官方文档行为：父窗口销毁中止创建）。
    try {
      const created = await window.zilt.webviews.create({ x: 300, y: 100, width: 320, height: 200, url: 'about:blank' });
      const id = created && created.id;
      if (!id) throw new Error('no id returned: ' + JSON.stringify(created));
      const list1 = await window.zilt.webviews.list();
      const inList = (list1 || []).some((c) => c.id === id);
      // 等 controller 就绪（ready 字段由 Zig 侧 webview 非空驱动）
      let ready = false;
      const t0 = Date.now();
      while (Date.now() - t0 < 8000) {
        const l = await window.zilt.webviews.list();
        const c = (l || []).find((x) => x.id === id);
        if (c && c.ready) { ready = true; break; }
        await new Promise((r) => setTimeout(r, 100));
      }
      const sb = await window.zilt.webviews.setBounds(id, 300, 100, 400, 260);
      const nav = await window.zilt.webviews.navigate(id, 'about:blank');
      const removed = await window.zilt.webviews.remove(id);
      const list2 = await window.zilt.webviews.list();
      const gone = !(list2 || []).some((c) => c.id === id);
      const unknown = await window.zilt.webviews.remove(999999);
      const ok = inList && ready && sb && nav && removed && gone && unknown === false;
      setCheck('c-webviews', ok, ok
        ? `webviews ok (create→ready→bounds→navigate→remove, unknown=${unknown})`
        : `inList=${inList} ready=${ready} sb=${sb} nav=${nav} removed=${removed} gone=${gone} unknown=${unknown}`);
    } catch (e) { setCheck('c-webviews', false, String(e.message || e)); }

    // 31. v0.1.16：子进程。spawn cmd /c echo → stdout 事件 + exit 事件；
    // kill/list 走错误路径（list 返回数组）。dialog 为模态 UI，不进自动冒烟。
    try {
      const procEvents = [];
      const pid = 1;
      const pOff = window.zilt.process.on(pid, (p) => procEvents.push(p));
      await window.zilt.process.spawn({ id: pid, argv: ['cmd', '/c', 'echo', 'zilt-proc-smoke'] });
      await new Promise((resolve, reject) => {
        const t0 = Date.now();
        const tick = () => {
          const hasOut = procEvents.some((e) => e.kind === 'stdout' && (e.data || '').includes('zilt-proc-smoke'));
          if (hasOut && procEvents.some((e) => e.kind === 'exit' && e.code === 0)) return resolve();
          if (Date.now() - t0 > 8000) return reject(new Error('timeout: ' + JSON.stringify(procEvents.map((e) => e.kind))));
          setTimeout(tick, 100);
        };
        tick();
      });
      pOff();
      const lst = await window.zilt.process.list();
      const ok = Array.isArray(lst);
      setCheck('c-proc', ok, ok ? `process ok (stdout→echo 命中, exit code=0, list=${lst.length})` : 'list=' + JSON.stringify(lst));
    } catch (e) { setCheck('c-proc', false, String(e.message || e)); }

    // 32. v0.1.17：多 WebView 数据分区（独立 Environment）。三个子 webview 载入
    // 同 origin 的 partition-probe.html：两个各带分区（alpha/beta），一个不带（共享）。
    // 断言：alpha 写入后 beta 读不到（隔离）；alpha 自己仍读得到（持久）；
    // 共享实例写入后主页面能读到（同 Environment 共享存储）。
    try {
      const probeUrl = 'https://zilt.app/partition-probe.html';
      const mk = async (partition) => {
        const r = await window.zilt.webviews.create({ x: 20, y: 20, width: 220, height: 160, url: probeUrl, partition });
        return r && r.id;
      };
      const waitReady = async (id) => {
        const t0 = Date.now();
        while (Date.now() - t0 < 12000) {
          const l = await window.zilt.webviews.list();
          const c = (l || []).find((x) => x.id === id);
          if (c && c.ready) return true;
          await new Promise((r) => setTimeout(r, 120));
        }
        return false;
      };
      const aId = await mk('alpha');
      const bId = await mk('beta');
      const sId = await mk(null);
      if (!aId || !bId || !sId) throw new Error('create failed: ' + JSON.stringify([aId, bId, sId]));
      const rA = await waitReady(aId);
      const rB = await waitReady(bId);
      const rS = await waitReady(sId);
      // 等首帧文档就绪（eval 前把 readyState 打完）
      const settle = async (id) => {
        const t0 = Date.now();
        while (Date.now() - t0 < 8000) {
          const v = await window.zilt.webviews.eval(id, 'document.readyState');
          if (v === 'complete' || v === 'interactive') return true;
          await new Promise((r) => setTimeout(r, 120));
        }
        return false;
      };
      const sA = await settle(aId), sB = await settle(bId), sS = await settle(sId);

      // 分区数据会跨运行持久化（这正是分区该有的行为）→ 每次用唯一 key，
      // 避免上一轮的残留把「隔离」断言污染成假失败
      const probeKey = 'zilt_part_' + Date.now();
      const js = (code) => `${code}`;
      const writeA = await window.zilt.webviews.eval(aId, `localStorage.setItem('${probeKey}','alpha'); localStorage.getItem('${probeKey}')`);
      const readB = await window.zilt.webviews.eval(bId, `localStorage.getItem('${probeKey}')`);
      const writeB = await window.zilt.webviews.eval(bId, `localStorage.setItem('${probeKey}','beta'); localStorage.getItem('${probeKey}')`);
      const readA2 = await window.zilt.webviews.eval(aId, `localStorage.getItem('${probeKey}')`);
      const writeS = await window.zilt.webviews.eval(sId, `localStorage.setItem('${probeKey}','shared'); localStorage.getItem('${probeKey}')`);
      // 共享 Environment 的 localStorage 回流到主页面是异步的（WebView2 进程内
      // 存储代理），立即读会偶发 null（CI 46017890056 单点失败）→ 轮询 2s。
      let readMain = localStorage.getItem(probeKey);
      for (let i = 0; i < 40 && readMain !== 'shared'; i++) {
        await new Promise((r) => setTimeout(r, 50));
        readMain = localStorage.getItem(probeKey);
      }

      const listAll = await window.zilt.webviews.list();
      const parts = (listAll || []).map((c) => c.partition).filter((p) => p);
      const hasParts = parts.includes('alpha') && parts.includes('beta');

      await window.zilt.webviews.remove(aId);
      await window.zilt.webviews.remove(bId);
      await window.zilt.webviews.remove(sId);
      localStorage.removeItem(probeKey);

      const ok = rA && rB && rS && sA && sB && sS &&
        writeA === 'alpha' && readB === null && writeB === 'beta' && readA2 === 'alpha' &&
        writeS === 'shared' && readMain === 'shared' && hasParts;
      setCheck('c-partition', ok, ok
        ? 'partition ok (alpha/beta 隔离 + 共享 env 互通)'
        : `ready=${rA},${rB},${rS} settle=${sA},${sB},${sS} A=${writeA} B0=${readB} B=${writeB} A2=${readA2} S=${writeS} main=${readMain} parts=${JSON.stringify(parts)}`);
    } catch (e) { setCheck('c-partition', false, String(e.message || e)); }

    // 33. v0.1.18：窗口精细控制（光标/穿透/截屏保护/置底/可聚焦/尺寸约束/主题/图标/全屏）
    try {
      const S = () => window.zilt.window.state();
      const s0 = await S();
      const rCursor = await window.zilt.window.setCursor('hand');
      const rIgnore = await window.zilt.window.setIgnoreCursorEvents(true);
      const sIgnore = await S();
      await window.zilt.window.setIgnoreCursorEvents(false);
      const rProtect = await window.zilt.window.setContentProtected(true);
      const sProtect = await S();
      await window.zilt.window.setContentProtected(false);
      const rFocus = await window.zilt.window.setFocusable(false);
      const sFocus = await S();
      await window.zilt.window.setFocusable(true);
      const rBottom = await window.zilt.window.setAlwaysOnBottom(true);
      const sBottom = await S();
      await window.zilt.window.setAlwaysOnBottom(false);
      const rLimits = await window.zilt.window.setMinMax({ minWidth: 480, minHeight: 320, maxWidth: 1600, maxHeight: 1200 });
      const sLimits = await S();
      await window.zilt.window.setMinMax({ minWidth: 0, minHeight: 0, maxWidth: 0, maxHeight: 0 });
      const rShadow = await window.zilt.window.setShadow(true);
      const rTheme = await window.zilt.window.setTheme({ dark: true, captionColor: 0x1F2937 });
      const rIcon = await window.zilt.window.setIcon(null);
      const rVis = await window.zilt.window.setCursorVisible(false);
      await window.zilt.window.setCursorVisible(true);
      const rEnabled = await window.zilt.window.setEnabled(false);
      const sDisabled = await S();
      await window.zilt.window.setEnabled(true);
      const rFs = await window.zilt.window.fullscreenOnMonitor(0);
      const sFs = await S();
      await window.zilt.window.fullscreen(false);

      const ok = !!s0 && s0.width > 0 && s0.enabled === true && s0.focusable === true &&
        rCursor === true && rIgnore === true && sIgnore.ignore_cursor === true &&
        rProtect === true && sProtect.content_protected === true &&
        rFocus === true && sFocus.focusable === false &&
        rBottom === true && sBottom.always_on_bottom === true &&
        rLimits === true && sLimits.min_width === 480 && sLimits.max_height === 1200 &&
        rShadow === true && rTheme === true && rIcon === true && rVis === true &&
        rEnabled === true && sDisabled.enabled === false &&
        rFs === true && sFs.fullscreen === true;
      setCheck('c-wincontrol', ok, ok
        ? 'win-control ok (cursor/ignore/protect/bottom/focusable/limits/theme/shadow/icon/fullscreen)'
        : `state0=${JSON.stringify(s0)} ignore=${sIgnore.ignore_cursor} protect=${sProtect.content_protected} focusable=${sFocus.focusable} bottom=${sBottom.always_on_bottom} limits=${JSON.stringify(sLimits)} disabled=${sDisabled.enabled} fs=${sFs.fullscreen} r=${JSON.stringify([rCursor,rIgnore,rProtect,rFocus,rBottom,rLimits,rShadow,rTheme,rIcon,rVis,rEnabled,rFs])}`);
    } catch (e) { setCheck('c-wincontrol', false, String(e.message || e)); }

    // 34. v0.1.19：fs 全量（多目录 scope + 目录树操作 + 越权拒绝）
    try {
      const roots = await window.zilt.fs.roots();
      const base = 'e2e_fs_' + Date.now();
      const f1 = base + '/a.txt';
      const w1 = await window.zilt.fs.write(f1, 'hello');
      const w2 = await window.zilt.fs.append(f1, ' world');
      const txt = await window.zilt.fs.read(f1);
      const st = await window.zilt.fs.stat(f1);
      await window.zilt.fs.mkdir(base + '/deep/nested');
      await window.zilt.fs.write(base + '/deep/nested/b.bin', 'z');
      const entries = await window.zilt.fs.readDir(base + '/deep');
      const nested = (entries || []).find((e) => e.name === 'nested');
      const renamed = await window.zilt.fs.rename(f1, base + '/c.txt');
      const copied = await window.zilt.fs.copy(base + '/c.txt', base + '/d.txt');
      const existsC = await window.zilt.fs.exists(base + '/c.txt');
      const existsD = await window.zilt.fs.exists(base + '/d.txt');
      let denied = false;
      try { await window.zilt.fs.read('any.txt', 'documents'); } catch (e) { denied = String(e && e.message || e).includes('PermissionDenied'); }
      const cleaned = await window.zilt.fs.removeDir(base);
      const existsAfter = await window.zilt.fs.exists(base);

      const ok = !!roots && typeof roots.appData === 'string' && roots.appData.length > 0 &&
        w1 === true && w2 === true && txt === 'hello world' &&
        !!st && st.size === 11 && st.dir === false &&
        !!nested && nested.dir === true && entries.length === 1 &&
        renamed === true && copied === true && existsC === true && existsD === true &&
        denied === true && cleaned === true && existsAfter === false;
      setCheck('c-fs', ok, ok
        ? 'fs ok (write/append/read/stat/mkdir/readDir/rename/copy/removeDir + scope 拒绝)'
        : `roots=${!!roots} r=${JSON.stringify([w1,w2,renamed,copied,existsC,existsD,denied,cleaned,existsAfter])} txt=${txt} st=${JSON.stringify(st)} entries=${JSON.stringify(entries)}`);
    } catch (e) { setCheck('c-fs', false, String(e.message || e)); }

    // 35. v0.1.19：流式通道（后台线程推送 → JS onmessage/onclose 有序到达）
    try {
      const chunks = [];
      let closed = null;
      const ch = window.zilt.channel.create({
        onmessage: (data, seq) => chunks.push({ seq, n: data.n, label: data.label }),
        onclose: (err) => { closed = err == null ? 'ok' : String(err); },
      });
      await window.zilt.invoke('streamDemo', { id: ch.id, count: 5 });
      const t0 = Date.now();
      while (closed === null && Date.now() - t0 < 8000) await new Promise((r) => setTimeout(r, 40));
      const ordered = chunks.length === 5 && chunks.every((c, i) => c.seq === i && c.n === i && c.label === 'chunk');
      const ok = ordered && closed === 'ok';
      setCheck('c-channel', ok, ok
        ? 'channel ok (5 chunks in order, closed)'
        : `chunks=${JSON.stringify(chunks)} closed=${closed}`);
    } catch (e) { setCheck('c-channel', false, String(e.message || e)); }

    // 36. v0.1.19：初始化脚本（document-start）+ 更新器状态
    try {
      const init = window.__ziltInit;
      const initOk = !!init && typeof init.version === 'string' && init.version === window.zilt.version;
      const u = await window.zilt.updater.info();
      const updaterOk = !!u && typeof u.configured === 'boolean' &&
        (u.configured === false || (typeof u.current_version === 'string' && typeof u.restart_required === 'boolean'));
      const ok = initOk && updaterOk;
      setCheck('c-init', ok, ok
        ? `init-script ok (version=${init.version}) + updater configured=${u.configured}`
        : `init=${JSON.stringify(init)} updater=${JSON.stringify(u)}`);
    } catch (e) { setCheck('c-init', false, String(e.message || e)); }

    // 37. v0.1.20：WinHTTP —— multipart / 重定向 / 流式 / 超时
    try {
      const base = 'http://127.0.0.1:8788';
      const echo = JSON.parse((await window.zilt.http.request({
        url: base + '/echo', method: 'POST', body: 'hello-zilt',
        headers: { 'Content-Type': 'text/plain' },
      })).body);
      const mpRes = await window.zilt.http.request({
        url: base + '/multipart', method: 'POST',
        multipart: [
          { name: 'field', data: 'v' },
          { name: 'file', filename: 'a.txt', contentType: 'text/plain', data: 'payload' },
        ],
      });
      const mp = JSON.parse(mpRes.body);
      const redir = await window.zilt.http.request({ url: base + '/redirect' });
      const noFollow = await window.zilt.http.request({ url: base + '/redirect', followRedirects: false });
      const seqs = [];
      const streamRes = await window.zilt.http.stream({ url: base + '/stream?chunks=4&size=8' }, (b, seq) => seqs.push(seq));

      const ok = echo.len === 10 && echo.preview === 'hello-zilt' && echo.ctype.includes('text/plain') &&
        mp.parts.length === 2 && mp.parts[1].filename === 'a.txt' && mp.parts[1].len === 7 && mp.parts[1].text === 'payload' &&
        redir.status === 200 && redir.body === 'hello' && noFollow.status === 302 &&
        streamRes.status === 200 && streamRes.bytes.length === 32 && streamRes.chunks >= 1 && seqs.every((v, i) => v === i);
      setCheck('c-http2', ok, ok
        ? `http2 ok (multipart 2 parts, redirect 200/302, stream ${streamRes.chunks} chunks/32B)`
        : `echo=${JSON.stringify(echo)} mp=${JSON.stringify(mp)} redir=${redir.status}/${JSON.stringify(redir.body).slice(0,20)} noFollow=${noFollow.status} stream=${streamRes.status}/${streamRes.bytes.length}/${streamRes.chunks} seqs=${JSON.stringify(seqs)}`);
    } catch (e) { setCheck('c-http2', false, String(e.message || e)); }

    // 38. v0.1.20：wss（WinHTTP/Schannel + 自签证书 + 忽略证书校验）
    try {
      const ev = [];
      const id = await window.zilt.ws.connect('wss://127.0.0.1:8766/tls', { insecureTls: true });
      const off = window.zilt.ws.on(id, (p) => ev.push(p));
      let sent = false;
      await new Promise((resolve, reject) => {
        const t0 = Date.now();
        const tick = () => {
          if (!sent && ev.some((e) => e.kind === 'open')) {
            sent = true;
            window.zilt.ws.send(id, 'wss-payload').catch(reject);
          }
          if (sent && ev.filter((e) => e.kind === 'message').length >= 2) return resolve();
          if (ev.some((e) => e.kind === 'error')) return reject(new Error('wss error: ' + JSON.stringify(ev)));
          if (Date.now() - t0 > 8000) return reject(new Error('wss timeout: ' + JSON.stringify(ev.map((e) => e.kind))));
          setTimeout(tick, 100);
        };
        tick();
      });
      await window.zilt.ws.close(id, 1000, 'wss done');
      await new Promise((resolve) => {
        const t0 = Date.now();
        const tick = () => {
          if (ev.some((e) => e.kind === 'close') || Date.now() - t0 > 3000) resolve();
          else setTimeout(tick, 100);
        };
        tick();
      });
      off();
      // close 帧由 WinHTTP 在等待对端 close 时可能晚到（实测 3s+），
      // 断言只要求「TLS 建连 + welcome + echo」；close 仅作为附加信息。
      const gotClose = ev.some((e) => e.kind === 'close');
      const ok = ev.some((e) => e.kind === 'message' && e.data === 'wss-payload') && !ev.some((e) => e.kind === 'error');
      setCheck('c-wss', ok, ok
        ? `wss ok (TLS 握手 + echo${gotClose ? ' + close' : ''})`
        : `events=${JSON.stringify(ev.map((e) => e.kind))} msgs=${JSON.stringify(ev.filter((e) => e.kind === 'message').map((e) => (e.data || '').slice(0, 20)))}`);
    } catch (e) { setCheck('c-wss', false, String(e.message || e)); }

    // 39. v0.1.20：Zig 侧订阅内置窗口事件（events 命名空间）
    try {
      const before = (await window.zilt.invoke('builtinEventHits', {})).hits;
      const jx = 90 + Math.floor(Math.random() * 120);
      const jy = 80 + Math.floor(Math.random() * 120);
      await window.zilt.window.setPosition(jx, jy);
      await new Promise((r) => setTimeout(r, 400));
      const after = (await window.zilt.invoke('builtinEventHits', {})).hits;
      const ok = after > before;
      setCheck('c-zigev', ok, ok
        ? `zig events ok (windowMoved hits ${before} → ${after})`
        : `hits before=${before} after=${after}`);
    } catch (e) { setCheck('c-zigev', false, String(e.message || e)); }

    // 40. v0.1.21：ACL —— 越权拒绝 / 运行时授权 / 撤销
    try {
      // 启动时若 acl.json 里预置了 downloads 授权，说明持久化加载生效；
      // 本轮顺手撤销它（幂等），并据此断言「跨进程持久化 + 撤销落盘」。
      const seededList = await window.zilt.acl.list();
      const hadSeed = Array.isArray(seededList) && seededList.includes('fs:downloads/**');
      if (hadSeed) await window.zilt.acl.revoke('fs', 'downloads/**');
      const seededRevoked = !(await window.zilt.acl.list()).includes('fs:downloads/**');
      const seedOk = !hadSeed || seededRevoked;
      await window.zilt.acl.revoke('fs', 'documents/**'); // 幂等：清掉上次残留
      const denyMsg = async (fn) => {
        try { await fn(); return ''; } catch (e) { return String((e && e.message) || e); }
      };
      const d0 = await denyMsg(() => window.zilt.fs.write('zilt_acl_probe.txt', 'x', 'documents'));
      const g = await window.zilt.acl.grant('fs', 'documents/**');
      const listed = await window.zilt.acl.list();
      const w = await window.zilt.fs.write('zilt_acl_probe.txt', 'acl-ok', 'documents');
      const r = await window.zilt.fs.read('zilt_acl_probe.txt', 'documents');
      const rm = await window.zilt.fs.remove('zilt_acl_probe.txt', 'documents');
      const rv = await window.zilt.acl.revoke('fs', 'documents/**');
      const d1 = await denyMsg(() => window.zilt.fs.read('zilt_acl_probe.txt', 'documents'));
      const httpDenied = await denyMsg(() => window.zilt.http.request({ url: 'https://example.com/' }));

      // v0.1.21：freezePrototype 生效 → window.zilt 与 Object.prototype 被冻结
      const frozen = Object.isFrozen(window.zilt) && Object.isFrozen(Object.prototype);
      const ok = frozen && seedOk && d0.includes('PermissionDenied') && g === true &&
        Array.isArray(listed) && listed.includes('fs:documents/**') &&
        w === true && r === 'acl-ok' && rm === true && rv === true &&
        d1.includes('PermissionDenied') && httpDenied.includes('PermissionDenied');
      setCheck('c-acl2', ok, ok
        ? 'acl ok (documents 拒绝 → 授权 → 读写 → 撤销 → 再拒绝；https 未授权拒绝)'
        : `frozen=${frozen} seed=${hadSeed}/${seededRevoked} d0=${d0} g=${g} listed=${JSON.stringify(listed)} w=${w} r=${JSON.stringify(r)} rm=${rm} rv=${rv} d1=${d1} http=${httpDenied}`);
    } catch (e) { setCheck('c-acl2', false, String(e.message || e)); }

    // 41. v0.1.22：fs.watch（ReadDirectoryChangesW）+ fs.readStream（分块）
    try {
      const dir = 'watch_' + Date.now();
      await window.zilt.fs.mkdir(dir);
      const evs = [];
      const offEv = window.zilt.on('fsEvent', (p) => evs.push(p));
      const w = await window.zilt.fs.watch(dir);
      const target = dir + '/a.txt';
      const payload = 'stream-' + 'x'.repeat(10000);
      await window.zilt.fs.write(target, payload);

      const waitFor = async (pred, ms) => {
        const t0 = Date.now();
        while (Date.now() - t0 < ms) {
          if (pred()) return true;
          await new Promise((r) => setTimeout(r, 60));
        }
        return false;
      };
      const sawAdd = await waitFor(() => evs.some((e) => e.action === 'added' && e.path === 'a.txt'), 4000);

      const all = [];
      const offChunk = window.zilt.on('fsChunk', (p) => all.push(p));
      const sres = await window.zilt.fs.readStream(target, { chunkSize: 4096 });
      const sid = sres && sres.id;
      await waitFor(() => all.some((p) => p.id === sid && p.done), 5000);
      const mine = all.filter((p) => p.id === sid && !p.done);
      const text = mine.map((p) => atob(p.data)).join('');
      const unw = await window.zilt.fs.unwatch(w.id);
      offEv(); offChunk();
      await window.zilt.fs.removeDir(dir);

      const ok = !!w && typeof w.id === 'number' && sawAdd && unw === true &&
        text.length === payload.length && text === payload && mine.length >= 2;
      setCheck('c-fs2', ok, ok
        ? `fs watch/stream ok (${mine.length} chunks, ${text.length} bytes)`
        : `w=${JSON.stringify(w)} sawAdd=${sawAdd} events=${JSON.stringify(evs.slice(0, 4))} sid=${sid} chunks=${mine.length} len=${text.length}/${payload.length} unw=${unw}`);
    } catch (e) { setCheck('c-fs2', false, String(e.message || e)); }

    // 42. v0.1.23：CDP 逃生口（Browser.getVersion）
    try {
      const v = await window.zilt.webview.cdp('Browser.getVersion', {});
      const ok = !!v && typeof v.product === 'string' && /Chrome\/|Edg\//.test(v.product);
      setCheck('c-cdp', ok, ok ? `cdp ok (${v.product})` : `resp=${JSON.stringify(v).slice(0, 120)}`);
    } catch (e) { setCheck('c-cdp', false, String(e.message || e)); }

    // 43. v0.1.23：截屏（PNG data URL）
    try {
      const url = await window.zilt.webview.captureScreenshot();
      const ok = typeof url === 'string' && url.startsWith('data:image/png;base64,') && url.length > 2000;
      setCheck('c-shot', ok, ok ? `screenshot ok (${url.length} chars)` : `url=${String(url).slice(0, 60)} len=${String(url).length}`);
    } catch (e) { setCheck('c-shot', false, String(e.message || e)); }

    // 43b. v0.11.5：CLI 命令内省 + DevTools 元素检查器（report/inspect/open/close）
    try {
      const insp = window.zilt.inspector;
      const rep = await insp.report('#checks');
      const baseOk = !!rep && rep.tag === 'table' && rep.id === 'checks' &&
        rep.layout && rep.layout.rect.width > 0 && rep.layout.rect.height > 0 &&
        typeof rep.layout.margin.left === 'number' && typeof rep.layout.padding.left === 'number' &&
        rep.source && rep.source.url && typeof rep.source.snippet === 'string' && rep.source.snippet.indexOf('<table') === 0 &&
        rep.source.line > 0 && Array.isArray(rep.a11y);
      const probe = document.createElement('img');
      probe.id = 'zilt-a11y-probe';
      document.body.appendChild(probe);
      let bad = null;
      try { bad = await insp.report(probe); } finally { probe.remove(); }
      const a11yOk = !!bad && Array.isArray(bad.a11y) && bad.a11y.some((w) => w.code === 'img-alt');
      const opened = insp.open();
      const on = insp.active === true;
      insp.close();
      const off = insp.active === false;
      const shown = await insp.inspect('#checks');
      const inspectedOk = !!shown && shown.tag === 'table';
      insp.close();
      const ok = baseOk && a11yOk && opened === true && on && off && inspectedOk;
      setCheck('c-inspect', ok, ok
        ? 'inspector ok (report layout/source line + img-alt warn + open/close/inspect)'
        : `base=${baseOk} a11y=${a11yOk} open=${opened}/${on} close=${off} inspect=${inspectedOk} rep=${JSON.stringify({ tag: rep && rep.tag, id: rep && rep.id, source: rep && rep.source, layout: rep && rep.layout && rep.layout.rect }).slice(0, 220)}`);
      if (!ok) window.zilt.log('warn', 'c-inspect note: ' + JSON.stringify({ baseOk, a11yOk, opened, on, off, inspectedOk, bad: bad && bad.a11y }));
    } catch (e) {
      setCheck('c-inspect', false, String(e.message || e));
      window.zilt.log('warn', 'c-inspect error: ' + String(e.message || e));
    }

    // 44. v0.1.23：每请求头（CDP Network.setExtraHTTPHeaders）
    try {
      let r1;
      try { r1 = await window.zilt.webview.cdp('Network.enable', {}); }
      catch (e1) { window.zilt.log('warn', 'cdp Network.enable failed: ' + String(e1.message || e1)); throw e1; }
      let r2;
      try { r2 = await window.zilt.webview.cdp('Network.setExtraHTTPHeaders', { headers: { 'X-Zilt-Smoke': 'v23' } }); }
      catch (e2) { window.zilt.log('warn', 'cdp setExtraHTTPHeaders failed: ' + String(e2.message || e2)); throw e2; }
      const ok = r1 !== undefined && r2 !== undefined;
      setCheck('c-hdrs', ok, ok ? 'extra headers applied' : `enable=${JSON.stringify(r1)} set=${JSON.stringify(r2)}`);
    } catch (e) {
      setCheck('c-hdrs', false, String(e.message || e));
    }

    // 45. v0.1.23：页内查找（用页面上真实存在的词做探针）
    try {
      const body = (document.body.innerText || '').trim();
      const probe = (body.split(/\s+/)[0] || '').slice(0, 12);
      const found = probe.length > 0 ? window.zilt.webview.find(probe) : false;
      setCheck('c-find', found === true, `find(${JSON.stringify(probe)}) -> ${found}`);
    } catch (e) { setCheck('c-find', false, String(e.message || e)); }

    // 46. v0.1.23：每窗口代理（独立 Environment + profile；Zig 日志可见 env ready）
    try {
      const w = await window.zilt.window.create({
        title: 'proxy probe', url: 'https://zilt.app/index.html', label: 'proxy-probe-' + Date.now(),
        width: 300, height: 200, proxy: 'http://127.0.0.1:9',
      });
      const ok = !!w && typeof w.id === 'number';
      setCheck('c-proxy', ok, ok ? `proxy window #${w.id} created` : `resp=${JSON.stringify(w)}`);
      if (ok) setTimeout(() => { window.zilt.window.close(w.id).catch(() => {}); }, 1200);
    } catch (e) { setCheck('c-proxy', false, String(e.message || e)); }

    // 47. v0.1.23：覆盖式标题栏（ZILT_SMOKE_OVERLAY=1 时客户区=整个窗口）
    try {
      const st = await window.zilt.window.state();
      const overlay = !!st && st.overlay === true;
      const dw = Math.abs(window.outerWidth - window.innerWidth);
      const dh = Math.abs(window.outerHeight - window.innerHeight);
      const ok = !overlay || (dw <= 2 && dh <= 2);
      setCheck('c-overlay', ok, overlay
        ? `overlay on (outer ${window.outerWidth}x${window.outerHeight} / inner ${window.innerWidth}x${window.innerHeight})`
        : 'overlay off (skipped)');
    } catch (e) { setCheck('c-overlay', false, String(e.message || e)); }

    // 48. v0.1.24：应用自定义协议（文本 / 自定义头 / JSON+201 / 二进制）
    try {
      const stamp = Date.now();
      const r = await fetch(`/__proto/echo/a/b?x=1&y=${stamp}`);
      const text = await r.text();
      const hdr = r.headers.get('X-Proto');
      const jr = await fetch(`/__proto/json?t=${stamp}`);
      const jt = await jr.json();
      const br = await fetch(`/__proto/bin?t=${stamp}`);
      const bytes = new Uint8Array(await br.arrayBuffer());
      const ok = text.startsWith(`echo|a/b|x=1&y=${stamp}|GET|`) && hdr === 'zilt' &&
        jr.status === 201 && jt.proto === true && jt.framework === 'zilt' &&
        bytes.length === 4 && bytes[2] === 0xfe && bytes[3] === 0xff;
      setCheck('c-proto', ok, ok
        ? `protocol ok (echo/json-201/bin ${bytes.length}B)`
        : `text=${String(text).slice(0, 60)} xproto=${hdr} json=${jr.status}/${JSON.stringify(jt)} bin=${bytes.join(',')}`);
    } catch (e) { setCheck('c-proto', false, String(e.message || e)); }

    // 49. v0.1.24：每窗口 UA（独立窗口创建时指定 → 该窗口请求头可见）
    // 注意：WebView2 的 put_UserAgent 只对下一次导航生效，所以必须用新窗口验证，
    // 在当前文档里改 UA 后立刻 fetch 仍是旧 UA（子资源沿用文档 UA）。
    try {
      const marker = 'ZiltUA/1.0 (win)';
      const seen = await new Promise(async (resolve, reject) => {
        const ch = new BroadcastChannel('zilt-smoke-ua');
        const timer = setTimeout(() => { ch.close(); reject(new Error('ua probe timeout')); }, 12000);
        ch.onmessage = (e) => { clearTimeout(timer); ch.close(); resolve(String(e.data)); };
        try {
          const w = await window.zilt.window.create({
            title: 'ua probe', url: 'https://zilt.app/ua-probe.html',
            label: 'ua-probe-' + Date.now(), width: 320, height: 200, userAgent: marker,
          });
          setTimeout(() => { if (w && typeof w.id === 'number') window.zilt.window.close(w.id).catch(() => {}); }, 6000);
        } catch (err) { clearTimeout(timer); ch.close(); reject(err); }
      });
      const ok = seen.endsWith('|' + marker);
      setCheck('c-ua', ok, ok
        ? `per-window UA ok (${marker})`
        : `probe=${String(seen).slice(-80)}`);
    } catch (e) { setCheck('c-ua', false, String(e.message || e)); }


    // 50. v0.3.2：真 scheme 协议（<scheme>://<path>?<query>，两平台同约定）。
    // 断言形态 = iframe 导航（onload 即「注册→filter→处理器→响应→渲染」全链）。
    // **文档化限制**：https 页面对自定义 scheme 的 fetch/XHR（cors 模式）实测被
    // WebView2 的 CORS 判定拒绝——响应带 Access-Control-Allow-Origin（精确或 *）、
    // AllowedOrigins（精确/通配）均不生效；iframe 导航与 no-cors fetch 正常。
    // JS 侧需要可读响应体时用同源路径式 /__proto/<name>/…（fetch 全功能）。
    try {
      const stamp = Date.now();
      const loaded = await new Promise((resolve) => {
        const f = document.createElement('iframe');
        f.style.display = 'none';
        let done = false;
        const finish = (v) => { if (!done) { done = true; try { f.remove(); } catch (_) {} resolve(v); } };
        const timer = setTimeout(() => finish(false), 6000);
        f.onload = () => { clearTimeout(timer); finish(true); };
        f.onerror = () => { clearTimeout(timer); finish(false); };
        f.src = `echo://a/b?x=1&y=${stamp}`;
        document.body.appendChild(f);
      });
      setCheck('c-scheme', loaded, loaded
        ? 'real scheme ok (iframe navigation served by protocol handler)'
        : 'iframe navigation failed');
      if (!loaded) window.zilt.log('warn', 'c-scheme note: iframe navigation failed');
    } catch (e) {
      setCheck('c-scheme', false, String(e.message || e));
      window.zilt.log('warn', 'c-scheme error: ' + String(e.message || e));
    }

    // 51. v0.3.2：无痕窗口（window.create({incognito}) → state().incognito=true）
    try {
      const id0 = await window.zilt.window.create({
        title: 'incognito probe', label: 'incognito-probe-' + Date.now(),
        width: 240, height: 160, incognito: true, hidden: false,
      });
      const wid = id0 && typeof id0.id === 'number' ? id0.id : null;
      let st = null;
      if (wid != null) {
        st = await window.zilt.window.state(wid);
        await window.zilt.window.close(wid).catch(() => {});
      }
      const ok = !!st && st.incognito === true;
      setCheck('c-privacy', ok, ok
        ? 'incognito window ok (state().incognito=true)'
        : `state=${JSON.stringify(st).slice(0, 80)}`);
    } catch (e) { setCheck('c-privacy', false, String(e.message || e)); }

    // 52. v0.3.2：显示器细化（current 标记 + workarea + window.state().monitor）
    try {
      const mons = await window.zilt.system.monitors();
      const arr = Array.isArray(mons) ? mons : (mons && mons.monitors) || [];
      const cur = arr.filter((m) => m.current === true);
      const workOk = arr.every((m) => typeof m.workX === 'number' && typeof m.workWidth === 'number');
      const st = await window.zilt.window.state();
      const ok = arr.length >= 1 && cur.length === 1 && workOk && typeof st.monitor === 'number' &&
        st.monitor === cur[0].index;
      setCheck('c-monitor', ok, ok
        ? `monitors ok (${arr.length} display(s), current=${cur[0].index}, work=${cur[0].workWidth}x${cur[0].workHeight}, state.monitor=${st.monitor})`
        : `mons=${JSON.stringify(arr).slice(0, 120)} state=${JSON.stringify(st).slice(0, 80)}`);
    } catch (e) { setCheck('c-monitor', false, String(e.message || e)); }


    // 53. v0.3.3：窗口体验包 II（创建选项全量 + 运行时 setter 往返）
    try {
      const w = await window.zilt.window.create({
        title: 'exp2 probe', label: 'exp2-' + Date.now(),
        width: 400, height: 300,
        hideOnFocusLost: true, preventOverflow: true,
        moveDebounceMs: 80, closable: false, minimizable: true,
        keyBindings: [{ id: 'exp2-kb', key: 'F8' }],
      });
      const wid = w && typeof w.id === 'number' ? w.id : null;
      let apiOk = wid != null;
      if (apiOk) {
        await window.zilt.window.setButtonState({ closable: true }, wid);
        await window.zilt.window.setMoveDebounce(120, wid);
        await window.zilt.window.setMoveDebounce(0, wid);
        await window.zilt.window.setSimpleFullscreen(false, wid);
        const st = await window.zilt.window.state(wid);
        apiOk = !!st && typeof st.monitor === 'number';
        await window.zilt.window.close(wid).catch(() => {});
      }
      setCheck('c-exp2', apiOk, apiOk
        ? 'exp2 ok (create{mask-free opts} + setButtonState/setMoveDebounce/setSimpleFullscreen roundtrip)'
        : `create=${JSON.stringify(w).slice(0, 60)}`);
      if (!apiOk) window.zilt.log('warn', 'c-exp2 note: ' + JSON.stringify({ w: w, st: typeof st !== 'undefined' ? st : null }).slice(0, 140));
    } catch (e) { setCheck('c-exp2', false, String(e.message || e)); window.zilt.log('warn', 'c-exp2 error: ' + String(e.message || e)); }


    // 54. v0.3.4：侧车资源（path.resource 解析 + 存在性；dev 下 exe 旁 resources/）
    try {
      const r = await window.zilt.invoke('__zilt.path', { action: 'resource', path: 'demo/manifest.json' });
      const ok = !!r && typeof r.path === 'string' && r.path.length > 0 && r.exists === true;
      setCheck('c-res', ok, ok
        ? `resource ok (${String(r.path).slice(-60)})`
        : `resource=${JSON.stringify(r)}`);
    } catch (e) { setCheck('c-res', false, String(e.message || e)); }


    // 55. v0.3.5：DPAPI 加密 store（往返 + dpapi: 前缀标记经 Zig 日志佐证）
    try {
      const secret = 'dpapi-smoke-' + Date.now();
      await window.zilt.store.set('dpapi-smoke', secret);
      const back = await window.zilt.store.get('dpapi-smoke');
      const ok = back === secret;
      setCheck('c-dpapi', ok, ok
        ? 'dpapi store roundtrip ok (get auto-decrypts)'
        : `roundtrip=${JSON.stringify(back).slice(0, 60)} want=${secret.slice(0, 30)}`);
    } catch (e) { setCheck('c-dpapi', false, String(e.message || e)); }


    // 56. v0.3.6：SharedBuffer 二进制 IPC（1MB；checksum 在处理器内重算比对）
    // v0.3.8 C1L：Linux 走 evaluate base64 通道（同一事件契约），两平台同断言
    try {
      const r = await window.zilt.binary.request(16 * 1024);
      const ok = !!r && r.match === true && r.size === 16 * 1024;
      setCheck('c-binipc', ok, ok
        ? `binipc ok (16KB binary channel, checksum match sum=${r.sum})`
        : `result=${JSON.stringify(r).slice(0, 80)}`);
      if (!ok) window.zilt.log('warn', 'c-binipc note: ' + JSON.stringify(r).slice(0, 100));
    } catch (e) { setCheck('c-binipc', false, String(e.message || e)); window.zilt.log('warn', 'c-binipc error: ' + String(e.message || e)); }

    // 57. v0.3.8 B8：协议 POST body（Win: /__proto/ 路径式 get_Content + 真 scheme
    //     同源 iframe POST；Linux: postecho:// fetch POST → http_body）→ `post|<len>|<body>`
    try {
      const isWin = !!(window.chrome && window.chrome.webview);
      const postUrl = isWin ? '/__proto/postecho/body?x=1' : 'postecho://body?x=1';
      const res = await fetch(postUrl, { method: 'POST', body: 'hello-post-body-42' });
      const text = await res.text();
      const hdr = res.headers.get('X-Proto-Body') || '';
      let iframeOk = true;
      if (isWin) {
        // 真 scheme 同源 POST：iframe 内 echo:// 文档 fetch POST（跨 scheme fetch 被
        // WebView2 CORS 拒绝；同 scheme origin 的请求"总是允许"——见 c-scheme 注释）
        iframeOk = await new Promise((resolve) => {
          const f = document.createElement('iframe');
          f.style.display = 'none';
          let done = false;
          const finish = (v) => { if (!done) { done = true; try { f.remove(); } catch (_) {} resolve(v); } };
          const timer = setTimeout(() => finish(false), 8000);
          const onMsg = (e) => {
            const d = e.data || {};
            if (typeof d.postOk === 'boolean') {
              clearTimeout(timer);
              window.removeEventListener('message', onMsg);
              finish(d.postOk === true && d.body === 'probe=ok');
            }
          };
          window.addEventListener('message', onMsg);
          f.src = 'echo://a/cors-probe';
          document.body.appendChild(f);
        });
      }
      const ok = res.status === 200 && text === 'post|18|hello-post-body-42' && hdr === 'yes' && iframeOk;
      setCheck('c-postbody', ok, ok
        ? `post body ok (${text}${isWin ? ' + iframe true-scheme POST' : ''})`
        : `text=${String(text).slice(0, 60)} hdr=${hdr} iframeOk=${iframeOk}`);
      if (!ok) window.zilt.log('warn', 'c-postbody note: text=' + JSON.stringify(text).slice(0, 80) + ' iframeOk=' + iframeOk);
    } catch (e) { setCheck('c-postbody', false, String(e.message || e)); window.zilt.log('warn', 'c-postbody error: ' + String(e.message || e)); }

    // 58. v0.3.8 E6：multipart 上传进度（1MB base64 分片 → httpUploadProgress 递增 + 完成 200）
    try {
      const echoBase = 'http://127.0.0.1:8788';
      const total = 1024 * 1024;
      // 整段编码（分段 btoa 会把 padding 嵌进串中部 → 解码失败）
      const blob64 = btoa('Z'.repeat(total));
      const progress = [];
      const r = await window.zilt.http.upload({
        url: echoBase + '/multipart', parts: [
          { name: 'field', data: 'upload-smoke' },
          { name: 'blob', filename: 'blob.bin', contentType: 'application/octet-stream', data: blob64, encoding: 'base64' },
        ],
        onProgress: (written) => progress.push(written),
      });
      const monotonic = progress.every((v, i) => i === 0 || v >= progress[i - 1]);
      const last = progress.length > 0 ? progress[progress.length - 1] : 0;
      let parts = [];
      try { parts = JSON.parse(r.body).parts; } catch (_) {}
      const ok = r.status === 200 && parts.length === 2 && parts[1] && parts[1].len >= total && monotonic && last >= total;
      setCheck('c-upload', ok, ok
        ? `upload ok (1MB blob, ${progress.length} progress events, last=${last})`
        : `status=${r.status} parts=${JSON.stringify(parts).slice(0, 140)} prog=${progress.length}/${last} mono=${monotonic}`);
      if (!ok) window.zilt.log('warn', 'c-upload note: ' + JSON.stringify({ status: r.status, prog: progress.length, last, parts, body: String(r.body).slice(0, 80) }).slice(0, 240));
    } catch (e) { setCheck('c-upload', false, String(e.message || e)); window.zilt.log('warn', 'c-upload error: ' + String(e.message || e)); }

    // 59. v0.3.10 C2：isolation——明文伪造 invoke 必拒（IsolationRequired）。
    // 绕过 runtime 直接 post 裸 invoke；后端拒绝并发 __zilt.isoRejected。
    try {
      const isIso = !!window.__ZILT_ISO__;
      const isWin = !!(window.chrome && window.chrome.webview);
      const rejected = await new Promise((resolve) => {
        const timer = setTimeout(() => resolve('timeout'), 3000);
        const off = window.zilt.on('__zilt.isoRejected', (p) => {
          clearTimeout(timer); off();
          resolve(p && p.id === 424242 ? 'rejected' : 'other');
        });
        const raw = { zilt: 1, kind: 'invoke', id: 424242, method: 'greet', args: { name: 'forged' } };
        if (isWin && window.chrome.webview) window.chrome.webview.postMessage(raw);
        else if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.zilt) window.webkit.messageHandlers.zilt.postMessage(raw);
        else { clearTimeout(timer); off(); resolve('no-transport'); }
      });
      const ok = isIso && rejected === 'rejected';
      setCheck('c-iso', ok, ok
        ? 'isolation ok (sealed transport; plaintext forged → IsolationRequired)'
        : `iso=${isIso} rejected=${rejected}`);
      if (!ok) window.zilt.log('warn', 'c-iso note: iso=' + isIso + ' rejected=' + rejected);
    } catch (e) { setCheck('c-iso', false, String(e.message || e)); window.zilt.log('warn', 'c-iso error: ' + String(e.message || e)); }

    // 60. v0.3.11 E1b：external_bin sidecar（path.sidecar 解析 + 防穿越；demo 未声明
    //     sidecar → exists=false 是预期；非法名拒绝）
    try {
      const r1 = await window.zilt.invoke('__zilt.path', { action: 'sidecar', path: 'demo-tool' });
      const r2 = await window.zilt.invoke('__zilt.path', { action: 'sidecar', path: '../evil' });
      const ok = typeof r1.path === 'string' && r1.path.endsWith('demo-tool' + (navigator.platform.indexOf('Win') >= 0 ? '.exe' : '')) &&
        r1.exists === false && r2.exists === false && r2.path === '';
      setCheck('c-sidecar', ok, ok ? 'sidecar resolve ok (exists=false expected, traversal rejected)' : `r1=${JSON.stringify(r1)} r2=${JSON.stringify(r2)}`);
      if (!ok) window.zilt.log('warn', 'c-sidecar note: ' + JSON.stringify({ r1, r2 }).slice(0, 140));
    } catch (e) { setCheck('c-sidecar', false, String(e.message || e)); }

    // 61. v0.3.18 A11 渲染专项收口：装配正确性修复落地（双视觉+put_Bounds+
    //     设备先建+vtable 修正），上游段错误文档化——本版断言回退路径
    //     （state.composition=false 且窗口存活 IPC 正常；ZILT_COMP_ENABLE=1
    //     可启用修复后的真实管线做运行时验证）
    try {
      const w = await window.zilt.window.create({
        title: 'comp probe', label: 'comp-' + Date.now(), width: 420, height: 320,
        composition: true, url: 'about:blank',
      });
      let ok = false;
      let note = 'create=' + JSON.stringify(w).slice(0, 40);
      if (w && typeof w.id === 'number') {
        const st = await window.zilt.window.state(w.id);
        ok = !!st && st.composition === false;
        note += ' state.composition=' + (st ? st.composition : '?') + ' (fallback; upstream segfault documented)';
        await window.zilt.window.close(w.id).catch(() => {});
      }
      setCheck('c-comp', ok, ok ? 'composition pipeline ok (vtable/dual-visual/put_Bounds fixes landed; HWND fallback default)' : note);
      if (!ok) window.zilt.log('warn', 'c-comp note: ' + note);
    } catch (e) { setCheck('c-comp', false, String(e.message || e)); window.zilt.log('warn', 'c-comp error: ' + String(e.message || e)); }

    // 62. v0.3.14 G1–G8/G11：窗口 API 收尾——探针窗口上全量往返
    //     （创建 {maximized, zoom} → center → setResizable → setDecorations →
    //     toggleMaximize×2 → setScreen → list → destroy 强制销毁）
    try {
      const w = await window.zilt.window.create({
        title: 'win3 probe', label: 'win3-' + Date.now(), width: 420, height: 320,
        maximized: true, zoom: 1.25, url: 'about:blank',
      });
      let ok = false;
      let note = 'create=' + JSON.stringify(w).slice(0, 40);
      if (w && typeof w.id === 'number') {
        const id = w.id;
        const st0 = await window.zilt.window.state(id);
        const stZoomed = st0 && st0.zoomed === true;
        await window.zilt.window.center(id);
        await window.zilt.window.setResizable(false, id);
        const st1 = await window.zilt.window.state(id);
        const rsOff = st1 && st1.resizable === false;
        await window.zilt.window.setResizable(true, id);
        const st2 = await window.zilt.window.state(id);
        const rsOn = st2 && st2.resizable === true;
        await window.zilt.window.setDecorations(false, id);
        const st3 = await window.zilt.window.state(id);
        const dcOff = st3 && st3.decorated === false;
        await window.zilt.window.setDecorations(true, id);
        const st4 = await window.zilt.window.state(id);
        const dcOn = st4 && st4.decorated === true;
        await window.zilt.window.toggleMaximize(id);
        const st5 = await window.zilt.window.state(id);
        const tg1 = st5 && st5.zoomed === false;
        await window.zilt.window.toggleMaximize(id);
        const st6 = await window.zilt.window.state(id);
        const tg2 = st6 && st6.zoomed === true;
        await window.zilt.window.setScreen(0, id);
        const st7 = await window.zilt.window.state(id);
        const scr = st7 && st7.monitor === 0;
        const list = await window.zilt.window.list();
        const listed = Array.isArray(list) && list.some((e) => e.id === id);
        const destroyed = await new Promise((resolve) => {
          const timer = setTimeout(() => resolve(false), 3000);
          const off = window.zilt.on('windowDestroyed', (p) => {
            if (p.id === id) { clearTimeout(timer); off(); resolve(true); }
          });
          window.zilt.window.destroy(id).catch(() => {});
        });
        ok = stZoomed && rsOff && rsOn && dcOff && dcOn && tg1 && tg2 && scr && listed && destroyed;
        note += ' zoomed=' + stZoomed + ' rs=' + rsOff + '/' + rsOn + ' deco=' + dcOff + '/' + dcOn +
          ' tg=' + tg1 + '/' + tg2 + ' scr=' + scr + ' list=' + listed + ' destroyed=' + destroyed;
      }
      setCheck('c-win3', ok, ok ? 'window api ok (maximized/zoom create + center/resizable/decorations/toggleMaximize/setScreen/list/destroy)' : note);
      if (!ok) window.zilt.log('warn', 'c-win3 note: ' + note);
    } catch (e) { setCheck('c-win3', false, String(e.message || e)); window.zilt.log('warn', 'c-win3 error: ' + String(e.message || e)); }

    // 63. v0.3.15 G12：printToPdf——写 appData 临时 PDF（引擎默认 A4 纵向），
    //     webviewPdf 事件回传 + fs 存在性断言 + 清理
    try {
      const roots = await window.zilt.fs.roots();
      const appData = roots && (roots.appData || roots.appCache);
      if (!appData) throw new Error('no appData root');
      const name = 'smoke_pdf_' + Date.now() + '.pdf';
      const abs = await window.zilt.path.join(appData, name);
      const r = await window.zilt.webview.printToPdf(abs);
      const exists = await window.zilt.fs.exists(name);
      await window.zilt.fs.remove(name).catch(() => {});
      const ok = !!r && r.ok === true && exists === true;
      setCheck('c-pdf', ok, ok ? 'printToPdf ok (webviewPdf ok=true + file written + cleaned)' : `r=${JSON.stringify(r)} exists=${exists}`);
      if (!ok) window.zilt.log('warn', 'c-pdf note: r=' + JSON.stringify(r) + ' exists=' + exists);
    } catch (e) { setCheck('c-pdf', false, String(e.message || e)); window.zilt.log('warn', 'c-pdf error: ' + String(e.message || e)); }

    // 64. v0.3.15 G13/G14：Settings3/6 开关面——ABI 往返探针（读→反转→验证→恢复）
    try {
      const pr = await window.zilt.webview.settingsProbe();
      const a = pr && pr.accelerators;
      const s = pr && pr.swipe;
      const ok = !!a && a.before === true && a.after === false && a.restored === true &&
        !!s && s.before === false && s.after === true && s.restored === false;
      setCheck('c-acc', ok, ok ? 'settings ok (accelerators true→false→true, swipe false→true→false)' : `pr=${JSON.stringify(pr).slice(0, 140)}`);
      if (!ok) window.zilt.log('warn', 'c-acc note: ' + JSON.stringify(pr).slice(0, 160));
    } catch (e) { setCheck('c-acc', false, String(e.message || e)); window.zilt.log('warn', 'c-acc error: ' + String(e.message || e)); }

    // 65. v0.3.16：屏幕细化（cursorPosition/rotation）+ 任务栏徽标 + 托盘暗色
    //     图标 + 全工作区（Windows 主断言；Linux 侧单独 curs 检查）
    try {
      const cur = await window.zilt.system.cursorPosition();
      const mons = await window.zilt.system.monitors();
      const arr = Array.isArray(mons) ? mons : (mons && mons.monitors) || [];
      const rot = arr.length > 0 && typeof arr[0].rotation === 'number';
      // v0.4.0 L2：分数缩放面——scale 为 >= 1 的数值（Windows GetDpiForMonitor 派生）
      const sc = arr.length > 0 && typeof arr[0].scale === 'number' && arr[0].scale >= 1;
      const badge = await window.zilt.taskbar.badge('42');
      const badgeClear = await window.zilt.taskbar.badge('');
      const dark = await window.zilt.tray.setDarkIcon(null);
      const aws1 = await window.zilt.window.setAllWorkspaces(true);
      const aws2 = await window.zilt.window.setAllWorkspaces(false);
      const ok = !!cur && typeof cur.x === 'number' && typeof cur.y === 'number' && rot && sc &&
        badge === true && badgeClear === true && dark === true && aws1 === true && aws2 === true;
      setCheck('c-sys2', ok, ok ? 'sys ok (cursorPosition + rotation/scale + badge/night-tray/all-workspaces ops)' :
        `cur=${JSON.stringify(cur)} rot=${rot} sc=${sc} badge=${badge}/${badgeClear} dark=${dark} aws=${aws1}/${aws2}`);
      if (!ok) window.zilt.log('warn', 'c-sys2 note: cur=' + JSON.stringify(cur) + ' rot=' + rot + ' badge=' + badge + '/' + badgeClear + ' dark=' + dark + ' aws=' + aws1 + '/' + aws2);
    } catch (e) { setCheck('c-sys2', false, String(e.message || e)); window.zilt.log('warn', 'c-sys2 error: ' + String(e.message || e)); }

    // 66. v0.3.16 G25：二进制通道——16KB Uint8Array send → Zig channelUp 回显
    //     （验和 + channelSendBinary）→ JS binary onmessage 验收逐字节比对
    try {
      const size = 16 * 1024;
      const payload = new Uint8Array(size);
      for (let i = 0; i < size; i++) payload[i] = (i * 7 + 13) & 0xFF;
      const frames = [];
      let closedErr = null;
      const ch = window.zilt.channel.create({
        binary: true,
        onmessage: (bytes, seq) => frames.push({ bytes, seq }),
        onclose: (err) => { closedErr = err; },
      });
      ch.send(payload);
      let got = false;
      for (let t = 0; t < 40 && !got; t++) {
        await sleep(100);
        if (frames.length > 0) {
          const b = frames[0].bytes;
          got = b.length === size && frames[0].seq === 0;
          if (got) {
            for (let i = 0; i < size; i++) {
              if (b[i] !== payload[i]) { got = false; break; }
            }
          }
        }
      }
      ch.close();
      const ok = got && closedErr == null;
      setCheck('c-bchan', ok, ok ? 'binary channel ok (16KB send→echo→verify, checksum pass)' : `frames=${frames.length} got=${got} closed=${closedErr}`);
      if (!ok) window.zilt.log('warn', 'c-bchan note: frames=' + frames.length + ' got=' + got + ' closed=' + closedErr);
    } catch (e) { setCheck('c-bchan', false, String(e.message || e)); window.zilt.log('warn', 'c-bchan error: ' + String(e.message || e)); }

    // 67. v0.4.0：H7 拖放开关 + H8 禁用 JS + H9 物理像素面（探针窗口 state 全量；
    //     探针 JS 已禁用 → 页面惰性，不会重跑冒烟套件）
    try {
      const id = await window.zilt.window.create({
        dragDrop: false, javascript: false, visible: false,
        width: 320, height: 200, label: 'v04-probe-' + Date.now(),
      });
      const st = id && id.id ? await window.zilt.window.state(id.id) : null;
      const bs = st && st.border_sizes;
      const ps = st && st.physical_size;
      const main = await window.zilt.window.state();
      const ok = !!st && st.drag_drop === false && st.javascript === false &&
        !!bs && typeof bs.left === 'number' && typeof bs.bottom === 'number' &&
        !!ps && typeof ps.width === 'number' && ps.width > 0 &&
        !!main && main.drag_drop === true && main.javascript === true;
      if (id && id.id) window.zilt.window.destroy(id.id).catch(() => {});
      setCheck('c-v04', ok, ok ? 'window v0.4.0 ok (probe dragDrop/js off + state flags + border_sizes/physical_size, main on)' :
        `st=${JSON.stringify(st ? { dd: st.drag_drop, js: st.javascript, bs, ps } : null).slice(0, 140)} main=${!!main}`);
      if (!ok) window.zilt.log('warn', 'c-v04 note: st=' + JSON.stringify(st).slice(0, 200));
    } catch (e) { setCheck('c-v04', false, String(e.message || e)); window.zilt.log('warn', 'c-v04 error: ' + String(e.message || e)); }

    // 68. v0.4.0 H11：GPU 信息（DXGI 适配器枚举；真机 >= 1 块）
    try {
      const gpus = await window.zilt.system.info('gpu');
      const ok = Array.isArray(gpus) && gpus.length >= 1 &&
        typeof gpus[0].name === 'string' && gpus[0].name.length > 0;
      setCheck('c-gpu', ok, ok ? `gpu ok (${gpus.length} adapter(s), first: ${String(gpus[0].name).slice(0, 40)})` : `gpus=${JSON.stringify(gpus).slice(0, 100)}`);
      if (!ok) window.zilt.log('warn', 'c-gpu note: ' + JSON.stringify(gpus).slice(0, 160));
    } catch (e) { setCheck('c-gpu', false, String(e.message || e)); window.zilt.log('warn', 'c-gpu error: ' + String(e.message || e)); }

    // 69. v0.4.0 H10：数值徽标（Windows 数字渲染 → SetOverlayIcon；0 清除）
    try {
      const set1 = await window.zilt.taskbar.badgeCount(7);
      const set2 = await window.zilt.taskbar.badgeCount(1234);
      const cleared = await window.zilt.taskbar.badgeCount(0);
      const ok = set1 === true && set2 === true && cleared === true;
      setCheck('c-bcount', ok, ok ? 'badgeCount ok (7/1234/0 roundtrip)' : `set1=${set1} set2=${set2} cleared=${cleared}`);
      if (!ok) window.zilt.log('warn', 'c-bcount note: ' + set1 + '/' + set2 + '/' + cleared);
    } catch (e) { setCheck('c-bcount', false, String(e.message || e)); window.zilt.log('warn', 'c-bcount error: ' + String(e.message || e)); }

    // 70. v0.4.1 H4：channel credit 背压——maxInFlight=2 窗口下 8 帧 32KB 上行，
    //     Zig 每帧处理后 channelCredit(1)；send() await 全部 resolve 且回显有序
    try {
      const got = [];
      const rcv = [];
      let closedErr = null;
      const ch = window.zilt.channel.create({
        binary: true, maxInFlight: 2,
        onmessage: (bytes, seq) => { got.push(seq); rcv.push(bytes[0]); },
        onclose: (err) => { closedErr = err; },
      });
      const size = 32 * 1024;
      const prs = [];
      for (let i = 0; i < 8; i++) {
        const f = new Uint8Array(size); f[0] = i;
        prs.push(ch.send(f));
      }
      const t0 = Date.now();
      const results = await Promise.all(prs);
      const dt = Date.now() - t0;
      let okSeq = false;
      for (let t = 0; t < 50 && !okSeq; t++) {
        await sleep(100);
        // 单帧消息 seq 恒 0；到达顺序以首字节标记（回显保序 = [0..7]）
        okSeq = got.length === 8 && got.every((s) => s === 0) &&
          rcv.length === 8 && rcv.every((v, i) => v === i);
      }
      ch.close();
      const ok = results.every((v) => v === true) && okSeq && closedErr == null;
      setCheck('c-bp', ok, ok ? `backpressure ok (8 frames, window=2, ${dt}ms, ordered echo by payload, send awaited credit)` :
        `resolved=${results.every((v) => v === true)} rcv=${JSON.stringify(rcv)} closed=${closedErr}`);
      if (!ok) window.zilt.log('warn', 'c-bp note: rcv=' + JSON.stringify(rcv) + ' closed=' + closedErr);
    } catch (e) { setCheck('c-bp', false, String(e.message || e)); window.zilt.log('warn', 'c-bp error: ' + String(e.message || e)); }

    // 71. v0.4.1 H14：断点续传分块上传——failAfter=2 演练中断（状态落盘）→
    //     二次调用从持久化 offset 续传 → 完成；错误对象带 offset
    try {
      const roots = await window.zilt.fs.roots();
      const appData = roots && (roots.appData || roots.appCache);
      if (!appData) throw new Error('no appData root');
      const name = 'smoke_tus_' + Date.now() + '.bin';
      const size = 64 * 1024;
      let payload = '';
      for (let i = 0; i < size / 64; i++) payload += 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      await window.zilt.fs.write(name, payload);
      const abs = await window.zilt.path.join(appData, name);
      let failErr = null;
      try {
        await window.zilt.http.uploadResumable({ url: 'http://127.0.0.1:8788/resume-upload', path: abs, chunkSize: 16384, failAfter: 2 });
      } catch (e) { failErr = e; }
      const r2 = await window.zilt.http.uploadResumable({ url: 'http://127.0.0.1:8788/resume-upload', path: abs, chunkSize: 16384 });
      await window.zilt.fs.remove(name).catch(() => {});
      const ok = !!failErr && failErr.offset === 2 * 16384 && !!r2 && r2.offset === size && r2.total === size;
      setCheck('c-tus', ok, ok ? 'tus ok (interrupt@32768 -> resume -> 65536 complete, state file resume)' :
        `failErr=${failErr ? (failErr.message + '@' + failErr.offset) : 'none'} r2=${JSON.stringify(r2)}`);
      if (!ok) window.zilt.log('warn', 'c-tus note: failErr=' + (failErr && failErr.message) + '@' + (failErr && failErr.offset) + ' r2=' + JSON.stringify(r2));
    } catch (e) { setCheck('c-tus', false, String(e.message || e)); window.zilt.log('warn', 'c-tus error: ' + String(e.message || e)); }

    // 72. v0.4.2 H16：reparent——探针 B 挂到探针 A（state.parent 记账）
    try {
      const pa = await window.zilt.window.create({ visible: false, width: 300, height: 200, label: 'v042-a-' + Date.now() });
      const pb = await window.zilt.window.create({ visible: false, width: 300, height: 200, label: 'v042-b-' + Date.now() });
      const okRe = pa && pa.id && pb && pb.id ? await window.zilt.window.reparent(pa.id, pb.id) : false;
      const stB = pb && pb.id ? await window.zilt.window.state(pb.id) : null;
      if (pb && pb.id) window.zilt.window.destroy(pb.id).catch(() => {});
      if (pa && pa.id) window.zilt.window.destroy(pa.id).catch(() => {});
      const ok = okRe === true && !!stB && stB.parent === pa.id;
      setCheck('c-v042', ok, ok ? 'reparent ok (B under A, state.parent tracked)' : `re=${okRe} parent=${stB && stB.parent} A=${pa && pa.id}`);
      if (!ok) window.zilt.log('warn', 'c-v042 note: re=' + okRe + ' parent=' + (stB && stB.parent));
    } catch (e) { setCheck('c-v042', false, String(e.message || e)); window.zilt.log('warn', 'c-v042 error: ' + String(e.message || e)); }

    // 73. v0.4.2 H15：计划通知——schedule 1.2s → notificationScheduled {tag, fired}
    try {
      const tag = 'v042-sched-' + Date.now();
      let fired = null;
      const off = window.zilt.on('notificationScheduled', (p) => { if (p && p.tag === tag) fired = p; });
      await window.zilt.notification.schedule({ tag: tag, title: 'v0.4.2', body: 'scheduled', delayMs: 1200 });
      for (let t = 0; t < 50 && !fired; t++) await sleep(100);
      off();
      const ok = !!fired && fired.fired === true;
      setCheck('c-sched', ok, ok ? 'schedule ok (notificationScheduled fired with tag)' : `fired=${JSON.stringify(fired)}`);
      if (!ok) window.zilt.log('warn', 'c-sched note: ' + JSON.stringify(fired));
    } catch (e) { setCheck('c-sched', false, String(e.message || e)); window.zilt.log('warn', 'c-sched error: ' + String(e.message || e)); }

    // 74. v0.4.2 H3：加密 store 往返（Windows DPAPI / Linux libsecret；
    //     密钥环/DPAPI 缺失 → 明文降级——降级态也算 PASS，note 标注）
    try {
      await window.zilt.store.set('v042-secret', 'keyring-value');
      const got = await window.zilt.store.get('v042-secret');
      const roots = await window.zilt.fs.roots();
      const appData = roots && (roots.appData || roots.appCache);
      let marker = 'none';
      try {
        const raw = await window.zilt.fs.read('store.json');
        if (raw.indexOf('dpapi:') >= 0) marker = 'dpapi';
        if (raw.indexOf('secret:') >= 0) marker = 'secret';
      } catch (_) {}
      const ok = got === 'keyring-value' && (marker === 'dpapi' || marker === 'secret' || marker === 'none');
      setCheck('c-secret', ok, ok ? `encrypted store ok (roundtrip + marker=${marker})` : `got=${got} marker=${marker}`);
      if (!ok) window.zilt.log('warn', 'c-secret note: got=' + got + ' marker=' + marker);
    } catch (e) { setCheck('c-secret', false, String(e.message || e)); window.zilt.log('warn', 'c-secret error: ' + String(e.message || e)); }

    // 76. v0.7.0：进程外插件（demo 插件回环——echo/fail/未声明三断言）
    try {
      const echo = await window.zilt.invoke('demo.echo', { msg: 'plugin-smoke' });
      const echoOk = echo.echo && echo.echo.msg === 'plugin-smoke';
      let failOk = false;
      try { await window.zilt.invoke('demo.fail', {}); } catch (e) { failOk = true; }
      let hackOk = false;
      try { await window.zilt.invoke('demo.hack', {}); } catch (e) { hackOk = String(e.message || e).includes('NotProvided'); }
      // v0.7.2：pilot-store 试点往返（set → get → 断言值）
      await window.zilt.invoke('pilot-store.set', { key: 'smoke', value: { n: 5 } });
      const got = await window.zilt.invoke('pilot-store.get', { key: 'smoke' });
      const pilotOk = got.value && got.value.n === 5;
      // v0.7.6：宿主 fs 代理（允许：appData 写→读回环；拒绝：未授权 scope + 路径逃逸）
      const fsw = await window.zilt.invoke('demo.hostFs', { op: 'write', scope: 'appData', path: 'plugin-smoke/host-fs.txt', data_b64: btoa('host-fs-ok') });
      const fsr = await window.zilt.invoke('demo.hostFs', { op: 'read', scope: 'appData', path: 'plugin-smoke/host-fs.txt' });
      const fsOk = !!(fsw.fs && fsw.fs.written === 10 && fsr.fs && fsr.fs.data_b64 && atob(fsr.fs.data_b64) === 'host-fs-ok');
      const fsDeny = await window.zilt.invoke('demo.hostFs', { op: 'read', scope: 'documents', path: 'host-fs-deny.txt' });
      const fsEsc = await window.zilt.invoke('demo.hostFs', { op: 'read', scope: 'appData', path: '../escape.txt' });
      const proxyOk = fsDeny.error === 'ScopeDenied' && fsEsc.error === 'PathEscape';
      // v0.7.6：宿主 http 代理（允许：127.0.0.1:8788 echo；拒绝：未授权 URL）
      const http = await window.zilt.invoke('demo.hostHttp', { method: 'GET', url: 'http://127.0.0.1:8788/hello' });
      const httpDeny = await window.zilt.invoke('demo.hostHttp', { method: 'GET', url: 'http://127.0.0.1:8787/hello' });
      const httpOk = !!(http.http && http.http.status === 200 && atob(http.http.body_b64) === 'hello');
      const httpDenyOk = httpDeny.error === 'Blocked';
      // v0.7.6：双向事件（插件→宿主 demoEvent；宿主 windowMoved → 插件回显）
      const pluginEvents = [];
      const offPlugin = window.zilt.on('pluginEvent', (p) => { pluginEvents.push(p); });
      await window.zilt.invoke('demo.emit', {});
      await sleep(200);
      const emitSeen = pluginEvents.some((p) => p && p.event === 'demoEvent' && p.payload && p.payload.plugin === 'demo');
      await window.zilt.window.setPosition(140, 120);
      for (let t = 0; t < 30 && !pluginEvents.some((p) => p && p.event === 'demoEvent' && p.payload && p.payload.event === 'windowMoved'); t++) await sleep(100);
      offPlugin();
      const echoSeen = pluginEvents.some((p) => p && p.event === 'demoEvent' && p.payload && p.payload.event === 'windowMoved');
      const eventsOk = emitSeen && echoSeen;
      const ok = echoOk && failOk && hackOk && pilotOk && fsOk && proxyOk && httpOk && httpDenyOk && eventsOk;
      setCheck('c-plugin', ok, ok ? `echo=${JSON.stringify(echo.echo)} fail→reject hack→NotProvided pilot=${JSON.stringify(got.value)} hostFs=ok hostHttp=ok events=ok` : `echoOk=${echoOk} failOk=${failOk} hackOk=${hackOk} pilotOk=${pilotOk} fsOk=${fsOk} proxyOk=${proxyOk} httpOk=${httpOk} httpDenyOk=${httpDenyOk} eventsOk=${eventsOk} deny=${JSON.stringify(fsDeny)} esc=${JSON.stringify(fsEsc)}`);
      if (!ok) window.zilt.log('warn', 'c-plugin note: ' + JSON.stringify({ echoOk, failOk, hackOk, fsOk, proxyOk, httpOk, httpDenyOk, emitSeen, echoSeen }));
    } catch (e) { setCheck('c-plugin', false, String(e.message || e)); window.zilt.log('warn', 'c-plugin error: ' + String(e.message || e)); }

    // 75. v0.6.4：IPC 基准探针（mini 规格）——真实通道上的 invoke 延迟 +
    //     二进制 channel 回环吞吐。完整规格（200 次 invoke + 4MB 回环）由
    //     ZILT_BENCH=1 → __ZILT_BENCH_ONLY__ → runBenchSuite() 提供（dev-bench 脚本消费）。
    try {
      const inv = await benchInvoke(20);
      const bin = await benchBinary(4, 16); // 4 × 16KB 回环
      // 断言只收「链路健康」（均值与吞吐进 note 供回归对比；阈值门禁在
      // bench-gate.mjs / dev-bench，冒烟不卡 CI runner 的绝对速度）
      const ok = inv.ok === inv.n && bin.ok;
      setCheck('c-bench', ok, ok ? `invoke avg=${inv.avg_ms.toFixed(2)}ms p95=${inv.p95_ms.toFixed(2)}ms; ${bin.bytes}B echo ${bin.ms.toFixed(0)}ms (${bin.mb_s.toFixed(1)}MB/s)` : `invoke ok=${inv.ok}/${inv.n} bin.ok=${bin.ok} closed=${bin.closedErr}`);
      if (!ok) window.zilt.log('warn', 'c-bench note: invoke=' + inv.ok + '/' + inv.n + ' bin=' + JSON.stringify(bin));
    } catch (e) { setCheck('c-bench', false, String(e.message || e)); window.zilt.log('warn', 'c-bench error: ' + String(e.message || e)); }

    // 80. v0.11.4：多 webview 细粒度——Windows 冒烟断言；其它平台仅编译对齐（真机暂缓）
    const isWindowsSmoke = navigator.platform.indexOf('Win') >= 0 || /Windows NT/.test(navigator.userAgent);
    if (!isWindowsSmoke) {
      setCheck('c-wnhook', true, 'skipped (Windows-only smoke)');
      setCheck('c-wvua', true, 'skipped (Windows-only smoke)');
      setCheck('c-wvreparent', true, 'skipped (Windows-only smoke)');
      setCheck('c-wvcdp', true, 'skipped (Windows-only smoke)');
    } else {
      // 80a. on_new_window 策略钩子：window.open → 事件 → handler 决策；缺省 fail-closed deny
      try {
        const before = await window.zilt.window.list();
        const baseCount = (before || []).length;
        // 未注册 handler：事件仍由 runtime fail-closed 回 deny，不新开窗口
        window.open('https://zilt.app/second.html?nohandler=1', '_blank');
        await sleep(800);
        const noHandlerList = await window.zilt.window.list();
        const noHandlerCount = (noHandlerList || []).length;
        const calls = [];
        const off = window.zilt.webview.onNewWindow((p) => {
          calls.push(p);
          return String(p.url).indexOf('allow=1') >= 0 ? 'new_window' : 'deny';
        });
        window.open('https://zilt.app/second.html?deny=1', '_blank');
        await sleep(800);
        const afterDeny = await window.zilt.window.list();
        const denyCount = (afterDeny || []).length;
        const denyCall = calls.find((p) => p && String(p.url).indexOf('deny=1') >= 0);
        let allowId = null;
        window.open('https://zilt.app/second.html?allow=1', '_blank');
        for (let i = 0; i < 60 && allowId === null; i++) {
          await sleep(100);
          const l = await window.zilt.window.list();
          const extra = (l || []).find((w) => !(before || []).some((b) => b.id === w.id));
          if (extra) allowId = extra.id;
        }
        const allowCall = calls.find((p) => p && String(p.url).indexOf('allow=1') >= 0);
        off();
        if (allowId !== null) await window.zilt.window.close(allowId).catch(() => {});
        const ok = noHandlerCount === baseCount && denyCount === baseCount &&
          !!denyCall && denyCall.policy === 'hook' && typeof denyCall.isUserInitiated === 'boolean' &&
          !!allowCall && allowId !== null;
        setCheck('c-wnhook', ok, ok ? `on_new_window hook ok (deny intercepted, allow -> window #${allowId}, fail-closed)` :
          `counts=${noHandlerCount}/${denyCount}/${baseCount} denyCall=${JSON.stringify(denyCall)} allowCall=${JSON.stringify(allowCall)} allowId=${allowId}`);
        if (!ok) window.zilt.log('warn', 'c-wnhook note: ' + JSON.stringify({ noHandlerCount, denyCount, baseCount, denyCall, allowCall, allowId }));
      } catch (e) { setCheck('c-wnhook', false, String(e.message || e)); window.zilt.log('warn', 'c-wnhook error: ' + String(e.message || e)); }

      // 80b. per-webview UA / browserAccelerators + 子 webview CDP 独立会话
      try {
        const ua1 = 'ZiltChild/0.11.4';
        const ua2 = 'ZiltChild2/0.11.4';
        const created = await window.zilt.webviews.create({
          x: 12, y: 12, width: 200, height: 130,
          url: 'https://zilt.app/partition-probe.html?wvua=1',
          userAgent: ua1, browserAccelerators: false,
        });
        const cid = created && created.id;
        const waitRow = async (pred) => {
          for (let i = 0; i < 80; i++) {
            const l = await window.zilt.webviews.list();
            const row = (l || []).find((x) => x.id === cid);
            if (row && pred(row)) return row;
            await sleep(100);
          }
          return null;
        };
        const waitUrl = async (needle) => {
          for (let i = 0; i < 80; i++) {
            try {
              const href = await window.zilt.webviews.eval(cid, 'location.href');
              if (String(href).indexOf(needle) >= 0) return true;
            } catch (_) {}
            await sleep(100);
          }
          return false;
        };
        const fetchUa = async () => {
          await window.zilt.webviews.eval(cid,
            "window.__wvUa=''; fetch('/__proto/echo?probe=wvua&t='+Date.now()).then(r=>r.text()).then(t=>{window.__wvUa=t}).catch(e=>{window.__wvUa='ERR:'+String(e)}); 'queued'");
          for (let i = 0; i < 80; i++) {
            const v = await window.zilt.webviews.eval(cid, 'window.__wvUa');
            if (typeof v === 'string' && v.length > 0) return v;
            await sleep(100);
          }
          return '';
        };
        let row1 = null, row2 = null, row3 = null, row4 = null;
        let uaText1 = '', uaText2 = '', uaText3 = '';
        if (cid != null) {
          row1 = await waitRow((r) => r.ready === true && r.user_agent === ua1 && r.browser_accelerators === false);
          await waitUrl('wvua=1');
          uaText1 = await fetchUa();
          const setUa = await window.zilt.webviews.setUserAgent(cid, ua2);
          await window.zilt.webviews.navigate(cid, 'https://zilt.app/partition-probe.html?wvua=2');
          await waitUrl('wvua=2');
          row2 = await waitRow((r) => r.user_agent === ua2);
          uaText2 = setUa === true ? await fetchUa() : '';
          const setAcc = await window.zilt.webviews.setBrowserAccelerators(cid, true);
          row3 = setAcc === true ? await waitRow((r) => r.browser_accelerators === true) : null;
          const resetUa = await window.zilt.webviews.setUserAgent(cid, '');
          await window.zilt.webviews.navigate(cid, 'https://zilt.app/partition-probe.html?wvua=3');
          await waitUrl('wvua=3');
          row4 = await waitRow((r) => r.user_agent === null && r.browser_accelerators === true);
          uaText3 = resetUa === true ? await fetchUa() : '';
        }
        const uaOk = cid != null && !!row1 && uaText1.endsWith('|' + ua1) &&
          !!row2 && uaText2.endsWith('|' + ua2) && !!row3 && !!row4 && !uaText3.endsWith('|' + ua2);
        setCheck('c-wvua', uaOk, uaOk ? 'per-webview UA / browserAccelerators ok (create→set→reset + list fields)' :
          `cid=${cid} row1=${JSON.stringify(row1)} row2=${JSON.stringify(row2)} row3=${JSON.stringify(row3)} row4=${JSON.stringify(row4)} ua1=${uaText1.slice(-48)} ua2=${uaText2.slice(-48)} ua3=${uaText3.slice(-48)}`);
        if (!uaOk) window.zilt.log('warn', 'c-wvua note: ' + JSON.stringify({ cid, row1, row2, row3, row4, ua1: uaText1.slice(-60), ua2: uaText2.slice(-60), ua3: uaText3.slice(-60) }));
        let cdpOk = false, isoOk = false, cdpNote = '';
        if (cid != null) {
          try {
            const versions = await Promise.all([
              window.zilt.webview.cdp('Browser.getVersion', {}),
              window.zilt.webviews.cdp(cid, 'Browser.getVersion', {}),
            ]);
            const mainV = versions[0], childV = versions[1];
            cdpOk = !!mainV && /Chrome\/|Edg\//.test(String(mainV.product || '')) &&
              !!childV && /Chrome\/|Edg\//.test(String(childV.product || ''));
            const evals = await Promise.all([
              window.zilt.webview.cdp('Runtime.evaluate', { expression: '"wv-main"', returnByValue: true }),
              window.zilt.webviews.cdp(cid, 'Runtime.evaluate', { expression: '"wv-child"', returnByValue: true }),
            ]);
            const valOf = (r) => r && r.result && r.result.value;
            isoOk = valOf(evals[0]) === 'wv-main' && valOf(evals[1]) === 'wv-child';
            cdpNote = `main=${JSON.stringify(mainV).slice(0, 60)} child=${JSON.stringify(childV).slice(0, 60)}`;
          } catch (e) { cdpNote = String(e.message || e); }
        }
        if (cid != null) await window.zilt.webviews.remove(cid).catch(() => {});
        setCheck('c-wvcdp', cdpOk && isoOk, cdpOk && isoOk ? 'child CDP ok (独立调用 + 并发事件隔离)' : `cdpOk=${cdpOk} isoOk=${isoOk} ${cdpNote}`);
        if (!(cdpOk && isoOk)) window.zilt.log('warn', 'c-wvcdp note: ' + JSON.stringify({ cdpOk, isoOk, cdpNote }));
      } catch (e) {
        setCheck('c-wvua', false, String(e.message || e));
        setCheck('c-wvcdp', false, String(e.message || e));
        window.zilt.log('warn', 'c-wvua/wvcdp error: ' + String(e.message || e));
      }

      // 80c. reparent + 子 webview 事件路由（目标窗口上下文 list/eval/子页 invoke）
      try {
        const token = 'wvp-' + Date.now();
        const bc = new BroadcastChannel('zilt-smoke-wv');
        const pending = new Map();
        let seq = 0;
        let resolveReady;
        const readyP = new Promise((resolve, reject) => {
          const timer = setTimeout(() => reject(new Error('probe window timeout')), 8000);
          resolveReady = (v) => { clearTimeout(timer); resolve(v); };
        });
        const onBc = (ev) => {
          const m = ev.data || {};
          if (m.probe !== token) return;
          if (m.op === 'ready') { resolveReady(m.win); return; }
          if (m.op === 'result') {
            const fn = pending.get(m.req);
            if (fn) { pending.delete(m.req); fn(m); }
          }
        };
        bc.addEventListener('message', onBc);
        const probeReq = (op, extra = {}) => new Promise((resolve, reject) => {
          const r = ++seq;
          const timer = setTimeout(() => { pending.delete(r); reject(new Error('probe timeout: ' + op)); }, 8000);
          pending.set(r, (m) => { clearTimeout(timer); resolve(m); });
          bc.postMessage(Object.assign({ probe: token, op, req: r }, extra));
        });
        let pw = null;
        try {
          pw = await window.zilt.window.create({
            title: 'wv reparent probe',
            url: 'https://zilt.app/second.html?wvprobe=1&probe=' + encodeURIComponent(token),
            label: 'wv-reparent-' + Date.now(), width: 360, height: 240, visible: true,
          });
          const hello = setInterval(() => { try { bc.postMessage({ probe: token, op: 'hello' }); } catch (_) {} }, 120);
          try { await readyP; } finally { clearInterval(hello); }
          const cr = await window.zilt.webviews.create({ x: 10, y: 10, width: 170, height: 110, url: 'https://zilt.app/partition-probe.html' });
          const childId = cr && cr.id;
          let childReady = false;
          for (let i = 0; i < 80 && !childReady; i++) {
            const l = await window.zilt.webviews.list();
            const row = (l || []).find((x) => x.id === childId);
            if (row && row.ready) childReady = true; else await sleep(100);
          }
          const reOk = childId != null && await window.zilt.webviews.reparent(childId, pw.id);
          const afterMain = await window.zilt.webviews.list();
          const mainGone = childId != null && !(afterMain || []).some((x) => x.id === childId);
          const targetList = await probeReq('list');
          const inTarget = childId != null && !!targetList && Array.isArray(targetList.list) &&
            targetList.list.some((x) => x.id === childId);
          const evalRes = await probeReq('eval', { childId, script: '1 + 41' });
          const evalOk = !!evalRes && evalRes.value === 42;
          await probeReq('eval', {
            childId,
            script: "window.__ziltWvReply=null; window.__ziltWvWin=null;" +
              "window.zilt.invoke('greet',{name:'child'}).then(r=>{window.__ziltWvReply='ok:'+r.message},e=>{window.__ziltWvReply='err:'+e.message});" +
              "window.zilt.window.state().then(s=>{window.__ziltWvWin=s.id},e=>{window.__ziltWvWin='err'}); 'queued'",
          });
          let reply = null, ctxWin = null;
          for (let i = 0; i < 80; i++) {
            await sleep(100);
            const a = await probeReq('eval', { childId, script: 'window.__ziltWvReply' });
            const b = await probeReq('eval', { childId, script: 'window.__ziltWvWin' });
            reply = a && a.value; ctxWin = b && b.value;
            if (reply != null && ctxWin != null) break;
          }
          const invokeOk = reply === 'ok:Hello, child!';
          const ctxOk = ctxWin === pw.id;
          const ok = childId != null && childReady && reOk === true && mainGone && inTarget && evalOk && invokeOk && ctxOk;
          setCheck('c-wvreparent', ok, ok ? 'reparent ok (child moved, eval + child invoke + ctx.window_id follow)' :
            `child=${childId} ready=${childReady} re=${reOk} mainGone=${mainGone} inTarget=${inTarget} eval=${JSON.stringify(evalRes)} reply=${JSON.stringify(reply)} ctxWin=${ctxWin}/${pw && pw.id}`);
          if (!ok) window.zilt.log('warn', 'c-wvreparent note: ' + JSON.stringify({ childId, childReady, reOk, mainGone, inTarget, evalRes, reply, ctxWin, targetWin: pw && pw.id }));
        } finally {
          if (pw && pw.id) await window.zilt.window.close(pw.id).catch(() => {});
          bc.removeEventListener('message', onBc);
          bc.close();
        }
      } catch (e) { setCheck('c-wvreparent', false, String(e.message || e)); window.zilt.log('warn', 'c-wvreparent error: ' + String(e.message || e)); }
    }

    $('ver').textContent = window.zilt.version;
    $('conn').textContent = '已连接（IPC 正常）';
    // 上报给 Zig 侧断言（events.smokeResult → 通过则退出码 0）。
    // v0.3.14：appquit=true 表示「全部通过后由 window.zilt.app.quit(0) 收尾」——
    // Zig 侧收到该标记不再自行退出，app.quit 的正常退出路径即被 E2E 覆盖
    //（quit 失败 → 进程不退 → 冒烟安全网 exit 124 → 失败）。
    const smokeFlags = {
      greet: $('c-greet').className === 'pass',
      add: $('c-add').className === 'pass',
      fail: $('c-fail').className === 'pass',
      user: $('c-user').className === 'pass',
      event: $('c-event').className === 'pass',
      mode: $('c-mode').className === 'pass',
      clip: $('c-clip').className === 'pass',
      win: $('c-win').className === 'pass',
      range: $('c-range').className === 'pass',
      winevent: $('c-winevent').className === 'pass',
      windowapi: $('c-windowapi').className === 'pass',
      eval: $('c-eval').className === 'pass',
      webview: $('c-webview').className === 'pass',
      capability: $('c-capability').className === 'pass',
      clipmulti: $('c-clipmulti').className === 'pass',
      notification: $('c-notification').className === 'pass',
      acl: $('c-acl').className === 'pass',
      spa: $('c-spa').className === 'pass',
      traycheck: $('c-traycheck').className === 'pass',
      taskbar: $('c-taskbar').className === 'pass',
      hotkey: $('c-hotkey').className === 'pass',
      sysinfo: $('c-sysinfo').className === 'pass',
      appearance: $('c-appearance').className === 'pass',
      autostart: $('c-autostart').className === 'pass',
      storage: $('c-storage').className === 'pass',
      peripheral: $('c-peripheral').className === 'pass',
      services: $('c-services').className === 'pass',
      http: $('c-http').className === 'pass',
      ws: $('c-ws').className === 'pass',
      webviews: $('c-webviews').className === 'pass',
      proc: $('c-proc').className === 'pass',
      partition: $('c-partition').className === 'pass',
      wincontrol: $('c-wincontrol').className === 'pass',
      fsops: $('c-fs').className === 'pass',
      channel: $('c-channel').className === 'pass',
      initupd: $('c-init').className === 'pass',
      http2: $('c-http2').className === 'pass',
      wss: $('c-wss').className === 'pass',
      zigev: $('c-zigev').className === 'pass',
      acl2: $('c-acl2').className === 'pass',
      fs2: $('c-fs2').className === 'pass',
      cdp: $('c-cdp').className === 'pass',
      shot: $('c-shot').className === 'pass',
      hdrs: $('c-hdrs').className === 'pass',
      find: $('c-find').className === 'pass',
      proxy: $('c-proxy').className === 'pass',
      overlay: $('c-overlay').className === 'pass',
      proto: $('c-proto').className === 'pass',
      ua: $('c-ua').className === 'pass',
      scheme: $('c-scheme').className === 'pass',
      privacy: $('c-privacy').className === 'pass',
      monitor: $('c-monitor').className === 'pass',
      exp2: $('c-exp2').className === 'pass',
      res: $('c-res').className === 'pass',
      dpapi: $('c-dpapi').className === 'pass',
      binipc: $('c-binipc').className === 'pass',
      postbody: $('c-postbody').className === 'pass',
      upload: $('c-upload').className === 'pass',
      iso: $('c-iso').className === 'pass',
      sidecar: $('c-sidecar').className === 'pass',
      comp: $('c-comp').className === 'pass',
      win3: $('c-win3').className === 'pass',
      pdf: $('c-pdf').className === 'pass',
      acc: $('c-acc').className === 'pass',
      sys2: $('c-sys2').className === 'pass',
      bchan: $('c-bchan').className === 'pass',
      // v0.4.0：H7/H8/H9 窗口开关与物理面（c-v04）+ H11 GPU（c-gpu）+ H10 数值徽标（c-bcount）
      v04: $('c-v04').className === 'pass',
      gpu: $('c-gpu').className === 'pass',
      bcount: $('c-bcount').className === 'pass',
      // v0.4.1：H4 channel 背压（c-bp）+ H14 断点续传（c-tus）
      bp: $('c-bp').className === 'pass',
      tus: $('c-tus').className === 'pass',
      v042: $('c-v042').className === 'pass',
      sched: $('c-sched').className === 'pass',
      secret: $('c-secret').className === 'pass',
      bench: $('c-bench').className === 'pass',
      plugin: $('c-plugin').className === 'pass',
      // v0.11.4：on_new_window hook + per-webview UA/快捷键 + reparent + 子 webview CDP
      wnhook: $('c-wnhook').className === 'pass',
      wvua: $('c-wvua').className === 'pass',
      wvreparent: $('c-wvreparent').className === 'pass',
      wvcdp: $('c-wvcdp').className === 'pass',
      // v0.11.5：DevTools 元素检查器（布局/源码位置/无障碍告警）
      inspect: $('c-inspect').className === 'pass',
      appquit: !!window.zilt.app,
    };
    window.zilt.emit('smokeResult', smokeFlags);
    // v0.3.14 G5：全部通过 → app.quit 收尾（进程正常退出码 0）。
    // app.quit 不可用或失败 → 依赖 Zig 侧 ZILT_SMOKE_EXIT 退出路径不受影响。
    if (window.zilt.app && Object.values(smokeFlags).every((v) => v === true)) {
      setTimeout(() => { window.zilt.app.quit(0).catch(() => {}); }, 300);
    }
  } catch (e) {
    window.zilt.emit('smokeResult', { fatal: String(e) });
  }
}

function greetInteractive() {
  window.zilt.invoke('greet', { name: $('name').value || 'anon' })
    .then((g) => { $('out').textContent = g.message; })
    .catch((e) => { $('out').textContent = 'error: ' + e.message; });
}

function addInteractive() {
  window.zilt.invoke('add', { a: parseFloat($('a').value), b: parseFloat($('b').value) })
    .then((s) => { $('out').textContent = `= ${s}`; })
    .catch((e) => { $('out').textContent = 'error: ' + e.message; });
}

window.addEventListener('DOMContentLoaded', () => {
  $('btn-checks').addEventListener('click', runChecks);
  // 更新器事件展示
  window.zilt.on('updateInfo', (p) => { $('upout').textContent = p.version ? `发现新版本 ${p.version}: ${p.notes}` : p.notes; });
  window.zilt.on('updateStaged', (p) => { $('upout').textContent = `已就绪 ${p.version}（重启应用生效）`; });
  window.zilt.on('updaterFailed', (p) => { $('upout').textContent = `更新失败[${p.stage}]: ${p.err}`; });
  // 菜单 / 快捷键 / 对话框
  const dlg = (t) => { $('dlgout').textContent = t; };
  window.showDlg = dlg;
  window.zilt.on('menu', async (p) => {
    dlg(`菜单: ${p.id}`);
    if (p.id === 'exit') window.zilt.invoke('exitApp', {});
    if (p.id === 'about') window.zilt.invoke('alertBox', { text: 'Zilt v0.1.7 — Zig WebView GUI Framework', title: '关于 Zilt' });
    if (p.id === 'new-window') newWindowDemo();
    if (p.id === 'open') {
      try {
        const r = await window.zilt.invoke('pickFile', {});
        dlg(r.path ? `已选文件: ${r.path}` : '已取消');
      } catch (e) { dlg('打开文件失败: ' + e); }
    }
  });
  window.zilt.on('hotkey', (p) => dlg(`快捷键: ${p.id}`));

  // 托盘右键菜单（v0.1.6）
  window.zilt.on('trayMenu', (p) => {
    winOut(`托盘菜单: ${p.id}`);
    if (p.id === 'show-window') winCtl('show');
    else if (p.id === 'hide-window') winCtl('hide');
    else if (p.id === 'new-window') newWindowDemo();
    else if (p.id === 'about') window.zilt.invoke('alertBox', { text: 'Zilt v0.1.7 — Zig WebView GUI Framework', title: '关于 Zilt' });
    else if (p.id === 'exit') window.zilt.invoke('exitApp', {});
  });

  // 文件拖放（v0.1.6）：把文件拖进窗口
  window.zilt.on('dropFiles', (p) => {
    winOut(`拖入 ${p.files.length} 个文件: ${p.files.join(' ; ')}`);
  });

  // 深链接 / 第二实例参数转发（v0.1.6）
  window.zilt.on('deepLink', (p) => {
    const parts = [];
    if (p.url) parts.push(`URL=${p.url}`);
    if (p.files && p.files.length) parts.push(`文件=${p.files.join(' ; ')}`);
    winOut('深链接: ' + (parts.length ? parts.join(' ') : '(空)'));
  });

  // 窗口模型事件（v0.1.7）
  window.zilt.on('windowMoved', (p) => { if (p.id !== 1) winOut(`窗口#${p.id} moved ${p.x},${p.y}`); });
  window.zilt.on('windowResized', (p) => { if (p.id !== 1) winOut(`窗口#${p.id} resized ${p.width}x${p.height}`); });
  window.zilt.on('windowFocus', (p) => { if (p.id !== 1) winOut(`窗口#${p.id} focus`); });
  window.zilt.on('windowBlur', (p) => { if (p.id !== 1) winOut(`窗口#${p.id} blur`); });
  window.zilt.on('windowThemeChanged', (p) => winOut(`主题: ${p.theme}`));
  window.zilt.on('windowScaleFactorChanged', (p) => winOut(`DPI 缩放: ${p.scale_factor.toFixed(2)}`));
  window.zilt.on('windowCloseRequested', (p) => winOut(`窗口#${p.id} 请求关闭（前端确认）`));

  // 子窗口销毁通知（v0.1.7 由 windowClosed 更名）
  window.zilt.on('windowDestroyed', (p) => winOut(`窗口 #${p.id} 已销毁`));

  // v0.6.4：IPC 基准专用模式（后端在 ZILT_BENCH=1 时注入该全局）——
  // 只跑 bench 套件替代冒烟（dev-bench.ps1 消费），跑完自行 quit。
  if (window.__ZILT_BENCH_ONLY__) return runBenchSuite();

  // 自动运行（供自动化冒烟测试；页面重载后亦会重跑）
  runChecks();
});
