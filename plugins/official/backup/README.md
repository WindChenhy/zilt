# backup（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：文件与归档；版本：1.0.0。

appData 文件 JSON 归档官方参考插件（全部文件访问经 zilt/fs）

## 平台支持

| 平台 | 支持等级 | 说明 |
|---|---|---|
| Windows | `full` | - |
| macOS | `full` | - |
| Linux | `full` | - |
| iOS | `none` | 进程外插件仅支持桌面三端 |
| Android | `none` | 进程外插件仅支持桌面三端 |

## 权限清单（最小权限）

- `permissions.fs`：`appData/**`
- `permissions.http`：无
- 所有文件 / 网络访问均经宿主反向 RPC（`zilt/fs` / `zilt/http`）；不直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`。

## 命令

- `createBackup`：把 appData 下的多个文件打包为 JSON 归档
- `listBackups`：列出 appData/backups 下的归档

## 测试

- `zilt plugin check plugins/official/backup`：manifest v2 与入口校验
- `zilt plugin test plugins/official/backup`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
