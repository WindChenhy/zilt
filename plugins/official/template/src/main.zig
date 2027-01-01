//! `template` 官方插件桌面入口（纯 Zig 原生、零权限）。
const std = @import("std");
const kit = @import("plugin_kit");
const core = @import("core.zig");

const Server = kit.server.Server;
const HostChannel = kit.server.HostChannel;
const Tool = kit.server.Tool;

fn setErr(host: *HostChannel, name: []const u8) void {
    host.error_message = name;
}

fn parseArgs(alloc: std.mem.Allocator, args_json: []const u8) !std.json.ObjectMap {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, args_json, .{}) catch return error.InvalidArgs;
    if (parsed.value != .object) return error.InvalidArgs;
    return parsed.value.object;
}

fn toolRender(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var parsed = std.json.parseFromSlice(std.json.Value, a, args_json, .{}) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const o = parsed.value.object;
    const tv = o.get("template") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const dv = o.get("data") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (tv != .string or dv != .object) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    var strict = false;
    if (o.get("strict")) |v| {
        if (v != .bool) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        strict = v.bool;
    }
    var escape_html = false;
    if (o.get("escapeHtml")) |v| {
        if (v != .bool) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        escape_html = v.bool;
    }
    const res = core.render(a, tv.string, dv, strict, escape_html) catch |e| {
        setErr(host, switch (e) {
            error.InvalidTemplate => "InvalidTemplate",
            error.MissingVariable => "MissingVariable",
            error.TooLarge => "TooLarge",
            else => "OutOfMemory",
        });
        return e;
    };
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    const tq = try std.json.Stringify.valueAlloc(host.alloc, res.text, .{});
    defer host.alloc.free(tq);
    try buf.print(host.alloc, "{{\"text\":{s},\"missing\":[", .{tq});
    for (res.missing, 0..) |m, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const mq = try std.json.Stringify.valueAlloc(host.alloc, m, .{});
        defer host.alloc.free(mq);
        try buf.appendSlice(host.alloc, mq);
    }
    try buf.appendSlice(host.alloc, "]}");
    return buf.toOwnedSlice(host.alloc);
}

fn toolPlaceholders(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const tv = o.get("template") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (tv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const list = core.placeholders(a, tv.string) catch |e| {
        setErr(host, switch (e) {
            error.InvalidTemplate => "InvalidTemplate",
            error.TooLarge => "TooLarge",
            else => "OutOfMemory",
        });
        return e;
    };
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.appendSlice(host.alloc, "{\"placeholders\":[");
    for (list, 0..) |p, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const q = try std.json.Stringify.valueAlloc(host.alloc, p, .{});
        defer host.alloc.free(q);
        try buf.appendSlice(host.alloc, q);
    }
    try buf.appendSlice(host.alloc, "]}");
    return buf.toOwnedSlice(host.alloc);
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "render", .description = "渲染 {{a.b}} 占位符模板（缺失跟踪/严格模式/HTML 转义）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"template\":{\"type\":\"string\"},\"data\":{\"type\":\"object\"},\"strict\":{\"type\":\"boolean\"},\"escapeHtml\":{\"type\":\"boolean\"}},\"required\":[\"template\",\"data\"]}", .handler = toolRender },
        .{ .name = "placeholders", .description = "列出模板中的全部占位符路径（排序去重）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"template\":{\"type\":\"string\"}},\"required\":[\"template\"]}", .handler = toolPlaceholders },
    };
    var server = Server.init(.{ .name = "template", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
