# text-utils（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：文本与数据；版本：1.0.0。

文本统计 / 命名风格转换 / slugify / UTF-8 安全截断官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖）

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

- `stats`：统计字节数/字符数/单词数/行数
- `case`：转换大小写/命名风格
- `slugify`：生成 URL 友好 slug
- `truncate`：按 Unicode 码点安全截断并追加后缀

## 测试

- `zilt plugin check plugins/official/text-utils`：manifest v2 与入口校验
- `zilt plugin test plugins/official/text-utils`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
