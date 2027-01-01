# vault（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：安全与凭据；版本：1.0.0。

跨平台口令加密 KV 保险库官方插件（纯 Zig 二进制、Argon2id + XChaCha20-Poly1305，全部文件访问经 zilt/fs，无 Node 运行时依赖）

## 平台支持

| 平台 | 支持等级 | 说明 |
|---|---|---|
| Windows | `full` | - |
| macOS | `full` | - |
| Linux | `full` | - |
| iOS | `none` | 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |
| Android | `none` | 纯 Zig 原生插件；移动端需静态链接形态，当前提供桌面进程外插件 |

## 权限清单（最小权限）

- `permissions.fs`：`appData/**`
- `permissions.http`：无
- 文件访问经宿主反向 RPC（`zilt/fs`）执行；纯 Zig 原生二进制入口，不依赖 Node.js。

## 命令

- `create`：创建并解锁新保险库（默认拒绝覆盖）
- `open`：用口令打开并解锁已有保险库
- `set`：写入字符串键值并加密落盘
- `get`：读取键值（不存在返回 found:false）
- `delete`：删除指定键并加密落盘（幂等）
- `keys`：按字典序列出全部键名
- `lock`：锁定保险库并清零内存中的密钥与明文
- `status`：查询锁定状态、当前路径与键数（不含值）

## 测试

- `zilt plugin check plugins/official/vault`：manifest v2 与入口校验
- `zilt plugin test plugins/official/vault`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
