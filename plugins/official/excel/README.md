# excel（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：文件与归档；版本：1.0.0。

最小 XLSX 读写官方插件（纯 Zig 二进制、文件经 zilt/fs、无 Node 运行时依赖）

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

- `writeXlsx`：把二维数组写为最小 XLSX（base64 返回）
- `writeXlsxFile`：经 zilt/fs 把 XLSX 写入 appData 文件
- `readXlsx`：读取 base64 XLSX 的首个工作表
- `readXlsxFile`：经 zilt/fs 读取 appData XLSX 文件
- `status`：返回格式与行列/大小上限

## 测试

- `zilt plugin check plugins/official/excel`：manifest v2 与入口校验
- `zilt plugin test plugins/official/excel`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
