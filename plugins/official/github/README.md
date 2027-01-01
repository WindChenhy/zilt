# github（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：外部服务；版本：1.0.0。

GitHub REST 官方参考插件（全部网络经 zilt/http）

## 平台支持

| 平台 | 支持等级 | 说明 |
|---|---|---|
| Windows | `full` | - |
| macOS | `full` | - |
| Linux | `full` | - |
| iOS | `none` | 进程外插件仅支持桌面三端 |
| Android | `none` | 进程外插件仅支持桌面三端 |

## 权限清单（最小权限）

- `permissions.fs`：无
- `permissions.http`：`https://api.github.com/**`
- 所有文件 / 网络访问均经宿主反向 RPC（`zilt/fs` / `zilt/http`）；不直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`。

## 命令

- `searchRepositories`：搜索 GitHub 仓库
- `getRepository`：获取仓库详情
- `listIssues`：列出 issue

## 测试

- `zilt plugin check plugins/official/github`：manifest v2 与入口校验
- `zilt plugin test plugins/official/github`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
