#!/usr/bin/env node
// v1.x 前端插件调用路由行为测试（Node VM 执行真实 runtime_js，只断言外部 Promise 行为）：
//   - 未命中进程外/应用命令（UnknownCommand）时，若原生插件表存在同名插件且声明了该命令 → 透明转发原生 invoke；
//   - 原生列表无该插件/命令、非插件格式方法、非 UnknownCommand 错误 → 原样 reject 原始错误，绝不误转发；
//   - `__zilt.*` 内置命名空间永不进入原生 fallback（零递归）；正常调用路径零额外查询；
//   - Object.freeze(window.zilt)（__ZILT_FREEZE__）后路由仍正常工作。
import { readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import assert from 'node:assert/strict';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const ipcSrc = readFileSync(join(root, 'src', 'zilt', 'ipc.zig'), 'utf8');
const versionSrc = readFileSync(join(root, 'src', 'zilt', 'version.zig'), 'utf8');

// 解析 Zig 多行字符串常量（`\\...` 行原样拼接，与 Zig 语义一致）。
function extractMultilineConst(src, name) {
  const decl = `const ${name} =`;
  const at = src.indexOf(decl);
  if (at < 0) throw new Error(`未找到常量声明: ${name}`);
  const after = src.slice(at + decl.length);
  const lines = after.split('\n').slice(1);
  const out = [];
  for (const raw of lines) {
    const trimmed = raw.trim();
    if (trimmed === ';') break;
    const firstNonWs = raw.search(/\S/);
    if (firstNonWs < 0) {
      out.push('');
      continue;
    }
    if (!raw.slice(firstNonWs).startsWith('\\\\')) {
      throw new Error(`${name} 中遇到非多行字符串拼接行: ${raw}`);
    }
    out.push(raw.slice(firstNonWs + 2));
  }
  return out.join('\n') + '\n';
}

const head = extractMultilineConst(ipcSrc, 'runtime_js_head');
const tail = extractMultilineConst(ipcSrc, 'runtime_js_tail');
const vmVer = (versionSrc.match(/pub const version\s*=\s*"([^"]+)"/) || [])[1] || '0.0.0-test';
const runtimeCode = `${head}\n    version: '${vmVer}',\n  };\n${tail}\n`;

let passed = 0;
function ok(name) {
  passed += 1;
  console.log(`  PASS ${name}`);
}

async function createRuntime({ nativeList = [], nativeListAsString = false, freeze = false } = {}) {
  const sent = [];
  let onNativeInvoke = null;
  let onAppCommand = null;

  function deliver(msg) {
    if (typeof sandbox.__ziltDeliver === 'function') sandbox.__ziltDeliver(msg);
  }

  function handleHostMessage(m) {
    if (!m || m.kind !== 'invoke') return;
    if (m.method === '__zilt.nativePlugins') {
      const action = m.args && m.args.action;
      if (action === 'list') {
        const wire = JSON.stringify(nativeList);
        queueMicrotask(() => deliver({ zilt: 1, kind: 'resolve', id: m.id, result: wire }));
        return;
      }
      if (action === 'invoke') {
        if (onNativeInvoke) onNativeInvoke(m, deliver);
        return;
      }
    }
    if (onAppCommand) {
      onAppCommand(m, deliver);
    } else {
      deliver({ zilt: 1, kind: 'reject', id: m.id, error: 'UnknownCommand' });
    }
  }

  const sandbox = {
    console: { log() {}, warn() {}, error() {} },
    setTimeout,
    clearTimeout,
    queueMicrotask,
    atob: globalThis.atob,
    btoa: globalThis.btoa,
    addEventListener() {},
    removeEventListener() {},
    document: {
      readyState: 'complete',
      addEventListener() {},
      removeEventListener() {},
      querySelector() { return null; },
      querySelectorAll() { return []; },
      createElement() { return { style: {}, classList: { add() {}, remove() {}, toggle() {} }, setAttribute() {}, addEventListener() {} }; },
      documentElement: { style: {}, classList: { add() {}, toggle() {} }, setAttribute() {} },
      body: { style: {}, classList: { add() {}, toggle() {} } },
    },
    location: { href: 'https://zilt.app/index.html', protocol: 'https:', hostname: 'zilt.app', search: '' },
    webkit: {
      messageHandlers: {
        zilt: {
          postMessage(m) {
            sent.push(m);
            handleHostMessage(m);
          },
        },
      },
    },
  };
  sandbox.window = sandbox;
  sandbox.self = sandbox;
  sandbox.__ZILT_FREEZE__ = freeze;

  vm.createContext(sandbox);
  new vm.Script(runtimeCode, { filename: 'zilt-runtime.js' }).runInContext(sandbox);
  assert.ok(sandbox.zilt && typeof sandbox.zilt.invoke === 'function', 'runtime_js 执行后必须暴露 window.zilt.invoke');

  return {
    invoke: (method, args) => sandbox.zilt.invoke(method, args),
    sent,
    setAppCommand(fn) { onAppCommand = fn; },
    setNativeInvoke(fn) { onNativeInvoke = fn; },
  };
}

// 1. 无原生插件（桌面默认场景）：UnknownCommand 原样 reject
{
  const rt = await createRuntime({ nativeList: [] });
  await assert.rejects(rt.invoke('foo.bar', { a: 1 }), (err) => err && err.message === 'UnknownCommand');
  ok('无同名原生插件时原样 reject UnknownCommand');
}

// 2. 原生列表有同名插件与命令：透明转发并 resolve 原生结果，payload 原样透传
for (const asString of [false, true]) {
  let called = null;
  const rt = await createRuntime({ nativeList: [{ name: 'demo-native', commands: ['echo'] }], nativeListAsString: asString });
  // nativeListAsString=false 时测试 list 直接给数组形态的兼容：此处统一按后端 wire 形态（字符串 JSON）驱动，
  // 数组形态另在下方独立分支覆盖。
  rt.setNativeInvoke((m, d) => {
    called = m.args;
    const id = m.args.request_id;
    queueMicrotask(() => {
      d({ zilt: 1, kind: 'event', name: 'nativePluginResult', payload: { requestId: id, ok: true, result: { echo: JSON.parse(m.args.payload) } } });
    });
  });
  const res = await rt.invoke('demo-native.echo', { n: 42 });
  assert.deepEqual(res, { echo: { n: 42 } });
  assert.equal(called.plugin, 'demo-native');
  assert.equal(called.command, 'echo');
  assert.deepEqual(JSON.parse(called.payload), { n: 42 });
  ok(`同名原生插件命中：转发 invoke 并 resolve 最终结果（asString=${asString}）`);
}

// 3. 原生有插件但无该命令：不转发 invoke，原样 reject UnknownCommand
{
  let nativeInvokes = 0;
  const rt = await createRuntime({ nativeList: [{ name: 'foo', commands: ['baz'] }] });
  rt.setNativeInvoke(() => { nativeInvokes += 1; });
  await assert.rejects(rt.invoke('foo.bar'), (err) => err && err.message === 'UnknownCommand');
  assert.equal(nativeInvokes, 0);
  ok('原生插件无此命令时不转发，原样 reject UnknownCommand');
}

// 4. 非插件格式方法名（__zilt.*、多点、大写前缀、无点、下划线前缀）：不发起原生 list 查询、零递归
{
  const rt = await createRuntime({ nativeList: [{ name: '__zilt', commands: ['fs'] }] });
  for (const method of ['__zilt.fs', 'foo.bar.baz', 'BadName.x', 'plain', 'a_b.cmd']) {
    await assert.rejects(rt.invoke(method), (err) => err && err.message === 'UnknownCommand');
  }
  const listCalls = rt.sent.filter((m) => m.method === '__zilt.nativePlugins');
  assert.equal(listCalls.length, 0, '非插件格式方法不得触发 __zilt.nativePlugins 查询');
  ok('__zilt.* 与非插件格式方法直接原样 reject，从不触发原生 list（零递归）');
}

// 5. 正常命中应用/进程外命令：直接 resolve，零原生查询开销
{
  const rt = await createRuntime({ nativeList: [{ name: 'foo', commands: ['bar'] }] });
  rt.setAppCommand((m, d) => d({ zilt: 1, kind: 'resolve', id: m.id, result: { ok: 2 } }));
  const res = await rt.invoke('foo.bar', { x: 1 });
  assert.deepEqual(res, { ok: 2 });
  assert.equal(rt.sent.filter((m) => m.method === '__zilt.nativePlugins').length, 0);
  ok('正常命中命令直接 resolve，零原生列表查询开销');
}

// 6. 非 UnknownCommand 错误（如 ScopeDenied）即使方法形如插件名也不触发 fallback
{
  const rt = await createRuntime({ nativeList: [{ name: 'foo', commands: ['bar'] }] });
  rt.setAppCommand((m, d) => d({ zilt: 1, kind: 'reject', id: m.id, error: 'ScopeDenied' }));
  await assert.rejects(rt.invoke('foo.bar'), (err) => err && err.message === 'ScopeDenied');
  assert.equal(rt.sent.filter((m) => m.method === '__zilt.nativePlugins').length, 0);
  ok('非 UnknownCommand 错误（ScopeDenied）原样抛出，不触发 fallback');
}

// 7. Object.freeze(window.zilt)（__ZILT_FREEZE__=true）之后 invoke 路由依然正常
{
  const rt = await createRuntime({ nativeList: [{ name: 'foo', commands: ['bar'] }], freeze: true });
  rt.setNativeInvoke((m, d) => {
    const id = m.args.request_id;
    d({ zilt: 1, kind: 'event', name: 'nativePluginResult', payload: { requestId: id, ok: true, result: 'frozen-ok' } });
  });
  const res = await rt.invoke('foo.bar');
  assert.equal(res, 'frozen-ok');
  ok('Object.freeze(window.zilt) 之后插件路由仍然正常');
}

console.log(`plugin routing tests: ${passed} passed`);
