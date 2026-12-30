---
i18nFallback: true
---

# Commands & Frontend IPC

::: info Übersetzung ausstehend
Diese Seite wurde noch nicht ins Deutsche übersetzt: **Der folgende Text ist das englische Original**. Du kannst die Übersetzung direkt über den Button „Diese Seite auf GitHub bearbeiten“ unten auf der Seite unterstützen. Entferne nach der Übersetzung diesen Hinweis sowie `i18nFallback: true` aus dem Frontmatter.
:::

Zilt exposes a global `window.zilt` object in the page and communicates over each platform's **native WebView message bridge** (WebView2 `chrome.webview`, WKWebView `WKScriptMessageHandler`, WebKitGTK script message handler). No local TCP ports are opened for IPC.

## 1. Define Commands in Zig

Every exported `pub fn` in your project's `src/commands.zig` becomes a callable frontend command. The first parameter is `zilt.Context`, the second is a struct describing the arguments, and the return value may be a struct, scalar, or `void` (an error union `!T` makes the command fallible).

```zig
const std = @import("std");
const zilt = @import("zilt");
const Context = zilt.Context;

pub fn greet(ctx: Context, args: struct { name: []const u8 }) !struct { message: []const u8 } {
    return .{ .message = try std.fmt.allocPrint(ctx.allocator, "Hello, {s}! (from Zig)", .{args.name}) };
}

pub fn notifyMe(ctx: Context, args: struct { title: []const u8, body: []const u8 }) !void {
    ctx.notify(args.title, args.body);
}

pub fn pickFile(ctx: Context, args: struct {}) !struct { path: ?[]const u8 } {
    _ = args;
    const p = try ctx.openFile(ctx.allocator, .{ .title = "Choose file" });
    return .{ .path = p };
}
```

Mount commands, events, assets and ACL in `src/main.zig`:

```zig
const config: zilt.Config = .{
    .commands = app.commands,
    .events = app.events,
    .assets = &app.assets,
    .security = app.security,
    .app_id = meta.app_id,
    .title = "My Zilt App",
    .width = 1000,
    .height = 700,
    .url = "https://zilt.app/index.html",
    .close_to_tray = true,
    .single_instance = true,
};
try zilt.run(config);
```

## 2. Generate TypeScript Bindings

Run in your project root:

```sh
zig build gen
```

This generates TypeScript wrappers from your Zig signatures (output directory configured by `build.zig`, typically `frontend/bindings/`) plus a capability manifest. You can also inspect command metadata at runtime via `window.zilt.commands.metadata()`.

## 3. Invoking and Events from JavaScript

### Invoke backend commands

```js
const res = await window.zilt.invoke('greet', { name: 'Zilt' });
console.log(res.message); // "Hello, Zilt! (from Zig)"
```

`invoke(method, args)` returns a `Promise`: it resolves on backend success, and rejects on backend errors or ACL denial.

### Send and receive events

```js
// Subscribe to an event; `on` returns an unsubscribe function
const unlistenMenu = window.zilt.on('menu', (payload) => {
  console.log('Menu item clicked:', payload.id);
});

// Emit an event from the frontend to the backend
window.zilt.emit('myEvent', { value: 42 });

// Clean up listeners to avoid leaks
unlistenMenu();
```

## 4. Built-in Namespaces (no custom Zig command required)

In addition to your own commands, `window.zilt` ships built-in APIs (still gated by capability ACLs):

| Namespace / Method | Purpose |
|---|---|
| `window.zilt.window.*` | Create/minimize/maximize/close windows, focus, window info (supports `partition`) |
| `window.zilt.startDragging()` | Start window drag from a custom frameless titlebar |
| `window.zilt.windowState.get() / save()` | Persist and restore window position and size |
| `window.zilt.http.request(opts)` | Proxied HTTP requests executed off the UI thread (async Promise) |
| `window.zilt.opener.openUrl / openPath / reveal` | Open URLs/paths with the OS default handler, or reveal in file manager |
| `window.zilt.plugins.*` | Plugin supervision status, restart, settings, and runtime permissions |
| `window.zilt.log(level, msg)` | Write structured application logs |

> The authoritative list lives in `src/zilt/ipc.zig` and `docs/ZILT.md`. For per-platform availability of features, see the [Platform Matrix](/de/guide/platform-matrix).

## 5. Large & Binary Payloads

Zilt supports chunked binary IPC frames (ZBF1, 32 KiB chunks with FNV-1a checksums) delivered to JS and reassembled by the runtime, avoiding oversized single IPC messages.

::: info Implementation boundary
On macOS and Linux, binary delivery currently uses chunked text evaluation (with base64 encoding) and is **not a zero-copy shared-memory channel**. Windows supports native `postMessage` ArrayBuffer / SharedBuffer paths. Benchmark your target platform if you have ultra-high-throughput workloads.
:::
