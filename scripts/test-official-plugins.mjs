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
    // `.mjs` / `.js` 走 Node 运行时；其他路径视为原生可执行文件直接 spawn。
    const isNodeScript = script.endsWith('.mjs') || script.endsWith('.js');
    const cmd = isNodeScript ? process.execPath : script;
    const args = isNodeScript ? [script] : [];
    this.child = spawn(cmd, args, {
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

function officialNames() {
  return readdirSync(plugins_root, { withFileTypes: true })
    .filter((entry) => entry.isDirectory() && !entry.name.startsWith('.'))
    .map((entry) => entry.name)
    .filter((name) => existsSync(join(plugins_root, name, 'zilt-plugin.json')))
    .sort();
}

async function testV0131Plugins() {
  console.log('== v0.13.1 official plugins ==');

  // markdown：HTML 转义 + 不安全链接拦截 + 去标记 / lint
  {
    const client = new PluginClient(join(plugins_root, 'markdown', 'bin', 'markdown.mjs'));
    try {
      const { tools } = await client.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('markdown')).sort()),
        'markdown tools/list 与 manifest 一致');
      const rendered = toolText(await client.call('renderMarkdown', {
        text: '# Hi\n\n**bold** [ok](https://zilt.dev/a) and [bad](javascript:alert(1)) <script>',
      }));
      check(rendered.html.includes('<h1>Hi</h1>') && rendered.html.includes('<strong>bold</strong>'),
        'markdown 标题与粗体渲染');
      check(!rendered.html.includes('<script>') && rendered.html.includes('&lt;script&gt;'), 'markdown HTML 转义');
      check(!rendered.html.includes('javascript:') && rendered.links[1].blocked === true && rendered.links[1].url === null,
        'markdown 拦截不安全链接');
      check(rendered.links.length === 2 && rendered.links[0].url === 'https://zilt.dev/a',
        'markdown 安全链接保留');
      const stripped = toolText(await client.call('stripMarkdown', { text: '**bold** and `code`' }));
      check(stripped.text === 'bold and code', 'markdown stripMarkdown');
      const lint = toolText(await client.call('lintMarkdown', { text: '```js\nunclosed' }));
      check(lint.ok === false && lint.issues.some((i) => i.code === 'unclosed-fence'), 'markdown lint 未闭合代码块');
      const deep = await client.call('renderMarkdown', { text: '**'.repeat(8000) + 'x' + '**'.repeat(8000) });
      const deepText = toolText(deep);
      check(typeof deepText.html === 'string' && deepText.html.includes('x') && deepText.html.length < 40000,
        '审计：markdown 大输入输出有界（32001 字符嵌套标记不失控展开）', deepText.html.length);
      const nested = toolText(await client.call('renderMarkdown', { text: '**a *b* c**' }));
      check(nested.html === '<p><strong>a <em>b</em> c</strong></p>',
        'markdown 嵌套强调最多两层且渲染正确（解析器天然有界，无深层递归）', nested.html);
    } finally { client.close(); }
  }

  // crypto：SHA-256 / HMAC / 编解码标准向量
  {
    const client = new PluginClient(join(plugins_root, 'crypto', 'bin', 'crypto.mjs'));
    try {
      const { tools } = await client.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('crypto')).sort()),
        'crypto tools/list 与 manifest 一致');
      const digest = toolText(await client.call('sha256', { text: 'abc' }));
      check(digest.hex === 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        'crypto SHA-256 标准向量');
      const mac = toolText(await client.call('hmac', { key: 'key', text: 'The quick brown fox jumps over the lazy dog' }));
      check(mac.hex === 'f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8',
        'crypto HMAC-SHA-256 标准向量');
      const enc = toolText(await client.call('encode', { data: '616263', from: 'hex', to: 'base64' }));
      check(enc.data === 'YWJj', 'crypto encode hex->base64');
      const rnd = toolText(await client.call('randomBytes', { bytes: 16 }));
      check(rnd.hex.length === 32 && rnd.bytes === 16, 'crypto randomBytes 长度');
      let rejected = false;
      try { await client.call('encode', { data: 'zz', from: 'hex' }); } catch (err) {
        rejected = String(err.message).includes('invalid hex input');
      }
      check(rejected, 'crypto 拒绝非法 hex');
    } finally { client.close(); }
  }

  // cron：5 字段解析与 UTC 下次运行
  {
    const client = new PluginClient(join(plugins_root, 'cron', 'bin', 'cron.mjs'));
    try {
      const { tools } = await client.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('cron')).sort()),
        'cron tools/list 与 manifest 一致');
      const parsed = toolText(await client.call('parseExpression', { expression: '*/15 9-17 * * MON-FRI' }));
      check(parsed.fields.minute.join(',') === '0,15,30,45' && parsed.fields.dayOfWeek.join(',') === '1,2,3,4,5',
        'cron 步长/范围/星期名解析');
      const runs = toolText(await client.call('nextRuns', {
        expression: '0 12 * * *', from: '2026-01-01T00:00:00Z', count: 2,
      }));
      check(runs.runs.join(',') === '2026-01-01T12:00:00.000Z,2026-01-02T12:00:00.000Z',
        'cron UTC nextRuns 确定性');
      let rejected = false;
      try { await client.call('parseExpression', { expression: '60 * * * *' }); } catch (err) {
        rejected = String(err.message).includes('out of range');
      }
      check(rejected, 'cron 拒绝越界字段');
      let badRange = false;
      try { await client.call('parseExpression', { expression: '1-2-3 * * * *' }); } catch (err) {
        badRange = String(err.message).includes('invalid cron range');
      }
      check(badRange, '审计：cron 拒绝 1-2-3 三段范围');
    } finally { client.close(); }
  }

  // archive：经 zilt/fs 的 store-only ZIP 创建与检视
  {
    const client = new PluginClient(join(plugins_root, 'archive', 'bin', 'archive.mjs'));
    const files = new Map();
    try {
      const { tools } = await client.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('archive')).sort()),
        'archive tools/list 与 manifest 一致');
      client.handlers['zilt/fs'] = (params) => {
        if (params.op === 'write') { files.set(params.path, params.data_b64); return { written: params.data_b64.length }; }
        if (params.op === 'read') {
          const data = files.get(params.path);
          if (data === undefined) throw new Error('NotFound');
          return { data_b64: data, len: Buffer.from(data, 'base64').length };
        }
        throw new Error('BadRequest');
      };
      const created = toolText(await client.call('createZip', {
        files: [{ path: 'a.txt', text: 'alpha' }, { path: 'dir/b.txt', text: 'beta' }],
        name: 'demo.zip', mtime: '2026-01-01T00:00:00Z',
      }));
      check(created.path === 'archives/demo.zip' && created.entries === 2 && created.bytes > 100,
        'archive createZip 返回与落盘路径');
      const zip = Buffer.from(files.get('archives/demo.zip'), 'base64');
      check(zip.readUInt32LE(0) === 0x04034b50 && zip.readUInt32LE(zip.length - 22) === 0x06054b50,
        'archive ZIP local/EOCD 魔数');
      const inspected = toolText(await client.call('inspectZip', { path: 'archives/demo.zip' }));
      check(inspected.count === 2 && inspected.bytes === created.bytes &&
        inspected.entries[0].path === 'a.txt' && inspected.entries[0].size === 5 &&
        inspected.entries[0].crc32 === 'd0e0396a' && inspected.entries[1].path === 'dir/b.txt' &&
        inspected.entries[1].crc32 === '8f910463' && inspected.entries.every((e) => e.method === 0),
        'archive inspectZip 中央目录与 CRC32', JSON.stringify(inspected));
      let rejected = false;
      try { await client.call('createZip', { files: [{ path: '../escape', text: 'x' }] }); } catch (err) {
        rejected = String(err.message).includes('invalid path');
      }
      check(rejected, 'archive 拒绝越界路径');
      let badTime = false;
      try { await client.call('createZip', { files: [{ path: 'a.txt', text: 'x' }], mtime: 'not-a-date' }); } catch (err) {
        badTime = String(err.message).includes('invalid mtime');
      }
      check(badTime, '审计：archive 拒绝非法 mtime（不触发 RangeError）');
      let badType = false;
      try { await client.call('createZip', { files: [{ path: 'a.txt', text: 'x' }], mtime: true }); } catch (err) {
        badType = String(err.message).includes('invalid mtime');
      }
      check(badType, '审计：archive 拒绝非字符串/数字 mtime（不静默变成 1970）');
      const nullTime = toolText(await client.call('createZip', {
        files: [{ path: 'null.txt', text: 'n' }], name: 'null.zip', mtime: null,
      }));
      check(nullTime.entries === 1 && nullTime.path === 'archives/null.zip',
        'archive mtime: null 视作未传（使用当前时间）', JSON.stringify(nullTime));
    } finally { client.close(); }
  }

  // diff：LCS 统一 diff 与 JSON 结构差异
  {
    const client = new PluginClient(join(plugins_root, 'diff', 'bin', 'diff.mjs'));
    try {
      const { tools } = await client.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('diff')).sort()),
        'diff tools/list 与 manifest 一致');
      const d = toolText(await client.call('diffLines', { left: 'a\nb\nc\n', right: 'a\nx\nc\n', context: 0 }));
      check(d.added === 1 && d.removed === 1 && d.hunks === 1 && d.unified === '@@ -2,1 +2,1 @@\n-b\n+x',
        'diffLines 统一 diff 文本', d.unified);
      const j = toolText(await client.call('diffJson', { left: { a: 1, b: 2 }, right: { a: 1, b: 3 } }));
      check(j.equal === false && j.changes.length === 1 && j.changes[0].path === 'b' &&
        j.changes[0].before === 2 && j.changes[0].after === 3, 'diffJson 变更路径');
      const ins = toolText(await client.call('diffLines', { left: 'a\n', right: 'x\na\n', context: 0 }));
      check(ins.unified === '@@ -0,0 +1,1 @@\n+x', '审计：diff 纯插入 hunk 起始行为 -0,0 +1,1', ins.unified);
    } finally { client.close(); }
  }

  // upload：分块计划 + 经 zilt/http 的分块上传编排
  {
    const client = new PluginClient(join(plugins_root, 'upload', 'bin', 'upload.mjs'));
    const payload = Buffer.from('0123456789', 'utf8');
    const posts = [];
    try {
      const { tools } = await client.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('upload')).sort()),
        'upload tools/list 与 manifest 一致');
      client.handlers['zilt/fs'] = () => ({ data_b64: payload.toString('base64'), len: payload.length });
      client.handlers['zilt/http'] = (params) => {
        posts.push(params);
        return { status: 204, body_b64: '', len: 0 };
      };
      const plan = toolText(await client.call('planUpload', { path: 'data/a.bin', totalBytes: 10, chunkSize: 4 }));
      check(plan.chunks === 3 && plan.offsets.join(',') === '0,4,8', 'upload planUpload 分块偏移');
      const up = toolText(await client.call('uploadFile', {
        url: 'https://upload.test/put', path: 'data/a.bin', chunkSize: 4,
      }));
      check(up.chunks === 3 && up.bytes === 10 && up.statuses.map((s) => s.offset).join(',') === '0,4,8',
        'uploadFile 分块数量与偏移');
      const joined = Buffer.concat(posts.map((p) => Buffer.from(p.body_b64, 'base64'))).toString('utf8');
      check(joined === '0123456789' && posts[1].headers['X-Zilt-Upload-Total'] === '10' &&
        posts[1].headers['X-Zilt-Upload-Name'] === 'a.bin', 'uploadFile 分块内容与头');
      check(toolText(await client.call('status', {})).capabilities.includes('https-only'), 'upload status 能力');
      let rejected = false;
      try { await client.call('uploadFile', { url: 'http://insecure.test/', path: 'data/a.bin' }); } catch (err) {
        rejected = String(err.message).includes('https');
      }
      check(rejected, 'upload 拒绝非 HTTPS');
      let credsRejected = false;
      try { await client.call('uploadFile', { url: 'https://user:pass@upload.test/x', path: 'data/a.bin' }); } catch (err) {
        credsRejected = String(err.message).includes('credentials');
      }
      check(credsRejected, '审计：upload 拒绝 URL 内嵌凭据');
    } finally { client.close(); }
  }
}

function resolveTestEntry(name) {
  const m = manifestOf(name);
  const plat = process.platform === 'win32' ? 'windows' : (process.platform === 'darwin' ? 'macos' : 'linux');
  const rel = m.entry[plat];
  if (!rel) throw new Error(`插件 ${name} 无当前平台 entry`);
  if (rel.endsWith('.mjs') || rel.endsWith('.js')) return join(plugins_root, name, rel);
  // 原生二进制入口：优先使用 `zig build` 安装好的目录，其次源码目录下的构建产物。
  const candidates = [
    join(root, 'zig-out', 'plugins', 'official', name, rel),
    join(plugins_root, name, rel),
  ];
  for (const c of candidates) if (existsSync(c)) return c;
  throw new Error(`插件 ${name} 的原生二进制尚未构建（已查找 ${candidates.join(', ')}），请先运行 zig build`);
}

async function testVault() {
  console.log('== vault（Zig 原生插件） ==');
  const files = new Map(); // 模拟宿主 appData 内存文件系统
  const makeClient = () => {
    const c = new PluginClient(resolveTestEntry('vault'));
    c.handlers['zilt/fs'] = (params) => {
      if (params.scope !== 'appData') throw new Error('ScopeDenied');
      if (params.op === 'read') {
        if (!files.has(params.path)) throw new Error('NotFound');
        const buf = files.get(params.path);
        return { data_b64: buf.toString('base64'), len: buf.length };
      }
      if (params.op === 'write') {
        const buf = Buffer.from(params.data_b64, 'base64');
        files.set(params.path, buf);
        return { written: buf.length };
      }
      throw new Error('BadRequest');
    };
    return c;
  };

  const expectErr = async (promise, want, label) => {
    let got = null;
    try { await promise; } catch (err) { got = String(err?.message || err); }
    check(got !== null && got.includes(want), label, `got=${got}`);
  };

  const client = makeClient();
  try {
    const { tools } = await client.initialize();
    check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('vault')).sort()),
      'vault tools/list 与 manifest 一致');

    const st0 = toolText(await client.call('status', {}));
    check(st0.locked === true && st0.keyCount === 0, 'vault 初始状态为锁定');
    await expectErr(client.call('set', { key: 'a', value: 'b' }), 'VaultLocked', 'vault 锁定状态下写操作拒绝');

    // 路径逃逸与参数负向（不触发文件写入）
    await expectErr(client.call('create', { path: '../escape', password: 'password-123456' }), 'InvalidPath', 'vault 拒绝 .. 路径逃逸');
    await expectErr(client.call('create', { path: '/abs', password: 'password-123456' }), 'InvalidPath', 'vault 拒绝绝对路径');
    await expectErr(client.call('create', { path: 'bad\\name', password: 'password-123456' }), 'InvalidPath', 'vault 拒绝反斜杠路径');
    await expectErr(client.call('create', { path: 'x', password: '123' }), 'WeakPassword', 'vault 拒绝弱口令');

    // 创建并写入
    const created = toolText(await client.call('create', { path: 'main', password: 'password-123456' }));
    check(created.ok === true && created.path === 'vaults/main.vault.json', 'vault create 创建保险库', JSON.stringify(created));
    await expectErr(client.call('create', { path: 'main', password: 'password-123456' }), 'AlreadyExists', 'vault create 默认拒绝覆盖已存在库');

    const secretVal = 'sk-secret-超敏感Token-🚀-987654';
    toolText(await client.call('set', { key: 'api_key', value: secretVal }));
    toolText(await client.call('set', { key: 'zeta', value: 'last' }));
    toolText(await client.call('set', { key: 'alpha', value: 'first' }));

    const stored = files.get('vaults/main.vault.json');
    check(!!stored && stored.toString('utf8').includes('"format":"zilt-vault"'), 'vault 快照已写入宿主代理文件系统');
    check(!!stored && !stored.toString('latin1').includes(Buffer.from(secretVal).toString('latin1')) &&
      !stored.toString('utf8').includes('api_key'), '审计：vault 落盘密文不含明文键名与值');

    // get 不存在键与 keys 排序
    const missing = toolText(await client.call('get', { key: 'nope' }));
    check(missing.found === false && missing.value === null, 'vault get 不存在键返回 found:false');
    const keys = toolText(await client.call('keys', {}));
    check(JSON.stringify(keys.keys) === JSON.stringify(['alpha', 'api_key', 'zeta']), 'vault keys 字典序返回');

    // delete 幂等与立即落盘
    const del1 = toolText(await client.call('delete', { key: 'zeta' }));
    const del2 = toolText(await client.call('delete', { key: 'zeta' }));
    check(del1.deleted === true && del2.deleted === false, 'vault delete 幂等语义');

    // 跨进程持久化恢复（关闭当前进程，重启新插件进程读取同一文件）
    client.close();
    await new Promise((r) => setTimeout(r, 150));
    const c2 = makeClient();
    try {
      await c2.initialize();
      await expectErr(c2.call('open', { path: 'main', password: 'wrong-password-000' }), 'AuthenticationFailed', 'vault 错误口令拒绝认证');
      const opened = toolText(await c2.call('open', { path: 'main', password: 'password-123456' }));
      check(opened.ok === true && opened.keys === 2, 'vault 跨进程口令打开恢复键数');
      const got = toolText(await c2.call('get', { key: 'api_key' }));
      check(got.found === true && got.value === secretVal, 'vault 跨进程恢复 Unicode 原值一致');

      // 篡改磁盘密文一个字节后 lock + open 必须认证失败
      await c2.call('lock', {});
      const origBuf = files.get('vaults/main.vault.json');
      const tampered = Buffer.from(origBuf);
      // 找到 data_b64 里的内容翻一个字符（通过解码 JSON 修改）
      const envObj = JSON.parse(origBuf.toString('utf8'));
      const db = envObj.cipher.data_b64;
      envObj.cipher.data_b64 = (db[0] === 'A' ? 'B' : 'A') + db.slice(1);
      files.set('vaults/main.vault.json', Buffer.from(JSON.stringify(envObj), 'utf8'));
      await expectErr(c2.call('open', { path: 'main', password: 'password-123456' }), 'AuthenticationFailed', 'vault 篡改密文后拒绝认证');
      // 恢复原文件
      files.set('vaults/main.vault.json', origBuf);
      void tampered;

      // 全部宿主调用均为受管反向代理（零直连）
      check(c2.hostCalls.length > 0 && c2.hostCalls.every((h) => h.method === 'zilt/fs'),
        'vault 所有宿主反向请求均走 zilt/fs 代理');
    } finally { c2.close(); }
  } finally { client.close(); }
}

function attachMockFs(client, files) {
  client.handlers['zilt/fs'] = (params) => {
    if (params.scope !== 'appData') throw new Error('ScopeDenied');
    if (params.op === 'read') {
      const buf = files.get(params.path);
      if (buf === undefined) throw new Error('NotFound');
      return { data_b64: buf.toString('base64'), len: buf.length };
    }
    if (params.op === 'write') {
      const buf = Buffer.from(params.data_b64, 'base64');
      files.set(params.path, buf);
      return { written: buf.length };
    }
    if (params.op === 'list') {
      const prefix = params.path ? params.path.replace(/\/+$/, '') + '/' : '';
      const entries = [];
      for (const [key, val] of files) {
        if (prefix && !key.startsWith(prefix)) continue;
        const rest = key.slice(prefix.length);
        if (!rest || rest.includes('/')) continue;
        entries.push({ name: rest, kind: 'file', size: val.length });
      }
      return { entries };
    }
    throw new Error('BadRequest');
  };
}

async function expectReject(promise, needle, label) {
  let got = null;
  try { await promise; } catch (err) { got = String(err?.message || err); }
  check(got !== null && got.includes(needle), label, `got=${got}`);
}

async function testNewNativePlugins() {
  console.log('== v1.0.2 新增原生官方插件（19 个纯 Zig） ==');

  // uuid
  {
    const c = new PluginClient(resolveTestEntry('uuid'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('uuid')).sort()), 'uuid tools/list 与 manifest 一致');
      const g4 = toolText(await c.call('generate', { count: 2 }));
      check(g4.count === 2 && g4.uuids.every((u) => /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(u)), 'uuid v4 格式与数量');
      const g7 = toolText(await c.call('generate', { version: 7 }));
      check(/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(g7.uuids[0]), 'uuid v7 版本位');
      const v = toolText(await c.call('validate', { uuid: '550e8400-e29b-41d4-a716-446655440000' }));
      check(v.valid === true && v.version === 4 && v.variant === 'RFC4122', 'uuid validate');
      await expectReject(c.call('generate', { version: 3 }), 'InvalidArgs', 'uuid 拒绝非法版本');
    } finally { c.close(); }
  }

  // path-tools
  {
    const c = new PluginClient(resolveTestEntry('path-tools'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('path-tools')).sort()), 'path-tools tools/list 与 manifest 一致');
      const n = toolText(await c.call('normalize', { path: 'C:/Users/../Windows//Tmp/', style: 'windows' }));
      check(n.path === 'C:\\Windows\\Tmp', 'path-tools windows normalize', n.path);
      const sp = toolText(await c.call('split', { path: 'dir/file.tar.gz' }));
      check(sp.dir === 'dir' && sp.stem === 'file.tar' && sp.ext === '.gz', 'path-tools split');
      const sf = toolText(await c.call('sanitizeFilename', { name: '../a:b?.txt' }));
      check(sf.name === 'a_b_.txt', 'path-tools sanitizeFilename', sf.name);
      const sr = toolText(await c.call('isSafeRelative', { path: '../x' }));
      check(sr.safe === false && sr.reason === 'dot_segment', 'path-tools isSafeRelative');
      await expectReject(c.call('normalize', { path: '' }), 'InvalidPath', 'path-tools 拒绝空路径');
    } finally { c.close(); }
  }

  // color
  {
    const c = new PluginClient(resolveTestEntry('color'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('color')).sort()), 'color tools/list 与 manifest 一致');
      const p = toolText(await c.call('parse', { value: '#f00' }));
      check(p.r === 255 && p.g === 0 && p.b === 0 && p.a === 255 && p.hex === '#ff0000', 'color parse hex');
      const f = toolText(await c.call('format', { value: 'rgb(255, 0, 0)', format: 'hsl' }));
      check(f.value === 'hsl(0, 100%, 50%)', 'color format hsl', f.value);
      const ct = toolText(await c.call('contrast', { foreground: '#fff', background: '#000' }));
      check(ct.ratio >= 20.9 && ct.wcagAAA === true, 'color contrast 黑白 21:1');
      await expectReject(c.call('parse', { value: 'rgb(300,0,0)' }), 'InvalidColor', 'color 拒绝越界分量');
    } finally { c.close(); }
  }

  // validate
  {
    const c = new PluginClient(resolveTestEntry('validate'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('validate')).sort()), 'validate tools/list 与 manifest 一致');
      check(toolText(await c.call('email', { value: 'user@example.com' })).valid === true, 'validate email 正例');
      check(toolText(await c.call('email', { value: 'bad@@example.com' })).valid === false, 'validate email 负例');
      const u = toolText(await c.call('url', { value: 'https://example.com:8443/a' }));
      check(u.valid === true && u.scheme === 'https' && u.host === 'example.com' && u.port === 8443, 'validate url 解析');
      check(toolText(await c.call('luhn', { value: '4111 1111 1111 1111' })).valid === true, 'validate luhn 正例');
      check(toolText(await c.call('json', { value: '{bad' })).valid === false, 'validate json 负例');
    } finally { c.close(); }
  }

  // mime
  {
    const c = new PluginClient(resolveTestEntry('mime'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('mime')).sort()), 'mime tools/list 与 manifest 一致');
      const pngMagic = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).toString('base64');
      const d1 = toolText(await c.call('detect', { dataB64: pngMagic }));
      check(d1.mime === 'image/png' && d1.source === 'magic', 'mime 魔数识别 PNG');
      const d2 = toolText(await c.call('detect', { name: 'report.pdf' }));
      check(d2.mime === 'application/pdf' && d2.source === 'extension', 'mime 扩展名识别 PDF');
      const ct = toolText(await c.call('parseContentType', { header: 'Text/HTML; Charset=UTF-8; Boundary="a b"' }));
      check(ct.mime === 'text/html' && ct.params[0].name === 'charset' && ct.params[1].value === 'a b', 'mime parseContentType');
      await expectReject(c.call('parseContentType', { header: 'bad' }), 'InvalidContentType', 'mime 拒绝非法 Content-Type');
    } finally { c.close(); }
  }

  // text-utils
  {
    const c = new PluginClient(resolveTestEntry('text-utils'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('text-utils')).sort()), 'text-utils tools/list 与 manifest 一致');
      const st = toolText(await c.call('stats', { text: '你好 world\n' }));
      check(st.words === 2 && st.lines === 1 && st.chars === 9 && st.bytes === 13, 'text-utils stats', JSON.stringify(st));
      const cs = toolText(await c.call('case', { text: 'Hello World_foo', mode: 'snake' }));
      check(cs.text === 'hello_world_foo', 'text-utils case snake');
      const sl = toolText(await c.call('slugify', { text: 'Hello, Zilt World! 2026' }));
      check(sl.slug === 'hello-zilt-world-2026', 'text-utils slugify');
      const tr = toolText(await c.call('truncate', { text: '你好世界', max: 3, suffix: '..' }));
      check(tr.text === '你..' && tr.truncated === true, 'text-utils UTF-8 截断');
    } finally { c.close(); }
  }

  // dotenv
  {
    const c = new PluginClient(resolveTestEntry('dotenv'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('dotenv')).sort()), 'dotenv tools/list 与 manifest 一致');
      const p = toolText(await c.call('parse', { text: '# c\nexport A=1\nB="hi there\\nline2"\n' }));
      check(p.entries.length === 2 && p.entries[0].key === 'A' && p.entries[0].value === '1' && p.entries[1].value === 'hi there\nline2', 'dotenv parse 引号与转义');
      const s = toolText(await c.call('serialize', { values: { B: 'hello world', A: 1 } }));
      check(s.text === 'A=1\nB="hello world"\n', 'dotenv serialize 排序与引号');
      await expectReject(c.call('parse', { text: 'NO_EQUALS' }), 'InvalidDotenv', 'dotenv 拒绝非法行');
    } finally { c.close(); }
  }

  // semver
  {
    const c = new PluginClient(resolveTestEntry('semver'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('semver')).sort()), 'semver tools/list 与 manifest 一致');
      check(toolText(await c.call('satisfies', { version: '1.2.3', range: '^1.0.0' })).satisfies === true, 'semver satisfies caret');
      check(toolText(await c.call('satisfies', { version: '1.2.3', range: '~1.3.0' })).satisfies === false, 'semver satisfies tilde 不匹配');
      check(toolText(await c.call('compare', { a: '1.0.0-alpha', b: '1.0.0' })).result === -1, 'semver compare 预发布');
      check(toolText(await c.call('bump', { version: '1.2.3', part: 'minor' })).version === '1.3.0', 'semver bump');
      await expectReject(c.call('parse', { version: '01.2.3' }), 'InvalidVersion', 'semver 拒绝前导零');
    } finally { c.close(); }
  }

  // calculator
  {
    const c = new PluginClient(resolveTestEntry('calculator'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('calculator')).sort()), 'calculator tools/list 与 manifest 一致');
      const r1 = toolText(await c.call('eval', { expression: '1+2*3' }));
      check(r1.value === 7 && r1.formatted === '7', 'calculator 优先级');
      const r2 = toolText(await c.call('eval', { expression: 'sqrt(16) + max(2, 5)' }));
      check(r2.value === 9, 'calculator 函数');
      const r3 = toolText(await c.call('eval', { expression: '(1+2)^2' }));
      check(r3.value === 9, 'calculator 幂运算');
      await expectReject(c.call('eval', { expression: '1/0' }), 'DivisionByZero', 'calculator 除零');
    } finally { c.close(); }
  }

  // data-convert
  {
    const c = new PluginClient(resolveTestEntry('data-convert'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('data-convert')).sort()), 'data-convert tools/list 与 manifest 一致');
      const j = toolText(await c.call('csvToJson', { csv: 'a,b,c\n1,"x,y",true\n', typed: true }));
      check(j.count === 1 && j.rows[0].a === 1 && j.rows[0].b === 'x,y' && j.rows[0].c === true, 'data-convert csvToJson typed');
      const csv = toolText(await c.call('jsonToCsv', { json: '[{"a":1,"b":"he said \\"hi\\""}]', delimiter: ';' }));
      check(csv.csv === 'a;b\n1;"he said ""hi"""\n' && csv.rows === 1, 'data-convert jsonToCsv 转义');
      await expectReject(c.call('csvToJson', { csv: 'a,a\n1,2\n' }), 'InvalidCsv', 'data-convert 拒绝重复列');
    } finally { c.close(); }
  }

  // compress（含 zilt/fs 文件路径）
  {
    const files = new Map();
    const c = new PluginClient(resolveTestEntry('compress'));
    attachMockFs(c, files);
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('compress')).sort()), 'compress tools/list 与 manifest 一致');
      const gz = toolText(await c.call('gzip', { text: 'hello zilt compress' }));
      const back = toolText(await c.call('gunzip', { dataB64: gz.dataB64 }));
      check(unb64(back.dataB64) === 'hello zilt compress' && gz.outputBytes > 10, 'compress gzip/gunzip 往返');
      files.set('data/a.txt', Buffer.from('hello file'));
      const gzf = toolText(await c.call('gzipFile', { path: 'data/a.txt' }));
      check(gzf.outPath === 'data/a.txt.gz' && gzf.inputBytes === 10, 'compress gzipFile 默认输出名与字节数');
      check(files.has('data/a.txt.gz'), 'compress gzipFile 写入宿主 fs');
      const ungz = toolText(await c.call('gunzipFile', { path: 'data/a.txt.gz' }));
      check(ungz.outPath === 'data/a.txt' && files.get('data/a.txt').toString('utf8') === 'hello file', 'compress gunzipFile 还原文件');
      await expectReject(c.call('gunzip', { dataB64: b64('not gz') }), 'InvalidGzip', 'compress 拒绝非 gzip');
      await expectReject(c.call('gzipFile', { path: '../escape' }), 'InvalidPath', 'compress 拒绝逃逸路径');
    } finally { c.close(); }
  }

  // json-schema
  {
    const c = new PluginClient(resolveTestEntry('json-schema'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('json-schema')).sort()), 'json-schema tools/list 与 manifest 一致');
      const schema = {
        type: 'object', required: ['name', 'age'],
        properties: { name: { type: 'string', minLength: 2 }, age: { type: 'integer', minimum: 0 }, tags: { type: 'array', items: { type: 'string' } } },
      };
      check(toolText(await c.call('validate', { value: { name: 'zilt', age: 3, tags: ['a'] }, schema })).valid === true, 'json-schema 合法数据');
      const bad = toolText(await c.call('validate', { value: { name: 'z', age: -1, tags: [1] }, schema }));
      check(bad.valid === false && bad.errors.length === 3 && bad.errors[0].path === '$.name' && bad.errors[1].path === '$.age' && bad.errors[2].path === '$.tags[0]', 'json-schema 嵌套错误路径');
      await expectReject(c.call('validate', { value: 1, schema: 'bad' }), 'InvalidSchema', 'json-schema 拒绝非法 schema');
    } finally { c.close(); }
  }

  // template
  {
    const c = new PluginClient(resolveTestEntry('template'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('template')).sort()), 'template tools/list 与 manifest 一致');
      const r = toolText(await c.call('render', { template: 'Hi {{name}}, {{missing}}', data: { name: 'Zilt' } }));
      check(r.text === 'Hi Zilt, ' && r.missing.length === 1 && r.missing[0] === 'missing', 'template render 缺失跟踪');
      const esc = toolText(await c.call('render', { template: '{{x}}', data: { x: '<a&"\'>' }, escapeHtml: true }));
      check(esc.text === '&lt;a&amp;&quot;&#39;&gt;', 'template HTML 转义');
      const ph = toolText(await c.call('placeholders', { template: '{{b}} {{a}} {{b}}' }));
      check(JSON.stringify(ph.placeholders) === '["a","b"]', 'template placeholders 排序去重');
      await expectReject(c.call('render', { template: '{{nope}}', data: {}, strict: true }), 'MissingVariable', 'template 严格模式');
    } finally { c.close(); }
  }

  // datetime
  {
    const c = new PluginClient(resolveTestEntry('datetime'));
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('datetime')).sort()), 'datetime tools/list 与 manifest 一致');
      const p = toolText(await c.call('parse', { value: '2026-01-01T00:00:00Z' }));
      check(p.unix === 1767225600 && p.weekday === 'Thursday', 'datetime parse');
      const ad = toolText(await c.call('add', { unix: 1767225600, days: 1, hours: 1 }));
      check(ad.iso === '2026-01-02T01:00:00Z', 'datetime add');
      const df = toolText(await c.call('diff', { from: '2026-01-01T00:00:00Z', to: '2026-01-03T00:00:00Z', unit: 'days' }));
      check(df.value === 2 && df.seconds === 172800, 'datetime diff');
      await expectReject(c.call('parse', { value: '2025-02-29' }), 'InvalidDateTime', 'datetime 拒绝非闰年 2/29');
    } finally { c.close(); }
  }

  // image-info
  {
    const files = new Map();
    const png = Buffer.alloc(24);
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(png, 0);
    png.write('IHDR', 12, 'ascii');
    png.writeUInt32BE(100, 16);
    png.writeUInt32BE(50, 20);
    files.set('img/a.png', png);
    const c = new PluginClient(resolveTestEntry('image-info'));
    attachMockFs(c, files);
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('image-info')).sort()), 'image-info tools/list 与 manifest 一致');
      const p1 = toolText(await c.call('probe', { dataB64: png.toString('base64') }));
      check(p1.format === 'png' && p1.width === 100 && p1.height === 50 && p1.bytes === 24, 'image-info PNG 尺寸');
      const p2 = toolText(await c.call('probe', { path: 'img/a.png' }));
      check(p2.format === 'png' && p2.width === 100, 'image-info 经 zilt/fs 读取');
      await expectReject(c.call('probe', { dataB64: b64('hello') }), 'UnsupportedFormat', 'image-info 拒绝未知格式');
      await expectReject(c.call('probe', { path: '../x.png' }), 'InvalidPath', 'image-info 拒绝逃逸路径');
    } finally { c.close(); }
  }

  // notes
  {
    const files = new Map();
    const c = new PluginClient(resolveTestEntry('notes'));
    attachMockFs(c, files);
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('notes')).sort()), 'notes tools/list 与 manifest 一致');
      const w = toolText(await c.call('write', { name: 'demo', content: 'Alpha\nbeta ZILT\n' }));
      check(w.ok === true && w.path === 'notes/demo.md' && w.bytes === 16, 'notes write');
      const r = toolText(await c.call('read', { name: 'demo' }));
      check(r.content === 'Alpha\nbeta ZILT\n', 'notes read');
      const l = toolText(await c.call('list', {}));
      check(l.count === 1 && l.notes[0].name === 'demo', 'notes list');
      const s = toolText(await c.call('search', { query: 'zilt' }));
      check(s.count === 1 && s.matches[0].line === 2 && s.matches[0].text === 'beta ZILT', 'notes search 大小写不敏感');
      await expectReject(c.call('write', { name: 'demo', content: 'x', overwrite: false }), 'AlreadyExists', 'notes 拒绝覆盖');
      await expectReject(c.call('read', { name: 'nope' }), 'NoteNotFound', 'notes 不存在');
      await expectReject(c.call('write', { name: '../x', content: 'x' }), 'InvalidName', 'notes 拒绝逃逸名');
    } finally { c.close(); }
  }

  // webhook
  {
    const calls = [];
    const c = new PluginClient(resolveTestEntry('webhook'));
    c.handlers['zilt/http'] = (params) => {
      calls.push(params);
      return { status: 201, body_b64: b64('{"ok":true}'), len: 11 };
    };
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('webhook')).sort()), 'webhook tools/list 与 manifest 一致');
      const res = toolText(await c.call('postJson', {
        url: 'https://hooks.example.com/path', payload: { a: 1 }, headers: { 'X-Test': '1' },
      }));
      check(res.status === 201 && res.ok === true && res.body === '{"ok":true}', 'webhook postJson 返回');
      const req = calls.at(-1);
      check(req.method === 'POST' && req.url === 'https://hooks.example.com/path' &&
        JSON.parse(unb64(req.body_b64)).a === 1 && req.headers['Content-Type'] === 'application/json' &&
        req.headers['X-Test'] === '1' && req.headers['User-Agent'].startsWith('zilt-plugin-webhook'), 'webhook 请求构造');
      await expectReject(c.call('postJson', { url: 'http://insecure.test/', payload: {} }), 'InvalidUrl', 'webhook 拒绝 http');
      await expectReject(c.call('postJson', { url: 'https://hooks.example.com/x', payload: {}, headers: { Host: 'evil' } }), 'InvalidHeader', 'webhook 拒绝危险头');
    } finally { c.close(); }
  }

  // s3
  {
    const calls = [];
    const c = new PluginClient(resolveTestEntry('s3'), {
      ZILT_S3_ACCESS_KEY: 'AKIAIOSFODNN7EXAMPLE',
      ZILT_S3_SECRET_KEY: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
      ZILT_S3_REGION: 'us-east-1',
    });
    c.handlers['zilt/http'] = (params) => {
      calls.push(params);
      if (params.method === 'GET' && String(params.url).includes('list-type=2')) {
        const xml = '<ListBucketResult><IsTruncated>false</IsTruncated><Contents><Key>docs/a.txt</Key></Contents><Contents><Key>docs/b.txt</Key></Contents></ListBucketResult>';
        return { status: 200, body_b64: b64(xml), len: xml.length };
      }
      if (params.method === 'GET') {
        const data = Buffer.from('hello object');
        return { status: 200, body_b64: data.toString('base64'), len: data.length };
      }
      return { status: 200, body_b64: '', len: 0 };
    };
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('s3')).sort()), 's3 tools/list 与 manifest 一致');
      const sig = toolText(await c.call('signRequest', {
        url: 'https://examplebucket.s3.amazonaws.com/test.txt', region: 'us-east-1',
        accessKey: 'AKIAIOSFODNN7EXAMPLE', secretKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
        amzDate: '20130524T000000Z', headers: { Range: 'bytes=0-9' },
      }));
      check(sig.signature === 'f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41', 's3 AWS SigV4 官方测试向量');
      check(sig.headers.host === 'examplebucket.s3.amazonaws.com' && sig.signedHeaders === 'host;range;x-amz-content-sha256;x-amz-date', 's3 签名头集合');

      const list = toolText(await c.call('listObjects', {
        url: 'https://bucket.s3.us-east-1.amazonaws.com', prefix: 'docs/', maxKeys: 10, amzDate: '20260101T000000Z',
      }));
      check(list.ok === true && list.keys.join(',') === 'docs/a.txt,docs/b.txt' && list.truncated === false, 's3 listObjects 解析 XML');
      const listReq = calls.at(-1);
      check(String(listReq.url).includes('list-type=2') && String(listReq.url).includes('prefix=docs%2F') &&
        String(listReq.headers.Authorization).startsWith('AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20260101/us-east-1/s3/aws4_request'), 's3 listObjects 签名与查询');

      const put = toolText(await c.call('putObject', {
        url: 'https://bucket.s3.us-east-1.amazonaws.com/docs/new.txt', body: 'hello', contentType: 'text/plain', amzDate: '20260101T000000Z',
      }));
      check(put.ok === true && put.bytes === 5, 's3 putObject 返回');
      const putReq = calls.at(-1);
      check(putReq.method === 'PUT' && unb64(putReq.body_b64) === 'hello' && putReq.headers['content-type'] === 'text/plain', 's3 putObject 请求');

      const got = toolText(await c.call('getObject', {
        url: 'https://bucket.s3.us-east-1.amazonaws.com/docs/new.txt', amzDate: '20260101T000000Z',
      }));
      check(got.ok === true && got.bytes === 12 && unb64(got.dataB64) === 'hello object', 's3 getObject 返回 base64');
      await expectReject(c.call('signRequest', {
        url: 'http://insecure.example.com/x', region: 'us-east-1', accessKey: 'a', secretKey: 'b', amzDate: '20260101T000000Z',
      }), 'InvalidUrl', 's3 拒绝非 https URL');
    } finally { c.close(); }
  }

  // excel
  {
    const files = new Map();
    const rows = [['名称', '数量', 'flag'], ['Zilt & <插件>', 42, true], [null, 3.5, false]];
    const c = new PluginClient(resolveTestEntry('excel'));
    attachMockFs(c, files);
    try {
      const { tools } = await c.initialize();
      check(JSON.stringify(tools.sort()) === JSON.stringify(manifestCommands(manifestOf('excel')).sort()), 'excel tools/list 与 manifest 一致');
      const w = toolText(await c.call('writeXlsx', { rows, sheetName: 'Demo' }));
      check(w.sheet === 'Demo' && w.rows === 3 && w.cells === 9 && w.bytes > 200, 'excel writeXlsx 元数据');
      const r = toolText(await c.call('readXlsx', { dataB64: w.dataB64 }));
      check(r.sheet === 'Demo' && r.rowCount === 3 && r.colCount === 3 &&
        JSON.stringify(r.rows) === JSON.stringify([[ '名称', '数量', 'flag' ], ['Zilt & <插件>', 42, true], [null, 3.5, false]]), 'excel XLSX 往返（Unicode/转义/类型）');
      const wf = toolText(await c.call('writeXlsxFile', { rows, sheetName: 'FileSheet', path: 'sheets/demo.xlsx' }));
      check(wf.ok === true && files.has('sheets/demo.xlsx'), 'excel writeXlsxFile 写入宿主 fs');
      const rf = toolText(await c.call('readXlsxFile', { path: 'sheets/demo.xlsx' }));
      check(rf.sheet === 'FileSheet' && rf.rows[1][1] === 42, 'excel readXlsxFile 读取宿主 fs');
      await expectReject(c.call('writeXlsxFile', { rows, path: '../escape.xlsx' }), 'InvalidPath', 'excel 拒绝逃逸路径');
      await expectReject(c.call('readXlsx', { dataB64: b64('not a zip') }), 'InvalidXlsx', 'excel 拒绝损坏 zip');
    } finally { c.close(); }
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
  const names = officialNames();
  check(names.length >= 30, `官方插件数量 >= 30（当前 ${names.length}）`);
  for (const name of names) {
    const dir = join(plugins_root, name, 'bin');
    if (existsSync(dir)) {
      for (const file of readdirSync(dir).filter((entry) => entry.endsWith('.mjs'))) {
        // 注释里会提到被禁 API（说明性文字），扫描前去掉行注释。
        const source = readFileSync(join(dir, file), 'utf8').replace(/\/\/[^\n]*/g, '');
        for (const [pattern, label] of banned) {
          check(!pattern.test(source), `${name}/${file} 不含 ${label}`);
        }
      }
    }
    // 原生 Zig 插件：源码（去行注释）不得直连文件系统 / HTTP 网络 / socket 模块，必须走宿主代理。
    const srcDir = join(plugins_root, name, 'src');
    if (existsSync(srcDir)) {
      const zigBanned = [/std\.fs\b/, /std\.http\b/, /std\.net\b/];
      for (const zf of readdirSync(srcDir).filter((f) => f.endsWith('.zig'))) {
        const src = readFileSync(join(srcDir, zf), 'utf8').split('\n').map((l) => l.replace(/\/\/.*$/, '')).join('\n');
        for (const pat of zigBanned) check(!pat.test(src), `${name}/src/${zf} 不含裸文件/网络访问 ${pat}`);
      }
    }
    const fixturePath = join(plugins_root, name, 'zilt-plugin.test.json');
    check(existsSync(fixturePath), `${name} 有 zilt-plugin.test.json`);
    if (existsSync(fixturePath)) {
      const fixture = JSON.parse(readFileSync(fixturePath, 'utf8'));
      check(Array.isArray(fixture.calls) && fixture.calls.length > 0, `${name} fixture 有 calls`);
    }
    check(existsSync(join(plugins_root, name, 'README.md')), `${name} 有 README.md`);
  }
}

const tests = [testGithub, testLlm, testRss, testBackup, testV0131Plugins, testVault, testNewNativePlugins];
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
