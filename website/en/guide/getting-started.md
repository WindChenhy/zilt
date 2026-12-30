# Getting Started

This guide walks you through creating and running your first Zilt app from source. Zilt scaffolds **vendored, self-contained projects**: the generator copies the framework runtime sources (`src/zilt`, `src/tools`) directly into your new project, so your app builds independently without fetching the framework through Zig's package manager.

## 1. Prerequisites

| Requirement | Version | Notes |
|---|---|---|
| Zig | **0.17.1** | Must match `minimum_zig_version` in `build.zig.zon`; Zig 0.x minor releases break syntax compatibility |
| Windows | Windows 10/11 + WebView2 Runtime | `makensis` required for NSIS installers |
| macOS | Xcode Command Line Tools | Provides the macOS SDK and `codesign` (free ad-hoc signing works locally) |
| Linux | GTK4 + WebKitGTK 6.0 dev packages (default) | e.g. on Ubuntu/Debian install `libgtk-4-dev`, `libwebkitgtk-6.0-dev`, `pkg-config`; GTK3 legacy is also supported |
| Frontend (optional) | Node.js 20+ | Plain `vanilla` templates don't require a Node build; Vue/React templates follow their `package.json` |

## 2. Clone and Self-Check

::: warning Current scaffolding status (honest note)
The npm package behind `npm create zilt-app` **has not been published to the npm registry yet** and will fail. Please use the source-based workflow below (a standalone prebuilt CLI package and npm publishing are planned next).
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # Builds the framework, tools and zilt CLI into zig-out/bin/
zig build doctor     # Checks Zig, WebView, GTK and packaging toolchain availability
```

## 3. Create a New Project

Scaffolding reads `src/` and `templates/` from the cloned `zilt` repository root, so **run these commands inside the cloned `zilt` directory**.

### Option A: Cross-platform `zilt new` (recommended, includes macOS)

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows (PowerShell or CMD)
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

Common flags:

- `-t, --template <name>`: frontend template name
- `-n, --name <name>`: project identifier (letters/digits/`-`/`_`, default `my-zilt-app`)
- `--list`: list all available templates

### Option B: `zig build init` (Windows / Linux hosts only)

`zig build init` is not registered on macOS hosts; macOS users should use Option A.

```sh
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

Windows PowerShell equivalent:

```powershell
$env:ZILT_INIT_TEMPLATE="vanilla"; $env:ZILT_INIT_NAME="my-app"; zig build init
```

All 12 templates: `vanilla`, `vue`, `react`, `svelte`, `solid`, `preact`, `htmx`, `angular`, plus TypeScript variants `vue-ts`, `react-ts`, `svelte-ts`, `preact-ts`.

## 4. Run and Develop

```sh
cd ../my-app

zig build dev         # Dev mode (dev config flavor, frontend HMR / reverse proxy)
zig build run         # Run with embedded assets
zig build gen         # Generate TypeScript bindings and capability manifest
zig build test        # Run project tests
zig build pack        # Package release artifacts for the current platform
```

### Generated project layout

```text
my-app/
├── build.zig / build.zig.zon   # Build script (with vendored framework sources)
├── src/
│   ├── main.zig                # zilt.Config and zilt.run entry point
│   ├── commands.zig            # Zig functions exposed to the frontend (typed TS bindings)
│   ├── events.zig              # Event definitions
│   └── app_config.zig          # Security ACL, assets and capability config
├── frontend/                   # Web frontend source
└── zilt.config.json            # dev / beta / prod flavor overrides
```

`zilt.config.json` lets you override `app_name`, `app_id` and `update_channel` per flavor (`dev` / `beta` / `prod`) and inherit settings with `extends`.

## 5. Next Steps

- Learn frontend/backend calls: [Commands & IPC](/en/guide/commands-ipc)
- Lock down app permissions: [Security & Capability ACL](/en/guide/security-acl)
- Ship installers and auto-updates: [Packaging, Signing & Updates](/en/guide/packaging-updates)
- Need help? Post your `zilt doctor` output in [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a)
