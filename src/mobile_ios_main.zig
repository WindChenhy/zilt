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
//! `DESIGN_v0.9-v0.10_mobile.md` §1.2）。

const std = @import("std");
const zilt = @import("zilt");
const app = @import("app_config");
const meta = @import("app_meta");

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
