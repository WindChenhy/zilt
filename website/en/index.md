---
layout: home

hero:
  name: Zilt
  text: "Zig + Native WebView Apps"
  tagline: "Zero-GC single binary · Tiny installers · Strict ACL · Delta updates with rollback · Desktop & Mobile"
  image:
    src: /logo.svg
    alt: "Zilt Logo"
  actions:
    - theme: brand
      text: "Get Started"
      link: /en/guide/getting-started
    - theme: alt
      text: "Platform Matrix"
      link: /en/guide/platform-matrix
    - theme: alt
      text: "Join Community"
      link: https://github.com/WindChenhy/zilt/discussions

features:
  - icon: ⚡
    title: "Tiny Footprint, Native Speed"
    details: "Zig backend with no GC pauses, driving the OS WebView directly (WebView2 / WKWebView / WebKitGTK). v1.0.1 Windows NSIS installer is only ~1.37 MB."
  - icon: 🔒
    title: "Strict Capability ACL by Default"
    details: "Commands, event subscriptions and event delivery are gated by explicit capability allowlists. Supports Isolation Pattern, CSP, and runtime plugin permissions."
  - icon: 🔄
    title: "Built-in Delta Updates & Rollback"
    details: "Binary delta patches verified with ed25519 and SHA-256, automatic rollback on health-check failure, and auto-restart. Works directly with free GitHub Releases hosting."
  - icon: 🖥️
    title: "Five-Platform Reach"
    details: "Windows, macOS, Linux (GTK4 by default), iOS and Android — 77 unique capabilities registered, including multi-window, child webviews and window masks."
  - icon: 🧩
    title: "Plugin Platform v2"
    details: "Supervised out-of-process plugins with permission matrices and reverse RPC, plus 30 official plugins (10 Node + 20 pure Zig) and curated multi-source registries."
  - icon: 🤖
    title: "Built for the Agent Era"
    details: "Built-in MCP stdio server and agent lifecycle tooling, command introspection, and zilt shot screenshots so AI tools can drive and debug desktop apps."
---

## Tutorials by Template

| Tutorial | Template / framework | What you'll build |
|---|---|---|
| [Notes App](/en/guide/tutorial-notes) | Vanilla | Two-pane notes app with native file dialogs, JSON import/export, 500ms debounced autosave, word count |
| [Todo List (Vanilla)](/en/guide/first-app) | Vanilla | Tray-resident todo app: commands/events, tray menu, global hotkey, ACL, packaging |
| [Todo List (React + TypeScript)](/en/guide/tutorial-react-todo) | react-ts | Generated TS typed bindings, React integration, `zig build dev` HMR |
| [Tutorials Overview](/en/guide/tutorials) | — | Pick a tutorial by template / framework / app type |

## Where to Start?

| Your goal | Recommended entry |
|---|---|
| First time hearing about Zilt | [Learning Path & Core Concepts](/en/guide/learning-path): build a mental model in 10 minutes, plus a seven-step roadmap |
| Want to build an app right now | [Tutorial: Your First Complete App](/en/guide/first-app): build a todo app with tray, hotkeys, a tightened ACL and packaging from scratch |
| Look up APIs / config / events / WML / ACL | [API & Config Cheatsheet](/en/guide/api-cheatsheet) |
| Hit an error or unsure about platform support | [FAQ & Troubleshooting](/en/guide/faq), [Platform Matrix](/en/guide/platform-matrix) |
| Want to join the community | [Community Hub](/en/community/): ask questions, propose ideas, show your work, translate and contribute |

::: tip Community & Docs
Zilt's docs and community run on GitHub's free infrastructure. Ask questions in [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a), or visit our [Community Hub](/en/community/) to learn how to get involved. (简体中文文档在 [首页](/)。)
:::
