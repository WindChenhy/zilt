# 教程总览

这里按**模板 / 前端框架 / 应用类型**区分动手教程。每条教程都从 `zilt new` 开始，给出可复制运行的完整代码，并按「你将构建什么 → 你将学到什么 → 前置条件 → 分步实现 → 验证 → 收紧 ACL → 打包与后续」组织，选一条适合你的直接开做。

## 选择你的教程

| 教程 | 模板 / 前端 | 你会做出什么 | 学到的核心能力 |
|---|---|---|---|
| **[笔记应用](/zh-tw/guide/tutorial-notes)** | `vanilla`（零构建） | 仿 Apple Notes 的双栏笔记应用：新建/编辑/删除、搜索、500ms 防抖自动保存、原生文件对话框导入导出 JSON、字数/词数统计 | Zig 后端命令、原生保存/打开对话框与文件读写、`store` 自动保存、防抖模式、双栏 CSS、ACL 收紧 |
| **[待办清单（Vanilla）](/zh-tw/guide/first-app)** | `vanilla`（零构建） | 常驻托盘的待办清单：添加/勾选/删除、托盘菜单、全局快捷键、系统通知、图标版本、打包 | `zig build dev` 之外的完整基础闭环：命令/事件、托盘/热键、ACL、`zig build bundle` / `pack` |
| **[待办清单（React + TypeScript）](/zh-tw/guide/tutorial-react-todo)** | `react-ts`（Vite + React 19） | 带过滤器的 React 待办应用，使用 `zig build gen` 生成的类型化绑定与 HMR 开发模式 | React 集成、自动生成的 TS 绑定、`useEffect` 持久化、`zig build frontend`、`zig build dev` 热更新 |

::: tip 怎么选？
- **第一次用 Zilt**：先做 [待办清单（Vanilla）](/zh-tw/guide/first-app) 熟悉全流程，再做 [笔记应用](/zh-tw/guide/tutorial-notes) 学原生对话框与自动保存；
- **用 React / TypeScript**：直接做 [待办清单（React + TypeScript）](/zh-tw/guide/tutorial-react-todo)；
- **想先建立概念**：读 [学习路径与核心概念](/zh-tw/guide/learning-path)，再回来选教程。
:::

## 按模板选教程

`zilt new --list` 共提供 12 套前端模板；教程的核心概念在任意模板间通用：

| 你选的模板 | 建议教程 | 说明 |
|---|---|---|
| `vanilla`、`htmx` | 笔记应用 / 待办清单（Vanilla） | 无 npm 依赖、`frontend/` 直接就是资产目录（`frontend.dist = "frontend"`） |
| `react`、`react-ts` | 待办清单（React + TypeScript） | `react-ts` 直接用 TS + `bindings/zilt.ts`；JS 版同理去掉类型标注 |
| `vue`、`vue-ts`、`svelte`、`solid`、`preact`、`angular` | 参照 React 教程 | 换成对应框架模板，`zig build gen` 生成的绑定调用方式完全一致（`invoke` 参数保持 `snake_case`） |
| `templates/mobile/`（iOS / Android） | [移动端、MCP 与调试](/zh-tw/guide/mobile-mcp-agent) | 移动壳工程与 `window.zilt.mobile.*` 能力 |

## 所有教程的统一约定

1. **命令与参数**：`src/commands.zig` 里每个 `pub fn (ctx, args) !Return` 自动成为前端可 `invoke` 的命令；参数键名保持 `snake_case`，不做 camelCase 转换。
2. **内存生命周期**：返回动态字符串要用 `ctx.allocator` 分配（如 `std.fmt.allocPrint`），不要返回栈上缓冲。
3. **前端可用的内置能力**：无需写 Zig，直接调 `window.zilt.store` / `fs` / `sql` / `http` / `dialog` / `window` / `tray` 等（见 [API 速查与配置手册](/zh-tw/guide/api-cheatsheet)）。
4. **默认 fail-closed**：模板为了开箱即用给了 `"*"`，每条教程最后一步都会带你把权限收敛成显式白名单（见 [安全模型与权限 ACL](/zh-tw/guide/security-acl)）。
5. **开发与打包**：三桌面平台都支持 `zig build dev`（HMR，需配置 dev server 的模板）、`zig build run`、`zig build bundle`（Windows）/ `zig build pack`（Linux），详见 [打包、签名与自动更新](/zh-tw/guide/packaging-updates)。

## 前置条件

- 已完成 [快速开始 §1](/zh-tw/guide/getting-started)：安装 **Zig 0.17.1** 与平台依赖，在框架仓库根目录执行过 `zig build`（得到 `zig-out/bin/zilt` CLI）；
- React 教程额外需要 Node.js 20+ 与 npm。

## 下一步

- 查 API / 配置字段 / 事件清单：[API 速查与配置手册](/zh-tw/guide/api-cheatsheet)
- 遇到報錯：[常見問題與故障排查](/zh-tw/guide/faq)
- 想了解整體架構與學習順序：[學習路徑與核心概念](/zh-tw/guide/learning-path)
- 測試、效能與整合進階：[測試、日誌與除錯](/zh-tw/guide/testing-debugging) · [效能最佳化](/zh-tw/guide/performance) · [整合模式](/zh-tw/guide/integration-patterns)
- 外掛開發與官方外掛：[製作與匯入外掛](/zh-tw/guide/plugin-authoring) · [官方外掛目錄](/zh-tw/guide/official-plugins)
