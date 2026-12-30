# 命令与前后端 IPC

Zilt 的前后端通信通过注入到页面的全局对象 `window.zilt` 完成，传输层直接复用各平台系统 WebView 的原生消息通道（WebView2 `chrome.webview`、WKWebView `WKScriptMessageHandler`、WebKitGTK script message handler），不依赖本机 TCP 端口。

## 1. 在 Zig 中定义命令

在项目的 `src/commands.zig` 中导出的 `pub fn` 会自动成为前端可调用的命令。第一个参数为 `zilt.Context`，第二个参数为描述入参的匿名结构体，返回值可以是结构体、标量或 `void`（带 `!` 错误联合体表示可失败）。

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
    const p = try ctx.openFile(ctx.allocator, .{ .title = "选择文件" });
    return .{ .path = p };
}
```

`src/main.zig` 通过 `zilt.Config` 挂载命令表、事件表与 ACL：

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

## 2. 生成 TypeScript 绑定

在项目根目录运行：

```sh
zig build gen
```

该命令根据 Zig 函数签名自动生成 TypeScript 调用包装（输出目录由项目 `build.zig` 配置，默认 `frontend/bindings/`）和权限能力清单，前端可直接 import 获得编译期类型检查。你也可以在运行时调用 `window.zilt.commands.metadata()` 获取命令元数据。

## 3. 前端调用与事件

### 调用后端命令

```js
const res = await window.zilt.invoke('greet', { name: 'Zilt' });
console.log(res.message); // "Hello, Zilt! (from Zig)"
```

`invoke(method, args)` 返回标准 `Promise`：后端成功返回时 resolve，后端返回错误或 ACL 拒绝时 reject。

### 事件收发

```js
// 订阅菜单事件；on 返回取消订阅函数
const unlistenMenu = window.zilt.on('menu', (payload) => {
  console.log('菜单项被点击:', payload.id);
});

// 前端向后端发送自定义事件
window.zilt.emit('myEvent', { value: 42 });

// 不再需要时取消监听，避免闭包泄漏
unlistenMenu();
```

## 4. 内置命名空间（无需手写 Zig 命令即可使用）

除了你自定义的命令，`window.zilt` 还内置了常用桌面与系统 API（调用是否放行同样受 ACL capability 约束）：

| 命名空间 / 方法 | 作用 |
|---|---|
| `window.zilt.window.*` | 多窗口创建、最小化/最大化/关闭、焦点控制、窗口信息查询（含 `partition` 分区参数） |
| `window.zilt.startDragging()` | 触发窗口拖拽（配合自定义无边框标题栏） |
| `window.zilt.windowState.get() / save()` | 窗口位置尺寸持久化与恢复 |
| `window.zilt.http.request(opts)` | 后端代理 HTTP 请求（Promise 异步返回，不卡 UI 线程） |
| `window.zilt.opener.openUrl / openPath / reveal` | 用系统默认程序打开链接/路径，或在文件管理器中定位 |
| `window.zilt.plugins.*` | 插件状态查询、重启、设置读写与运行时权限管理 |
| `window.zilt.log(level, msg)` | 向前端控制台/应用日志写入日志 |

> 完整内置接口清单以源码 `src/zilt/ipc.zig` 中注入的 `window.zilt` 对象与 `docs/ZILT.md` 为准；不同平台对部分能力的支持情况请查看 [平台能力矩阵](/guide/platform-matrix)。

## 5. 大数据与二进制传输

Zilt 支持通过二进制 IPC 帧（ZBF1，32 KiB 分帧 + FNV-1a 校验）向 JS 投递二进制负载，由运行时自动拼装后交给应用回调，避免单次超大消息触顶 WebView IPC 限制。

::: info 实现边界
当前 macOS / Linux 的二进制投递底层仍基于分帧文本 eval（含 base64 编码），**不是零拷贝共享内存通道**；Windows 有原生 `postMessage` ArrayBuffer 与 SharedBuffer 支持。对超高频大吞吐场景建议先在目标平台实测吞吐。
:::
