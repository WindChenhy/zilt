# s3（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：外部服务；版本：1.0.0。

AWS Signature V4 与 S3 对象存取官方插件（纯 Zig 二进制、网络经 zilt/http、凭据仅读环境变量）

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

- `signRequest`：计算 AWS Signature V4（纯计算，不发起网络请求）
- `listObjects`：经 zilt/http 调用 S3 ListObjectsV2
- `putObject`：经 zilt/http 上传 S3 对象（SigV4 签名）
- `getObject`：经 zilt/http 下载 S3 对象（返回 base64）
- `status`：返回 S3 插件能力与签名算法

## 测试

- `zilt plugin check plugins/official/s3`：manifest v2 与入口校验
- `zilt plugin test plugins/official/s3`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
