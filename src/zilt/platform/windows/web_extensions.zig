//! v0.7.3 H19：WebView2 WebExtensions 最小实验探针（advisory，不进硬门禁）。
//!
//! 上游接口（WebView2 1.0.2210+）：`ICoreWebView2EnvironmentOptions6::
//! AreBrowserExtensionsEnabled` 打开开关，`ICoreWebView2Profile7::
//! AddBrowserExtension` 安装 unpacked 扩展。运行时版本不匹配时 QI 失败——
//! 本模块只记录能力探测结果，任何失败都不影响应用启动。
//!
//! 用法（仅诊断）：
//!   ZILT_WEBEXT_PROBE=1                 → 环境创建时打开开关并探测 Profile7
//!   ZILT_WEBEXT_PROBE=1 ZILT_WEBEXT_PATH=<unpacked 扩展目录>
//!                                       → 额外提交 AddBrowserExtension
const std = @import("std");
const com = @import("com.zig");
const wv2 = @import("webview2.zig");
const log = @import("../../log.zig");

/// ICoreWebView2Profile7（WebView2 1.0.2210+）
pub const IID_ICoreWebView2Profile7: com.GUID = .parse("{7B4C7906-A1AA-4CB4-B723-DB09F813D541}");
/// ICoreWebView2ProfileAddBrowserExtensionCompletedHandler
pub const IID_ICoreWebView2ProfileAddBrowserExtensionCompletedHandler: com.GUID = .parse("{DF1AAB27-82B9-4AB6-AAE8-017A49398C14}");

/// Profile7 只用到 AddBrowserExtension（vtbl 22）；0–21 为继承链。
pub const Profile7 = extern struct {
    lpVtbl: *const VTable,
    pub const VTable = extern struct {
        QueryInterface: *const fn (*Profile7, *const com.GUID, ?*?*anyopaque) callconv(.c) com.HRESULT,
        AddRef: *const fn (*Profile7) callconv(.c) u32,
        Release: *const fn (*Profile7) callconv(.c) u32,
        base: [19]?*const anyopaque, // 槽 3–21（Profile … Profile6）
        AddBrowserExtension: *const fn (*Profile7, [*:0]const u16, *AddHandler) callconv(.c) com.HRESULT, // 22
        GetBrowserExtensions: *const fn (*Profile7, *anyopaque) callconv(.c) com.HRESULT, // 23
    };

    fn release(self: *Profile7) void {
        _ = self.lpVtbl.Release(self);
    }
};

const AddHandler = extern struct {
    lpVtbl: *const VTable = &vtable,
    refs: u32 = 1,
    pub const COM_IIDS: []const com.GUID = &.{IID_ICoreWebView2ProfileAddBrowserExtensionCompletedHandler};
    const mixin = com.ComVTableMixin(AddHandler);
    const VTable = extern struct {
        QueryInterface: *const fn (*anyopaque, *const com.GUID, *?*anyopaque) callconv(.c) com.HRESULT,
        AddRef: *const fn (*anyopaque) callconv(.c) u32,
        Release: *const fn (*anyopaque) callconv(.c) u32,
        Invoke: *const fn (*AddHandler, com.HRESULT, ?*anyopaque) callconv(.c) com.HRESULT,
    };
    const vtable: VTable = .{
        .QueryInterface = mixin.queryInterface,
        .AddRef = mixin.addRef,
        .Release = mixin.release,
        .Invoke = invoke,
    };
    fn invoke(_: *AddHandler, hr: com.HRESULT, extension: ?*anyopaque) callconv(.c) com.HRESULT {
        if (com.failed(hr)) {
            log.print("[webext] AddBrowserExtension failed hr=0x{x}", .{@as(u32, @bitCast(hr))});
        } else {
            log.print("[webext] AddBrowserExtension completed", .{});
        }
        if (extension) |raw| {
            // 结果对象由回调借用；释放自己的引用（ICoreWebView2BrowserExtension 派生 IUnknown）
            const unk: *com.IUnknown = @ptrCast(@alignCast(raw));
            _ = unk.lpVtbl.Release(unk);
        }
        return com.S_OK;
    }
    pub fn comDestroy(_: *AddHandler) void {}
};

var add_handler: AddHandler = .{};
var add_handler_busy: bool = false;

pub const ProbeResult = struct {
    /// Profile7 可用（运行时有 WebExtensions 面且环境开关已打开）
    profile7: bool = false,
    /// AddBrowserExtension 已提交（异步结果另行日志）
    add_submitted: bool = false,
};

/// 探测/提交扩展安装。`extension_dir` 为 null 时只探测能力。
/// 必须在 UI 线程、驱动器 attach 之后调用。
pub fn probe(alloc: std.mem.Allocator, webview: *wv2.ICoreWebView2, extension_dir: ?[]const u8) ProbeResult {
    var result: ProbeResult = .{};
    const wv4 = wv2.ICoreWebView2_4.fromWebView(webview) orelse {
        log.print("[webext] probe: ICoreWebView2_4 unavailable", .{});
        return result;
    };
    defer wv4.release();
    const got = wv4.getProfile();
    if (com.failed(got.hr) or got.profile == null) {
        log.print("[webext] probe: get_Profile failed hr=0x{x}", .{@as(u32, @bitCast(got.hr))});
        return result;
    }
    const profile = got.profile.?;
    var raw: ?*anyopaque = null;
    if (com.failed(profile.lpVtbl.QueryInterface(profile, &IID_ICoreWebView2Profile7, &raw)) or raw == null) {
        log.print("[webext] probe: ICoreWebView2Profile7 unsupported (runtime < 1.0.2210 or extensions disabled)", .{});
        return result;
    }
    const p7: *Profile7 = @ptrCast(@alignCast(raw.?));
    defer p7.release();
    result.profile7 = true;
    log.print("[webext] probe: ICoreWebView2Profile7 available", .{});

    const dir = extension_dir orelse return result;
    const wide = std.unicode.utf8ToUtf16LeAllocZ(alloc, dir) catch return result;
    defer alloc.free(wide);
    if (add_handler_busy) return result;
    add_handler = .{};
    add_handler_busy = true;
    defer add_handler_busy = false;
    const hr = p7.lpVtbl.AddBrowserExtension(p7, wide.ptr, &add_handler);
    _ = add_handler.lpVtbl.Release(&add_handler);
    if (com.failed(hr)) {
        log.print("[webext] AddBrowserExtension submit failed hr=0x{x}", .{@as(u32, @bitCast(hr))});
        return result;
    }
    result.add_submitted = true;
    log.print("[webext] AddBrowserExtension submitted: {s}", .{dir});
    return result;
}
