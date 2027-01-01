# rss（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：外部服务；版本：1.0.0。

RSS 2.0 / Atom 拉取官方参考插件（依赖零外部库，网络经 zilt/http）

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
- `permissions.http`：`https://**`
- 所有文件 / 网络访问均经宿主反向 RPC（`zilt/fs` / `zilt/http`）；不直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`。

## 命令

- `fetchFeed`：拉取并解析 RSS 2.0 / Atom 订阅

## 测试

- `zilt plugin check plugins/official/rss`：manifest v2 与入口校验
- `zilt plugin test plugins/official/rss`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
