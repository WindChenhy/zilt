# Zilt 官方插件精选集

> 由 `node scripts/gen-official-index.mjs` 生成；`--check` 做确定性校验，请勿手改。
> 全部插件遵守最小权限、宿主反向代理（`zilt/fs` / `zilt/http` / `zilt/settings`）与源码守卫
> （不得直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`）。

共 10 个官方插件，索引见 [INDEX.json](INDEX.json)。

| 插件 | 分类 | 版本 | 命令 | fs 权限 | http 权限 |
|---|---|---|---|---|---|
| `archive` | 文件与归档 | 1.0.0 | createZip, inspectZip | appData/** | - |
| `backup` | 文件与归档 | 1.0.0 | createBackup, listBackups | appData/** | - |
| `cron` | 文本与数据 | 1.0.0 | parseExpression, nextRuns | - | - |
| `crypto` | 文本与数据 | 1.0.0 | sha256, hmac, randomBytes, encode | - | - |
| `diff` | 文本与数据 | 1.0.0 | diffLines, diffJson | - | - |
| `github` | 外部服务 | 1.0.0 | searchRepositories, getRepository, listIssues | - | https://api.github.com/** |
| `llm` | 外部服务 | 1.0.0 | chat | - | https://api.openai.com/** |
| `markdown` | 文本与数据 | 1.0.0 | renderMarkdown, stripMarkdown, lintMarkdown | - | - |
| `rss` | 外部服务 | 1.0.0 | fetchFeed | - | https://** |
| `upload` | 文件与归档 | 1.0.0 | planUpload, uploadFile, status | appData/** | https://** |

## 验证

- `node scripts/gen-official-index.mjs --check`：索引与 README 确定性校验
- `node scripts/test-official-plugins.mjs`：mock-host 端到端与源码守卫
- `zig build check-plugin-api`：`docs/PLUGIN_API.md` 官方插件索引与 manifest 同步
