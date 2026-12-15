/* 子窗口脚本：验证命令命名空间全局共享、事件按窗口路由。 */
const out = (t) => { const el = document.getElementById('out'); if (el) el.textContent = t; };

window.addEventListener('DOMContentLoaded', () => {
  // 只在子窗口处理命令（主窗口也会收到广播事件如 windowDestroyed）
  window.zilt.on('tick', (p) => out(`收到 tick #${p.n}（本窗口）`));
  window.zilt.on('windowCloseRequested', () => {
    out('收到 windowCloseRequested -> 关闭');
    window.zilt.invoke('windowControlDemo', { action: 'close' });
  });
  window.zilt.on('windowThemeChanged', (p) => out(`主题: ${p.theme}`));
  window.zilt.on('windowScaleFactorChanged', (p) => out(`缩放: ${p.scale_factor.toFixed(2)}`));
  // visible:false 创建的演示窗口：加载完成后自行显示
  if (location.search.includes('autoshow=1')) {
    window.zilt.invoke('windowControlDemo', { action: 'show' });
  }
});

async function greetHere() {
  try {
    const g = await window.zilt.invoke('greet', { name: '子窗口' });
    out(g.message);
  } catch (e) {
    out('错误: ' + e);
  }
}

// v0.11.4：多 webview 细粒度冒烟探针（只在 ?wvprobe=<token> 的探针窗口启用）。
// 主窗口通过 BroadcastChannel 请求本窗口上下文执行 list/eval/reparent，
// 断言 reparent 后子 webview 归属与事件路由确实跟随到目标窗口。
(() => {
  const sp = new URLSearchParams(location.search);
  const flag = sp.get('wvprobe');
  const probe = sp.get('probe');
  if (!flag || !probe) return;
  const bc = new BroadcastChannel('zilt-smoke-wv');
  bc.onmessage = async (ev) => {
    const m = ev.data || {};
    if (m.probe !== probe) return;
    const reply = (obj) => bc.postMessage(Object.assign({ probe, op: 'result', req: m.req }, obj));
    try {
      if (m.op === 'hello') {
        const st = await window.zilt.window.state();
        bc.postMessage({ probe, op: 'ready', win: st && st.id });
      } else if (m.op === 'list') {
        reply({ list: await window.zilt.webviews.list() });
      } else if (m.op === 'eval') {
        const value = await window.zilt.webviews.eval(m.childId, m.script);
        reply({ value });
      } else if (m.op === 'reparent') {
        const ok = await window.zilt.webviews.reparent(m.childId, m.windowId);
        reply({ ok });
      } else if (m.op === 'remove') {
        const ok = await window.zilt.webviews.remove(m.childId);
        reply({ ok });
      }
    } catch (e) {
      reply({ error: String((e && e.message) || e) });
    }
  };
  bc.postMessage({ probe, op: 'alive' });
})();
