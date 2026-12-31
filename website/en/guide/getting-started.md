# Getting Started & Project Configuration

This guide covers three things thoroughly: **how to scaffold a buildable project, where every configuration setting lives, and the daily development & framework upgrade workflow**. Everything matches Zilt 1.0.1's source and scaffold implementation.

::: tip New to Zilt?
Start with [Learning Path & Core Concepts](/en/guide/learning-path) for the big picture. If you prefer learning by building, follow [Tutorial: Your First Complete App](/en/guide/first-app) to create a todo app with tray, hotkeys, tightened ACL and packaging. Hitting errors? See [FAQ & Troubleshooting](/en/guide/faq).
:::

## 1. Prerequisites & Environment Self-Check

| Dependency | Requirement | Notes |
|---|---|---|
| Zig | **0.17.1** | Must match `minimum_zig_version` in `build.zig.zon` (Zig 0.x breaks syntax compatibility across minors) |
| Windows | Win 10/11 + WebView2 Runtime | `makensis` required for NSIS installers |
| macOS | Xcode Command Line Tools | Provides the SDK and `codesign` (free local ad-hoc signing works) |
| Linux | GTK4 + WebKitGTK 6.0 dev packages (default) | Debian/Ubuntu: `libgtk-4-dev libwebkitgtk-6.0-dev pkg-config` |

Clone the framework, build once, and run the environment doctor:

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build
zig build doctor                  # or: ./zig-out/bin/zilt doctor
./zig-out/bin/zilt doctor --json   # Machine-readable JSON for scripts/CI
./zig-out/bin/zilt info            # Print resolved project configuration summary
```

## 2. Creating a Project & Choosing a Template

::: warning `npm create zilt-app` not available yet
The `create-zilt-app` npm package **has not been published to npm registry yet**. Until standalone prebuilt CLI binaries and npm publishing ship, scaffold from source as shown below.
:::

Scaffolding reads `src/` (`src/zilt` + `src/tools`) and `templates/` from the **`zilt` repository root**, so **run these commands inside the cloned `zilt` directory**.

### Option A: `zilt new` (recommended — required on macOS hosts)

`zig build init` is not registered on macOS hosts; `zilt new` works on all platforms:

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t react-ts -n my-app

# Windows (PowerShell / CMD)
.\zig-out\bin\zilt.exe new ..\my-app -t react-ts -n my-app
```

### Option B: `zig build init` (Windows / Linux hosts)

Parameters are passed via environment variables:

```sh
ZILT_INIT_TEMPLATE=vue-ts ZILT_INIT_NAME=my-app ZILT_INIT_DEST=../my-app zig build init
```

```powershell
# Windows PowerShell
$env:ZILT_INIT_TEMPLATE="vue-ts"; $env:ZILT_INIT_NAME="my-app"; zig build init
```

### Which template should I pick?

| Category | Templates | When to use |
|---|---|---|
| Zero-build / minimal | `vanilla`, `htmx` | Plain HTML/lightweight JS without Vite — fastest builds |
| Mainstream frameworks (JS) | `vue`, `react`, `svelte`, `solid`, `preact`, `angular` | Your favorite web stack out of the box |
| TypeScript variants | `vue-ts`, `react-ts`, `svelte-ts`, `preact-ts` | Base template plus `.ts` sources & typecheck — pairs great with `zig build gen` |

Generated projects are **vendored (self-contained)**: the framework runtime (`src/zilt`, `src/tools`) is copied into your project and builds offline without fetching Zig package hashes.

First run after scaffolding:

```sh
cd ../my-app

# Vite-based templates (vue / react / svelte / solid / preact / angular and TS variants):
# install frontend deps and build frontend/dist first
cd frontend && npm install && cd ..
zig build frontend

# vanilla / htmx templates have no npm deps or build step — just run:
zig build run
```

See [Learning Path & Core Concepts](/en/guide/learning-path) for the generated project layout and what each file does.

## 3. Where Configuration Lives: `src/project.zig` vs `zilt.config.json`

### 3.1 `project.zig` — App metadata, icon, resources, frontend settings

Imported directly by `build.zig` (`templates/vanilla/project.zig.tmpl` is placed at the project root as `project.zig`):

```zig
pub const app_name = "My App";
pub const publisher = "MyOrg";
pub const version = "0.1.0";
pub const app_id = "com.myorg.myapp";        // Drives app data directory and single-instance identity
pub const exe_name = "my-app.exe";           // Windows executable file name

// App icon (.ico relative to project root); null = built-in icon.
// Generate multi-size .ico with: zilt icon assets/logo.png -o frontend/app.ico --sizes 16,32,48,256
pub const icon: ?[]const u8 = "frontend/app.ico";

// Files/directories bundled into <install-dir>/resources/...
pub const resources = [_][]const u8{ "resources" };

// External sidecar binaries: place at bin/<name>-<triple>[.exe]
// (e.g. bin/ffmpeg-x86_64-windows-gnu.exe). Bundled next to the main executable.
pub const external_bin = [_][]const u8{};

// Frontend build settings (semantically aligned with Tauri's build config)
pub const frontend = .{
    .dir = "frontend",              // Directory containing package.json
    .dist = "frontend/dist",        // Build output embedded into the binary
    .dev_command = @as(?[]const u8, "npm run dev"), // Auto-spawned dev command
    .dev_url = @as(?[]const u8, "http://localhost:5173"), // Connect directly to Vite dev server (HMR)
    .build_command = @as(?[]const u8, "npm run build"),
    // true = reverse-proxy mode: keep the app custom scheme origin (https://zilt.app)
    // and forward asset requests to dev_url. Best for same-origin cookies / fetch / SW!
    .dev_proxy = false,
    .wait_timeout_secs = 90,
};
```

`frontend.dist` is turned into embedded asset tables (`zilt_assets`) used by `zig build run` and release packages. `zig build frontend` builds the frontend and embeds it.

### 3.2 `zilt.config.json` & Flavors (`dev` / `beta` / `prod`)

Scaffolds include `zilt.dev.json`, `zilt.beta.json`, `zilt.prod.json` (flavor files) and `zilt.config.json` (flavor inheritance). A typical setup isolates app name, App ID (separate dev data directory!) and update channel:

```json
{
  "flavors": {
    "dev": { "app_name": "My App Dev", "app_id": "com.myorg.myapp.dev", "update_channel": "dev" },
    "beta": { "extends": "dev", "app_name": "My App Beta", "app_id": "com.myorg.myapp.beta", "update_channel": "beta" },
    "prod": { "extends": "dev", "app_name": "My App", "app_id": "com.myorg.myapp", "update_channel": "stable" }
  }
}
```

At build time the framework generates `flavor_gen` with `window` and `security` overrides. The scaffold's `src/main.zig` ends with `zilt.run(comptime flavor.window.apply(config))` which applies those window overrides automatically.

## 4. Daily Build & Run Commands

| Command | What it does | When to use |
|---|---|---|
| `zig build dev` | Dev mode: spawns `dev_command` and waits for `dev_url`, injecting `ZILT_DEV_URL` / `ZILT_DEV_PROXY` (built-in `zilt-dev` on Windows; project `scripts/dev.sh` on Linux / macOS) | Frontend development with HMR |
| `zig build run` | Runs with embedded assets | Verifying embedded assets and custom-origin behavior |
| `zig build frontend` | Runs frontend build and embeds output | After changing frontend for embedded runs |
| `zig build test` | Runs Zig unit tests | Before every commit |
| `zilt build --flavor prod` | Translates to `zig build -Dflavor=prod` (also `--config extra.json` → `-Dconfig=...`) | Building a specific flavor (reads `zilt.<flavor>.json`) |
| `zig build bundle` | Windows: builds `zip` + NSIS `setup.exe` | Quick Windows packaging |
| `zig build pack` | Multi-platform packaging orchestration | `deb` / `rpm` / `appimage` / macOS (see [Packaging & Updates](/en/guide/packaging-updates)) |

Three ways frontend hot reload works:
1. **`dev_url` direct connection**: `Config.dev.url` (or `frontend.dev_url`) points to Vite's server; Vite owns HMR.
2. **Reverse proxy mode**: `frontend.dev_proxy = true` injects `ZILT_DEV_PROXY` so the page keeps the app custom origin while proxying to Vite — solves cross-origin cookie & Service Worker issues.
3. **`dev.dir` polling**: without a dev server, serves files straight from disk and reloads on change (great for `vanilla`/`htmx`).

## 5. Full `zilt` CLI Reference

After running `zig build` in the framework repo, the `zilt` binary is in `zig-out/bin/zilt` (`zilt.exe` on Windows). You can add it to `PATH`:

| Subcommand | Usage |
|---|---|
| `doctor` | Check build environment (`--json` for JSON, `--gtk=gtk3` for GTK3 legacy package checks) |
| `info` | Print current project configuration summary |
| `new <dir> [-t template] [-n name]` | Scaffold a self-contained project (`--list` to list all 12 templates) |
| `build` | `zilt build [--flavor dev\|beta\|prod] [--config extra.json] [zig build args...]` |
| `upgrade [dir]` | Upgrade vendored framework sources in a project; `--check` previews only; `--framework-root <path>` points to a Zilt source checkout |
| `icon <in.png>` | Convert PNG to multi-size `.ico`: `-o out.ico --sizes 16,32,48,256` |
| `mcp [app]` | Launch app with MCP over stdio (`zilt mcp agent` sub-mode) — see [Mobile, MCP & Debugging](/en/guide/mobile-mcp-agent) |
| `shot [app]` | Launch app and capture a PNG: `-o out.png --settle 500 --timeout 10000` |
| `npm-pack` | Generate `@zilt/runtime` npm package (`-o dir --name pkg --version x.y.z`) |
| `self-update` | Self-update the CLI with ed25519 verification (`--manifest <url> --pubkey <64hex> [--github owner/repo] [--channel stable\|beta]`) |
| `version` | Print CLI version |

## 6. Upgrading the Vendored Framework in Your Project

Because framework sources live inside your project, upgrading Zilt itself is an **explicit** step (just like vendored dependencies):

```sh
# 1. Dry-run comparison against a newer zilt checkout
zilt upgrade . --check --framework-root /path/to/new-zilt

# 2. Apply: syncs src/zilt and src/tools into your project
zilt upgrade . --framework-root /path/to/new-zilt

# 3. Verify
zig build test
```

## 7. Next Steps

- Build the big picture / follow a structured path: [Learning Path & Core Concepts](/en/guide/learning-path)
- Build a complete app step by step: [Tutorial: Your First Complete App](/en/guide/first-app)
- Expose Zig functions to the frontend: [Commands & IPC](/en/guide/commands-ipc)
- Frameless windows, multi-window, child webviews: [Windows & WebViews](/en/guide/windows-webviews)
- Files, SQLite, HTTP, dialogs, subprocesses: [Data, Storage, Files & Network](/en/guide/data-storage-network)
- Tray popovers, menus, global hotkeys, deep links: [Tray, Menus, Hotkeys & Deep Links](/en/guide/menus-tray-hotkeys)
- Look up APIs / Config fields / events: [API & Config Cheatsheet](/en/guide/api-cheatsheet)
- Hit an error: [FAQ & Troubleshooting](/en/guide/faq)
