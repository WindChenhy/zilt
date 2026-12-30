# Commands & Frontend IPC

All Zilt IPC runs over **native WebView message bridges** (Windows WebView2 `chrome.webview`, macOS WKWebView `WKScriptMessageHandler`, Linux WebKitGTK script message handler) — **no local TCP ports are opened**.

Pick the right communication pattern for your use case:

| Scenario | Mechanism | Direction |
|---|---|---|
| Frontend needs a result (read data, query DB, compute) | **Command** (`src/commands.zig`) | JS `invoke` ↔ Zig `!T` return |
| Frontend notifies backend without needing a return value (logs, UI counters) | **Event handler** (`src/events.zig`) | JS `emit` → Zig handler |
| Backend pushes progress, state, menu events to the page | **Backend events** (`ctx.emit` / `ctx.emitTo`) | Zig → JS `window.zilt.on` |
| Continuous streaming of large/chunked data (progress, log streams, binary) | **Channel streaming** (`window.zilt.channel`) | Bidirectional stream with credit backpressure |

## 1. Writing Backend Commands (Request–Response)

In `src/commands.zig`, any `pub fn` with signature `fn (ctx: Context, args: struct{...}) !Result` (or non-error return / `void`) is automatically exposed to the frontend:

```zig
const std = @import("std");
const zilt = @import("zilt");
const Context = zilt.Context;

// 1) Normal command: struct field names ARE the JSON keys from the frontend
pub fn greet(ctx: Context, args: struct { name: []const u8 }) !struct { message: []const u8 } {
    return .{ .message = try std.fmt.allocPrint(ctx.allocator, "Hello, {s}!", .{args.name}) };
}

// 2) No-arg command: use an empty struct {} (frontend passes {})
pub fn appInfo(_: Context, args: struct {}) struct { version: []const u8 } {
    _ = args;
    return .{ .version = "0.1.0" };
}

// 3) Optional fields & optional returns: Zig ?T maps to null / undefined
pub fn findUser(_: Context, args: struct { id: i64, prefix: ?[]const u8 }) ?struct { id: i64, name: []const u8 } {
    _ = args;
    return null;
}

// 4) void return: frontend Promise resolves
pub fn quitApp(ctx: Context, args: struct {}) void {
    _ = args;
    ctx.quit(0);
}
```

Frontend call:

```js
const res = await window.zilt.invoke('greet', { name: 'World' });
console.log(res.message);
```

::: danger Two mistakes beginners always hit
1. **`invoke` does NOT auto-convert camelCase to snake_case!** Zilt only maps camelCase for a few specific built-ins like `window.create`. For custom commands, JSON keys must match your Zig struct field names **verbatim**. If Zig declares `args: struct { file_path: []const u8 }`, JS must pass `{ file_path: 'a.txt' }` — passing `{ filePath: 'a.txt' }` fails with a missing-field error. Recommended convention: use `snake_case` in both Zig arg structs and JS `invoke` payloads.
2. **Allocate dynamically returned strings/slices with `ctx.allocator`** (e.g. `std.fmt.allocPrint(ctx.allocator, ...)`). Never return a pointer to a stack buffer that goes out of scope before JSON serialization.
:::

### Error handling

- Returning a Zig error (`error.MyError`) from an `!T` function causes the frontend `invoke` Promise to **reject** (message includes the Zig error name).
- For expected business failures (wrong password, insufficient balance), returning a structured result is friendlier than throwing:

```zig
pub const LoginResult = struct { ok: bool, token: ?[]const u8 = null, reason: ?[]const u8 = null };

pub fn login(_: Context, args: struct { user: []const u8, pass: []const u8 }) LoginResult {
    if (!std.mem.eql(u8, args.pass, "secret")) {
        return .{ .ok = false, .reason = "bad credentials" };
    }
    _ = args.user;
    return .{ .ok = true, .token = "tok-123" };
}
```

```js
try {
  await window.zilt.invoke('login', { user: 'a', pass: 'x' });
} catch (e) {
  console.error('Rejected by backend or bad arguments', e);
}
const r = await window.zilt.invoke('login', { user: 'a', pass: 'wrong' });
if (!r.ok) console.warn('Login failed:', r.reason);
```

## 2. TypeScript Bindings (`zig build gen`)

Run `zig build gen` in your project root to generate typed TS wrappers from your Zig commands (default output `frontend/bindings/`):

- When struct fields are valid JS identifiers and required fields come before optional ones, **bindings generate positional TS function parameters**:
  ```ts
  // Generated from: pub fn greet(ctx, args: struct { name: []const u8 })
  export async function greet(name: string): Promise<{ message: string }> {
    // Internally calls window.zilt.invoke("greet", { name })
  }
  ```
- If field names are not valid JS identifiers (e.g. `snake_case` IS a valid JS identifier — this works! — but `foo-bar` or optional-before-required doesn't), it falls back to `args: {...}` object style. Note that `snake_case` names in Zig do appear as `snake_case` in generated TS parameter names.
- Wrappers wrap calls in `try/catch` and throw a `ZiltCommandError` carrying the Zig error name. You can also query command metadata at runtime via `window.zilt.commands.metadata()`.

## 3. Events (Both Directions)

### Frontend → Backend: `events.zig` handlers

`window.zilt.emit(name, payload)` is fire-and-forget. To handle it in typed Zig code, declare a matching `pub fn` in `src/events.zig` returning `void`:

```zig
// src/events.zig
const zilt = @import("zilt");
const Context = zilt.Context;

pub fn frontendLog(_: Context, payload: struct { msg: []const u8 }) void {
    zilt.log.print("[frontend] {s}", .{payload.msg});
}
```

```js
window.zilt.emit('frontendLog', { msg: 'Page loaded' });
```

### Backend → Frontend: `ctx.emit` family

| Method | Behavior |
|---|---|
| `ctx.emit(name, payload)` | Broadcast event to window(s); `payload` is any JSON-serializable Zig value |
| `ctx.emitNull(name)` | Emit an event with `null` payload |
| `ctx.emitTo(window_id, name, payload)` | **Send only to a specific window id** (great for multi-window apps) |
| `ctx.emitToNull(window_id, name)` | Send `null` payload to a specific window |
| `ctx.emitJsonTo(window_id, name, json_str)` | Send pre-serialized JSON text to a specific window |

Frontend subscription — `on` returns an unsubscribe function (call it on component unmount to avoid leaks):

```js
const off = window.zilt.on('downloadProgress', (p) => {
  console.log(`${p.percent}%`);
});
// Later: off();
```

Zig side:

```zig
pub fn startTask(ctx: Context, args: struct {}) !void {
    _ = args;
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        ctx.emit("downloadProgress", .{ .percent = (i + 1) * 10 });
        // For real long-running work, run on a Zig background thread
        // and emit from there so you don't block the UI loop.
    }
}
```

## 4. Streaming with Channels (Backpressure & Binary)

Plain `emit` is fine for occasional notifications. For **file streams, log streams, chunked binary transfer**, use `window.zilt.channel` (semantics aligned with Tauri Channel / Wails Streams):

- `window.zilt.channel.create({ binary, maxInFlight, onmessage, onclose })` returns `{ id, send, close }`.
- Pass `id` to a backend command; push frames from Zig with `ctx.channelSend*` and finish with `ctx.channelClose(id, err)`.
- **`maxInFlight` credit backpressure**: when `maxInFlight > 0`, upstream `send()` returns a Promise and pauses once credits run out until the backend calls `ctx.channelCredit(id, n)`. Set `0` for classic unbounded behavior.

### Zig → JS downstream stream

```zig
// src/commands.zig
pub fn streamLogs(ctx: Context, args: struct { channel_id: u32 }) !void {
    var seq: u32 = 0;
    while (seq < 5) : (seq += 1) {
        const line = try std.fmt.allocPrint(ctx.allocator, "chunk #{d}\n", .{seq});
        ctx.channelSendText(args.channel_id, seq, line);
        // For binary chunks: ctx.channelSendBinary(args.channel_id, seq, bytes_slice);
    }
    ctx.channelClose(args.channel_id, null); // null = closed cleanly
}
```

```js
const ch = window.zilt.channel.create({
  onmessage: (data, seq) => console.log('received', seq, data),
  onclose: (err) => console.log('channel closed', err ?? 'clean'),
});
await window.zilt.invoke('streamLogs', { channel_id: ch.id });
// If unmounting while backend may still send, detach local handlers:
// ch.close();
```

Pick the right send method on `ctx`:
- `ctx.channelSend(id, seq, data)`: any JSON-serializable Zig value.
- `ctx.channelSendJson(id, seq, json_str)`: pre-encoded JSON.
- `ctx.channelSendText(id, seq, text)`: plain text.
- `ctx.channelSendBinary(id, seq, bytes)` / `ctx.postBinary(bytes, extra_json)`: binary frames with FNV-1a32 checksums. With `{ binary: true }`, JS `onmessage` receives a `Uint8Array` (checksum mismatch triggers `onclose('checksum')`).

### JS → Zig upstream stream

`ch.send(data)` splits bytes into chunks of at most `0x8000` (32 KiB) and emits `channelUp` events (`{ id, seq, data_b64, sum }`) to the backend. Handle them by declaring `channelUp` in `src/events.zig`.

## 5. Other Handy `Context` Methods for Zig Code

Call native capabilities directly in Zig without round-tripping through JS:

| Category | `ctx` methods |
|---|---|
| Native dialogs (sync modal) | `ctx.openFile(alloc, opts)`, `ctx.saveFile`, `ctx.pickFiles`, `ctx.pickFolder`, `ctx.pickColor`, `ctx.pickFont`, `ctx.messageBox(opts)` |
| Notifications | `ctx.notify(title, body)`, `ctx.notificationShow(opts)`, `ctx.notificationUpdate(...)`, `ctx.scheduleNotification(tag, title, body, delay_ms)` |
| Window control | `ctx.windowSetTitle`, `ctx.windowSetSize(w, h)`, `ctx.windowSetPosition(x, y)`, `ctx.windowMinimize` / `windowMaximize` / `windowRestore`, `ctx.windowShow` / `windowHide` / `windowFocus` / `windowClose`, `ctx.windowSetFullscreen(on)`, `ctx.windowSetAlwaysOnTop(on)` |
| Multi-window & eval | `ctx.newWindow(opts)` (`zilt.ipc.WindowOptions`), `ctx.eval(script)` / `ctx.evalAsync(...)` |
| Clipboard & drag | `ctx.clipboardReadText(alloc)` / `ctx.clipboardWriteText(text)`, `ctx.startDrag(files)` |
| Lifecycle & updates | `ctx.quit(code)`, `ctx.restartToApply()` (switch to staged update and restart) |

Methods returning allocated slices (like `ctx.openFile(alloc, ...)`) use the allocator you pass — `defer alloc.free(...)` if you don't return them in your result.

## 6. Zero-JS Declarative Binding: WML

Want buttons to trigger window actions or emit events without writing JS listeners? Enable **WML**: add `<html data-zilt-wml>` or call `window.zilt.wml.enable()`.

| HTML attribute | Behavior |
|---|---|
| `data-zilt-event="myEvent"` | Calls `zilt.emit('myEvent', { id, value, checked })` |
| `data-zilt-window="close"` | Window action: `close / minimize / maximize / restore / center / hide / show / focus / unmaximize / toggleMaximize / fullscreen / unfullscreen` |
| `data-zilt-target-window="2"` | Target window id for `data-zilt-window` (default: current window) |
| `data-zilt-openurl="https://..."` | Calls `zilt.shell.openUrl` |
| `data-zilt-confirm="Are you sure?"` | Native confirmation dialog first; cancelling aborts all actions |

Multiple attributes on one element run in fixed order: **confirm → event → openurl → window**. Uses delegated event dispatch so dynamically inserted DOM works automatically.

```html
<html data-zilt-wml>
  <button data-zilt-event="windowMinimized" data-zilt-window="minimize">Minimize</button>
  <button data-zilt-window="close" data-zilt-confirm="Close this window?">Close</button>
</html>
```
