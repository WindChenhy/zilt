# 命令与前后端 IPC

Zilt 的所有 IPC 都走**系统 WebView 原生消息通道**（Windows WebView2 `chrome.webview`、macOS WKWebView `WKScriptMessageHandler`、Linux WebKitGTK script message handler），**不监听任何本机 TCP 端口**。

通信有四条通路，先按场景选对工具，代码会干净很多：

| 场景 | 推荐机制 | 方向 |
|---|---|---|
| 前端要一个结果（读文件、查数据库、算业务） | **Command**（`src/commands.zig`） | JS `invoke` ↔ Zig 返回 `!T` |
| 前端「通知」后端一件事，不需要返回值（日志、点击计数） | **Event handler**（`src/events.zig`） | JS `emit` → Zig 处理函数 |
| 后端主动推送进度、状态、菜单事件给页面 | **后端发事件**（`ctx.emit` / `ctx.emitTo`） | Zig → JS `window.zilt.on` |
| 持续推送大量流式数据（下载进度、日志流、二进制帧） | **Channel 流式通道**（`window.zilt.channel`） | 双向流，支持 credit 背压与二进制 |

## 1. 写后端 Command（请求-响应）

在 `src/commands.zig` 中，任何 `pub fn` 只要符合签名 `fn (ctx: Context, args: 结构体) !返回值`，就会自动暴露给前端：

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

前端调用：

```js
const res = await window.zilt.invoke('greet', { name: 'World' });
console.log(res.message);
```

::: danger 最容易踩的两个坑（务必记住）
1. **`invoke` 的参数键名不会自动把 camelCase 转成 snake_case**！框架只对 `window.create` 等少数内置 API 做了显式映射，自定义命令的 JSON 键名直接按 Zig 结构体字段名匹配。例如 Zig 里写 `args: struct { file_path: []const u8 }`，JS 必须传 `{ file_path: 'a.txt' }`（传 `{ filePath: 'a.txt' }` 会报缺参数）。统一建议：Zig 参数结构体用 `snake_case`，JS 调用时也原样传 `snake_case`。
2. **返回动态分配的字符串/切片要用 `ctx.allocator` 分配**（如 `std.fmt.allocPrint(ctx.allocator, ...)`）。框架在把结果序列化成 JSON 后按生命周期管理这块内存；不要返回函数栈上的临时缓冲，否则序列化时会拿到乱码。
:::

### 错误处理

- 函数返回错误联合体 `!T` 且返回 `error.SomethingWrong` 时，前端 `invoke` 的 Promise 会 **reject**（错误信息包含 Zig 错误名）。
- 对于「正常业务失败」（如密码不对、余额不足），更推荐返回结构化结果而非抛错，前端写起来更直观：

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

## 2. TypeScript 绑定（`zig build gen`）

在项目根目录运行 `zig build gen` 会根据 Zig 命令签名自动生成 TS 包装函数（输出到 `build.zig` 配置的绑定目录，默认 `frontend/bindings/`）：

- **简单结构体参数会展开成 TS 函数的位置参数**（字段全是合法 JS 标识符且可选参数排在后面时）：
  ```ts
  // 由 pub fn greet(ctx, args: struct { name: []const u8 }) 生成：
  export async function greet(name: string): Promise<{ message: string }> {
    // 内部实际执行 window.zilt.invoke("greet", { name })
  }
  ```
- 若字段名含非 JS 标识符字符或可选字段后还有必填字段，则退回 `args: {...}` 对象参数形式。
- 返回值类型与参数类型都从 Zig 类型自动映射；生成的代码内部用 `try/catch` 包装，把 Zig 错误名包成错误抛出。

前端可以直接 `import { greet } from './bindings/...'` 获得自动补全。非编译期也能通过 `await window.zilt.commands.metadata()` 拿到运行时命令元数据列表。

## 3. 事件机制（双向非请求响应通信）

### 前端 → 后端：`events.zig` 事件处理器

`window.zilt.emit(name, payload)` 不会等待返回值（fire-and-forget）。若希望后端有对应的强类型处理函数，在 `src/events.zig` 中声明同名 `pub fn`（第二参数 `payload` 结构与发送的 JSON 对应，函数返回 `void`）：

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

### 后端 → 前端：`ctx.emit` 家族

`src/zilt/ipc.zig` 中 `Context` 提供完整的发送方法：

| 方法 | 作用 |
|---|---|
| `ctx.emit(name, payload)` | 向窗口广播事件，`payload` 为任意 Zig 值（自动序列化为 JSON） |
| `ctx.emitNull(name)` | 发送无负载（payload 为 null）的事件 |
| `ctx.emitTo(window_id, name, payload)` | **只发给指定窗口**（多窗口应用按窗口 ID 精准投递） |
| `ctx.emitToNull(window_id, name)` | 向指定窗口发送空负载事件 |
| `ctx.emitJsonTo(window_id, name, payload_json)` | 已序列化好的 JSON 字符串直接发送（省去重复编码） |

前端订阅（`on` 返回取消订阅函数，组件卸载时务必调用）：

```js
const off = window.zilt.on('downloadProgress', (p) => {
  console.log(`进度 ${p.percent}%`);
});
// 不再需要时：off();
```

在 Zig 命令或后台循环里推送：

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

## 4. 流式通道 Channel（含背压与二进制帧）

普通 `emit` 适合低频事件。做**文件流、日志流、分块二进制传输**请用 `window.zilt.channel`——语义对齐 Tauri Channel / Wails Streams：

- 前端 `channel.create({ binary, maxInFlight, onmessage, onclose })` 创建一个通道，返回 `{ id, send, close }`。
- 前端把 `id` 传给后端命令；后端用 `ctx.channelSend*` 按帧推送，用 `ctx.channelClose(id, err)` 正常或异常关闭。
- **`maxInFlight` 背压**：设 `maxInFlight > 0` 时，前端上行 `send()` 返回 Promise 并在 credit 耗尽时挂起，需要后端处理完一帧后调用 `ctx.channelCredit(id, n)` 补充额度，防止消费者处理不过来被内存淹没（设 `0` 则为传统无界模式）。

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

后端方法选型：
- `ctx.channelSend(id, seq, data)`：任意可 JSON 序列化的 Zig 值。
- `ctx.channelSendJson(id, seq, json_str)`：已编码好的 JSON。
- `ctx.channelSendText(id, seq, text)`：纯文本字符串。
- `ctx.channelSendBinary(id, seq, bytes)` / `ctx.postBinary(bytes, additional_json)`：二进制块（带 FNV-1a32 校验和，前端 `binary: true` 时 `onmessage` 收到 `Uint8Array`；校验和不匹配触发 `onclose('checksum')`）。

### 4.2 JS → Zig 上行流

前端 `ch.send(data)` 会把字节按最多 `0x8000`（32 KiB）切片，经 `channelUp` 事件发给后端（payload 含 `{ id, seq, data_b64, sum }`）。在 `src/events.zig` 声明 `pub fn channelUp(ctx: Context, payload: ...)` 接收处理即可；`ctx.channelSendBinary` 到 JS 的内置接收器在 `runtime_js_tail` 中已自动处理。

## 5. `Context` 上其他常用原生能力

在 `commands.zig` 或 `events.zig` 里可以直接调 Zig 后端 API，**不用经过 JS 绕一圈**：

| 类别 | `ctx` 方法示例 |
|---|---|
| 对话框（同步模态） | `ctx.openFile(alloc, opts)`、`ctx.saveFile`、`ctx.pickFiles`、`ctx.pickFolder`、`ctx.pickColor`、`ctx.pickFont`、`ctx.messageBox(opts)` |
| 通知 | `ctx.notify(title, body)`、`ctx.notificationShow(opts)`、`ctx.notificationUpdate(...)`、`ctx.scheduleNotification(tag, title, body, delay_ms)` |
| 窗口操作 | `ctx.windowSetTitle`、`ctx.windowSetSize(w, h)`、`ctx.windowSetPosition(x, y)`、`ctx.windowMinimize` / `windowMaximize` / `windowRestore`、`ctx.windowShow` / `windowHide` / `windowFocus` / `windowClose`、`ctx.windowSetFullscreen(on)`、`ctx.windowSetAlwaysOnTop(on)` |
| 多窗口与网页 | `ctx.newWindow(opts)`（`opts` 为 `zilt.ipc.WindowOptions`）、`ctx.eval(script)` / `ctx.evalAsync(...)` |
| 剪贴板与拖出 | `ctx.clipboardReadText(alloc)` / `ctx.clipboardWriteText(text)`、`ctx.startDrag(files)` |
| 生命周期与更新 | `ctx.quit(code)`、`ctx.restartToApply()`（更新 staged 后重启到新版本） |

返回 `[]u8` 或 `?[]u8` 等动态切片的方法（如 `ctx.openFile`）内部使用你传入的 allocator，命令返回前若不再使用记得 `defer alloc.free(...)`。

## 6. 零 JS 声明式绑定：WML

只想让按钮触发窗口动作或发个事件、懒得写 JS 监听器时，用 **WML（`data-zilt-*` 属性）**。默认关闭，开启方式任选其一：`<html data-zilt-wml>`、调用 `window.zilt.wml.enable()`。

| HTML 属性 | 作用 |
|---|---|
| `data-zilt-event="myEvent"` | 点击时执行 `zilt.emit('myEvent', { id, value, checked })`（id 取自元素 id，value 取自 input/button） |
| `data-zilt-window="close"` | 执行窗口动作：`close / minimize / maximize / restore / center / hide / show / focus / unmaximize / toggleMaximize / fullscreen / unfullscreen` |
| `data-zilt-target-window="2"` | 指定 `data-zilt-window` 的目标窗口数字 id（省略 = 当前窗口） |
| `data-zilt-openurl="https://..."` | 调用 `zilt.shell.openUrl`（受 `external_links` 策略约束） |
| `data-zilt-confirm="确定执行吗？"` | 先弹原生确认框，取消则整组动作不执行 |

同一个元素可带多个属性，执行顺序固定：**confirm → event → openurl → window**。采用事件委托分发，JS 动态插入的 DOM 自动生效。

```html
<html data-zilt-wml>
  <!-- 最小化 + 发统计事件一次完成 -->
  <button data-zilt-event="windowMinimized" data-zilt-window="minimize">最小化</button>
  <button data-zilt-window="close" data-zilt-confirm="确定关闭当前窗口？">关闭</button>
</html>
```
