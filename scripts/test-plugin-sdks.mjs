#!/usr/bin/env node
// v0.12.4：独立 Zig 包 + TS/Zig 插件 SDK + 脚手架模板端到端门禁。
//
// 覆盖（对应 docs/ACCEPTANCE_v0.12.md 0.12.4 验证项）：
//   1. `zig build test-packages`（六个独立包的 9 个测试模块产物）
//   2. `examples/standalone-packages`：仅依赖六个 Zig 包编译 + `zig build test`
//   3. `@zilt/plugin-sdk`（TS SDK）`node --test` 单测
//   4. 真实 `npm pack` → tarball 清单校验 + 解包动态 import + 解包内 bin 运行
//   5. `zilt plugin new` 默认模板回归（仍为 5 文件）+ `--ts` / `--zig` 模板：
//      原生 `zilt plugin check` / `zilt plugin test`、SDK `zilt-plugin-test`（自动加载 mock）、
//      mockHost 反向 RPC（settings get/set/all）`runPluginTests`、宿主事件 → 插件事件回环
//   6. `--ts` 模板用 `npm install --offline --omit=dev <tarball>` 安装打包产物后，`tsc --strict` 类型检查
//
// 沙箱环境防御：剥离 `NODE_OPTIONS` / `ELECTRON_RUN_AS_NODE`，并把 `ZILT_NODE` 指向当前真实 node，
// 避免宿主桌面壳从非 Node 进程派生 node 时触发 node-language-shim / CSPRNG 崩溃。
import { spawn, spawnSync } from 'node:child_process';
import { createInterface } from 'node:readline';
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { delimiter, dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

delete process.env.NODE_OPTIONS;
delete process.env.ELECTRON_RUN_AS_NODE;
const win = process.platform === 'win32';
// WorkBuddy 自带的 node 二进制在非 Node 父进程（zilt.exe）派生下可能触发 CSPRNG 断言，
// 优先从 PATH 中挑选非 .workbuddy 的真实 node（CI / 普通环境即 process.execPath 或系统 node）。
function pickRealNode() {
  if (process.env.ZILT_NODE) return process.env.ZILT_NODE;
  const probe = spawnSync(win ? 'where.exe' : 'which', win ? ['node'] : ['-a', 'node'], { encoding: 'utf8' });
  if (probe.status === 0) {
    const candidates = (probe.stdout || '').split(/\r?\n/).map((s) => s.trim()).filter(Boolean);
    const real = candidates.find((p) => !p.toLowerCase().includes('.workbuddy') && existsSync(p));
    if (real) return real;
  }
  return process.execPath;
}
process.env.ZILT_NODE = pickRealNode();
process.env.PATH = `${dirname(process.env.ZILT_NODE)}${delimiter}${process.env.PATH || ''}`;

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const zig = process.env.ZIG || 'zig';
const work = join(root, '.zilt-probe', 'plugin-sdks-e2e');
const ziltBin = process.env.ZILT_BIN || join(root, 'zig-out', 'bin', win ? 'zilt.exe' : 'zilt');

let stepNo = 0;
function step(title) {
  stepNo += 1;
  console.log(`\n[${stepNo}] ${title}`);
}

function run(cmd, args, opts = {}) {
  const cwd = opts.cwd || root;
  const shell = opts.shell ?? (win && (cmd === 'npm' || cmd === 'npm.cmd' || cmd === 'tsc' || cmd === 'tsc.cmd'));
  const r = spawnSync(cmd, args, {
    cwd,
    encoding: 'utf8',
    shell,
    env: { ...process.env, ...(opts.env || {}) },
    maxBuffer: 32 << 20,
  });
  const out = `${r.stdout || ''}${r.stderr || ''}`;
  if (r.error || r.status !== 0) {
    console.error(`FAIL: ${cmd} ${args.join(' ')} (status=${r.status})`);
    if (r.error) console.error(r.error);
    console.error(out);
    process.exit(1);
  }
  return out;
}

function runZilt(args, cwd = root) {
  return run(ziltBin, args, { cwd });
}

function findTsc() {
  const candidates = [
    process.env.ZILT_TSC,
    join(root, '.zilt-probe', 'tscheck', 'node_modules', '.bin', win ? 'tsc.cmd' : 'tsc'),
    join(root, 'node_modules', '.bin', win ? 'tsc.cmd' : 'tsc'),
  ].filter(Boolean);
  for (const c of candidates) if (existsSync(c)) return c;
  const probe = spawnSync(win ? 'tsc.cmd' : 'tsc', ['--version'], { encoding: 'utf8', shell: win });
  if (probe.status === 0 && /version/i.test(probe.stdout || '')) return win ? 'tsc.cmd' : 'tsc';
  return null;
}

// 宿主事件 `zilt/host-event` → 插件 `zilt/plugin-event`（echoEvent）stdio 回环。
function verifyHostEventRoundtrip(pluginDir, label) {
  return new Promise((resolvePromise, rejectPromise) => {
    const manifest = JSON.parse(readFileSync(join(pluginDir, 'zilt-plugin.json'), 'utf8'));
    const platKey = win ? 'windows' : process.platform === 'darwin' ? 'macos' : 'linux';
    const entry = resolve(pluginDir, manifest.entry[platKey]);
    const isScript = /\.(mjs|js|cjs)$/.test(entry);
    const child = spawn(isScript ? process.execPath : entry, isScript ? [entry] : [], {
      cwd: pluginDir,
      stdio: ['pipe', 'pipe', 'pipe'],
      env: { ...process.env },
    });
    let stderr = '';
    child.stderr.on('data', (d) => { stderr += d.toString('utf8'); });
    const timer = setTimeout(() => {
      try { child.kill(); } catch { /* ignore */ }
      rejectPromise(new Error(`${label}: host-event timeout; stderr=${stderr}`));
    }, 15_000);

    const rl = createInterface({ input: child.stdout, crlfDelay: Infinity });
    rl.on('line', (line) => {
      const t = line.trim();
      if (!t) return;
      let msg;
      try { msg = JSON.parse(t); } catch { return; }
      if (msg.id === 1 && msg.result) {
        child.stdin.write(JSON.stringify({
          jsonrpc: '2.0',
          method: 'zilt/host-event',
          params: { event: 'windowMoved', payload: { x: 10, y: 20 } },
        }) + '\n');
        return;
      }
      if (msg.method === 'zilt/plugin-event' && msg.params?.event === 'echoEvent') {
        clearTimeout(timer);
        rl.close();
        try { child.stdin.end(); } catch { /* ignore */ }
        setTimeout(() => { try { child.kill(); } catch { /* ignore */ } resolvePromise(msg.params); }, 100);
      }
    });
    child.on('exit', (code) => {
      clearTimeout(timer);
      if (code !== 0 && code !== null) rejectPromise(new Error(`${label}: plugin exited early code=${code} stderr=${stderr}`));
    });
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'initialize', params: {} }) + '\n');
  });
}

// ---------------------------------------------------------------------------

async function main() {
  let unpackedDir = '';
  step('构建 zilt CLI（如缺失）');
  if (!existsSync(ziltBin)) run(zig, ['build', '-j1']);

  step('六个独立 Zig 包测试（zig build test-packages）');
  run(zig, ['build', 'test-packages', '-j1', '--summary', 'all']);

  step('独立消费示例工程（examples/standalone-packages，无桌面壳依赖）');
  const exampleDir = join(root, 'examples', 'standalone-packages');
  run(zig, ['build', '-j1'], { cwd: exampleDir });
  console.log(run(zig, ['build', 'test', '-j1', '--summary', 'all'], { cwd: exampleDir }).trim());

  step('TS 插件 SDK 单元测试（node --test）');
  const sdkDir = join(root, 'packages', 'plugin-sdk-ts');
  const sdkTests = readdirSync(join(sdkDir, 'test')).filter((f) => f.endsWith('.test.mjs')).map((f) => join(sdkDir, 'test', f));
  run(process.execPath, ['--test', ...sdkTests], { cwd: sdkDir });

  step('npm pack 真实打包 + tarball 清单校验 + 解包 import');
  rmSync(work, { recursive: true, force: true });
  mkdirSync(work, { recursive: true });
  const packJson = JSON.parse(run('npm', ['pack', '--json', '--pack-destination', work], { cwd: sdkDir, shell: win }));
  const packInfo = Array.isArray(packJson) ? packJson[0] : packJson;
  const tgz = join(work, packInfo.filename || packInfo.path);
  if (!existsSync(tgz)) throw new Error(`npm pack tarball missing: ${tgz}`);
  const packedPaths = (packInfo.files || []).map((f) => f.path);
  for (const required of ['src/index.mjs', 'src/client.mjs', 'src/server.mjs', 'src/manifest.mjs', 'src/test-runner.mjs', 'types/index.d.ts', 'types/test.d.ts', 'bin/zilt-plugin-test.mjs']) {
    if (!packedPaths.includes(required)) throw new Error(`tarball missing ${required}`);
  }
  if (packedPaths.some((p) => p.startsWith('test/'))) throw new Error('tarball must not ship dev test/ files');

  unpackedDir = join(work, 'unpacked');
  mkdirSync(unpackedDir, { recursive: true });
  // 使用相对路径避免 Git Bash MSYS tar 把 `D:\...` 盘符冒号当作远程主机
  run('tar', ['-xzf', packInfo.filename || packInfo.path, '-C', 'unpacked'], { cwd: work });
  const unpackedPkg = join(unpackedDir, 'package');
  const idx = await import(pathToFileURL(join(unpackedPkg, 'src', 'index.mjs')).href);
  const tst = await import(pathToFileURL(join(unpackedPkg, 'src', 'test-runner.mjs')).href);
  for (const fn of ['createHostClient', 'createPluginServer', 'servePlugin', 'defineManifest', 'validateManifest']) {
    if (typeof idx[fn] !== 'function') throw new Error(`unpacked SDK missing export ${fn}`);
  }
  if (typeof tst.runPluginTests !== 'function' || typeof tst.createMockHost !== 'function') {
    throw new Error('unpacked test-runner missing runPluginTests/createMockHost');
  }
  console.log(`npm pack OK: ${tgz} (${packedPaths.length} files), unpacked import OK`);

  step('默认插件模板回归（无 --ts/--zig 参数保持原 5 文件）');
  const defDir = join(work, 'default-plugin');
  runZilt(['plugin', 'new', 'default-plugin', '--dir', defDir]);
  const expectedDefault = ['README.md', 'bin/demo2-plugin', 'bin/demo2-plugin.cmd', 'bin/demo2.mjs', 'zilt-plugin.json'];
  const listFiles = (d, rel = '') => readdirSync(join(d, rel), { withFileTypes: true }).flatMap((e) =>
    e.isDirectory() ? listFiles(d, join(rel, e.name)) : [join(rel, e.name).split('\\').join('/')],
  );
  const actualDefault = listFiles(defDir).sort();
  if (JSON.stringify(actualDefault) !== JSON.stringify([...expectedDefault].sort())) {
    throw new Error(`default template files drifted: ${JSON.stringify(actualDefault)}`);
  }
  if (!runZilt(['plugin', 'check', defDir]).includes('all passed')) throw new Error('default plugin check failed');

  const sdkModUrl = pathToFileURL(join(unpackedPkg, 'src', 'test-runner.mjs')).href;

  step('--ts 模板：生成 / check / test / 离线安装 tarball / zilt-plugin-test / tsc / mockHost 反向 RPC');
  const tsDir = join(work, 'ts-plugin');
  runZilt(['plugin', 'new', 'ts-plugin', '--ts', '--dir', tsDir]);
  for (const rel of ['package.json', 'tsconfig.json', join('bin', 'ts-plugin.mjs'), 'zilt-plugin.test.json', 'zilt-plugin.mock.mjs']) {
    if (!existsSync(join(tsDir, rel))) throw new Error(`--ts template missing ${rel}`);
  }
  // 离线安装打包 tarball（SDK 零运行时依赖；--omit=dev 跳过 typescript devDependency）。
  // 必须先安装，zilt plugin check/test 的握手探针才会 import '@zilt/plugin-sdk'。
  run('npm', ['install', '--omit=dev', '--offline', '--no-audit', '--no-fund', tgz], { cwd: tsDir, shell: win });
  if (!runZilt(['plugin', 'check', tsDir]).includes('all passed')) throw new Error('ts plugin check failed');
  runZilt(['plugin', 'test', tsDir]);
  console.log('ts plugin: zilt plugin check/test OK');
  const installedSdkBin = join(tsDir, 'node_modules', '@zilt', 'plugin-sdk', 'bin', 'zilt-plugin-test.mjs');
  const cliJson = JSON.parse(run(process.execPath, [installedSdkBin, tsDir, '--json']).trim().split('\n').pop());
  if (cliJson.passed !== 2 || cliJson.failed !== 0) throw new Error(`ts zilt-plugin-test unexpected: ${JSON.stringify(cliJson)}`);
  console.log(`ts plugin: zilt-plugin-test (installed package) ${cliJson.passed} passed`);

  const tsc = findTsc();
  if (tsc) {
    console.log(run(tsc, ['--noEmit'], { cwd: tsDir, shell: win || tsc.endsWith('.cmd') }));
    console.log('ts plugin: tsc --strict OK');
  } else if (process.env.ZILT_REQUIRE_TSC === '1') {
    throw new Error('tsc not found while ZILT_REQUIRE_TSC=1');
  } else {
    console.log('ts plugin: tsc SKIP (ZILT_REQUIRE_TSC!=1)');
  }

  const tsMock = (await import(pathToFileURL(join(tsDir, 'zilt-plugin.mock.mjs')).href)).default;
  const { runPluginTests: runTsTests, createMockHost: createTsMock } = await import(pathToFileURL(join(tsDir, 'node_modules', '@zilt', 'plugin-sdk', 'src', 'test-runner.mjs')).href);
  const tsMockRes = await runTsTests(tsDir, { mockHost: createTsMock(tsMock), quiet: true });
  if (tsMockRes.failed !== 0 || tsMockRes.passed !== 2) throw new Error(`ts mock-host test failed: ${JSON.stringify(tsMockRes.results)}`);
  const tsRpcRes = await runTsTests({
    calls: [
      { name: 'hello', arguments: { name: 'SDK' }, expect: { text: '{"hello":"SDK"}' } },
      { name: 'settings', arguments: { action: 'get', key: 'greeting' }, expect: { value: 'hello' } },
      { name: 'settings', arguments: { action: 'set', key: 'greeting', value: 'updated' }, expect: { value: 'updated' } },
      { name: 'settings', arguments: { action: 'all' }, expect: { values: { greeting: 'updated' } } },
    ],
  }, { dir: tsDir, mock: { settings: { greeting: 'hello' } }, quiet: true });
  if (tsRpcRes.failed !== 0 || tsRpcRes.passed !== 4) throw new Error(`ts reverse settings RPC failed: ${JSON.stringify(tsRpcRes.results)}`);
  const tsEvent = await verifyHostEventRoundtrip(tsDir, 'ts-plugin');
  console.log(`ts plugin: mock-host + reverse RPC 4/4 OK; host-event echoEvent OK (${JSON.stringify(tsEvent.payload)})`);

  step('--zig 模板：生成 / zig build / zig build test / check / test / mockHost 反向 RPC / 宿主事件');
  const zigDir = join(work, 'zig-plugin');
  const kitDir = join(root, 'packages', 'plugin-kit');
  runZilt(['plugin', 'new', 'zig-plugin', '--zig', '--plugin-kit-path', kitDir, '--dir', zigDir]);
  run(zig, ['build', '-j1'], { cwd: zigDir });
  run(zig, ['build', 'test', '-j1', '--summary', 'all'], { cwd: zigDir });
  if (!runZilt(['plugin', 'check', zigDir]).includes('all passed')) throw new Error('zig plugin check failed');
  runZilt(['plugin', 'test', zigDir]);
  console.log('zig plugin: zig build + zig build test + zilt plugin check/test OK');

  const zigCliJson = JSON.parse(run(process.execPath, [join(unpackedPkg, 'bin', 'zilt-plugin-test.mjs'), zigDir, '--json']).trim().split('\n').pop());
  if (zigCliJson.passed !== 2 || zigCliJson.failed !== 0) throw new Error(`zig zilt-plugin-test unexpected: ${JSON.stringify(zigCliJson)}`);
  const { runPluginTests: runZigTests } = await import(sdkModUrl);
  const zigRpcRes = await runZigTests({
    calls: [
      { name: 'hello', arguments: { name: 'SDK' }, expect: { text: '{"hello":"SDK"}' } },
      { name: 'settings', arguments: { action: 'get', key: 'greeting' }, expect: { value: 'hello' } },
      { name: 'settings', arguments: { action: 'set', key: 'greeting', value: 'updated' }, expect: { value: 'updated' } },
      { name: 'settings', arguments: { action: 'all' }, expect: { values: { greeting: 'updated' } } },
    ],
  }, { dir: zigDir, mock: { settings: { greeting: 'hello' } }, quiet: true });
  if (zigRpcRes.failed !== 0 || zigRpcRes.passed !== 4) throw new Error(`zig reverse settings RPC failed: ${JSON.stringify(zigRpcRes.results)}`);
  const zigEvent = await verifyHostEventRoundtrip(zigDir, 'zig-plugin');
  console.log(`zig plugin: zilt-plugin-test + reverse RPC 4/4 OK; host-event echoEvent OK (${JSON.stringify(zigEvent.payload)})`);

  writeFileSync(join(work, 'summary.json'), JSON.stringify({
    packages: 4,
    exampleTests: 4,
    npmPackFiles: packedPaths.length,
    tsPlugin: { default: 2, reverseRpc: 4 },
    zigPlugin: { default: 2, reverseRpc: 4 },
  }, null, 2));
  console.log('\ntest-plugin-sdks: ALL PASS');
}

main().catch((err) => {
  console.error(`\ntest-plugin-sdks: FAILED — ${err?.stack || err}`);
  process.exit(1);
});
