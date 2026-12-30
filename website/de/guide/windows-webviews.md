---
i18nFallback: true
---

# Multi-Window, Child WebViews & Window Styling

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

Zilt supports classic native windows, **frameless custom titlebars, overlay titlebars, tray popovers, and embedded multi-WebView layouts** (similar to VS Code split previews or Electron `BrowserView`).

## 1. Main Window Initial Options (`zilt.Config`)

Configure your main window in `src/main.zig`:

| Field | Type / Default | Notes |
|---|---|---|
| `title` / `width` / `height` | `"Zilt App"` / `900` / `640` | Initial title and outer size |
| `x` / `y` | `null` (OS default) | Initial screen position |
| `resizable` / `decorations` | `true` / `true` | Resizable frame; native borders & titlebar |
| `titlebar_overlay` | `false` | **Overlay titlebar**: client area fills the whole window; pair with `data-zilt-drag-region` to drag, edges remain resizable |
| `transparent` | `false` | Transparent WebView background (show desktop through CSS transparency) |
| `vibrancy` | `null` (macOS only) | `NSVisualEffectView` material: `.sidebar`, `.hud`, `.window` |
| `background_color` | `null` (white) | WebView background color `0xRRGGBB` — set a dark color for dark apps to avoid white flash at startup |
| `always_on_top` / `skip_taskbar` | `false` | Always on top / hide from taskbar & Alt-Tab |
| `min_width` / `min_height` / `max_width` / `max_height` | `null` | Outer size constraints (px) |
| `close_requested_event` | `false` | Emit `windowCloseRequested` before closing instead of closing immediately |
| `state_key` / `persist_window_state` | `null` / `false` | Persist window geometry / maximized / fullscreen per `label` |
| `icon` | `null` (builtin) | Asset path for default window/tray icon (e.g. `"/app.ico"`) |

## 2. Creating Windows at Runtime (`window.zilt.window.create`)

```js
const win = await window.zilt.window.create({
  label: 'editor-1',                  // Window label (used by ACL `windows` and state persistence)
  title: 'Edit Document',
  width: 800,
  height: 600,
  url: 'https://zilt.app/second.html', // Full URL; omit to use main app URL
  parent: 1,                          // Optional parent window id
  modal: false,
  resizable: true,
  decorations: true,
  maximized: false,
  always_on_top: false,               // snake_case — see naming rules below!
  partition: 'workspace-a',           // Isolated Cookie/localStorage/IndexedDB store
  titlebarOverlay: false,
  stateKey: 'editor-main',            // Window state persistence key
  hideOnFocusLost: false,             // Auto-hide when losing focus (great for tray popovers)
});
console.log('Created window:', win);
```

### Naming Rules for `create` Options (Read This!)

- **Only these fields** are auto-mapped from camelCase to snake_case by the JS wrapper: `userAgent`, `stateKey`, `closeRequested`, `titlebarOverlay`, `backgroundColor`, `hideOnFocusLost`, `hideOnEscape`, `preventOverflow`, `titlebarDoubleClick`, `moveDebounceMs`, `keyBindings`, `dragDrop`, `dragSource`.
- **All other fields must be passed in snake_case** matching `WindowOptions` (`always_on_top`, `min_width`, `max_height`, `skip_taskbar`, `partition`, etc.).
- From Zig backend code, call `ctx.newWindow(opts)` with `opts` of type `zilt.ipc.WindowOptions` (all snake_case fields) — returns the new window's `u32` id.

## 3. Window Control API (`window.zilt.window.*`)

Except `create(opts)`, window methods take **`(...args, id?)`** — **omitting `id` targets the current window** (falls back to `current_window` in the backend).

| Category | Methods (`id` optional = current window) |
|---|---|
| Inspect | `list()`, `state(id)` |
| Lifecycle & focus | `show(id)`, `hide(id)`, `focus(id)`, `close(id)`, `destroy(id)` (immediate destroy), `app.quit()` (quit whole app) |
| Size & position | `setSize(w, h, id)`, `setPosition(x, y, id)`, `center(id)`, `setMinMax({ minWidth, minHeight, maxWidth, maxHeight }, id)` |
| Maximize & fullscreen | `maximize(id)`, `minimize(id)`, `restore(id)`, `toggleMaximize(id)`, `fullscreen(enabled, id)`, `fullscreenOnMonitor(index, id)`, `setSimpleFullscreen(enabled, id)` |
| Screen & chrome | `setScreen(index, id)`, `setTitle(text, id)`, `setIcon(path, id)`, `setTheme({ dark, captionColor, textColor, borderColor }, id)` |
| Frame & behavior | `setDecorations(on, id)`, `setResizable(on, id)`, `setButtonState({ closable, minimizable, maximizable }, id)`, `startDragging(id)`, `startResizeDragging(edge, id)` |
| Layering & taskbar | `alwaysOnTop(on, id)`, `setAlwaysOnBottom(on, id)`, `skipTaskbar(on, id)`, `setAllWorkspaces(on, id)` (Linux) |
| Advanced | `setShadow(on, id)`, `setFocusable(on, id)`, `setEnabled(on, id)`, `setContentProtected(on, id)` (screen-capture protection), `setIgnoreCursorEvents(ignore, id)` (click-through), `setCursor(kind, id)`, `setCursorVisible(v, id)`, `reparent(newParentId, id)` |

### Complete Recipe: Frameless Custom Titlebar

**Step 1** — `Config` in `src/main.zig`:

```zig
.decorations = false,          // Or .titlebar_overlay = true to keep native edge resizing
.min_width = 640,
.min_height = 480,
.background_color = 0x16191f,  // Match your dark theme to prevent flash
```

**Step 2** — HTML/CSS: put `data-zilt-drag-region` on the draggable area, and call `window.zilt.window.*` (or WML) on buttons:

```html
<style>
  .titlebar { display: flex; align-items: center; height: 38px; background: #1e222a; color: #e5e7eb; user-select: none; }
  .titlebar .drag-space { flex: 1; height: 100%; }
  .titlebar button { height: 38px; width: 46px; border: 0; background: transparent; color: inherit; cursor: pointer; }
  .titlebar button:hover { background: rgba(255,255,255,0.1); }
</style>

<div class="titlebar">
  <div class="drag-space" data-zilt-drag-region style="-webkit-app-region: drag;"></div>
  <button onclick="window.zilt.window.minimize()" title="Minimize">—</button>
  <button onclick="window.zilt.window.toggleMaximize()" title="Maximize/Restore">□</button>
  <button onclick="window.zilt.window.close()" title="Close">×</button>
</div>
```

Or enable WML (`window.zilt.wml.enable()` or `<html data-zilt-wml>`) and write `<button data-zilt-window="minimize">—</button>` with zero JS — see [Commands & IPC](/de/guide/commands-ipc).

## 4. Confirm Before Closing (`close_requested_event`)

Prompt users about unsaved changes when they click the window X button:

1. Set `Config.close_requested_event = true` (or `window.create({ closeRequested: true })`).
2. Handle the `windowCloseRequested` event and close explicitly when confirmed:

```js
window.zilt.on('windowCloseRequested', async () => {
  const r = await window.zilt.dialog.messageBox({
    caption: 'Confirm Exit',
    text: 'Close this window?',
    kind: 'question',
    buttons: 'ok_cancel',
  });
  if (r === 'ok') {
    await window.zilt.window.close();
  }
});
```

## 5. Embedded Child WebViews (`webviews.*`)

`window.zilt.webviews` creates **separate native WebView views inside a window** (not HTML `<iframe>`s — each has its own WebView controller and can have an isolated data store):

```js
// Create a child webview at (x=300, y=60), size 600×400 inside the window content area
const sub = await window.zilt.webviews.create({
  x: 300, y: 60, width: 600, height: 400,
  url: 'https://example.com',
  partition: 'login',        // Isolated Cookie/localStorage/IndexedDB; same partition name shares environment
  userAgent: undefined,      // Optional custom UA (maps to user_agent)
});

// Layout child views manually when panels resize!
await window.zilt.webviews.setBounds(sub.id, 400, 60, 500, 300);

// Navigate, focus, run JS (returns a Promise)
await window.zilt.webviews.navigate(sub.id, 'https://example.com/docs');
await window.zilt.webviews.focus(sub.id);
const title = await window.zilt.webviews.eval(sub.id, 'document.title');

// List, reparent to another window, remove
const all = await window.zilt.webviews.list();
await window.zilt.webviews.reparent(sub.id, 1);
await window.zilt.webviews.remove(sub.id);
```

Other methods: `setUserAgent(id, ua)`, `setBrowserAccelerators(id, on)` (enable/disable browser accelerators on that webview), `cdp(id, method, params)` (isolated CDP session with `webviewsCdp` events — **Windows only**).

### Four Things You Must Know About Child WebViews

1. **Async controller readiness**: `create` returns `{ id }` immediately while the underlying WebView controller initializes. `navigate` calls issued before readiness are queued by the framework.
2. **Event broadcast scope**: `invoke` works from inside a child webview, but **backend event broadcasts (`ctx.emit`) go primarily to the main page**. To push data into a child view, use `webviews.eval` to dispatch a DOM event, or have the child invoke/poll a Zig command.
3. **Native layering & lifetime**: a child WebView is a native surface layered over your HTML — **it covers DOM underneath it** (normal HTML buttons behind its bounds won't receive clicks). Sync `setBounds` on window/panel layout changes and call `remove` when navigating away from the page that owns it.
4. **CDP is Windows-only**: child `webviews.cdp` relies on WebView2 CDP and returns `NotSupported` on macOS/Linux.

## 6. Main WebView Runtime Control (`window.zilt.webview.*`)

```js
await window.zilt.webview.reload();
await window.zilt.webview.back();
await window.zilt.webview.forward();
await window.zilt.webview.zoom(1.2);                // Zoom factor
await window.zilt.webview.loadHTML('<h1>Hi</h1>');  // Load HTML string directly
await window.zilt.webview.devtools();               // Open DevTools (debug builds)
await window.zilt.webview.print();                  // Print
await window.zilt.webview.setUserAgent('MyApp/1.0');// Applies on next navigation
await window.zilt.webview.clearStorage();
const cookies = await window.zilt.webview.getCookies('https://example.com');
```

### New-Window Policy Hook: `webview.onNewWindow`

Control what happens when page content triggers `window.open` or `target="_blank"` (used with `Config.webview` new-window hook mode):

```js
// Return 'deny' | 'external' | 'new_window' | 'allow' (or a Promise of one).
// Default / thrown errors / unknown values all fail closed to 'deny'.
const off = window.zilt.webview.onNewWindow(({ url, isUserInitiated }) => {
  if (!isUserInitiated) return 'deny';
  if (url.startsWith('https://docs.myapp.com/')) return 'new_window';
  if (url.startsWith('https://')) return 'external';
  return 'deny';
});
// Call off() to unregister the handler.
```

### CDP-Only Features (Windows Only)

`window.zilt.webview.cdp(method, params)` exposes the full WebView2 Chrome DevTools Protocol. The two convenience wrappers built on it — `captureScreenshot(opts)` (returns a `data:image/...;base64,...` URL) and `setExtraHeaders(headers)` — also **require CDP and only work on Windows**. For cross-platform window screenshots from CLI, use `zilt shot`. `printToPdf(path)` is implemented on Windows (`PdfNotSupported` on Linux).
