//! `semver` 官方插件桌面入口（纯 Zig 原生、零权限）。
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

fn strArg(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    if (v != .string) return null;
    return v.string;
}

fn toolParse(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const ver = strArg(o, "version") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const v = core.parse(a, ver) catch {
        setErr(host, "InvalidVersion");
        return error.InvalidVersion;
    };
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.print(host.alloc, "{{\"major\":{d},\"minor\":{d},\"patch\":{d},\"prerelease\":[", .{ v.major, v.minor, v.patch });
    for (v.pre, 0..) |id, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const q = try std.json.Stringify.valueAlloc(host.alloc, id, .{});
        defer host.alloc.free(q);
        try buf.appendSlice(host.alloc, q);
    }
    try buf.appendSlice(host.alloc, "],\"build\":[");
    for (v.build, 0..) |id, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const q = try std.json.Stringify.valueAlloc(host.alloc, id, .{});
        defer host.alloc.free(q);
        try buf.appendSlice(host.alloc, q);
    }
    try buf.appendSlice(host.alloc, "]}");
    return buf.toOwnedSlice(host.alloc);
}

fn toolCompare(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const av = strArg(o, "a") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const bv = strArg(o, "b") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const va = core.parse(a, av) catch {
        setErr(host, "InvalidVersion");
        return error.InvalidVersion;
    };
    const vb = core.parse(a, bv) catch {
        setErr(host, "InvalidVersion");
        return error.InvalidVersion;
    };
    return std.fmt.allocPrint(host.alloc, "{{\"result\":{d}}}", .{core.compare(va, vb)});
}

fn toolSatisfies(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const vv = strArg(o, "version") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const rv = strArg(o, "range") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const v = core.parse(a, vv) catch {
        setErr(host, "InvalidVersion");
        return error.InvalidVersion;
    };
    const ok = core.satisfies(a, v, rv) catch {
        setErr(host, "InvalidRange");
        return error.InvalidRange;
    };
    return host.alloc.dupe(u8, if (ok) "{\"satisfies\":true}" else "{\"satisfies\":false}");
}

fn toolBump(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const vv = strArg(o, "version") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const part = strArg(o, "part") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (!std.mem.eql(u8, part, "major") and !std.mem.eql(u8, part, "minor") and !std.mem.eql(u8, part, "patch")) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const v = core.parse(a, vv) catch {
        setErr(host, "InvalidVersion");
        return error.InvalidVersion;
    };
    const out = core.bump(a, v, part) catch {
        setErr(host, "InvalidVersion");
        return error.InvalidVersion;
    };
    const q = try std.json.Stringify.valueAlloc(host.alloc, out, .{});
    defer host.alloc.free(q);
    return std.fmt.allocPrint(host.alloc, "{{\"version\":{s}}}", .{q});
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "parse", .description = "解析 SemVer 2.0 版本号", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"version\":{\"type\":\"string\"}},\"required\":[\"version\"]}", .handler = toolParse },
        .{ .name = "compare", .description = "比较两个版本号（-1/0/1）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"a\":{\"type\":\"string\"},\"b\":{\"type\":\"string\"}},\"required\":[\"a\",\"b\"]}", .handler = toolCompare },
        .{ .name = "satisfies", .description = "判断版本是否满足范围（^ ~ >= < || 连字符）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"version\":{\"type\":\"string\"},\"range\":{\"type\":\"string\"}},\"required\":[\"version\",\"range\"]}", .handler = toolSatisfies },
        .{ .name = "bump", .description = "升级 major/minor/patch", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"version\":{\"type\":\"string\"},\"part\":{\"type\":\"string\",\"enum\":[\"major\",\"minor\",\"patch\"]}},\"required\":[\"version\",\"part\"]}", .handler = toolBump },
    };
    var server = Server.init(.{ .name = "semver", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
