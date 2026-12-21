//! v0.12.1：iOS WebSocket Zig ↔ Swift 桥（`templates/mobile/ios/ZiltScene.swift` 的
//! `ZiltWebSocketHub`）。
//!
//! 为什么走 Swift：`NSURLSessionWebSocketTask` 的收消息/关闭回调用 block ABI，
//! 模板已经有 Swift 场景封装，把平台 WebSocket 委托放到同一 Swift 文件里最稳，
//! Zig 侧只负责 ACL / 参数 / 事件映射（`mobile_ws.zig`）。
//!
//! 线程模型：Swift 侧 `delegateQueue: OperationQueue.main`，所有连接/事件都在主线程；
//! 事件经 `emitter`（backend 安装）投递到发起窗口（`wsEvent`）。

const std = @import("std");
const objc = @import("../macos/objc.zig");
const mobile_ws = @import("../../mobile_ws.zig");

const Id = objc.Id;
const Sel = objc.Sel;

extern "c" fn objc_getClass(name: [*:0]const u8) ?objc.Class;

var links: mobile_ws.Links = .{};
var emitter: ?*const fn (win: u32, payload: []const u8) void = null;

pub fn install(on_event: *const fn (win: u32, payload: []const u8) void) void {
    emitter = on_event;
    links.reset();
}

fn hubClass() ?objc.Class {
    return objc_getClass("ZiltWebSocketHub");
}

fn ns(s: []const u8) Id {
    if (s.len == 0) return objc.nsStringZ("");
    return objc.nsString(s.ptr, s.len);
}

/// 发起连接。Swift 侧异步回 open/message/close/error（`emit`）。
pub fn connect(id: i64, win: u32, url: []const u8, headers: []const u8) bool {
    const cls = hubClass() orelse return false;
    const ok = objc.msgSend(*const fn (Id, Sel, i64, Id, Id) callconv(.c) bool)(
        cls,
        objc.sel("connectId:url:headers:"),
        id,
        ns(url),
        ns(headers),
    );
    if (!ok) return false;
    links.add(id, win);
    return true;
}

pub fn send(id: i64, data: []const u8) bool {
    const cls = hubClass() orelse return false;
    return objc.msgSend(*const fn (Id, Sel, i64, Id) callconv(.c) bool)(
        cls,
        objc.sel("sendId:text:"),
        id,
        ns(data),
    );
}

pub fn close(id: i64, code: u16, reason: []const u8) bool {
    const cls = hubClass() orelse return false;
    return objc.msgSend(*const fn (Id, Sel, i64, i32, Id) callconv(.c) bool)(
        cls,
        objc.sel("closeId:code:reason:"),
        id,
        @intCast(code),
        ns(reason),
    );
}

/// Swift → Zig：`zilt_ios_ws_event` 拆包后调用。事件只发发起窗口；close/error
/// 收尾后释放映射（之后同 id 不再有事件）。
pub fn emit(id: i64, kind: []const u8, data: []const u8, binary: bool, code: u16, err: []const u8) void {
    const terminal = std.mem.eql(u8, kind, "close") or std.mem.eql(u8, kind, "error");
    const win = links.windowOf(id) orelse 1;
    if (emitter) |fn_ptr| {
        const payload = mobile_ws.eventPayload(
            std.heap.page_allocator,
            id,
            kind,
            data,
            binary,
            code,
            err,
        ) catch return;
        defer std.heap.page_allocator.free(payload);
        fn_ptr(win, payload);
    }
    if (terminal) links.remove(id);
}
