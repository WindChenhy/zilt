//! v0.10.7：iOS 原生插件注册表（C ABI）。
//!
//! 应用侧（ObjC/Swift）在 `zilt_ios_start()` 之前/之后调用
//! `zilt_native_plugin_register(name, commands_json, invoke, ctx)`；
//! v0.12.3 新增 `zilt_native_plugin_register_ex(name, commands_json, invoke_ex, ctx)`：
//! 回调额外携带调用方窗口上下文 `InvokeContext`（window_id / 是否主线程 /
//! 调用方 `UIViewController`），宿主按调用 webview 路由并在主线程派发。
//! 旧 `register` / 旧 `InvokeFn` 保留为兼容 shim（内部适配为新回调路径）。
//!
//! JS 侧 `window.zilt.nativePlugins.invoke(name, cmd, args)` 经
//! `nativePluginEntry` → 本模块 → `invoke` 回调。
//!
//! 信任模型：原生插件与应用同一进程、同一权限，框架不做沙箱；注册表只负责
//! 名字/命令路由与异步回包。插件必须调用 `zilt_native_plugin_resolve` 结束请求。

const std = @import("std");

pub const max_plugins = 16;

/// v0.12.3：C ABI 调用上下文（`extern` 布局与 ObjC 侧 `zilt_native_invoke_ctx` 一致）。
///   offset 0: window_id      调用方窗口 id（1 起；0 表示无窗口）
///   offset 4: is_main_thread 1 = 回调在主线程执行（iOS 由 WebKit 主线程回调，如实标记）
///   offset 8: view_controller 调用方 UIViewController*（可为 null；仅 iOS）
pub const InvokeContext = extern struct {
    window_id: u32,
    is_main_thread: i32,
    view_controller: ?*anyopaque,
};

/// v0.10.7 旧 ABI（兼容保留）：不携带窗口上下文。
pub const InvokeFn = *const fn (
    ctx: ?*anyopaque,
    command: [*:0]const u8,
    args_json: [*:0]const u8,
    request_id: [*:0]const u8,
) callconv(.c) void;

/// v0.12.3 新 ABI：携带调用方窗口上下文。
pub const InvokeExFn = *const fn (
    ctx: ?*anyopaque,
    window: *const InvokeContext,
    command: [*:0]const u8,
    args_json: [*:0]const u8,
    request_id: [*:0]const u8,
) callconv(.c) void;

const Callback = union(enum) {
    legacy: InvokeFn,
    ex: InvokeExFn,
};

const Plugin = struct {
    name: []u8,
    commands_json: []u8,
    callback: Callback,
    ctx: ?*anyopaque,
};

var plugins: [max_plugins]?Plugin = @splat(null);
var plugin_count: usize = 0;
var emitter: ?*const fn (message_json: []const u8) void = null;

pub fn setEmitter(f: *const fn (message_json: []const u8) void) void {
    emitter = f;
}

/// v0.10.7 旧 ABI 注册（兼容 shim：插件拿不到窗口上下文，但仍走统一主线程派发）。
pub fn register(name: []const u8, commands_json: []const u8, invoke_fn: InvokeFn, ctx: ?*anyopaque) void {
    registerWith(name, commands_json, .{ .legacy = invoke_fn }, ctx);
}

/// v0.12.3 新 ABI 注册：回调接收调用方窗口上下文。
pub fn registerEx(name: []const u8, commands_json: []const u8, invoke_fn: InvokeExFn, ctx: ?*anyopaque) void {
    registerWith(name, commands_json, .{ .ex = invoke_fn }, ctx);
}

fn registerWith(name: []const u8, commands_json: []const u8, callback: Callback, ctx: ?*anyopaque) void {
    if (name.len == 0 or plugin_count >= max_plugins) return;
    for (plugins[0..plugin_count]) |p| {
        if (p) |existing| {
            if (std.mem.eql(u8, existing.name, name)) return;
        }
    }
    const a = std.heap.page_allocator;
    const n = a.dupe(u8, name) catch return;
    const c = a.dupe(u8, commands_json) catch {
        a.free(n);
        return;
    };
    plugins[plugin_count] = .{ .name = n, .commands_json = c, .callback = callback, .ctx = ctx };
    plugin_count += 1;
}

/// 测试辅助：清空注册表（不影响 emitter）。
pub fn reset() void {
    const a = std.heap.page_allocator;
    for (plugins[0..plugin_count]) |p| {
        if (p) |plug| {
            a.free(plug.name);
            a.free(plug.commands_json);
        }
    }
    plugins = @splat(null);
    plugin_count = 0;
}

/// `[{"name":"demo","commands":["echo"]}]`（commands 为注册时的原文 JSON 数组）
pub fn list(alloc: std.mem.Allocator) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.append(alloc, '[');
    for (plugins[0..plugin_count], 0..) |p, i| {
        const plug = p orelse continue;
        if (i > 0) try out.append(alloc, ',');
        const item = try std.fmt.allocPrint(alloc, "{{\"name\":{f},\"commands\":{s}}}", .{
            std.json.fmt(plug.name, .{}), plug.commands_json,
        });
        defer alloc.free(item);
        try out.appendSlice(alloc, item);
    }
    try out.append(alloc, ']');
    return out.toOwnedSlice(alloc);
}

/// 同步校验（不走回调）：缺 requestId / 未知插件 / 未注册命令。
pub fn check(alloc: std.mem.Allocator, plugin: []const u8, command: []const u8, request_id: []const u8) !void {
    if (request_id.len == 0) return error.MissingRequestId;
    const p = find(plugin) orelse return error.UnknownPlugin;
    if (!hasCommand(p.commands_json, alloc, command)) return error.UnknownCommand;
}

/// 调用已注册插件。`window` 为本次调用的发起窗口上下文（v0.12.3）。
/// 旧 ABI 插件忽略 `window`，经同一路径收到回调（兼容 shim）。
pub fn invoke(
    alloc: std.mem.Allocator,
    plugin: []const u8,
    command: []const u8,
    args: []const u8,
    request_id: []const u8,
    window: InvokeContext,
) ![]u8 {
    try check(alloc, plugin, command, request_id);
    const p = find(plugin).?;

    const cmd_z = try alloc.allocSentinel(u8, command.len, 0);
    defer alloc.free(cmd_z);
    @memcpy(cmd_z[0..command.len], command);
    const args_z = try alloc.allocSentinel(u8, args.len, 0);
    defer alloc.free(args_z);
    @memcpy(args_z[0..args.len], args);
    const rid_z = try alloc.allocSentinel(u8, request_id.len, 0);
    defer alloc.free(rid_z);
    @memcpy(rid_z[0..request_id.len], request_id);

    switch (p.callback) {
        .legacy => |f| f(p.ctx, cmd_z.ptr, args_z.ptr, rid_z.ptr),
        .ex => |f| {
            var ctx = window;
            f(p.ctx, &ctx, cmd_z.ptr, args_z.ptr, rid_z.ptr);
        },
    }
    return std.fmt.allocPrint(alloc, "{{\"ok\":true,\"pending\":true,\"requestId\":{f}}}", .{
        std.json.fmt(request_id, .{}),
    });
}

pub fn resolve(request_id: []const u8, ok: bool, result_json: []const u8) void {
    const f = emitter orelse return;
    const payload = if (ok)
        std.fmt.allocPrint(std.heap.page_allocator,
            "{{\"requestId\":{f},\"ok\":true,\"result\":{s}}}",
            .{ std.json.fmt(request_id, .{}), result_json }) catch return
    else
        std.fmt.allocPrint(std.heap.page_allocator,
            "{{\"requestId\":{f},\"ok\":false,\"error\":{f}}}",
            .{ std.json.fmt(request_id, .{}), std.json.fmt(result_json, .{}) }) catch return;
    defer std.heap.page_allocator.free(payload);
    f(payload);
}

fn find(name: []const u8) ?Plugin {
    for (plugins[0..plugin_count]) |p| {
        if (p) |plug| {
            if (std.mem.eql(u8, plug.name, name)) return plug;
        }
    }
    return null;
}

fn hasCommand(commands_json: []const u8, alloc: std.mem.Allocator, command: []const u8) bool {
    const parsed = std.json.parseFromSlice([]const []const u8, alloc, commands_json, .{}) catch return true;
    defer parsed.deinit();
    for (parsed.value) |c| {
        if (std.mem.eql(u8, c, command)) return true;
    }
    return false;
}

const testing = std.testing;

var test_legacy_hits: usize = 0;
var test_legacy_args: [64]u8 = undefined;
var test_legacy_args_len: usize = 0;

fn testLegacyCallback(_: ?*anyopaque, _: [*:0]const u8, args_json: [*:0]const u8, _: [*:0]const u8) callconv(.c) void {
    test_legacy_hits += 1;
    const s = std.mem.span(args_json);
    test_legacy_args_len = @min(s.len, test_legacy_args.len);
    @memcpy(test_legacy_args[0..test_legacy_args_len], s[0..test_legacy_args_len]);
}

var test_ex_hits: usize = 0;
var test_ex_window: InvokeContext = .{ .window_id = 0, .is_main_thread = 0, .view_controller = null };
var test_ex_command: [32]u8 = undefined;
var test_ex_command_len: usize = 0;

fn testExCallback(_: ?*anyopaque, window: *const InvokeContext, command: [*:0]const u8, _: [*:0]const u8, _: [*:0]const u8) callconv(.c) void {
    test_ex_hits += 1;
    test_ex_window = window.*;
    const s = std.mem.span(command);
    test_ex_command_len = @min(s.len, test_ex_command.len);
    @memcpy(test_ex_command[0..test_ex_command_len], s[0..test_ex_command_len]);
}

test "v0.12.3: InvokeContext C ABI 布局（window_id / is_main_thread / view_controller）" {
    try testing.expectEqual(@as(usize, 16), @sizeOf(InvokeContext));
    try testing.expectEqual(@as(usize, 0), @offsetOf(InvokeContext, "window_id"));
    try testing.expectEqual(@as(usize, 4), @offsetOf(InvokeContext, "is_main_thread"));
    try testing.expectEqual(@as(usize, 8), @offsetOf(InvokeContext, "view_controller"));

    var fake_vc: u8 = 0;
    const ctx = InvokeContext{
        .window_id = 2,
        .is_main_thread = 1,
        .view_controller = @ptrCast(&fake_vc),
    };
    try testing.expectEqual(@as(u32, 2), ctx.window_id);
    try testing.expectEqual(@as(i32, 1), ctx.is_main_thread);
    try testing.expect(ctx.view_controller != null);
}

test "v0.12.3: 新 ABI 回调收到完整窗口上下文" {
    reset();
    defer reset();
    test_ex_hits = 0;
    test_ex_command_len = 0;
    registerEx("demoNative", "[\"echo\",\"ui\"]", testExCallback, null);
    var fake_vc: u8 = 0;
    const a = testing.allocator;
    const res = try invoke(a, "demoNative", "ui", "{\"n\":7}", "req-ex-1", .{
        .window_id = 3,
        .is_main_thread = 1,
        .view_controller = @ptrCast(&fake_vc),
    });
    defer a.free(res);
    try testing.expectEqual(@as(usize, 1), test_ex_hits);
    try testing.expectEqual(@as(u32, 3), test_ex_window.window_id);
    try testing.expectEqual(@as(i32, 1), test_ex_window.is_main_thread);
    try testing.expect(test_ex_window.view_controller == @as(?*anyopaque, @ptrCast(&fake_vc)));
    try testing.expectEqualStrings("ui", test_ex_command[0..test_ex_command_len]);
    try testing.expect(std.mem.indexOf(u8, res, "\"pending\":true") != null);
}

test "v0.12.3: 旧 ABI register 兼容 shim 仍可调用且收到参数" {
    reset();
    defer reset();
    test_legacy_hits = 0;
    test_legacy_args_len = 0;
    register("legacyNative", "[\"echo\"]", testLegacyCallback, null);
    // 同一名字重复注册被忽略；新 ABI 同名也不覆盖
    register("legacyNative", "[\"other\"]", testLegacyCallback, null);
    registerEx("legacyNative", "[\"echo\"]", testExCallback, null);
    const a = testing.allocator;
    const res = try invoke(a, "legacyNative", "echo", "{\"legacy\":1}", "req-legacy-1", .{
        .window_id = 2,
        .is_main_thread = 1,
        .view_controller = null,
    });
    defer a.free(res);
    try testing.expectEqual(@as(usize, 1), test_legacy_hits);
    try testing.expectEqualStrings("{\"legacy\":1}", test_legacy_args[0..test_legacy_args_len]);
    // 未找到命令（注册的 commands 仍是第一次的 ["echo"]）
    try testing.expectError(error.UnknownCommand, invoke(a, "legacyNative", "other", "{}", "req-legacy-2", .{
        .window_id = 2,
        .is_main_thread = 1,
        .view_controller = null,
    }));
}

test "v0.12.3: 原生插件错误路径（未知插件 / 缺 requestId）" {
    reset();
    defer reset();
    registerEx("demoNative", "[\"echo\"]", testExCallback, null);
    const a = testing.allocator;
    try testing.expectError(error.UnknownPlugin, invoke(a, "nope", "echo", "{}", "r1", .{
        .window_id = 1,
        .is_main_thread = 1,
        .view_controller = null,
    }));
    try testing.expectError(error.MissingRequestId, invoke(a, "demoNative", "echo", "{}", "", .{
        .window_id = 1,
        .is_main_thread = 1,
        .view_controller = null,
    }));
}
