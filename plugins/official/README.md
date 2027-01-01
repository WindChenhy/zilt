# Zilt 官方插件精选集

> 由 `node scripts/gen-official-index.mjs` 生成；`--check` 做确定性校验，请勿手改。
> 全部插件遵守最小权限、宿主反向代理（`zilt/fs` / `zilt/http` / `zilt/settings`）与资源边界约束
> （Node 入口不得直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`；原生入口仅经宿主代理访问受管文件）。

共 30 个官方插件，索引见 [INDEX.json](INDEX.json)。

| 插件 | 分类 | 版本 | 命令 | fs 权限 | http 权限 |
|---|---|---|---|---|---|
| `archive` | 文件与归档 | 1.0.0 | createZip, inspectZip | appData/** | - |
| `backup` | 文件与归档 | 1.0.0 | createBackup, listBackups | appData/** | - |
| `calculator` | 文本与数据 | 1.0.0 | eval | - | - |
| `color` | 文本与数据 | 1.0.0 | parse, format, contrast | - | - |
| `compress` | 文件与归档 | 1.0.0 | gzip, gunzip, gzipFile, gunzipFile, status | appData/** | - |
| `cron` | 文本与数据 | 1.0.0 | parseExpression, nextRuns | - | - |
| `crypto` | 文本与数据 | 1.0.0 | sha256, hmac, randomBytes, encode | - | - |
| `data-convert` | 文本与数据 | 1.0.0 | jsonToCsv, csvToJson | - | - |
| `datetime` | 文本与数据 | 1.0.0 | parse, format, add, diff | - | - |
| `diff` | 文本与数据 | 1.0.0 | diffLines, diffJson | - | - |
| `dotenv` | 文本与数据 | 1.0.0 | parse, serialize | - | - |
| `excel` | 文件与归档 | 1.0.0 | writeXlsx, writeXlsxFile, readXlsx, readXlsxFile, status | appData/** | - |
| `github` | 外部服务 | 1.0.0 | searchRepositories, getRepository, listIssues | - | https://api.github.com/** |
| `image-info` | 文件与归档 | 1.0.0 | probe, status | appData/** | - |
| `json-schema` | 文本与数据 | 1.0.0 | validate | - | - |
| `llm` | 外部服务 | 1.0.0 | chat | - | https://api.openai.com/** |
| `markdown` | 文本与数据 | 1.0.0 | renderMarkdown, stripMarkdown, lintMarkdown | - | - |
| `mime` | 文本与数据 | 1.0.0 | detect, parseContentType | - | - |
| `notes` | 文件与归档 | 1.0.0 | write, read, list, search, status | appData/** | - |
| `path-tools` | 文本与数据 | 1.0.0 | normalize, split, sanitizeFilename, isSafeRelative | - | - |
| `rss` | 外部服务 | 1.0.0 | fetchFeed | - | https://** |
| `s3` | 外部服务 | 1.0.0 | signRequest, listObjects, putObject, getObject, status | - | https://** |
| `semver` | 文本与数据 | 1.0.0 | parse, compare, satisfies, bump | - | - |
| `template` | 文本与数据 | 1.0.0 | render, placeholders | - | - |
| `text-utils` | 文本与数据 | 1.0.0 | stats, case, slugify, truncate | - | - |
| `upload` | 文件与归档 | 1.0.0 | planUpload, uploadFile, status | appData/** | https://** |
| `uuid` | 文本与数据 | 1.0.0 | generate, validate | - | - |
| `validate` | 文本与数据 | 1.0.0 | email, url, ipv4, hostname, luhn, json | - | - |
| `vault` | 安全与凭据 | 1.0.0 | create, open, set, get, delete, keys, lock, status | appData/** | - |
| `webhook` | 外部服务 | 1.0.0 | postJson, status | - | https://** |

> 运行时前提：`.mjs` / `.js` 入口插件需要可用的 Node 运行时（宿主解析顺序：`ZILT_PLUGIN_NODE` → 宿主旁 `runtimes/node/node` → 系统 `PATH`）；原生二进制入口插件（`vault`、`s3`、`excel` 等 20 个纯 Zig 插件）经 `zig build` 生成到 `zig-out/plugins/official/<name>/bin/`，不依赖 Node。

## 平台支持矩阵

> ✅ 完整支持；⚠️ 部分支持（见说明）；— 不支持。由 manifest `platformSupport` 生成，详细说明见 [INDEX.json](INDEX.json)。

| 插件 | Windows | macOS | Linux | iOS | Android | 说明 |
|---|---|---|---|---|---|---|
| `archive` | ✅ | ✅ | ✅ | — | — | iOS: 进程外插件仅支持桌面三端；Android: 进程外插件仅支持桌面三端 |
| `backup` | ✅ | ✅ | ✅ | — | — | iOS: 进程外插件仅支持桌面三端；Android: 进程外插件仅支持桌面三端 |
| `calculator` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `color` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `compress` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `cron` | ✅ | ✅ | ✅ | — | — | iOS: 进程外插件仅支持桌面三端；Android: 进程外插件仅支持桌面三端 |
| `crypto` | ✅ | ✅ | ✅ | — | — | iOS: 进程外插件仅支持桌面三端；Android: 进程外插件仅支持桌面三端 |
| `data-convert` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `datetime` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `diff` | ✅ | ✅ | ✅ | — | — | iOS: 进程外插件仅支持桌面三端；Android: 进程外插件仅支持桌面三端 |
| `dotenv` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `excel` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `github` | ✅ | ✅ | ✅ | — | — | iOS: 进程外插件仅支持桌面三端；Android: 进程外插件仅支持桌面三端 |
| `image-info` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `json-schema` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `llm` | ✅ | ✅ | ✅ | — | — | iOS: 进程外插件仅支持桌面三端；Android: 进程外插件仅支持桌面三端 |
| `markdown` | ✅ | ✅ | ✅ | — | — | iOS: 进程外插件仅支持桌面三端；Android: 进程外插件仅支持桌面三端 |
| `mime` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `notes` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `path-tools` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `rss` | ✅ | ✅ | ✅ | — | — | iOS: 进程外插件仅支持桌面三端；Android: 进程外插件仅支持桌面三端 |
| `s3` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `semver` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `template` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `text-utils` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `upload` | ✅ | ✅ | ✅ | — | — | iOS: 进程外插件仅支持桌面三端；Android: 进程外插件仅支持桌面三端 |
| `uuid` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `validate` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `vault` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| `webhook` | ✅ | ✅ | ✅ | — | — | iOS: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件；Android: 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |

## 验证

- `node scripts/gen-official-index.mjs --check`：索引与 README 确定性校验
- `node scripts/test-official-plugins.mjs`：mock-host 端到端与源码守卫
- `node scripts/test-plugin-routing.mjs`：前端 `invoke` 跨端原生回退路由行为测试
- `zig build check-plugin-api`：`docs/PLUGIN_API.md` 官方插件索引与 manifest 同步
