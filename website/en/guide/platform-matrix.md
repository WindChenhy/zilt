# Platform Capability Matrix & Boundaries

## 0. Which Guide Do I Read? (Handbook Index)

Jump straight to the hands-on chapter with copy-pasteable code for what you want to build:

| What you want to do | Read |
|---|---|
| New to Zilt: build a mental model and a learning order | [Learning Path & Core Concepts](/en/guide/learning-path) |
| Follow a complete tutorial: tray, hotkeys, ACL and packaging included | [Tutorial: Your First Complete App](/en/guide/first-app) |
| Scaffold a project, change app name/icon/frontend dirs, dev HMR, upgrade Zilt | [Getting Started & Config](/en/guide/getting-started) |
| Look up `window.zilt` APIs, `Config` fields, CLI, ACL scopes, WML, events | [API & Config Cheatsheet](/en/guide/api-cheatsheet) |
| Hit an error (setup / build / IPC permissions / packaging / mobile) | [FAQ & Troubleshooting](/en/guide/faq) |
| Write Zig commands, pass data, stream progress, bind buttons via HTML attributes | [Commands & IPC](/en/guide/commands-ipc) |
| Lock down page permissions, CSP, fs/http allowlists, Isolation, external links | [Security & ACL](/en/guide/security-acl) |
| Frameless titlebars, multi-window, embedded child WebView panels | [Windows & WebViews](/en/guide/windows-webviews) |
| Settings, file read/write, SQLite/MySQL, HTTP/WS, file dialogs, subprocesses | [Data, Storage, Files & Network](/en/guide/data-storage-network) |
| Tray popovers, menus/context menus, global hotkeys, deep links, single instance | [Tray, Menus, Hotkeys & Deep Links](/en/guide/menus-tray-hotkeys) |
| Load third-party plugins, write plugin manifests, manage permissions/settings | [Plugins](/en/guide/plugins) |
| Build installers, sign packages, configure GitHub Releases auto-updates & rollback | [Packaging & Updates](/en/guide/packaging-updates) |
| Build iOS/Android apps, let AI assistants call your commands (MCP), automate screenshots | [Mobile, MCP & Debugging](/en/guide/mobile-mcp-agent) |

Zilt maintains a single machine-readable capability source of truth (`src/zilt/platform/interface.zig`) with strict CI rules: **implemented features must be registered, and unimplemented features must not be claimed.** All numbers below are enforced against source by `zig build check-docs`.

As of v1.0.1, Zilt defines **77 unique capabilities** across platforms:

| Platform | Implemented | WebView / Native Stack |
|---|---|---|
| Windows | **63** | WebView2 (hand-written COM bindings) + Win32 |
| Linux | **55** | GTK4 (default) / GTK3 legacy + WebKitGTK |
| macOS | **51** | WKWebView + Cocoa / AppKit |
| iOS | **30** | WKWebView + UIKit (includes mobile-only `data_partition` / `incognito`) |
| Android | **28** | Android System WebView + native shell bridge |

> Mobile counts are lower because mobile OSes do not expose desktop window concepts (e.g. system tray, arbitrary floating windows). Mobile parity is measured on the shared 28-item intersection, while platform-specific extras (like iOS per-window data stores and incognito) are tracked separately. For the full 77-item table, see [ZILT.md §2](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md).

## Desktop Highlights

- **Multi-window & window control**: create/destroy, parent-child, frameless, always-on-top, fullscreen, `window mask` (macOS uses a layer alpha mask for shape, rectangular hit-testing), and persisted window geometry.
- **Child WebViews (`webviews.*`)**: embed multiple independent webviews in a window with bounds, navigation, user agent, and JS evaluation. On macOS, `tray_attach_window` turns a tray icon left-click into a popover-like attached window.
- **Tray & native menus**: menu-mode and attach-mode trays, dynamic context menus, and custom menu icons.
- **System integration**: open/save dialogs, drag & drop, clipboard, global hotkeys, autostart, system notifications, file associations (all 3 desktop OSes), and file watching (`fs_watch`).
- **WebView profiles & isolation**: four WebView2 runtime distribution modes on Windows, per-window `partition` (persistent isolated storage) and `incognito` windows.

## Known Boundaries (honest list for v1.0.1)

These items are **unsupported or limited by design / OS constraints** — please evaluate before committing:

| Item | Status |
|---|---|
| Per-window proxy on macOS (`per_window_proxy`) | **Not supported.** WebKit's `WKWebsiteDataStore.proxyConfigurations` is exposed only via a Swift overlay API with no Objective-C constructible class. Explicitly listed in `must_not_have`. |
| Android per-window storage isolation / incognito | Not supported by Android System WebView API. |
| CDP (Chrome DevTools Protocol) | Full CDP is Windows-only (WebView2). CDP calls on macOS/Linux child webviews return `NotSupported`. |
| Virtual input `input.*` | Implemented on Windows only (used by automation and Agent tooling). |
| Non-zero-copy binary IPC | Windows supports native binary messaging; macOS/Linux binary frames are delivered via base64 text chunks (not zero-copy). |
| `.app` bundle delta updates | Whole-bundle signing forces full-bundle staging on macOS; bare binary delta is supported. |
| Mobile physical device verification | iOS/Android have compile checks and simulator/emulator CI evidence, but **physical-device verification is currently deferred** (no test devices available). Validate on your own hardware. |
| External security audit & package signing | No independent third-party security audit has been commissioned yet; official Release assets are unsigned/unnotarized (see [Packaging & Signing](/en/guide/packaging-updates)). |

## Detailed Comparison with Tauri 2 and Wails 3

For an item-by-item fact-checked comparison (with citations on GTK versions, Wails v3 release status, binary sizes, delta updates, multi-window support, etc.), read the repository document:

👉 [COMPARISON_TAURI2_WAILS3.md](https://github.com/WindChenhy/zilt/blob/main/docs/COMPARISON_TAURI2_WAILS3.md)
