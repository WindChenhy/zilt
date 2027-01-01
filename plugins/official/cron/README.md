# cron（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：文本与数据；版本：1.0.0。

5 字段 cron 解析与下次运行时间计算官方插件（零权限、UTC 确定性）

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
- `permissions.http`：无
- 所有文件 / 网络访问均经宿主反向 RPC（`zilt/fs` / `zilt/http`）；不直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`。

## 命令

- `parseExpression`：解析 5 字段 cron 表达式
- `nextRuns`：计算接下来的 N 次触发时间（UTC ISO）

## 测试

- `zilt plugin check plugins/official/cron`：manifest v2 与入口校验
- `zilt plugin test plugins/official/cron`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
