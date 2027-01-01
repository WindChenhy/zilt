# webhook（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：外部服务；版本：1.0.0。

HTTPS Webhook JSON POST 官方插件（纯 Zig 二进制、网络经 zilt/http、无 Node 运行时依赖）

## 平台支持

| 平台 | 支持等级 | 说明 |
|---|---|---|
| Windows | `full` | - |
| macOS | `full` | - |
| Linux | `full` | - |
| iOS | `none` | 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| Android | `none` | 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |

## 权限清单（最小权限）

- `permissions.fs`：无
- `permissions.http`：`https://**`
- 文件访问经宿主反向 RPC（`zilt/fs`）执行；纯 Zig 原生二进制入口，不依赖 Node.js。

## 命令

- `postJson`：向 HTTPS URL POST JSON 载荷（经 zilt/http）
- `status`：返回传输方式、能力与载荷上限

## 测试

- `zilt plugin check plugins/official/webhook`：manifest v2 与入口校验
- `zilt plugin test plugins/official/webhook`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
