#!/usr/bin/env node
// 模板 dev 跨平台 E2E（v1.0.1 跨平台模板 dev 的 CI 验证）：
//   1. `zilt new` 生成 vanilla 模板项目（验证 scripts/dev.sh 随脚手架拷贝）
//   2. 起一个本地 Node dev server，页面只存在于 dev server 目录（不在 frontend/）：
//      页面加载后 invoke('greet') → emit('frontendLog') → invoke('exitApp') 自动退出
//   3. direct：运行 `zig build dev`（Windows 走 zilt-dev；Linux/macOS 走 scripts/dev.sh）
//      断言：退出码 0、输出含 ZILT_DEV_URL + ?zilt_dev=1、dev server 收到请求、zilt.log 有 dev-e2e-ok
//   4. proxy（仅 POSIX）：直接用 scripts/dev.sh 的 proxy 标志（第 6 参 1）拉起已构建 exe
//      断言：输出含 ZILT_DEV_PROXY、dev server 收到 /index.html、zilt.log 有 dev-e2e-ok
// 用法：node scripts/test-template-dev.mjs [direct] [proxy]
//   （无参数时：三平台跑 direct；POSIX 另加 proxy；Linux 下自动用 xvfb-run 包裹）
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';

const repo = process.cwd();
const isWin = process.platform === 'win32';
const isLinux = process.platform === 'linux';
const requested = process.argv.slice(2).filter((a) => a === 'direct' || a === 'proxy');
const modes = requested.length > 0 ? requested : isWin ? ['direct'] : ['direct', 'proxy'];

const tag = '[template-dev-e2e]';
const log = (m) => console.log(`${tag} ${m}`);
const fail = (m, dump) => {
  console.error(`${tag} FAIL: ${m}`);
  if (dump) console.error(String(dump).slice(-8000));
  process.exit(1);
};
const fw = (p) => p.replace(/\\/g, '/');

function freePort() {
  return new Promise((resolve, reject) => {
    const s = net.createServer();
    s.once('error', reject);
    s.listen(0, '127.0.0.1', () => {
      const p = s.address().port;
      s.close(() => resolve(p));
    });
  });
}

function run(cmd, args, opts = {}) {
  return spawnSync(cmd, args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, ...opts });
}

function withXvfb(cmd, args) {
  if (!isLinux) return [cmd, args];
  return ['xvfb-run', ['-a', '--server-args=-screen 0 1280x800x24', cmd, ...args]];
}

function baseEnv() {
  const env = { ...process.env };
  delete env.ZILT_DEV_WATCH;
  delete env.ZILT_DEV_URL;
  delete env.ZILT_DEV_PROXY;
  env.ZILT_DEV_DEBUG = '1'; // scripts/dev.sh xtrace（诊断失败点；输出量很小）
  if (isLinux) {
    env.GDK_BACKEND = 'x11';
    env.WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS = '1';
    env.LIBGL_ALWAYS_SOFTWARE = '1';
  }
  return env;
}

function makeTempRoot() {
  let tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'zilt-dev-e2e-'));
  if (/\s/.test(tmp)) {
    // 命令串嵌进 project.zig 后交给 cmd / sh；带空格路径需要额外转义，这里退到仓库内无空格目录
    const alt = path.join(repo, '.zilt-out', `dev-e2e-${Date.now()}`);
    fs.mkdirSync(alt, { recursive: true });
    tmp = alt;
  }
  return tmp;
}

async function main() {
  log(`platform=${process.platform} modes=${modes.join(',')}`);

  const ziltBin = path.join(repo, 'zig-out', 'bin', isWin ? 'zilt.exe' : 'zilt');
  if (!fs.existsSync(ziltBin)) fail(`missing CLI: ${ziltBin} (run zig build first)`);

  const tmp = makeTempRoot();
  const proj = path.join(tmp, 'app');
  const srvDir = path.join(tmp, 'srv');
  const srvJs = path.join(tmp, 'devserver.cjs');
  const reqLog = path.join(tmp, 'requests.log');
  fs.mkdirSync(srvDir, { recursive: true });

  // ---- 1) 脚手架 ----
  const nr = run(ziltBin, ['new', proj, '-t', 'vanilla', '-n', 'dev-e2e'], { cwd: repo, timeout: 120000 });
  if (nr.status !== 0) fail('zilt new failed', (nr.stdout || '') + (nr.stderr || '') + (nr.error?.message || ''));
  if (!fs.existsSync(path.join(proj, 'scripts', 'dev.sh'))) fail('zilt new did not copy scripts/dev.sh');
  log(`scaffolded: ${proj}`);

  // ---- 2) dev server + 仅存在于 dev server 的页面 ----
  fs.writeFileSync(
    srvJs,
    `const http = require('http');
const fs = require('fs');
const path = require('path');
const [dir, portRaw, logFile] = process.argv.slice(2);
const port = Number(portRaw);
function rec(line) {
  try { fs.appendFileSync(logFile, line + '\\n'); } catch (_) {}
  console.log(line);
}
const rootDir = path.resolve(dir);
const srv = http.createServer((req, res) => {
  const u = new URL(req.url, 'http://127.0.0.1');
  rec('[dev-e2e-srv] ' + req.method + ' ' + u.pathname + u.search);
  const rel = u.pathname === '/' ? '/index.html' : u.pathname;
  const file = path.join(rootDir, rel);
  if (file.startsWith(rootDir + path.sep) && fs.existsSync(file) && fs.statSync(file).isFile()) {
    const ct = rel.endsWith('.html') ? 'text/html; charset=utf-8' : 'application/octet-stream';
    res.writeHead(200, { 'Content-Type': ct });
    fs.createReadStream(file).pipe(res);
  } else {
    res.writeHead(404);
    res.end('not found');
  }
});
srv.listen(port, '127.0.0.1', () => rec('[dev-e2e-srv] listening ' + port));
`,
    'utf8',
  );
  fs.writeFileSync(
    path.join(srvDir, 'index.html'),
    `<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><title>zilt dev e2e</title></head>
<body>
<h1>served from dev server</h1>
<script>
window.addEventListener('DOMContentLoaded', async () => {
  try {
    const r = await window.zilt.invoke('greet', { name: 'dev-e2e' });
    window.zilt.emit('frontendLog', { msg: 'dev-e2e-ok ' + r.message });
  } catch (e) {
    window.zilt.emit('frontendLog', { msg: 'dev-e2e-fail ' + String(e) });
  }
  setTimeout(() => { window.zilt.invoke('exitApp', {}).catch(() => {}); }, 600);
});
</script>
</body>
</html>
`,
    'utf8',
  );

  const devCmd = (port) => `${isWin ? '' : 'exec '}node ${fw(srvJs)} ${fw(srvDir)} ${port} ${fw(reqLog)}`;

  function resetLogs() {
    for (const f of [path.join(proj, 'zilt.log'), reqLog]) {
      try { fs.rmSync(f, { force: true }); } catch {}
    }
  }

  function assertServerHit(pattern, dump) {
    const text = fs.existsSync(reqLog) ? fs.readFileSync(reqLog, 'utf8') : '';
    if (!pattern.test(text)) fail(`dev server request log missing ${pattern}`, text + '\n' + dump);
  }

  function assertAppLog(dump) {
    const logPath = path.join(proj, 'zilt.log');
    if (!fs.existsSync(logPath)) fail('zilt.log not produced', artifactDump(dump));
    const text = fs.readFileSync(logPath, 'utf8');
    if (!text.includes('dev-e2e-ok')) fail('zilt.log missing frontend dev-e2e-ok marker', artifactDump(dump));
  }

  function artifactDump(dump) {
    let text = '';
    const logPath = path.join(proj, 'zilt.log');
    if (fs.existsSync(logPath)) {
      text += '\n--- zilt.log (tail) ---\n' + fs.readFileSync(logPath, 'utf8').split(/\r?\n/).slice(-40).join('\n');
    }
    if (fs.existsSync(reqLog)) text += '\n--- requests.log ---\n' + fs.readFileSync(reqLog, 'utf8');
    if (dump) text += '\n--- command output ---\n' + dump;
    return text;
  }

  // ---- 3) direct: zig build dev ----
  if (modes.includes('direct')) {
    const port = await freePort();
    const pzPath = path.join(proj, 'src', 'project.zig');
    let pz = fs.readFileSync(pzPath, 'utf8');
    pz = pz.replace(/\.dev_command = [^,\n]*,/, `.dev_command = @as(?[]const u8, "${devCmd(port)}"),`);
    pz = pz.replace(/\.dev_url = [^,\n]*,/, `.dev_url = @as(?[]const u8, "http://127.0.0.1:${port}"),`);
    pz = pz.replace(/\.dev_proxy = (?:true|false),/, '.dev_proxy = false,');
    fs.writeFileSync(pzPath, pz, 'utf8');
    resetLogs();

    // 先单独编译（冷缓存可能数分钟），把「编译失败」与「dev 运行时失败」分开计时
    log('direct: zig build (compile template project)');
    const br = run('zig', ['build'], { cwd: proj, env: baseEnv(), timeout: 480000 });
    if (br.status !== 0) {
      fail(`direct: zig build failed status=${br.status}`, (br.stdout || '') + (br.stderr || '') + (br.error ? `\n${br.error.message}` : ''));
    }

    log(`direct: zig build dev (port ${port})`);
    const [cmd, args] = withXvfb('zig', ['build', 'dev']);
    const r = run(cmd, args, { cwd: proj, env: baseEnv(), timeout: 90000 });
    const out = (r.stdout || '') + (r.stderr || '') + (r.error ? `\n${r.error.message}` : '');
    const devLines = out.split(/\r?\n/).filter((l) => l.includes('[dev]')).slice(0, 12);
    if (devLines.length) log(devLines.join('\n'));
    if (r.status !== 0) fail(`direct: zig build dev exited status=${r.status} signal=${r.signal || ''}`, artifactDump(out));
    if (!/\[dev\] ZILT_DEV_URL=http:\/\/127\.0\.0\.1:/.test(out)) fail('direct: missing [dev] ZILT_DEV_URL log', artifactDump(out));
    if (!/zilt_dev=1/.test(out)) fail('direct: dev URL missing ?zilt_dev=1', artifactDump(out));
    assertServerHit(/GET \//, out);
    assertAppLog(out);
    log('direct: PASS');
  }

  // ---- 4) proxy（POSIX）：scripts/dev.sh 第 6 参 = 1 ----
  if (modes.includes('proxy')) {
    if (isWin) fail('proxy mode is POSIX-only in this test');
    const port = await freePort();
    const exe = path.join(proj, 'zig-out', 'bin', 'app');
    if (!fs.existsSync(exe)) fail(`proxy: missing built exe ${exe} (direct mode must run first)`);
    resetLogs();

    log(`proxy: scripts/dev.sh proxy flag (port ${port})`);
    const [cmd, args] = withXvfb('bash', [
      'scripts/dev.sh',
      exe,
      devCmd(port),
      `http://127.0.0.1:${port}`,
      '90',
      'frontend',
      '1',
    ]);
    const r = run(cmd, args, { cwd: proj, env: baseEnv(), timeout: 60000 });
    const out = (r.stdout || '') + (r.stderr || '') + (r.error ? `\n${r.error.message}` : '');
    if (r.status !== 0) fail(`proxy: dev.sh exited status=${r.status} signal=${r.signal || ''}`, artifactDump(out));
    if (!/\[dev\] ZILT_DEV_PROXY=http:\/\/127\.0\.0\.1:/.test(out)) fail('proxy: missing [dev] ZILT_DEV_PROXY log', artifactDump(out));
    assertServerHit(/GET \/index\.html/, out);
    assertAppLog(out);
    log('proxy: PASS');
  }

  try { fs.rmSync(tmp, { recursive: true, force: true }); } catch {}
  log('ALL PASS');
}

main().catch((e) => fail(e?.stack || String(e)));
