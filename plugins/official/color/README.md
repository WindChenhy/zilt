# color（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：文本与数据；版本：1.0.0。

CSS 颜色解析 / 格式转换 / WCAG 对比度计算官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖）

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

- `parse`：解析 CSS 颜色为 RGBA 与 hex
- `format`：转换为指定表示形式
- `contrast`：计算两色 WCAG 对比度与 AA/AAA 通过性

## 测试

- `zilt plugin check plugins/official/color`：manifest v2 与入口校验
- `zilt plugin test plugins/official/color`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
