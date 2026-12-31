---
i18nFallback: true
---

# API & Config Cheatsheet

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

This page is for looking things up: the `window.zilt` top-level API index, common `Config` fields, CLI subcommands, ACL/scope syntax, WML attributes and event names. Full parameters and runnable examples for each API live in the linked guides.

::: info Version scope
This page reflects **Zilt 1.0.1** sources and the [API freeze list](https://github.com/WindChenhy/zilt/blob/main/docs/API_FREEZE.md) (no removals, renames or semantic changes within 1.x). For exact parameter/return shapes consult the sources and generated TypeScript bindings.
:::

## 1. `window.zilt` Top-Level API Map (46 frozen items in 1.0)

### 1.1 Messaging, Runtime & Lifecycle

| API | Key methods / notes | Details |
|---|---|---|
| `invoke(method, args)` | Call backend commands or built-ins; returns a Promise; argument keys stay `snake_case` | [Commands & IPC](/de/guide/commands-ipc) |
| `emit(name, payload)` | Frontend → backend event (fire-and-forget), handled in `events.zig` | [Commands & IPC §3](/de/guide/commands-ipc) |
| `on(name, cb)` | Subscribe to backend events; returns an unsubscribe function `off()` | [Commands & IPC §3](/de/guide/commands-ipc) |
| `channel.create(opts)` | Streaming channel `{ id, send, close }` with `maxInFlight` backpressure and binary frames | [Commands & IPC §4](/de/guide/commands-ipc) |
| `commands.metadata()` | Runtime command metadata (same source as TS codegen; use it to find built-in route names) | [Commands & IPC §2](/de/guide/commands-ipc) |
| `app.quit(code?)` / `app.restart()` | Quit / restart the app | — |
| `eval(script)` | Run JS in the current WebView and return the result | [Mobile, MCP & Debugging](/de/guide/mobile-mcp-agent) |
| `version` | Runtime version string (a property, not a function) | — |
| `log(level, msg)` | Write frontend logs to the framework log | [Mobile, MCP & Debugging](/de/guide/mobile-mcp-agent) |
| `startDragging()` / `drag.start(files)` | Drag the window / drag files out | — |
| `binary.request(size)` | Request a shared binary buffer (SharedBuffer on Windows) | — |
| `services.{list,status,start,stop}` | Headless/server service session management | — |
| `inspector.*` | In-page element inspector (`open/close/active/report/inspect/pick`) | [Mobile, MCP & Debugging](/de/guide/mobile-mcp-agent) |
| `wml.*` | Declarative HTML binding control (`window.zilt.wml.enable()`) | [Commands & IPC §6](/de/guide/commands-ipc) |

### 1.2 Windows & WebViews

| API | Main methods (long lists are grouped hints; see guides for exact signatures) | Details |
|---|---|---|
| `window.*` | `create(opts)`, `list()`, `state(id?)`, `close/show/hide/focus/destroy(id?)`, `minimize/maximize/restore/toggleMaximize/center(id?)`, `fullscreen(enabled,id?)`, `fullscreenOnMonitor(index,id?)`, `setSimpleFullscreen(enabled,id?)`, `setSize/setPosition/setTitle/setIcon/setScreen(id?)`, `setMinMax/setTheme/setButtonState(opts,id?)`, `setDecorations/setResizable/setAlwaysOnTop/alwaysOnTop/setAlwaysOnBottom/skipTaskbar/setAllWorkspaces/setShadow/setFocusable/setEnabled/setContentProtected/setIgnoreCursorEvents/setCursor/setCursorVisible/setCursorGrab/setCursorPosition(id?)`, `startDragging/startResizeDragging(id?)`, `reparent(newParentId,id?)` | [Windows & WebViews](/de/guide/windows-webviews) |
| `webview.*` | `reload/stop/back/forward/history`, `zoom/getZoom`, `devtools/closeDevtools/getDevtoolsState`, `loadHTML`, `print`, `printToPdf` (Win), `setUserAgent`, `clearStorage/getCookies/clearCookies`, `find`, `onNewWindow(handler)`, `cdp/captureScreenshot/setExtraHeaders` (Win), `cancelDownload/settingsProbe` | [Windows & WebViews](/de/guide/windows-webviews) |
| `webviews.*` | `create`, `remove`, `navigate`, `setBounds`, `focus`, `list`, `reparent`, `setUserAgent`, `setBrowserAccelerators`, `cdp`, `eval` (child WebViews, three desktop platforms) | [Windows & WebViews §5](/de/guide/windows-webviews) |
| `windowState.*` | `get()`, `save()` (window state persistence) | [Windows & WebViews](/de/guide/windows-webviews) |

### 1.3 Data, Network & System Integration

| API | Main methods | Details |
|---|---|---|
| `store.*` | `get(key)`, `set(key, value)` (value is stringified), `remove(key)`, `keys()`, `all()` | [Data, Storage, Files & Network §1](/de/guide/data-storage-network) |
| `fs.*` | `read/write/append/exists/remove/mkdir/removeDir/readDir/stat/rename/copy/roots`, `watch/unwatch`, `readStream` (default scope=`appData`, needs ACL scope) | [Data, Storage, Files & Network §2](/de/guide/data-storage-network) |
| `sql.*` | `query(db, sql, params?, engine?)`, `execute(...)`, `migrate(db, version, statements, engine?)` (`sqlite` default; switch with `mysql` / `postgresql`) | [Data, Storage, Files & Network §3](/de/guide/data-storage-network) |
| `http.*` | `request(opts)`, `stream(opts, onChunk)`, `upload(opts)`, `uploadResumable(opts)` | [Data, Storage, Files & Network §4](/de/guide/data-storage-network) |
| `ws.*` | `connect(url, opts?)` → id, `send(id, data)`, `close(id, code?, reason?)`, `on(id, cb)` | [Data, Storage, Files & Network §5](/de/guide/data-storage-network) |
| `dialog.*` | `openFile`, `pickFiles`, `saveFile`, `pickFolder`, `messageBox` (synchronous modal on desktop; mobile uses `mobile.dialog.*` / `mobile.pick`) | [Data, Storage, Files & Network §6](/de/guide/data-storage-network) |
| `clipboard.*` | `read(format?)`, `writeText(text)`, `writeHtml(html)`, `writeFiles(files)` | [Data, Storage, Files & Network](/de/guide/data-storage-network) |
| `notification.*` | `show(opts)`, `update(opts)`, `status()`, `schedule(opts)` | [Data, Storage, Files & Network §7](/de/guide/data-storage-network) |
| `process.*` | `spawn({ id, argv, path? })`, `kill(id, signal?)`, `list()`, `on(id, cb)` (needs `shell:` scope) | [Data, Storage, Files & Network §7](/de/guide/data-storage-network) |
| `system.*` | `info('all'\|'os'\|'monitors')`, `os()`, `monitors()`, `cursorPosition()`, `adminRestart(argv?)` | [Data, Storage, Files & Network §7](/de/guide/data-storage-network) |
| `shell.*` / `opener.*` | `openUrl`, `openPath`, `reveal` (subject to `external_links` policy) | [Data, Storage, Files & Network §7](/de/guide/data-storage-network) |
| `autostart.*` | `query()`, `enable(args?)`, `disable()`, `toggle()` | [Data, Storage, Files & Network §7](/de/guide/data-storage-network) |
| `appearance.apply(opts)` | Window appearance (e.g. `cornerPreference`) | [Data, Storage, Files & Network §7](/de/guide/data-storage-network) |
| `taskbar.*` | `progress`, `clearProgress`, `overlay`, `clearOverlay`, `tooltip`, `flash`, `badge`, `badgeCount` | [Data, Storage, Files & Network §7](/de/guide/data-storage-network) |
| `path.*` | `join`, `dirname`, `basename`, `extname`, `normalize` (all return Promises) | [Data, Storage, Files & Network §7](/de/guide/data-storage-network) |

### 1.4 Desktop Integration, Security & Ecosystem

| API | Main methods | Details |
|---|---|---|
| `menu.*` | `list()`, `add(opts)`, `set(path, opts)`, `remove(path)`, `popup(x, y)` / `show_menu(x, y)` | [Tray, Menus, Hotkeys & Deep Links §2](/de/guide/menus-tray-hotkeys) |
| `tray.*` | `setTooltip(text)`, `setIcon(icon)`, `setDarkIcon(icon)`, `setClick(...)` | [Tray, Menus, Hotkeys & Deep Links §1](/de/guide/menus-tray-hotkeys) |
| `hotkey.*` | `register(id, accel)`, `unregister(id)`, `list()` (runtime global hotkey registration) | [Tray, Menus, Hotkeys & Deep Links §3](/de/guide/menus-tray-hotkeys) |
| `acl.*` | `list()`, `grant(kind, pattern)`, `revoke(kind, pattern)` (runtime grants persist to `<appData>/acl.json`) | [Security & ACL §3](/de/guide/security-acl) |
| `plugins.*` | `status()`, `restart(name)`, `settings(name)`, `setSetting(name, key, value)`, `permissions.{list,respond,grant,revoke}` | [Plugins](/de/guide/plugins) |
| `updater.*` | `info()`, `check()`; update stage events `updateInfo` / `updateStaged` / `updaterFailed` | [Packaging & Updates §4](/de/guide/packaging-updates) |

### 1.5 Mobile-only (desktop calls return `MobileNotAvailable`)

| API | Main methods | Details |
|---|---|---|
| `mobile.*` | `share`, `haptic`, `pick`, `save`, `pickFolder`, `location`, `biometric.{available,authenticate}`, `dialog.{message,confirm,ask}` | [Mobile, MCP & Debugging §1](/de/guide/mobile-mcp-agent) |
| `barcode.scan(opts)` | Camera barcode/QR scanning (returns a Promise) | [Mobile, MCP & Debugging §1.4](/de/guide/mobile-mcp-agent) |
| `nfc.{read,write}` | NFC NDEF read/write (returns `NfcUnavailable` without hardware) | [Mobile, MCP & Debugging §1.4](/de/guide/mobile-mcp-agent) |
| `push.register(opts)` | APNs / FCM registration (results arrive via `pushNotification` events) | [Mobile, MCP & Debugging §1.4](/de/guide/mobile-mcp-agent) |
| `nativePlugins.{list,invoke}` | Invoke plugins registered on the iOS / Android native side | [Mobile, MCP & Debugging §1.4](/de/guide/mobile-mcp-agent) |

## 2. Common `Config` Fields (`src/main.zig`)

| Field | Meaning | Details |
|---|---|---|
| `title` / `width` / `height` / `x` / `y` / `url` | Main window title, initial size/position, entry URL (embedded default `https://zilt.app/index.html`) | [Windows & WebViews §1](/de/guide/windows-webviews) |
| `resizable` / `decorations` / `titlebar_overlay` | Resizable, native frame, overlay titlebar (full client area + `data-zilt-drag-region`) | [Windows & WebViews](/de/guide/windows-webviews) |
| `transparent` / `vibrancy` (macOS) / `background_color` | Transparent background, vibrancy material, default WebView background (`0xRRGGBB`) | [Windows & WebViews](/de/guide/windows-webviews) |
| `always_on_top` / `skip_taskbar` / `min_width` / `min_height` / `max_width` / `max_height` | Always on top, hide from taskbar, size bounds | [Windows & WebViews](/de/guide/windows-webviews) |
| `close_requested_event` | Emit `windowCloseRequested` on close; frontend confirms before closing | [Windows & WebViews §4](/de/guide/windows-webviews) |
| `state_key` / `persist_window_state` | Persist window position/size/maximized/fullscreen per `label` | [Windows & WebViews](/de/guide/windows-webviews) |
| `icon` | Default window/tray/executable icon path (`null` = built-in) | [Getting Started §3.1](/de/guide/getting-started) |
| `tray` / `close_to_tray` | Tray (`tooltip` / `icon` / `menu` / `attach_window`); hide to tray on close | [Tray, Menus, Hotkeys & Deep Links §1](/de/guide/menus-tray-hotkeys) |
| `menu` / `hotkeys` | Native menu bar tree (`MenuItem`), compile-time global hotkeys | [Tray, Menus, Hotkeys & Deep Links §2–3](/de/guide/menus-tray-hotkeys) |
| `deep_link` / `single_instance` / `single_instance_key` | Protocol & file associations (`scheme` / `file_ext` / `register`), single-instance guard + HMAC seal key | [Tray, Menus, Hotkeys & Deep Links §4–5](/de/guide/menus-tray-hotkeys) |
| `security` | `csp` / `headers` / `navigation_origins` / `external_links` / `capabilities` / `deny_commands` / `deny_events` / `freeze_prototype` … | [Security & ACL §2](/de/guide/security-acl) |
| `isolation` | Isolation Pattern (`{ .key_hex = "<64 hex>" }`) | [Security & ACL §4](/de/guide/security-acl) |
| `plugins` / `plugin_sandbox` / `plugin_permissions` | Plugin sources, sandbox policy (`.auto` / `.strict` / `.off`), permission policy (`.allow` / `.prompt` / `.deny`) | [Plugins](/de/guide/plugins) |
| `update` | `manifest_url` / `public_key_hex` / `current_version` / `exe_name` / `channel` / `github_repo` / `auto_restart` / `check_interval_min` | [Packaging & Updates §3](/de/guide/packaging-updates) |
| `store_encrypted` | Encrypted `store` (Windows DPAPI; see the data guide for the Linux plaintext boundary) | [Data, Storage, Files & Network §1](/de/guide/data-storage-network) |

> Flavor overlays: `zilt.dev.json` / `zilt.beta.json` / `zilt.prod.json` and the `flavors` table in `zilt.config.json` can override `app_name` / `app_id` / `update_channel` / `window` / `security` at build time. Select with `zig build -Dflavor=prod` or `zilt build --flavor prod` (see [Getting Started §3.2](/de/guide/getting-started)).

## 3. CLI Subcommands (14 frozen items in 1.0)

| Subcommand | One-liner |
|---|---|
| `version` | Print version |
| `help` | Help (`-h` / `--help`) |
| `doctor` | Environment self-check; `--json` for machines; `--gtk=gtk3` checks GTK3 legacy |
| `info` | Print a project config summary |
| `new <dir> [-t template] [-n name]` | Scaffold a self-contained project; `--list` shows all templates (run from framework repo root) |
| `build [--flavor dev\|beta\|prod] [--config extra.json]` | Wrapper around `zig build`, forwarding flavor/config and build args |
| `upgrade [dir]` | Upgrade vendored framework sources; `--check` reports diffs only; `--framework-root <path>` picks the source |
| `icon <in.png> [-o out.ico] [--sizes 16,32,48,256]` | Convert PNG to multi-size `.ico` |
| `shot [app] [-o out.png] [--settle ms] [--timeout ms]` | Launch the app and capture a screenshot (Windows / macOS / Linux desktop) |
| `mcp [app]` | Launch the app with MCP over stdio (`zilt mcp agent` for agent mode) |
| `plugin ...` | Plugin scaffolding / management (`zilt plugin new ...`, `publish`, `registry ...`) |
| `mobile ...` | Mobile shell project & builds: `mobile init/doctor/build/run` (`--platform ios\|android`) |
| `npm-pack` | Package the `@zilt/runtime` npm package |
| `self-update` | CLI self-update (`--manifest --pubkey [--github] [--channel]`) |

## 4. ACL & Scope Quick Reference

### 4.1 `Capability` fields (`security.capabilities` in `src/app_config.zig`)

| Field | Meaning |
|---|---|
| `name` | Capability name (for diagnostics) |
| `windows` | Window `label` list it applies to (main window defaults to `"main"`) |
| `local` | Whether it applies to the local app origin (default `true`) |
| `remote_origins` | Extra allowed remote origins |
| `commands` | Allowed command names; custom commands use function names, built-ins use routes (`__zilt.store` etc.) |
| `events` | Events the frontend may `emit` |
| `receive_events` | Events the frontend may subscribe to with `on` |
| `scopes` | Resource whitelist: `fs:` / `http:` / `shell:` |

### 4.2 Scope syntax

| Kind | Example | Notes |
|---|---|---|
| Filesystem | `fs:appData/**`, `fs:documents/*.md` | Roots: `appData` / `appConfig` / `appCache` / `documents` / `downloads` / `desktop` / `pictures` / `videos` / `home` / `temp` / `exe` |
| HTTP | `http:https://api.example.com/*` | URL prefix wildcard |
| Subprocess | `shell:git` | Executable name/pattern match |

As soon as any capability declares non-empty `scopes`, or a runtime grant exists, `fs` / `http` / `shell` access switches to scope-enforced mode; compile-time `scopes` and runtime `acl.grant` are unioned; `deny_commands` / `deny_events` override all grants.

## 5. WML Declarative Attributes (6 items, `docs/WML.md`)

| Attribute | Effect |
|---|---|
| `data-zilt-wml` | Enable WML on `<html>` (same as `window.zilt.wml.enable()`) |
| `data-zilt-event="myEvent"` | On click: `emit('myEvent', { id, value, checked })` |
| `data-zilt-window="close"` | Window action: `close / minimize / maximize / restore / center / hide / show / focus / unmaximize / toggleMaximize / fullscreen / unfullscreen` |
| `data-zilt-target-window="2"` | Target numeric window id for `data-zilt-window` |
| `data-zilt-openurl="https://..."` | Calls `shell.openUrl` (subject to `external_links` policy) |
| `data-zilt-confirm="Are you sure?"` | Show native confirm first; cancel skips the whole action group |

Fixed execution order: **confirm → event → openurl → window**. Uses event delegation, so dynamically inserted DOM works automatically.

## 6. Common Events

Subscribe with `window.zilt.on(name, cb)` (returns an unsubscribe function); receiving requires the event to be in the capability's `receive_events` whitelist.

| Group | Events (payloads in the linked guides) |
|---|---|
| Menu / tray / hotkey / deep link | `menu`, `trayClick`, `trayHover`, `trayMenu`, `hotkey`, `deepLink` |
| Window | `windowCloseRequested`, `windowFocus`, `windowBlur`, `windowMoved`, `windowResized`, `windowDestroyed`, `windowThemeChanged`, `windowScaleFactorChanged`, `windowKeyBinding` |
| Data / network | `fsEvent`, `fsChunk`, `httpChunk`, `httpUploadProgress`, `wsEvent`, `processEvent`, `dropFiles`, `clipboardChanged` |
| Updater | `updateInfo`, `updateStaged`, `updaterFailed` |
| WebView | `webview.new_window`, `webviewEval`, `webviewCdp`, `webviewsCdp`, `webviewPdf` |
| Mobile | `pushNotification`, `mobileDialog`, `mobilePick`, `mobileBarcode`, `mobileNfc`, `mobileLocation`, `mobileBiometric`, `nativePluginResult` |

> Backend senders: `ctx.emit(name, payload)` / `ctx.emitNull(name)` / `ctx.emitTo(window_id, name, payload)` / `ctx.emitJsonTo(window_id, name, json)` — see [Commands & IPC §3](/de/guide/commands-ipc).

## 7. "I Want to Do X" → Where to Look

| I want to… | Use | Guide |
|---|---|---|
| Save user settings / small data | `window.zilt.store` | [Data §1](/de/guide/data-storage-network) |
| Read/write files / file dialogs | `window.zilt.fs` + `dialog.openFile` / `pickFiles` / `saveFile` | [Data §2, §6](/de/guide/data-storage-network) |
| Local database / migrations | `window.zilt.sql` | [Data §3](/de/guide/data-storage-network) |
| Call APIs / download & upload | `window.zilt.http` (native stack, no CORS) | [Data §4](/de/guide/data-storage-network) |
| Real-time messaging | `window.zilt.ws` | [Data §5](/de/guide/data-storage-network) |
| Frameless titlebar / multi-window / embedded web panes | `window.create` / `webviews.create` / `data-zilt-drag-region` | [Windows & WebViews](/de/guide/windows-webviews) |
| Tray icon / menus / global hotkeys / deep links | `Config.tray` / `Config.menu` / `Config.hotkeys` / `Config.deep_link` | [Tray, Menus, Hotkeys & Deep Links](/de/guide/menus-tray-hotkeys) |
| Notifications / taskbar progress / autostart | `window.zilt.notification` / `taskbar` / `autostart` | [Data §7](/de/guide/data-storage-network) |
| Permission prompts / runtime grants | `window.zilt.acl` + `security.capabilities` | [Security & ACL](/de/guide/security-acl) |
| Let AI agents call app capabilities | Write `pub fn` in `src/commands.zig` → `zilt mcp` | [Mobile, MCP & Debugging §2](/de/guide/mobile-mcp-agent) |
| Call a third-party plugin | `window.zilt.invoke('<plugin>.<command>', args)` | [Plugins](/de/guide/plugins) |
| Auto-update / delta patches / rollback | `Config.update` + three update events + `zilt-keygen` / `zilt-sign` / `zilt-diff` | [Packaging & Updates](/de/guide/packaging-updates) |
| Build installers | `zig build bundle` (Win) / `zig build pack` (Linux) | [Packaging & Updates §1](/de/guide/packaging-updates) |

