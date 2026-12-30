---
i18nFallback: true
---

# Tray, Menus, Global Hotkeys, Deep Links & Single Instance

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

Tray icons, native menu bars, global hotkeys that work while your app is in the background, URL schemes (`myapp://...`) and file associations are core to desktop apps. Zilt supports both declarative `Config` setup and runtime APIs.

## 1. System Tray & Attached-Window Popovers

A classic desktop tool pattern: **left-click tray icon toggles a compact panel; moving focus away auto-hides it; right-click shows a menu; clicking window X hides to tray instead of quitting.**

### Option A: Menu-style tray

In `src/main.zig` `Config`:

```zig
.tray = .{
    .tooltip = "My Tool",
    .icon = "/tray.ico", // Optional; falls back to Config.icon
    .menu = &.{          // Right-click tray menu (reuses MenuItem)
        .{ .label = "Show Window", .id = "show-main" },
        .{ .label = "-" }, // "-" label = separator
        .{ .label = "Quit", .id = "quit-app", .accel = "Ctrl+Q" },
    },
},
.close_to_tray = true, // Hide to tray on close instead of exiting (requires tray)
```

Handle menu clicks from frontend (**both menu bar and tray menu leaf clicks emit the `'menu'` event** — switch on `e.id`):

```js
window.zilt.on('menu', (e) => {
  switch (e.id) {
    case 'show-main':
      window.zilt.window.show();
      window.zilt.window.focus();
      break;
    case 'quit-app':
      window.zilt.app.quit(0);
      break;
  }
});
```

Update tray dynamically at runtime:

```js
await window.zilt.tray.setTooltip('Idle');
await window.zilt.tray.setIcon('/tray-busy.ico');
await window.zilt.tray.setDarkIcon('/tray-dark.ico'); // Icon for dark system theme (null resets)
```

### Option B: Attached-window tray (`attach_window`)

Set `tray.attach_window` to a window's `label`: left-click toggles that attached window's visibility and right-click pops up `tray.menu`.

Create the small popover window with `label` matching `attach_window` and `hideOnFocusLost` for native popover behavior:

```js
await window.zilt.window.create({
  label: 'tray-popup',
  title: '',
  width: 360,
  height: 480,
  decorations: false,       // Frameless panel
  skip_taskbar: true,       // Don't show in taskbar
  resizable: false,
  hideOnFocusLost: true,    // Auto-hide on focus loss
  visible: false,           // Start hidden until tray click
});
```

::: info Platform details (macOS)
On macOS in attach mode, Zilt deliberately does **not** assign `NSStatusItem.menu` (which would swallow left clicks). Instead the status item button runs `trayAttachAction:` for left-click toggle and `popUpStatusItemMenu:` for right-click menu. Plugin-added tray menu items live in the framework's own `tray_menu` object and remain accessible in attach mode.
:::

## 2. Native Menu Bar & Runtime Menus (`menu`)

### Static menu bar & `MenuItem` fields

```zig
.menu = &.{
    .{ .label = "File", .items = &.{
        .{ .label = "New", .id = "file.new", .accel = "Ctrl+N" },
        .{ .label = "Open...", .id = "file.open", .accel = "Ctrl+O" },
        .{ .label = "-" },
        .{ .label = "Quit", .id = "file.quit" },
    } },
    .{ .label = "Edit", .items = &.{
        // Warning: items with `role` MUST also have an `id`!
        // Menu IDs map leaf items by order, and omitting id on a role item shifts them.
        .{ .label = "Undo", .id = "edit.undo", .role = "undo", .accel = "Ctrl+Z" },
        .{ .label = "Copy", .id = "edit.copy", .role = "copy", .accel = "Ctrl+C" },
        .{ .label = "Paste", .id = "edit.paste", .role = "paste", .accel = "Ctrl+V" },
    } },
},
```

| Field | Type | Notes |
|---|---|---|
| `label` | string | Display text; `"-"` is a separator |
| `id` | `?[]const u8` | Leaf identifier delivered in `'menu'` event `e.id`. **Required when `role` is set** |
| `items` | `?[]MenuItem` | Non-empty = submenu |
| `accel` | `?[]const u8` | e.g. `"Ctrl+N"`: shown right-aligned **and** registered in the ACCEL keyboard table |
| `role` | `?[]const u8` | Predefined roles: `undo / redo / cut / copy / paste / delete / select_all` |
| `icon` | `?[]const u8` | Left-side `.ico` path (rendered 16×16) |

### Runtime menu editing & context menus

```js
const items = await window.zilt.menu.list();

// Add / update / remove entries (path-based lookup; item opts follow menu item shape)
await window.zilt.menu.add({ label: 'Custom Action', id: 'cmd.custom' });
await window.zilt.menu.set('Custom Action', { label: 'Renamed Action' });
await window.zilt.menu.remove('Custom Action');

// Popup menu at screen coordinates: menu.popup(x, y) (alias show_menu(x, y))
// Leaf clicks from popups also fire the 'menu' event. For example inside your contextmenu handler:
window.addEventListener('contextmenu', (e) => {
  // e.preventDefault(); // prevent browser default menu where your own popup menu is active
  // window.zilt.menu.popup(e.screenX, e.screenY);
});
```

## 3. Global Hotkeys (`hotkey`)

Global hotkeys trigger even when your app window is not focused.

### Option A: Compile-time static `Config.hotkeys`

`key` is validated at compile time: `"A"-"Z"`, `"0"-"9"`, or `"F1"-"F12"`:

```zig
.hotkeys = &.{
    .{ .id = "quick-search", .key = "K", .ctrl = true, .shift = true },
    .{ .id = "boss-key", .key = "F9", .alt = true },
},
```

```js
window.zilt.on('hotkey', (e) => {
  if (e.id === 'quick-search') openSearchModal();
});
```

### Option B: Runtime registration (user-configurable shortcuts)

```js
try {
  await window.zilt.hotkey.register('my-paste', 'Ctrl+Alt+V'); // (id, accel)
  const all = await window.zilt.hotkey.list(); // [{ id, accel }]
} catch (err) {
  console.error('Hotkey already taken by OS or another app:', err);
}

window.zilt.on('hotkey', (e) => {
  if (e.id === 'my-paste') doCustomPaste();
});

// Unregister: window.zilt.hotkey.unregister('my-paste');
```

## 4. Deep Links (`myapp://...`) & File Associations

Enable in `Config` (Windows registers in `HKCU`, per-user, **no admin rights required**):

```zig
.deep_link = .{
    .scheme = "myapp",      // Handles myapp://open?id=123
    .register = true,       // Register protocol handler at startup
    .file_ext = ".myapp",   // Optional file extension association (double-click .myapp files)
},
```

Both URL-scheme launches and double-clicked associated files arrive as the **`deepLink`** event on frontend:

```js
window.zilt.on('deepLink', (p) => {
  // Exact payload shape (matches Zilt's built-in TS type definitions):
  // {
  //   url?: string,           // Full URL e.g. myapp://open?id=123
  //   files: string[],        // File paths opened via file association
  //   parsed?: {
  //     positional: string[],
  //     flags: { key: string; value: string | null }[],
  //     subcommand: string | null
  //   }
  // }
  console.log('deep link / file open:', p.url, p.files);
  if (p.files?.length) openFilesInEditor(p.files);
});
```

Cold-start deep link payloads are emitted **after page navigation completes**, so registering `window.zilt.on('deepLink', ...)` during initial page setup reliably receives them.

## 5. Single Instance Protection

```zig
.single_instance = true,
.single_instance_key = "<64 hex chars>", // Optional 32-byte hex key
```

- With `single_instance = true`, launching a second instance forwards its command-line arguments to the running first instance via IPC (Windows `WM_COPYDATA`), then **immediately exits with exit code 5**.
- The first instance receives those forwarded arguments through the **`deepLink` event** (with parsed `parsed` argument structure) — ideal for "open file in a new tab of the existing window".
- **Anti-spoofing (`single_instance_key`)**: setting a 64-hex-char (32-byte) key upgrades forwarded payloads to a sealed `{n,s,p}` HMAC-SHA256-authenticated envelope. **Plaintext spoofed messages from local malicious processes are rejected.**
