# 官方插件目录

Zilt 官方插件精选集（`plugins/official/`）提供一批**零外部依赖、最小权限、全部经宿主代理访问资源**的可直接复用插件。当前索引收录 **30 个官方插件**：10 个 Node `.mjs` 插件 + 20 个纯 Zig 原生二进制插件（后者不依赖 Node 运行时）。

> 权威清单以仓库 [`plugins/official/INDEX.json`](https://github.com/WindChenhy/zilt/blob/main/plugins/official/INDEX.json) 与 [`plugins/official/README.md`](https://github.com/WindChenhy/zilt/blob/main/plugins/official/README.md) 为准（由 `node scripts/gen-official-index.mjs` 确定性生成，随版本扩充）；每个插件目录附带 `zilt-plugin.json`、`zilt-plugin.test.json` 与独立 README。

## 1. 插件一览

| 插件 | 分类 | 命令 | fs 权限 | http 权限 | 说明 |
|---|---|---|---|---|---|
| `cron` | 文本与数据 | `parseExpression` / `nextRuns` | - | - | 5 字段 cron 解析与下次运行时间计算（UTC 确定性） |
| `crypto` | 文本与数据 | `sha256` / `hmac` / `randomBytes` / `encode` | - | - | SHA-256、HMAC-SHA-256/512、安全随机字节与编解码 |
| `diff` | 文本与数据 | `diffLines` / `diffJson` | - | - | 文本统一 diff（LCS 有界）与 JSON 结构差异 |
| `markdown` | 文本与数据 | `renderMarkdown` / `stripMarkdown` / `lintMarkdown` | - | - | 安全 HTML 渲染（转义 + 链接白名单）、去标记、静态检查 |
| `archive` | 文件与归档 | `createZip` / `inspectZip` | `appData/**` | - | store-only ZIP 打包与检视（CRC32 校验） |
| `backup` | 文件与归档 | `createBackup` / `listBackups` | `appData/**` | - | 把 appData 多个文件打包为 JSON 归档并列出现有归档 |
| `upload` | 文件与归档 | `planUpload` / `uploadFile` / `status` | `appData/**` | `https://**` | HTTPS 分块上传编排（分块计划 / 逐块上传 / 能力查询） |
| `github` | 外部服务 | `searchRepositories` / `getRepository` / `listIssues` | - | `https://api.github.com/**` | GitHub REST 参考插件（可选 `GITHUB_TOKEN`） |
| `llm` | 外部服务 | `chat` | - | `https://api.openai.com/**` | OpenAI 兼容 Chat Completions（密钥只读 `ZILT_LLM_API_KEY`） |
| `rss` | 外部服务 | `fetchFeed` | - | `https://**` | RSS 2.0 / Atom 拉取与零依赖解析 |
| `vault` | 安全与凭据 | `create` / `open` / `set` / `get` / `delete` / `keys` / `lock` / `status` | `appData/**` | - | 口令加密 KV 保险库（Argon2id + XChaCha20-Poly1305，纯 Zig 原生二进制） |
| `s3` | 外部服务 | `signRequest` / `listObjects` / `putObject` / `getObject` / `status` | - | `https://**` | AWS SigV4 与 S3 对象存取（凭据读 `ZILT_S3_*` 环境变量） |
| `webhook` | 外部服务 | `postJson` / `status` | - | `https://**` | HTTPS JSON POST（经 `zilt/http`） |
| `compress` | 文件与归档 | `gzip` / `gunzip` / `gzipFile` / `gunzipFile` / `status` | `appData/**` | - | gzip 内存与文件压缩/解压（有界防炸弹） |
| `excel` | 文件与归档 | `writeXlsx` / `writeXlsxFile` / `readXlsx` / `readXlsxFile` / `status` | `appData/**` | - | 最小 XLSX 读写（无外部依赖） |
| `notes` | 文件与归档 | `write` / `read` / `list` / `search` / `status` | `appData/**` | - | appData Markdown 笔记存取与全文搜索 |
| `image-info` | 文件与归档 | `probe` / `status` | `appData/**` | - | PNG/JPEG/GIF/WebP/BMP 尺寸探测 |
| `data-convert` | 文本与数据 | `jsonToCsv` / `csvToJson` | - | - | JSON 对象数组 ↔ CSV/TSV |
| `json-schema` | 文本与数据 | `validate` | - | - | JSON Schema 常用子集校验 |
| `template` | 文本与数据 | `render` / `placeholders` | - | - | `{{a.b}}` 占位符模板渲染与 HTML 转义 |
| `mime` | 文本与数据 | `detect` / `parseContentType` | - | - | 魔数/扩展名 MIME 识别与 Content-Type 解析 |
| `datetime` | 文本与数据 | `parse` / `format` / `add` / `diff` | - | - | UTC RFC3339 / Unix 时间解析与算术 |
| `semver` | 文本与数据 | `parse` / `compare` / `satisfies` / `bump` | - | - | SemVer 2.0 解析、比较、范围与升级 |
| `dotenv` | 文本与数据 | `parse` / `serialize` | - | - | `.env` 解析与确定性序列化 |
| `text-utils` | 文本与数据 | `stats` / `case` / `slugify` / `truncate` | - | - | 文本统计、命名转换、slug 与 UTF-8 安全截断 |
| `path-tools` | 文本与数据 | `normalize` / `split` / `sanitizeFilename` / `isSafeRelative` | - | - | 跨平台路径规范化/拆分/清洗/安全校验 |
| `calculator` | 文本与数据 | `eval` | - | - | 算术表达式求值（括号/幂/常用函数） |
| `color` | 文本与数据 | `parse` / `format` / `contrast` | - | - | CSS 颜色解析/转换与 WCAG 对比度 |
| `uuid` | 文本与数据 | `generate` / `validate` | - | - | UUID v4/v7 生成与校验 |
| `validate` | 文本与数据 | `email` / `url` / `ipv4` / `hostname` / `luhn` / `json` | - | - | 常用格式校验 |

**平台支持**：30 个插件在 Windows / macOS / Linux 桌面三端均为 `full`；iOS / Android 为 `none`（进程外插件仅支持桌面三端，20 个纯 Zig 原生插件移动端需要静态链接形态，当前提供桌面进程外插件）。

**运行时前提**：

- 10 个 `.mjs` 插件需要可用的 Node 运行时（Node ≥ 18.18）；宿主解析顺序：`ZILT_PLUGIN_NODE` → 宿主可执行文件旁 `runtimes/node/node`（或同级 `node`）→ 系统 PATH 的 `node`；
- 20 个纯 Zig 原生插件（`vault`、`s3`、`excel`、`compress` 等）在框架仓库执行 `zig build` 后产物位于 `zig-out/plugins/official/<name>/bin/`，不依赖 Node。

## 2. 文本与数据（零权限）

纯本地计算插件，`permissions` 为空，不访问文件与网络。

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

## 3. 文件与归档（`appData/**`）

所有文件读写都经反向 RPC `zilt/fs` 在 `appData` scope 内执行；路径拒绝绝对路径、`..` 穿越、反斜杠与盘符。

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

## 4. 外部服务（需网络权限）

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
```

注意：`llm` 密钥只从环境变量 `ZILT_LLM_API_KEY` 读取，不写入设置与日志；如果自定义 `ZILT_LLM_BASE_URL`，还要同步把该域名加入插件 manifest 的 `permissions.http`。`GITHUB_TOKEN` 同理只从环境变量读取。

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
   - 或把仓库 `plugins/official/<name>/` 目录复制到自己项目的 `plugins/<name>/`（`vault` 需复制构建产物目录，确保含平台对应的 `bin/vault[.exe]`）；
   - 若所用 registry 收录了该插件，也可在应用根目录执行 `zilt plugin add <name> --yes`（默认安装到 `plugins/<name>` 并写 `plugins.lock.json`）。
2. **在 `src/main.zig` 挂载**：

```zig
const config: zilt.Config = .{
    // ...
    .plugins = &.{
        .{ .path = "plugins/cron" },
        .{ .path = "plugins/github" },
    },
    .plugin_permissions = .prompt, // 第三方/网络插件建议请求用户授权
};
```

3. **放行 ACL**：模板默认 `commands = &.{"*"}` 可直接调用；收紧 capability 后需逐条加入 `"cron.parseExpression"` 等精确命令名（capability `commands` 只支持精确名或 `*`）。
4. **前端调用**：`window.zilt.invoke('<插件>.<命令>', args)`，用 `window.zilt.plugins.status()` 查看监督状态；完整开发与导入流程见 [制作与导入插件](/guide/plugin-authoring)。

### 验证官方插件

```sh
zilt plugin check plugins/official/<name>
zilt plugin test plugins/official/<name>
node scripts/test-official-plugins.mjs     # mock-host 端到端 + 源码守卫
node scripts/gen-official-index.mjs --check
```

官方插件不直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`；`scripts/test-official-plugins.mjs` 会检查源码守卫并用 mock 宿主验证命令面与鉴权头。

## 7. 安全与限制

- 所有插件只声明完成任务所需的**最小权限**（纯计算插件零权限；文件插件仅 `appData/**`；网络插件限定目标域名或 `https://**`）；
- `permissions` 只是「申请」，最终受宿主 `Config.plugin_permissions`（`.allow` / `.prompt` / `.deny`）与用户授权约束，**deny 优先**；
- 密钥/令牌只从环境变量读取（`GITHUB_TOKEN`、`ZILT_LLM_API_KEY`），不写入设置、日志或返回结果；
- 进程外插件仅支持桌面三端；移动端请使用内置移动 API 或原生插件表 `window.zilt.nativePlugins`；
- 官方插件可在应用内直接复用，也可作为编写自有插件的参考实现；完整协议与 manifest v2 字段见 [`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)。

## 8. 下一步

- 写一个自己的插件：[制作与导入插件](/guide/plugin-authoring)
- 插件模型、manifest 与前端管理 API：[插件体系](/guide/plugins)
- 权限与沙箱策略：[安全模型与权限 ACL](/guide/security-acl)
- 返回 [教程总览](/guide/tutorials)
