# 学习路径与核心概念

第一次接触 Zilt，不知道该从哪篇读起？这一页先用几分钟帮你建立整体心智模型（项目里有什么、一次构建发生了什么、哪些概念必须知道），再给出一条从「跑通模板」到「发布自己的应用」的最短学习路线。之后按需跳到各篇实战指南即可。

## 1. Zilt 是什么（一分钟版）

Zilt 把「前端跑在系统 WebView 里、后端用 Zig 写」做成开箱即用的一整套：

- **前端**：HTML / CSS / JS，或任意前端框架（Vue / React / Svelte / Solid / Preact / Angular / Vanilla / HTMX 均有模板）。
- **后端**：Zig 编译成单个二进制，无 GC、不内嵌浏览器引擎、**不启动本地 HTTP 服务器**。
- **通信**：全部走系统 WebView 原生消息通道（Windows WebView2 `postMessage`、macOS/iOS `WKScriptMessageHandler`、Linux WebKitGTK script message、Android `WebMessageListener`），页面资产经自定义 scheme（如 `https://zilt.app`、`zilt://app`）或 `WebViewAssetLoader` 从二进制内嵌资源直接服务。
- **能力**：窗口与多窗口、IPC/事件/流、capability ACL、受限文件访问、SQLite / HTTP / WebSocket、托盘 / 菜单 / 全局快捷键 / 通知 / 深链接、插件宿主、差分更新与回滚、NSIS / MSI / MSIX / deb / rpm / AppImage / DMG / APK / AAB 打包、iOS / Android 壳工程、MCP 与 AI Agent 驱动。

运行时模型（简化）：

```text
┌────────────────────── 系统 WebView（页面 + 注入的 window.zilt 运行时）──────────────────────┐
│   前端：invoke / emit / on / channel / store / fs / sql / http / window / tray / …          │
└───────────────────────────────────▲───────────────────────────┬─────────────────────────────┘
                        上行（JSON / 二进制）           下行（事件 / 返回值）
┌───────────────────────────────────┴───────────────────────────▼─────────────────────────────┐
│ Zig dispatch：内置能力（__zilt.*） → 自定义命令（src/commands.zig） → 插件命令（<plugin>.<cmd>）│
│   ├─ security.allowed：来源信任 → deny 名单 → capability ACL → 资源 scope                    │
│   └─ 各平台原生后端：窗口 / fs / sql / http / 托盘 / 通知 / 更新器 / …                        │
└─────────────────────────────────────────────────────────────────────────────────────────────┘
```

五个平台共用**同一份前端运行时**与**同一套授权语义**，各端只替换传输层与原生能力实现。逐项支持情况与已知边界见 [平台能力矩阵](/guide/platform-matrix)。

## 2. 一个 Zilt 项目里有什么

用 `zilt new` 生成的项目是 **vendored（自包含）模式**：框架源码直接拷进项目，不依赖 Zig 包 hash 拉取，离线也能构建。

```text
my-app/
├─ src/
│  ├─ main.zig          应用入口：Config（标题/尺寸/托盘/菜单/快捷键/更新…）+ zilt.run
│  ├─ commands.zig      JS → Zig 命令（每个 pub fn 自动暴露给前端）
│  ├─ events.zig        JS → Zig 事件处理器
│  ├─ app_config.zig    组装 commands / events / assets + security（ACL 白名单位于此处）
│  ├─ project.zig       应用身份与前端配置：app_name / app_id / version / icon / frontend…
│  ├─ app_meta.zig      构建期写入的元数据（名称 / id / 版本 / flavor 等）
│  ├─ zilt/             vendored 框架源码（含五端平台后端）
│  ├─ tools/            构建辅助、绑定生成、打包工具源码
│  └─ mobile_*.zig      移动端库入口
├─ frontend/            前端工程（模板；bindings/ 为 zig build gen 生成的 TS 绑定）
├─ packages/            6 个独立 Zig 包（http / ws / sqlite / mysql / postgres / plugin-kit）
├─ build.zig            构建步骤：frontend / run / dev / gen / test / bundle / pack …
├─ zilt.config.json     flavor（dev / beta / prod）继承定义
├─ zilt.dev.json / zilt.beta.json / zilt.prod.json   各环境覆盖文件
└─ build.zig.zon        Zig 依赖与 minimum_zig_version（要求 0.17.1）
```

一次 `zig build run` 背后发生了什么：

1. `build.zig` 读取 `src/project.zig` 与 flavor JSON，解析出应用身份（名称 / app_id / 版本 / 图标）与前端配置；
2. 扫描 `frontend.dist` 目录，生成内容寻址的内嵌资产表（`zilt_assets`）——资产最终编译进二进制；
3. 编译 Zig 后端并链接框架，产物输出到 `zig-out/bin/`；
4. 运行时注入 `window.zilt` 运行时 JS，页面用 `window.zilt.invoke(...)` 调后端命令，后端用 `ctx.emit(...)` 向页面推事件。

## 3. 六条必须先记住的概念

| 概念 | 一句话理解 | 深入阅读 |
|---|---|---|
| Command / Event / Channel | 前端要结果用 `invoke`（Command）；通知或推送用 `emit` / `on`（Event）；大流量、二进制流用 `channel` | [命令与前后端 IPC](/guide/commands-ipc) |
| 内置能力 `window.zilt.*` | 不用写 Zig，前端直接调 `store` / `fs` / `sql` / `http` / `ws` / `dialog` / `window` / `tray` / `menu` / `hotkey` / `notification` 等 | [数据存储、文件与网络](/guide/data-storage-network)、[托盘、菜单、快捷键与深链接](/guide/menus-tray-hotkeys) |
| Capability ACL 与 Scope | 默认 fail-closed：命令、事件收发、`fs` / `http` / `shell` 资源都按窗口与来源白名单授权 | [安全模型与权限 ACL](/guide/security-acl) |
| Flavor（dev / beta / prod） | 同一份代码按环境覆盖应用名、App ID（隔离数据目录）、更新通道、窗口与安全配置 | [快速开始与项目配置](/guide/getting-started) |
| 打包与更新 | Windows / Linux / macOS / 移动端打包链；更新走 ed25519 验签 + 差分补丁 + 健康检查失败自动回滚 | [打包、签名与自动更新](/guide/packaging-updates) |
| 插件（进程外） | 独立子进程 + manifest + 权限矩阵 + 反向 RPC；前端调用名为 `<插件名>.<命令名>` | [插件体系](/guide/plugins) |

还有两条新手最常踩的命名约定，先记下来能少走很多弯路：

1. **自定义命令的参数键名不做 camelCase → snake_case 自动转换**：Zig 结构体写 `file_path`，JS 就传 `{ file_path: '...' }`。统一用 `snake_case` 最稳。
2. **不是所有返回值都能随便返回临时内存**：动态字符串用 `ctx.allocator` 分配（如 `std.fmt.allocPrint`），不要返回栈上缓冲。

## 4. 推荐学习路线

### 4.1 七步主线（每步都有可验证的产出）

| 阶段 | 目标 | 读这篇 | 动手验证 |
|---|---|---|---|
| 1. 准备 | 装好 Zig 0.17.1 与平台依赖，自检全绿 | [快速开始](/guide/getting-started) §1 | `zig build doctor` |
| 2. 跑起来 | 用模板生成项目并弹出第一个窗口 | [快速开始](/guide/getting-started) §2 | `zilt new ...` → `zig build run` |
| 3. 写后端 | 写命令、返回数据、抛错、事件与流式通道 | [命令与前后端 IPC](/guide/commands-ipc) | 前端 `invoke('greet', { name: 'Zilt' })` |
| 4. 做界面 | 前端页面、内嵌资产、TS 绑定、dev 模式 | **[实战教程：第一个完整应用](/guide/first-app)** | `zig build gen` 生成绑定 |
| 5. 用数据与系统能力 | 设置存储、读写文件、SQLite、HTTP/WS、对话框、子进程、托盘、快捷键、通知 | [数据存储、文件与网络](/guide/data-storage-network)、[托盘、菜单、快捷键与深链接](/guide/menus-tray-hotkeys) | 各章可抄的代码片段 |
| 6. 收紧安全 | 用显式 capability 替代 `"*"`，配 scope、CSP、Isolation | [安全模型与权限 ACL](/guide/security-acl) | 权限收窄后应用仍可用 |
| 7. 发布与进阶 | 图标、打包、自动更新；多窗口 / 插件 / 移动端 / MCP | [打包、签名与自动更新](/guide/packaging-updates)、[多窗口与子 WebView](/guide/windows-webviews)、[插件体系](/guide/plugins)、[移动端、MCP 与调试](/guide/mobile-mcp-agent) | `zig build bundle`（Windows）/ `zig build pack`（Linux） |

::: tip 最快上手方式
完全没有思路时，直接跟着 **[实战教程：第一个完整应用](/guide/first-app)** 从零做一个待办清单应用：创建工程 → 写 Zig 命令 → 写前端 → 接托盘和快捷键 → 收紧 ACL → 改图标版本 → 打包。全程都是可复制运行的完整代码。
:::

### 4.2 按你的背景选读

- **前端开发者**：快速开始 → 实战教程 → 数据存储、文件与网络 → 安全模型与权限 ACL；前端框架模板（Vue / React / Svelte…）在快速开始 §2 选。
- **Zig / 后端开发者**：学习路径（本页）→ 命令与前后端 IPC → 插件体系 → 打包、签名与自动更新。
- **从 Tauri 2 / Wails 3 迁移**：平台能力矩阵（含逐项对比与已知边界）→ 命令与前后端 IPC → 安全模型与权限 ACL → 托盘、菜单、快捷键与深链接。
- **为 AI Agent 准备工具面**：移动端、MCP 与调试 §2（每个 `commands.zig` 里的函数自动成为 MCP 工具）。

## 5. 去哪里读真实代码

- **应用模板**：仓库 `templates/` 下的 12 套前端模板（`zilt new --list` 可列出：vanilla / htmx / vue / react / svelte / solid / preact / angular 及 TS 变体）与 `templates/mobile/` 移动壳工程。
- **插件示例**：`plugins/demo`（Zig，覆盖 echo / fail / emit / 宿主 fs / 宿主 http / 菜单 / 设置）与 `plugins/pilot-store`（Node，自持状态）。
- **官方插件**：`plugins/official/` 下 30 个官方插件——10 个无外部依赖的 Node MCP 插件（github / llm / rss / backup / markdown / crypto / cron / archive / diff / upload）与 20 个纯 Zig 原生二进制插件（vault / s3 / webhook / compress / excel / notes / image-info / data-convert / json-schema / template / mime / datetime / semver / dotenv / text-utils / path-tools / calculator / color / uuid / validate）。
- **独立包消费示例**：`examples/standalone-packages/`（不依赖桌面壳，单独使用 6 个独立 Zig 包）。
- **完整手册**：[docs/ZILT.md](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md)（架构、77 项能力矩阵、配置、决策记录、已知边界）、[docs/PLUGIN_API.md](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)（源码生成的插件 API 参考）、[docs/WML.md](https://github.com/WindChenhy/zilt/blob/main/docs/WML.md)（`data-zilt-*` 声明式绑定规格）。

## 6. 遇到问题时

1. 先查 **[常见问题与故障排查](/guide/faq)**，覆盖环境、构建、IPC/权限、打包更新、移动端的高频问题；
2. 查 API 名称、配置字段、事件清单：**[API 速查与配置手册](/guide/api-cheatsheet)**；
3. 仍未解决：带上 `zilt doctor` 输出、版本信息与最小复现，到 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提问（发帖模板见 [社区门户](/community/)）。
