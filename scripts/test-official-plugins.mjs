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

function testStaticGuards() {
  console.log('== static guards ==');
  const banned = [
    [/\bfetch\s*\(/, 'fetch('],
    [/node:(fs|http|https|net|child_process)/, 'node:http(s)/fs/child_process'],
    [/\brequire\s*\(\s*['"](fs|http|https|child_process)['"]\s*\)/, 'require(fs/http)'],
    [/\bexecSync\b|\bspawn\s*\(/, 'exec/spawn'],
  ];
  const names = officialNames();
  check(names.length >= 10, `官方插件数量 >= 10（当前 ${names.length}）`);
  for (const name of names) {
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
    check(existsSync(join(plugins_root, name, 'README.md')), `${name} 有 README.md`);
  }
}

const tests = [testGithub, testLlm, testRss, testBackup, testV0131Plugins];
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
