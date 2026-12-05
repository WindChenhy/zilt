//! v0.9.0：iOS 后端（UIKit + WKWebView，单窗口首版）。
//!
//! 与 macOS 共用传输约定（`DESIGN_v0.9-v0.10_mobile.md` §2.2）：
//!   - 上行：`window.webkit.messageHandlers.zilt.postMessage({...})`
//!   - 下行：`window.__ziltDeliver({...})`（`ipc.runtime_js` 原样注入，不改 runtime）
//!   - 资产：`zilt://app/*`（WKURLSchemeHandler，无本地端口）
//!
//! 首版边界（能力矩阵见 `interface.zig::ios_capabilities`）：只支持首窗口；
//! 多窗口/托盘/菜单/全局快捷键/任务栏 → NotSupported / no-op；插件、headless/MCP/
//! server、更新器不在 iOS 上启用。WebKit 回调都在主线程到达，不需要跨线程队列。
//!
//! 入口：Xcode 侧 `main.swift` 调用本库导出的 `zilt_ios_start()`（见
//! `src/mobile_ios_main.zig`，那里持有应用 `Config`）。

const std = @import("std");
const builtin = @import("builtin");

const log = @import("../../log.zig");
const ipc = @import("../../ipc.zig");
const asset_routes = @import("../../asset_routes.zig");
const inflate = @import("../../inflate.zig");
const builtin_cmds = @import("../../builtin.zig");
const clipboard = @import("../../clipboard.zig");
const system_api = @import("../../system_api.zig");
const notification = @import("../../notification.zig");
const mobile_store = @import("../../mobile_store.zig");
const store_mod = @import("../../store.zig");
const Config = @import("../../config.zig").Config;
const objc = @import("../macos/objc.zig");
const keychain = @import("keychain.zig");

pub const platform_name = "ios";

const scheme = "zilt";
const scheme_host = "app";
const entry_path = "/index.html";

extern "c" fn UIApplicationMain(argc: c_int, argv: [*]?[*:0]u8, principal: ?Id, delegate: ?Id) c_int;

/// v0.9.1 冒烟探针：页面加载完成后注入，验证「runtime 注入 + JS→Zig→JS 往返」。
/// 与 macOS 的 `__zilt.macosProbe` 同构（只是 event 名和 greet 参数换成 ios）。
const probe_js =
    \\(async () => {
    \\  let greet = null, err = null, clip = null, info = null, storeOk = false;
    \\  try { greet = await window.zilt.invoke("greet", { name: "ios" }); }
    \\  catch (e) { err = String(e); }
    \\  try {
    \\    await window.zilt.invoke("__zilt.clipboard", { action: "write", format: "text", text: "zilt-ios" });
    \\    const r = await window.zilt.invoke("__zilt.clipboard", { action: "read", format: "text" });
    \\    clip = r === null ? "null" : (typeof r === "string" ? r : (r && (r.text || r.value)) || "empty");
    \\  } catch (e) { clip = "ERR:" + String(e); }
    \\  try {
    \\    await window.zilt.store.set("zilt-smoke", "ios-store");
    \\    storeOk = (await window.zilt.store.get("zilt-smoke")) === "ios-store";
    \\    await window.zilt.store.remove("zilt-smoke");
    \\  } catch (e) { storeOk = false; }
    \\  try { info = await window.zilt.invoke("__zilt.system", { action: "info", kind: "os" }); }
    \\  catch (e) { info = null; }
    \\  let share = null, haptic = null, notif = null;
    \\  try { share = await window.zilt.invoke("__zilt.mobile", { action: "share", text: "zilt share", url: "https://zilt.app", title: "Zilt" }); }
    \\  catch (e) { share = "ERR:" + String(e); }
    \\  try { haptic = await window.zilt.invoke("__zilt.mobile", { action: "haptic", kind: "medium" }); }
    \\  catch (e) { haptic = "ERR:" + String(e); }
    \\  try { notif = await window.zilt.invoke("__zilt.notification", { action: "show", title: "Zilt iOS", body: "hello" }); }
    \\  catch (e) { notif = "ERR:" + String(e); }
    \\  window.webkit.messageHandlers.zilt.postMessage({zilt:1,kind:"event",
    \\    name:"__zilt.iosProbe",
    \\    payload:{hasZilt: typeof window.zilt !== "undefined", greet: greet && greet.message || null,
    \\             err: err, title: document.title, href: location.href, clip: clip, storeOk: storeOk,
    \\             osName: info && info.name || null, osVersion: info && info.version || null,
    \\             batteryLevel: info && info.battery && info.battery.level,
    \\             batteryState: info && info.battery && info.battery.state,
    \\             cameraPerm: info && info.permissions && info.permissions.camera,
    \\             micPerm: info && info.permissions && info.permissions.microphone,
    \\             orientation: (window.screen && screen.orientation && screen.orientation.type) || null,
    \\             dark: !!(window.matchMedia && matchMedia("(prefers-color-scheme: dark)").matches),
    \\             safeTop: (window.__ziltSafeArea || {}).top,
    \\             safeBottom: (window.__ziltSafeArea || {}).bottom,
    \\             shareOk: share && share.ok === true, hapticOk: haptic && haptic.ok === true,
    \\             notifOk: notif !== null && String(notif) !== "null"}});
    \\})();
;
/// 统一日志：`log show --predicate 'processImagePath CONTAINS "ZiltApp"'` 能抓到。
/// `std.debug.print` 的 stderr 在模拟器上不进 unified log（CI 实证：只有 WebKit 的
/// os_log 行），所以关键链路线走 NSLog。
extern "c" fn NSLog(format: Id, ...) void;
extern "c" fn NSHomeDirectory() Id;
extern "c" fn UIImageJPEGRepresentation(image: Id, quality: f32) ?Id;

pub fn run(comptime config: Config) !void {
    const App = Backend(config);
    return App.main();
}

fn Backend(comptime config: Config) type {
    return struct {
        const Self = @This();

        var inst: Self = .{};

        alloc: std.mem.Allocator = std.heap.page_allocator,
        window: ?Id = null,
        webview: ?Id = null,
        root_vc: ?Id = null,
        /// v0.9.4：冷启动深链（didFinishLaunching options 里的 URL），页加载后补发事件
        pending_deeplink: ?[]u8 = null,
        navigated: bool = false,
        ipc_ok: bool = false,
        assets: std.StringHashMapUnmanaged([]u8) = .empty,
        // v0.10.3：Keychain 加密 store（与 Android Keystore 同一语义）
        store: ?mobile_store.Session = null,
        // v0.10.3：文档/照片选择（异步 delegate）
        doc_picker_delegate: ?Id = null,
        image_picker_delegate: ?Id = null,
        pending_pick_id: ?[]u8 = null,
        pick_seq: u32 = 0,

        fn main() !void {
            inst = .{ .alloc = std.heap.page_allocator };
            registerClasses();
            initStorage();
            ilog("[ios] starting (app_id={s}, assets={d})", .{ config.app_id, config.assets.len });
            var argv: [2]?[*:0]u8 = .{ @constCast("zilt"), null };
            _ = UIApplicationMain(1, @ptrCast(&argv), null, objc.nsStringZ("ZiltAppDelegate"));
            return error.IosRunLoopExited;
        }

        // ------------------------------------------------------------------
        // 运行时类（ObjC 运行时建类：不引入 ObjC 源文件/xcodeproj）
        // ------------------------------------------------------------------
        fn registerClasses() void {
            _ = objc.defineSubclass("ZiltAppDelegate", "UIResponder", &.{"UIApplicationDelegate"}, &.{
                .{ .name = "application:didFinishLaunchingWithOptions:", .imp = imp(&onDidFinishLaunching), .types = "c@:@@" },
                // v0.9.2：前后台 / 内存警告
                .{ .name = "applicationDidEnterBackground:", .imp = imp(&onEnterBackground), .types = "v@:@" },
                .{ .name = "applicationWillEnterForeground:", .imp = imp(&onEnterForeground), .types = "v@:@" },
                .{ .name = "applicationDidBecomeActive:", .imp = imp(&onBecomeActive), .types = "v@:@" },
                .{ .name = "applicationWillResignActive:", .imp = imp(&onResignActive), .types = "v@:@" },
                .{ .name = "applicationDidReceiveMemoryWarning:", .imp = imp(&onMemoryWarning), .types = "v@:@" },
                // v0.9.4：深链（Info.plist 里 CFBundleURLTypes 注册 zilt）
                .{ .name = "application:openURL:options:", .imp = imp(&onOpenUrl), .types = "c@:@@" },
            });
            _ = objc.defineSubclass("ZiltViewController", "UIViewController", &.{}, &.{
                .{ .name = "viewDidLoad", .imp = imp(&onViewDidLoad), .types = "v@:" },
                // v0.9.2：安全区 / 旋转 / 明暗
                .{ .name = "viewSafeAreaInsetsDidChange", .imp = imp(&onSafeAreaChanged), .types = "v@:" },
                .{ .name = "viewWillTransitionToSize:withTransitionCoordinator:", .imp = imp(&onTransition), .types = "v@:{CGSize=dd}@@" },
                .{ .name = "traitCollectionDidChange:", .imp = imp(&onTraitChanged), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltSchemeHandler", "WKURLSchemeHandler", &.{
                .{ .name = "webView:startURLSchemeTask:", .imp = imp(&onStartTask), .types = "v@:@@" },
                .{ .name = "webView:stopURLSchemeTask:", .imp = imp(&onStopTask), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltMessageHandler", "WKScriptMessageHandler", &.{
                .{ .name = "userContentController:didReceiveScriptMessage:", .imp = imp(&onScriptMessage), .types = "v@:@@" },
            });
            _ = objc.defineClass("ZiltNavigationDelegate", "WKNavigationDelegate", &.{
                .{ .name = "webView:didFinishNavigation:", .imp = imp(&onNavigateFinish), .types = "v@:@@" },
            });
            // v0.10.3：文档 / 照片选择（异步 delegate：didPick / cancel）
            _ = objc.defineSubclass("ZiltDocumentPickerDelegate", "NSObject", &.{"UIDocumentPickerDelegate"}, &.{
                .{ .name = "documentPicker:didPickDocumentsAtURLs:", .imp = imp(&onDocumentsPicked), .types = "v@:@@" },
                .{ .name = "documentPickerWasCancelled:", .imp = imp(&onDocumentPickerCancelled), .types = "v@:@" },
            });
            _ = objc.defineSubclass("ZiltImagePickerDelegate", "NSObject", &.{ "UIImagePickerControllerDelegate", "UINavigationControllerDelegate" }, &.{
                .{ .name = "imagePickerController:didFinishPickingMediaWithInfo:", .imp = imp(&onImagePicked), .types = "v@:@@" },
                .{ .name = "imagePickerControllerDidCancel:", .imp = imp(&onImagePickerCancelled), .types = "v@:@" },
            });
        }

        // ------------------------------------------------------------------
        // v0.10.3：Keychain 加密 store（与 Android Keystore 对等）
        // ------------------------------------------------------------------
        fn initStorage() void {
            const home_ns = NSHomeDirectory();
            const home = nsToUtf8(inst.alloc, home_ns) catch return;
            defer inst.alloc.free(home);
            const root = std.fmt.allocPrint(inst.alloc, "{s}/Documents/{s}", .{ home, config.app_id }) catch return;
            defer inst.alloc.free(root);
            const secret_ops: ?mobile_store.SecretOps = if (config.store_encrypted) .{
                .ctx = @ptrCast(&inst),
                .get_fn = secretGet,
                .set_fn = secretSet,
                .delete_fn = secretDelete,
            } else null;
            inst.store = mobile_store.Session.init(inst.alloc, root, fileOps(), secret_ops) catch |err| blk: {
                ilog("[ios] store init failed: {s}", .{@errorName(err)});
                break :blk null;
            };
            if (inst.store != null) {
                ilog("[ios] store ready (encrypted={s})", .{boolStr(secret_ops != null)});
            }
        }

        fn fileOps() mobile_store.FileOps {
            return .{ .ctx = @ptrCast(&inst), .read_fn = readFile, .write_fn = writeFile, .mkdir_fn = mkdirPath };
        }

        fn readFile(_: *anyopaque, alloc: std.mem.Allocator, path: []const u8) ?[]u8 {
            const ns = objc.msgSend(*const fn (Id, Sel, Id, c_ulong, ?*?Id) callconv(.c) ?Id)(
                objc.cls("NSString"),
                objc.sel("stringWithContentsOfFile:encoding:error:"),
                objc.nsString(path.ptr, path.len),
                4,
                null,
            ) orelse return null;
            return nsToUtf8(alloc, ns) catch null;
        }

        fn writeFile(_: *anyopaque, path: []const u8, data: []const u8) bool {
            return objc.msgSend(*const fn (Id, Sel, Id, bool, c_ulong, ?*?Id) callconv(.c) bool)(
                objc.nsString(data.ptr, data.len),
                objc.sel("writeToFile:atomically:encoding:error:"),
                objc.nsString(path.ptr, path.len),
                true,
                4,
                null,
            );
        }

        fn mkdirPath(_: *anyopaque, path: []const u8) void {
            const fm = msg0(Id, objc.cls("NSFileManager"), "defaultManager");
            _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id, ?*?Id) callconv(.c) bool)(
                fm,
                objc.sel("createDirectoryAtPath:withIntermediateDirectories:attributes:error:"),
                objc.nsString(path.ptr, path.len),
                true,
                null,
                null,
            );
        }

        fn secretGet(_: *anyopaque, alloc: std.mem.Allocator, key: []const u8) ?[]u8 {
            return keychain.lookupValue(alloc, config.app_id, key);
        }

        fn secretSet(_: *anyopaque, key: []const u8, value: []const u8) anyerror!void {
            keychain.storeValue(config.app_id, key, value) catch |err| {
                ilog("[ios] keychain store failed: {s} status={d}", .{ @errorName(err), keychain.last_status });
                return err;
            };
            ilog("[ios] keychain store ok", .{});
        }

        fn secretDelete(_: *anyopaque, key: []const u8) bool {
            return keychain.deleteValue(config.app_id, key);
        }

        fn onDidFinishLaunching(_: Id, _: Sel, _: Id, options: ?Id) callconv(.c) bool {
            ilog("[ios] didFinishLaunching", .{});
            // v0.9.4：冷启动深链——系统用 URL 拉起应用时，URL 在 launchOptions 里
            if (options) |opts| {
                if (msg1(?Id, opts, "objectForKey:", objc.nsStringZ("UIApplicationLaunchOptionsURLKey"))) |u| {
                    const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(
                        msg0(Id, u, "absoluteString"),
                        objc.sel("UTF8String"),
                    );
                    const abs = std.mem.span(cstr);
                    inst.pending_deeplink = inst.alloc.dupe(u8, abs) catch null;
                    ilog("[ios] deeplink(cold) {s}", .{abs});
                }
            }
            const screen = msg0(Id, objc.cls("UIScreen"), "mainScreen");
            const bounds = structMsg(Rect, screen, "bounds");
            const window = objc.msgSend(*const fn (Id, Sel, Rect) callconv(.c) Id)(
                msg0(Id, objc.cls("UIWindow"), "alloc"),
                objc.sel("initWithFrame:"),
                bounds,
            );
            const vc = msg0(Id, msg0(Id, objc.cls("ZiltViewController"), "alloc"), "init");
            _ = msg1(void, window, "setRootViewController:", vc);
            inst.root_vc = vc;
            _ = msg0(void, window, "makeKeyAndVisible");
            inst.window = window;
            ilog("[ios] window created {d}x{d}", .{
                @as(u32, @intFromFloat(bounds.size.width)),
                @as(u32, @intFromFloat(bounds.size.height)),
            });
            return true;
        }

        fn onViewDidLoad(self: Id, _: Sel) callconv(.c) void {
            const view = msg0(Id, self, "view");
            const bounds = structMsg(Rect, view, "bounds");

            const cfg = msg0(Id, msg0(Id, objc.cls("WKWebViewConfiguration"), "alloc"), "init");
            const ucc = objc.allocInit(objc.cls("WKUserContentController"));

            // runtime.js：与桌面完全同一份（transport 判定靠 window.webkit，iOS 天然满足）
            const us = objc.msgSend(*const fn (Id, Sel, Id, c_long, bool) callconv(.c) Id)(
                msg0(Id, objc.cls("WKUserScript"), "alloc"),
                objc.sel("initWithSource:injectionTime:forMainFrameOnly:"),
                objc.nsString(ipc.runtime_js.ptr, ipc.runtime_js.len),
                0, // WKUserScriptInjectionTimeAtDocumentStart
                false,
            );
            _ = msg1(void, ucc, "addUserScript:", us);
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                ucc,
                objc.sel("addScriptMessageHandler:name:"),
                objc.allocInit(objc.cls("ZiltMessageHandler")),
                objc.nsStringZ("zilt"),
            );
            _ = msg1(void, cfg, "setUserContentController:", ucc);
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                cfg,
                objc.sel("setURLSchemeHandler:forURLScheme:"),
                objc.allocInit(objc.cls("ZiltSchemeHandler")),
                objc.nsStringZ(scheme),
            );

            const wv = objc.msgSend(*const fn (Id, Sel, Rect, Id) callconv(.c) Id)(
                msg0(Id, objc.cls("WKWebView"), "alloc"),
                objc.sel("initWithFrame:configuration:"),
                bounds,
                cfg,
            );
            _ = msg1(void, wv, "setNavigationDelegate:", objc.allocInit(objc.cls("ZiltNavigationDelegate")));
            // UIViewAutoresizingFlexibleWidth(2) | FlexibleHeight(16)
            _ = objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) void)(wv, objc.sel("setAutoresizingMask:"), 18);
            _ = msg1(void, view, "addSubview:", wv);
            inst.webview = wv;
            ilog("[ios] webview created", .{});

            const url_str = std.fmt.allocPrint(inst.alloc, "{s}://{s}{s}", .{ scheme, scheme_host, entry_path }) catch return;
            defer inst.alloc.free(url_str);
            const nsurl = msg1(Id, objc.cls("NSURL"), "URLWithString:", objc.nsString(url_str.ptr, url_str.len));
            const req = msg1(Id, objc.cls("NSURLRequest"), "requestWithURL:", nsurl);
            _ = msg1(void, wv, "loadRequest:", req);
            ilog("[ios] loading {s}", .{url_str});
            layoutWebview(self);
            const ins = structMsg(Insets, view, "safeAreaInsets");
            ilog("[ios] safe area top={d} bottom={d} left={d} right={d}", .{
                @as(i64, @intFromFloat(ins.top)),  @as(i64, @intFromFloat(ins.bottom)),
                @as(i64, @intFromFloat(ins.left)), @as(i64, @intFromFloat(ins.right)),
            });
            ilog("[ios] orientation {s} ({d}x{d})", .{
                if (bounds.size.width > bounds.size.height) "landscape" else "portrait",
                @as(i64, @intFromFloat(bounds.size.width)),
                @as(i64, @intFromFloat(bounds.size.height)),
            });
            const tc = msg0(Id, self, "traitCollection");
            const style: c_long = msg0(c_long, tc, "userInterfaceStyle");
            ilog("[ios] trait dark={s} (style={d})", .{ boolStr(style == 2), style });
        }

        // ------------------------------------------------------------------
        // v0.9.4：深链（`xcrun simctl openurl booted "zilt://app/..."`）
        // ------------------------------------------------------------------
        fn onOpenUrl(_: Id, _: Sel, _: Id, url: Id, _: Id) callconv(.c) bool {
            const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(
                msg0(Id, url, "absoluteString"),
                objc.sel("UTF8String"),
            );
            const abs = std.mem.span(cstr);
            ilog("[ios] deeplink {s}", .{abs});
            // 转发给前端（与桌面 deepLink 事件同名同载荷）
            var arena = std.heap.ArenaAllocator.init(inst.alloc);
            defer arena.deinit();
            const payload = std.fmt.allocPrint(arena.allocator(), "{{\"url\":\"{s}\"}}", .{abs}) catch return true;
            const ev = ipc.encodeEvent(arena.allocator(), "deepLink", payload) catch return true;
            deliver(ev);
            return true;
        }

        // ------------------------------------------------------------------
        // v0.9.2：生命周期 / 安全区 / 旋转 / 明暗
        // ------------------------------------------------------------------
        fn onEnterBackground(_: Id, _: Sel, _: Id) callconv(.c) void {
            ilog("[ios] lifecycle background", .{});
            emitEvent("mobileLifecycle", "{\"state\":\"background\"}");
        }
        fn onEnterForeground(_: Id, _: Sel, _: Id) callconv(.c) void {
            ilog("[ios] lifecycle foreground", .{});
            emitEvent("mobileLifecycle", "{\"state\":\"foreground\"}");
        }
        fn onBecomeActive(_: Id, _: Sel, _: Id) callconv(.c) void {
            ilog("[ios] lifecycle active", .{});
            emitEvent("mobileLifecycle", "{\"state\":\"active\"}");
        }
        fn onResignActive(_: Id, _: Sel, _: Id) callconv(.c) void {
            ilog("[ios] lifecycle inactive", .{});
            emitEvent("mobileLifecycle", "{\"state\":\"inactive\"}");
        }
        fn onMemoryWarning(_: Id, _: Sel, _: Id) callconv(.c) void {
            ilog("[ios] memory warning", .{});
        }

        fn onSafeAreaChanged(self: Id, _: Sel) callconv(.c) void {
            layoutWebview(self);
            const view = msg0(Id, self, "view");
            const ins = structMsg(Insets, view, "safeAreaInsets");
            ilog("[ios] safe area top={d} bottom={d} left={d} right={d}", .{
                @as(i64, @intFromFloat(ins.top)),  @as(i64, @intFromFloat(ins.bottom)),
                @as(i64, @intFromFloat(ins.left)), @as(i64, @intFromFloat(ins.right)),
            });
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"top\":{d},\"right\":{d},\"bottom\":{d},\"left\":{d}}}", .{
                @as(i64, @intFromFloat(ins.top)),    @as(i64, @intFromFloat(ins.right)),
                @as(i64, @intFromFloat(ins.bottom)), @as(i64, @intFromFloat(ins.left)),
            }) catch return;
            defer inst.alloc.free(payload);
            emitEvent("safeAreaChanged", payload);
            applySafeAreaJs();
        }

        fn onTransition(self: Id, _: Sel, size: Size, _: Id) callconv(.c) void {
            ilog("[ios] rotate to {d}x{d}", .{
                @as(i64, @intFromFloat(size.width)), @as(i64, @intFromFloat(size.height)),
            });
            layoutWebview(self);
            emitEvent(
                "orientationChanged",
                if (size.width > size.height) "{\"orientation\":\"landscape\"}" else "{\"orientation\":\"portrait\"}",
            );
        }

        fn onTraitChanged(self: Id, _: Sel, prev: Id) callconv(.c) void {
            _ = prev;
            const tc = msg0(Id, self, "traitCollection");
            const style: c_long = msg0(c_long, tc, "userInterfaceStyle");
            ilog("[ios] trait dark={s} (style={d})", .{ boolStr(style == 2), style });
            emitEvent(
                "themeChanged",
                if (style == 2) "{\"appearance\":\"dark\"}" else "{\"appearance\":\"light\"}",
            );
        }

        /// v0.10.3：把当前安全区写入 `window.__ziltSafeArea`（与 Android 同名）。
        fn applySafeAreaJs() void {
            const wv = inst.webview orelse return;
            const root = inst.root_vc orelse return;
            const view = msg0(Id, root, "view");
            const ins = structMsg(Insets, view, "safeAreaInsets");
            const js = std.fmt.allocPrint(
                inst.alloc,
                "window.__ziltSafeArea={{\"top\":{d},\"right\":{d},\"bottom\":{d},\"left\":{d}}}",
                .{
                    @as(i64, @intFromFloat(ins.top)),    @as(i64, @intFromFloat(ins.right)),
                    @as(i64, @intFromFloat(ins.bottom)), @as(i64, @intFromFloat(ins.left)),
                },
            ) catch return;
            defer inst.alloc.free(js);
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                wv,
                objc.sel("evaluateJavaScript:completionHandler:"),
                objc.nsString(js.ptr, js.len),
                @as(?Id, null),
            );
        }

        /// 把 WebView 铺到安全区内（刘海/Home Indicator 之外）。
        fn layoutWebview(self: Id) void {
            const wv = inst.webview orelse return;
            const view = msg0(Id, self, "view");
            const b = structMsg(Rect, view, "bounds");
            const ins = structMsg(Insets, view, "safeAreaInsets");
            const frame = Rect{
                .origin = .{ .x = ins.left, .y = ins.top },
                .size = .{
                    .width = @max(0, b.size.width - ins.left - ins.right),
                    .height = @max(0, b.size.height - ins.top - ins.bottom),
                },
            };
            _ = objc.msgSend(*const fn (Id, Sel, Rect) callconv(.c) void)(wv, objc.sel("setFrame:"), frame);
        }

        fn onNavigateFinish(_: Id, _: Sel, _: Id, _: Id) callconv(.c) void {
            inst.navigated = true;
            ilog("[ios] page loaded", .{});
            // v0.9.4：冷启动深链在页面就绪后补发，避免 JS 还没订阅就丢事件
            if (inst.pending_deeplink) |url| {
                defer {
                    inst.alloc.free(url);
                    inst.pending_deeplink = null;
                }
                var arena = std.heap.ArenaAllocator.init(inst.alloc);
                defer arena.deinit();
                const payload = std.fmt.allocPrint(arena.allocator(), "{{\"url\":\"{s}\"}}", .{url}) catch null;
                if (payload) |p| {
                    if (ipc.encodeEvent(arena.allocator(), "deepLink", p) catch null) |ev| deliver(ev);
                }
            }
            // v0.10.3：初始安全区写入 window.__ziltSafeArea（与 Android 同名）
            const wv = inst.webview orelse return;
            applySafeAreaJs();
            // v0.9.1：注入探针 → invoke greet → 事件回传 → 这里断言往返
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                wv,
                objc.sel("evaluateJavaScript:completionHandler:"),
                objc.nsString(probe_js.ptr, probe_js.len),
                @as(?Id, null),
            );
        }

        // ------------------------------------------------------------------
        // 资产（WKURLSchemeHandler）
        // ------------------------------------------------------------------
        fn onStartTask(_: Id, _: Sel, _: Id, task: Id) callconv(.c) void {
            const req = msg0(Id, task, "request");
            const url = msg0(Id, req, "URL");
            const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(
                msg0(Id, url, "absoluteString"),
                objc.sel("UTF8String"),
            );
            const raw_url = std.mem.span(cstr);
            const raw_path = asset_routes.pathFromCustomScheme(raw_url, scheme) orelse entry_path;
            const path = asset_routes.decodePath(inst.alloc, raw_path) catch {
                respond(task, url, "text/plain; charset=utf-8", "bad request path");
                return;
            };
            defer inst.alloc.free(path);

            if (findAsset(path)) |body| {
                ilog("[assets] {s} -> 200 ({s}) {d} bytes", .{ path, asset_routes.contentTypeOf(path), body.len });
                respond(task, url, asset_routes.contentTypeOf(path), body);
            } else {
                ilog("[assets] {s} -> 404", .{path});
                respond(task, url, "text/plain; charset=utf-8", "not found");
            }
        }

        fn onStopTask(_: Id, _: Sel, _: Id, _: Id) callconv(.c) void {}

        fn findAsset(path: []const u8) ?[]const u8 {
            var cands = asset_routes.Candidates.init(inst.alloc, path, true) catch return null;
            defer cands.deinit();
            for (cands.paths) |maybe| {
                const route = maybe orelse continue;
                for (config.assets) |asset| {
                    if (!std.mem.eql(u8, asset.path, route)) continue;
                    return switch (asset.encoding) {
                        .identity => asset.content,
                        .gzip => decompress(route, asset.content) orelse continue,
                    };
                }
            }
            return null;
        }

        fn decompress(path: []const u8, gz: []const u8) ?[]const u8 {
            if (inst.assets.get(path)) |raw| return raw;
            const raw = inflate.gunzip(inst.alloc, gz) catch return null;
            const key = inst.alloc.dupe(u8, path) catch {
                inst.alloc.free(raw);
                return null;
            };
            inst.assets.put(inst.alloc, key, raw) catch {
                inst.alloc.free(key);
                inst.alloc.free(raw);
                return null;
            };
            return raw;
        }

        fn respond(task: Id, url: Id, mime: []const u8, body: []const u8) void {
            // 用 NSHTTPURLResponse 显式给 Content-Type：只带 NSURLResponse 的 MIME
            // 在 iOS 上会被 WebKit 当成纯文本渲染（CI 截图实证：页面显示 HTML 源码）。
            const headers = objc.allocInit(objc.cls("NSMutableDictionary"));
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                headers,
                objc.sel("setObject:forKey:"),
                objc.nsString(mime.ptr, mime.len),
                objc.nsStringZ("Content-Type"),
            );
            var len_buf: [24]u8 = undefined;
            const len_str = std.fmt.bufPrint(&len_buf, "{d}", .{body.len}) catch "0";
            _ = objc.msgSend(*const fn (Id, Sel, Id, Id) callconv(.c) void)(
                headers,
                objc.sel("setObject:forKey:"),
                objc.nsString(len_str.ptr, len_str.len),
                objc.nsStringZ("Content-Length"),
            );
            const resp = objc.msgSend(*const fn (Id, Sel, Id, c_long, Id, Id) callconv(.c) Id)(
                msg0(Id, objc.cls("NSHTTPURLResponse"), "alloc"),
                objc.sel("initWithURL:statusCode:HTTPVersion:headerFields:"),
                url,
                200,
                objc.nsStringZ("HTTP/1.1"),
                headers,
            );
            _ = msg1(void, task, "didReceiveResponse:", resp);
            _ = msg1(void, task, "didReceiveData:", objc.nsData(body.ptr, body.len));
            _ = msg0(void, task, "didFinish");
        }

        // ------------------------------------------------------------------
        // IPC
        // ------------------------------------------------------------------
        fn onScriptMessage(_: Id, _: Sel, _: Id, message: Id) callconv(.c) void {
            const body = msg0(Id, message, "body");
            const json = objc.jsonFromId(inst.alloc, body) orelse return;
            defer inst.alloc.free(json);
            handleRaw(json);
        }

        fn handleRaw(raw: []const u8) void {
            var decoded = ipc.decode(inst.alloc, raw) catch return;
            defer decoded.deinit();
            switch (decoded.msg) {
                .invoke => |inv| {
                    ilog("[ios] ipc invoke {s} id={d}", .{ inv.method, inv.id });
                    var arena = std.heap.ArenaAllocator.init(inst.alloc);
                    defer arena.deinit();
                    const ctx = context(arena.allocator());
                    const result: []const u8 = blk: {
                        if (builtin_cmds.dispatch(ctx, inv.method, inv.args_json)) |maybe| {
                            if (maybe) |json| break :blk json;
                        } else |err| {
                            ilog("[ios] builtin {s} failed: {s}", .{ inv.method, @errorName(err) });
                            reject(inv.id, @errorName(err));
                            return;
                        }
                        break :blk ipc.dispatch(config.commands, ctx, inv.method, inv.args_json) catch |err| {
                            ilog("[ios] invoke {s} failed: {s}", .{ inv.method, @errorName(err) });
                            reject(inv.id, @errorName(err));
                            return;
                        };
                    };
                    const resp = ipc.encodeResolve(inst.alloc, inv.id, result) catch return;
                    defer inst.alloc.free(resp);
                    deliver(resp);
                },
                .event => |ev| {
                    if (std.mem.eql(u8, ev.name, "__zilt.iosProbe")) {
                        inst.ipc_ok = std.mem.indexOf(u8, ev.payload_json, "Hello, ios!") != null;
                        ilog("[ios] ipc roundtrip greet={s}", .{boolStr(inst.ipc_ok)});
                        ilog("[ios] dom title={s} href={s}", .{
                            jsonField(ev.payload_json, "title"),
                            jsonField(ev.payload_json, "href"),
                        });
                        ilog("[ios] clipboard={s}", .{jsonField(ev.payload_json, "clip")});
                        ilog("[ios] sysinfo {s} {s}", .{
                            jsonField(ev.payload_json, "osName"),
                            jsonField(ev.payload_json, "osVersion"),
                        });
                        ilog("[ios] battery level={s} state={s} camera={s} mic={s}", .{
                            jsonField(ev.payload_json, "batteryLevel"),
                            jsonField(ev.payload_json, "batteryState"),
                            jsonField(ev.payload_json, "cameraPerm"),
                            jsonField(ev.payload_json, "micPerm"),
                        });
                        ilog("[ios] store ok={s}", .{jsonField(ev.payload_json, "storeOk")});
                        ilog("[ios] orientation {s} dark={s}", .{
                            jsonField(ev.payload_json, "orientation"),
                            jsonField(ev.payload_json, "dark"),
                        });
                        ilog("[ios] safe area probe top={s} bottom={s}", .{
                            jsonField(ev.payload_json, "safeTop"),
                            jsonField(ev.payload_json, "safeBottom"),
                        });
                        ilog("[ios] shareOk={s} hapticOk={s}", .{
                            jsonField(ev.payload_json, "shareOk"),
                            jsonField(ev.payload_json, "hapticOk"),
                        });
                        ilog("[ios] probe payload {s}", .{ev.payload_json});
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
                // v0.9.3：剪贴板（UIPasteboard）与设备信息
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
            ilog("[ios] quit requested code={d}", .{code});
            std.process.exit(code);
        }

        // ------------------------------------------------------------------
        // v0.9.3：系统集成（剪贴板 / 设备信息）
        // ------------------------------------------------------------------
        fn clipReadData(_: *anyopaque, _: u32, alloc: std.mem.Allocator, format: clipboard.Format) anyerror!?clipboard.Data {
            if (format != .text) return null;
            const pb = msg0(Id, objc.cls("UIPasteboard"), "generalPasteboard");
            const s = msg0(?Id, pb, "string") orelse return null;
            const text = try nsToUtf8(alloc, s);
            return clipboard.Data{ .text = text };
        }

        fn clipWriteData(_: *anyopaque, _: u32, data: clipboard.Data) anyerror!void {
            switch (data) {
                .text => |t| {
                    const pb = msg0(Id, objc.cls("UIPasteboard"), "generalPasteboard");
                    _ = msg1(void, pb, "setString:", objc.nsString(t.ptr, t.len));
                },
                else => return error.ClipboardWriteFailed,
            }
        }

        // ------------------------------------------------------------------
        // v0.9.3：移动端动作（分享 / 触觉）与本地通知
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
            if (std.mem.eql(u8, action, "share")) return shareSheet(alloc, a.text, a.url, a.title);
            if (std.mem.eql(u8, action, "haptic")) return haptic(alloc, a.kind);
            if (std.mem.eql(u8, action, "pick")) return presentPicker(alloc, a);
            return error.UnknownMobileAction;
        }

        // ------------------------------------------------------------------
        // v0.10.3：文档/照片选择（UIDocumentPicker / UIImagePicker）
        // ------------------------------------------------------------------
        fn presentPicker(alloc: std.mem.Allocator, a: MobileArgs) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (inst.pending_pick_id != null) return error.PickInProgress;
            inst.pending_pick_id = try inst.alloc.dupe(u8, a.request_id);
            errdefer {
                inst.alloc.free(inst.pending_pick_id.?);
                inst.pending_pick_id = null;
            }

            const root = inst.root_vc orelse return error.NoRootViewController;
            if (std.mem.eql(u8, a.kind, "image")) {
                const picker = objc.allocInit(objc.cls("UIImagePickerController"));
                _ = msg1(void, picker, "setSourceType:", @as(c_long, 0)); // photoLibrary
                const types = objc.allocInit(objc.cls("NSMutableArray"));
                _ = msg1(void, types, "addObject:", objc.nsStringZ("public.image"));
                _ = msg1(void, picker, "setMediaTypes:", types);
                if (inst.image_picker_delegate == null) {
                    inst.image_picker_delegate = objc.allocInit(objc.cls("ZiltImagePickerDelegate"));
                }
                _ = msg1(void, picker, "setDelegate:", inst.image_picker_delegate.?);
                _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id) callconv(.c) void)(
                    root,
                    objc.sel("presentViewController:animated:completion:"),
                    picker,
                    true,
                    @as(?Id, null),
                );
            } else {
                const types = objc.allocInit(objc.cls("NSMutableArray"));
                _ = msg1(void, types, "addObject:", objc.nsStringZ("public.item"));
                const picker = objc.msgSend(*const fn (Id, Sel, Id, c_long) callconv(.c) Id)(
                    msg0(Id, objc.cls("UIDocumentPickerViewController"), "alloc"),
                    objc.sel("initWithDocumentTypes:inMode:"),
                    types,
                    0, // UIDocumentPickerModeImport（系统复制到沙盒）
                );
                _ = msg1(void, picker, "setAllowsMultipleSelection:", a.multiple);
                if (inst.doc_picker_delegate == null) {
                    inst.doc_picker_delegate = objc.allocInit(objc.cls("ZiltDocumentPickerDelegate"));
                }
                _ = msg1(void, picker, "setDelegate:", inst.doc_picker_delegate.?);
                _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id) callconv(.c) void)(
                    root,
                    objc.sel("presentViewController:animated:completion:"),
                    picker,
                    true,
                    @as(?Id, null),
                );
            }
            ilog("[ios] pick presented kind={s} multiple={s} id={s}", .{
                a.kind, boolStr(a.multiple), a.request_id,
            });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn onDocumentsPicked(_: Id, _: Sel, _: Id, urls: Id) callconv(.c) void {
            const count: c_ulong = msg0(c_ulong, urls, "count");
            var files: std.ArrayListUnmanaged([]u8) = .empty;
            defer {
                for (files.items) |item| inst.alloc.free(item);
                files.deinit(inst.alloc);
            }
            var i: u32 = 0;
            while (i < count) : (i += 1) {
                const url = msg1(Id, urls, "objectAtIndex:", @as(c_ulong, i));
                if (copyPickedUrl(url)) |record| files.append(inst.alloc, record) catch inst.alloc.free(record);
            }
            finishPick(files.items, false);
        }

        fn onDocumentPickerCancelled(_: Id, _: Sel, _: Id) callconv(.c) void {
            finishPick(&.{}, true);
        }

        fn onImagePicked(_: Id, _: Sel, _: Id, info: Id) callconv(.c) void {
            var files: std.ArrayListUnmanaged([]u8) = .empty;
            defer {
                for (files.items) |item| inst.alloc.free(item);
                files.deinit(inst.alloc);
            }
            const key = objc.nsStringZ("UIImagePickerControllerOriginalImage");
            if (msg1(?Id, info, "objectForKey:", key)) |image| {
                if (UIImageJPEGRepresentation(image, 0.92)) |data| {
                    if (writePickedData("jpg", "image/jpeg", data)) |record| {
                        files.append(inst.alloc, record) catch inst.alloc.free(record);
                    }
                }
            }
            finishPick(files.items, false);
        }

        fn onImagePickerCancelled(_: Id, _: Sel, _: Id) callconv(.c) void {
            finishPick(&.{}, true);
        }

        fn finishPick(files: []const []const u8, cancelled: bool) void {
            const request_id = inst.pending_pick_id orelse return;
            defer {
                inst.alloc.free(request_id);
                inst.pending_pick_id = null;
            }
            var out: std.ArrayListUnmanaged(u8) = .empty;
            defer out.deinit(inst.alloc);
            out.appendSlice(inst.alloc, "{\"requestId\":") catch return;
            const rid = std.json.Stringify.valueAlloc(inst.alloc, request_id, .{}) catch return;
            defer inst.alloc.free(rid);
            out.appendSlice(inst.alloc, rid) catch return;
            out.appendSlice(inst.alloc, ",\"ok\":true,\"cancelled\":") catch return;
            out.appendSlice(inst.alloc, boolStr(cancelled)) catch return;
            out.appendSlice(inst.alloc, ",\"files\":[") catch return;
            for (files, 0..) |file, idx| {
                if (idx != 0) out.append(inst.alloc, ',') catch return;
                out.appendSlice(inst.alloc, file) catch return;
            }
            out.appendSlice(inst.alloc, "]}") catch return;
            ilog("[ios] pick done cancelled={s} files={d}", .{ boolStr(cancelled), files.len });
            emitEvent("mobilePick", out.items);
        }

        fn pickedDir(alloc: std.mem.Allocator) ?[]u8 {
            const home_ns = NSHomeDirectory();
            const home = nsToUtf8(alloc, home_ns) catch return null;
            defer alloc.free(home);
            return std.fmt.allocPrint(alloc, "{s}/Documents/{s}/picked", .{ home, config.app_id }) catch null;
        }

        fn copyPickedUrl(url: Id) ?[]u8 {
            const path_ns = msg0(?Id, url, "path") orelse return null;
            const src = nsToUtf8(inst.alloc, path_ns) catch return null;
            defer inst.alloc.free(src);
            const name_ns = msg0(?Id, url, "lastPathComponent") orelse return null;
            const name = nsToUtf8(inst.alloc, name_ns) catch return null;
            defer inst.alloc.free(name);

            const dir = pickedDir(inst.alloc) orelse return null;
            defer inst.alloc.free(dir);
            mkdirPath(@ptrCast(&inst), dir);
            inst.pick_seq += 1;
            const dst = std.fmt.allocPrint(inst.alloc, "{s}/{d}-{s}", .{ dir, inst.pick_seq, name }) catch return null;
            defer inst.alloc.free(dst);

            const fm = msg0(Id, objc.cls("NSFileManager"), "defaultManager");
            const ok = objc.msgSend(*const fn (Id, Sel, Id, Id, ?*?Id) callconv(.c) bool)(
                fm,
                objc.sel("copyItemAtPath:toPath:error:"),
                objc.nsString(src.ptr, src.len),
                objc.nsString(dst.ptr, dst.len),
                null,
            );
            if (!ok) {
                ilog("[ios] pick copy failed: {s}", .{src});
                return null;
            }
            return fileRecord(inst.alloc, name, mimeForName(name), dst, fileSize(dst));
        }

        fn writePickedData(ext: []const u8, mime: []const u8, data: Id) ?[]u8 {
            const dir = pickedDir(inst.alloc) orelse return null;
            defer inst.alloc.free(dir);
            mkdirPath(@ptrCast(&inst), dir);
            inst.pick_seq += 1;
            const name = std.fmt.allocPrint(inst.alloc, "photo-{d}.{s}", .{ inst.pick_seq, ext }) catch return null;
            defer inst.alloc.free(name);
            const dst = std.fmt.allocPrint(inst.alloc, "{s}/{s}", .{ dir, name }) catch return null;
            defer inst.alloc.free(dst);
            const ok = objc.msgSend(*const fn (Id, Sel, Id, bool) callconv(.c) bool)(
                data,
                objc.sel("writeToFile:atomically:"),
                objc.nsString(dst.ptr, dst.len),
                true,
            );
            if (!ok) return null;
            const len: c_ulong = msg0(c_ulong, data, "length");
            return fileRecord(inst.alloc, name, mime, dst, @intCast(len));
        }

        fn fileRecord(alloc: std.mem.Allocator, name: []const u8, mime: []const u8, path: []const u8, size: u64) ?[]u8 {
            const n = std.json.Stringify.valueAlloc(alloc, name, .{}) catch return null;
            defer alloc.free(n);
            const m = std.json.Stringify.valueAlloc(alloc, mime, .{}) catch return null;
            defer alloc.free(m);
            const p = std.json.Stringify.valueAlloc(alloc, path, .{}) catch return null;
            defer alloc.free(p);
            return std.fmt.allocPrint(alloc, "{{\"name\":{s},\"mime\":{s},\"size\":{d},\"path\":{s}}}", .{
                n, m, size, p,
            }) catch null;
        }

        fn fileSize(path: []const u8) u64 {
            const fm = msg0(Id, objc.cls("NSFileManager"), "defaultManager");
            const attrs = objc.msgSend(*const fn (Id, Sel, Id, ?*?Id) callconv(.c) ?Id)(
                fm,
                objc.sel("attributesOfItemAtPath:error:"),
                objc.nsString(path.ptr, path.len),
                null,
            ) orelse return 0;
            const key = objc.nsStringZ("NSFileSize");
            const num = msg1(?Id, attrs, "objectForKey:", key) orelse return 0;
            return msg0(u64, num, "unsignedLongLongValue");
        }

        fn mimeForName(name: []const u8) []const u8 {
            const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return "application/octet-stream";
            const ext = name[dot + 1 ..];
            if (std.ascii.eqlIgnoreCase(ext, "png")) return "image/png";
            if (std.ascii.eqlIgnoreCase(ext, "jpg") or std.ascii.eqlIgnoreCase(ext, "jpeg")) return "image/jpeg";
            if (std.ascii.eqlIgnoreCase(ext, "gif")) return "image/gif";
            if (std.ascii.eqlIgnoreCase(ext, "webp")) return "image/webp";
            if (std.ascii.eqlIgnoreCase(ext, "pdf")) return "application/pdf";
            if (std.ascii.eqlIgnoreCase(ext, "json")) return "application/json";
            if (std.ascii.eqlIgnoreCase(ext, "txt")) return "text/plain";
            if (std.ascii.eqlIgnoreCase(ext, "html")) return "text/html";
            if (std.ascii.eqlIgnoreCase(ext, "js")) return "application/javascript";
            if (std.ascii.eqlIgnoreCase(ext, "css")) return "text/css";
            return "application/octet-stream";
        }

        fn shareSheet(alloc: std.mem.Allocator, text: []const u8, url: []const u8, title: []const u8) ![]u8 {
            const items = objc.allocInit(objc.cls("NSMutableArray"));
            var n: u32 = 0;
            if (text.len > 0) {
                _ = msg1(void, items, "addObject:", objc.nsString(text.ptr, text.len));
                n += 1;
            }
            if (url.len > 0) {
                const nsurl = msg1(Id, objc.cls("NSURL"), "URLWithString:", objc.nsString(url.ptr, url.len));
                _ = msg1(void, items, "addObject:", nsurl);
                n += 1;
            }
            if (n == 0) return error.EmptySharePayload;
            const vc_raw = msg0(Id, objc.cls("UIActivityViewController"), "alloc");
            const activity = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) Id)(
                vc_raw,
                objc.sel("initWithActivityItems:applicationActivities:"),
                items,
                @as(?Id, null),
            );
            const root = inst.root_vc orelse return error.NoRootViewController;
            // iPad 需要 popover 锚点，否则 present 会崩
            const view = msg0(Id, root, "view");
            if (msg0(?Id, activity, "popoverPresentationController")) |pop| {
                _ = msg1(void, pop, "setSourceView:", view);
            }
            _ = objc.msgSend(*const fn (Id, Sel, Id, bool, ?Id) callconv(.c) void)(
                root,
                objc.sel("presentViewController:animated:completion:"),
                activity,
                true,
                @as(?Id, null),
            );
            ilog("[ios] share ok=true items={d} title={s}", .{ n, title });
            return alloc.dupe(u8, "{\"ok\":true}");
        }

        fn haptic(alloc: std.mem.Allocator, style: []const u8) ![]u8 {
            const s_val: c_long = if (std.mem.eql(u8, style, "light"))
                0
            else if (std.mem.eql(u8, style, "heavy"))
                2
            else
                1; // medium
            const gen = objc.msgSend(*const fn (Id, Sel, c_long) callconv(.c) Id)(
                msg0(Id, objc.cls("UIImpactFeedbackGenerator"), "alloc"),
                objc.sel("initWithStyle:"),
                s_val,
            );
            _ = msg0(void, gen, "impactOccurred");
            ilog("[ios] haptic ok=true style={s}", .{style});
            const out = try std.fmt.allocPrint(alloc, "{{\"ok\":true,\"style\":\"{s}\"}}", .{style});
            return out;
        }

        fn notifShow(_: *anyopaque, _: u32, options: notification.Options) anyerror!void {
            const center = msg0(Id, objc.cls("UNUserNotificationCenter"), "currentNotificationCenter");
            // 授权请求的完成回调是 block；nil 合法（不关心结果，状态由系统设置页体现）
            _ = objc.msgSend(*const fn (Id, Sel, c_ulong, ?Id) callconv(.c) void)(
                center,
                objc.sel("requestAuthorizationWithOptions:completionHandler:"),
                1 | 2 | 4 | 8, // badge|sound|alert|provisional
                @as(?Id, null),
            );
            const content = objc.allocInit(objc.cls("UNMutableNotificationContent"));
            _ = msg1(void, content, "setTitle:", objc.nsString(options.title.ptr, options.title.len));
            _ = msg1(void, content, "setBody:", objc.nsString(options.body.ptr, options.body.len));
            const req = objc.msgSend(*const fn (Id, Sel, Id, Id, ?Id) callconv(.c) Id)(
                objc.cls("UNNotificationRequest"),
                objc.sel("requestWithIdentifier:content:trigger:"),
                objc.nsStringZ("zilt-local"),
                content,
                @as(?Id, null),
            );
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                center,
                objc.sel("addNotificationRequest:withCompletionHandler:"),
                req,
                @as(?Id, null),
            );
            ilog("[ios] notification requested title={s}", .{options.title});
        }

        fn systemEntry(_: *anyopaque, _: u32, alloc: std.mem.Allocator, req: system_api.Request) anyerror!system_api.Result {
            switch (req) {
                .info => |kind| return system_api.Result{ .json = try infoJson(alloc, kind) },
                .store => |op| {
                    const session = if (inst.store) |*s| s else return error.StoreNotAvailable;
                    return session.handle(op, alloc);
                },
                else => return error.SystemNotAvailable,
            }
        }

        /// 设备/系统信息（`window.zilt.system.info('os'|'monitors'|'all')`）。
        fn infoJson(alloc: std.mem.Allocator, kind: system_api.InfoKind) ![]u8 {
            const dev = msg0(Id, objc.cls("UIDevice"), "currentDevice");
            const name_ptr = try nsToUtf8(alloc, msg0(Id, dev, "systemName"));
            defer alloc.free(name_ptr);
            const ver_ptr = try nsToUtf8(alloc, msg0(Id, dev, "systemVersion"));
            defer alloc.free(ver_ptr);
            const model_ptr = try nsToUtf8(alloc, msg0(Id, dev, "model"));
            defer alloc.free(model_ptr);
            const screen = msg0(Id, objc.cls("UIScreen"), "mainScreen");
            const bounds = structMsg(Rect, screen, "bounds");
            const w: u32 = @intFromFloat(bounds.size.width);
            const h: u32 = @intFromFloat(bounds.size.height);
            // v0.9.3：电池 + 相机/麦克风权限（AVCaptureDevice 是同步查询）
            _ = msg1(void, dev, "setBatteryMonitoringEnabled:", true);
            const level: f32 = msg0(f32, dev, "batteryLevel");
            const bstate: c_long = msg0(c_long, dev, "batteryState");
            const cam: c_long = objc.msgSend(*const fn (*anyopaque, Sel, Id) callconv(.c) c_long)(
                @constCast(objc.cls("AVCaptureDevice")),
                objc.sel("authorizationStatusForMediaType:"),
                objc.nsStringZ("vide"),
            );
            const mic: c_long = objc.msgSend(*const fn (*anyopaque, Sel, Id) callconv(.c) c_long)(
                @constCast(objc.cls("AVCaptureDevice")),
                objc.sel("authorizationStatusForMediaType:"),
                objc.nsStringZ("soun"),
            );
            const os_json = try std.fmt.allocPrint(alloc, "{{\"name\":\"{s}\",\"version\":\"{s}\",\"arch\":\"arm64\",\"device\":\"{s}\",\"mobile\":true," ++
                "\"battery\":{{\"level\":{d},\"state\":{d}}},\"permissions\":{{\"camera\":{d},\"microphone\":{d}}}}}", .{ name_ptr, ver_ptr, model_ptr, @as(i64, @intFromFloat(@max(level, 0) * 100)), bstate, cam, mic });
            defer alloc.free(os_json);
            const monitors_json = try std.fmt.allocPrint(alloc, "[{{\"index\":0,\"primary\":true,\"width\":{d},\"height\":{d},\"scale\":1}}]", .{ w, h });
            defer alloc.free(monitors_json);
            return switch (kind) {
                .os => alloc.dupe(u8, os_json),
                .monitors => alloc.dupe(u8, monitors_json),
                .gpu => alloc.dupe(u8, "[]"),
                .all => std.fmt.allocPrint(alloc, "{{\"os\":{s},\"monitors\":{s}}}", .{ os_json, monitors_json }),
            };
        }

        fn reject(id: u64, name: []const u8) void {
            const resp = ipc.encodeReject(inst.alloc, id, name) catch return;
            defer inst.alloc.free(resp);
            deliver(resp);
        }

        fn deliver(json: []const u8) void {
            const wv = inst.webview orelse return;
            const script = std.fmt.allocPrint(inst.alloc, "window.__ziltDeliver({s})", .{json}) catch return;
            defer inst.alloc.free(script);
            _ = objc.msgSend(*const fn (Id, Sel, Id, ?Id) callconv(.c) void)(
                wv,
                objc.sel("evaluateJavaScript:completionHandler:"),
                objc.nsString(script.ptr, script.len),
                @as(?Id, null),
            );
        }

        fn emitEvent(name: []const u8, payload: []const u8) void {
            const ev = ipc.encodeEvent(inst.alloc, name, payload) catch return;
            defer inst.alloc.free(ev);
            deliver(ev);
        }
    };
}

// ---------------------------------------------------------------------------
// ObjC 消息糖（按参数类型选签名）
// ---------------------------------------------------------------------------
const Id = objc.Id;
const Sel = objc.Sel;
const Point = extern struct { x: f64, y: f64 };
const Size = extern struct { width: f64, height: f64 };
const Rect = extern struct { origin: Point, size: Size };
const Insets = extern struct { top: f64, left: f64, bottom: f64, right: f64 };

fn msg0(comptime R: type, obj: Id, name: [*:0]const u8) R {
    return objc.msgSend(*const fn (Id, Sel) callconv(.c) R)(obj, objc.sel(name));
}

fn msg1(comptime R: type, obj: Id, name: [*:0]const u8, arg: anytype) R {
    return switch (@TypeOf(arg)) {
        Id, ?Id => objc.msgSend(*const fn (Id, Sel, @TypeOf(arg)) callconv(.c) R)(obj, objc.sel(name), arg),
        bool => objc.msgSend(*const fn (Id, Sel, bool) callconv(.c) R)(obj, objc.sel(name), arg),
        c_ulong => objc.msgSend(*const fn (Id, Sel, c_ulong) callconv(.c) R)(obj, objc.sel(name), arg),
        c_long => objc.msgSend(*const fn (Id, Sel, c_long) callconv(.c) R)(obj, objc.sel(name), arg),
        else => @compileError("msg1: unsupported arg type " ++ @typeName(@TypeOf(arg))),
    };
}

fn structMsg(comptime T: type, obj: Id, name: [*:0]const u8) T {
    if (builtin.cpu.arch == .x86_64) {
        var out: T = undefined;
        objc.msgSendStret(*const fn (*T, Id, Sel) callconv(.c) void)(&out, obj, objc.sel(name));
        return out;
    }
    return objc.msgSend(*const fn (Id, Sel) callconv(.c) T)(obj, objc.sel(name));
}

fn imp(comptime f: anytype) *const anyopaque {
    return @ptrCast(f);
}

/// 双写：zilt.log/stderr（本地）+ unified log（CI 断言）。
fn ilog(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    std.debug.print("{s}", .{msg});
    NSLog(objc.nsString(msg.ptr, msg.len));
}

/// NSString → allocator 持有的 UTF-8 切片。
fn nsToUtf8(alloc: std.mem.Allocator, s: Id) ![]u8 {
    const cstr = objc.msgSend(*const fn (Id, Sel) callconv(.c) [*:0]const u8)(s, objc.sel("UTF8String"));
    return alloc.dupe(u8, std.mem.span(cstr));
}

/// 从扁平 JSON 文本里取字段的原始值（字符串去引号；数字/true/false 原样）。
/// 仅用于日志断言，不处理嵌套对象。
fn jsonField(json: []const u8, key: []const u8) []const u8 {
    var needle_buf: [64]u8 = undefined;
    const needle = std.fmt.bufPrint(&needle_buf, "\"{s}\":", .{key}) catch return "";
    const at = std.mem.indexOf(u8, json, needle) orelse return "";
    var start = at + needle.len;
    if (start >= json.len) return "";
    if (json[start] == '"') {
        start += 1;
        var i = start;
        while (i < json.len) : (i += 1) {
            if (json[i] == '\\') {
                i += 1;
                continue;
            }
            if (json[i] == '"') return json[start..i];
        }
        return "";
    }
    var i = start;
    while (i < json.len and json[i] != ',' and json[i] != '}' and json[i] != ' ') : (i += 1) {}
    return json[start..i];
}

fn boolStr(v: bool) []const u8 {
    return if (v) "true" else "false";
}
