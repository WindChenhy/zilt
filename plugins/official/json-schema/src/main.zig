//! `json-schema` 官方插件桌面入口（纯 Zig 原生、零权限）。
const std = @import("std");
const kit = @import("plugin_kit");
const core = @import("core.zig");

const Server = kit.server.Server;
const HostChannel = kit.server.HostChannel;
const Tool = kit.server.Tool;

fn setErr(host: *HostChannel, name: []const u8) void {
    host.error_message = name;
}

fn toolValidate(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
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
    const ov = parsed.value.object.get("value") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const sv = parsed.value.object.get("schema") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidSchema;
    };
    if (sv != .object) {
        setErr(host, "InvalidSchema");
        return error.InvalidSchema;
    }
    const issues = core.validate(a, ov, sv) catch |e| {
        setErr(host, if (e == error.InvalidSchema) "InvalidSchema" else "OutOfMemory");
        return e;
    };
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.print(host.alloc, "{{\"valid\":{s},\"errors\":[", .{if (issues.len == 0) "true" else "false"});
    for (issues, 0..) |it, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const pq = try std.json.Stringify.valueAlloc(host.alloc, it.path, .{});
        defer host.alloc.free(pq);
        const mq = try std.json.Stringify.valueAlloc(host.alloc, it.message, .{});
        defer host.alloc.free(mq);
        try buf.print(host.alloc, "{{\"path\":{s},\"message\":{s}}}", .{ pq, mq });
    }
    try buf.appendSlice(host.alloc, "]}");
    return buf.toOwnedSlice(host.alloc);
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "validate", .description = "按 JSON Schema 子集校验 JSON 值（type/required/properties/items/enum/范围/长度）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"value\":{},\"schema\":{\"type\":\"object\"}},\"required\":[\"value\",\"schema\"]}", .handler = toolValidate },
    };
    var server = Server.init(.{ .name = "json-schema", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
