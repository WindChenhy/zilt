---
layout: home

hero:
  name: Zilt
  text: "Zig + 系统 WebView 跨平台应用框架"
  tagline: "无 GC 单二进制 · 极小安装包 · 严格权限 ACL · 差分回滚更新 · 桌面与移动五平台"
  image:
    src: /logo.svg
    alt: "Zilt Logo"
  actions:
    - theme: brand
      text: "快速开始"
      link: /guide/getting-started
    - theme: alt
      text: "浏览平台能力矩阵"
      link: /guide/platform-matrix
    - theme: alt
      text: "加入社区讨论"
      link: https://github.com/WindChenhy/zilt/discussions

features:
  - icon: ⚡
    title: "极小产物与原生性能"
    details: "后端使用 Zig 编写，无运行时 GC 负担，直接驱动系统 WebView（WebView2 / WKWebView / WebKitGTK）。v1.0.1 Windows NSIS 安装包约 1.37 MB。"
  - icon: 🔒
    title: "默认严格的细粒度 ACL"
    details: "前后端命令、事件订阅与接收均按 capability 白名单授权；支持 Isolation Pattern 隔离、CSP、插件运行时权限申请与撤销。"
  - icon: 🔄
    title: "内置差分更新与回滚"
    details: "支持二进制差分补丁（ed25519 验签 + SHA256 复核）、健康检查失败自动回滚与自动重启，可直接配合 GitHub Releases 做免费分发。"
  - icon: 🖥️
    title: "五平台能力矩阵"
    details: "Windows / macOS / Linux（默认 GTK4）桌面三端 + iOS / Android 移动端，共登记 77 项独立能力，支持多窗口、子 WebView 与窗口 mask。"
  - icon: 🧩
    title: "插件平台 v2 与开放生态"
    details: "进程外插件监督、权限矩阵、反向 RPC 与 30 个官方插件（10 Node + 20 纯 Zig 原生），支持进程内命令与外部插件协同。"
  - icon: 🤖
    title: "为 Agent 时代设计"
    details: "内置 MCP stdio 直连与 Agent 生命周期工具面，配合命令内省与 `zilt shot` 截图能力，让 AI 工具也能驱动和调试桌面应用。"
---

## 具体教程（按模板选）

| 教程 | 模板 / 框架 | 你会做出什么 |
|---|---|---|
| [笔记应用](/guide/tutorial-notes) | Vanilla | 双栏笔记应用：原生文件对话框导入导出 JSON、500ms 防抖自动保存、字数统计 |
| [待办清单（Vanilla）](/guide/first-app) | Vanilla | 托盘常驻待办：命令/事件、托盘菜单、全局快捷键、ACL、打包 |
| [待办清单（React + TypeScript）](/guide/tutorial-react-todo) | react-ts | 自动生成 TS 类型绑定、React 集成、`zig build dev` HMR 开发 |
| [教程总览](/guide/tutorials) | — | 按模板 / 框架 / 应用类型选择教程 |

## 从哪里开始学？

| 你的目标 | 推荐入口 |
|---|---|
| 第一次了解 Zilt | [学习路径与核心概念](/guide/learning-path)：10 分钟建立项目结构与核心概念，附七步学习路线 |
| 马上动手做一个应用 | [实战教程：第一个完整应用](/guide/first-app)：从零做出带托盘、快捷键、ACL 安全收敛和打包的待办清单应用 |
| 查 API / 配置 / 事件 / WML / ACL | [API 速查与配置手册](/guide/api-cheatsheet) |
| 遇到报错或不确定平台是否支持 | [常见问题与故障排查](/guide/faq)、[平台能力矩阵](/guide/platform-matrix) |
| 想参与社区 | [社区门户](/community/)：提问、提案、展示作品、翻译与贡献 |

::: tip 社区与文档
官方文档与社区均托管在 GitHub 免费基础设施上。使用过程中遇到任何问题，欢迎前往 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) 提问，或到 [社区门户](/community/) 了解如何参与。
:::
