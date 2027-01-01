# validate（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：文本与数据；版本：1.0.0。

邮箱 / URL / IPv4 / 主机名 / Luhn / JSON 格式校验官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖）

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
- `permissions.http`：无
- 文件访问经宿主反向 RPC（`zilt/fs`）执行；纯 Zig 原生二进制入口，不依赖 Node.js。

## 命令

- `email`：校验邮箱地址格式
- `url`：解析并校验 URL（scheme/host/port）
- `ipv4`：校验 IPv4 地址
- `hostname`：校验 DNS 主机名
- `luhn`：校验银行卡号 Luhn 校验和
- `json`：校验 JSON 文本格式

## 测试

- `zilt plugin check plugins/official/validate`：manifest v2 与入口校验
- `zilt plugin test plugins/official/validate`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
