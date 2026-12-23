//! v0.10.0：Android 后端（JNI + WebView + WebViewAssetLoader，单窗口首版）。
//!
//! 与 iOS/macOS 共用 IPC 约定（`docs/ZILT.md` §1.2/§6.3）：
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
const bindings = @import("../../bindings.zig");
const clipboard = @import("../../clipboard.zig");
const notification = @import("../../notification.zig");
const system_api = @import("../../system_api.zig");
const sql_shared = @import("../../sql.zig");
const mobile_ws = @import("../../mobile_ws.zig");
const mobile_dialog = @import("../../mobile_dialog.zig");
const mobile_native = @import("../../mobile_native.zig");
const mobile_store = @import("../../mobile_store.zig");
const store_mod = @import("../../store.zig");
const security = @import("../../security.zig");
const acl_store = @import("../../acl_store.zig");
const fs_shared = @import("../../fs_shared.zig");
const mobile_plugins = @import("../../mobile_plugins.zig");
const http_shared = @import("../../http_shared.zig");
const net = @import("../../net.zig");
const window_table = @import("../../window_table.zig");
const Config = @import("../../config.zig").Config;
const jni = @import("jni.zig");

pub const platform_name = "android";

extern "c" fn __android_log_print(prio: c_int, tag: [*:0]const u8, fmt: [*:0]const u8, ...) c_int;

/// logcat 断言用（`adb logcat -s Zilt:I`）。std.debug.print 的 stderr 在
/// Android 上不进 logcat，必须走 liblog。
fn alog(comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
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
    window_id: u32,
) anyerror![]u8;

var g_start: ?StartFn = null;
var g_post: ?*const fn (window_id: u32, json: []const u8) void = null;
var g_page_finished: ?*const fn (window_id: u32) void = null;
var g_pick_result: ?*const fn (json: []const u8) void = null;
/// v0.11.0：扫码 / NFC 结果（Kotlin → Zig）
var g_barcode_result: ?*const fn (json: []const u8) void = null;
var g_nfc_result: ?*const fn (json: []const u8) void = null;
/// v0.11.1：推送注册结果 / 收到推送 / token 刷新（Kotlin → Zig）
var g_push_result: ?*const fn (json: []const u8) void = null;
var g_push_message: ?*const fn (json: []const u8) void = null;
var g_push_token: ?*const fn (token: []const u8) void = null;
/// v0.10.7：定位结果（LocationManager 回调 → mobileLocation 事件）
var g_location_result: ?*const fn (json: []const u8) void = null;
/// v0.10.7：生物识别结果（BiometricPrompt → mobileBiometric）
var g_biometric_result: ?*const fn (json: []const u8) void = null;
/// v0.10.7：原生插件结果（Kotlin → nativePluginResult）
var g_native_plugin_result: ?*const fn (request_id: []const u8, ok: bool, json: []const u8) void = null;
/// v0.10.8：真实窗口尺寸（Kotlin → 窗口注册表）
var g_window_size: ?*const fn (width: u32, height: u32) void = null;
/// v0.10.12：窗口销毁（Kotlin Activity.onDestroy → 释放句柄与 id 槽位供复用）
var g_window_destroyed: ?*const fn (env: ?*jni.Env, window_id: u32) void = null;
var g_permission_result: ?*const fn (kind: []const u8, granted: bool) void = null;
var g_lifecycle: ?*const fn (event: []const u8) void = null;
var g_safe_area: ?*const fn (top: i32, right: i32, bottom: i32, left: i32) void = null;
var g_orientation: ?*const fn (orientation: []const u8) void = null;
var g_theme: ?*const fn (dark: bool) void = null;
var g_deeplink: ?*const fn (url: []const u8) void = null;
var g_back: ?*const fn () void = null;
// v0.10.5：HTTP 结果回调（Kotlin OkHttp 异步线程 → Zig → httpResponse/httpChunk/
// httpUploadProgress 事件）。OkHttp 的 enqueue 回调不在主线程，jni.acquire 会
// AttachCurrentThread，deliver 也经 Kotlin `evaluateJs` 的 main.post 封送。
var g_http_response: ?*const fn (json: []const u8) void = null;
var g_http_chunk: ?*const fn (json: []const u8) void = null;
var g_http_progress: ?*const fn (json: []const u8) void = null;
// v0.12.1：WebSocket 事件（OkHttp 回调线程 → Zig → wsEvent）
var g_ws_event: ?*const fn (json: []const u8) void = null;
// v0.12.2：异步消息对话框结果（Kotlin AlertDialog 回调 → Zig → mobileDialog）
var g_dialog_result: ?*const fn (json: []const u8) void = null;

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
    window_id: u32,
) ![]u8 {
    const f = g_start orelse return error.AndroidNotInitialized;
    return f(env, activity, webview, files_dir, app_id, window_id);
}

pub fn postMessage(window_id: u32, json: []const u8) void {
    if (g_post) |f| f(window_id, json);
}

pub fn onPageFinished(window_id: u32) void {
    if (g_page_finished) |f| f(window_id);
}

pub fn onPickResult(json: []const u8) void {
    if (g_pick_result) |f| f(json);
}

pub fn onBarcodeResult(json: []const u8) void {
    if (g_barcode_result) |f| f(json);
}

pub fn onNfcResult(json: []const u8) void {
    if (g_nfc_result) |f| f(json);
}

pub fn onPushResult(json: []const u8) void {
    if (g_push_result) |f| f(json);
}

pub fn onPushMessage(json: []const u8) void {
    if (g_push_message) |f| f(json);
}

pub fn onPushToken(token: []const u8) void {
    if (g_push_token) |f| f(token);
}

pub fn onLocationResult(json: []const u8) void {
    if (g_location_result) |f| f(json);
}

pub fn onBiometricResult(json: []const u8) void {
    if (g_biometric_result) |f| f(json);
}

pub fn onNativePluginResult(request_id: []const u8, ok: bool, json: []const u8) void {
    if (g_native_plugin_result) |f| f(request_id, ok, json);
}

pub fn onWindowSize(width: u32, height: u32) void {
    if (g_window_size) |f| f(width, height);
}

/// v0.10.12：Kotlin 侧窗口销毁（含系统返回/关闭）→ 释放句柄并回收窗口 id。
pub fn onWindowDestroyed(env: ?*jni.Env, window_id: u32) void {
    if (g_window_destroyed) |f| f(env, window_id);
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

pub fn onHttpResponse(json: []const u8) void {
    if (g_http_response) |f| f(json);
}

pub fn onHttpChunk(json: []const u8) void {
    if (g_http_chunk) |f| f(json);
}

pub fn onHttpProgress(json: []const u8) void {
    if (g_http_progress) |f| f(json);
}

pub fn onWsEvent(json: []const u8) void {
    if (g_ws_event) |f| f(json);
}

pub fn onDialogResult(json: []const u8) void {
    if (g_dialog_result) |f| f(json);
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
        /// 冒烟探针是否已注入（只对首窗口跑一次）
        probe_started: bool = false,
        last_safe_area: [4]i32 = .{ 0, 0, 0, 0 },
        /// v0.10.12：真实窗口注册表（固定 8 槽；表满 create 显式 WindowLimitReached，
        /// 释放后 id 按最小空闲复用）+ 每窗 Activity/WebView 句柄（下标 = id - 1）。
        wins: window_table.Registry = .{},
        handles: [window_table.max_windows]?WinHandle = @splat(null),
        current_window: u32 = 1,
        /// v0.10.4：ACL 运行时授权表（`{files_dir}/acl.json`；与 Linux/Windows 同语义）。
        /// `install()` 里 init（path=null），`startImpl()` 拿到 files_dir 后补 path。
        /// 此前 `.capability_acl` 属空登记——本字段让登记名副其实。
        acl: acl_store.Grants = undefined,
        /// v0.10.5：HTTP 冒烟探针（仅当 intent extra `ziltHttpProbeUrl` 存在时触发）。
        /// 结果由 OkHttp 回调线程写、主线程读 → 用 atomic。
        http_probe_id: i64 = 0,
        http_probe_done: std.atomic.Value(bool) = .init(false),
        http_probe_ok: std.atomic.Value(bool) = .init(false),
        /// v0.10.9：picker 单飞（pick / save / pickFolder 共用；结果回调清除）。
        /// 第二次请求在 JNI 派发前就返回 error.PickInProgress，避免两个 SAF 流程
        /// 争抢同一个 pending 槽位（Kotlin 侧另有同样的兜底保护）。
        pick_pending: bool = false,
        /// v0.12.2：异步消息对话框单飞与发起窗口（结果回调清除）
        dialog_pending: bool = false,
        dialog_win: u32 = 1,
        /// v0.11.1：推送注册发起窗口
        push_win: u32 = 1,
        /// v0.11.0：扫码 / NFC 的发起窗口（结果只回这一个窗口）
        barcode_win: u32 = 1,
        nfc_win: u32 = 1,
        /// v0.12.1：WebSocket 连接 id → 发起窗口 + id 序列
        ws_links: mobile_ws.Links = .{},
        next_ws_id_seq: i64 = 1,
        /// v0.12.3：原生插件 requestId → 发起窗口（结果只回发起 webview）
        plugin_windows: mobile_native.RequestWindows = .{},
        plugin_fallback_win: u32 = 1,

        fn install() void {
            inst = .{ .alloc = std.heap.page_allocator };
            inst.acl = acl_store.Grants.init(inst.alloc, aclIo(), null);
            g_start = &startImpl;
            g_post = &postImpl;
            g_page_finished = &pageFinishedImpl;
            g_pick_result = &pickResultImpl;
            g_barcode_result = &barcodeResultImpl;
            g_nfc_result = &nfcResultImpl;
            g_push_result = &pushResultImpl;
            g_push_message = &pushMessageImpl;
            g_push_token = &pushTokenImpl;
            g_location_result = &locationResultImpl;
            g_biometric_result = &biometricResultImpl;
            g_native_plugin_result = &nativePluginResultImpl;
            g_window_size = &windowSizeImpl;
            g_window_destroyed = &windowDestroyedImpl;
            g_permission_result = &permissionResultImpl;
            g_lifecycle = &lifecycleImpl;
            g_safe_area = &safeAreaImpl;
            g_orientation = &orientationImpl;
            g_theme = &themeImpl;
            g_deeplink = &deeplinkImpl;
            g_back = &backImpl;
            g_http_response = &httpResponseImpl;
            g_http_chunk = &httpChunkImpl;
            g_http_progress = &httpProgressImpl;
            g_ws_event = &wsEventImpl;
            g_dialog_result = &dialogResultImpl;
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
            window_id: u32,
        ) ![]u8 {
            alog("[android] starting window={d} (app_id={s}, files={s})", .{ window_id, app_id, files_dir });

            inst.page_loaded = false;
            // 同一窗口重建（旋转/返回）时，之前挂起的 picker 结果已无处投递：
            // 清掉单飞槽位，避免此后所有 pick/save/pickFolder 永久返回 PickInProgress。
            if (inst.findHandle(window_id) != null) {
                inst.pick_pending = false;
                inst.dialog_pending = false;
            }
            // 同一窗口重建（旋转/返回）时先释放它自己的全局引用，避免泄漏
            inst.releaseWindowRefs(env, window_id);
            inst.activity = globalRef(env, activity);
            inst.webview = globalRef(env, webview);
            inst.current_window = window_id;
            inst.registerWindow(window_id, config.width, config.height) catch |err| {
                alog("[android] window register rejected id={d}: {s}", .{ window_id, @errorName(err) });
                return err;
            };
            try inst.registerHandle(window_id, activity, webview);
            // v0.10.8：各窗口共享同一沙盒根；files_dir/app_id 只初始化一次
            if (inst.files_dir.len == 0) inst.files_dir = try inst.alloc.dupe(u8, files_dir);
            if (inst.app_id.len == 0) inst.app_id = try inst.alloc.dupe(u8, app_id);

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

            // v0.10.4：ACL 授权表（与 store.json 同根）。载入失败 → 空表，启用 ACL 时
            // fail-closed（与 Linux/Windows 载入失败同结果），不会因存储异常放开权限。
            if (std.fmt.allocPrint(inst.alloc, "{s}/acl.json", .{files_dir})) |acl_path| {
                inst.acl.path = acl_path;
                inst.acl.ensureLoaded();
            } else |_| {}

            // v0.10.4：fs scope 根目录（shared_prefs / cache 不会自动存在）
            fs_shared.ensureRoots(fsEnv());

            return bootJs();
        }

        /// v0.10.4：ACL 授权表 IO（复用 store 的沙盒文件读写）。
        fn aclIo() acl_store.Io {
            return .{ .ctx = @ptrCast(&inst), .read_fn = readFile, .write_fn = writeFile };
        }

        /// v0.10.4：与 Linux / Windows 的 `aclAllowed` 同语义（委托 security.scopeAllowedWith）。
        fn aclAllowed(kind: []const u8, resource: []const u8) bool {
            return inst.acl.allowed(config.security, kind, resource);
        }

        // ------------------------------------------------------------------
        // v0.10.4：受限文件访问（`.fs`；此前 Android 无任何 fs 分支）
        // ------------------------------------------------------------------

        /// 移动端 scope → 沙盒绝对路径（v0.10.4 决策：仅 app 私有目录 + temp）。
        ///
        /// `files_dir` 由 Kotlin 传 `filesDir.absolutePath`（= `<data>/<pkg>/files`）。
        /// 目录布局符合该约定时用 Android 规范位置（`<pkg>/shared_prefs`、
        /// `<pkg>/cache`——后者可被系统按需回收）；不符合时退回 `files_dir` 下的
        /// 子目录，保证始终落在应用沙盒内、不依赖上层目录结构。
        ///   appData   → files_dir              （与 store.json 同根）
        ///   appConfig → <pkg>/shared_prefs
        ///   appCache  → <pkg>/cache
        ///   temp      → <appCache>/tmp
        /// 集合外 scope（documents/downloads/…）由 `fs_shared.mobile_scopes` 拦下，
        /// 返回 ScopeUnavailable——SAF 是 content:// URI，没有路径模型；走 picker。
        fn fsRoot(_: *anyopaque, alloc: std.mem.Allocator, scope: fs_shared.fs_api.Scope) ?[]u8 {
            const files = inst.files_dir;
            if (files.len == 0) return null;
            const canonical = std.fs.path.basename(files).len == 5 and
                std.mem.eql(u8, std.fs.path.basename(files), "files");
            const parent = if (canonical) std.fs.path.dirname(files) else null;
            return switch (scope) {
                .app_data => alloc.dupe(u8, files) catch null,
                .app_config => if (parent) |p|
                    std.fmt.allocPrint(alloc, "{s}/shared_prefs", .{p}) catch null
                else
                    std.fmt.allocPrint(alloc, "{s}/config", .{files}) catch null,
                .app_cache => if (parent) |p|
                    std.fmt.allocPrint(alloc, "{s}/cache", .{p}) catch null
                else
                    std.fmt.allocPrint(alloc, "{s}/cache", .{files}) catch null,
                .temp => if (parent) |p|
                    std.fmt.allocPrint(alloc, "{s}/cache/tmp", .{p}) catch null
                else
                    std.fmt.allocPrint(alloc, "{s}/cache/tmp", .{files}) catch null,
                else => null,
            };
        }

        const WinHandle = struct {
            id: u32,
            /// 每个窗口各自持有全局引用（窗口重建时只释放自己那份）
            activity: ?jni.jobject = null,
            webview: ?jni.jobject = null,
            loaded: bool = false,
        };

        fn registerHandle(self: *Self, id: u32, activity: jni.jobject, webview: jni.jobject) !void {
            if (id == 0 or id > window_table.max_windows) return error.InvalidWindowId;
            self.handles[id - 1] = .{
                .id = id,
                .activity = activity,
                .webview = webview,
                .loaded = false,
            };
        }

        fn findHandle(self: *Self, id: u32) ?*WinHandle {
            if (id == 0 or id > window_table.max_windows) return null;
            if (self.handles[id - 1]) |*h| return h;
            return null;
        }

        fn setHandleLoaded(self: *Self, id: u32) void {
            if (self.findHandle(id)) |h| h.loaded = true;
        }

        /// 投递到指定窗口；页面 runtime 未就绪时丢弃（与单窗口语义一致）。
        fn deliverTo(window_id: u32, json: []const u8) void {
            const h = inst.findHandle(window_id) orelse return;
            if (!h.loaded) return;
            var g = jni.acquire() orelse return;
            defer g.deinit();
            const script = std.fmt.allocPrint(
                inst.alloc,
                "if (typeof window.__ziltDeliver === 'function') window.__ziltDeliver({s})",
                .{json},
            ) catch return;
            defer inst.alloc.free(script);
            const s = jni.newString(g.env, script) orelse return;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, s);
            var args = [_]jni.jvalue{ .{ .i = @intCast(window_id) }, .{ .l = s } };
            _ = jni.callStaticVoid(g.env, "evaluateJsForWindow", "(ILjava/lang/String;)V", &args);
        }

        fn spawnWindowImpl(_: *anyopaque, opts: ipc.WindowOptions) anyerror!?u32 {
            // v0.10.12：表满（8）显式 WindowLimitReached；id 由注册表分配并复用
            const id = inst.wins.allocate() catch |err| {
                alog("[android] window.create rejected: {s}", .{@errorName(err)});
                return err;
            };
            var committed = false;
            defer if (!committed) inst.wins.release(id);
            inst.wins.register(id, opts.width, opts.height) catch |err| return err;

            var g = jni.acquire() orelse return null;
            defer g.deinit();
            const url = jni.newString(g.env, opts.url orelse "index.html") orelse return null;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, url);
            const title = jni.newString(g.env, opts.title) orelse return null;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, title);
            const id_text = std.fmt.allocPrint(inst.alloc, "{d}", .{id}) catch return null;
            defer inst.alloc.free(id_text);
            const id_str = jni.newString(g.env, id_text) orelse return null;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, id_str);
            var args = [_]jni.jvalue{ .{ .i = @intCast(id) }, .{ .l = url }, .{ .l = title } };
            const id_obj = jni.callStaticObject(g.env, "spawnWindow", "(ILjava/lang/String;Ljava/lang/String;)Ljava/lang/String;", &args) orelse {
                alog("[android] window.create failed: Bridge.spawnWindow unavailable id={d}", .{id});
                return null;
            };
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, id_obj);
            const text = jni.stringToUtf8(g.env, inst.alloc, id_obj) orelse return null;
            defer inst.alloc.free(text);
            if (text.len != 0) {
                const echoed = std.fmt.parseInt(u32, text, 10) catch return null;
                if (echoed != id) return null;
            }
            // 空串 = Kotlin 侧无宿主 Activity / 启动失败（槽位由 defer 释放）
            if (text.len == 0) {
                alog("[android] window.create failed: no host activity id={d}", .{id});
                return null;
            }
            committed = true;
            alog("[android] window.create id={d} url={s}", .{ id, opts.url orelse "index.html" });
            return id;
        }

        fn windowImpl(_: *anyopaque, id: u32, cmd: ipc.WindowCmd) bool {
            switch (cmd) {
                .close => {
                    var g = jni.acquire() orelse return false;
                    defer g.deinit();
                    const s = jni.newString(g.env, std.fmt.allocPrint(inst.alloc, "{d}", .{id}) catch return false) orelse return false;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, s);
                    var args = [_]jni.jvalue{.{ .l = s }};
                    _ = jni.callStaticVoid(g.env, "closeWindow", "(Ljava/lang/String;)V", &args);
                    return true;
                },
                else => return false,
            }
        }

        fn registerWindow(self: *Self, id: u32, width: u32, height: u32) !void {
            try self.wins.register(id, width, height);
        }

        fn setWindowState(self: *Self, id: u32, visible: bool, focused: bool) void {
            _ = self.wins.setState(id, visible, focused);
        }

        fn windowQueryEntry(backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator) ?[]u8 {
            const self: *Self = @ptrCast(@alignCast(backend));
            if (window_id == ipc.WINDOW_LIST_ALL) {
                var out: std.ArrayListUnmanaged(u8) = .empty;
                errdefer out.deinit(alloc);
                out.append(alloc, '[') catch return null;
                var emitted: usize = 0;
                for (self.wins.slots) |maybe| {
                    const row = maybe orelse continue;
                    if (emitted > 0) out.append(alloc, ',') catch return null;
                    emitted += 1;
                    const js = std.fmt.allocPrint(
                        alloc,
                        "{{\"id\":{d},\"width\":{d},\"height\":{d},\"visible\":{s},\"focused\":{s},\"title\":{f}}}",
                        .{ row.id, row.width, row.height, boolStr(row.visible), boolStr(row.focused), std.json.fmt(config.title, .{}) },
                    ) catch return null;
                    defer alloc.free(js);
                    out.appendSlice(alloc, js) catch return null;
                }
                out.append(alloc, ']') catch return null;
                return out.toOwnedSlice(alloc) catch null;
            }
            const row = self.wins.getConst(window_id) orelse return null;
            return std.fmt.allocPrint(
                alloc,
                "{{\"id\":{d},\"width\":{d},\"height\":{d},\"visible\":{s},\"focused\":{s},\"title\":{f}}}",
                .{ row.id, row.width, row.height, boolStr(row.visible), boolStr(row.focused), std.json.fmt(config.title, .{}) },
            ) catch null;
        }

        fn fsEnv() fs_shared.Env {
            return .{
                .alloc = inst.alloc,
                .ctx = @ptrCast(&inst),
                .resolve_root = fsRoot,
                .available = &fs_shared.mobile_scopes,
                .acl = &inst.acl,
                .security_options = config.security,
            };
        }

        /// 释放单个窗口持有的全局引用（只影响该窗口）。
        fn releaseWindowRefs(self: *Self, env: ?*jni.Env, window_id: u32) void {
            const h = self.findHandle(window_id) orelse return;
            if (env) |e| {
                if (e.*.DeleteGlobalRef) |del| {
                    if (h.activity) |a| del(env, a);
                    if (h.webview) |w| del(env, w);
                }
            }
            h.activity = null;
            h.webview = null;
        }

        /// v0.10.12：窗口 Activity 销毁 → 释放全局引用、清句柄并回收 id 槽位。
        fn windowDestroyedImpl(env: ?*jni.Env, window_id: u32) void {
            inst.releaseWindowRefs(env, window_id);
            if (window_id >= 1 and window_id <= window_table.max_windows) {
                inst.handles[window_id - 1] = null;
            }
            inst.wins.release(window_id);
            alog("[android] window destroyed id={d}", .{window_id});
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
        /// v0.10.6：移动 JS 插件宿主启动脚本。返回 null 表示生成失败（已记日志），
        /// 此时页面照常工作，只是 `window.zilt.mobilePlugins` 不存在。
        fn pluginBootScript() ?[]u8 {
            const root = std.fmt.allocPrint(inst.alloc, "{s}/plugins", .{inst.files_dir}) catch return null;
            defer inst.alloc.free(root);
            return mobile_plugins.bootScript(fs_shared.sharedIo(), inst.alloc, root, pluginLog) catch |e| {
                alog("[android] plugin boot script failed: {s}", .{@errorName(e)});
                return null;
            };
        }

        fn pluginLog(msg: []const u8) void {
            alog("{s}", .{msg});
        }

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
            // v0.10.6：移动 JS 插件宿主（选型 C，见 docs/ZILT.md §6.9）。
            // 必须排在 runtime_js 之后——它要给 window.zilt.invoke 挂插件路由。
            // 插件目录 `<files_dir>/plugins/*/zilt-mobile-plugin.json`；目录不存在时是空清单。
            if (pluginBootScript()) |src| {
                defer inst.alloc.free(src);
                try out.appendSlice(inst.alloc, src);
            }
            for (config.init_scripts) |script| {
                try out.append(inst.alloc, '\n');
                try out.appendSlice(inst.alloc, script);
            }
            return out.toOwnedSlice(inst.alloc);
        }

        // ------------------------------------------------------------------
        // IPC 上行
        // ------------------------------------------------------------------
        fn postImpl(window_id: u32, raw: []const u8) void {
            const json = inst.alloc.dupe(u8, raw) catch return;
            defer inst.alloc.free(json);
            handleRaw(window_id, json);
        }

        fn handleRaw(window_id: u32, raw: []const u8) void {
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
                    const ctx = context(arena.allocator(), window_id);
                    const result: []const u8 = blk: {
                        if (builtin_cmds.dispatch(ctx, inv.method, inv.args_json)) |maybe| {
                            if (maybe) |json| break :blk json;
                        } else |err| {
                            alog("[android] builtin {s} failed: {s}", .{ inv.method, @errorName(err) });
                            reject(window_id, inv.id, @errorName(err));
                            return;
                        }
                        break :blk ipc.dispatch(config.commands, ctx, inv.method, inv.args_json) catch |err| {
                            alog("[android] invoke {s} failed: {s}", .{ inv.method, @errorName(err) });
                            reject(window_id, inv.id, @errorName(err));
                            return;
                        };
                    };
                    const resp = ipc.encodeResolve(inst.alloc, inv.id, result) catch return;
                    defer inst.alloc.free(resp);
                    deliverTo(window_id, resp);
                },
                .event => |ev| {
                    if (std.mem.eql(u8, ev.name, "__zilt.androidProbe")) {
                        onProbe(ev.payload_json);
                        return;
                    }
                    var arena = std.heap.ArenaAllocator.init(inst.alloc);
                    defer arena.deinit();
                    _ = ipc.dispatchEvent(config.events, context(arena.allocator(), window_id), ev.name, ev.payload_json);
                },
                .ignore => {},
            }
        }

        fn context(alloc: std.mem.Allocator, window_id: u32) ipc.Context {
            return .{
                .allocator = alloc,
                .msg_allocator = inst.alloc,
                .backend = @ptrCast(&inst),
                .window_id = window_id,
                .commands_metadata_json = bindings.commandMetadataJson(config.commands, config.events),
                .emit_fn = emitEntry,
                .quit_fn = quitEntry,
                .clipboard_read_data_fn = clipReadData,
                .clipboard_write_data_fn = clipWriteData,
                .system_fn = systemEntry,
                .mobile_fn = mobileEntry,
                .native_plugin_fn = nativePluginEntry,
                .window_query_fn = windowQueryEntry,
                .window_fn = windowImpl,
                .spawn_window_fn = spawnWindowImpl,
                .notification_show_fn = notifShow,
            };
        }

        fn emitEntry(_: *anyopaque, window_id: u32, message_json: []const u8) void {
            deliverTo(window_id, message_json);
        }

        fn quitEntry(_: *anyopaque, code: u8) void {
            alog("[android] quit requested code={d}", .{code});
            if (jni.acquire()) |g| {
                defer g.deinit();
                _ = jni.callStaticVoid(g.env, "finishActivity", "()V", null);
            }
        }

        fn reject(window_id: u32, id: u64, name: []const u8) void {
            const resp = ipc.encodeReject(inst.alloc, id, name) catch return;
            defer inst.alloc.free(resp);
            deliverTo(window_id, resp);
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

        /// v0.11.0：只发给指定窗口的事件（扫码 / NFC 结果用）
        fn emitEventTo(window_id: u32, name: []const u8, payload: []const u8) void {
            const ev = ipc.encodeEvent(inst.alloc, name, payload) catch return;
            defer inst.alloc.free(ev);
            deliverTo(window_id, ev);
        }

        fn evalJsIn(window_id: u32, script: []const u8) void {
            var g = jni.acquire() orelse return;
            defer g.deinit();
            const s = jni.newString(g.env, script) orelse return;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, s);
            var args = [_]jni.jvalue{ .{ .i = @intCast(window_id) }, .{ .l = s } };
            _ = jni.callStaticVoid(g.env, "evaluateJsForWindow", "(ILjava/lang/String;)V", &args);
        }

        fn evalJs(script: []const u8) void {
            var g = jni.acquire() orelse return;
            defer g.deinit();
            _ = jni.callWithString(g.env, "evaluateJs", "(Ljava/lang/String;)V", script, false);
        }

        // ------------------------------------------------------------------
        // 页面完成 / 探针
        // ------------------------------------------------------------------
        fn pageFinishedImpl(window_id: u32) void {
            inst.page_loaded = true;
            inst.setHandleLoaded(window_id);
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
                evalJsIn(window_id, js);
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
            // 冒烟探针只给首窗口注入一次：探针内部会 window.create，
            // 每窗都跑会递归开窗（实测 1→9 窗口）。
            if (window_id != 1 or inst.probe_started) return;
            inst.probe_started = true;
            // v0.12.2：探针的对话框段只在原生配置了自动响应脚本（intent extra ziltDialogAuto）时执行，
            // 避免普通启动/本地调试卡在无人点击的模态框上。
            const auto_flag = if (dialogAutoEnabled()) "true" else "false";
            const probe_script = std.fmt.allocPrint(inst.alloc, "window.__ziltDialogAuto = {s};\n{s}", .{ auto_flag, probe_js }) catch null;
            const script: []const u8 = if (probe_script) |s| s else probe_js;
            defer if (probe_script) |s| inst.alloc.free(s);
            var g = jni.acquire() orelse return;
            defer g.deinit();
            _ = jni.callWithString(g.env, "evaluateJs", "(Ljava/lang/String;)V", script, false);
            // v0.10.5：HTTP 冒烟（仅 intent extra 存在时）
            startHttpProbe();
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
            alog("[android] clipHtmlOk={s} bioStatusFields={s} pickerApiOk={s}", .{
                jsonField(payload, "clipHtmlOk"),
                jsonField(payload, "bioStatusFields"),
                jsonField(payload, "pickerApiOk"),
            });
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
            alog("[android] geoWired={s}", .{jsonField(payload, "geoWired")});
            alog("[android] bioWired={s} bioAvail={s}", .{
                jsonField(payload, "bioWired"), jsonField(payload, "bioAvail"),
            });
            // v0.11.0：条码 API 是否注入（真开相机会挡住后续断言，故只验存在）
            alog("[android] barcode api={s} nfc api={s}", .{
                jsonField(payload, "barcodeApiOk"), jsonField(payload, "nfcApiOk"),
            });
            alog("[android] push api={s}", .{jsonField(payload, "pushApiOk")});
            alog("[android] sql ok={s} err={s}", .{
                jsonField(payload, "sqlOk"), jsonField(payload, "sqlErr"),
            });
            alog("[android] ws ok={s} err={s}", .{
                jsonField(payload, "wsOk"), jsonField(payload, "wsErr"),
            });
            alog("[android] dialog api={s}", .{jsonField(payload, "dialogApiOk")});
            alog("[android] dialog ok={s} err={s}", .{
                jsonField(payload, "dialogOk"), jsonField(payload, "dialogErr"),
            });
            alog("[android] nativeOk={s} nativeList={s}", .{
                jsonField(payload, "nativeOk"), jsonField(payload, "nativeList"),
            });
            // v0.12.3：原生插件窗口上下文 + 旧签名兼容
            alog("[android] nativeCtx ok={s} legacyOk={s} ctx={s}", .{
                jsonField(payload, "nativeCtxOk"), jsonField(payload, "legacyOk"),
                jsonField(payload, "nativeCtx"),
            });
            alog("[android] winListOk={s} winList={s}", .{
                jsonField(payload, "winListOk"), jsonField(payload, "winList"),
            });
            alog("[android] win2Ok={s} win2List={s}", .{
                jsonField(payload, "win2Ok"), jsonField(payload, "win2List"),
            });
            // v0.10.6：JS 插件宿主（-1 = runtime 未注入 window.zilt.mobilePlugins）
            alog("[android] mobilePlugins count={s} names={s}", .{
                jsonField(payload, "pluginCount"), jsonField(payload, "pluginNames"),
            });
            alog("[android] plugin invoke={s} err={s}", .{
                jsonField(payload, "pluginInvoke"), jsonField(payload, "pluginErr"),
            });
            alog("[android] plugin catalog rawLen={s} parseErr={s}", .{
                jsonField(payload, "pluginCatLen"), jsonField(payload, "pluginCatErr"),
            });
        }

        // ------------------------------------------------------------------
        // 生命周期 / UI 事件
        // ------------------------------------------------------------------
        fn lifecycleImpl(event: []const u8) void {
            alog("[android] lifecycle {s}", .{event});
            if (std.mem.eql(u8, event, "background")) inst.setWindowState(1, false, false) else if (std.mem.eql(u8, event, "foreground")) inst.setWindowState(1, true, false) else if (std.mem.eql(u8, event, "active")) inst.setWindowState(1, true, true) else if (std.mem.eql(u8, event, "inactive")) inst.setWindowState(1, true, false);
            const payload = std.fmt.allocPrint(inst.alloc, "{{\"state\":{f},\"event\":{f}}}", .{
                std.json.fmt(event, .{}), std.json.fmt(event, .{}),
            }) catch return;
            defer inst.alloc.free(payload);
            emitEvent("mobileLifecycle", payload);
        }

        fn windowSizeImpl(width: u32, height: u32) void {
            if (width == 0 or height == 0) return;
            inst.registerWindow(1, width, height) catch {};
            alog("[android] window size {d}x{d}", .{ width, height });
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
        fn locationResultImpl(json: []const u8) void {
            alog("[android] location result {s}", .{json});
            emitEvent("mobileLocation", json);
        }

        const NativePluginArgs = struct {
            plugin: []const u8 = "",
            command: []const u8 = "",
            request_id: []const u8 = "",
            payload: []const u8 = "null",
        };

        fn nativePluginEntry(_: *anyopaque, window_id: u32, alloc: std.mem.Allocator, action: []const u8, args_json: []const u8) anyerror![]u8 {
            if (std.mem.eql(u8, action, "list")) {
                var g = jni.acquire() orelse return error.MobileNotAvailable;
                defer g.deinit();
                const s = jni.callStaticObject(g.env, "nativePluginsList", "()Ljava/lang/String;", null) orelse
                    return error.JniStringFailed;
                defer if (g.env.*.DeleteLocalRef) |del| del(g.env, s);
                return jni.stringToUtf8(g.env, alloc, s) orelse error.JniStringFailed;
            }
            if (std.mem.eql(u8, action, "invoke")) {
                const parsed = std.json.parseFromSlice(NativePluginArgs, alloc, args_json, .{ .ignore_unknown_fields = true }) catch
                    return error.InvalidArgs;
                defer parsed.deinit();
                const a = parsed.value;
                if (a.request_id.len == 0) return error.MissingRequestId;
                // v0.12.3：记录发起窗口，结果按 requestId 路由；上下文（Activity / window_id /
                // 主线程标记）由 Kotlin 侧在主线程组装后传给插件回调
                _ = inst.plugin_windows.add(a.request_id, window_id);
                inst.plugin_fallback_win = window_id;
                var g = jni.acquire() orelse return error.MobileNotAvailable;
                defer g.deinit();
                const plugin = jni.newString(g.env, a.plugin) orelse return error.JniStringFailed;
                defer if (g.env.*.DeleteLocalRef) |del| del(g.env, plugin);
                const command = jni.newString(g.env, a.command) orelse return error.JniStringFailed;
                defer if (g.env.*.DeleteLocalRef) |del| del(g.env, command);
                const payload = jni.newString(g.env, a.payload) orelse return error.JniStringFailed;
                defer if (g.env.*.DeleteLocalRef) |del| del(g.env, payload);
                const rid = jni.newString(g.env, a.request_id) orelse return error.JniStringFailed;
                defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rid);
                var args = [_]jni.jvalue{
                    .{ .l = plugin }, .{ .l = command }, .{ .l = payload }, .{ .l = rid }, .{ .i = @intCast(window_id) },
                };
                _ = jni.callStaticVoid(g.env, "invokeNativePluginWithContext", "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;I)V", &args);
                alog("[android] nativePlugin invoke plugin={s} cmd={s} id={s} win={d}", .{ a.plugin, a.command, a.request_id, window_id });
                return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                    std.json.fmt(a.request_id, .{}),
                });
            }
            return error.UnknownNativePluginAction;
        }

        fn nativePluginResultImpl(request_id: []const u8, ok: bool, json: []const u8) void {
            const payload = if (ok)
                std.fmt.allocPrint(inst.alloc, "{{\"requestId\":{f},\"ok\":true,\"result\":{s}}}", .{
                    std.json.fmt(request_id, .{}), json,
                }) catch return
            else
                std.fmt.allocPrint(inst.alloc, "{{\"requestId\":{f},\"ok\":false,\"error\":{f}}}", .{
                    std.json.fmt(request_id, .{}), std.json.fmt(json, .{}),
                }) catch return;
            defer inst.alloc.free(payload);
            // v0.12.3：结果只回发起窗口；映射缺失时回落广播（旧路径）
            if (inst.plugin_windows.windowOf(request_id)) |win| {
                inst.plugin_windows.remove(request_id);
                emitEventTo(win, "nativePluginResult", payload);
            } else {
                emitEvent("nativePluginResult", payload);
            }
        }

        fn biometricResultImpl(json: []const u8) void {
            alog("[android] biometric result {s}", .{json});
            emitEvent("mobileBiometric", json);
        }

        fn pickResultImpl(json: []const u8) void {
            inst.pick_pending = false;
            alog("[android] pick result {s}", .{json});
            emitEvent("mobilePick", json);
        }

        fn dialogResultImpl(json: []const u8) void {
            inst.dialog_pending = false;
            alog("[android] dialog result {s}", .{json});
            emitEventTo(inst.dialog_win, "mobileDialog", json);
        }

        fn dialogAutoEnabled() bool {
            var g = jni.acquire() orelse return false;
            defer g.deinit();
            const out = jni.callStaticObject(g.env, "dialogAuto", "()Ljava/lang/String;", null) orelse return false;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
            const s = jni.stringToUtf8(g.env, inst.alloc, out) orelse return false;
            defer inst.alloc.free(s);
            return s.len > 0;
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
            reason: []const u8 = "",
            request_id: []const u8 = "",
            multiple: bool = false,
            mime_types: []const []const u8 = &.{},
            /// v0.10.9：save 的源文件（沙盒内绝对路径）与建议文件名 / MIME
            path: []const u8 = "",
            suggested_name: []const u8 = "",
            mime_type: []const u8 = "",
            /// v0.10.9：生物识别是否允许回退到设备密码/图案
            allow_device_credential: bool = false,
            /// v0.11.0：扫码格式列表 / NFC 待写记录（JSON 字符串，原样转交 Kotlin）
            formats_json: []const u8 = "[]",
            records_json: []const u8 = "[]",
            /// v0.11.1：推送前台展示策略（banner | none）
            foreground: []const u8 = "banner",
            /// v0.12.2：异步消息对话框（__zilt.mobile action=dialog）
            ok_text: []const u8 = "",
            cancel_text: []const u8 = "",
            default_value: []const u8 = "",
            placeholder: []const u8 = "",
            required: bool = false,
            max_length: u32 = 0,
            trim: bool = false,
            destructive: bool = false,
        };

        fn mobileEntry(_: *anyopaque, window_id: u32, alloc: std.mem.Allocator, action: []const u8, args_json: []const u8) anyerror![]u8 {
            const parsed = std.json.parseFromSlice(MobileArgs, alloc, args_json, .{ .ignore_unknown_fields = true }) catch
                return error.InvalidArgs;
            defer parsed.deinit();
            const a = parsed.value;
            if (std.mem.eql(u8, action, "share")) return share(alloc, a.text, a.url, a.title);
            if (std.mem.eql(u8, action, "haptic")) return haptic(alloc, a.kind);
            // v0.12.2：异步消息对话框（message / confirm / ask；结果经 mobileDialog 事件回传）
            if (std.mem.eql(u8, action, "dialog")) return presentDialog(alloc, a, window_id);
            if (std.mem.eql(u8, action, "pick")) return pick(alloc, a);
            if (std.mem.eql(u8, action, "save")) return presentSave(alloc, a);
            if (std.mem.eql(u8, action, "pickFolder")) return presentPickFolder(alloc, a);
            if (std.mem.eql(u8, action, "location")) return requestLocation(alloc, a);
            if (std.mem.eql(u8, action, "biometricStatus")) return biometricStatus(alloc);
            if (std.mem.eql(u8, action, "biometric")) return authenticateBiometric(alloc, a);
            // v0.11.0：条码 / NFC（结果经 nativeOnBarcodeResult / nativeOnNfcResult 回传）
            if (std.mem.eql(u8, action, "barcode")) return startBarcode(alloc, a, window_id);
            if (std.mem.eql(u8, action, "nfcRead")) return startNfc(alloc, a, window_id, "read");
            if (std.mem.eql(u8, action, "nfcWrite")) return startNfc(alloc, a, window_id, "write");
            // v0.11.1：远程推送注册（FCM；结果经 pushNotification 事件回传）
            if (std.mem.eql(u8, action, "pushRegister")) return startPushRegister(alloc, a, window_id);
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

        fn presentDialog(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            const action = mobile_dialog.parseAction(a.kind) orelse return error.InvalidDialogArgs;
            const req = mobile_dialog.Request{
                .action = action,
                .text = a.text,
                .title = a.title,
                .ok_text = a.ok_text,
                .cancel_text = a.cancel_text,
                .default_value = a.default_value,
                .placeholder = a.placeholder,
                .required = a.required,
                .max_length = a.max_length,
                .trim = a.trim,
                .destructive = a.destructive,
            };
            mobile_dialog.validate(req) catch return error.InvalidDialogArgs;
            if (inst.dialog_pending) return error.DialogInProgress;
            var g = jni.acquire() orelse return error.NoDialogHost;
            defer g.deinit();
            const rid = jni.newString(g.env, a.request_id) orelse return error.MobileNotAvailable;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rid);
            const act = jni.newString(g.env, action.name()) orelse return error.MobileNotAvailable;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, act);
            const title = jni.newString(g.env, a.title) orelse return error.MobileNotAvailable;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, title);
            const text = jni.newString(g.env, a.text) orelse return error.MobileNotAvailable;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, text);
            const ok_text = jni.newString(g.env, a.ok_text) orelse return error.MobileNotAvailable;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, ok_text);
            const cancel_text = jni.newString(g.env, a.cancel_text) orelse return error.MobileNotAvailable;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, cancel_text);
            const default_value = jni.newString(g.env, a.default_value) orelse return error.MobileNotAvailable;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, default_value);
            const placeholder = jni.newString(g.env, a.placeholder) orelse return error.MobileNotAvailable;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, placeholder);
            var args = [_]jni.jvalue{
                .{ .i = @intCast(window_id) },
                .{ .l = rid },
                .{ .l = act },
                .{ .l = title },
                .{ .l = text },
                .{ .l = ok_text },
                .{ .l = cancel_text },
                .{ .l = default_value },
                .{ .l = placeholder },
                .{ .z = if (a.required) 1 else 0 },
                .{ .i = @intCast(a.max_length) },
                .{ .z = if (a.trim) 1 else 0 },
                .{ .z = if (a.destructive) 1 else 0 },
            };
            const out = jni.callStaticObject(
                g.env,
                "presentDialog",
                "(ILjava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;ZIZZ)Ljava/lang/String;",
                &args,
            ) orelse return error.MobileNotAvailable;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
            const status = jni.stringToUtf8(g.env, inst.alloc, out) orelse return error.MobileNotAvailable;
            defer inst.alloc.free(status);
            if (!std.mem.eql(u8, status, "ok")) {
                alog("[android] dialog rejected kind={s} id={s} status={s}", .{ action.name(), a.request_id, status });
                if (std.mem.eql(u8, status, "E:NoDialogHost")) return error.NoDialogHost;
                return error.MobileNotAvailable;
            }
            inst.dialog_pending = true;
            inst.dialog_win = window_id;
            alog("[android] dialog presented kind={s} id={s}", .{ action.name(), a.request_id });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn pick(alloc: std.mem.Allocator, a: MobileArgs) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (inst.pick_pending) return error.PickInProgress;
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
            inst.pick_pending = true;
            if (!jni.callStaticVoid(g.env, "presentPicker", "(Ljava/lang/String;Ljava/lang/String;Z)V", &args)) {
                inst.pick_pending = false;
                return error.MobileNotAvailable;
            }
            alog("[android] pick presented kind={s} multiple={s} id={s}", .{
                a.kind, boolStr(a.multiple), a.request_id,
            });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        /// v0.10.9：另存为（SAF ACTION_CREATE_DOCUMENT）。结果经 nativeOnPickResult →
        /// `mobilePick` 事件回传 {requestId, ok, cancelled, path:<uri>, uri}。
        fn presentSave(alloc: std.mem.Allocator, a: MobileArgs) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (a.path.len == 0) return error.MissingPath;
            if (inst.pick_pending) return error.PickInProgress;
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const rid = jni.newString(g.env, a.request_id) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rid);
            const src = jni.newString(g.env, a.path) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, src);
            const name = jni.newString(g.env, a.suggested_name) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, name);
            const mime = jni.newString(g.env, a.mime_type) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, mime);
            var args = [_]jni.jvalue{
                .{ .l = rid }, .{ .l = src }, .{ .l = name }, .{ .l = mime },
            };
            inst.pick_pending = true;
            if (!jni.callStaticVoid(
                g.env,
                "presentSave",
                "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)V",
                &args,
            )) {
                inst.pick_pending = false;
                return error.MobileNotAvailable;
            }
            alog("[android] save presented id={s} mime={s}", .{ a.request_id, a.mime_type });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        /// v0.10.9：文件夹选择（SAF ACTION_OPEN_DOCUMENT_TREE）。结果经同一
        /// `mobilePick` 事件回传 {requestId, ok, cancelled, path:<uri>, uri}。
        fn presentPickFolder(alloc: std.mem.Allocator, a: MobileArgs) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            if (inst.pick_pending) return error.PickInProgress;
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const rid = jni.newString(g.env, a.request_id) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rid);
            var args = [_]jni.jvalue{.{ .l = rid }};
            inst.pick_pending = true;
            if (!jni.callStaticVoid(g.env, "presentPickFolder", "(Ljava/lang/String;)V", &args)) {
                inst.pick_pending = false;
                return error.MobileNotAvailable;
            }
            alog("[android] pickFolder presented id={s}", .{a.request_id});
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn requestLocation(alloc: std.mem.Allocator, a: MobileArgs) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const rid = jni.newString(g.env, a.request_id) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rid);
            var args = [_]jni.jvalue{.{ .l = rid }};
            _ = jni.callStaticVoid(g.env, "requestLocation", "(Ljava/lang/String;)V", &args);
            alog("[android] location requested id={s}", .{a.request_id});
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn biometricStatus(alloc: std.mem.Allocator) ![]u8 {
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const s = jni.callStaticObject(g.env, "biometricStatus", "()Ljava/lang/String;", null) orelse
                return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, s);
            return jni.stringToUtf8(g.env, alloc, s) orelse error.JniStringFailed;
        }

        fn authenticateBiometric(alloc: std.mem.Allocator, a: MobileArgs) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const rid = jni.newString(g.env, a.request_id) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rid);
            const reason = jni.newString(g.env, a.reason) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, reason);
            var args = [_]jni.jvalue{
                .{ .l = rid },
                .{ .l = reason },
                .{ .z = if (a.allow_device_credential) 1 else 0 },
            };
            _ = jni.callStaticVoid(g.env, "authenticateBiometric", "(Ljava/lang/String;Ljava/lang/String;Z)V", &args);
            alog("[android] biometric requested id={s} deviceCredential={s}", .{
                a.request_id, boolStr(a.allow_device_credential),
            });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        /// v0.11.0：打开扫码页（CameraX + ML Kit）；结果经 nativeOnBarcodeResult 回传
        fn startBarcode(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const rid = jni.newString(g.env, a.request_id) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rid);
            const fmts = jni.newString(g.env, a.formats_json) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, fmts);
            var args = [_]jni.jvalue{ .{ .l = rid }, .{ .l = fmts } };
            inst.barcode_win = window_id;
            if (!jni.callStaticVoid(g.env, "presentBarcode", "(Ljava/lang/String;Ljava/lang/String;)V", &args)) {
                return error.BarcodeUnavailable;
            }
            alog("[android] barcode presented id={s}", .{a.request_id});
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        /// v0.11.0：NFC NDEF 读 / 写（前台 reader mode）
        fn startNfc(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32, mode: []const u8) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const rid = jni.newString(g.env, a.request_id) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rid);
            const m = jni.newString(g.env, mode) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, m);
            const recs = jni.newString(g.env, a.records_json) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, recs);
            var args = [_]jni.jvalue{ .{ .l = rid }, .{ .l = m }, .{ .l = recs } };
            inst.nfc_win = window_id;
            if (!jni.callStaticVoid(g.env, "startNfc", "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)V", &args)) {
                return error.NfcUnavailable;
            }
            alog("[android] nfc {s} id={s}", .{ mode, a.request_id });
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        /// v0.11.0：Kotlin 扫码结果 → `mobileBarcode` 事件（只发发起窗口）
        fn barcodeResultImpl(json: []const u8) void {
            alog("[android] barcode result {s}", .{json});
            emitEventTo(inst.barcode_win, "mobileBarcode", json);
        }

        /// v0.11.0：Kotlin NFC 结果 → `mobileNfc` 事件
        fn nfcResultImpl(json: []const u8) void {
            alog("[android] nfc result {s}", .{json});
            emitEventTo(inst.nfc_win, "mobileNfc", json);
        }

        /// v0.11.1：推送注册（FCM token / 权限状态；Kotlin → nativeOnPushResult）
        fn startPushRegister(alloc: std.mem.Allocator, a: MobileArgs, window_id: u32) ![]u8 {
            if (a.request_id.len == 0) return error.MissingRequestId;
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();
            const rid = jni.newString(g.env, a.request_id) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rid);
            const fg = jni.newString(g.env, if (std.mem.eql(u8, a.foreground, "none")) "none" else "banner") orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, fg);
            var args = [_]jni.jvalue{ .{ .l = rid }, .{ .l = fg } };
            inst.push_win = window_id;
            if (!jni.callStaticVoid(g.env, "requestPushRegister", "(Ljava/lang/String;Ljava/lang/String;)V", &args)) {
                return error.PushUnavailable;
            }
            alog("[android] push register requested id={s}", .{a.request_id});
            return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
                std.json.fmt(a.request_id, .{}),
            });
        }

        fn pushResultImpl(json: []const u8) void {
            alog("[android] push result {s}", .{json});
            emitEventTo(inst.push_win, "pushNotification", json);
        }

        fn pushMessageImpl(json: []const u8) void {
            alog("[android] push message {s}", .{json});
            emitEvent("pushNotification", json);
        }

        fn pushTokenImpl(token: []const u8) void {
            alog("[android] push token refreshed", .{});
            const payload = std.fmt.allocPrint(
                inst.alloc,
                "{{\"kind\":\"token\",\"platform\":\"android\",\"token\":{f}}}",
                .{std.json.fmt(token, .{})},
            ) catch return;
            defer inst.alloc.free(payload);
            emitEvent("pushNotification", payload);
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
        /// v0.10.9：text / html / files 三格式（Kotlin 侧 ClipboardManager）。
        /// image 明确不支持 → ClipboardFormatUnavailable（不做假实现）。
        fn clipReadData(_: *anyopaque, _: u32, alloc: std.mem.Allocator, format: clipboard.Format) anyerror!?clipboard.Data {
            switch (format) {
                .text => {
                    var g = jni.acquire() orelse return error.ClipboardNotAvailable;
                    defer g.deinit();
                    const out = jni.callStaticObject(g.env, "clipboardRead", "()Ljava/lang/String;", null) orelse return null;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
                    const text = jni.stringToUtf8(g.env, alloc, out) orelse return null;
                    return clipboard.Data{ .text = text };
                },
                .html => {
                    var g = jni.acquire() orelse return error.ClipboardNotAvailable;
                    defer g.deinit();
                    const out = jni.callStaticObject(g.env, "clipboardReadHtml", "()Ljava/lang/String;", null) orelse return null;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
                    const html = jni.stringToUtf8(g.env, alloc, out) orelse return null;
                    return clipboard.Data{ .html = html };
                },
                .files => {
                    var g = jni.acquire() orelse return error.ClipboardNotAvailable;
                    defer g.deinit();
                    // Kotlin 返回 URI 字符串的 JSON 数组；空 → null（无文件可读）
                    const out = jni.callStaticObject(g.env, "clipboardReadFiles", "()Ljava/lang/String;", null) orelse return null;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
                    const json = jni.stringToUtf8(g.env, alloc, out) orelse return null;
                    defer alloc.free(json);
                    const files = std.json.parseFromSliceLeaky([]const []const u8, alloc, json, .{}) catch return null;
                    return clipboard.Data{ .files = files };
                },
                .image => return error.ClipboardFormatUnavailable,
            }
        }

        fn clipWriteData(_: *anyopaque, _: u32, data: clipboard.Data) anyerror!void {
            switch (data) {
                .text => |t| {
                    var g = jni.acquire() orelse return error.ClipboardNotAvailable;
                    defer g.deinit();
                    _ = jni.callWithString(g.env, "clipboardWrite", "(Ljava/lang/String;)V", t, false);
                },
                .html => |h| {
                    var g = jni.acquire() orelse return error.ClipboardNotAvailable;
                    defer g.deinit();
                    if (!jni.callWithString(g.env, "clipboardWriteHtml", "(Ljava/lang/String;)V", h, false)) {
                        return error.ClipboardWriteFailed;
                    }
                },
                .files => |files| {
                    // Kotlin 侧按 JSON 数组解析，再逐项经 FileProvider 转 content://
                    const json = try std.json.Stringify.valueAlloc(inst.alloc, files, .{});
                    defer inst.alloc.free(json);
                    var g = jni.acquire() orelse return error.ClipboardNotAvailable;
                    defer g.deinit();
                    const out = jni.callWithString(
                        g.env,
                        "clipboardWriteFiles",
                        "(Ljava/lang/String;)Ljava/lang/String;",
                        json,
                        true,
                    ) orelse return error.ClipboardWriteFailed;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
                    const status = jni.stringToUtf8(g.env, inst.alloc, out) orelse return error.ClipboardWriteFailed;
                    defer inst.alloc.free(status);
                    if (!std.mem.eql(u8, status, "ok")) {
                        alog("[android] clipboard files write failed: {s}", .{status});
                        return error.ClipboardWriteFailed;
                    }
                },
                .image => return error.ClipboardFormatUnavailable,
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

        fn systemEntry(_: *anyopaque, window_id: u32, alloc: std.mem.Allocator, req: system_api.Request) anyerror!system_api.Result {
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
                // v0.10.4：运行时授权（list / grant / revoke），落盘 acl.json
                .acl => |op| return inst.acl.runOp(op, alloc),
                // v0.10.4：受限文件访问（仅 app 私有 scope；集合外 → ScopeUnavailable）
                .fs => |op| return fs_shared.runOp(fsEnv(), op, alloc),
                // v0.12.0：SQL（JNI → Kotlin SQLiteDatabase；与桌面同一契约）
                .sql => |op| return runSqlOp(op, alloc),
                // v0.10.5：HTTP（JNI → Kotlin OkHttp 异步；结果回传 httpResponse/httpChunk）
                .http => |op| return runHttpOp(op, alloc),
                // v0.12.1：WebSocket（JNI → Kotlin OkHttp WebSocket → wsEvent）
                .ws => |op| return runWsOp(op, alloc, window_id),
                else => return error.SystemNotAvailable,
            }
        }

        // ------------------------------------------------------------------
        // v0.12.1：WebSocket（JNI + Kotlin OkHttp WebSocket）
        //
        // 与桌面 ws 语义对齐：
        //   * ACL 复用 http scope（aclAllowed("http", url)）；`insecure_tls` 不支持；
        //   * 明文 ws:// 走 NetworkSecurityPolicy 预检（与 HTTP 同策略）；
        //   * open/message/close/error 全走 `wsEvent`（id/kind/data/binary/code/err），
        //     事件只回发起窗口；close/error 后释放 id→窗口映射；
        //   * 二进制消息 data 为 base64 + binary:true（与 Linux/macOS 对齐）。
        // ------------------------------------------------------------------

        const AndroidWsMsg = struct {
            id: i64 = 0,
            kind: []const u8 = "",
            data: []const u8 = "",
            binary: bool = false,
            code: u16 = 0,
            err: []const u8 = "",
        };

        fn wsEventImpl(json: []const u8) void {
            const parsed = std.json.parseFromSlice(AndroidWsMsg, inst.alloc, json, .{ .ignore_unknown_fields = true }) catch return;
            defer parsed.deinit();
            const m = parsed.value;
            if (m.kind.len == 0) return;
            const win = inst.ws_links.windowOf(m.id) orelse 1;
            const payload = mobile_ws.eventPayload(inst.alloc, m.id, m.kind, m.data, m.binary, m.code, m.err) catch return;
            defer inst.alloc.free(payload);
            if (std.mem.eql(u8, m.kind, "close") or std.mem.eql(u8, m.kind, "error")) inst.ws_links.remove(m.id);
            emitEventTo(win, "wsEvent", payload);
            alog("[android] [ws] event kind={s} id={d} win={d}", .{ m.kind, m.id, win });
        }

        fn runWsOp(op: system_api.WsOp, alloc: std.mem.Allocator, window_id: u32) !system_api.Result {
            switch (op) {
                .connect => |req| {
                    if (!aclAllowed("http", req.url)) {
                        alog("[ws] denied: {s}", .{req.url});
                        return error.PermissionDenied;
                    }
                    if (req.insecure_tls) return error.InsecureTlsUnsupported;
                    if (http_shared.isCleartext(req.url)) {
                        const host = http_shared.hostOf(req.url) orelse return error.InvalidUrl;
                        if (!cleartextPermitted(host)) {
                            alog("[ws] cleartext denied by platform: {s}", .{host});
                            return error.CleartextNotAllowed;
                        }
                    }
                    const id = if (req.id != 0) req.id else blk: {
                        const v = inst.next_ws_id_seq;
                        inst.next_ws_id_seq += 1;
                        break :blk v;
                    };
                    var g = jni.acquire() orelse return error.MobileNotAvailable;
                    defer g.deinit();
                    const uj = try jsonStr(alloc, req.url);
                    defer alloc.free(uj);
                    const hj = try jsonStr(alloc, req.headers);
                    defer alloc.free(hj);
                    const json = try std.fmt.allocPrint(alloc, "{{\"id\":{d},\"url\":{s},\"headers\":{s}}}", .{ id, uj, hj });
                    defer alloc.free(json);
                    const js = jni.newString(g.env, json) orelse return error.WsUnavailable;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, js);
                    inst.ws_links.add(id, window_id);
                    errdefer inst.ws_links.remove(id);
                    var args = [_]jni.jvalue{.{ .l = js }};
                    const out = jni.callStaticObject(g.env, "wsConnect", "(Ljava/lang/String;)Ljava/lang/String;", &args) orelse
                        return error.WsUnavailable;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
                    const status = jni.stringToUtf8(g.env, alloc, out) orelse return error.WsUnavailable;
                    defer alloc.free(status);
                    if (!std.mem.eql(u8, status, "ok")) {
                        alog("[ws] connect failed: {s} url={s}", .{ status, req.url });
                        return if (std.mem.eql(u8, status, "E:InvalidUrl")) error.InvalidUrl else error.WsUnavailable;
                    }
                    alog("[android] [ws] connect id={d} {s}", .{ id, req.url });
                    return .{ .json = try std.fmt.allocPrint(alloc, "{{\"id\":{d}}}", .{id}) };
                },
                .send => |req| {
                    var g = jni.acquire() orelse return error.MobileNotAvailable;
                    defer g.deinit();
                    const ds = jni.newString(g.env, req.data) orelse return error.WsSendFailed;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, ds);
                    var args = [_]jni.jvalue{ .{ .j = req.id }, .{ .l = ds } };
                    const out = jni.callStaticObject(g.env, "wsSend", "(JLjava/lang/String;)Ljava/lang/String;", &args) orelse
                        return error.WsSendFailed;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
                    const status = jni.stringToUtf8(g.env, alloc, out) orelse return error.WsSendFailed;
                    defer alloc.free(status);
                    if (std.mem.eql(u8, status, "ok")) return .{ .ok = true };
                    if (std.mem.eql(u8, status, "E:NotFound")) return error.WsNotFound;
                    return error.WsSendFailed;
                },
                .close => |req| {
                    var g = jni.acquire() orelse return error.MobileNotAvailable;
                    defer g.deinit();
                    const rs = jni.newString(g.env, req.reason) orelse return error.WsCloseFailed;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, rs);
                    var args = [_]jni.jvalue{
                        .{ .j = req.id },
                        .{ .i = @intCast(req.code) },
                        .{ .l = rs },
                    };
                    const out = jni.callStaticObject(g.env, "wsClose", "(JILjava/lang/String;)Ljava/lang/String;", &args) orelse
                        return error.WsCloseFailed;
                    defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
                    const status = jni.stringToUtf8(g.env, alloc, out) orelse return error.WsCloseFailed;
                    defer alloc.free(status);
                    if (std.mem.eql(u8, status, "ok")) return .{ .ok = true };
                    if (std.mem.eql(u8, status, "E:NotFound")) return error.WsNotFound;
                    return error.WsCloseFailed;
                },
            }
        }

        // ------------------------------------------------------------------
        // v0.12.0：SQL（JNI + Kotlin `SQLiteDatabase`）
        //
        // 语义与桌面 sqlite_ffi 对齐：query → 行集 JSON、execute → {changes,last_id}、
        // migrate 单连接事务化并写 PRAGMA user_version。Android 无公开 NDK SQLite
        // 符号，走系统 `android.database.sqlite`（零新依赖）；错误字符串以 "E:" 前缀
        // 回传，统一映射 `SqliteFailed`。数据库路径由前端传入，OS 沙盒保证仅应用
        // 可写路径可用（与桌面一致不额外做能力级 ACL）。
        // ------------------------------------------------------------------

        fn runSqlOp(op: system_api.SqlOp, alloc: std.mem.Allocator) !system_api.Result {
            // v0.12.5：非 SQLite 引擎走纯 Zig TCP 驱动（不经 Android SQLiteDatabase JNI）
            {
                const sql_drivers = @import("../../sql_drivers.zig");
                if (sql_drivers.engineOf(op) != .sqlite) return sql_drivers.runSqlNetworkOp(op, alloc);
            }
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();

            if (op == .migrate) {
                const m = op.migrate;
                const db = jni.newString(g.env, m.db) orelse return error.SqliteFailed;
                defer if (g.env.*.DeleteLocalRef) |del| del(g.env, db);
                const stmts = sql_shared.serializeStatementsJson(inst.alloc, m.statements) catch return error.OutOfMemory;
                defer inst.alloc.free(stmts);
                const sj = jni.newString(g.env, stmts) orelse return error.SqliteFailed;
                defer if (g.env.*.DeleteLocalRef) |del| del(g.env, sj);
                var args = [_]jni.jvalue{ .{ .l = db }, .{ .l = sj }, .{ .i = @intCast(m.version) } };
                const out = jni.callStaticObject(g.env, "sqlMigrate", "(Ljava/lang/String;Ljava/lang/String;I)Ljava/lang/String;", &args) orelse
                    return error.SqliteFailed;
                defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
                const text = jni.stringToUtf8(g.env, inst.alloc, out) orelse return error.SqliteFailed;
                defer inst.alloc.free(text);
                if (!std.mem.eql(u8, text, "OK")) {
                    alog("[sql] migrate failed: {s} (db={s})", .{ text, m.db });
                    return error.SqliteFailed;
                }
                alog("[android] [sql] migrated to v{d} ({d} statements)", .{ m.version, m.statements.len });
                return .{ .ok = true };
            }

            const q = switch (op) {
                .query => |x| x,
                .execute => |x| x,
                .migrate => unreachable,
            };
            const db = jni.newString(g.env, q.db) orelse return error.SqliteFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, db);
            const sq = jni.newString(g.env, q.sql) orelse return error.SqliteFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, sq);
            const pj = sql_shared.serializeParamsJson(inst.alloc, q.params) catch return error.OutOfMemory;
            defer inst.alloc.free(pj);
            const ps = jni.newString(g.env, pj) orelse return error.SqliteFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, ps);
            var args = [_]jni.jvalue{
                .{ .l = db },
                .{ .l = sq },
                .{ .l = ps },
                .{ .z = if (op == .query) 1 else 0 },
            };
            const out = jni.callStaticObject(g.env, "sqlExec", "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Z)Ljava/lang/String;", &args) orelse {
                alog("[sql] {s} failed: JNI bridge unavailable", .{@tagName(op)});
                return error.SqliteFailed;
            };
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
            const text = jni.stringToUtf8(g.env, alloc, out) orelse return error.SqliteFailed;
            if (text.len > 1 and text[0] == 'E' and text[1] == ':') {
                alog("[sql] {s} failed: {s} (db={s})", .{ @tagName(op), text[2..], q.db });
                alloc.free(text);
                return error.SqliteFailed;
            }
            alog("[android] [sql] {s} ok ({d} bytes db={s})", .{ @tagName(op), text.len, q.db });
            return .{ .json = text };
        }

        // ------------------------------------------------------------------
        // v0.10.5：HTTP（JNI + Kotlin OkHttp）
        //
        // 传输在 Kotlin（OkHttp 异步 enqueue），Zig 只负责：ACL 把关、明文预检、
        // 请求构造（http_shared，与桌面同形）、把结果转成事件。
        //
        // 选 OkHttp 而非 HttpURLConnection（D-0.10-9）：OkHttp 有 CertificatePinner
        // 与拦截器，用户要自行加 pinning 时有路可走；HttpURLConnection 做 pinning
        // 需自定义 TrustManager 并绕过系统校验。
        //
        // 边界（刻意不做假实现）：
        //   * `insecure_tls` **不支持** → `InsecureTlsUnsupported`（移动端 TLS 信任链
        //     归系统；绕过校验等于削弱平台安全策略）。
        //   * `upload_resumable` 不做 → `UploadResumableNotAvailable`。
        //   * 明文 http：先问 `NetworkSecurityPolicy.isCleartextTrafficPermitted(host)`
        //     （API 23+，minSdk 26），不允许就同步返回 `CleartextNotAllowed`，
        //     而不是让请求在平台层以模糊错误失败（D-0.10-8）。
        // ------------------------------------------------------------------

        fn runHttpOp(op: system_api.HttpOp, alloc: std.mem.Allocator) !system_api.Result {
            const req = switch (op) {
                .request => |r| r,
                .upload_resumable => return error.UploadResumableNotAvailable,
            };
            if (!aclAllowed("http", req.url)) {
                alog("[http] denied: {s}", .{req.url});
                return error.PermissionDenied;
            }
            if (req.insecure_tls) return error.InsecureTlsUnsupported;
            if (http_shared.isCleartext(req.url)) {
                const host = http_shared.hostOf(req.url) orelse return error.InvalidUrl;
                if (!cleartextPermitted(host)) {
                    alog("[http] cleartext denied by platform: {s}", .{host});
                    return error.CleartextNotAllowed;
                }
            }
            return httpDispatch(req, alloc);
        }

        /// `Bridge.cleartextPermitted(host)` → "true"/"false"（用 String 避免 Boolean 拆箱）。
        fn cleartextPermitted(host: []const u8) bool {
            var g = jni.acquire() orelse return false;
            defer g.deinit();
            const h = jni.newString(g.env, host) orelse return false;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, h);
            var args = [_]jni.jvalue{.{ .l = h }};
            const out = jni.callStaticObject(g.env, "cleartextPermitted", "(Ljava/lang/String;)Ljava/lang/String;", &args) orelse
                return false;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
            const text = jni.stringToUtf8(g.env, inst.alloc, out) orelse return false;
            defer inst.alloc.free(text);
            return std.mem.eql(u8, text, "true");
        }

        fn jsonStr(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
            return std.json.Stringify.valueAlloc(alloc, s, .{});
        }

        /// 派发：把请求序列化成 JSON 交给 `Bridge.httpRequest`（OkHttp 异步）。
        /// body 走 base64（含 multipart 整体），Content-Type 由 Zig 侧定（与桌面同语义）。
        /// `Bridge.httpProbeUrl()` → intent extra `ziltHttpProbeUrl`（CI 传入；未传则不跑探针）
        fn probeUrlFromIntent() ?[]u8 {
            var g = jni.acquire() orelse return null;
            defer g.deinit();
            const out = jni.callStaticObject(g.env, "httpProbeUrl", "()Ljava/lang/String;", null) orelse return null;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
            return jni.stringToUtf8(g.env, inst.alloc, out);
        }

        /// 探针 URL → ACL 授权 pattern（`scheme://host:port/*`）。
        /// demo 配置只声明 `http:http://127.0.0.1:*`，而探针走 `localhost`
        /// （配合 `adb reverse`），所以冒烟必须先做运行时授权——顺带覆盖 grant 路径。
        fn probeGrantPattern(alloc: std.mem.Allocator, url: []const u8) ?[]u8 {
            const slash = std.mem.lastIndexOfScalar(u8, url, '/') orelse return null;
            return std.fmt.allocPrint(alloc, "{s}*", .{url[0 .. slash + 1]}) catch null;
        }

        /// v0.10.5：HTTP 冒烟探针（两段）：
        ///   1. 放行域名（CI 用 `network_security_config` 放开）→ 期望 200 往返；
        ///   2. 未放行域名的明文 → 期望被 `NetworkSecurityPolicy` 预检同步拒绝
        ///      （`CleartextNotAllowed`），验证 D-0.10-15 的预检路径。
        /// 未设 intent extra 时什么都不做（生产构建不发网络请求）。
        fn startHttpProbe() void {
            const url = probeUrlFromIntent() orelse return;
            defer inst.alloc.free(url);
            if (url.len == 0) return;

            const denied_url = "http://zilt-probe-denied.invalid/ping";
            if (probeGrantPattern(inst.alloc, url)) |pat| {
                defer inst.alloc.free(pat);
                _ = inst.acl.runOp(.{ .grant = .{ .kind = "http", .pattern = pat } }, inst.alloc) catch {};
            }
            if (probeGrantPattern(inst.alloc, denied_url)) |pat| {
                defer inst.alloc.free(pat);
                _ = inst.acl.runOp(.{ .grant = .{ .kind = "http", .pattern = pat } }, inst.alloc) catch {};
            }

            const id: i64 = 0x5A17_0001;
            inst.http_probe_id = id;
            _ = runHttpOp(.{ .request = .{
                .id = id,
                .url = url,
                .method = "GET",
                .timeout_ms = 8_000,
            } }, inst.alloc) catch |err| {
                alog("[android] http ok=false err={s}", .{@errorName(err)});
                inst.http_probe_ok.store(false, .seq_cst);
                inst.http_probe_done.store(true, .seq_cst);
                return;
            };
            alog("[android] http probe dispatched url={s}", .{url});

            if (runHttpOp(.{ .request = .{
                .id = id + 1,
                .url = denied_url,
                .method = "GET",
                .timeout_ms = 8_000,
            } }, inst.alloc)) |_| {
                alog("[android] http cleartext denied=false", .{});
            } else |err| {
                alog("[android] http cleartext denied={s}", .{
                    if (err == error.CleartextNotAllowed) "true" else "false",
                });
            }
        }

        fn httpDispatch(req: system_api.HttpRequest, alloc: std.mem.Allocator) !system_api.Result {
            var g = jni.acquire() orelse return error.MobileNotAvailable;
            defer g.deinit();

            const headers = try http_shared.parseHeaders(alloc, req.headers);
            defer alloc.free(headers);
            var body = try http_shared.buildBody(alloc, req);
            defer body.deinit(alloc);

            var hj: std.ArrayListUnmanaged(u8) = .empty;
            defer hj.deinit(alloc);
            try hj.appendSlice(alloc, "[");
            var first = true;
            for (headers) |h| {
                // multipart 的 Content-Type 覆盖用户头
                if (body.content_type != null and std.ascii.eqlIgnoreCase(h.name, "content-type")) continue;
                if (h.name.len == 0) continue;
                if (std.mem.findAny(u8, h.name, "\r\n") != null) continue;
                if (std.mem.findAny(u8, h.value, "\r\n") != null) continue;
                if (!first) try hj.appendSlice(alloc, ",");
                first = false;
                const n = try jsonStr(alloc, h.name);
                defer alloc.free(n);
                const v = try jsonStr(alloc, h.value);
                defer alloc.free(v);
                // Kotlin 侧按 `[{name,value}]` 数组解析（optJSONArray）——这里必须是数组，
                // 写成对象会让所有用户头在 Android 被静默丢弃（v0.10.5 实跑发现）。
                const item = try std.fmt.allocPrint(alloc, "{{\"name\":{s},\"value\":{s}}}", .{ n, v });
                defer alloc.free(item);
                try hj.appendSlice(alloc, item);
            }
            try hj.appendSlice(alloc, "]");

            const url_json = try jsonStr(alloc, req.url);
            defer alloc.free(url_json);
            const method_json = try jsonStr(alloc, req.method);
            defer alloc.free(method_json);
            const body_b64 = if (body.data.len > 0) try net.base64Alloc(alloc, body.data) else null;
            defer if (body_b64) |b| alloc.free(b);
            const body_json = if (body_b64) |b| try jsonStr(alloc, b) else try alloc.dupe(u8, "null");
            defer alloc.free(body_json);
            const ct_json = if (body.content_type) |ct| try jsonStr(alloc, ct) else try alloc.dupe(u8, "null");
            defer alloc.free(ct_json);

            const json = try std.fmt.allocPrint(
                alloc,
                "{{\"id\":{d},\"url\":{s},\"method\":{s},\"headers\":{s},\"bodyBase64\":{s},\"contentType\":{s},\"timeoutMs\":{d},\"followRedirects\":{s},\"stream\":{s},\"uploadProgress\":{s}}}",
                .{
                    req.id,
                    url_json,
                    method_json,
                    hj.items,
                    body_json,
                    ct_json,
                    req.timeout_ms,
                    if (req.follow_redirects) "true" else "false",
                    if (req.stream) "true" else "false",
                    if (req.upload_progress) "true" else "false",
                },
            );
            defer alloc.free(json);

            const j = jni.newString(g.env, json) orelse return error.JniStringFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, j);
            var args = [_]jni.jvalue{.{ .l = j }};
            const out = jni.callStaticObject(g.env, "httpRequest", "(Ljava/lang/String;)Ljava/lang/String;", &args) orelse
                return error.HttpDispatchFailed;
            defer if (g.env.*.DeleteLocalRef) |del| del(g.env, out);
            const status = jni.stringToUtf8(g.env, alloc, out) orelse return error.HttpDispatchFailed;
            defer alloc.free(status);
            if (!std.mem.eql(u8, status, "ok")) {
                // 只记长度与状态：请求体可能含 Authorization 等敏感头，不落日志
                alog("[http] dispatch failed: {s} json.len={d}", .{ status, json.len });
                return error.HttpDispatchFailed;
            }
            return .{ .ok = true };
        }

        // ---- 结果回调（Kotlin OkHttp 线程 → 事件）----

        const HttpResponseMsg = struct {
            id: i64 = 0,
            status: u16 = 0,
            bodyBase64: ?[]const u8 = null,
            err: ?[]const u8 = null,
        };

        const HttpChunkMsg = struct {
            id: i64 = 0,
            seq: u64 = 0,
            data: []const u8 = "",
        };

        const HttpProgressMsg = struct {
            id: i64 = 0,
            written: u64 = 0,
            total: u64 = 0,
        };

        fn httpResponseImpl(json: []const u8) void {
            const parsed = std.json.parseFromSlice(HttpResponseMsg, inst.alloc, json, .{ .ignore_unknown_fields = true }) catch return;
            defer parsed.deinit();
            const m = parsed.value;
            var decoded: ?[]u8 = null;
            defer if (decoded) |d| inst.alloc.free(d);
            if (m.bodyBase64) |b64| {
                decoded = net.base64DecodeAlloc(inst.alloc, b64) catch null;
            }
            const body: []const u8 = decoded orelse "";
            const payload = http_shared.responsePayload(inst.alloc, m.id, m.status, body, m.err) catch return;
            defer inst.alloc.free(payload);
            emitEvent("httpResponse", payload);

            // 冒烟探针（CI 硬断言 `[android] http ok=true status=200`）
            if (inst.http_probe_id != 0 and m.id == inst.http_probe_id) {
                const ok = m.err == null and m.status >= 200 and m.status < 400;
                if (m.err) |e| {
                    alog("[android] http ok=false err={s}", .{e});
                } else {
                    alog("[android] http ok={s} status={d} len={d}", .{ boolStr(ok), m.status, body.len });
                }
                inst.http_probe_ok.store(ok, .seq_cst);
                inst.http_probe_done.store(true, .seq_cst);
            }
        }

        fn httpChunkImpl(json: []const u8) void {
            const parsed = std.json.parseFromSlice(HttpChunkMsg, inst.alloc, json, .{ .ignore_unknown_fields = true }) catch return;
            defer parsed.deinit();
            const m = parsed.value;
            const decoded = net.base64DecodeAlloc(inst.alloc, m.data) catch return;
            defer inst.alloc.free(decoded);
            const payload = http_shared.chunkPayload(inst.alloc, m.id, m.seq, decoded) catch return;
            defer inst.alloc.free(payload);
            emitEvent("httpChunk", payload);
        }

        fn httpProgressImpl(json: []const u8) void {
            const parsed = std.json.parseFromSlice(HttpProgressMsg, inst.alloc, json, .{ .ignore_unknown_fields = true }) catch return;
            defer parsed.deinit();
            const m = parsed.value;
            const payload = http_shared.progressPayload(inst.alloc, m.id, m.written, m.total) catch return;
            defer inst.alloc.free(payload);
            emitEvent("httpUploadProgress", payload);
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
            var buf: [1024]u8 = undefined;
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
    var buf: [1024]u8 = undefined;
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
    \\  let clipHtmlOk = false;
    \\  try {
    \\    await window.zilt.clipboard.writeHtml("<b>zilt-android</b>");
    \\    const rh = await window.zilt.clipboard.read("html");
    \\    const vh = typeof rh === "string" ? rh : ((rh && (rh.html || rh.value)) || "");
    \\    clipHtmlOk = String(vh).indexOf("<b>zilt-android</b>") >= 0;
    \\  } catch (e) { clipHtmlOk = false; }
    \\  try { info = await window.zilt.system.info("os"); } catch (e) { info = null; }
    \\  try { hapticOk = (await window.zilt.mobile.haptic("medium")).ok === true; } catch (e) {}
    \\  try { await window.zilt.notification.show({ title: "Zilt Android", body: "hello" }); notifOk = true; } catch (e) {}
    \\  // v0.10.6：移动 JS 插件宿主探测（window.zilt.mobilePlugins 是否注入 + 实际调用一次）
    \\  // v0.11.0：条码扫描 API（只验注入；真开相机会挡住后续断言）
    \\  const nfcApiOk = !!(window.zilt.mobile && window.zilt.mobile.nfc
    \\    && typeof window.zilt.mobile.nfc.read === "function");
    \\  const barcodeApiOk = !!(window.zilt.mobile && window.zilt.mobile.barcode
    \\    && typeof window.zilt.mobile.barcode.scan === "function");
    \\  // v0.11.1：远程推送 API（不在 CI 里真调 register，避免系统权限弹窗挂住探针）
    \\  const pushApiOk = !!(window.zilt.mobile && window.zilt.mobile.push
    \\    && typeof window.zilt.mobile.push.register === "function");
    \\  let pluginCount = -1, pluginNames = null, pluginInvoke = null, pluginErr = null;
    \\  let pluginCatErr = null, pluginCatLen = -1;
    \\  try {
    \\    const mp = window.zilt && window.zilt.mobilePlugins;
    \\    if (mp) {
    \\      pluginCatErr = mp.catalogError ? mp.catalogError() : null;
    \\      pluginCatLen = mp.catalogRawLen ? mp.catalogRawLen() : -1;
    \\      const l = mp.list();
    \\      pluginCount = l.length;
    \\      pluginNames = l.map(function (d) {
    \\        return d.name + ':' + d.commands.join('|') + ':' + d.state;
    \\      }).join(',');
    \\      if (l.length > 0) {
    \\        try {
    \\          const r = await mp.invoke(l[0].name + '.' + l[0].commands[0], {});
    \\          pluginInvoke = JSON.stringify(r === undefined ? null : r);
    \\        } catch (e) { pluginErr = String(e); }
    \\      }
    \\    }
    \\  } catch (e) { pluginErr = String(e); }
    \\  let geoWired = false;
    \\  try { await window.zilt.invoke("__zilt.mobile", { action: "location" }); }
    \\  catch (e) { geoWired = String(e).indexOf("MissingRequestId") >= 0; }
    \\  let bioWired = false, bioAvail = null;
    \\  try { await window.zilt.invoke("__zilt.mobile", { action: "biometric" }); }
    \\  catch (e) { bioWired = String(e).indexOf("MissingRequestId") >= 0; }
    \\  try { bioAvail = await window.zilt.mobile.biometric.available(); } catch (e) { bioAvail = null; }
    \\  const bioStatusFields = !!(bioAvail && typeof bioAvail.deviceCredential === "boolean");
    \\  const pickerApiOk = typeof window.zilt.mobile.save === "function"
    \\    && typeof window.zilt.mobile.pickFolder === "function";
    \\  let nativeOk = false, nativeList = null;
    \\  try {
    \\    nativeList = await window.zilt.nativePlugins.list();
    \\    const r = await window.zilt.nativePlugins.invoke("demoNative", "echo", { n: 7 });
    \\    nativeOk = nativeList.length > 0 && r && r.n === 7;
    \\  } catch (e) { nativeOk = false; }
    \\  // v0.12.3：原生插件窗口上下文（Activity / windowId / 主线程）与旧签名兼容
    \\  let nativeCtxOk = false, legacyOk = false, nativeCtx = null;
    \\  try {
    \\    const rc = await window.zilt.nativePlugins.invoke("demoNative", "echo", { n: 7 });
    \\    nativeCtx = rc && rc.ctx || null;
    \\    nativeCtxOk = !!(nativeCtx && nativeCtx.windowId === 1
    \\      && nativeCtx.hasActivity === true && nativeCtx.hasWebView === true && nativeCtx.mainThread === true);
    \\    const lg = await window.zilt.nativePlugins.invoke("legacyNative", "echo", { legacy: 1 });
    \\    legacyOk = !!(lg && lg.legacy === 1);
    \\  } catch (e) { nativeCtxOk = false; legacyOk = false; }
    \\  let winListOk = false, winList = null;
    \\  try {
    \\    winList = await window.zilt.window.list();
    \\    winListOk = Array.isArray(winList) && winList.length > 0 && winList[0].id === 1 && winList[0].width > 0;
    \\  } catch (e) { winListOk = false; }
    \\  let win2Ok = false, win2List = null;
    \\  try {
    \\    await window.zilt.window.create({ url: "index.html?second=1", title: "Second" });
    \\    win2List = await window.zilt.window.list();
    \\    win2Ok = Array.isArray(win2List) && win2List.length >= 2;
    \\  } catch (e) { win2Ok = false; }
    \\  // v0.12.0：移动端 SQL（SQLiteDatabase）——建表 / 带参数插入 / 查询 / 迁移事务
    \\  let sqlOk = false, sqlErr = null;
    \\  try {
    \\    const roots = await window.zilt.fs.roots();
    \\    const sdb = String(roots.appData || "") + "/zilt-sql-smoke.db";
    \\    if (!roots.appData) throw new Error("no appData root");
    \\    await window.zilt.sql.execute(sdb, "DROP TABLE IF EXISTS zilt_smoke");
    \\    await window.zilt.sql.execute(sdb, "CREATE TABLE zilt_smoke (id INTEGER PRIMARY KEY, name TEXT, score REAL)");
    \\    const ins = await window.zilt.sql.execute(sdb, "INSERT INTO zilt_smoke (name, score) VALUES (?, ?)", ["android", 1.5]);
    \\    const q = await window.zilt.sql.query(sdb, "SELECT id, name, score FROM zilt_smoke WHERE id = ?", [ins.last_id]);
    \\    await window.zilt.sql.migrate(sdb, 1, ["ALTER TABLE zilt_smoke ADD COLUMN note TEXT"]);
    \\    const ins2 = await window.zilt.sql.execute(sdb, "INSERT INTO zilt_smoke (name, score, note) VALUES (?, ?, ?)", ["n2", 2.5, "ok"]);
    \\    const q2 = await window.zilt.sql.query(sdb, "SELECT note FROM zilt_smoke WHERE id = ?", [ins2.last_id]);
    \\    sqlOk = !!ins && ins.changes === 1 && ins.last_id >= 1 && Array.isArray(q) && q.length === 1
    \\      && q[0].name === "android" && q[0].score === 1.5
    \\      && Array.isArray(q2) && q2.length === 1 && q2[0].note === "ok";
    \\    await window.zilt.sql.execute(sdb, "DROP TABLE zilt_smoke");
    \\  } catch (e) { sqlErr = String(e); }
    \\  // v0.12.1：移动端 WebSocket（本地 echo 服务：scripts/ws_echo.py :8765；open 事件可能
    \\  // 早于 JS 订阅，故 open 缺失时 600ms 后直接尝试发送，以 echo 为准）
    \\  let wsOk = false, wsErr = null;
    \\  try {
    \\    const wsId = await window.zilt.ws.connect("ws://127.0.0.1:8765/echo");
    \\    const wsEvents = [];
    \\    const wsOff = window.zilt.ws.on(wsId, (p) => wsEvents.push(p));
    \\    let sent = false;
    \\    await new Promise((resolve, reject) => {
    \\      const t0 = Date.now();
    \\      const tick = () => {
    \\        if (!sent && (wsEvents.some((e) => e.kind === "open") || Date.now() - t0 > 600)) {
    \\          sent = true;
    \\          window.zilt.ws.send(wsId, "ws-smoke-android").catch(() => { sent = false; });
    \\        }
    \\        if (sent && wsEvents.some((e) => e.kind === "message" && e.data === "ws-smoke-android")) return resolve();
    \\        if (wsEvents.some((e) => e.kind === "error")) return reject(new Error("ws error: " + JSON.stringify(wsEvents)));
    \\        if (Date.now() - t0 > 8000) return reject(new Error("ws timeout: " + JSON.stringify(wsEvents.map((e) => e.kind))));
    \\        setTimeout(tick, 100);
    \\      };
    \\      tick();
    \\    });
    \\    await window.zilt.ws.close(wsId, 1000, "done");
    \\    await new Promise((resolve) => {
    \\      const t0 = Date.now();
    \\      const tick = () => {
    \\        if (wsEvents.some((e) => e.kind === "close") || Date.now() - t0 > 3000) resolve();
    \\        else setTimeout(tick, 100);
    \\      };
    \\      tick();
    \\    });
    \\    wsOff();
    \\    wsOk = wsEvents.some((e) => e.kind === "message" && e.data === "ws-smoke-android")
    \\      && wsEvents.some((e) => e.kind === "close");
    \\  } catch (e) { wsErr = String(e); }
    \\  // v0.12.2：异步消息对话框（message / confirm / ask；CI 经 intent extra ziltDialogAuto 自动响应）
    \\  const dialogApiOk = !!(window.zilt.mobile && window.zilt.mobile.dialog
    \\    && typeof window.zilt.mobile.dialog.message === "function"
    \\    && typeof window.zilt.mobile.dialog.confirm === "function"
    \\    && typeof window.zilt.mobile.dialog.ask === "function");
    \\  let dialogOk = false, dialogErr = null;
    \\  if (window.__ziltDialogAuto) {
    \\    try {
    \\      const m = await window.zilt.mobile.dialog.message("zilt-message", { title: "Zilt Message", okText: "OK" });
    \\      const c1 = await window.zilt.mobile.dialog.confirm("zilt-confirm-ok", { title: "Zilt Confirm", okText: "Yes", cancelText: "No" });
    \\      const c2 = await window.zilt.mobile.dialog.confirm("zilt-confirm-cancel", { title: "Zilt Cancel" });
    \\      const a1 = await window.zilt.mobile.dialog.ask("zilt-ask", { title: "Zilt Ask", required: true, maxLength: 32 });
    \\      const a2 = await window.zilt.mobile.dialog.ask("zilt-ask-default", { title: "Zilt Default", defaultValue: "default", maxLength: 32 });
    \\      const a3 = await window.zilt.mobile.dialog.ask("zilt-ask-cancel", { title: "Zilt Ask Cancel", defaultValue: "keep" });
    \\      const bad = await window.zilt.mobile.dialog.message("", {});
    \\      dialogOk = !!m && m.ok === true && m.action === "message" && m.confirmed === true && m.cancelled === false && m.error === null
    \\        && !!c1 && c1.ok === true && c1.action === "confirm" && c1.confirmed === true && c1.cancelled === false
    \\        && !!c2 && c2.ok === true && c2.action === "confirm" && c2.confirmed === false && c2.cancelled === true
    \\        && !!a1 && a1.ok === true && a1.action === "ask" && a1.confirmed === true && a1.value === "Zilt-Ask"
    \\        && !!a2 && a2.ok === true && a2.action === "ask" && a2.confirmed === true && a2.value === "default"
    \\        && !!a3 && a3.ok === true && a3.action === "ask" && a3.confirmed === false && a3.cancelled === true && a3.value === ""
    \\        && !!bad && bad.ok === false && bad.error === "InvalidDialogArgs";
    \\    } catch (e) { dialogErr = String(e); }
    \\  }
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
    \\             dark: !!(window.matchMedia && matchMedia("(prefers-color-scheme: dark)").matches), geoWired: geoWired,
    \\             bioWired: bioWired, bioAvail: bioAvail, nativeOk: nativeOk, nativeList: nativeList,
    \\             nativeCtxOk: nativeCtxOk, legacyOk: legacyOk, nativeCtx: nativeCtx,
    \\             clipHtmlOk: clipHtmlOk, bioStatusFields: bioStatusFields, pickerApiOk: pickerApiOk,
    \\             winListOk: winListOk, winList: winList, win2Ok: win2Ok, win2List: win2List,
    \\             safeTop: sa.top, safeBottom: sa.bottom,
    \\             hapticOk: hapticOk, notifOk: notifOk,
    \\             pluginCount: pluginCount, pluginNames: pluginNames,
    \\             barcodeApiOk: barcodeApiOk, nfcApiOk: nfcApiOk, pushApiOk: pushApiOk,
    \\             sqlOk: sqlOk, sqlErr: sqlErr,
    \\             wsOk: wsOk, wsErr: wsErr,
    \\             dialogApiOk: dialogApiOk, dialogOk: dialogOk, dialogErr: dialogErr,
    \\             pluginInvoke: pluginInvoke, pluginErr: pluginErr,
    \\             pluginCatErr: pluginCatErr, pluginCatLen: pluginCatLen}});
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
    // 数组/对象按括号配对扫描，否则会在第一个 ',' 处截断
    // （`winList` 之前只打出 `[{"id":1`，日志证据不完整）。
    if (json[begin] == '[' or json[begin] == '{') {
        const open = json[begin];
        const close: u8 = if (open == '[') ']' else '}';
        var depth: usize = 0;
        var i = begin;
        while (i < json.len) : (i += 1) {
            const c = json[i];
            if (c == '"') {
                i += 1;
                while (i < json.len and json[i] != '"') : (i += 1) {
                    if (json[i] == '\\') i += 1;
                }
                continue;
            }
            if (c == open) depth += 1 else if (c == close) {
                depth -= 1;
                if (depth == 0) return json[begin .. i + 1];
            }
        }
        return json[begin..];
    }
    var i = begin;
    while (i < json.len and json[i] != ',' and json[i] != '}' and json[i] != ' ') : (i += 1) {}
    return json[begin..i];
}
