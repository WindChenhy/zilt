#!/usr/bin/env node
// v0.8.4 跨平台插件 v2 E2E（只用 Node 内建模块；Windows/macOS/Linux 通用）。
//
// 覆盖：脚手架（--with-settings --with-menu）→ check → publish --out → registry v2
// 断言 → search/info → 安装/verify → 篡改/重复版本/min_zilt 负例 → headless 设置
// 持久化与反向 zilt/settings 回环。
//
// 用法：node scripts/plugin-v2-e2e.mjs [--zilt <path>] [--app <path>]
import { spawn, spawnSync } from 'node:child_process';
import { createServer } from 'node:net';
import { closeSync, existsSync, mkdirSync, mkdtempSync, openSync, readFileSync, rmSync, writeFileSync, appendFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const isWindows = process.platform === 'win32';
const exeSuffix = isWindows ? '.exe' : '';
// headless 应用的 stderr 留档：CI 失败时能直接看到插件装载/握手/超时原因。
const appLogPath = join(repoRoot, 'plugin-v2-e2e-app.log');

function argValue(name) {
  const index = process.argv.indexOf(name);
  if (index >= 0 && index + 1 < process.argv.length) return resolve(process.argv[index + 1]);
  const prefix = `${name}=`;
  const hit = process.argv.find((value) => value.startsWith(prefix));
  return hit ? resolve(hit.slice(prefix.length)) : null;
}

const zilt = argValue('--zilt') || join(repoRoot, 'zig-out', 'bin', `zilt${exeSuffix}`);
const app = argValue('--app') || join(repoRoot, 'zig-out', 'bin', `zilt-app${exeSuffix}`);

const failures = [];
function check(cond, label, detail = '') {
  if (cond) {
    console.log(`  PASS ${label}`);
  } else {
    console.log(`  FAIL ${label}${detail ? ` :: ${detail}` : ''}`);
    failures.push(label);
  }
}

function run(command, args, options = {}) {
  const result = spawnSync(command, args, {
    cwd: options.cwd,
    encoding: 'utf8',
    env: { ...process.env, ...(options.env || {}) },
  });
  return {
    code: result.status ?? 1,
    stdout: result.stdout || '',
    stderr: result.stderr || (result.error ? String(result.error.message || result.error) : ''),
    text: `${result.stdout || ''}${result.stderr || (result.error ? String(result.error.message || result.error) : '')}`,
  };
}

function ziltRun(args, options = {}) {
  return run(zilt, args, options);
}

function git(args, cwd) {
  return run('git', args, { cwd });
}

function gitInit(dir) {
  let r = git(['init', '-q'], dir);
  if (r.code !== 0) throw new Error(`git init failed: ${r.text}`);
  r = git(['add', '-A'], dir);
  if (r.code !== 0) throw new Error(`git add failed: ${r.text}`);
  r = git(['-c', 'user.email=ci@zilt', '-c', 'user.name=ci', 'commit', '-qm', 'v1'], dir);
  if (r.code !== 0) throw new Error(`git commit failed: ${r.text}`);
  r = git(['remote', 'add', 'origin', 'https://example.com/plugin-v2-e2e.git'], dir);
  if (r.code !== 0) throw new Error(`git remote failed: ${r.text}`);
}

function freePort() {
  return new Promise((resolvePort, reject) => {
    const server = createServer();
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const address = server.address();
      const port = typeof address === 'object' && address ? address.port : 0;
      server.close(() => resolvePort(port));
    });
  });
}

function appDataPath(base) {
  if (isWindows) return join(base, 'appdata', 'app.zilt.desktop');
  if (process.platform === 'darwin') return join(base, 'home', 'Library', 'Application Support', 'app.zilt.desktop');
  return join(base, 'data', 'app.zilt.desktop');
}

async function httpJson(url, body, timeoutMs = 15000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetch(url, {
      method: body === undefined ? 'GET' : 'POST',
      headers: body === undefined ? undefined : { 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: controller.signal,
    });
    const text = await response.text();
    return { status: response.status, text };
  } finally {
    clearTimeout(timer);
  }
}

async function waitHealth(port) {
  for (let attempt = 0; attempt < 120; attempt += 1) {
    try {
      const response = await httpJson(`http://127.0.0.1:${port}/zilt/health`, undefined, 1000);
      if (response.status === 200 && response.text.trim() === 'ok') return true;
    } catch {}
    await new Promise((r) => setTimeout(r, 300));
  }
  return false;
}

async function startApp(env) {
  const port = await freePort();
  const errFd = openSync(appLogPath, 'a');
  const child = spawn(app, [], {
    cwd: repoRoot,
    env: { ...process.env, ...env, ZILT_HEADLESS: '1', ZILT_HEADLESS_PORT: String(port) },
    stdio: ['ignore', 'ignore', errFd],
  });
  closeSync(errFd);
  const ready = await waitHealth(port);
  if (!ready) {
    try { child.kill(); } catch {}
    throw new Error(`zilt-app headless did not become healthy on port ${port}\n${appLogTail()}`);
  }
  return { child, port };
}

function appLogTail(lines = 40) {
  try {
    const text = readFileSync(appLogPath, 'utf8');
    return text.split(/\r?\n/).filter((line) => line.trim() !== '').slice(-lines).join('\n');
  } catch {
    return '(no app log)';
  }
}

async function stopApp(handle) {
  if (!handle) return;
  try { handle.child.kill(); } catch {}
  await new Promise((r) => setTimeout(r, 300));
}

async function pluginSettingsE2E(base) {
  console.log('== headless settings E2E ==');
  const env = isWindows
    ? { LOCALAPPDATA: join(base, 'appdata') }
    : process.platform === 'darwin'
      ? { HOME: join(base, 'home') }
      : { XDG_DATA_HOME: join(base, 'data'), HOME: join(base, 'home') };
  if (isWindows) mkdirSync(join(base, 'appdata'), { recursive: true });
  if (process.platform === 'darwin') mkdirSync(join(base, 'home'), { recursive: true });
  if (!isWindows && process.platform !== 'darwin') {
    mkdirSync(join(base, 'data'), { recursive: true });
    mkdirSync(join(base, 'home'), { recursive: true });
  }
  const appData = appDataPath(base);
  const settingsFile = join(appData, 'plugins', 'demo', 'settings.json');
  rmSync(settingsFile, { force: true });

  let handle = null;
  try {
    handle = await startApp(env);
    const ipc = (body) => httpJson(`http://127.0.0.1:${handle.port}/zilt/ipc`, body);
    const builtin = (action, extra = {}) => ipc({ method: '__zilt.plugins', args: { action, name: 'demo', ...extra } });

    // 先确认插件进程能启动并回包：后续 settingsAll 首次调用后才暴露启动/握手问题，
    // 会让失败点看起来像反向 RPC 挂起（macOS headless 排查用）。
    const echo = await ipc({ method: 'demo.echo', args: { msg: 'v2' } });
    check(echo.status === 200 && echo.text.includes('v2'), '插件命令回环（demo.echo）', echo.text.slice(0, 160));

    const read = await builtin('settings');
    check(read.status === 200, 'settings 读取成功', read.text.slice(0, 160));
    const doc = JSON.parse(read.text);
    check(doc.schema?.properties?.greeting?.default === 'hello', 'schema 默认值存在');
    check(doc.values?.greeting === 'hello' && doc.values?.count === 3 && doc.values?.enabled === true &&
      Array.isArray(doc.values?.tags) && doc.values?.mode === 'safe' && doc.values?.nickname === null,
      'values 合并默认值', JSON.stringify(doc.values));
    check(!existsSync(settingsFile), '只读默认值不落盘');

    const set = await builtin('setSetting', { key: 'count', value: '7' });
    check(set.status === 200 && set.text.trim() === '7', 'setSetting 返回写入值', set.text);
    check(existsSync(settingsFile), 'settings.json 已落盘');
    const persisted = readFileSync(settingsFile, 'utf8');
    check(/"count":\s*7/.test(persisted), 'settings.json 记录 count=7');

    const unknown = await builtin('setSetting', { key: 'nope', value: '1' });
    check(unknown.status >= 400 && unknown.text.includes('UnknownSettingKey'), '未知键拒绝', unknown.text);
    const wrongType = await builtin('setSetting', { key: 'count', value: '"bad"' });
    check(wrongType.status >= 400 && wrongType.text.includes('InvalidSettingValue'), '类型错误拒绝', wrongType.text);

    const all = await ipc({ method: 'demo.settingsAll', args: {} });
    check(all.status === 200 && all.text.includes('"settings"'), '插件内 settingsAll 回环', all.text.slice(0, 160));
    try {
      const parsedAll = JSON.parse(all.text);
      check(parsedAll.settings?.values?.count === 7, 'settingsAll 读到持久值');
    } catch {
      check(false, 'settingsAll 返回可解析 JSON', all.text.slice(0, 160));
    }
    // 插件内反向 settingsSet 在慢 runner（GTK3 legacy）偶发 CallFailed；
    // 有界重试，避免把插件进程调度抖动当成持久化缺陷。
    let setReverse = null;
    for (let attempt = 0; attempt < 3; attempt += 1) {
      setReverse = await ipc({ method: 'demo.settingsSet', args: { key: 'count', value: 9 } });
      if (setReverse.status === 200) break;
      console.log(`  retry demo.settingsSet (${attempt + 1}/3): ${setReverse.text.slice(0, 120)}`);
      await new Promise((r) => setTimeout(r, 300));
    }
    check(setReverse.status === 200 && setReverse.text.includes('"value"'), '插件内 settingsSet 回环', setReverse.text);

    await stopApp(handle);
    handle = null;

    handle = await startApp(env);
    const ipc2 = (body) => httpJson(`http://127.0.0.1:${handle.port}/zilt/ipc`, body);
    const reread = await ipc2({ method: '__zilt.plugins', args: { action: 'settings', name: 'demo' } });
    const doc2 = JSON.parse(reread.text);
    check(doc2.values?.count === 9, '重启后读取持久值', JSON.stringify(doc2.values));
  } finally {
    await stopApp(handle);
  }
}

async function main() {
  if (!existsSync(zilt)) {
    console.log(`missing zilt binary: ${zilt} (run: zig build)`);
    process.exit(1);
  }
  if (!existsSync(app)) {
    console.log(`missing zilt-app binary: ${app} (run: zig build)`);
    process.exit(1);
  }
  const base = mkdtempSync(join(tmpdir(), 'zilt-plugin-v2-'));
  const project = join(base, 'project');
  const source = join(base, 'src');
  const registryOut = join(base, 'registry-v2.json');
  const registryLocal = join(base, 'registry-local.json');
  const registryGate = join(base, 'registry-gate.json');
  mkdirSync(project, { recursive: true });

  try {
    console.log('== scaffold / check ==');
    let r = ziltRun(['plugin', 'new', 'e2e-v2', '--dir', source, '--with-settings', '--with-menu']);
    check(r.code === 0 && existsSync(join(source, 'zilt-plugin.json')), 'plugin new --with-settings --with-menu', r.text);
    r = ziltRun(['plugin', 'check', source]);
    check(r.code === 0 && r.text.includes('all passed'), 'plugin check', r.text);

    console.log('== publish / registry v2 ==');
    gitInit(source);
    r = ziltRun(['plugin', 'publish', source, '--out', registryOut]);
    check(r.code === 0 && existsSync(registryOut), 'publish --out', r.text);
    const registry = JSON.parse(readFileSync(registryOut, 'utf8'));
    const entry = registry.plugins?.[0];
    const version = entry?.versions?.[0];
    check(registry.version === 2, 'registry version=2');
    check(/^sha256:[0-9a-f]{64}$/.test(version?.checksum || ''), 'checksum 格式', version?.checksum);
    check(typeof version?.min_zilt === 'string' && /^\d+\.\d+\.\d+/.test(version.min_zilt), 'min_zilt 存在', version?.min_zilt);
    check(Array.isArray(entry?.categories) && Array.isArray(version?.permissions?.fs) &&
      Array.isArray(version?.permissions?.http), 'categories/permissions 数组');
    check(['optional', 'required'].includes(version?.sandbox), 'sandbox 合法', version?.sandbox);
    check(entry?.name === 'e2e-v2' && version?.version === '0.1.0' && typeof version?.rev === 'string' &&
      version.rev.length >= 7, 'manifest 版本与 repo/rev', JSON.stringify({ name: entry?.name, rev: version?.rev }));
    check(typeof entry?.repo === 'string' && entry.repo.length > 0, 'repo 存在', entry?.repo);

    console.log('== search / info ==');
    const envRegistry = { ZILT_PLUGIN_REGISTRY: registryOut };
    r = ziltRun(['plugin', 'search', 'e2e', '--json'], { env: envRegistry });
    check(r.code === 0 && r.text.includes('"min_zilt"') && r.text.includes('"sandbox"'), 'search --json 含 v2 字段', r.text);
    r = ziltRun(['plugin', 'info', 'e2e-v2', '--json'], { env: envRegistry });
    check(r.code === 0 && r.text.includes('"checksum"') && r.text.includes('"min_zilt"'), 'info --json 含 v2 字段', r.text);

    console.log('== install / verify ==');
    // 安装用本地 repo：把 registry 的 repo 指向源目录（避免联网 git clone）
    const localRegistry = structuredClone(registry);
    localRegistry.plugins[0].repo = source;
    writeFileSync(registryLocal, JSON.stringify(localRegistry));
    r = ziltRun(['plugin', 'add', 'e2e-v2', '--yes', '--dir', join(project, 'plugins')], {
      cwd: project,
      env: { ZILT_PLUGIN_REGISTRY: registryLocal },
    });
    check(r.code === 0 && existsSync(join(project, 'plugins', 'e2e-v2', 'zilt-plugin.json')), 'plugin add', r.text);
    if (r.code !== 0) throw new Error('plugin add failed; remaining install checks aborted');
    r = ziltRun(['plugin', 'verify'], { cwd: project });
    check(r.code === 0, 'plugin verify 通过', r.text);

    appendFileSync(join(project, 'plugins', 'e2e-v2', 'bin', 'demo2.mjs'), '\n// tampered\n');
    r = ziltRun(['plugin', 'verify', '--json'], { cwd: project });
    check(r.code !== 0 && r.text.includes('tree_mismatch'), '篡改后 verify 失败（tree_mismatch）', r.text);

    console.log('== negative: version / min_zilt ==');
    const merged = join(base, 'merged.json');
    r = ziltRun(['plugin', 'publish', source, '--registry', merged]);
    check(r.code === 0, 'publish --registry 首次', r.text);
    r = ziltRun(['plugin', 'publish', source, '--registry', merged]);
    check(r.code !== 0, '同版本重复 publish 被拒', r.text);

    const gated = structuredClone(registry);
    gated.plugins[0].repo = source;
    gated.plugins[0].versions[0].min_zilt = '99.0.0';
    writeFileSync(registryGate, JSON.stringify(gated));
    const gateProject = join(base, 'gate-project');
    mkdirSync(gateProject, { recursive: true });
    r = ziltRun(['plugin', 'add', 'e2e-v2', '--yes', '--dir', join(gateProject, 'plugins')], {
      cwd: gateProject,
      env: { ZILT_PLUGIN_REGISTRY: registryGate },
    });
    check(r.code !== 0 && r.text.includes('需要 Zilt'), 'min_zilt 高于当前版本被拒', r.text);
    check(!existsSync(join(gateProject, 'plugins', 'e2e-v2')), 'min_zilt 拒绝时未安装');

    try {
      await pluginSettingsE2E(join(base, 'settings'));
    } catch (err) {
      console.error(`[plugin-v2-e2e] app log tail:\n${appLogTail(60)}`);
      const pluginLog = join(appDataPath(join(base, 'settings')), 'plugins', 'demo.log');
      try {
        const tail = readFileSync(pluginLog, 'utf8').split(/\r?\n/).slice(-40).join('\n');
        console.error(`[plugin-v2-e2e] plugin log tail (${pluginLog}):\n${tail}`);
      } catch {
        console.error(`[plugin-v2-e2e] plugin log missing: ${pluginLog}`);
      }
      throw err;
    }
  } finally {
    try { rmSync(base, { recursive: true, force: true }); } catch {}
  }

  console.log('');
  if (failures.length === 0) {
    console.log('[plugin-v2-e2e] all passed');
    process.exit(0);
  }
  console.log(`[plugin-v2-e2e] ${failures.length} failure(s)`);
  process.exit(1);
}

main().catch((err) => {
  console.error('[plugin-v2-e2e] fatal:', err?.stack || err);
  process.exit(1);
});
