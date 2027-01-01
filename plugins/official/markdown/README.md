# markdown（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：文本与数据；版本：1.0.0。

Markdown 渲染 / 去标记 / 静态检查官方插件（零权限、HTML 转义 + 安全链接白名单）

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

- `renderMarkdown`：把 Markdown 渲染为安全 HTML 并提取标题与链接
- `stripMarkdown`：剥离 Markdown 标记返回纯文本
- `lintMarkdown`：检查尾随空格、空标题、不安全链接与未闭合代码块

## 测试

- `zilt plugin check plugins/official/markdown`：manifest v2 与入口校验
- `zilt plugin test plugins/official/markdown`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
