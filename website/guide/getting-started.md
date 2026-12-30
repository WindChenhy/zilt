# 快速开始

本指南带你从源码创建并运行第一个 Zilt 应用。Zilt 生成的项目采用 **vendored 自包含模式**：脚手架会把框架运行时源码（`src/zilt`、`src/tools`）直接复制进新项目，你的项目独立构建、不依赖 Zig 包管理器下载框架。

## 1. 环境准备

| 依赖 | 版本要求 | 说明 |
|---|---|---|
| Zig | **0.17.1** | 以 `build.zig.zon` 的 `minimum_zig_version` 为准；Zig 0.x 跨 minor 版本语法不兼容 |
| Windows | Windows 10/11 + WebView2 Runtime | 打包 NSIS 需 `makensis` |
| macOS | Xcode Command Line Tools | 需要 macOS SDK 与 codesign（本机 ad-hoc 签名免费可用） |
| Linux | GTK4 + WebKitGTK 6.0 开发包（默认） | 例如 Ubuntu/Debian 安装 `libgtk-4-dev`、`libwebkitgtk-6.0-dev`、`pkg-config`；亦支持 GTK3 legacy 模式 |
| 前端（可选） | Node.js 20+ | 纯 vanilla 模板不强制要求前端构建；Vue/React 等模板按模板内 `package.json` 安装 |

## 2. 获取框架并自检

::: warning 当前脚手架分发说明（如实告知）
`npm create zilt-app` 对应的 npm 包 **尚未发布到 npm registry**，暂时不要用它作为入口。请按下面的源码方式创建项目（后续版本会补齐独立 CLI 预编译包与 npm 发布）。
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # 编译框架、工具与 zilt CLI（输出到 zig-out/bin/）
zig build doctor     # 检查 Zig、WebView、GTK 与打包工具链环境
```

## 3. 创建新项目

脚手架默认读取框架仓库根目录下的 `src/` 与 `templates/`，因此**请在 clone 下来的 `zilt` 目录根部执行**。

### 方式 A：全平台通用（含 macOS 推荐）

使用刚编译出的 `zilt` CLI：

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows（PowerShell 或 CMD）
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

常用参数：

- `-t, --template <名称>`：指定前端模板
- `-n, --name <名称>`：项目名（字母/数字/`-`/`_`，默认 `my-zilt-app`）
- `--list`：列出全部可选模板

### 方式 B：`zig build init`（仅 Windows / Linux 宿主）

```sh
# macOS 宿主未注册 zig build init，请使用上面的方式 A
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

Windows PowerShell 等价写法：

```powershell
$env:ZILT_INIT_TEMPLATE="vanilla"; $env:ZILT_INIT_NAME="my-app"; zig build init
```

可用模板共 12 套：`vanilla`、`vue`、`react`、`svelte`、`solid`、`preact`、`htmx`、`angular`，以及对应的 TypeScript 变体 `vue-ts`、`react-ts`、`svelte-ts`、`preact-ts`。

## 4. 运行与开发

进入生成的项目目录：

```sh
cd ../my-app          # 或你指定的目录

zig build dev         # 开发模式（支持 dev 资产配置、前端热更 / HMR / 反代）
zig build run         # 以 embedded 内嵌资产模式直接运行
zig build gen         # 生成前端 TS 类型绑定与能力清单
zig build test        # 运行项目测试
zig build pack        # 打包当前平台发行产物
```

### 生成的项目结构

```text
my-app/
├── build.zig / build.zig.zon   # 构建脚本（已内嵌 vendored 框架源码）
├── src/
│   ├── main.zig                # zilt.Config 与 zilt.run 入口
│   ├── commands.zig            # 暴露给前端的 Zig 命令（自动导出 TS 类型）
│   ├── events.zig              # 事件定义
│   └── app_config.zig          # 安全 ACL、资产与能力配置
├── frontend/                   # Web 前端源码
└── zilt.config.json            # dev / beta / prod flavor 覆盖配置
```

`zilt.config.json` 支持按环境覆盖应用名、App ID 与更新通道（如 `dev` / `beta` / `prod`），并通过 `extends` 继承基础 flavor。

## 5. 下一步

- 学习前后端互调：阅读 [命令与前后端 IPC](/guide/commands-ipc)
- 收紧应用权限：阅读 [安全模型与权限 ACL](/guide/security-acl)
- 发布安装包与自动更新：阅读 [打包、签名与自动更新](/guide/packaging-updates)
- 遇到问题：带上 `zilt doctor` 输出到 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提问
