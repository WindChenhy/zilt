#!/usr/bin/env node
// 官方插件 mock-host 测试（v0.8.3）。只用 Node 内建模块：
//   - 逐个 spawn 插件并握手，断言 tools/list 与 manifest provides 一致；
//   - 模拟反向 zilt/http / zilt/fs 响应，覆盖每个命令；
//   - 校验 GitHub/LLM 鉴权头与 URL 编码、RSS/Atom 解析、backup 路径与归档；
//   - 静态源码守卫：官方插件不得直接使用网络/文件系统 API。
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const plugins_root = join(root, 'plugins', 'official');

const failures = [];
function check(cond, label, detail = '') {
  if (cond) {
    console.log(`  PASS ${label}`);
  } else {
    console.log(`  FAIL ${label}${detail ? ` :: ${detail}` : ''}`);
    failures.push(label);
  }
}

const b64 = (text) => Buffer.from(text, 'utf8').toString('base64');
const unb64 = (text) => Buffer.from(text || '', 'base64').toString('utf8');

class PluginClient {
  constructor(script, env = {}) {
    this.child = spawn(process.execPath, [script], {
      stdio: ['pipe', 'pipe', 'pipe'],
      env: { ...process.env, ...env },
    });
    this.requests = new Map();
    this.nextId = 1;
    this.hostCalls = [];
    this.handlers = {};
    this.stderr = '';
    this.child.stderr.on('data', (chunk) => { this.stderr += String(chunk); });
    this.rl = createInterface({ input: this.child.stdout });
    this.rl.on('line', (line) => this.onLine(line));
  }

  onLine(line) {
    let msg;
    try { msg = JSON.parse(line); } catch { return; }
    if (msg.method !== undefined && msg.id !== undefined) {
      this.hostCalls.push({ method: msg.method, params: msg.params });
      const handler = this.handlers[msg.method];
      let response;
      if (!handler) {
        response = { jsonrpc: '2.0', id: msg.id, error: { code: -32601, message: 'MethodNotFound' } };
      } else {
        try {
          const result = handler(msg.params);
          response = { jsonrpc: '2.0', id: msg.id, result };
        } catch (err) {
          response = { jsonrpc: '2.0', id: msg.id, error: { code: -32603, message: String(err?.message || err) } };
        }
      }
      this.child.stdin.write(JSON.stringify(response) + '\n');
      return;
    }
    if (msg.id === undefined) return;
    const waiter = this.requests.get(msg.id);
    if (!waiter) return;
    this.requests.delete(msg.id);
    waiter(msg);
  }

  request(method, params) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.requests.set(id, (msg) => {
        if (msg.error) reject(new Error(msg.error.message));
        else resolve(msg.result);
      });
      this.child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
    });
  }

  async initialize() {
    const init = await this.request('initialize', {});
    const list = await this.request('tools/list', {});
    return { init, tools: (list.tools || []).map((tool) => tool.name) };
  }

  call(name, args) {
    return this.request('tools/call', { name, arguments: args ?? {} });
  }

  close() {
    try { this.child.stdin.end(); } catch {}
    try { this.child.kill(); } catch {}
  }
}

function toolText(result) {
  const text = result?.content?.[0]?.text;
  if (typeof text !== 'string') throw new Error('tool result missing text');
  return JSON.parse(text);
}

function manifestCommands(manifest) {
  return (manifest?.provides?.commands || []).map((command) => (
    typeof command === 'string' ? command : command.name
  ));
}

function manifestOf(name) {
  return JSON.parse(readFileSync(join(plugins_root, name, 'zilt-plugin.json'), 'utf8'));
}

async function testGithub() {
  console.log('== github ==');
  const manifest = manifestOf('github');
  const client = new PluginClient(join(plugins_root, 'github', 'bin', 'github.mjs'), {
    GITHUB_TOKEN: 'ghp_test_token',
  });
  try {
    client.handlers['zilt/http'] = (params) => {
      const url = String(params.url || '');
      if (url.includes('/search/repositories')) {
        return {
          status: 200,
          body_b64: b64(JSON.stringify({
            total_count: 1,
            items: [{
              name: 'zilt', full_name: 'zilt-io/zilt', description: 'd',
              html_url: 'https://github.com/zilt-io/zilt', stargazers_count: 5,
              forks_count: 1, language: 'Zig', open_issues_count: 2,
            }],
          })),
          len: 1,
        };
      }
      if (url.includes('/issues')) {
        return {
          status: 200,
          body_b64: b64(JSON.stringify([{
            number: 7, title: 'bug', state: 'open', html_url: 'https://x/7',
            user: { login: 'alice' }, created_at: '2026-01-01', updated_at: '2026-01-02', comments: 3,
          }])),
          len: 1,
        };
      }
      return {
        status: 200,
        body_b64: b64(JSON.stringify({
          name: 'zilt', full_name: 'zilt-io/zilt', description: 'd',
          html_url: 'https://github.com/zilt-io/zilt', stargazers_count: 5,
          forks_count: 1, language: 'Zig', open_issues_count: 2,
        })),
        len: 1,
      };
    };

    const { tools } = await client.initialize();
    check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifest).sort()),
      'tools/list 与 manifest provides 一致', tools.join(','));

    const search = toolText(await client.call('searchRepositories', { query: 'zig lang', perPage: 5 }));
    check(search.totalCount === 1 && search.items[0].fullName === 'zilt-io/zilt' && search.items[0].stars === 5,
      'searchRepositories 规范化');

    const repo = toolText(await client.call('getRepository', { owner: 'a b', repo: 'r/x' }));
    check(repo.name === 'zilt' && repo.language === 'Zig', 'getRepository 规范化');
    const repoCall = client.hostCalls.filter((c) => c.method === 'zilt/http').at(-1);
    check(String(repoCall.params.url).includes('a%20b') && String(repoCall.params.url).includes('r%2Fx'),
      'URL 路径段编码', repoCall.params.url);
    check(repoCall.params.headers?.Authorization === 'Bearer ghp_test_token', 'GitHub 鉴权头');
    check(repoCall.params.headers?.['User-Agent']?.startsWith('zilt-plugin-github'), 'GitHub User-Agent');

    const issues = toolText(await client.call('listIssues', { owner: 'zilt-io', repo: 'zilt', state: 'open' }));
    check(issues.items.length === 1 && issues.items[0].number === 7 && issues.items[0].user === 'alice',
      'listIssues 规范化');
  } finally {
    client.close();
  }
}

async function testLlm() {
  console.log('== llm ==');
  const manifest = manifestOf('llm');
  const client = new PluginClient(join(plugins_root, 'llm', 'bin', 'llm.mjs'), {
    ZILT_LLM_API_KEY: 'sk-secret-test',
  });
  try {
    client.handlers['zilt/http'] = () => ({
      status: 200,
      body_b64: b64(JSON.stringify({
        model: 'gpt-4o-mini',
        choices: [{ message: { content: 'hello from llm' } }],
        usage: { total_tokens: 3 },
      })),
      len: 1,
    });
    const { tools } = await client.initialize();
    check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifest).sort()),
      'tools/list 与 manifest provides 一致');

    const result = await client.call('chat', {
      messages: [{ role: 'user', content: 'hi' }],
      temperature: 0.2,
      maxTokens: 16,
    });
    const text = result?.content?.[0]?.text || '';
    const parsed = JSON.parse(text);
    check(parsed.text === 'hello from llm' && parsed.model === 'gpt-4o-mini' && parsed.usage.total_tokens === 3,
      'chat 返回 text/model/usage');
    const call = client.hostCalls.filter((c) => c.method === 'zilt/http').at(-1);
    check(call.params.headers?.Authorization === 'Bearer sk-secret-test', 'LLM 密钥来自 env 并进鉴权头');
    const body = JSON.parse(unb64(call.params.body_b64));
    check(body.model === 'gpt-4o-mini' && body.temperature === 0.2 && body.max_tokens === 16,
      'chat 请求体字段');
    check(!text.includes('sk-secret-test'), '工具输出不含密钥');
  } finally {
    client.close();
  }
}

async function testRss() {
  console.log('== rss ==');
  const manifest = manifestOf('rss');
  const client = new PluginClient(join(plugins_root, 'rss', 'bin', 'rss.mjs'));
  try {
    const rss = `<?xml version="1.0"?><rss version="2.0"><channel>
      <title>R&amp;D</title><description>News &amp; more</description>
      <item><title>A &lt;b&gt;</title><link>https://x/a</link>
        <description><![CDATA[<p>hello &amp; world</p>]]></description>
        <pubDate>Mon, 01 Jan 2026</pubDate></item></channel></rss>`;
    const atom = `<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom">
      <title>Atom Feed</title><subtitle>sub</subtitle>
      <entry><title>E1</title><link rel="alternate" href="https://x/e1"/>
        <summary>summary text</summary><updated>2026-01-02T00:00:00Z</updated></entry></feed>`;
    client.handlers['zilt/http'] = (params) => {
      const xml = String(params.url).includes('atom') ? atom : rss;
      return { status: 200, body_b64: b64(xml), len: Buffer.byteLength(xml) };
    };
    const { tools } = await client.initialize();
    check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifest).sort()),
      'tools/list 与 manifest provides 一致');

    const feed = toolText(await client.call('fetchFeed', { url: 'https://feed.test/rss', maxItems: 5 }));
    check(feed.title === 'R&D' && feed.description === 'News & more', 'RSS 实体解码', JSON.stringify(feed));
    check(feed.items.length === 1 && feed.items[0].title === 'A <b>', 'RSS item 标题');
    check(feed.items[0].description === 'hello & world', 'CDATA + HTML 标签清理', feed.items[0].description);
    check(feed.items[0].link === 'https://x/a' && feed.items[0].publishedAt === 'Mon, 01 Jan 2026', 'RSS link/pubDate');

    const atomFeed = toolText(await client.call('fetchFeed', { url: 'https://feed.test/atom' }));
    check(atomFeed.title === 'Atom Feed' && atomFeed.description === 'sub', 'Atom feed 元数据');
    check(atomFeed.items[0].link === 'https://x/e1' && atomFeed.items[0].publishedAt === '2026-01-02T00:00:00Z',
      'Atom link/updated');

    let rejected = false;
    try { await client.call('fetchFeed', { url: 'http://insecure.test/rss' }); } catch (err) {
      rejected = String(err.message).includes('https');
    }
    check(rejected, '拒绝非 https URL');
  } finally {
    client.close();
  }
}

async function testBackup() {
  console.log('== backup ==');
  const manifest = manifestOf('backup');
  const client = new PluginClient(join(plugins_root, 'backup', 'bin', 'backup.mjs'));
  try {
    const files = new Map([
      ['a.txt', 'alpha'],
      ['dir/b.txt', 'beta'],
    ]);
    let written = null;
    client.handlers['zilt/fs'] = (params) => {
      if (params.op === 'read') {
        const data = files.get(params.path);
        if (data === undefined) throw new Error('NotFound');
        return { data_b64: b64(data), len: Buffer.byteLength(data) };
      }
      if (params.op === 'write') {
        written = { path: params.path, data: unb64(params.data_b64) };
        return { written: written.data.length };
      }
      if (params.op === 'list') {
        return {
          entries: [
            { name: 'old.json', kind: 'file', size: 12 },
            { name: 'sub', kind: 'dir', size: 0 },
          ],
        };
      }
      throw new Error('BadRequest');
    };

    const { tools } = await client.initialize();
    check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifest).sort()),
      'tools/list 与 manifest provides 一致');

    const result = toolText(await client.call('createBackup', { paths: ['a.txt', 'dir/b.txt'], name: 'snap' }));
    check(result.path === 'backups/snap.json' && result.files === 2 && result.bytes > 0, 'createBackup 返回');
    check(written?.path === 'backups/snap.json', '归档写入 appData/backups');
    const archive = JSON.parse(written?.data || '{}');
    check(archive.version === 1 && archive.files.length === 2 &&
      unb64(archive.files[0].data_b64) === 'alpha' && archive.files[1].path === 'dir/b.txt',
      '归档结构与内容');

    const list = toolText(await client.call('listBackups', {}));
    check(list.backups.length === 1 && list.backups[0].path === 'backups/old.json' && list.backups[0].bytes === 12,
      'listBackups 仅文件');

    let rejected = false;
    try { await client.call('createBackup', { paths: ['../escape'] }); } catch (err) {
      rejected = String(err.message).includes('invalid path');
    }
    check(rejected, '拒绝越界路径');
    let rejectedBackslash = false;
    try { await client.call('createBackup', { paths: ['a\\b'] }); } catch (err) {
      rejectedBackslash = String(err.message).includes('invalid path');
    }
    check(rejectedBackslash, '拒绝反斜杠路径');
  } finally {
    client.close();
  }
}

function testStaticGuards() {
  console.log('== static guards ==');
  const banned = [
    [/\bfetch\s*\(/, 'fetch('],
    [/node:(fs|http|https|net|child_process)/, 'node:http(s)/fs/child_process'],
    [/\brequire\s*\(\s*['"](fs|http|https|child_process)['"]\s*\)/, 'require(fs/http)'],
    [/\bexecSync\b|\bspawn\s*\(/, 'exec/spawn'],
  ];
  for (const name of ['github', 'llm', 'rss', 'backup']) {
    const dir = join(plugins_root, name, 'bin');
    for (const file of readdirSync(dir).filter((entry) => entry.endsWith('.mjs'))) {
      // 注释里会提到被禁 API（说明性文字），扫描前去掉行注释。
      const source = readFileSync(join(dir, file), 'utf8').replace(/\/\/[^\n]*/g, '');
      for (const [pattern, label] of banned) {
        check(!pattern.test(source), `${name}/${file} 不含 ${label}`);
      }
    }
    const fixturePath = join(plugins_root, name, 'zilt-plugin.test.json');
    check(existsSync(fixturePath), `${name} 有 zilt-plugin.test.json`);
    if (existsSync(fixturePath)) {
      const fixture = JSON.parse(readFileSync(fixturePath, 'utf8'));
      check(Array.isArray(fixture.calls) && fixture.calls.length > 0, `${name} fixture 有 calls`);
    }
  }
}

const tests = [testGithub, testLlm, testRss, testBackup];
for (const test of tests) {
  try {
    await test();
  } catch (err) {
    check(false, `${test.name} 未捕获异常`, String(err?.stack || err));
  }
}
testStaticGuards();

console.log('');
if (failures.length === 0) {
  console.log('official plugins: all passed');
  process.exit(0);
}
console.log(`official plugins: ${failures.length} failure(s)`);
process.exit(1);
