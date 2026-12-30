# 命令與前後端 IPC

Zilt 的所有 IPC 都走**系統 WebView 原生消息通道**（Windows WebView2 `chrome.webview`、macOS WKWebView `WKScriptMessageHandler`、Linux WebKitGTK script message handler），**不監聽任何本機 TCP 端口**。

通信有四條通路，先按場景選對工具，代碼會乾淨很多：

| 場景 | 推薦機制 | 方向 |
|---|---|---|
| 前端要一個結果（讀文件、查數據庫、算業務） | **Command**（`src/commands.zig`） | JS `invoke` ↔ Zig 返回 `!T` |
| 前端「通知」後端一件事，不需要返回值（日誌、點擊計數） | **Event handler**（`src/events.zig`） | JS `emit` → Zig 處理函數 |
| 後端主動推送進度、狀態、菜單事件給頁面 | **後端發事件**（`ctx.emit` / `ctx.emitTo`） | Zig → JS `window.zilt.on` |
| 持續推送大量流式數據（下載進度、日誌流、二進制幀） | **Channel 流式通道**（`window.zilt.channel`） | 雙向流，支援 credit 背壓與二進制 |

## 1. 寫後端 Command（請求-響應）

在 `src/commands.zig` 中，任何 `pub fn` 只要符合簽名 `fn (ctx: Context, args: 结构体) !返回值`，就會自動暴露給前端：

```zig
const std = @import("std");
const zilt = @import("zilt");
const Context = zilt.Context;

// 1) 普通请求-响应：args 字段名就是前端 JSON 的键名
pub fn greet(ctx: Context, args: struct { name: []const u8 }) !struct { message: []const u8 } {
    return .{ .message = try std.fmt.allocPrint(ctx.allocator, "Hello, {s}!", .{args.name}) };
}

// 2) 无参命令：用空结构体 struct {}（前端传 {}）
pub fn appInfo(_: Context, args: struct {}) struct { version: []const u8 } {
    _ = args;
    return .{ .version = "0.1.0" }; // 纯静态字符串不分配内存也安全
}

// 3) 可空参数与可空返回：Zig ?T 映射到 TS 的可选/null
pub fn findUser(_: Context, args: struct { id: i64, prefix: ?[]const u8 }) ?struct { id: i64, name: []const u8 } {
    _ = args;
    // 找不到时返回 null → 前端拿到 null
    return null;
}

// 4) void 返回：前端 Promise resolve 为 undefined/null
pub fn quitApp(ctx: Context, args: struct {}) void {
    _ = args;
    ctx.quit(0);
}
```

前端調用：

```js
const res = await window.zilt.invoke('greet', { name: 'World' });
console.log(res.message);
```

::: danger 最容易踩的兩個坑（務必記住）
1. **`invoke` 的參數鍵名不會自動把 camelCase 轉成 snake_case**！框架只對 `window.create` 等少數內置 API 做了顯式映射，自定義命令的 JSON 鍵名直接按 Zig 結構體字段名匹配。例如 Zig 裡寫 `args: struct { file_path: []const u8 }`，JS 必須傳 `{ file_path: 'a.txt' }`（傳 `{ filePath: 'a.txt' }` 會報缺參數）。統一建議：Zig 參數結構體用 `snake_case`，JS 調用時也原樣傳 `snake_case`。
2. **返回動態分配的字符串/切片要用 `ctx.allocator` 分配**（如 `std.fmt.allocPrint(ctx.allocator, ...)`）。框架在把結果序列化成 JSON 後按生命週期管理這塊記憶體；不要返回函數棧上的臨時緩衝，否則序列化時會拿到亂碼。
:::

### 錯誤處理

- 函數返回錯誤聯合體 `!T` 且返回 `error.SomethingWrong` 時，前端 `invoke` 的 Promise 會 **reject**（錯誤信息包含 Zig 錯誤名）。
- 對於「正常業務失敗」（如密碼不對、餘額不足），更推薦返回結構化結果而非拋錯，前端寫起來更直觀：

```zig
pub const LoginResult = struct { ok: bool, token: ?[]const u8 = null, reason: ?[]const u8 = null };

pub fn login(ctx: Context, args: struct { user: []const u8, pass: []const u8 }) !LoginResult {
    _ = ctx;
    if (!std.mem.eql(u8, args.pass, "secret")) {
        return .{ .ok = false, .reason = "bad credentials" };
    }
    return .{ .ok = true, .token = "tok-123" };
}
```

```js
try {
  // 也可以用 `zig build gen` 生成的 login(user, pass) 包装函数
  await window.zilt.invoke('login', { user: 'a', pass: 'wrong' });
} catch (e) {
  console.error('后端拒绝或参数错误', e);
}
const r2 = await window.zilt.invoke('login', { user: 'a', pass: 'wrong' });
if (!r2.ok) console.warn('登录失败原因：', r2.reason);
```

## 2. TypeScript 綁定（`zig build gen`）

在專案根目錄執行 `zig build gen` 會根據 Zig 命令簽名自動生成 TS 包裝函數（輸出到 `build.zig` 配置的綁定目錄，預設 `frontend/bindings/`）：

- **簡單結構體參數會展開成 TS 函數的位置參數**（字段全是合法 JS 標識符且可選參數排在後面時）：
  ```ts
  // 由 pub fn greet(ctx, args: struct { name: []const u8 }) 生成：
  export async function greet(name: string): Promise<{ message: string }> {
    // 内部实际执行 window.zilt.invoke("greet", { name })
  }
  ```
- 若字段名含非 JS 標識符字符或可選字段後還有必填字段，則退回 `args: {...}` 對象參數形式。
- 返回值類型與參數類型都從 Zig 類型自動映射；生成的代碼內部用 `try/catch` 包裝，把 Zig 錯誤名包成錯誤拋出。

前端可以直接 `import { greet } from './bindings/...'` 獲得自動補全。非編譯期也能通過 `await window.zilt.commands.metadata()` 拿到執行時命令元數據列表。

## 3. 事件機制（雙向非請求響應通信）

### 前端 → 後端：`events.zig` 事件處理器

`window.zilt.emit(name, payload)` 不會等待返回值（fire-and-forget）。若希望後端有對應的強類型處理函數，在 `src/events.zig` 中聲明同名 `pub fn`（第二參數 `payload` 結構與發送的 JSON 對應，函數返回 `void`）：

```zig
// src/events.zig
const zilt = @import("zilt");
const Context = zilt.Context;

pub fn frontendLog(_: Context, payload: struct { msg: []const u8 }) void {
    zilt.log.print("[frontend] {s}", .{payload.msg});
}
```

```js
window.zilt.emit('frontendLog', { msg: '页面已加载' });
```

### 後端 → 前端：`ctx.emit` 家族

`src/zilt/ipc.zig` 中 `Context` 提供完整的發送方法：

| 方法 | 作用 |
|---|---|
| `ctx.emit(name, payload)` | 向窗口廣播事件，`payload` 為任意 Zig 值（自動序列化為 JSON） |
| `ctx.emitNull(name)` | 發送無負載（payload 為 null）的事件 |
| `ctx.emitTo(window_id, name, payload)` | **只發給指定窗口**（多窗口應用按窗口 ID 精準投遞） |
| `ctx.emitToNull(window_id, name)` | 向指定窗口發送空負載事件 |
| `ctx.emitJsonTo(window_id, name, payload_json)` | 已序列化好的 JSON 字符串直接發送（省去重複編碼） |

前端訂閱（`on` 返回取消訂閱函數，組件卸載時務必調用）：

```js
const off = window.zilt.on('downloadProgress', (p) => {
  console.log(`进度 ${p.percent}%`);
});
// 不再需要时：off();
```

在 Zig 命令或後臺循環裡推送：

```zig
pub fn startTask(ctx: Context, args: struct {}) !void {
    _ = args;
    var i: usize = 0;
    while (i < 10) : (i += 1) {
        ctx.emit("downloadProgress", .{ .percent = (i + 1) * 10 });
        // 注意：长循环若直接阻塞在 UI 线程会卡住窗口响应；
        // 真正耗时的任务请放到 Zig 后台线程，再用 ctx.emit 推送进度。
    }
}
```

## 4. 流式通道 Channel（含背壓與二進制幀）

普通 `emit` 適合低頻事件。做**文件流、日誌流、分塊二進制傳輸**請用 `window.zilt.channel`——語義對齊 Tauri Channel / Wails Streams：

- 前端 `channel.create({ binary, maxInFlight, onmessage, onclose })` 創建一個通道，返回 `{ id, send, close }`。
- 前端把 `id` 傳給後端命令；後端用 `ctx.channelSend*` 按幀推送，用 `ctx.channelClose(id, err)` 正常或異常關閉。
- **`maxInFlight` 背壓**：設 `maxInFlight > 0` 時，前端上行 `send()` 返回 Promise 並在 credit 耗盡時掛起，需要後端處理完一幀後調用 `ctx.channelCredit(id, n)` 補充額度，防止消費者處理不過來被記憶體淹沒（設 `0` 則為傳統無界模式）。

### 4.1 Zig → JS 下行流（最常用）

```zig
// src/commands.zig：把大日志分块推给前端
pub fn streamLogs(ctx: Context, args: struct { channel_id: u32 }) !void {
    var seq: u32 = 0;
    while (seq < 5) : (seq += 1) {
        const line = try std.fmt.allocPrint(ctx.allocator, "chunk #{d}\n", .{seq});
        ctx.channelSendText(args.channel_id, seq, line); // 文本帧
        // 若走二进制：ctx.channelSendBinary(args.channel_id, seq, bytes_slice);
    }
    ctx.channelClose(args.channel_id, null); // null = 正常关闭
}
```

```js
const ch = window.zilt.channel.create({
  onmessage: (data, seq) => console.log('收到', seq, data),
  onclose: (err) => console.log('通道关闭', err ?? '正常'),
});
await window.zilt.invoke('streamLogs', { channel_id: ch.id });
// 页面卸载时若后端还在推，主动关闭本地监听：ch.close();
```

後端方法選型：
- `ctx.channelSend(id, seq, data)`：任意可 JSON 序列化的 Zig 值。
- `ctx.channelSendJson(id, seq, json_str)`：已編碼好的 JSON。
- `ctx.channelSendText(id, seq, text)`：純文本字符串。
- `ctx.channelSendBinary(id, seq, bytes)` / `ctx.postBinary(bytes, additional_json)`：二進制塊（帶 FNV-1a32 校驗和，前端 `binary: true` 時 `onmessage` 收到 `Uint8Array`；校驗和不匹配觸發 `onclose('checksum')`）。

### 4.2 JS → Zig 上行流

前端 `ch.send(data)` 會把字節按最多 `0x8000`（32 KiB）切片，經 `channelUp` 事件發給後端（payload 含 `{ id, seq, data_b64, sum }`）。在 `src/events.zig` 聲明 `pub fn channelUp(ctx: Context, payload: ...)` 接收處理即可；`ctx.channelSendBinary` 到 JS 的內置接收器在 `runtime_js_tail` 中已自動處理。

## 5. `Context` 上其他常用原生能力

在 `commands.zig` 或 `events.zig` 裡可以直接調 Zig 後端 API，**不用經過 JS 繞一圈**：

| 類別 | `ctx` 方法示例 |
|---|---|
| 對話框（同步模態） | `ctx.openFile(alloc, opts)`、`ctx.saveFile`、`ctx.pickFiles`、`ctx.pickFolder`、`ctx.pickColor`、`ctx.pickFont`、`ctx.messageBox(opts)` |
| 通知 | `ctx.notify(title, body)`、`ctx.notificationShow(opts)`、`ctx.notificationUpdate(...)`、`ctx.scheduleNotification(tag, title, body, delay_ms)` |
| 窗口操作 | `ctx.windowSetTitle`、`ctx.windowSetSize(w, h)`、`ctx.windowSetPosition(x, y)`、`ctx.windowMinimize` / `windowMaximize` / `windowRestore`、`ctx.windowShow` / `windowHide` / `windowFocus` / `windowClose`、`ctx.windowSetFullscreen(on)`、`ctx.windowSetAlwaysOnTop(on)` |
| 多窗口與網頁 | `ctx.newWindow(opts)`（`opts` 為 `zilt.ipc.WindowOptions`）、`ctx.eval(script)` / `ctx.evalAsync(...)` |
| 剪貼板與拖出 | `ctx.clipboardReadText(alloc)` / `ctx.clipboardWriteText(text)`、`ctx.startDrag(files)` |
| 生命週期與更新 | `ctx.quit(code)`、`ctx.restartToApply()`（更新 staged 後重啟到新版本） |

返回 `[]u8` 或 `?[]u8` 等動態切片的方法（如 `ctx.openFile`）內部使用你傳入的 allocator，命令返回前若不再使用記得 `defer alloc.free(...)`。

## 6. 零 JS 聲明式綁定：WML

只想讓按鈕觸發窗口動作或發個事件、懶得寫 JS 監聽器時，用 **WML（`data-zilt-*` 屬性）**。預設關閉，開啟方式任選其一：`<html data-zilt-wml>`、調用 `window.zilt.wml.enable()`。

| HTML 屬性 | 作用 |
|---|---|
| `data-zilt-event="myEvent"` | 點擊時執行 `zilt.emit('myEvent', { id, value, checked })`（id 取自元素 id，value 取自 input/button） |
| `data-zilt-window="close"` | 執行窗口動作：`close / minimize / maximize / restore / center / hide / show / focus / unmaximize / toggleMaximize / fullscreen / unfullscreen` |
| `data-zilt-target-window="2"` | 指定 `data-zilt-window` 的目標窗口數字 id（省略 = 當前窗口） |
| `data-zilt-openurl="https://..."` | 調用 `zilt.shell.openUrl`（受 `external_links` 策略約束） |
| `data-zilt-confirm="确定执行吗？"` | 先彈原生確認框，取消則整組動作不執行 |

同一個元素可帶多個屬性，執行順序固定：**confirm → event → openurl → window**。採用事件委託分發，JS 動態插入的 DOM 自動生效。

```html
<html data-zilt-wml>
  <!-- 最小化 + 发统计事件一次完成 -->
  <button data-zilt-event="windowMinimized" data-zilt-window="minimize">最小化</button>
  <button data-zilt-window="close" data-zilt-confirm="确定关闭当前窗口？">关闭</button>
</html>
```
