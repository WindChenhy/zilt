import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync, mkdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

import {
  HostClient,
  HostRpcError,
  ManifestValidationError,
  buildManifest,
  createHostClient,
  createMockHost,
  createPluginServer,
  defineTool,
  defineManifest,
  matchesExpect,
  parseTestSpec,
  runPluginTests,
  validIdent,
  validPluginName,
  validateManifest,
} from '../src/index.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const pkgRoot = resolve(here, '..');
const fixtureDir = join(here, 'fixture');

test('manifest: name / ident / validate / build', () => {
  assert.equal(validPluginName('my-plugin1'), true);
  assert.equal(validPluginName('1bad'), false);
  assert.equal(validPluginName('Bad'), false);
  assert.equal(validPluginName('a'.repeat(33)), false);
  assert.equal(validIdent('cmd_1-2'), true);
  assert.equal(validIdent('has space'), false);
  assert.equal(validIdent(''), false);

  const m = buildManifest({
    name: 'demo-ts',
    commands: ['hello', { name: 'typed', input: { type: 'object' } }],
    events: ['done'],
    permissions: { http: ['https://**'] },
  });
  assert.equal(m.entry.windows, 'bin/demo-ts.mjs');
  assert.equal(validateManifest(m).ok, true);

  assert.equal(validateManifest({ name: 'BAD', version: '1.0.0', entry: {} }).ok, false);
  assert.equal(validateManifest({ ...m, platforms: ['ios'] }).ok, false);
  assert.equal(validateManifest({ ...m, sandbox: 'strict' }).ok, false);
  const missingEntry = validateManifest({ ...m, entry: { windows: 'bin/a.mjs' } });
  assert.equal(missingEntry.ok, false);
  assert.ok(missingEntry.errors.some((e) => e.includes('entry.linux')));
  assert.throws(() => defineManifest({ name: 'BAD' }), ManifestValidationError);
});

test('HostClient: 类型化 fs/http/settings 反向 RPC 与错误传导', async () => {
  const sent = [];
  const host = createHostClient({
    writeLine: (line) => {
      const msg = JSON.parse(line);
      sent.push(msg);
      queueMicrotask(() => {
        if (msg.method === 'zilt/fs' && msg.params.op === 'write') {
          host.handleLine(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { written: 3 } }));
        } else if (msg.method === 'zilt/fs') {
          host.handleLine(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { data_b64: Buffer.from('hi 文件').toString('base64'), len: 9 } }));
        } else if (msg.method === 'zilt/http') {
          host.handleLine(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { status: 200, body_b64: Buffer.from('{"ok":true}').toString('base64'), len: 11 } }));
        } else if (msg.method === 'zilt/settings' && msg.params.action === 'get') {
          host.handleLine(JSON.stringify({ jsonrpc: '2.0', id: msg.id, error: { code: -32010, message: 'UnknownSettingKey' } }));
        } else {
          host.handleLine(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { values: { theme: 'dark' } } }));
        }
      });
    },
  });

  const r = await host.fs.read({ scope: 'appData', path: 'a.txt' });
  assert.equal(new TextDecoder().decode(r.data), 'hi 文件');
  const w = await host.fs.write({ scope: 'appData', path: 'b.bin', data: new Uint8Array([1, 2, 3]) });
  assert.equal(w.written, 3);
  assert.equal(sent[1].params.data_b64, 'AQID');

  const resp = await host.http.post('https://api.example.com/x', 'body-str', { headers: { 'X-A': '1' } });
  assert.equal(resp.status, 200);
  assert.equal(resp.text, '{"ok":true}');

  await assert.rejects(() => host.settings.get('nope'), (err) => {
    assert.ok(err instanceof HostRpcError);
    assert.equal(err.reason, 'UnknownSettingKey');
    assert.equal(err.code, -32010);
    return true;
  });
  assert.deepEqual(await host.settings.all(), { theme: 'dark' });
});

test('HostClient: 请求超时清理 pending', async () => {
  const host = new HostClient({ writeLine: () => {}, timeoutMs: 20 });
  await assert.rejects(() => host.fs.list({ scope: 'appData', path: '.' }), /host request timeout/);
});

test('server: MCP 单行响应 / 错误消息 / 未知工具 / 宿主事件过滤', async () => {
  const lines = [];
  const host = new HostClient({ writeLine: (l) => lines.push(l) });
  const server = createPluginServer({
    name: 'demo',
    tools: [
      defineTool({
        name: 'greet',
        inputSchema: { type: 'object', required: ['name'] },
        handler: (args) => `hi ${args.name}`,
      }),
      defineTool({
        name: 'obj',
        handler: () => ({ n: 1 }),
      }),
      defineTool({
        name: 'bad',
        handler: () => { throw new Error('url must be an https:// URL'); },
      }),
    ],
    host,
    writeLine: (l) => lines.push(l),
    onEvent(event, payload, ctx) {
      if (event === 'tick') ctx.emit('tock', payload);
    },
  });

  const send = (obj) => server.handleLine(JSON.stringify(obj));
  await send({ jsonrpc: '2.0', id: 1, method: 'initialize' });
  await send({ jsonrpc: '2.0', method: 'notifications/initialized' });
  await send({ jsonrpc: '2.0', id: 2, method: 'tools/list' });
  await send({ jsonrpc: '2.0', id: 3, method: 'tools/call', params: { name: 'greet', arguments: { name: 'A' } } });
  await send({ jsonrpc: '2.0', id: 4, method: 'tools/call', params: { name: 'obj', arguments: {} } });
  await send({ jsonrpc: '2.0', id: 5, method: 'tools/call', params: { name: 'bad' } });
  await send({ jsonrpc: '2.0', id: 6, method: 'tools/call', params: { name: 'missing' } });
  await send({ jsonrpc: '2.0', method: 'zilt/host-event', params: { event: 'tick', payload: { n: 2 } } });

  // 通知不产生输出行；其余 6 个请求 + 1 条插件事件通知 = 7 行
  assert.equal(lines.length, 7);
  for (const l of lines) assert.equal(l.includes('\n'), false);
  const parsed = lines.map((l) => JSON.parse(l));
  assert.equal(parsed[0].result.serverInfo.name, 'demo');
  assert.equal(parsed[1].result.tools.length, 3);
  assert.equal(parsed[2].result.content[0].text, 'hi A');
  assert.deepEqual(JSON.parse(parsed[3].result.content[0].text), { n: 1 });
  assert.equal(parsed[4].error.message, 'url must be an https:// URL');
  assert.equal(parsed[5].error.code, -32601);
  assert.equal(parsed[6].method, 'zilt/plugin-event');
  assert.equal(parsed[6].params.event, 'tock');
  assert.deepEqual(parsed[6].params.payload, { n: 2 });
});

test('runPluginTests: 子进程真实 stdio + mockHost 反向 RPC 桥（fs/http/settings）', async () => {
  const mockHost = createMockHost({
    files: { 'appData:notes/a.txt': 'from mock fs' },
    httpRoutes: { 'https://zilt.app/feed': { status: 200, body: 'mock-body' } },
    settings: { theme: 'dark' },
  });
  const res = await runPluginTests(
    {
      calls: [
        { name: 'hello', arguments: { name: 'sdk' }, expect: { hello: 'sdk' } },
        { name: 'readNote', arguments: { path: 'notes/a.txt' }, expectText: 'from mock fs' },
        { name: 'readNote', arguments: { path: 'notes/missing.txt' }, expectError: 'NotFound' },
        { name: 'saveNote', arguments: { path: 'notes/new.txt', text: 'abc' }, expect: { written: 3 } },
        { name: 'fetchBody', arguments: { url: 'https://zilt.app/feed' }, expect: { status: 200, text: 'mock-body' } },
        { name: 'getTheme', arguments: {}, expect: { theme: 'dark' } },
      ],
    },
    { dir: fixtureDir, manifest: JSON.parse(readFileSync(join(fixtureDir, 'zilt-plugin.json'), 'utf8')), mockHost, quiet: true },
  );
  assert.equal(res.failed, 0, JSON.stringify(res.results));
  assert.equal(res.passed, 6);

  // 磁盘 zilt-plugin.test.json + 负例失败返回
  const diskOk = await runPluginTests(fixtureDir, { mockHost, quiet: true });
  assert.equal(diskOk.failed, 0);
  const bad = await runPluginTests(
    { calls: [{ name: 'hello', arguments: {}, expectText: 'WRONG' }] },
    { dir: fixtureDir, quiet: true },
  );
  assert.equal(bad.failed, 1);
});

test('parseTestSpec / matchesExpect 边界', () => {
  assert.throws(() => parseTestSpec({ nope: [] }), TypeError);
  assert.throws(() => parseTestSpec({ calls: [{}] }), TypeError);
  const parsed = parseTestSpec(JSON.stringify({ calls: [{ name: 'a', expect: { text: 'x' } }] }));
  assert.equal(parsed[0].expectText, 'x');
  assert.equal(matchesExpect({ a: { b: 1 } }, { a: { b: 1, c: 2 } }), true);
  assert.equal(matchesExpect({ a: 1 }, { a: 2 }), false);
});

test('CLI zilt-plugin-test 与 npm pack 产物校验', () => {
  const cli = join(pkgRoot, 'bin', 'zilt-plugin-test.mjs');
  const ok = spawnSync(process.execPath, [cli, fixtureDir, '--json'], { encoding: 'utf8' });
  assert.equal(ok.status, 0, ok.stderr + ok.stdout);
  assert.equal(JSON.parse(ok.stdout.trim()).failed, 0);

  // 负例目录 exit 1
  const tmp = mkdtempSync(join(tmpdir(), 'zilt-ts-test-'));
  try {
    writeFileSync(join(tmp, 'zilt-plugin.json'), readFileSync(join(fixtureDir, 'zilt-plugin.json'), 'utf8'));
    mkdirSync(join(tmp, 'bin'), { recursive: true });
    writeFileSync(join(tmp, 'bin', 'fixture.mjs'), readFileSync(join(fixtureDir, 'bin', 'fixture.mjs'), 'utf8')
      .replace("import { servePlugin } from '../../../src/index.mjs';", `import { servePlugin } from ${JSON.stringify('file:///' + join(pkgRoot, 'src/index.mjs').replace(/\\/g, '/'))};`));
    writeFileSync(join(tmp, 'zilt-plugin.test.json'), JSON.stringify({ calls: [{ name: 'hello', expectError: 'should fail' }] }));
    const fail = spawnSync(process.execPath, [cli, tmp, '--json'], { encoding: 'utf8' });
    assert.equal(fail.status, 1);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }

  // npm pack --dry-run（若包内没有 README.md 仍应通过；files 白名单内文件齐全）
  const pack = spawnSync('npm', ['pack', '--dry-run', '--json'], { cwd: pkgRoot, encoding: 'utf8', shell: process.platform === 'win32' });
  assert.equal(pack.status, 0, pack.stderr);
  const info = JSON.parse(pack.stdout)[0];
  const paths = info.files.map((f) => f.path);
  for (const need of ['package.json', 'src/index.mjs', 'src/client.mjs', 'src/server.mjs', 'src/manifest.mjs', 'src/test-runner.mjs', 'types/index.d.ts', 'bin/zilt-plugin-test.mjs']) {
    assert.ok(paths.includes(need), `npm pack missing ${need} (got ${paths.join(',')})`);
  }
  assert.ok(!paths.some((p) => p.startsWith('test/')), 'npm pack 不应包含 test/ 目录');
});
