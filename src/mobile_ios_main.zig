//! v0.9.0：iOS 应用入口（编译进 `libzilt.a`，由 Xcode 侧 `main.swift` 调用）。
//!
//! 桌面入口是 `src/main.zig` 的 `pub fn main()`；iOS 没有 `main`（`UIApplicationMain`
//! 由框架接管），因此单独一个薄入口：
//!
//! ```swift
//! // main.swift
//! zilt_ios_start()
//! ```
//!
//! 这里复用同一份 `app_config`（commands/events/assets/security），但**不**带桌面上
//! 的插件、原生菜单、全局快捷键与更新器——它们在 iOS 上无意义（见
//! `docs/ZILT.md` §6.3）。

const std = @import("std");
const zilt = @import("zilt");
const app = @import("app_config");
const meta = @import("app_meta");
const native_plugins = zilt.mobile_ios_native_plugins;

/// v0.10.7：原生插件注册（ObjC/Swift 在启动前调用；旧 ABI，兼容保留）。
/// commands_json 形如 `["echo","status"]`；invoke 回调必须在完成后调用
/// `zilt_native_plugin_resolve(request_id, ok, result_json)`。
pub export fn zilt_native_plugin_register(
    name: [*:0]const u8,
    commands_json: [*:0]const u8,
    invoke: ?native_plugins.InvokeFn,
    ctx: ?*anyopaque,
) callconv(.c) void {
    const f = invoke orelse return;
    native_plugins.register(std.mem.span(name), std.mem.span(commands_json), f, ctx);
}

/// v0.12.3：新 ABI 注册——回调携带调用方窗口上下文（window_id / 主线程 / UIViewController）。
/// 旧 `zilt_native_plugin_register` 保留为兼容 shim，旧插件无需改动。
pub export fn zilt_native_plugin_register_ex(
    name: [*:0]const u8,
    commands_json: [*:0]const u8,
    invoke: ?native_plugins.InvokeExFn,
    ctx: ?*anyopaque,
) callconv(.c) void {
    const f = invoke orelse return;
    native_plugins.registerEx(std.mem.span(name), std.mem.span(commands_json), f, ctx);
}

/// v0.10.7：插件完成请求（result_json 是 JSON 文本；ok=false 时按错误字符串处理）。
pub export fn zilt_native_plugin_resolve(
    request_id: [*:0]const u8,
    ok: c_int,
    result_json: [*:0]const u8,
) callconv(.c) void {
    native_plugins.resolve(std.mem.span(request_id), ok != 0, std.mem.span(result_json));
}

/// v0.12.1：Swift `ZiltWebSocketHub` → Zig 的 wsEvent 上行。
/// `kind` = open / message / close / error；`data` 文本或 base64；`code` 关闭码；`err` 错误文本。
pub export fn zilt_ios_ws_event(
    id: i64,
    kind: [*:0]const u8,
    data: ?[*:0]const u8,
    binary: c_int,
    code: c_int,
    err: ?[*:0]const u8,
) callconv(.c) void {
    const c: u16 = if (code > 0 and code <= 65535) @intCast(code) else 0;
    zilt.mobile_ios_ws_bridge.emit(
        id,
        std.mem.span(kind),
        if (data) |p| std.mem.span(p) else "",
        binary != 0,
        c,
        if (err) |p| std.mem.span(p) else "",
    );
}

/// C ABI 入口：Swift/ObjC launcher 直接调用。
pub export fn zilt_ios_start() callconv(.c) void {
    zilt.run(comptime mobileConfig()) catch |err| {
        std.debug.print("[ios] run failed: {s}\n", .{@errorName(err)});
    };
}

fn mobileConfig() zilt.Config {
    return .{
        .commands = app.commands,
        .events = app.events,
        .assets = &app.assets,
        .security = app.security,
        .app_id = meta.app_id,
        .title = comptime std.fmt.comptimePrint("{s} — v{s}", .{ meta.app_name, meta.version }),
        .width = 390,
        .height = 844,
        // iOS 资产走 zilt://app（与 macOS 同一 scheme）；WKWebView 无本地端口
        .url = "zilt://app/index.html",
        // 单窗口：不启用多窗口/持久窗口状态（iOS 由系统恢复）
        .persist_window_state = false,
        // v0.10.3：与 Android Keystore 对等的 Keychain 加密 store
        .store_encrypted = true,
    };
}
