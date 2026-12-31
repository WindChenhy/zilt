# 快速开始与项目配置

本指南讲清楚三件事：**怎么拿到可编译的项目骨架、项目的配置都放在哪、日常开发与升级工作流怎么跑**。所有命令均对照 Zilt 1.0.1 的源码与脚手架实现。

::: tip 第一次接触 Zilt？
建议先读 [学习路径与核心概念](/guide/learning-path) 建立整体心智模型；想直接动手，跟着 [实战教程：第一个完整应用](/guide/first-app) 从零做一个带托盘、快捷键、权限控制和打包的待办应用。遇到报错查 [常见问题与故障排查](/guide/faq)。
:::

## 1. 环境准备与自检

| 依赖 | 要求 | 说明 |
|---|---|---|
| Zig | **0.17.1** | 必须与 `build.zig.zon` 的 `minimum_zig_version` 一致；Zig 0.x 跨 minor 语法不兼容 |
| Windows | Win10/11 + WebView2 Runtime | 打 NSIS 包需要 `makensis` |
| macOS | Xcode Command Line Tools | 提供 SDK 与 `codesign`；开发期 ad-hoc 签名免费可用 |
| Linux | GTK4 + WebKitGTK 6.0 开发包（默认） | Debian/Ubuntu 安装 `libgtk-4-dev libwebkitgtk-6.0-dev pkg-config`；GTK3 legacy 需另行准备对应 dev 包 |

clone 框架后先跑自检，把 Zig、WebView、GTK、打包工具链一次性查清楚：

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build
zig build doctor                  # 或直接执行 ./zig-out/bin/zilt doctor
./zig-out/bin/zilt doctor --json  # JSON 输出，适合脚本或 CI 解析
./zig-out/bin/zilt info           # 打印当前项目配置摘要
```

## 2. 创建项目与选择模板

::: warning `npm create zilt-app` 当前尚不可用
对应的 `create-zilt-app` npm 包**还没发布到 npm registry**。在补齐独立 CLI 预编译包与 npm 发布前，请统一用下面的源码脚手架。
:::

脚手架从 **`zilt` 仓库根目录**读取 `src/`（`src/zilt` + `src/tools`）和 `templates/`，因此请**在 clone 下来的 `zilt` 目录里执行**：

### 方式 A：`zilt new`（推荐，macOS 也必须用这个）

macOS 宿主没有注册 `zig build init`（`build.zig` 里是占位步骤），而 `zilt` CLI 全平台都有 `new` 子命令：

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t react-ts -n my-app

# Windows（PowerShell / CMD）
.\zig-out\bin\zilt.exe new ..\my-app -t react-ts -n my-app
```

### 方式 B：`zig build init`（Windows / Linux 宿主）

通过环境变量传参（Zig 0.17 的 `build` 步骤不能用 `b.args` 透传位置参数）：

```sh
ZILT_INIT_TEMPLATE=vue-ts ZILT_INIT_NAME=my-app ZILT_INIT_DEST=../my-app zig build init
```

```powershell
# Windows PowerShell
$env:ZILT_INIT_TEMPLATE="vue-ts"; $env:ZILT_INIT_NAME="my-app"; zig build init
```

### 模板怎么选

| 类型 | 模板名 | 适用场景 |
|---|---|---|
| 零构建 / 极简 | `vanilla`、`htmx` | 不想配 Vite、页面由 HTML/轻量 JS 构成，编译最快 |
| 主流前端框架（JS） | `vue`、`react`、`svelte`、`solid`、`preact`、`angular` | 熟悉的前端栈直接用 |
| TypeScript 变体 | `vue-ts`、`react-ts`、`svelte-ts`、`preact-ts` | 在对应基础模板上叠加 `.ts` 源码与 `typecheck`，配合 `zig build gen` 获得类型安全 |

生成的项目是 **vendored（自包含）模式**：框架运行时（`src/zilt`、`src/tools`）已经拷进你的项目里，不依赖 Zig 包 hash 拉取。

生成后的首次运行：

```sh
cd ../my-app

# Vite 系模板（vue / react / svelte / solid / preact / angular 及 TS 变体）：
# 先安装前端依赖并构建前端到 frontend/dist
cd frontend && npm install && cd ..
zig build frontend

# vanilla / htmx 模板没有 npm 依赖与构建步骤，直接：
zig build run
```

生成的工程结构、每个文件负责什么，见 [学习路径与核心概念 §2](/guide/learning-path)。

## 3. 配置文件都在哪：`src/project.zig` 与 `zilt.config.json`

新手最容易迷糊的是「包名、版本、图标、前端目录在哪里改」。它们分两层：

### 3.1 `src/project.zig`：纯 Zig 元数据（build 脚本与代码共用）

构建脚本直接 `@import` 它，不需要解析 JSON：

```zig
pub const app_name = "My App";
pub const publisher = "MyOrg";
pub const version = "0.1.0";
pub const app_id = "com.myorg.myapp";        // 影响数据目录路径与单实例标识
pub const exe_name = "my-app.exe";           // Windows 可执行文件名

// 自定义图标（相对项目根）；null = 内置图标。先用 CLI 生成多尺寸 .ico：
// zilt icon assets/logo.png -o frontend/app.ico --sizes 16,32,48,256
pub const icon: ?[]const u8 = "frontend/app.ico";

// 随安装包分发的资源：目录整树复制，单文件原样复制（落到 <安装目录>/resources/...）
pub const resources = [_][]const u8{ "resources" };

// external_bin sidecar：放 <项目根>/bin/<name>-<triple>[.exe]（如 bin/ffmpeg-x86_64-windows-gnu.exe）
// 打包时落到主程序 exe 旁边；运行时配合 window.zilt.process.spawn 调用（argv[0] 传绝对路径）
pub const external_bin = [_][]const u8{};

// 前端构建四件套 + dev 代理设置
pub const frontend = .{
    .dir = "frontend",              // package.json 所在目录
    .dist = "frontend/dist",        // 构建产物目录（嵌入来源；vanilla 模板可等于 dir）
    .dev_command = @as(?[]const u8, "npm run dev"), // dev 时自动启动的前端命令
    .dev_url = @as(?[]const u8, "http://localhost:5173"), // 直连此 dev server（HMR 由它负责）
    .build_command = @as(?[]const u8, "npm run build"),
    // true = 反代模式：保持应用自身 custom scheme origin，把请求转发给 dev_url
    // 适合依赖同源 Cookie / fetch / Service Worker 的前端项目
    .dev_proxy = false,
    .wait_timeout_secs = 90,        // 等待 dev server 就绪的超时秒数
};
```

`frontend.dist` 会被 `build.zig` 的代码生成转成内嵌资产表（`zilt_assets`），供 `zig build run`（内嵌模式）与打包发布使用；`zig build frontend` 步骤专门负责构建前端并嵌入。

### 3.2 `zilt.config.json` 与 flavor（dev / beta / prod 环境隔离）

脚手架同时生成了 `zilt.dev.json`、`zilt.beta.json`、`zilt.prod.json`（flavor 文件）和 `zilt.config.json`（含 `flavors` 继承定义）。常见用法是用环境名区分**应用名、App ID（隔离 dev 数据目录）与更新通道**：

```json
{
  "flavors": {
    "dev": { "app_name": "My App Dev", "app_id": "com.myorg.myapp.dev", "update_channel": "dev" },
    "beta": { "extends": "dev", "app_name": "My App Beta", "app_id": "com.myorg.myapp.beta", "update_channel": "beta" },
    "prod": { "extends": "dev", "app_name": "My App", "app_id": "com.myorg.myapp", "update_channel": "stable" }
  }
}
```

编译时框架还会根据 flavor 生成 `flavor_gen`（提供 `window` 与 `security` 覆盖补丁），模板 `src/main.zig` 末尾的 `try zilt.run(comptime flavor.window.apply(config));` 会自动应用窗口配置覆盖。

## 4. 日常开发命令与模式选择

| 命令 | 作用 | 何时用 |
|---|---|---|
| `zig build dev` | dev 模式运行：启动 `dev_command` 并等待 `dev_url`，注入 `ZILT_DEV_URL` / `ZILT_DEV_PROXY`（Windows 用内置 `zilt-dev`，Linux / macOS 用项目内 `scripts/dev.sh`） | 日常改前端，要 HMR |
| `zig build run` | 以 embedded 内嵌资产模式运行 | 验证内嵌资源、自定义 origin 下的行为是否与发布版一致 |
| `zig build frontend` | 执行前端构建并生成内嵌资产代码 | 改了前端要重新内嵌时 |
| `zig build test` | 跑项目 Zig 单元测试 | 每次提交前 |
| `zilt build --flavor prod` | 等价于 `zig build -Dflavor=prod`（可加 `--config extra.json` 透传 `-Dconfig=...`） | 编译指定环境的版本，读取 `zilt.<flavor>.json` |
| `zig build bundle` | Windows 打包产出 zip + `setup.exe` | Windows 本地快速打包 |
| `zig build pack` | 多平台打包编排 | 生成安装包（详见 [打包与自动更新](/guide/packaging-updates)） |

前端热更三选一（按优先级/场景理解）：
1. **`dev_url` 直连**：`Config.dev.url`（或 `frontend.dev_url`）指向 Vite dev server（如 `http://localhost:5173`），HMR 完全交给前端工具链。
2. **反代模式**：`frontend.dev_proxy = true` 时注入 `ZILT_DEV_PROXY`，页面 origin 保持 `https://zilt.app` 这类自定义协议，请求代理到 Vite——解决跨域 Cookie 与 Service Worker 问题。
3. **`dev.dir` 磁盘轮询**：不配 dev server 时直接读磁盘目录，改动后触发重载（适合 `vanilla`/`htmx` 无构建模板）。

## 5. `zilt` CLI 完整速查

框架根目录跑完 `zig build` 后，可执行文件在 `zig-out/bin/zilt`（Windows 为 `zilt.exe`），也可加入 `PATH`：

| 子命令 | 用法与说明 |
|---|---|
| `doctor` | 检查构建环境；`--json` 输出机器可读结果；`--gtk=gtk3` 检查 GTK3 legacy 包名 |
| `info` | 打印当前项目配置摘要 |
| `new <dir> [-t 模板] [-n 名称]` | 生成自包含项目；`--list` 列出全部 12 个模板 |
| `build` | `zilt build [--flavor dev\|beta\|prod] [--config extra.json] [zig build 参数...]` |
| `upgrade [dir]` | 升级项目内 vendored 框架源码；`--check` 只报告差异不改文件；`--framework-root <路径>` 指定框架源 |
| `icon <in.png>` | PNG 转多尺寸 `.ico`：`-o out.ico --sizes 16,32,48,256` |
| `mcp [app]` | 以 MCP stdio 启动应用（支持 `zilt mcp agent` 子模式），详见 [移动端、MCP 与调试](/guide/mobile-mcp-agent) |
| `shot [app]` | 启动应用并截图保存 PNG：`-o out.png --settle 500 --timeout 10000` |
| `npm-pack` | 打包 `@zilt/runtime` npm 包（`-o 目录 --name 包名 --version 版本`） |
| `self-update` | CLI 自更新（`--manifest <url> --pubkey <64hex> [--github owner/repo] [--channel stable\|beta]`） |
| `version` | 打印版本 |

## 6. 如何升级项目里的 vendored 框架

Zilt 项目自带框架源码，所以框架发新版（比如 1.0.1 → 1.0.2）时**不会**因为改了远端依赖就自动变，而是需要你显式升级：

```sh
# 在框架仓库构建新版 CLI（或准备新版本框架源码目录），先 dry-run 对比
zilt upgrade . --check --framework-root /path/to/new-zilt

# 确认差异后正式同步 src/zilt 与 src/tools 到你的项目
zilt upgrade . --framework-root /path/to/new-zilt

# 升级后必跑
zig build test
zig build check-docs      # 若项目内保留了该门禁
```

## 7. 下一步

- 还没建立整体概念 / 想系统学习：[学习路径与核心概念](/guide/learning-path)
- 想跟着完整教程做一个应用：[实战教程：第一个完整应用](/guide/first-app)
- 写后端接口给前端调用：[命令与前后端 IPC](/guide/commands-ipc)
- 做无边框窗口、多窗口、嵌入子 WebView：[多窗口与子 WebView](/guide/windows-webviews)
- 读写文件、用 SQLite、发 HTTP 请求：[数据存储、文件与网络](/guide/data-storage-network)
- 配托盘弹窗、菜单、全局快捷键：[托盘、菜单、快捷键与深链接](/guide/menus-tray-hotkeys)
- 查 API / Config 字段 / 事件清单：[API 速查与配置手册](/guide/api-cheatsheet)
- 遇到报错：[常见问题与故障排查](/guide/faq)
