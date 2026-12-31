---
i18nFallback: true
---

# Learning Path & Core Concepts

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

New to Zilt and not sure which page to read first? This page builds a mental model in a few minutes (what's inside a project, what happens during a build, which concepts matter), then lays out the shortest learning path from "run a template" to "ship your own app". Jump into the hands-on guides whenever you need details.

## 1. What Zilt Is (One-Minute Version)

Zilt makes "frontend in the system WebView, backend in Zig" an out-of-the-box experience:

- **Frontend**: HTML / CSS / JS, or any frontend framework (templates for Vue / React / Svelte / Solid / Preact / Angular / Vanilla / HTMX).
- **Backend**: Zig compiled into a single binary — no GC, no bundled browser engine, and **no local HTTP server**.
- **Transport**: everything goes through the system WebView's native message channel (Windows WebView2 `postMessage`, macOS/iOS `WKScriptMessageHandler`, Linux WebKitGTK script message, Android `WebMessageListener`). Page assets are served straight from embedded binary resources via custom schemes (`https://zilt.app`, `zilt://app`) or `WebViewAssetLoader`.
- **Capabilities**: windows & multi-window, IPC/events/streams, capability ACL, scoped filesystem, SQLite / HTTP / WebSocket, tray / menus / global hotkeys / notifications / deep links, plugin host, delta updates with rollback, NSIS / MSI / MSIX / deb / rpm / AppImage / DMG / APK / AAB packaging, iOS / Android shell projects, MCP and AI-agent automation.

Runtime model (simplified):

```text
┌──────────────────── System WebView (page + injected window.zilt runtime) ───────────────────┐
│   frontend: invoke / emit / on / channel / store / fs / sql / http / window / tray / …      │
└───────────────────────────────────▲───────────────────────────┬─────────────────────────────┘
                        upstream (JSON / binary)     downstream (events / results)
┌───────────────────────────────────┴───────────────────────────▼─────────────────────────────┐
│ Zig dispatch: builtins (__zilt.*) → custom commands (src/commands.zig) → plugin cmds (<p>.<c>)│
│   ├─ security.allowed: origin trust → deny list → capability ACL → resource scopes          │
│   └─ native backends per platform: window / fs / sql / http / tray / notifications / updater│
└─────────────────────────────────────────────────────────────────────────────────────────────┘
```

All five platforms share **one frontend runtime** and **one authorization model**; each target only swaps the transport and native backend implementations. Per-capability support and known limits live in the [Platform Matrix](/de/guide/platform-matrix).

## 2. What's Inside a Zilt Project

Projects created with `zilt new` are **vendored (self-contained)**: framework sources are copied into your project, so there is no Zig package-hash fetch and you can build offline.

```text
my-app/
├─ src/
│  ├─ main.zig          Entry point: Config (title/size/tray/menu/hotkeys/updater…) + zilt.run
│  ├─ commands.zig      JS → Zig commands (every pub fn is exposed to the frontend)
│  ├─ events.zig        JS → Zig event handlers
│  ├─ app_config.zig    Wires commands / events / assets + security (ACL whitelist lives here)
│  ├─ project.zig       App identity & frontend config: app_name / app_id / version / icon / frontend…
│  ├─ app_meta.zig      Build-time metadata (name / id / version / flavor, etc.)
│  ├─ zilt/             Vendored framework sources (including all five platform backends)
│  ├─ tools/            Build helpers, binding generator, packaging tool sources
│  └─ mobile_*.zig      Mobile library entry points
├─ frontend/            Frontend project (template; bindings/ holds TS bindings from zig build gen)
├─ packages/            6 standalone Zig packages (http / ws / sqlite / mysql / postgres / plugin-kit)
├─ build.zig            Build steps: frontend / run / dev / gen / test / bundle / pack …
├─ zilt.config.json     Flavor (dev / beta / prod) inheritance definitions
├─ zilt.dev.json / zilt.beta.json / zilt.prod.json   Per-environment overlays
└─ build.zig.zon        Zig dependencies and minimum_zig_version (requires 0.17.1)
```

What happens behind a single `zig build run`:

1. `build.zig` reads `src/project.zig` and the flavor JSON files to resolve app identity (name / app_id / version / icon) and frontend settings.
2. It scans `frontend.dist`, generating a content-addressed embedded asset table (`zilt_assets`) — assets are compiled into the binary.
3. The Zig backend is compiled and linked with the framework; output lands in `zig-out/bin/`.
4. At runtime the `window.zilt` runtime JS is injected. Pages call backend commands with `window.zilt.invoke(...)`; the backend pushes events to pages with `ctx.emit(...)`.

## 3. Six Concepts to Learn First

| Concept | In one sentence | Read more |
|---|---|---|
| Command / Event / Channel | Use `invoke` (Command) when you need a result; `emit` / `on` (Event) for notifications and pushes; `channel` for high-volume or binary streams | [Commands & IPC](/de/guide/commands-ipc) |
| Built-in APIs `window.zilt.*` | Call `store` / `fs` / `sql` / `http` / `ws` / `dialog` / `window` / `tray` / `menu` / `hotkey` / `notification` directly from JS — no Zig glue needed | [Data, Storage, Files & Network](/de/guide/data-storage-network), [Tray, Menus, Hotkeys & Deep Links](/de/guide/menus-tray-hotkeys) |
| Capability ACL & Scope | Fail-closed by default: commands, event send/receive, and `fs` / `http` / `shell` resources are authorized per window and origin | [Security & ACL](/de/guide/security-acl) |
| Flavors (dev / beta / prod) | Override app name, App ID (isolates data dir), update channel, window and security settings per environment | [Getting Started](/de/guide/getting-started) |
| Packaging & Updates | Packaging chains for Windows / Linux / macOS / mobile; updates use ed25519 signatures + delta patches + automatic rollback on failed health checks | [Packaging & Updates](/de/guide/packaging-updates) |
| Plugins (out-of-process) | Separate supervised process + manifest + permission matrix + reverse RPC; invoked from JS as `<plugin>.<command>` | [Plugins](/de/guide/plugins) |

Two naming rules beginners trip over most — remember these and you save a lot of time:

1. **Custom command argument keys are NOT auto-converted from camelCase to snake_case**: if your Zig struct says `file_path`, JS must pass `{ file_path: '...' }`. Stick to `snake_case` on both sides.
2. **Don't return borrowed stack memory**: allocate dynamic strings with `ctx.allocator` (e.g. `std.fmt.allocPrint`), never return a stack buffer.

## 4. Recommended Learning Path

### 4.1 Seven-step main track (each step has a verifiable outcome)

| Stage | Goal | Read | Verify |
|---|---|---|---|
| 1. Setup | Install Zig 0.17.1 and platform deps; doctor all green | [Getting Started](/de/guide/getting-started) §1 | `zig build doctor` |
| 2. First run | Generate a template project and open the first window | [Getting Started](/de/guide/getting-started) §2 | `zilt new ...` → `zig build run` |
| 3. Backend | Write commands, return data, raise errors, events, streams | [Commands & IPC](/de/guide/commands-ipc) | `invoke('greet', { name: 'Zilt' })` |
| 4. Frontend | Build the page, embed assets, TS bindings, dev mode | **[Tutorial: Your First Complete App](/de/guide/first-app)** | `zig build gen` produces bindings |
| 5. Data & system APIs | Settings store, files, SQLite, HTTP/WS, dialogs, subprocesses, tray, hotkeys, notifications | [Data, Storage, Files & Network](/de/guide/data-storage-network), [Tray, Menus, Hotkeys & Deep Links](/de/guide/menus-tray-hotkeys) | Copy-paste snippets in each chapter |
| 6. Lock down security | Replace `"*"` with explicit capabilities, add scopes, CSP, Isolation | [Security & ACL](/de/guide/security-acl) | App still works after narrowing |
| 7. Ship & go further | Icon, packaging, auto-update; multi-window / plugins / mobile / MCP | [Packaging & Updates](/de/guide/packaging-updates), [Windows & WebViews](/de/guide/windows-webviews), [Plugins](/de/guide/plugins), [Mobile, MCP & Debugging](/de/guide/mobile-mcp-agent) | `zig build bundle` (Windows) / `zig build pack` (Linux) |

::: tip Fastest way to get started
Not sure where to begin? Follow **[Tutorial: Your First Complete App](/de/guide/first-app)** and build a todo-list desktop app from scratch: create project → Zig command → frontend → tray & hotkeys → tighten ACL → app name, icon and version → package. Every step has complete, runnable code.
:::

### 4.2 Pick a path by background

- **Frontend developer**: Getting Started → Tutorial → Data, Storage, Files & Network → Security & ACL. Pick a framework template (Vue / React / Svelte…) in Getting Started §2.
- **Zig / backend developer**: Learning Path (this page) → Commands & IPC → Plugins → Packaging & Updates.
- **Migrating from Tauri 2 / Wails 3**: Platform Matrix (including item-by-item comparison and known limits) → Commands & IPC → Security & ACL → Tray, Menus, Hotkeys & Deep Links.
- **Preparing a tool surface for AI agents**: [Mobile, MCP & Debugging](/de/guide/mobile-mcp-agent) §2 — every function in `commands.zig` automatically becomes an MCP tool.

## 5. Where to Read Real Code

- **App templates**: 12 frontend templates under `templates/` in the repo (`zilt new --list`: vanilla / htmx / vue / react / svelte / solid / preact / angular plus TS variants) and the mobile shell project in `templates/mobile/`.
- **Plugin examples**: `plugins/demo` (Zig: echo / fail / emit / host fs / host http / menu / settings) and `plugins/pilot-store` (Node, owns its state).
- **Official plugins**: 10 dependency-free Node MCP plugins under `plugins/official/` (github / llm / rss / backup / markdown / crypto / cron / archive / diff / upload).
- **Standalone package examples**: `examples/standalone-packages/` (use the 6 standalone Zig packages without the desktop shell).
- **Full manual**: [docs/ZILT.md](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md) (architecture, 77-capability matrix, configuration, decision records, known limits), [docs/PLUGIN_API.md](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md) (source-generated plugin API reference), [docs/WML.md](https://github.com/WindChenhy/zilt/blob/main/docs/WML.md) (`data-zilt-*` declarative binding spec).

## 6. When You Get Stuck

1. Check **[FAQ & Troubleshooting](/de/guide/faq)** first — environment, build, IPC/permissions, packaging/updates, mobile.
2. Look up API names, config fields and events in the **[API & Config Cheatsheet](/de/guide/api-cheatsheet)**.
3. Still stuck? Ask in [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) with `zilt doctor` output, version info and a minimal reproduction (posting template in the [Community Hub](/de/community/)).

