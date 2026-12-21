//! v0.10.0：Android 应用入口（编译进 `libzilt.so`，由 Kotlin `Bridge` 加载）。
//!
//! 桌面入口是 `src/main.zig` 的 `pub fn main()`；Android 没有 main，生命周期由
//! Java Activity 驱动：
//!
//! ```kotlin
//! System.loadLibrary("zilt")          // → JNI_OnLoad
//! val bootJs = Bridge.nativeStart(this, webView, filesDir.absolutePath, packageName)
//! ```
//!
//! `nativeStart` 返回 document-start 注入脚本（transport shim + runtime_js）；
//! WebView / Activity / 资产均由 Kotlin 侧持有，Zig 只经 JNI 发下行 JS 与系统动作。

const std = @import("std");
const zilt = @import("zilt");
const app = @import("app_config");
const meta = @import("app_meta");

const jni = zilt.mobile_android.jni;

comptime {
    // 强制分析 Android 后端（JNI 导出依赖其全局钩子安装）
    _ = zilt.mobile_android;
}

pub export fn JNI_OnLoad(vm: ?*jni.VM, reserved: ?*anyopaque) callconv(.c) c_int {
    _ = reserved;
    jni.setVm(vm);
    zilt.run(comptime mobileConfig()) catch |err| {
        std.debug.print("[android] run failed: {s}\n", .{@errorName(err)});
        return -1;
    };
    return jni.JNI_VERSION_1_6;
}

pub export fn Java_zilt_mobile_Bridge_nativeStart(
    env: ?*jni.Env,
    clazz: jni.jclass,
    activity: jni.jobject,
    webview: jni.jobject,
    files_dir: jni.jstring,
    app_id: jni.jstring,
    window_id: c_int,
) callconv(.c) ?jni.jstring {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const dir = jni.stringToUtf8(env, alloc, files_dir) orelse return null;
    defer alloc.free(dir);
    const id = jni.stringToUtf8(env, alloc, app_id) orelse return null;
    defer alloc.free(id);
    const boot = zilt.mobile_android.start(env, activity, webview, dir, id, @intCast(window_id)) catch return null;
    defer alloc.free(boot);
    return jni.newString(env, boot);
}

pub export fn Java_zilt_mobile_Bridge_nativePostMessage(
    env: ?*jni.Env,
    clazz: jni.jclass,
    window_id: c_int,
    json: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.postMessage(@intCast(window_id), text);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnPageFinished(
    _: ?*jni.Env,
    _: jni.jclass,
    window_id: c_int,
) callconv(.c) void {
    zilt.mobile_android.onPageFinished(@intCast(window_id));
}

pub export fn Java_zilt_mobile_Bridge_nativeOnPickResult(
    env: ?*jni.Env,
    clazz: jni.jclass,
    json: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onPickResult(text);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnLocationResult(
    env: ?*jni.Env,
    clazz: jni.jclass,
    json: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onLocationResult(text);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnBiometricResult(
    env: ?*jni.Env,
    clazz: jni.jclass,
    json: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onBiometricResult(text);
}

/// v0.11.0：扫码结果（Kotlin BarcodeActivity → Zig → `mobileBarcode` 事件）
pub export fn Java_zilt_mobile_Bridge_nativeOnBarcodeResult(
    env: ?*jni.Env,
    _: ?*anyopaque,
    json: jni.jstring,
) callconv(.c) void {
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onBarcodeResult(text);
}

/// v0.11.0：NFC 结果（Kotlin reader mode 回调 → Zig → `mobileNfc` 事件）
pub export fn Java_zilt_mobile_Bridge_nativeOnNfcResult(
    env: ?*jni.Env,
    _: ?*anyopaque,
    json: jni.jstring,
) callconv(.c) void {
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onNfcResult(text);
}

/// v0.11.1：推送注册结果（Kotlin → Zig → `pushNotification` 事件）
pub export fn Java_zilt_mobile_Bridge_nativeOnPushResult(
    env: ?*jni.Env,
    _: ?*anyopaque,
    json: jni.jstring,
) callconv(.c) void {
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onPushResult(text);
}

/// v0.12.1：WebSocket 事件（OkHttp 回调线程 → Zig → `wsEvent` 事件）
pub export fn Java_zilt_mobile_Bridge_nativeOnWsEvent(
    env: ?*jni.Env,
    _: ?*anyopaque,
    json: jni.jstring,
) callconv(.c) void {
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onWsEvent(text);
}

/// v0.12.2：异步消息对话框结果（AlertDialog 回调 → Zig → `mobileDialog` 事件）
pub export fn Java_zilt_mobile_Bridge_nativeOnDialogResult(
    env: ?*jni.Env,
    _: ?*anyopaque,
    json: jni.jstring,
) callconv(.c) void {
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onDialogResult(text);
}

/// v0.11.1：收到推送消息（FirebaseMessagingService → Zig → `pushNotification` 事件）
pub export fn Java_zilt_mobile_Bridge_nativeOnPushMessage(
    env: ?*jni.Env,
    _: ?*anyopaque,
    json: jni.jstring,
) callconv(.c) void {
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onPushMessage(text);
}

/// v0.11.1：FCM token 刷新（FirebaseMessagingService.onNewToken → Zig）
pub export fn Java_zilt_mobile_Bridge_nativeOnPushToken(
    env: ?*jni.Env,
    _: ?*anyopaque,
    token: jni.jstring,
) callconv(.c) void {
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, token) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onPushToken(text);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnNativePluginResult(
    env: ?*jni.Env,
    clazz: jni.jclass,
    request_id: jni.jstring,
    ok: jni.jboolean,
    json: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const rid = jni.stringToUtf8(env, alloc, request_id) orelse return;
    defer alloc.free(rid);
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onNativePluginResult(rid, ok != 0, text);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnWindowSize(
    env: ?*jni.Env,
    clazz: jni.jclass,
    width: c_int,
    height: c_int,
) callconv(.c) void {
    _ = env;
    _ = clazz;
    if (width <= 0 or height <= 0) return;
    zilt.mobile_android.onWindowSize(@intCast(width), @intCast(height));
}

pub export fn Java_zilt_mobile_Bridge_nativeOnWindowDestroyed(
    env: ?*jni.Env,
    clazz: jni.jclass,
    window_id: c_int,
) callconv(.c) void {
    _ = clazz;
    zilt.mobile_android.onWindowDestroyed(env, @intCast(window_id));
}

pub export fn Java_zilt_mobile_Bridge_nativeOnPermissionResult(
    env: ?*jni.Env,
    clazz: jni.jclass,
    kind: jni.jstring,
    granted: jni.jboolean,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, kind) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onPermissionResult(text, granted != 0);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnLifecycle(
    env: ?*jni.Env,
    clazz: jni.jclass,
    event: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, event) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onLifecycle(text);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnSafeArea(
    _: ?*jni.Env,
    _: jni.jclass,
    top: jni.jint,
    right: jni.jint,
    bottom: jni.jint,
    left: jni.jint,
) callconv(.c) void {
    zilt.mobile_android.onSafeArea(top, right, bottom, left);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnOrientation(
    env: ?*jni.Env,
    clazz: jni.jclass,
    orientation: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, orientation) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onOrientation(text);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnTheme(
    _: ?*jni.Env,
    _: jni.jclass,
    dark: jni.jboolean,
) callconv(.c) void {
    zilt.mobile_android.onTheme(dark != 0);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnDeepLink(
    env: ?*jni.Env,
    clazz: jni.jclass,
    url: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, url) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onDeepLink(text);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnBack(
    _: ?*jni.Env,
    _: jni.jclass,
) callconv(.c) void {
    zilt.mobile_android.onBack();
}

// ---- v0.10.5：HTTP 结果回调（Kotlin OkHttp 异步线程）----

pub export fn Java_zilt_mobile_Bridge_nativeOnHttpResponse(
    env: ?*jni.Env,
    clazz: jni.jclass,
    json: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onHttpResponse(text);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnHttpChunk(
    env: ?*jni.Env,
    clazz: jni.jclass,
    json: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onHttpChunk(text);
}

pub export fn Java_zilt_mobile_Bridge_nativeOnHttpProgress(
    env: ?*jni.Env,
    clazz: jni.jclass,
    json: jni.jstring,
) callconv(.c) void {
    _ = clazz;
    const alloc = std.heap.page_allocator;
    const text = jni.stringToUtf8(env, alloc, json) orelse return;
    defer alloc.free(text);
    zilt.mobile_android.onHttpProgress(text);
}

fn mobileConfig() zilt.Config {
    return .{
        .commands = app.commands,
        .events = app.events,
        // Android 资产由 WebViewAssetLoader 从 APK assets/zilt 服务，
        // 不再重复嵌入 .so（iOS 走 WKURLSchemeHandler，仍需 Config.assets）。
        .assets = &.{},
        .security = app.security,
        .app_id = meta.app_id,
        .title = comptime std.fmt.comptimePrint("{s} — v{s}", .{ meta.app_name, meta.version }),
        // 模拟器/手机的第一窗口逻辑尺寸（WebView 实际由 View 布局决定）
        .width = 412,
        .height = 915,
        // 资产经 WebViewAssetLoader 的 https://zilt.app 服务（无本地端口）
        .url = "https://zilt.app/index.html",
        .persist_window_state = false,
        // v0.10.3：与 iOS Keychain 对等的加密 store（Android Keystore）
        .store_encrypted = true,
    };
}
