---
i18nFallback: true
---

# Mobile Development, MCP / AI Agents & Debugging

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

This page covers three distinctive parts of Zilt: **iOS/Android projects and native bridge APIs**, **MCP & AI agents driving your app directly**, and **automation/debugging tools**.

## 1. Mobile Development (iOS / Android)

### 1.1 Toolchains & Honest Boundaries

- **Android**: requires Android SDK + **NDK r27** + **JDK 17** (checked by `zilt mobile doctor`).
- **iOS**: requires **macOS + full Xcode** (`zig build mobile-ios-lib` can cross-compile check the static library on any OS, but building and signing an installable bundle requires a Mac).
- **Storage isolation differences**: iOS supports per-window `partition` (`data_partition`) and `incognito` data stores; **Android WebView does not expose per-window data directories**. Capability counts: iOS 30, Android 28, shared mobile parity intersection 28.
- **Physical device verification**: iOS/Android have compile checks and simulator/emulator CI evidence, but **physical-device testing is currently deferred** (no test devices available to the maintainer). Test on real hardware before shipping.

### 1.2 `zilt mobile` Commands (exact flags from built-in help)

```sh
# 1) Generate native shell projects inside an existing project directory
zilt mobile init --platform android -d . -n "My App"
zilt mobile init --platform ios -d . -n "My App"
# Output:
#   iOS     → ios/ shell (Info.plist / main.m / build.sh / project.yml)
#   Android → android/ Gradle project (MainActivity / Bridge / WebViewAssetLoader)
# Both directories are generated artifacts and ignored by .gitignore — recreate them with init.

# 2) Doctor checks
zilt mobile doctor --platform android
zilt mobile doctor --platform ios

# 3) Build
zilt mobile build --platform android            # debug = assembleDebug
zilt mobile build --platform android --release  # release = bundleRelease (produces AAB, not APK!)
zilt mobile build --platform android --arch arm64
# iOS: debug invokes ios/build.sh in simulator mode; --release builds for physical device mode

# 4) Build → install → launch → stream logs (supports injecting --dev-url into the shell)
zilt mobile run --platform android
zilt mobile run --platform android --device <device-id>
zilt mobile run --platform android --dev-url http://10.0.2.2:5173  # Emulator reaching host Vite dev server
zilt mobile run --platform android --no-build   # Skip build, install & launch
zilt mobile run --platform android --dry-run    # Print commands without running them
```

`--platform` can be shortened to `-p`. `init` also takes `-d` (destination dir), `-n` (app name) and `--force` (overwrite existing).

### 1.3 Mobile Frontend APIs (`window.zilt.mobile.*`)

Most native mobile operations are **asynchronous delegate/callback flows** (permission prompts, pickers). Zilt wraps them uniformly as **Promises** backed by events carrying matching `requestId`s — just `await` them.

| API | Behavior & resolved value |
|---|---|
| `mobile.share(opts)` | System share sheet (`opts` fields such as `{ title, text, url }` pass to native bridge) |
| `mobile.haptic(style)` | Haptic feedback, `style` defaults to `'medium'` |
| `mobile.pick({ kind, multiple, mimeTypes })` | Document/image picker. `kind: 'document' \| 'image'` (default `'document'`); `multiple` guaranteed only for documents. Resolves `{ ok, cancelled, files: [{ name, mime, size, path }], error? }` |
| `mobile.save({ path, suggestedName, mimeType })` | System "Save as" dialog. `path` must be an **existing file inside the app sandbox**; resolves `{ ok, cancelled, path, error? }` |
| `mobile.pickFolder()` | Folder picker → `{ ok, cancelled, path, uri, error? }` |
| `mobile.location(opts)` | Location (`mobileLocation` event) → success `{ ok: true, latitude, longitude, accuracy, altitude?, heading?, speed?, timestamp?, requestId }` or `{ ok: false, requestId, error }` |
| `mobile.biometric.available()` | Promise with biometric availability, type, and device-credential fallback support |
| `mobile.biometric.authenticate(reason, { allowDeviceCredential })` | Prompt biometric auth; `allowDeviceCredential: true` permits fallback to device passcode/pattern. Resolves `{ ok: true, requestId }` or `{ ok: false, requestId, error, code }` |
| `mobile.dialog.message(text, { title, okText })` | Native alert (`UIAlertController` / `AlertDialog`) → `{ requestId, ok, action, confirmed, cancelled, value, error }` |
| `mobile.dialog.confirm(text, { title, okText, cancelText, destructive })` | Confirmation dialog (`destructive: true` styles the destructive button) |
| `mobile.dialog.ask(text, { title, defaultValue, placeholder, required, maxLength, trim })` | Text input dialog — user input is in result `value` |

Concrete example — pick an image and export a copy via Save-as:

```js
const picked = await window.zilt.mobile.pick({ kind: 'image', multiple: false });
if (!picked.ok || picked.cancelled || picked.files.length === 0) {
  console.log('Cancelled or failed', picked);
} else {
  const f = picked.files[0];
  console.log('Picked:', f.name, f.mime, f.size, f.path);
  // Optional export to user-chosen location:
  // await window.zilt.mobile.save({ path: f.path, suggestedName: f.name, mimeType: f.mime });
}
```

### 1.4 Barcode/QR Scanning, NFC, Push & Native Plugins

```js
// 1) Camera barcode scan (modal scanner → Promise; empty formats = default formats)
const scan = await window.zilt.barcode.scan({ formats: ['qr', 'ean13'] });
if (scan.ok) console.log('Scanned:', scan.value, scan.format);
// Cancelled scan resolves { ok: false, cancelled: true, ... }

// 2) NFC NDEF read/write (requires hardware; emulator/unsupported device returns NfcUnavailable)
const nfc = await window.zilt.nfc.read(); // { ok: true, records: [{ tnf, type, id, payload }], requestId }
await window.zilt.nfc.write({ records: [{ tnf: 1, type: 'T', id: '', payload: '...' }] });

// 3) Push registration (APNs / FCM)
const reg = await window.zilt.push.register({ foreground: 'banner' }); // 'banner' | 'none'
// Token refreshes and incoming messages arrive via 'pushNotification' events:
const offPush = window.zilt.on('pushNotification', (p) => {
  // p.kind: 'registration' | 'token' | 'message'
  if (p.kind === 'message') console.log('Push received:', p);
});

// 4) Native plugins registered in the iOS/Android native layer
const list = await window.zilt.nativePlugins.list();
const result = await window.zilt.nativePlugins.invoke('pluginName', 'commandName', { foo: 1 });
```

**Desktop boundary**: calling `window.zilt.mobile.*` on desktop returns `MobileNotAvailable`. Hardware-dependent calls (like NFC) return explicit errors when hardware is absent rather than faking success.

## 2. MCP & AI Agents Driving Your App Directly

A major Zilt differentiator: **you don't need to write a separate MCP server — every `pub fn` in `src/commands.zig` automatically becomes an MCP tool.**

### 2.1 How It Works (`src/zilt/mcp.zig`)

- MCP `tools/list` is expanded at compile time from your `Commands` metadata: tool name = Zig function name (e.g. `greet`, `searchFiles`), `inputSchema` = JSON Schema generated from the Zig `args` struct, description = `"Zilt 命令 <name>"`.
- `tools/call` checks **`tools_allowlist`** and dispatches directly through the **same `ipc.dispatch(Commands, ...)`** pipeline used by frontend `invoke` — so behavior matches your commands exactly.
- Tools outside the allowlist return `ToolNotAllowed: <name>`.

### 2.2 Starting via `zilt mcp` over stdio

`zilt mcp [app]` spawns your app binary in place with `ZILT_HEADLESS=1 ZILT_MCP_STDIO=1` injected (headless, no window, MCP stdio), inheriting stdin/stdout/stderr — **no TCP ports opened and no bridge process in between**.

```sh
# Pass app executable path directly
zilt mcp ./zig-out/bin/my-app.exe

# Or specify default app path via ZILT_MCP_APP (without args defaults to sibling zilt-app)
ZILT_MCP_APP=/path/to/my-app zilt mcp

# Agent sub-mode
zilt mcp agent
```

### 2.3 Connecting MCP Clients (Claude Desktop / Cursor, etc.)

Add to your MCP client's config file (e.g. Claude Desktop `claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "my-zilt-app": {
      "command": "/path/to/zilt",
      "args": ["mcp", "/path/to/your/zig-out/bin/zilt-app"],
      "env": {
        "ZILT_MCP_APP": "/path/to/your/zig-out/bin/zilt-app"
      }
    }
  }
}
```

After restarting the client, the AI model can list and call your commands. For example, `searchFiles({ query })` and `createDocument({ title, body })` written in Zig become directly callable AI tools.

::: tip Designing commands that agents use reliably
Because the LLM sees the JSON Schema generated from your Zig parameter types, use descriptive field names, keep arguments flat, and return clear error names or `{ ok, reason }` results on failure.
:::

## 3. Debugging & Automation Tools

### `zilt shot`: Launch & Screenshot from CLI

```sh
zilt shot ./zig-out/bin/zilt-app.exe -o shot.png --settle 800 --timeout 10000
```

`--settle <ms>` waits for page rendering/data before capturing; `--timeout <ms>` bounds total runtime. Great for CI smoke checks that the app launches and renders its first screen. (Windows has the most mature support — check CLI help and the platform matrix for other OSes.)

### In-App DevTools, Eval & Logs

- Open DevTools: `await window.zilt.webview.devtools()`. Linux also supports `closeDevtools()` and `getDevtoolsState()` (`closeDevtools` returns unsupported on Windows).
- Run JS from anywhere: `const r = await window.zilt.eval('1 + 2')` executes JS in the current WebView and returns a Promise.
- Logging: frontend `window.zilt.log('info', 'export clicked')` logs through Zilt's logger; Zig side uses `zilt.log.print("[tag] {s}", .{msg})`. When filing a bug, attach `zilt doctor --json` output — see our [Community Hub](/de/community/) for where to ask.
