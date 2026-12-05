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
pub const onPermissionResult = backend.onPermissionResult;
pub const onLifecycle = backend.onLifecycle;
pub const onSafeArea = backend.onSafeArea;
pub const onOrientation = backend.onOrientation;
pub const onTheme = backend.onTheme;
pub const onDeepLink = backend.onDeepLink;
pub const onBack = backend.onBack;
