//! v0.10.0：Android 后端对 `mobile_android_main.zig` 的公开面。
//!
//! 只在 `.android` 目标上被 `root.zig` 引入；桌面构图不会分析本文件。

pub const jni = @import("jni.zig");
const backend = @import("backend.zig");

pub const platform_name = backend.platform_name;
pub const run = backend.run;
pub const start = backend.start;
pub const postMessage = backend.postMessage;
pub const onPageFinished = backend.onPageFinished;
pub const onPickResult = backend.onPickResult;
// v0.10.7：定位结果（LocationManager → mobileLocation）
pub const onLocationResult = backend.onLocationResult;
// v0.10.7：生物识别结果（BiometricPrompt → mobileBiometric）
pub const onBiometricResult = backend.onBiometricResult;
// v0.10.7：原生插件结果
pub const onNativePluginResult = backend.onNativePluginResult;
// v0.11.0：条码扫描 / NFC 结果
pub const onBarcodeResult = backend.onBarcodeResult;
pub const onNfcResult = backend.onNfcResult;
// v0.11.1：推送注册结果 / 收到推送 / token 刷新
pub const onPushResult = backend.onPushResult;
pub const onPushMessage = backend.onPushMessage;
pub const onPushToken = backend.onPushToken;
// v0.10.8：真实窗口尺寸
pub const onWindowSize = backend.onWindowSize;
// v0.10.12：窗口销毁（Kotlin Activity.onDestroy → 释放 id 槽位供复用）
pub const onWindowDestroyed = backend.onWindowDestroyed;
pub const onPermissionResult = backend.onPermissionResult;
pub const onLifecycle = backend.onLifecycle;
pub const onSafeArea = backend.onSafeArea;
pub const onOrientation = backend.onOrientation;
pub const onTheme = backend.onTheme;
pub const onDeepLink = backend.onDeepLink;
pub const onBack = backend.onBack;
// v0.10.5：HTTP 结果回调（Kotlin OkHttp 异步线程）
pub const onHttpResponse = backend.onHttpResponse;
pub const onHttpChunk = backend.onHttpChunk;
pub const onHttpProgress = backend.onHttpProgress;
// v0.12.1：WebSocket 事件（Kotlin OkHttp WebSocket 回调线程）
pub const onWsEvent = backend.onWsEvent;
// v0.12.2：异步消息对话框结果（Kotlin AlertDialog → mobileDialog 事件）
pub const onDialogResult = backend.onDialogResult;
