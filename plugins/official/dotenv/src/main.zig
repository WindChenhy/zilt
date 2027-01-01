//! `dotenv` 官方插件桌面入口（纯 Zig 原生、零权限）。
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

fn keyLessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn toolParse(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const tv = o.get("text") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (tv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const entries = core.parse(a, tv.string) catch |e| {
        setErr(host, switch (e) {
            error.InvalidDotenv => "InvalidDotenv",
            error.TooLarge => "TooLarge",
            else => "OutOfMemory",
        });
        return e;
    };
    var keys = try a.alloc([]const u8, entries.len);
    for (entries, 0..) |e, i| keys[i] = e.key;
    std.mem.sort([]const u8, keys, {}, keyLessThan);

    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.appendSlice(host.alloc, "{\"entries\":[");
    for (entries, 0..) |e, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const kq = try std.json.Stringify.valueAlloc(host.alloc, e.key, .{});
        defer host.alloc.free(kq);
        const vq = try std.json.Stringify.valueAlloc(host.alloc, e.value, .{});
        defer host.alloc.free(vq);
        try buf.print(host.alloc, "{{\"key\":{s},\"value\":{s}}}", .{ kq, vq });
    }
    try buf.appendSlice(host.alloc, "],\"keys\":[");
    for (keys, 0..) |k, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const kq = try std.json.Stringify.valueAlloc(host.alloc, k, .{});
        defer host.alloc.free(kq);
        try buf.appendSlice(host.alloc, kq);
    }
    try buf.appendSlice(host.alloc, "]}");
    return buf.toOwnedSlice(host.alloc);
}

fn valueToString(alloc: std.mem.Allocator, v: std.json.Value) ![]const u8 {
    return switch (v) {
        .string => |s| s,
        .integer => |i| try std.fmt.allocPrint(alloc, "{d}", .{i}),
        .float => |f| try std.fmt.allocPrint(alloc, "{d}", .{f}),
        .bool => |b| if (b) "true" else "false",
        .null => "null",
        else => error.InvalidArgs,
    };
}

fn toolSerialize(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const vv = o.get("values") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (vv != .object) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const count = vv.object.count();
    var pairs = try a.alloc(core.KV, count);
    var it = vv.object.iterator();
    var i: usize = 0;
    while (it.next()) |kv| : (i += 1) {
        const val = valueToString(a, kv.value_ptr.*) catch {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        };
        pairs[i] = .{ .key = kv.key_ptr.*, .value = val };
    }
    const out = core.serialize(a, pairs) catch |e| {
        setErr(host, switch (e) {
            error.InvalidDotenv => "InvalidDotenv",
            error.TooLarge => "TooLarge",
            else => "OutOfMemory",
        });
        return e;
    };
    const q = try std.json.Stringify.valueAlloc(host.alloc, out, .{});
    defer host.alloc.free(q);
    return std.fmt.allocPrint(host.alloc, "{{\"text\":{s}}}", .{q});
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "parse", .description = "解析 .env 文本为键值列表", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}},\"required\":[\"text\"]}", .handler = toolParse },
        .{ .name = "serialize", .description = "把键值对象序列化为确定性 .env 文本", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"values\":{\"type\":\"object\"}},\"required\":[\"values\"]}", .handler = toolSerialize },
    };
    var server = Server.init(.{ .name = "dotenv", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
