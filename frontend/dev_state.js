// v0.13.4：热重载状态保留（dev 重建后恢复 tab / 滚动 / 焦点 / 输入草稿）。
// 默认惰性：仅在 dev 模式（?zilt_dev=1 / window.__ZILT_DEV_STATE__ / 已存快照）激活；
// 不在 window.zilt 上新增任何 1.0 冻结面成员，仅暴露 window.__ziltDevState 调试 API。
(function () {
  'use strict';
  const KEY = 'zilt.dev.state.v1';
  const VERSION = 1;
  const MAX_BYTES = 64 * 1024;
  const MAX_ENTRIES = 100;
  const MAX_VALUE = 4096;
  const VALID_KEY = /^[A-Za-z0-9_.:#-]{1,128}$/;
  const doc = typeof document !== 'undefined' ? document : null;
  if (!doc) return;

  function storage() {
    try { return typeof localStorage !== 'undefined' ? localStorage : null; } catch { return null; }
  }
  function enabled() {
    if (window.__ZILT_DEV_STATE__ === true) return true;
    try {
      if (new URLSearchParams(window.location.search).get('zilt_dev') === '1') return true;
      const raw = storage()?.getItem(KEY);
      if (raw) return JSON.parse(raw).enabled === true;
    } catch {}
    return false;
  }

  function keyOf(el) {
    if (!el || !VALID_KEY.test(el.id || '')) return null;
    return el.id;
  }
  // 密码字段不持久化（save/restore 共用同一判断）
  function isPasswordField(el) {
    return String(el?.type || '').toLowerCase() === 'password';
  }
  function entries(map, limit) {
    const out = [];
    for (const [key, value] of map) {
      if (!VALID_KEY.test(key) || typeof value !== 'string' || value.length > MAX_VALUE) continue;
      out.push({ key, value });
      if (out.length >= limit) break;
    }
    return out;
  }
  function toMap(list, limit) {
    const map = new Map();
    for (const item of list || []) {
      if (!item || !VALID_KEY.test(item.key) || typeof item.value !== 'string') continue;
      if (map.size >= limit) break;
      map.set(item.key, item.value);
    }
    return map;
  }

  function snapshot() {
    const tabs = doc.querySelectorAll('[data-zilt-tab], [data-tab], [role="tab"]');
    let activeTab = '';
    for (const tab of tabs) {
      if (tab.getAttribute('aria-selected') === 'true' || tab.classList.contains('active') || tab.dataset.active === '1') {
        activeTab = keyOf(tab) || tab.getAttribute('data-zilt-tab') || tab.getAttribute('data-tab') || '';
        break;
      }
    }
    const scroll = new Map();
    for (const el of doc.querySelectorAll('[data-zilt-scroll], [data-scroll-key]')) {
      const k = el.getAttribute('data-zilt-scroll') || el.getAttribute('data-scroll-key') || keyOf(el);
      if (VALID_KEY.test(k || '')) scroll.set(k, String(Math.round(el.scrollTop || 0)) + ',' + String(Math.round(el.scrollLeft || 0)));
    }
    const drafts = new Map();
    for (const el of doc.querySelectorAll('input, textarea, select')) {
      if (isPasswordField(el)) continue; // 不持久化密码字段
      const k = keyOf(el) || el.getAttribute('name');
      if (VALID_KEY.test(k || '')) drafts.set(k, String(el.value ?? ''));
    }
    const active = doc.activeElement;
    const focus = keyOf(active);
    let selection = null;
    if (active && typeof active.selectionStart === 'number' && typeof active.selectionEnd === 'number') {
      selection = { start: active.selectionStart, end: active.selectionEnd };
    }
    return {
      version: VERSION,
      enabled: true,
      activeTab,
      scroll: entries(scroll, MAX_ENTRIES),
      focus,
      selection,
      drafts: entries(drafts, MAX_ENTRIES),
    };
  }

  function restore(state) {
    if (!state || state.version !== VERSION) return false;
    const tabs = doc.querySelectorAll('[data-zilt-tab], [data-tab], [role="tab"]');
    for (const tab of tabs) {
      const k = keyOf(tab) || tab.getAttribute('data-zilt-tab') || tab.getAttribute('data-tab') || '';
      if (k && state.activeTab && k === state.activeTab) {
        tab.classList.add('active');
        tab.setAttribute('aria-selected', 'true');
        tab.dataset.active = '1';
      } else {
        tab.classList.remove('active');
        tab.setAttribute('aria-selected', 'false');
        delete tab.dataset.active;
      }
    }
    const scroll = toMap(state.scroll, MAX_ENTRIES);
    for (const el of doc.querySelectorAll('[data-zilt-scroll], [data-scroll-key]')) {
      const k = el.getAttribute('data-zilt-scroll') || el.getAttribute('data-scroll-key') || keyOf(el);
      const raw = scroll.get(k);
      if (!raw) continue;
      const parts = raw.split(',');
      el.scrollTop = Number(parts[0]) || 0;
      el.scrollLeft = Number(parts[1]) || 0;
    }
    const drafts = toMap(state.drafts, MAX_ENTRIES);
    for (const el of doc.querySelectorAll('input, textarea, select')) {
      if (isPasswordField(el)) continue;
      const k = keyOf(el) || el.getAttribute('name');
      if (drafts.has(k)) el.value = drafts.get(k);
    }
    if (state.focus) {
      const target = doc.getElementById(state.focus);
      if (target && typeof target.focus === 'function') {
        target.focus();
        if (state.selection && typeof target.setSelectionRange === 'function') {
          try { target.setSelectionRange(state.selection.start, state.selection.end); } catch {}
        }
      }
    }
    return true;
  }

  function save() {
    const s = storage();
    if (!s) return false;
    try {
      const text = JSON.stringify(snapshot());
      if (text.length > MAX_BYTES) return false;
      s.setItem(KEY, text);
      return true;
    } catch { return false; }
  }
  function load() {
    const s = storage();
    if (!s) return null;
    try {
      const raw = s.getItem(KEY);
      if (!raw || raw.length > MAX_BYTES) return null;
      const parsed = JSON.parse(raw);
      return parsed && parsed.version === VERSION ? parsed : null;
    } catch { return null; }
  }
  function clear() { try { storage()?.removeItem(KEY); } catch {} }

  const api = { snapshot, restore, save, load, clear, enabled, KEY, VERSION };
  Object.defineProperty(window, '__ziltDevState', { value: api, configurable: true });

  if (!enabled()) return;
  let timer = null;
  const schedule = () => {
    if (timer) clearTimeout(timer);
    timer = setTimeout(() => { timer = null; save(); }, 150);
  };
  for (const evt of ['input', 'change', 'scroll', 'focusin', 'click']) {
    doc.addEventListener(evt, schedule, true);
  }
  window.addEventListener('beforeunload', save);
  // 页面加载后恢复上一轮 dev 状态；restore 本身会触发 focusin/scroll，短暂停用调度避免回写抖动。
  let restoring = true;
  const prevSave = save;
  api.save = () => restoring ? false : prevSave();
  restore(load());
  restoring = false;
  api.save = prevSave;
})();
