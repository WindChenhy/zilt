//! v0.10.0：Android 后端（JNI + WebView + WebViewAssetLoader，单窗口首版）。
//!
//! 与 iOS/macOS 共用 IPC 约定（`DESIGN_v0.9-v0.10_mobile.md` §2.3/§2.4）：
//!   - 上行：Kotlin 注入 `window.ziltWebView`（WebMessageListener）或
//!     `window.ziltAndroid`（addJavascriptInterface）→ `nativePostMessage(json)`；
//!   - 下行：Zig 调 Kotlin `Bridge.evaluateJs` → UI 线程
//!     `webView.evaluateJavascript("window.__ziltDeliver(...)")`；
//!   - 资产：Kotlin 侧 WebViewAssetLoader 服务 `https://zilt.app/*`（无本地端口）；
//!   - runtime：注入 `window.webkit.messageHandlers.zilt` shim，复用同一份
//!     `ipc.runtime_js`（不新增 transport 分支）。
//!
//! 生命周期由 Java Activity 驱动（`run()` 只安装配置后立即返回，不阻塞）；
//! 所有 WebView/JNI 回调都经 Kotlin 投递到 UI 线程。

const std = @import("std");

const ipc = @import("../../ipc.zig");
const builtin_cmds = @import("../../builtin.zig");
const clipboard = @import("../../clipboard.zig");
const notification = @import("../../notification.zig");
const system_api = @import("../../system_api.zig");
const mobile_store = @import("../../mobile_store.zig");
const store_mod = @import("../../store.zig");
const Config = @import("../../config.zig").Config;
const jni = @import("jni.zig");

pub const platform_name = "android";

extern "c" fn __android_log_print(prio: c_int, tag: [*:0]const u8, fmt: [*:0]const u8, ...) c_int;

/// logcat 断言用（`adb logcat -s Zilt:I`）。std.debug.print 的 stderr 在
/// Android 上不进 logcat，必须走 liblog。
fn alog(comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(buf[0 .. buf.len - 1], fmt, args) catch return;
    buf[msg.len] = 0;
    _ = __android_log_print(4, "Zilt", "%s", @as([*:0]const u8, @ptrCast(&buf)));
}

// ---------------------------------------------------------------------------
// 平台钩子（run() 安装；JNI 导出函数经 api 转发到这里）
// ---------------------------------------------------------------------------
const StartFn = *const fn (
    env: ?*jni.Env,
    activity: jni.jobject,
    webview: jni.jobject,
    files_dir: []const u8,
    app_id: []const u8,
) anyerror![]u8;

var g_start: ?StartFn = null;
var g_post: ?*const fn (json: []const u8) void = null;
var g_page_finished: ?*const fn () void = null;
var g_pick_result: ?*const fn (json: []const u8) void = null;
var g_permission_result: ?*const fn (kind: []const u8, granted: bool) void = null;
var g_lifecycle: ?*const fn (event: []const u8) void = null;
var g_safe_area: ?*const fn (top: i32, right: i32, bottom: i32, left: i32) void = null;
var g_orientation: ?*const fn (orientation: []const u8) void = null;
var g_theme: ?*const fn (dark: bool) void = null;
var g_deeplink: ?*const fn (url: []const u8) void = null;
var g_back: ?*const fn () void = null;

pub fn run(comptime config: Config) !void {
    const B = Backend(config);
    B.install();
}

pub fn start(
    env: ?*jni.Env,
    activity: jni.jobject,
    webview: jni.jobject,
    files_dir: []const u8,
    app_id: []const u8,
) ![]u8 {
    const f = g_start orelse return error.AndroidNotInitialized;
    return f(env, activity, webview, files_dir, app_id);
}

pub fn postMessage(json: []const u8) void {
    if (g_post) |f| f(json);
}

pub fn onPageFinished() void {
    if (g_page_finished) |f| f();
}

pub fn onPickResult(json: []const u8) void {
    if (g_pick_result) |f| f(json);
}

pub fn onPermissionResult(kind: []const u8, granted: bool) void {
    if (g_permission_result) |f| f(kind, granted);
}

pub fn onLifecycle(event: []const u8) void {
    if (g_lifecycle) |f| f(event);
}

pub fn onSafeArea(top: i32, right: i32, bottom: i32, left: i32) void {
    if (g_safe_area) |f| f(top, right, bottom, left);
}

pub fn onOrientation(orientation: []const u8) void {
    if (g_orientation) |f| f(orientation);
}

pub fn onTheme(dark: bool) void {
    if (g_theme) |f| f(dark);
}

pub fn onDeepLink(url: []const u8) void {
    if (g_deeplink) |f| f(url);
}

pub fn onBack() void {
    if (g_back) |f| f();
}

// ---------------------------------------------------------------------------
// Backend
// ---------------------------------------------------------------------------

fn Backend(comptime config: Config) type {
    return struct {
        const Self = @This();

        var inst: Self = .{};

        alloc: std.mem.Allocator = std.heap.page_allocator,
        activity: ?jni.jobject = null,
        webview: ?jni.jobject = null,
        files_dir: []u8 = &.{},
        app_id: []u8 = &.{},
        store: ?mobile_store.Session = null,
        secrets: ?SecretStore = null,
        pending_deeplink: ?[]u8 = null,
        last_deeplink: ?[]u8 = null,
        last_deeplink_at: i64 = 0,
        page_loaded: bool = false,
        last_safe_area: [4]i32 = .{ 0, 0, 0, 0 },

        fn install() void {
            inst = .{ .alloc = std.heap.page_allocator };
            g_start = &startImpl;
            g_post = &postImpl;
            g_page_finished = &pageFinishedImpl;
            g_pick_result = &pickResultImpl;
            g_permission_result = &permissionResultImpl;
            g_lifecycle = &lifecycleImpl;
            g_safe_area = &safeAreaImpl;
            g_orientation = &orientationImpl;
            g_theme = &themeImpl;
            g_deeplink = &deeplinkImpl;
            g_back = &backImpl;
        }

        // ------------------------------------------------------------------
        // 启动（Kotlin 在 UI 线程调用；返回 document-start 注入脚本）
        // ------------------------------------------------------------------
        fn startImpl(
            env: ?*jni.Env,
            activity: jni.jobject,
            webview: jni.jobject,
            files_dir: []const u8,
            app_id: []const u8,
        ) ![]u8 {
            alog("[android] starting (app_id={s}, files={s})", .{ app_id, files_dir });

            // 释放 Activity 重建前的引用
            releaseRefs(env);
            inst.page_loaded = false;
            inst.activity = globalRef(env, activity);
            inst.webview = globalRef(env, webview);
            inst.files_dir = try inst.alloc.dupe(u8, files_dir);
            inst.app_id = try inst.alloc.dupe(u8, app_id);

            // Bridge 类全局引用必须在 UI 线程建立（native 线程 FindClass 走
            // bootstrap classloader，找不到应用类）。
            const e = env orelse return error.JniEnvMissing;
            const find_class = e.*.FindClass orelse return error.JniFindClassMissing;
            const bridge = find_class(env, "zilt/mobile/Bridge") orelse return error.BridgeClassMissing;
            jni.setBridgeClass(env, bridge);
            if (e.*.DeleteLocalRef) |del| del(env, bridge);

            if (config.store_encrypted) {
                inst.secrets = SecretStore.init(inst.alloc, files_dir) catch |err| blk: {
                    alog("[android] keystore init failed: {s} -> plaintext fallback", .{@errorName(err)});
                    break :blk null;
                };
            }
            const secret_ops: ?mobile_store.SecretOps = if (inst.secrets) |*s| s.ops() else null;
            inst.store = mobile_store.Session.init(inst.alloc, files_dir, fileOps(), secret_ops) catch |err| blk: {
                alog("[android] store init failed: {s}", .{@errorName(err)});
                break :blk null;
            };
            if (inst.store != null) {
                alog("[android] store ready (encrypted={s})", .{if (secret_ops != null) "true" else "false"});
            }

            return bootJs();
        }

        fn releaseRefs(env: ?*jni.Env) void {
            if (env) |e| {
                if (e.*.DeleteGlobalRef) |del| {
                    if (inst.activity) |a| del(env, a);
                    if (inst.webview) |w| del(env, w);
                }
            }
            inst.activity = null;
            inst.webview = null;
            if (inst.store) |*s| s.deinit();
            inst.store = null;
            if (inst.secrets) |*s| s.deinit();
            inst.secrets = null;
            if (inst.files_dir.len > 0) inst.alloc.free(inst.files_dir);
            if (inst.app_id.len > 0) inst.alloc.free(inst.app_id);
            inst.files_dir = &.{};
            inst.app_id = &.{};
        }

        fn globalRef(env: ?*jni.Env, obj: jni.jobject) ?jni.jobject {
            const e = env orelse return null;
            const f = e.*.NewGlobalRef orelse return null;
            return f(env, obj);
        }

        /// Android 传输 shim + 同一份 runtime.js + 应用 init_scripts。
        fn bootJs() ![]u8 {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            errdefer out.deinit(inst.alloc);
            try out.appendSlice(inst.alloc,
                \\(function () {
                \\  var send = null;
                \\  if (window.ziltWebView && typeof window.ziltWebView.postMessage === 'function') {
                \\    send = function (m) { window.ziltWebView.postMessage(typeof m === 'string' ? m : JSON.stringify(m)); };
                \\  } else if (window.ziltAndroid && typeof window.ziltAndroid.postMessage === 'function') {
                \\    send = function (m) { window.ziltAndroid.postMessage(typeof m === 'string' ? m : JSON.stringify(m)); };
                \\  }
                \\  window.webkit = window.webkit || {};
                \\  window.webkit.messageHandlers = window.webkit.messageHandlers || {};
                \\  window.webkit.messageHandlers.zilt = {
                \\    postMessage: function (m) {
                \\      if (!send) throw new Error('zilt: no IPC transport available');
                \\      send(m);
                \\    }
                \\  };
                \\  window.__ziltSafeArea = window.__ziltSafeArea || { top: 0, right: 0, bottom: 0, left: 0 };
                \\})();
                \\
            );
            try out.appendSlice(inst.alloc, ipc.runtime_js);
            for (config.init_scripts) |script| {
                try out.append(inst.alloc, '\n');
                try out.appendSlice(inst.alloc, script);
            }
            return out.toOwnedSlice(inst.alloc);
        }

        // ------------------------------------------------------------------
        // IPC 上行
        // ------------------------------------------------------------------
        fn postImpl(raw: []const u8) void {
            const json = inst.alloc.dupe(u8, raw) catch return;
            defer inst.alloc.free(json);
            handleRaw(json);
        }

        fn handleRaw(raw: []const u8) void {
            var decoded = ipc.decode(inst.alloc, raw) catch |err| {
                alog("[android] ipc decode failed: {s}", .{@errorName(err)});
                return;
            };
            defer decoded.deinit();
            switch (decoded.msg) {
                .invoke => |inv| {
                    alog("[android] ipc invoke {s} id={d}", .{ inv.method, inv.id });
                    var arena = std.heap.ArenaAllocator.init(inst.alloc);
                    defer arena.deinit();
                    const ctx = context(arena.allocator());
                    const result: []const u8 = blk: {
                        if (builtin_cmds.dispatch(ctx, inv.method, inv.args_json)) |maybe| {
                            if (maybe) |json| break :blk json;
                        } else |err| {
                            alog("[android] builtin {s} failed: {s}", .{ inv.method, @errorName(err) });
                            reject(inv.id, @errorName(err));
                            return;
                        }
                        break :blk ipc.dispatch(config.commands, ctx, inv.method, inv.args_json) catch |err| {
                            alog("[android] invoke {s} failed: {s}", .{ inv.method, @errorName(err) });
                            reject(inv.id, @errorName(err));
                            return;
                        };
                    };
                    const resp = ipc.encodeResolve(inst.alloc, inv.id, result) catch return;
                    defer inst.alloc.free(resp);
                    deliver(resp);
                },
                .event => |ev| {
                    if (std.mem.eql(u8, ev.name, "__zilt.androidProbe")) {
                        onProbe(ev.payload_json);
                        return;
                    }
                    var arena = std.heap.ArenaAllocator.init(inst.alloc);
                    defer arena.deinit();
                    _ = ipc.dispatchEvent(config.events, context(arena.allocator()), ev.name, ev.payload_json);
                },
                .ignore => {},
            }
        }

        fn context(alloc: std.mem.Allocator) ipc.Context {
            return .{
                .allocator = alloc,
                .msg_allocator = inst.alloc,
                .backend = @ptrCast(&inst),
                .window_id = 1,
                .emit_fn = emitEntry,
                .quit_fn = quitEntry,
                .clipboard_read_data_fn = clipReadData,
                .clipboard_write_data_fn = clipWriteData,
                .system_fn = systemEntry,
                .mobile_fn = mobileEntry,
                .notification_show_fn = notifShow,
            };
        }

        fn emitEntry(_: *anyopaque, _: u32, message_json: []const u8) void {
            deliver(message_json);
        }

        fn quitEntry(_: *anyopaque, code: u8) void {
            alog("[android] quit requested code={d}", .{code});
            if (jni.acquire()) |g| {
                defer g.deinit();
                _ = jni.callStaticVoid(g.env, "finishActivity", "()V", null);
            }
        }

        fn reject(id: u64, name: []const u8) void {
            const resp = ipc.encodeReject(inst.alloc, id, name) catch return;
            defer inst.alloc.free(resp);
            deliver(resp);
        }

        fn deliver(json: []const u8) void {
            var g = jni.acquire() orelse return;
            defer g.deinit();
            // 页面 runtime 尚未注入时静默丢弃（否则 logcat 刷 Uncaught TypeError）；
            // 注入后的消息（含 IPC resolve）正常投递。
            const script = std.fmt.allocPrint(
                inst.alloc,
                "if (typeof window.__ziltDeliver === 'function') window.__ziltDeliver({s})",
                .{json},
            ) catch return;
            defer inst.alloc.free(script);
            _ = jni.callWithString(g.env, "evaluateJs", "(Ljava/lang/String;)V", script, false);
        }

        fn emitEvent(name: []const u8, payload: []const u8) void {
            const ev = ipc.encodeEvent(inst.alloc, name, payload) catch return;
            defer inst.alloc.free(ev);
            deliver(ev);
        }

        fn evalJs(script: []const u8) void {
            var g = jni.acquire() orelse return;
            defer g.deinit();
            _ = jni.callWithString(g.env, "evaluateJs", "(Ljava/lang/String;)V", script, false);
        }

        // ------------------------------------------------------------------
        // 页面完成 / 探针
        // ------------------------------------------------------------------
        fn pageFinishedImpl() void {
            inst.page_loaded = true;
            alog("[android] page loaded", .{});
            // 初始安全区（insets 回调可能早于 runtime 注入）
            const sa = inst.last_safe_area;
            const sa_js = std.fmt.allocPrint(
                inst.alloc,
                "window.__ziltSafeArea={{\"top\":{d},\"right\":{d},\"bottom\":{d},\"left\":{d}}}",
                .{ sa[0], sa[1], sa[2], sa[3] },
            ) catch null;
            if (sa_js) |js| {
                defer inst.alloc.free(js);
                evalJs(js);
            }
            // 冷启动深链在页面就绪后补发
            if (inst.pending_deeplink) |url| {
                defer {
                    inst.alloc.free(url);
                    inst.pending_deeplink = null;
                }
                const payload = std.fmt.allocPrint(inst.alloc, "{{\"url\":{f}}}", .{std.json.fmt(url, .{})}) catch null;
                if (payload) |p| {
                    defer inst.alloc.free(p);
                    emitEvent("deepLink", p);
                }
            }
            var g = jni.acquire() orelse return;
            defer g.deinit();
            _ = jni.callWithString(g.env, "evaluateJs", "(Ljava/lang/String;)V", probe_js, false);
        }

        fn onProbe(payload: []const u8) void {
            alog("[android] probe payload {s}", .{payload});
            const greet = jsonField(payload, "greet");
            alog("[android] ipc roundtrip greet={s}", .{boolStr(std.mem.indexOf(u8, greet, "Hello, android!") != null or std.mem.indexOf(u8, payload, "Hello, android!") != null)});
            alog("[android] dom title={s} href={s}", .{
                jsonField(payload, "title"), jsonField(payload, "href"),
            });
            alog("[android] store ok={s}", .{jsonField(payload, "storeOk")});
            alog("[android] clipboard={s}", .{jsonField(payload, "clip")});
            alog("[android] sysinfo {s} {s}", .{
                jsonField(payload, "osName"), jsonField(payload, "osVersion"),
            });
            alog("[android] battery level={s} state={s} network={s}", .{
                jsonField(payload, "batteryLevel"),
                jsonField(payload, "batteryState"),
                jsonField(payload, "network"),
            });
            alog("[android] safe area top={s} bottom={s}", .{
                jsonField(payload, "safeTop"), jsonField(payload, "safeBottom"),
            });
            alog("[android] orientation {s}", .{jsonField(payload, "orientation")});
            alog("[android] theme dark={s}", .{jsonField(payload, "dark")});
            alog("[android] hapticOk={s} notifOk={s}", .{
                jsonField(payload, "hapticOk"), jsonField(payload, "notifOk"),
            });
        }

        // ------------------------------------------------------------------
        // 生命周期 / UI 事件
        // ------------------------------------------------------------------
        fn lifecycleImpl(event: []const u8) void {
            alog("[android] lifecycle {s}", .{event});
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"state\":{f},\"event\":{f}}}", .{
                std.json.fmt(event, .{}), std.json.fmt(event, .{}),
            }) catch return;
            defer inst.alloc.free(payload);
            emitEvent("mobileLifecycle", payload);
        }

        fn safeAreaImpl(top: i32, right: i32, bottom: i32, left: i32) void {
            inst.last_safe_area = .{ top, right, bottom, left };
            alog("[android] safe area top={d} bottom={d} left={d} right={d}", .{ top, bottom, left, right });
            const payload = std.fmt.allocPrint(
                inst.alloc,
                "{{\"top\":{d},\"right\":{d},\"bottom\":{d},\"left\":{d}}}",
                .{ top, right, bottom, left },
            ) catch return;
            defer inst.alloc.free(payload);
            const js = std.fmt.allocPrint(inst.alloc, "window.__ziltSafeArea={s}", .{payload}) catch null;
            if (js) |script| {
                defer inst.alloc.free(script);
                evalJs(script);
            }
            emitEvent("safeAreaChanged", payload);
        }

        fn orientationImpl(orientation: []const u8) void {
            alog("[android] orientation {s}", .{orientation});
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"orientation\":{f}}}", .{
                std.json.fmt(orientation, .{}),
            }) catch return;
            defer inst.alloc.free(payload);
            emitEvent("orientationChanged", payload);
        }

        fn themeImpl(dark: bool) void {
            alog("[android] theme dark={s}", .{boolStr(dark)});
            emitEvent("themeChanged", if (dark) "{\"appearance\":\"dark\"}" else "{\"appearance\":\"light\"}");
        }

        fn deeplinkImpl(url: []const u8) void {
            // singleTask 下 onCreate/onNewIntent 可能对同一 intent 各触发一次；短窗去重
            const now = std.Io.Timestamp.now(androidGlobalIo(), .real).toMilliseconds();
            if (inst.last_deeplink) |prev| {
                if (std.mem.eql(u8, prev, url) and now - inst.last_deeplink_at < 1000) return;
                inst.alloc.free(prev);
                inst.last_deeplink = null;
            }
            inst.last_deeplink = inst.alloc.dupe(u8, url) catch null;
            inst.last_deeplink_at = now;
            alog("[android] deeplink {s}", .{url});
            if (!inst.page_loaded) {
                if (inst.pending_deeplink) |old| inst.alloc.free(old);
                inst.pending_deeplink = inst.alloc.dupe(u8, url) catch null;
                return;
            }
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"url\":{f}}}", .{std.json.fmt(url, .{})}) catch return;
            defer inst.alloc.free(payload);
            emitEvent("deepLink", payload);
        }

        fn backImpl() void {
            alog("[android] back pressed", .{});
        }

        fn permissionResultImpl(kind: []const u8, granted: bool) void {
            alog("[android] permission {s} granted={s}", .{ kind, boolStr(granted) });
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"kind\":{f},\"granted\":{s}}}", .{
                std.json.fmt(kind, .{}), boolStr(granted),
            }) catch return;
            defer inst.alloc.free(payload);
            emitEvent("mobilePermission", payload);
        }

        // ------------------------------------------------------------------
        // v0.10.3：picker（Kotlin ActivityResult / SAF 异步回传）
        // ------------------------------------------------------------------
        fn pickResultImpl(json: []const u8) void {
            alog("[android] pick result {s}", .{json});
            emitEvent("mobilePick", json);
        }

        // ------------------------------------------------------------------
        // v0.10.3：移动端动作
        // ------------------------------------------------------------------
        const MobileArgs = struct {
            action: []const u8 = "",
            text: []const u8 = "",
            url: []const u8 = "",
            title: []const u8 = "",
            kind: []const u8 = "",
            request_id: []const u8 = "",
            multiple: bool = false,
            mime_types: []const []const u8 = &.{},
        };

        fn mobileEntry(_: *anyopaque, _: u32, alloc: std.mem.Allocator, action: []const u8, args_json: []const u8) anyerror![]u8 {
            const parsed = std.json.parseFromSlice(MobileArgs, alloc, args_json, .{ .ignore_unknown_fields = true }) catch
                return error.InvalidArgs;
            defer parsed.deinit();
            const a = parsed.value;
            if (std.mem.eql(u8, action, "share")) return share(alloc, a.text, a.url, a.title);
            if (std.mem.eql(u8, action, "haptic")) return haptic(alloc, a.kind);
            if (std.mem.eql(u8, action, "pick")) return pick(alloc, a);
            if (std.mem.eql(u8, action, "permissionStatus")) return permissionStatus(alloc, a.kind);
            if (std.mem.eql(u8, action, "requestPermission")) return requestPermission(alloc, a.kind);
            return error.UnknownMobileAction;
        }

        fn share(alloc: std.mem.Allocator, text: []const u8, url: []const u8, title: []const u8) ![]u8 {
            if (text.len == 0 and url.len == 0) return error.EmptySharePayload;
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const t = jni.newString(g.env, text) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, t);
            const u = jni.newString(g.env, url) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, u);
            const ti = jni.newString(g.env, title) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, ti);
            var args = [_]jni.jvalue{ .{ .l = t }, .{ .l = u }, .{ .l = ti } };
            _ = jni.callStaticVoid(g.env, "share", "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)V", &args);
            alog("[android] share ok=true", .{});
            return alloc.dupe(u8, "{\"ok\":true}");
        }

        fn haptic(alloc: std.mem.Allocator, style: []const u8) ![]u8 {
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const k = jni.newString(g.env, style) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, k);
            var args = [_]jni.jvalue{.{ .l = k }};
            _ = jni.callStaticVoid(g.env, "haptic", "(Ljava/lang/String;)V", &args);
            alog("[android] haptic ok=true style={s}", .{style});
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"style\":{f}}}", .{std.json.fmt(style, .{})});
        }

        fn pick(alloc: std.mem.Allocator, a: MobileArgs) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const rid = jni.newString(g.env, a.request_id) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rid);
            const kind = jni.newString(g.env, if (a.kind.len == 0) "document" else a.kind) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, kind);
            var args = [_]jni.jvalue{
                .{ .l = rid },
                .{ .l = kind },
                .{ .z = if (a.multiple) 1 else 0 },
            };
            _ = jni.callStaticVoid(g.env, "presentPicker", "(Ljava/lang/String;Ljava/lang/String;Z)V", &args);
            alog("[android] pick presented kind={s} multiple={s} id={s}", .{
                a.kind, boolStr(a.multiple), a.request_id,
            });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn permissionStatus(alloc: std.mem.Allocator, kind: []const u8) ![]u8 {
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const k = jni.newString(g.env, kind) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, k);
            var args = [_]jni.jvalue{.{ .l = k }};
            const out = jni.callStaticObject(g.env, "permissionStatus", "(Ljava/lang/String;)Ljava/lang/String;", &args) orelse
                return alloc.dupe(u8, "\"denied\"");
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
            const status = jni.stringToUtf8(g.env, alloc, out) orelse return alloc.dupe(u8, "\"denied\"");
            defer alloc.free(status);
            return std.json.Stringify.valueAlloc(alloc, status, .{});
        }

        fn requestPermission(alloc: std.mem.Allocator, kind: []const u8) ![]u8 {
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            _ = jni.callWithString(g.env, "requestPermission", "(Ljava/lang/String;)V", kind, false);
            return alloc.dupe(u8, "{\"ok\":true,\"pending\":true}");
        }

        // ------------------------------------------------------------------
        // 系统集成：剪贴板 / 通知 / 设备信息 / store
        // ------------------------------------------------------------------
        fn clipReadData(_: *anyopaque, _: u32, alloc: std.mem.Allocator, format: clipboard.Format) anyerror!?clipboard.Data {
            if (format != .text) return null;
            var g = jni.acquire() orelse return error.ClipboardNotAvailable;
            defer g.deinit();
            const out = jni.callStaticObject(g.env, "clipboardRead", "()Ljava/lang/String;", null) orelse return null;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
            const text = jni.stringToUtf8(g.env, alloc, out) orelse return null;
            return clipboard.Data{ .text = text };
        }

        fn clipWriteData(_: *anyopaque, _: u32, data: clipboard.Data) anyerror!void {
            switch (data) {
                .text => |t| {
                    var g = jni.acquire() orelse return error.ClipboardNotAvailable;
                    defer g.deinit();
                    _ = jni.callWithString(g.env, "clipboardWrite", "(Ljava/lang/String;)V", t, false);
                },
                else => return error.ClipboardWriteFailed,
            }
        }

        fn notifShow(_: *anyopaque, _: u32, options: notification.Options) anyerror!void {
            var g = jni.acquire() orelse return error.NotificationNotAvailable;
            defer g.deinit();
            const t = jni.newString(g.env, options.title) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, t);
            const b = jni.newString(g.env, options.body) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, b);
            var args = [_]jni.jvalue{ .{ .l = t }, .{ .l = b } };
            _ = jni.callStaticVoid(g.env, "notify", "(Ljava/lang/String;Ljava/lang/String;)V", &args);
            alog("[android] notification requested title={s}", .{options.title});
        }

        fn systemEntry(_: *anyopaque, _: u32, alloc: std.mem.Allocator, req: system_api.Request) anyerror!system_api.Result {
            switch (req) {
                .info => |kind| {
                    const name = switch (kind) {
                        .os => "os",
                        .monitors => "monitors",
                        .gpu => "gpu",
                        .all => "all",
                    };
                    return .{ .json = try systemInfo(alloc, name) };
                },
                .store => |op| {
                    const session = if (inst.store) |*s| s else return error.StoreNotAvailable;
                    return session.handle(op, alloc);
                },
                else => return error.SystemNotAvailable,
            }
        }

        /// Kotlin `Bridge.systemInfoJson(kind)` 返回 JSON（含 battery/network/permissions）。
        fn systemInfo(alloc: std.mem.Allocator, kind: []const u8) ![]u8 {
            var g = jni.acquire() orelse return error.SystemNotAvailable;
            defer g.deinit();
            const k = jni.newString(g.env, kind) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, k);
            var args = [_]jni.jvalue{.{ .l = k }};
            const out = jni.callStaticObject(g.env, "systemInfoJson", "(Ljava/lang/String;)Ljava/lang/String;", &args) orelse {
                alog("[android] systemInfoJson failed kind={s}", .{kind});
                return error.SystemNotAvailable;
            };
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
            return jni.stringToUtf8(g.env, alloc, out) orelse error.SystemNotAvailable;
        }

        // ------------------------------------------------------------------
        // 文件 IO（绝对路径；Android app files 目录）
        // ------------------------------------------------------------------
        fn fileOps() mobile_store.FileOps {
            return .{
                .ctx = &inst,
                .read_fn = readFile,
                .write_fn = writeFile,
                .mkdir_fn = mkdirPath,
            };
        }

        fn readFile(_: *anyopaque, alloc: std.mem.Allocator, path: []const u8) ?[]u8 {
            const io = androidGlobalIo();
            const file = std.Io.Dir.openFileAbsolute(io, path, .{}) catch return null;
            defer file.close(io);
            var buf: [4096]u8 = undefined;
            var reader = file.reader(io, &buf);
            return reader.interface.allocRemaining(alloc, .limited(16 << 20)) catch null;
        }

        fn writeFile(_: *anyopaque, path: []const u8, data: []const u8) bool {
            const io = androidGlobalIo();
            const file = std.Io.Dir.createFileAbsolute(io, path, .{
                .truncate = true,
                .permissions = .default_file,
            }) catch return false;
            defer file.close(io);
            file.writeStreamingAll(io, data) catch return false;
            return true;
        }

        fn mkdirPath(_: *anyopaque, path: []const u8) void {
            const io = androidGlobalIo();
            var i: usize = 1;
            while (i <= path.len) : (i += 1) {
                if (i != path.len and path[i] != '/') continue;
                std.Io.Dir.createDirAbsolute(io, path[0..i], .default_dir) catch {};
            }
        }
    };
}

// ---------------------------------------------------------------------------
// v0.10.3：Android Keystore 加密的 secret 存储（secrets.json 只含密文）
// ---------------------------------------------------------------------------
const SecretStore = struct {
    alloc: std.mem.Allocator,
    root: []u8,
    path: []u8,
    secrets: store_mod.Store,

    fn init(alloc: std.mem.Allocator, root: []const u8) !SecretStore {
        const root_copy = try alloc.dupe(u8, root);
        errdefer alloc.free(root_copy);
        const path = try std.fmt.allocPrint(alloc, "{s}/secrets.json", .{root});
        errdefer alloc.free(path);
        var self = SecretStore{
            .alloc = alloc,
            .root = root_copy,
            .path = path,
            .secrets = store_mod.Store.init(alloc),
        };
        if (BackendRead(path, alloc)) |bytes| {
            defer alloc.free(bytes);
            self.secrets.fromJson(bytes) catch {};
        }
        return self;
    }

    fn deinit(self: *SecretStore) void {
        self.secrets.deinit();
        self.alloc.free(self.root);
        self.alloc.free(self.path);
        self.* = undefined;
    }

    fn ops(self: *SecretStore) mobile_store.SecretOps {
        return .{ .ctx = self, .get_fn = get, .set_fn = set, .delete_fn = delete };
    }

    fn get(ctx: *anyopaque, alloc: std.mem.Allocator, key: []const u8) ?[]u8 {
        const self: *SecretStore = @ptrCast(@alignCast(ctx));
        const encoded = self.secrets.get(key) orelse return null;
        var g = jni.acquire() orelse return null;
        defer g.deinit();
        const s = jni.newString(g.env, encoded) orelse return null;
        defer if (g.env.*.DeleteLocalRef) |del| del(g.env, s);
        var args = [_]jni.jvalue{.{ .l = s }};
        const out = jni.callStaticObject(g.env, "decrypt", "(Ljava/lang/String;)Ljava/lang/String;", &args) orelse return null;
        defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
        return jni.stringToUtf8(g.env, alloc, out);
    }

    fn set(ctx: *anyopaque, key: []const u8, value: []const u8) anyerror!void {
        const self: *SecretStore = @ptrCast(@alignCast(ctx));
        var g = jni.acquire() orelse return error.KeyringUnavailable;
        defer g.deinit();
        const s = jni.newString(g.env, value) orelse return error.JniStringFailed;
        defer if (g.env.*.DeleteLocalRef) |del| del(g.env, s);
        var args = [_]jni.jvalue{.{ .l = s }};
        const out = jni.callStaticObject(g.env, "encrypt", "(Ljava/lang/String;)Ljava/lang/String;", &args) orelse {
            alog("[android] keystore encrypt failed", .{});
            return error.KeyringUnavailable;
        };
        defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
        const encoded = jni.stringToUtf8(g.env, self.alloc, out) orelse return error.KeyringUnavailable;
        defer self.alloc.free(encoded);
        try self.secrets.set(key, encoded);
        self.persist();
        alog("[android] keystore store ok", .{});
    }

    fn delete(ctx: *anyopaque, key: []const u8) bool {
        const self: *SecretStore = @ptrCast(@alignCast(ctx));
        const removed = self.secrets.remove(key);
        if (removed) self.persist();
        return removed;
    }

    fn persist(self: *SecretStore) void {
        const json = self.secrets.toJson(self.alloc) catch return;
        defer self.alloc.free(json);
        _ = BackendWrite(self.path, json);
    }
};

/// SecretStore 在泛型 Backend 之外，复用同一套绝对路径 IO。
fn BackendRead(path: []const u8, alloc: std.mem.Allocator) ?[]u8 {
    const file = std.Io.Dir.openFileAbsolute(androidGlobalIo(), path, .{}) catch return null;
    defer file.close(androidGlobalIo());
    var buf: [4096]u8 = undefined;
    var reader = file.reader(androidGlobalIo(), &buf);
    return reader.interface.allocRemaining(alloc, .limited(16 << 20)) catch null;
}

fn BackendWrite(path: []const u8, data: []const u8) bool {
    const file = std.Io.Dir.createFileAbsolute(androidGlobalIo(), path, .{
        .truncate = true,
        .permissions = .default_file,
    }) catch return false;
    defer file.close(androidGlobalIo());
    file.writeStreamingAll(androidGlobalIo(), data) catch return false;
    return true;
}

var g_global_threaded: std.Io.Threaded = undefined;
var g_global_io_ready = false;

fn androidGlobalIo() std.Io {
    if (!g_global_io_ready) {
        g_global_threaded = .init(std.heap.page_allocator, .{});
        g_global_io_ready = true;
    }
    return g_global_threaded.io();
}

// ---------------------------------------------------------------------------
// 探针（v0.10.1/0.10.3）——与 iOS 同构，只在页面加载完成后注入
// ---------------------------------------------------------------------------
const probe_js =
    \\(async () => {
    \\  let greet = null, err = null, clip = null, info = null, storeOk = false;
    \\  let hapticOk = false, notifOk = false;
    \\  try { greet = await window.zilt.invoke("greet", { name: "android" }); }
    \\  catch (e) { err = String(e); }
    \\  try {
    \\    await window.zilt.store.set("zilt-smoke", "android-store");
    \\    storeOk = (await window.zilt.store.get("zilt-smoke")) === "android-store";
    \\    await window.zilt.store.remove("zilt-smoke");
    \\  } catch (e) { storeOk = false; }
    \\  try {
    \\    await window.zilt.clipboard.writeText("zilt-android");
    \\    clip = await window.zilt.clipboard.read("text");
    \\  } catch (e) { clip = "ERR:" + String(e); }
    \\  try { info = await window.zilt.system.info("os"); } catch (e) { info = null; }
    \\  try { hapticOk = (await window.zilt.mobile.haptic("medium")).ok === true; } catch (e) {}
    \\  try { await window.zilt.notification.show({ title: "Zilt Android", body: "hello" }); notifOk = true; } catch (e) {}
    \\  const sa = window.__ziltSafeArea || {};
    \\  window.webkit.messageHandlers.zilt.postMessage({zilt:1,kind:"event",
    \\    name:"__zilt.androidProbe",
    \\    payload:{hasZilt: typeof window.zilt !== "undefined",
    \\             greet: greet && greet.message || null, err: err,
    \\             title: document.title, href: location.href, clip: clip,
    \\             storeOk: storeOk,
    \\             osName: info && info.name || null, osVersion: info && info.version || null,
    \\             batteryLevel: info && info.battery && info.battery.level,
    \\             batteryState: info && info.battery && info.battery.state,
    \\             network: info && info.network || null,
    \\             cameraPerm: info && info.permissions && info.permissions.camera,
    \\             micPerm: info && info.permissions && info.permissions.microphone,
    \\             orientation: (window.screen && screen.orientation && screen.orientation.type) || null,
    \\             dark: !!(window.matchMedia && matchMedia("(prefers-color-scheme: dark)").matches),
    \\             safeTop: sa.top, safeBottom: sa.bottom,
    \\             hapticOk: hapticOk, notifOk: notifOk}});
    \\})();
;

// ---------------------------------------------------------------------------
// 小工具
// ---------------------------------------------------------------------------
fn boolStr(v: bool) []const u8 {
    return if (v) "true" else "false";
}

/// 从扁平 JSON 文本里取字段的原始值（字符串去引号；数字/true/false 原样）。
fn jsonField(json: []const u8, key: []const u8) []const u8 {
    var needle_buf: [64]u8 = undefined;
    const needle = std.fmt.bufPrint(&needle_buf, "\"{s}\":", .{key}) catch return "";
    const at = std.mem.indexOf(u8, json, needle) orelse return "";
    const begin = at + needle.len;
    if (begin >= json.len) return "";
    if (json[begin] == '"') {
        var i = begin + 1;
        const from = i;
        while (i < json.len) : (i += 1) {
            if (json[i] == '\\') {
                i += 1;
                continue;
            }
            if (json[i] == '"') return json[from..i];
        }
        return "";
    }
    var i = begin;
    while (i < json.len and json[i] != ',' and json[i] != '}' and json[i] != ' ') : (i += 1) {}
    return json[begin..i];
}
