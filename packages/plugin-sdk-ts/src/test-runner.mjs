import { spawn } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { createInterface } from 'node:readline';
import { isAbsolute, join, resolve } from 'node:path';
import { isDeepStrictEqual } from 'node:util';
import { fileURLToPath } from 'node:url';

const enc = new TextEncoder();

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v);
}

/** 子集匹配：普通对象按键递归子集匹配，其余值深比较相等。 */
export function matchesExpect(expected, actual) {
  if (isPlainObject(expected)) {
    if (!isPlainObject(actual)) return false;
    for (const [k, v] of Object.entries(expected)) {
      if (!(k in actual) || !matchesExpect(v, actual[k])) return false;
    }
    return true;
  }
  return isDeepStrictEqual(expected, actual);
}

/** 解析 `zilt-plugin.test.json` 文本或对象（兼容 Zig `zilt plugin test` 的字段并扩展 `expect` 子集断言）。 */
export function parseTestSpec(input) {
  const root = typeof input === 'string' ? JSON.parse(input) : input;
  if (!isPlainObject(root) || !Array.isArray(root.calls)) {
    throw new TypeError('zilt-plugin.test.json must be an object with a calls array');
  }
  return root.calls.map((c, i) => {
    if (!isPlainObject(c) || typeof c.name !== 'string' || !c.name) {
      throw new TypeError(`calls[${i}] requires non-empty string name`);
    }
    let expectText = c.expectText ?? c.expect_text;
    // 与 Zig `parseTestCalls` 对齐的 `{ "expect": { "text": ... } }` 仅单键时生效；多键 `expect` 走子集断言。
    if (expectText === undefined && isPlainObject(c.expect) && Object.keys(c.expect).length === 1 && typeof c.expect.text === 'string') {
      expectText = c.expect.text;
    }
    const expectError = c.expectError ?? c.expect_error;
    return {
      name: c.name,
      arguments: c.arguments === undefined ? {} : c.arguments,
      expectText: typeof expectText === 'string' ? expectText : undefined,
      expectError: typeof expectError === 'string' ? expectError : undefined,
      expect: c.expect,
      timeoutMs: Number.isInteger(c.timeoutMs) && c.timeoutMs > 0 ? c.timeoutMs : undefined,
    };
  });
}

function base64Of(v) {
  const buf = v instanceof Uint8Array ? v : enc.encode(String(v ?? ''));
  return Buffer.from(buf).toString('base64');
}

/**
 * 内置内存 mock 宿主：处理 `zilt/fs` / `zilt/http` / `zilt/settings` 反向请求。
 * - `fs` 可传自定义处理函数 `{ read, write, list, stat }`；否则用 `files`（`{"scope:path": "内容"}`）内存文件表；
 * - `http` 可传函数 `(params) => ({status, body})` 或路由表 `routes: { [url]: {status, body} }`；
 * - `settings` 为初始键值对象（内存读写）；
 * - 未显式配置对应能力时返回错误（不静默返回空成功）。
 */
export function createMockHost(spec = {}) {
  const files = new Map(Object.entries(spec.files || {}));
  const settingsStore = { ...(spec.settings || {}) };
  const fsHandlers = isPlainObject(spec.fs) ? spec.fs : {};
  const httpHandler = typeof spec.http === 'function' ? spec.http : null;
  const httpRoutes = spec.httpRoutes || (isPlainObject(spec.http) ? spec.http.routes : null) || {};

  const keyOf = (p) => `${p.scope}:${p.path}`;

  async function handle(method, params = {}) {
    try {
      if (method === 'zilt/fs') {
        const op = params.op;
        if (typeof fsHandlers[op] === 'function') {
          const out = await fsHandlers[op](params);
          return { ok: true, result: out };
        }
        const k = keyOf(params);
        if (op === 'read') {
          if (!files.has(k)) return { ok: false, message: 'NotFound' };
          const raw = files.get(k);
          const bytes = raw instanceof Uint8Array ? raw : enc.encode(String(raw));
          const slice = bytes.subarray(params.offset || 0, params.len !== undefined ? (params.offset || 0) + params.len : undefined);
          return { ok: true, result: { data_b64: base64Of(slice), len: slice.byteLength } };
        }
        if (op === 'write') {
          const bytes = Buffer.from(params.data_b64 || '', 'base64');
          if (params.append && files.has(k)) {
            const prev = files.get(k);
            const prevBytes = prev instanceof Uint8Array ? prev : enc.encode(String(prev));
            files.set(k, new Uint8Array(Buffer.concat([prevBytes, bytes])));
          } else {
            files.set(k, new Uint8Array(bytes));
          }
          return { ok: true, result: { written: bytes.byteLength } };
        }
        if (op === 'list' || op === 'stat') return { ok: false, message: 'IoFailed' };
        return { ok: false, message: 'UnknownOp' };
      }
      if (method === 'zilt/http') {
        if (httpHandler) return { ok: true, result: await httpHandler(params) };
        const route = httpRoutes[params.url];
        if (!route) return { ok: false, message: 'Blocked' };
        const r = typeof route === 'function' ? await route(params) : route;
        return { ok: true, result: { status: r.status ?? 200, body_b64: base64Of(r.body ?? ''), len: enc.encode(String(r.body ?? '')).byteLength } };
      }
      if (method === 'zilt/settings') {
        if (typeof spec.settingsHandler === 'function') {
          return { ok: true, result: await spec.settingsHandler(params) };
        }
        if (params.action === 'get') {
          if (!(params.key in settingsStore)) return { ok: false, message: 'UnknownSettingKey' };
          return { ok: true, result: { value: settingsStore[params.key] } };
        }
        if (params.action === 'set') {
          settingsStore[params.key] = params.value;
          return { ok: true, result: { value: settingsStore[params.key] } };
        }
        if (params.action === 'all') return { ok: true, result: { values: { ...settingsStore } } };
        return { ok: false, message: 'BadRequest' };
      }
      return { ok: false, message: `UnsupportedMockMethod:${method}` };
    } catch (err) {
      return { ok: false, message: err?.message || String(err) };
    }
  }

  return { handle, _files: files, _settings: settingsStore };
}

function resolveEntryRel(manifest, platform = process.platform) {
  const key = platform === 'win32' ? 'windows' : platform === 'darwin' ? 'macos' : 'linux';
  return manifest?.entry?.[key] || manifest?.entry?.linux || manifest?.entry?.windows || manifest?.entry?.macos || null;
}

function extractToolText(resp) {
  const content = resp?.result?.content;
  if (!Array.isArray(content) || !content[0] || typeof content[0].text !== 'string') return '';
  return content[0].text;
}

function extractErrorMessage(resp) {
  if (resp?.error && typeof resp.error.message === 'string') return resp.error.message;
  return '';
}

function evaluateCall(call, resp) {
  const errMsg = extractErrorMessage(resp);
  if (call.expectError !== undefined) {
    if (!errMsg) return { ok: false, detail: '预期错误但响应没有 error 字段' };
    if (errMsg !== call.expectError) return { ok: false, detail: `错误消息不匹配：got ${JSON.stringify(errMsg)}, want ${JSON.stringify(call.expectError)}` };
    return { ok: true };
  }
  if (errMsg) return { ok: false, detail: `调用失败：${errMsg}` };
  const text = extractToolText(resp);
  if (call.expectText !== undefined) {
    if (text !== call.expectText) return { ok: false, detail: `text 不匹配：got ${JSON.stringify(text)}, want ${JSON.stringify(call.expectText)}` };
    return { ok: true };
  }
  if (call.expect !== undefined && !(isPlainObject(call.expect) && Object.keys(call.expect).length === 1 && 'text' in call.expect)) {
    let actual = text;
    try { actual = JSON.parse(text); } catch { /* 纯文本直接比对 */ }
    if (!matchesExpect(call.expect, actual)) {
      return { ok: false, detail: `expect 子集不匹配：actual ${JSON.stringify(actual)}` };
    }
  }
  return { ok: true };
}

/** 子进程模式：启动真实插件入口，stdio 桥接 mockHost 反向请求。 */
async function createSubprocessSession({ dir, manifest, entryPath, mockHost, timeoutMs }) {
  const rel = resolveEntryRel(manifest);
  const command = entryPath || (rel ? resolve(dir, rel) : null);
  if (!command) throw new Error('plugin entry not found (manifest entry missing and options.entry not given)');

  const isScript = command.endsWith('.mjs') || command.endsWith('.js') || command.endsWith('.cjs');
  const child = spawn(isScript ? process.execPath : command, isScript ? [command] : [], {
    cwd: dir,
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  let stderrText = '';
  child.stderr.on('data', (d) => { stderrText += d.toString('utf8'); });

  const waiters = new Map();
  const events = [];
  const writeRpc = (obj) => child.stdin.write(JSON.stringify(obj) + '\n');

  const rl = createInterface({ input: child.stdout, crlfDelay: Infinity });
  rl.on('line', (line) => {
    const t = line.trim();
    if (!t) return;
    let msg;
    try { msg = JSON.parse(t); } catch { return; }
    if (msg.id !== undefined && msg.method === undefined) {
      const w = waiters.get(msg.id);
      if (w) {
        waiters.delete(msg.id);
        clearTimeout(w.timer);
        w.resolve(msg);
      }
      return;
    }
    if (typeof msg.method === 'string' && msg.method.startsWith('zilt/') && msg.id !== undefined) {
      mockHost.handle(msg.method, msg.params || {}).then((res) => {
        if (res.ok) writeRpc({ jsonrpc: '2.0', id: msg.id, result: res.result });
        else writeRpc({ jsonrpc: '2.0', id: msg.id, error: { code: -32010, message: res.message || 'HostError' } });
      });
      return;
    }
    if (msg.method === 'zilt/plugin-event') events.push(msg.params);
  });

  child.on('exit', (code) => {
    for (const [, w] of waiters) {
      clearTimeout(w.timer);
      w.reject(new Error(`plugin exited early (code=${code}): ${stderrText.trim()}`));
    }
    waiters.clear();
  });

  let seq = 0;
  function request(method, params, perCallTimeout) {
    const id = ++seq;
    const ms = perCallTimeout || timeoutMs;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        waiters.delete(id);
        reject(new Error(`timeout after ${ms}ms waiting ${method}: ${stderrText.trim()}`));
      }, ms);
      waiters.set(id, { resolve, reject, timer });
      writeRpc({ jsonrpc: '2.0', id, method, params });
    });
  }

  try {
    await request('initialize', { protocolVersion: '2024-11-05', capabilities: {}, clientInfo: { name: 'zilt-plugin-sdk-test', version: '1.0.0' } });
    writeRpc({ jsonrpc: '2.0', method: 'notifications/initialized' });
    const list = await request('tools/list', {});
    return {
      events,
      tools: list?.result?.tools || [],
      callTool: (name, args, perCallTimeout) => request('tools/call', { name, arguments: args }, perCallTimeout),
      close: () => new Promise((done) => {
        if (child.exitCode !== null) return done();
        child.once('exit', () => done());
        try { child.stdin.end(); } catch { /* ignore */ }
        setTimeout(() => { try { child.kill(); } catch { /* ignore */ } done(); }, 1500).unref();
      }),
    };
  } catch (err) {
    try { child.kill(); } catch { /* ignore */ }
    throw err;
  }
}

/**
 * 运行 `zilt-plugin.test.json`。
 * @param {string | object} target 插件目录（读 `<dir>/zilt-plugin.test.json`）或测试规范对象 `{calls:[...]}`。
 * @param {object} options
 *   - `mockHost`：`createMockHost({...})` 返回值或同形 `{ handle }` 对象
 *   - `mock`：`createMockHost` 的 spec 简写（未给 `mockHost` 时生效）
 *   - `entry`：覆盖入口脚本/二进制路径
 *   - `dir`：target 为规范对象时指定工作目录
 *   - `timeoutMs`：单次 RPC 超时（默认 10000ms）
 */
export async function runPluginTests(target, options = {}) {
  let dir = options.dir || process.cwd();
  let specObj = target;
  let manifest = options.manifest || null;
  if (typeof target === 'string') {
    dir = resolve(target);
    const testPath = join(dir, 'zilt-plugin.test.json');
    if (!existsSync(testPath)) throw new Error(`missing test file: ${testPath}`);
    specObj = JSON.parse(readFileSync(testPath, 'utf8'));
  }
  const manifestPath = join(dir, 'zilt-plugin.json');
  if (!manifest && existsSync(manifestPath)) manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
  const calls = parseTestSpec(specObj);
  const mockHost = options.mockHost || createMockHost(options.mock || {});

  let entryAbs = options.entry ? (isAbsolute(options.entry) ? options.entry : resolve(dir, options.entry)) : null;
  if (!entryAbs && manifest) {
    const rel = resolveEntryRel(manifest);
    if (rel) entryAbs = resolve(dir, rel);
  }

  const session = await createSubprocessSession({
    dir,
    manifest,
    entryPath: entryAbs,
    mockHost,
    timeoutMs: options.timeoutMs || 10_000,
  });

  const failures = [];
  const results = [];
  let passed = 0;
  let failed = 0;

  try {
    // 与宿主装载校验一致：tools/list 返回的名字必须在 manifest provides.commands 中
    if (manifest?.provides?.commands) {
      const allowed = new Set(manifest.provides.commands.map((c) => (typeof c === 'string' ? c : c?.name)));
      for (const t of session.tools) {
        if (!allowed.has(t.name)) throw new Error(`tools/list returned undeclared command '${t.name}'`);
      }
    }
    for (const call of calls) {
      try {
        const resp = await session.callTool(call.name, call.arguments, call.timeoutMs);
        const verdict = evaluateCall(call, resp);
        if (verdict.ok) {
          passed += 1;
          results.push({ name: call.name, ok: true });
          if (!options.quiet) console.log(`[ok]   ${call.name}`);
        } else {
          failed += 1;
          results.push({ name: call.name, ok: false, detail: verdict.detail });
          if (!options.quiet) console.log(`[fail] ${call.name}: ${verdict.detail}`);
        }
      } catch (err) {
        failed += 1;
        const detail = err?.message || String(err);
        results.push({ name: call.name, ok: false, detail });
        if (!options.quiet) console.log(`[fail] ${call.name}: ${detail}`);
      }
    }
  } finally {
    await session.close();
  }

  return { passed, failed, results, events: session.events, failures };
}
