#!/usr/bin/env node
// v0.13.4：热重载状态保留 DOM 桩端到端测试（只用 Node 内建模块）。
// 验证 frontend/dev_state.js 在生产模式惰性、dev 模式重建后恢复
// tab / 滚动 / 焦点 / 输入草稿，以及非法键与超大状态防护。
import { readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const script = readFileSync(join(root, 'frontend', 'dev_state.js'), 'utf8');
const failures = [];
function check(cond, label, detail = '') {
  if (cond) console.log(`  PASS ${label}`);
  else { console.log(`  FAIL ${label}${detail ? ` :: ${detail}` : ''}`); failures.push(label); }
}

function makeElement(opts = {}) {
  return {
    id: opts.id || '',
    name: opts.name || '',
    type: opts.type || '',
    value: opts.value || '',
    scrollTop: opts.scrollTop || 0,
    scrollLeft: opts.scrollLeft || 0,
    dataset: { ...(opts.dataset || {}) },
    attrs: { ...(opts.attrs || {}) },
    classes: new Set(opts.classes || []),
    selectionStart: opts.selectionStart ?? 0,
    selectionEnd: opts.selectionEnd ?? 0,
    getAttribute(k) { return this.attrs[k] ?? null; },
    setAttribute(k, v) { this.attrs[k] = String(v); },
    classList: {
      add(c) { this.owner.classes.add(c); },
      remove(c) { this.owner.classes.delete(c); },
      contains(c) { return this.owner.classes.has(c); },
    },
    focus() { this.doc.activeElement = this; },
    setSelectionRange(a, b) { this.selectionStart = a; this.selectionEnd = b; },
  };
}

function makeDom(search = '', sharedStorage = new Map(), devFlag) {
  const tabs = [
    makeElement({ id: 'tab:one', attrs: { 'data-zilt-tab': 'one' }, classes: ['active'] }),
    makeElement({ id: 'tab:two', attrs: { 'data-zilt-tab': 'two' } }),
  ];
  const main = makeElement({ id: 'main', attrs: { 'data-zilt-scroll': 'main' }, scrollTop: 0 });
  const q = makeElement({ id: 'input.q', name: 'q', value: '' });
  const pw = makeElement({ id: 'input.pw', name: 'pw', type: 'password', value: '' });
  const all = [...tabs, main, q, pw];
  const listeners = [];
  const doc = {
    activeElement: null,
    querySelectorAll(sel) {
      if (sel.includes('data-zilt-tab') || sel.includes('data-tab') || sel.includes('role="tab"')) return tabs;
      if (sel.includes('data-zilt-scroll') || sel.includes('data-scroll-key')) return [main];
      if (sel.includes('input') || sel.includes('textarea') || sel.includes('select')) return [q, pw];
      return [];
    },
    getElementById(id) { return all.find((e) => e.id === id) || null; },
    addEventListener(evt, fn) { listeners.push(evt); },
  };
  for (const el of all) { el.classList.owner = el; el.doc = doc; }
  const storage = {
    getItem(k) { return sharedStorage.has(k) ? sharedStorage.get(k) : null; },
    setItem(k, v) { sharedStorage.set(k, String(v)); },
    removeItem(k) { sharedStorage.delete(k); },
  };
  const win = {
    document: doc,
    localStorage: storage,
    location: { search },
    addEventListener() {},
    __ZILT_DEV_STATE__: devFlag,
  };
  win.window = win;
  runInNewContext(script, { ...win, URLSearchParams }, { filename: 'dev_state.js' });
  return { win, doc, tabs, main, q, pw, storage, listeners };
}

console.log('== Dev hot-reload state (v0.13.4) ==');
{
  const shared = new Map();
  const prod = makeDom('', shared, undefined);
  check(prod.win.__ziltDevState.enabled() === false, '生产模式默认惰性，不激活状态恢复');
  check(shared.size === 0, '生产模式不写入 localStorage');
}
{
  const shared = new Map();
  const first = makeDom('?zilt_dev=1', shared, undefined);
  check(first.win.__ziltDevState.enabled() === true, 'dev 查询参数激活状态保留');
  // 模拟用户切 tab、滚动、编辑草稿与焦点
  first.tabs[0].classes.delete('active');
  first.tabs[1].classes.add('active');
  first.tabs[1].setAttribute('aria-selected', 'true');
  first.main.scrollTop = 240;
  first.q.value = 'draft text';
  first.pw.value = 'secret-pw';
  first.q.focus();
  first.q.setSelectionRange(5, 5);
  check(first.win.__ziltDevState.save() === true, 'dev 模式保存快照');
  const raw = shared.get('zilt.dev.state.v1');
  const parsedState = raw ? JSON.parse(raw) : {};
  check(raw && parsedState.version === 1 && parsedState.activeTab === 'tab:two',
    '快照含 version / activeTab');
  check(parsedState.drafts.some((d) => d.key === 'input.q') &&
    !parsedState.drafts.some((d) => d.key === 'input.pw') && !raw.includes('secret-pw'),
    '审计修复：密码字段不写入热重载草稿快照');

  // 模拟 zig build dev 重建后页面重新加载
  const second = makeDom('', shared, undefined);
  check(second.win.__ziltDevState.enabled() === true, '已有快照自动延续 dev 模式');
  check(second.tabs[1].classes.has('active') && !second.tabs[0].classes.has('active'),
    '重建后恢复激活 tab');
  check(second.main.scrollTop === 240, '重建后恢复滚动位置');
  check(second.q.value === 'draft text', '重建后恢复输入草稿');
  check(second.pw.value === '', '密码字段不被恢复（不落快照）');
  check(second.doc.activeElement === second.q && second.q.selectionStart === 5,
    '重建后恢复焦点与光标位置');
  second.win.__ziltDevState.clear();
  check(shared.size === 0, 'clear 清除快照');
}
{
  const shared = new Map();
  const dom = makeDom('', shared, true);
  dom.q.value = 'x'.repeat(70000);
  check(dom.win.__ziltDevState.save() === true && dom.win.__ziltDevState.snapshot().drafts.length === 0,
    '超大草稿按单值上限 4096 拒绝收录，不撑爆快照');
  check(dom.win.__ziltDevState.restore({ version: 99 }) === false, '拒绝未知版本快照');
  const state = dom.win.__ziltDevState.snapshot();
  check(state.version === 1 && Array.isArray(state.drafts) && Array.isArray(state.scroll),
    'snapshot 输出稳定 schema');
}

console.log('');
if (failures.length === 0) { console.log('dev-state: all passed'); process.exit(0); }
console.log(`dev-state: ${failures.length} failure(s)`);
process.exit(1);
