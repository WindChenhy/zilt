//! v0.10.7：iOS 原生插件注册表（C ABI）。
//!
//! 应用侧（ObjC/Swift）在 `zilt_ios_start()` 之前/之后调用
//! `zilt_native_plugin_register(name, commands_json, invoke, ctx)`；
//! JS 侧 `window.zilt.nativePlugins.invoke(name, cmd, args)` 经
//! `nativePluginEntry` → 本模块 → `invoke` 回调。
//!
//! 信任模型：原生插件与应用同一进程、同一权限，框架不做沙箱；注册表只负责
//! 名字/命令路由与异步回包。插件必须调用 `zilt_native_plugin_resolve` 结束请求。

const std = @import("std");

pub const max_plugins = 16;

pub const InvokeFn = *const fn (
    ctx: ?*anyopaque,
    command: [*:0]const u8,
    args_json: [*:0]const u8,
    request_id: [*:0]const u8,
) callconv(.c) void;

const Plugin = struct {
    name: []u8,
    commands_json: []u8,
    invoke: InvokeFn,
    ctx: ?*anyopaque,
};

var plugins: [max_plugins]?Plugin = @splat(null);
var plugin_count: usize = 0;
var emitter: ?*const fn (message_json: []const u8) void = null;

pub fn setEmitter(f: *const fn (message_json: []const u8) void) void {
    emitter = f;
}

pub fn register(name: []const u8, commands_json: []const u8, invoke_fn: InvokeFn, ctx: ?*anyopaque) void {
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
    plugins[plugin_count] = .{ .name = n, .commands_json = c, .invoke = invoke_fn, .ctx = ctx };
    plugin_count += 1;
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

pub fn invoke(alloc: std.mem.Allocator, plugin: []const u8, command: []const u8, args: []const u8, request_id: []const u8) ![]u8 {
    if (request_id.len == 0) return error.MissingRequestId;
    const p = find(plugin) orelse return error.UnknownPlugin;
    if (!hasCommand(p.commands_json, alloc, command)) return error.UnknownCommand;

    const cmd_z = try alloc.allocSentinel(u8, command.len, 0);
    defer alloc.free(cmd_z);
    @memcpy(cmd_z[0..command.len], command);
    const args_z = try alloc.allocSentinel(u8, args.len, 0);
    defer alloc.free(args_z);
    @memcpy(args_z[0..args.len], args);
    const rid_z = try alloc.allocSentinel(u8, request_id.len, 0);
    defer alloc.free(rid_z);
    @memcpy(rid_z[0..request_id.len], request_id);

    p.invoke(p.ctx, cmd_z.ptr, args_z.ptr, rid_z.ptr);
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
