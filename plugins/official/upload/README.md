# upload（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：文件与归档；版本：1.0.0。

分块 HTTPS 上传编排官方插件（文件经 zilt/fs、网络经 zilt/http）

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
- `permissions.http`：`https://**`
- 所有文件 / 网络访问均经宿主反向 RPC（`zilt/fs` / `zilt/http`）；不直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`。

## 命令

- `planUpload`：计算分块偏移计划（纯本地，不读写文件/网络）
- `uploadFile`：按分块上传 appData 文件到 HTTPS 地址
- `status`：返回插件能力与限制

## 测试

- `zilt plugin check plugins/official/upload`：manifest v2 与入口校验
- `zilt plugin test plugins/official/upload`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
