# crypto（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：文本与数据；版本：1.0.0。

SHA-256 / HMAC / 编解码官方插件（零权限，仅使用 Node 标准 crypto）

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

- `sha256`：计算 SHA-256 摘要（text/hex/base64 三选一）
- `hmac`：计算 HMAC-SHA-256 / HMAC-SHA-512
- `randomBytes`：生成安全随机字节
- `encode`：在 utf8 / hex / base64 / base64url 间转换

## 测试

- `zilt plugin check plugins/official/crypto`：manifest v2 与入口校验
- `zilt plugin test plugins/official/crypto`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
