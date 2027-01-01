# 官方插件目录

Zilt 官方插件精选集（`plugins/official/`）提供一批**零外部依赖、最小权限、全部经宿主代理访问资源**的可直接复用插件。当前索引收录 **30 个官方插件**：10 个 Node `.mjs` 插件 + 20 个纯 Zig 原生二进制插件（后者不依赖 Node 运行时）。

> 权威清单以仓库 [`plugins/official/INDEX.json`](https://github.com/WindChenhy/zilt/blob/main/plugins/official/INDEX.json) 与 [`plugins/official/README.md`](https://github.com/WindChenhy/zilt/blob/main/plugins/official/README.md) 为准（由 `node scripts/gen-official-index.mjs` 确定性生成，随版本扩充）；每个插件目录附带 `zilt-plugin.json`、`zilt-plugin.test.json` 与独立 README。

## 1. 插件一览

| 插件 | 分类 | 运行时 | 命令 | 权限（fs / http） | 说明 |
|---|---|---|---|---|---|
| `archive` | 文件与归档 | Node | `createZip` / `inspectZip` | `appData/**` / - | store-only ZIP 打包与检视（CRC32 校验） |
| `backup` | 文件与归档 | Node | `createBackup` / `listBackups` | `appData/**` / - | 把 appData 多个文件打包为 JSON 归档并列出现有归档 |
| `compress` | 文件与归档 | Zig | `gzip` / `gunzip` / `gzipFile` / `gunzipFile` / `status` | `appData/**` / - | gzip 内存与文件压缩/解压（有界防炸弹） |
| `excel` | 文件与归档 | Zig | `writeXlsx` / `writeXlsxFile` / `readXlsx` / `readXlsxFile` / `status` | `appData/**` / - | 最小 XLSX 读写（二维数组，无外部依赖） |
| `image-info` | 文件与归档 | Zig | `probe` / `status` | `appData/**` / - | PNG / JPEG / GIF / WebP / BMP 尺寸探测 |
| `notes` | 文件与归档 | Zig | `write` / `read` / `list` / `search` / `status` | `appData/**` / - | appData Markdown 笔记存取与全文搜索 |
| `upload` | 文件与归档 | Node | `planUpload` / `uploadFile` / `status` | `appData/**` / `https://**` | HTTPS 分块上传编排（分块计划 / 逐块上传） |
| `calculator` | 文本与数据 | Zig | `eval` | - / - | 算术表达式求值（括号 / 幂 / 常用函数） |
| `color` | 文本与数据 | Zig | `parse` / `format` / `contrast` | - / - | CSS 颜色解析/转换与 WCAG 对比度 |
| `cron` | 文本与数据 | Node | `parseExpression` / `nextRuns` | - / - | 5 字段 cron 解析与下次运行时间计算（UTC） |
| `crypto` | 文本与数据 | Node | `sha256` / `hmac` / `randomBytes` / `encode` | - / - | SHA-256、HMAC-SHA-256/512、随机字节与编解码 |
| `data-convert` | 文本与数据 | Zig | `jsonToCsv` / `csvToJson` | - / - | JSON 对象数组 ↔ CSV / TSV |
| `datetime` | 文本与数据 | Zig | `parse` / `format` / `add` / `diff` | - / - | UTC 日期时间解析 / 格式化 / 加减 / 差值 |
| `diff` | 文本与数据 | Node | `diffLines` / `diffJson` | - / - | 文本统一 diff（LCS 有界）与 JSON 结构差异 |
| `dotenv` | 文本与数据 | Zig | `parse` / `serialize` | - / - | `.env` 解析与确定性序列化 |
| `json-schema` | 文本与数据 | Zig | `validate` | - / - | JSON Schema 常用子集校验 |
| `markdown` | 文本与数据 | Node | `renderMarkdown` / `stripMarkdown` / `lintMarkdown` | - / - | 安全 HTML 渲染（转义 + 链接白名单）、去标记、检查 |
| `mime` | 文本与数据 | Zig | `detect` / `parseContentType` | - / - | 魔数/扩展名 MIME 识别与 Content-Type 解析 |
| `path-tools` | 文本与数据 | Zig | `normalize` / `split` / `sanitizeFilename` / `isSafeRelative` | - / - | 跨平台路径规范化 / 拆分 / 文件名清洗 / 安全校验 |
| `semver` | 文本与数据 | Zig | `parse` / `compare` / `satisfies` / `bump` | - / - | SemVer 2.0 解析、比较、范围满足与升级 |
| `template` | 文本与数据 | Zig | `render` / `placeholders` | - / - | 双花括号占位符模板渲染与 HTML 转义 |
| `text-utils` | 文本与数据 | Zig | `stats` / `case` / `slugify` / `truncate` | - / - | 文本统计、命名风格转换、slug 与 UTF-8 安全截断 |
| `uuid` | 文本与数据 | Zig | `generate` / `validate` | - / - | UUID v4 / v7 生成、解析与校验 |
| `validate` | 文本与数据 | Zig | `email` / `url` / `ipv4` / `hostname` / `luhn` / `json` | - / - | 常用格式校验 |
| `github` | 外部服务 | Node | `searchRepositories` / `getRepository` / `listIssues` | - / `https://api.github.com/**` | GitHub REST（可选 `GITHUB_TOKEN`） |
| `llm` | 外部服务 | Node | `chat` | - / `https://api.openai.com/**` | OpenAI 兼容 Chat Completions（`ZILT_LLM_API_KEY`） |
| `rss` | 外部服务 | Node | `fetchFeed` | - / `https://**` | RSS 2.0 / Atom 拉取与零依赖解析 |
| `s3` | 外部服务 | Zig | `signRequest` / `listObjects` / `putObject` / `getObject` / `status` | - / `https://**` | AWS SigV4 与 S3 对象存取（凭据读 `ZILT_S3_*`） |
| `webhook` | 外部服务 | Zig | `postJson` / `status` | - / `https://**` | HTTPS JSON POST（经 `zilt/http`） |
| `vault` | 安全与凭据 | Zig | `create` / `open` / `set` / `get` / `delete` / `keys` / `lock` / `status` | `appData/**` / - | 口令加密 KV 保险库（Argon2id + XChaCha20-Poly1305） |

**平台支持**：30 个插件在 Windows / macOS / Linux 桌面三端均为 `full`；iOS / Android 为 `none`（进程外插件仅支持桌面三端，20 个纯 Zig 原生插件移动端需要静态链接形态，当前提供桌面进程外插件）。

**运行时前提**：

- 10 个 Node `.mjs` 插件（`archive` / `backup` / `cron` / `crypto` / `diff` / `github` / `llm` / `markdown` / `rss` / `upload`）需要可用的 Node 运行时（Node ≥ 18.18）；宿主解析顺序：`ZILT_PLUGIN_NODE` → 宿主可执行文件旁 `runtimes/node/node`（或同级 `node`）→ 系统 PATH 的 `node`；
- 20 个纯 Zig 原生插件（`vault` / `s3` / `webhook` / `compress` / `excel` / `notes` / `image-info` / `data-convert` / `json-schema` / `template` / `mime` / `datetime` / `semver` / `dotenv` / `text-utils` / `path-tools` / `calculator` / `color` / `uuid` / `validate`）在框架仓库执行 `zig build` 后产物位于 `zig-out/plugins/official/<name>/bin/`，不依赖 Node。

## 2. 文本与数据（零权限，17 个）

纯本地计算插件，`permissions` 为空，不访问文件与网络。

### 2.1 解析、计算与校验

```js
// calculator：算术求值（括号 / 幂 / 常用函数）
await window.zilt.invoke('calculator.eval', { expression: 'sqrt(16) + max(2, 5)' });
// => { value: 9, formatted: '9' }；除零返回 DivisionByZero，语法错误返回 InvalidExpression

// color：CSS 颜色解析 / 格式转换 / WCAG 对比度
await window.zilt.invoke('color.parse', { value: '#f00' });
// => { r: 255, g: 0, b: 0, a: 255, hex: '#ff0000' }
await window.zilt.invoke('color.format', { value: 'rgb(255, 0, 0)', format: 'hsl' });
// => { format: 'hsl', value: 'hsl(0, 100%, 50%)' }
await window.zilt.invoke('color.contrast', { foreground: '#fff', background: '#000' });
// => { ratio: 约 21, wcagAA: true, wcagAAA: true, ... }

// uuid：v4 / v7 生成与校验
await window.zilt.invoke('uuid.generate', { version: 4, count: 2 });
// => { count: 2, uuids: [...] }；version 仅支持 4 / 7
await window.zilt.invoke('uuid.validate', { uuid: '550e8400-e29b-41d4-a716-446655440000' });
// => { valid: true, version: 4, variant: 'RFC4122', canonical: '...' }

// validate：邮箱 / URL / IPv4 / 主机名 / Luhn / JSON 格式校验
await window.zilt.invoke('validate.email', { value: 'user@example.com' }); // { valid: true }
await window.zilt.invoke('validate.url', { value: 'https://example.com:8443/a' });
// => { valid: true, scheme: 'https', host: 'example.com', port: 8443 }
await window.zilt.invoke('validate.luhn', { value: '4111 1111 1111 1111' }); // { valid: true }

// path-tools：跨平台路径规范化 / 拆分 / 文件名清洗 / 安全相对路径校验
await window.zilt.invoke('path-tools.normalize', { path: 'C:/Users/../Windows//Tmp/', style: 'windows' });
// => { path: 'C:\\Windows\\Tmp' }
await window.zilt.invoke('path-tools.split', { path: 'dir/file.tar.gz' });
// => { dir: 'dir', base: 'file.tar.gz', stem: 'file.tar', ext: '.gz' }
await window.zilt.invoke('path-tools.sanitizeFilename', { name: '../a:b?.txt' }); // { name: 'a_b_.txt' }
await window.zilt.invoke('path-tools.isSafeRelative', { path: '../x' }); // { safe: false, reason: 'dot_segment' }
```

### 2.2 时间、版本与结构化数据

```js
// datetime：UTC 解析 / 格式化 / 加减 / 差值
await window.zilt.invoke('datetime.parse', { value: '2026-01-01T00:00:00Z' });
// => { unix: 1767225600, iso: '2026-01-01T00:00:00Z', year: 2026, ..., weekday: 'Thursday' }
await window.zilt.invoke('datetime.add', { unix: 1767225600, days: 1, hours: 1 });
// => { unix: 1767315600, iso: '2026-01-02T01:00:00Z' }
await window.zilt.invoke('datetime.diff', { from: '2026-01-01T00:00:00Z', to: '2026-01-03T00:00:00Z', unit: 'days' });
// => { value: 2, seconds: 172800 }

// semver：SemVer 2.0 解析 / 比较 / 范围满足 / 升级
await window.zilt.invoke('semver.satisfies', { version: '1.2.3', range: '^1.0.0' }); // { satisfies: true }
await window.zilt.invoke('semver.compare', { a: '1.0.0-alpha', b: '1.0.0' }); // { result: -1 }
await window.zilt.invoke('semver.bump', { version: '1.2.3', part: 'minor' }); // { version: '1.3.0' }

// data-convert：JSON 对象数组 ↔ CSV / TSV
await window.zilt.invoke('data-convert.csvToJson', { csv: 'a,b,c\n1,"x,y",true\n', typed: true });
// => { rows: [{ a: 1, b: 'x,y', c: true }], count: 1, columns: ['a', 'b', 'c'] }
await window.zilt.invoke('data-convert.jsonToCsv', { json: '[{"a":1,"b":"he said \\"hi\\""}]', delimiter: ';' });
// => { csv: 'a;b\n1;"he said ""hi"""\n', rows: 1, columns: ['a', 'b'] }

// json-schema：JSON Schema 常用子集校验（type / required / properties / items / 长度与范围等）
await window.zilt.invoke('json-schema.validate', {
  value: { name: 'zilt', age: 3 },
  schema: { type: 'object', required: ['name', 'age'], properties: { name: { type: 'string' }, age: { type: 'integer' } } },
});
// => { valid: true, errors: [] }；失败时 errors 带 JSON 路径（如 $.age）

// dotenv：.env 解析与确定性序列化（按 key 排序）
await window.zilt.invoke('dotenv.parse', { text: 'export A=1\nB="hi there"\n' });
// => { entries: [{ key: 'A', value: '1' }, { key: 'B', value: 'hi there' }], keys: ['A', 'B'] }
await window.zilt.invoke('dotenv.serialize', { values: { B: 'hello world', A: 1 } });
// => { text: 'A=1\nB="hello world"\n' }

// template：{{a.b}} 占位符渲染（可 HTML 转义 / 严格模式）
await window.zilt.invoke('template.render', { template: 'Hi {{name}}, {{missing}}', data: { name: 'Zilt' } });
// => { text: 'Hi Zilt, ', missing: ['missing'] }；strict: true 时缺失变量返回 MissingVariable
await window.zilt.invoke('template.render', { template: '{{x}}', data: { x: '<a>' }, escapeHtml: true });
// => { text: '&lt;a&gt;', missing: [] }
await window.zilt.invoke('template.placeholders', { template: '{{b}} {{a}} {{b}}' }); // { placeholders: ['a', 'b'] }

// mime：魔数 / 扩展名识别与 Content-Type 解析
await window.zilt.invoke('mime.detect', { name: 'report.pdf' });
// => { mime: 'application/pdf', ext: 'pdf', source: 'extension' }
await window.zilt.invoke('mime.parseContentType', { header: 'Text/HTML; Charset=UTF-8; Boundary="a b"' });
// => { mime: 'text/html', params: [{ name: 'charset', value: 'UTF-8' }, { name: 'boundary', value: 'a b' }] }
```

### 2.3 文本处理

```js
// text-utils：文本统计 / 命名风格转换 / slugify / UTF-8 安全截断
await window.zilt.invoke('text-utils.stats', { text: '你好 world\n' });
// => { bytes: 13, chars: 9, words: 2, lines: 1 }
await window.zilt.invoke('text-utils.case', { text: 'Hello World_foo', mode: 'snake' });
// => { mode: 'snake', text: 'hello_world_foo' }
await window.zilt.invoke('text-utils.slugify', { text: 'Hello, Zilt World! 2026' });
// => { slug: 'hello-zilt-world-2026' }
await window.zilt.invoke('text-utils.truncate', { text: '你好世界', max: 3, suffix: '..' });
// => { text: '你..', truncated: true }
```

### 2.4 经典 Node 工具（cron / crypto / diff / markdown）

```js
// cron：解析表达式并计算接下来 2 次触发时间（UTC ISO）
const parsed = await window.zilt.invoke('cron.parseExpression', {
  expression: '*/15 9-17 * * MON-FRI',
});
const runs = await window.zilt.invoke('cron.nextRuns', {
  expression: '0 12 * * *',
  from: '2026-01-01T00:00:00Z',
  count: 2,
});
// => { expression: '0 12 * * *', count: 2, runs: ['2026-01-01T12:00:00.000Z', '2026-01-02T12:00:00.000Z'] }

// crypto：摘要 / HMAC / 随机字节 / 编解码
const digest = await window.zilt.invoke('crypto.sha256', { text: 'abc' });
// => { hex: 'ba7816bf...', base64: '...', bytes: 3 }
const rand = await window.zilt.invoke('crypto.randomBytes', { bytes: 32 });

// diff：文本统一 diff 与 JSON 结构差异
const d = await window.zilt.invoke('diff.diffLines', {
  left: 'a\nb\nc\n',
  right: 'a\nx\nc\n',
  context: 0,
});

// markdown：渲染安全 HTML、去标记、lint
const md = await window.zilt.invoke('markdown.renderMarkdown', {
  text: '# Hi\n\n[a](javascript:alert(1))',
});
// 危险链接被拦截：links[0].blocked === true，不安全 href 被移除
```

## 3. 文件与归档（`appData/**`，7 个）

所有文件读写都经反向 RPC `zilt/fs` 在 `appData` scope 内执行；路径拒绝绝对路径、`..` 穿越、反斜杠与盘符。

### 3.1 归档、备份与上传（Node）

```js
// archive：把文件打包为 appData/archives/<name>（store-only ZIP + CRC32）
const zip = await window.zilt.invoke('archive.createZip', {
  files: [{ path: 'notes/a.txt', text: 'hello' }],
  name: 'notes.zip',
});
// => { path: 'archives/notes.zip', entries: 1, bytes: ..., crc32_checked: true }
await window.zilt.invoke('archive.inspectZip', { path: 'archives/notes.zip' });

// backup：读取 appData 文件并写成 JSON 归档，或列出现有归档
await window.zilt.invoke('backup.createBackup', { paths: ['notes/a.txt'], name: 'daily' });
const backups = await window.zilt.invoke('backup.listBackups', {});

// upload：先算分块计划，再逐块 POST 到 HTTPS 地址
const plan = await window.zilt.invoke('upload.planUpload', {
  path: 'data/report.bin',
  totalBytes: 100,
  chunkSize: 64,
});
await window.zilt.invoke('upload.uploadFile', {
  url: 'https://upload.example.com/put',
  path: 'data/report.bin',
});
await window.zilt.invoke('upload.status', {});
```

`upload` 只接受 `https://`（拒绝内嵌凭据的 URL），按 `X-Zilt-Upload-Offset` / `X-Zilt-Upload-Total` / `X-Zilt-Upload-Name` 请求头逐块上传，单文件上限 64 MiB、块大小上限 16 MiB。

### 3.2 原生 Zig 文件插件（compress / excel / notes / image-info）

```js
// compress：gzip 压缩/解压（内存 ≤4 MiB 输入、≤8 MiB 输出；文件路径经 zilt/fs）
const gz = await window.zilt.invoke('compress.gzip', { text: 'hello zilt compress' });
// => { dataB64, inputBytes, outputBytes }
const back = await window.zilt.invoke('compress.gunzip', { dataB64: gz.dataB64 });
await window.zilt.invoke('compress.gzipFile', { path: 'data/a.txt' });
// => { outPath: 'data/a.txt.gz', inputBytes: 10, ... }（默认输出 <path>.gz）
await window.zilt.invoke('compress.gunzipFile', { path: 'data/a.txt.gz' });
// => { outPath: 'data/a.txt', ... }

// excel：最小 XLSX 读写（二维数组，≤10000 行 / ≤200 列 / ≤8 MiB）
const book = await window.zilt.invoke('excel.writeXlsx', {
  rows: [['名称', '数量'], ['Zilt', 42]],
  sheetName: 'Demo',
});
// => { dataB64, sheet: 'Demo', rows: 2, cells: 4, bytes }
await window.zilt.invoke('excel.readXlsx', { dataB64: book.dataB64 });
// => { sheet: 'Demo', rowCount, colCount, rows: [['名称', '数量'], ['Zilt', 42]] }
await window.zilt.invoke('excel.writeXlsxFile', { rows: [['a', 1]], sheetName: 'Sheet1', path: 'sheets/demo.xlsx' });
await window.zilt.invoke('excel.readXlsxFile', { path: 'sheets/demo.xlsx' });

// notes：appData/notes/<name>.md 存取、列表与按行全文搜索
await window.zilt.invoke('notes.write', { name: 'demo', content: 'Alpha\nbeta ZILT\n' });
// => { ok: true, path: 'notes/demo.md', bytes: 16 }；默认覆盖，传 overwrite: false 时已存在则返回 AlreadyExists
await window.zilt.invoke('notes.read', { name: 'demo' }); // => { content: '...' }
await window.zilt.invoke('notes.list', {}); // => { count, notes: [{ name, ... }] }
await window.zilt.invoke('notes.search', { query: 'zilt' }); // => { count, matches: [{ line, text }] }

// image-info：PNG / JPEG / GIF / WebP / BMP 尺寸探测（路径或 base64，≤16 MiB）
await window.zilt.invoke('image-info.probe', { path: 'img/a.png' });
// => { format: 'png', width: 100, height: 50, bytes: 24 }
await window.zilt.invoke('image-info.probe', { dataB64: '...' });
```

`compress` / `excel` / `notes` / `image-info` 均提供 `status` 命令返回能力与上限；错误名稳定（如 `InvalidPath`、`InvalidGzip`、`InvalidXlsx`、`AlreadyExists`、`NoteNotFound`、`UnsupportedFormat`）。

## 4. 外部服务（需网络权限，5 个）

网络访问全部经 `zilt/http`，受 manifest `permissions.http` 与宿主 ACL / 权限策略约束；官方插件不会绕过代理直连网络。

```js
// github：搜索仓库 / 读仓库信息 / 列 issue（可选环境变量 GITHUB_TOKEN 加 Authorization）
const repos = await window.zilt.invoke('github.searchRepositories', { query: 'zilt', perPage: 5 });
const issues = await window.zilt.invoke('github.listIssues', {
  owner: 'WindChenhy',
  repo: 'zilt',
  state: 'open',
});

// llm：OpenAI 兼容 chat（需设置 ZILT_LLM_API_KEY；可选 ZILT_LLM_MODEL / ZILT_LLM_BASE_URL）
const answer = await window.zilt.invoke('llm.chat', {
  messages: [{ role: 'user', content: '用一句话介绍 Zilt' }],
});

// rss：拉取并解析 RSS 2.0 / Atom（只接受 https://）
const feed = await window.zilt.invoke('rss.fetchFeed', {
  url: 'https://example.com/feed.xml',
  maxItems: 20,
});

// s3：AWS SigV4 与 S3 对象存取（凭据只读环境变量 ZILT_S3_ACCESS_KEY / ZILT_S3_SECRET_KEY / ZILT_S3_REGION，
//     可选 ZILT_S3_SESSION_TOKEN；listObjects / putObject / getObject 均经 zilt/http）
await window.zilt.invoke('s3.listObjects', {
  url: 'https://bucket.s3.us-east-1.amazonaws.com',
  prefix: 'docs/',
  maxKeys: 10,
});
// => { ok: true, keys: ['docs/a.txt', ...], truncated: false, ... }
await window.zilt.invoke('s3.putObject', {
  url: 'https://bucket.s3.us-east-1.amazonaws.com/docs/new.txt',
  body: 'hello',
  contentType: 'text/plain',
});
// => { ok: true, bytes: 5, ... }
await window.zilt.invoke('s3.getObject', {
  url: 'https://bucket.s3.us-east-1.amazonaws.com/docs/new.txt',
});
// => { ok: true, bytes: 12, dataB64: '...' }
// signRequest 为纯计算签名（不发起网络请求），可显式传 accessKey / secretKey / region / amzDate
await window.zilt.invoke('s3.signRequest', {
  url: 'https://examplebucket.s3.amazonaws.com/test.txt',
  region: 'us-east-1',
  accessKey: '...',
  secretKey: '...',
});

// webhook：向 HTTPS URL POST JSON（载荷上限 512 KiB，可带安全自定义头；拒绝 http:// 与 Host 等危险头）
const hook = await window.zilt.invoke('webhook.postJson', {
  url: 'https://hooks.example.com/path',
  payload: { event: 'note.saved', id: 42 },
  headers: { 'X-Test': '1' },
});
// => { status: 201, ok: true, body: '{"ok":true}', ... }
```

注意：

- `llm` 密钥只从环境变量 `ZILT_LLM_API_KEY` 读取，不写入设置与日志；如果自定义 `ZILT_LLM_BASE_URL`，还要同步把该域名加入插件 manifest 的 `permissions.http`。
- `s3` 的 `ZILT_S3_REGION` 缺省为 `us-east-1`（也可逐次传 `region`）；`signRequest` 的 `accessKey` / `secretKey` 可显式传入，其余对象操作读取环境变量，缺失返回 `MissingCredentials`。
- `webhook` 的 `postJson` 自动带 `Content-Type: application/json` 与 `User-Agent`，返回宿主响应的 `status` / `ok` / `body`；`headers` 不允许覆盖 `Host` 等危险头（返回 `InvalidHeader`）。

## 5. 安全与凭据（`vault`，纯 Zig 原生）

`vault` 不依赖 Node，口令经 Argon2id（m=19456 KiB、t=2、p=1）派生密钥，数据以 XChaCha20-Poly1305 加密后经 `zilt/fs` 写入 `appData/vaults/<name>.vault.json`；口令与明文只驻留内存，`lock` 时清零。

```js
// 新建保险库（默认拒绝覆盖已有文件）并写入一条加密记录
await window.zilt.invoke('vault.create', { path: 'main', password: '<强口令>' });
await window.zilt.invoke('vault.set', { key: 'api_token', value: 'secret-value' });

// 之后重新打开 → 读取 / 列举 / 删除 → 锁定
await window.zilt.invoke('vault.open', { path: 'main', password: '<强口令>' });
const item = await window.zilt.invoke('vault.get', { key: 'api_token' }); // 不存在时返回 found:false
const names = await window.zilt.invoke('vault.keys', {});
await window.zilt.invoke('vault.delete', { key: 'api_token' });
await window.zilt.invoke('vault.lock', {});
const st = await window.zilt.invoke('vault.status', {}); // { locked, path, keyCount }
```

`path` 只允许单层白名单文件名（字母/数字/`-`/`_`，如 `main`）；弱口令返回 `WeakPassword`，未解锁时读写返回 `VaultLocked`。

## 6. 如何导入与使用

官方插件**不会自动装载**，按以下步骤接入：

1. **取得插件目录**：
   - 在框架仓库执行 `zig build`，官方插件整树安装到 `zig-out/plugins/official/<name>/`；
   - **10 个 Node 插件**：可直接复制仓库 `plugins/official/<name>/` 目录到项目 `plugins/<name>/`（`bin/<name>.mjs` 与 manifest 均已在仓库中）；
   - **20 个纯 Zig 原生插件**（`vault`、`s3`、`webhook`、`compress`、`excel` 等）：必须使用构建产物目录 `zig-out/plugins/official/<name>/`（其中同时包含 `zilt-plugin.json` 与平台对应的 `bin/<name>[.exe]`），复制到你项目的 `plugins/<name>/`，或让 `Config.plugins` 直接指向该目录；
   - 若所用 registry 收录了该插件（原生插件还可带 `targets` 预编译 zip），也可在应用根目录执行 `zilt plugin add <name> --yes`（默认安装到 `plugins/<name>` 并写 `plugins.lock.json`）。
2. **在 `src/main.zig` 挂载**：

```zig
const config: zilt.Config = .{
    // ...
    .plugins = &.{
        .{ .path = "plugins/cron" },
        .{ .path = "plugins/github" },
        .{ .path = "plugins/excel" },
    },
    .plugin_permissions = .prompt, // 第三方/网络插件建议请求用户授权
};
```

3. **放行 ACL**：模板默认 `commands = &.{"*"}` 可直接调用；收紧 capability 后需逐条加入 `"cron.parseExpression"` 等精确命令名（capability `commands` 只支持精确名或 `*`）。
4. **前端调用**：`window.zilt.invoke('<插件>.<命令>', args)`，用 `window.zilt.plugins.status()` 查看监督状态；完整开发与导入流程见 [制作与导入插件](/zh-tw/guide/plugin-authoring)。

### 验证官方插件

```sh
zilt plugin check plugins/official/<name>
zilt plugin test plugins/official/<name>
node scripts/test-official-plugins.mjs     # mock-host 端到端 + 源码守卫
node scripts/test-plugin-routing.mjs       # invoke 跨端原生回退路由
node scripts/gen-official-index.mjs --check
zig build check-plugin-api                 # PLUGIN_API.md 与 manifest 索引同步
```

官方插件不直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`；`scripts/test-official-plugins.mjs` 会检查源码守卫并用 mock 宿主验证命令面与鉴权头。

## 7. 安全与限制

- 所有插件只声明完成任务所需的**最小权限**（纯计算插件零权限；文件插件仅 `appData/**`；网络插件限定目标域名或 `https://**`）；
- `permissions` 只是「申请」，最终受宿主 `Config.plugin_permissions`（`.allow` / `.prompt` / `.deny`）与用户授权约束，**deny 优先**；
- 密钥/令牌只从环境变量读取（`GITHUB_TOKEN`、`ZILT_LLM_API_KEY`、`ZILT_S3_ACCESS_KEY` / `ZILT_S3_SECRET_KEY` / `ZILT_S3_REGION` / `ZILT_S3_SESSION_TOKEN`），不写入设置、日志或返回结果；
- 进程外插件仅支持桌面三端；移动端请使用内置移动 API 或原生插件表 `window.zilt.nativePlugins`；
- `s3` / `webhook` 只接受 `https://`；`compress` 对输入/输出大小有界；`excel` / `notes` / `image-info` 路径全部经 `zilt/fs` 拒绝逃逸；
- 官方插件可在应用内直接复用，也可作为编写自有插件的参考实现；完整协议与 manifest v2 字段见 [`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)。

## 8. 下一步

- 写一个自己的插件：[制作与导入插件](/zh-tw/guide/plugin-authoring)
- 插件模型、manifest 与前端管理 API：[插件体系](/zh-tw/guide/plugins)
- 权限与沙箱策略：[安全模型与权限 ACL](/zh-tw/guide/security-acl)
- 返回 [教程总览](/zh-tw/guide/tutorials)
