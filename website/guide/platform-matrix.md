# 平台能力矩阵与已知边界

## 0. 我该看哪一页？（使用手册速查）

按你想做的事直接跳对应实战章节，里面都有可直接抄的代码示例：

| 你想做什么 | 去哪看 |
|---|---|
| 第一次接触 Zilt：建立核心概念 + 知道按什么顺序学 | [学习路径与核心概念](/guide/learning-path) |
| 跟着完整教程做一个带托盘、快捷键、权限控制和打包的应用 | [实战教程：第一个完整应用](/guide/first-app) |
| 搭建项目、改包名/图标/前端目录、dev 热更、升级框架版本 | [快速开始与项目配置](/guide/getting-started) |
| 查 `window.zilt` API、`Config` 字段、CLI、ACL scope、WML 属性、事件清单 | [API 速查与配置手册](/guide/api-cheatsheet) |
| 遇到报错（环境/构建/IPC 权限/打包更新/移动端） | [常见问题与故障排查](/guide/faq) |
| 写 Zig 命令、前后端互传数据、流式进度推送、HTML 属性绑定按钮 | [命令与前后端 IPC](/guide/commands-ipc) |
| 限制页面权限、配 CSP、文件/网络白名单、Isolation 隔离、外链策略 | [安全模型与 ACL](/guide/security-acl) |
| 无边框窗口、自定义标题栏、多窗口、内嵌子 WebView 面板 | [多窗口与子 WebView](/guide/windows-webviews) |
| 存设置、读写文件、SQLite/MySQL 数据库、HTTP/WS、选文件弹窗、跑子进程 | [数据存储、文件与网络](/guide/data-storage-network) |
| 托盘弹窗、菜单栏/右键菜单、全局快捷键、URL Scheme 深链接、单实例 | [托盘、菜单、快捷键与深链接](/guide/menus-tray-hotkeys) |
| 加载第三方插件、写插件 manifest、管理插件权限与设置 | [插件体系](/guide/plugins) |
| 打安装包、配签名证书、配 GitHub Releases 自动更新与回滚 | [打包、签名与自动更新](/guide/packaging-updates) |
| 做 iOS/Android 应用、接 AI 助手（MCP）调用应用命令、自动截图 | [移动端、MCP 与调试](/guide/mobile-mcp-agent) |

Zilt 维护一份唯一的机器可读能力清单（`src/zilt/platform/interface.zig`），并强制执行**防漏登记、防虚报**：已实现的能力必须登记，未实现的能力禁止登记。文档中的数字由 `zig build check-docs` 强制与源码保持一致。

当前（v1.0.1）共登记 **77 项独立能力**，各平台已实现计数如下：

| 平台 | 已实现能力数 | 主要技术底座 |
|---|---|---|
| Windows | **63** | WebView2（手写 COM 绑定）+ Win32 |
| Linux | **55** | GTK4（默认）/ GTK3 legacy + WebKitGTK |
| macOS | **51** | WKWebView + Cocoa / AppKit |
| iOS | **30** | WKWebView + UIKit（含移动端专属 `data_partition` / `incognito`） |
| Android | **28** | Android WebView + Kotlin/Java 桥接壳 |

> 移动端能力数少于桌面端属于预期：移动 OS 本身不提供部分桌面窗口概念（如系统托盘、任意窗口拖拽缩放），同时移动端也拥有少量独占能力（如 iOS 的按窗口数据分区与无痕模式），因此跨平台对等集合按 28 项交集计算。完整 77 项逐项支持表见 [ZILT.md §2 平台能力矩阵](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md)。

## 桌面端亮点能力

- **多窗口与窗口管理**：多窗口创建/销毁、父子窗口、无边框、置顶、全屏、`window mask`（macOS 用图层 alpha 裁剪外观，命中区域仍为矩形）、窗口状态持久化。
- **子 WebView（`webviews.*`）**：在主窗口内嵌多个独立 WebView 视图并控制位置尺寸、导航、用户代理与 JS 执行。macOS 的 `tray_attach_window` 还能让菜单栏托盘图标左键直接唤起附着窗口。
- **系统托盘与菜单**：多模式托盘（菜单模式 / attach 附着窗口模式）、动态菜单、托盘图标与菜单图标。
- **系统集成交互**：文件/目录对话框、拖放、剪贴板、全局快捷键、开机自启、系统通知、文件关联（三桌面端支持）、文件监听（`fs_watch`）。
- **WebView 隔离与 profile**：Windows WebView2 四种运行时供应模式、按窗口 `partition`（持久化分区）与 `incognito`（无痕）配置。

## 诚实披露的已知边界（v1.0.1）

以下项目**明确不支持或存在限制**，选型前请务必知悉：

| 项目 | 现状 |
|---|---|
| macOS 每窗口独立代理（`per_window_proxy`） | **未支持**。WebKit 的 `WKWebsiteDataStore.proxyConfigurations` 仅通过 Swift overlay API 暴露，没有可直接调用的 Objective-C 构造类。macOS 能力清单中明确登记为 `must_not_have`。 |
| Android 每窗口存储隔离 / 无痕 | Android 系统 WebView 无对应 API，不登记该能力。 |
| CDP（Chrome DevTools Protocol）调试 | 仅 Windows（WebView2）提供完整 CDP 支持；macOS / Linux 子 webview 的 CDP 调用返回 `NotSupported`。 |
| 虚拟输入 `input.*` | 仅 Windows 实装，用于自动化与 Agent 交互测试。 |
| 非零拷贝二进制 IPC | Windows 有原生二进制消息支持；macOS / Linux 的二进制帧投递基于 base64 文本分帧，非零拷贝。 |
| `.app` 束差分更新 | macOS 整束签名导致只能全量 staging，不做局部差分；裸二进制差分可用。 |
| 移动端真机验证 | iOS / Android 已具备编译检查与模拟器/emulator CI 验证，但**真机验证整体暂缓（当前无真机设备）**，标注未真机验证的能力请先在目标设备自测。 |
| 安全外审与安装包签名 | 独立第三方安全外审未委托执行；官方 Release 附件未做商业证书签名/公证（详见 [打包与签名](/guide/packaging-updates)）。 |

## 与 Tauri 2 / Wails 3 的详细对比

想看逐项事实对照（含 Tauri GTK3、Wails v3 版本状态、包体积、差分更新、多窗口支持等引用来源），阅读仓库里的对比文档：

👉 [COMPARISON_TAURI2_WAILS3.md](https://github.com/WindChenhy/zilt/blob/main/docs/COMPARISON_TAURI2_WAILS3.md)
