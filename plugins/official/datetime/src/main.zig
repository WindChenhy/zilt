//! `datetime` 官方插件桌面入口（纯 Zig 原生、零权限）。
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

fn parseValueToUnix(v: std.json.Value) !i64 {
    if (v == .integer) return v.integer;
    if (v == .string) return core.parse(v.string);
    return error.InvalidArgs;
}

fn intField(o: std.json.ObjectMap, key: []const u8, default: i64) !i64 {
    const v = o.get(key) orelse return default;
    if (v != .integer) return error.InvalidArgs;
    if (v.integer < -1000000 or v.integer > 1000000) return error.InvalidArgs;
    return v.integer;
}

fn toolParse(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const vv = o.get("value") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const unix = parseValueToUnix(vv) catch |e| {
        setErr(host, if (e == error.InvalidDateTime) "InvalidDateTime" else "InvalidArgs");
        return e;
    };
    const f = core.fields(unix);
    const iso = try core.formatIso(a, unix);
    const iq = try std.json.Stringify.valueAlloc(host.alloc, iso, .{});
    defer host.alloc.free(iq);
    const wq = try std.json.Stringify.valueAlloc(host.alloc, f.weekday, .{});
    defer host.alloc.free(wq);
    return std.fmt.allocPrint(host.alloc, "{{\"unix\":{d},\"iso\":{s},\"year\":{d},\"month\":{d},\"day\":{d},\"hour\":{d},\"minute\":{d},\"second\":{d},\"weekday\":{s}}}", .{ f.unix, iq, f.year, f.month, f.day, f.hour, f.minute, f.second, wq });
}

fn toolFormat(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const uv = o.get("unix") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (uv != .integer) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const fmt = if (o.get("format")) |fv| blk: {
        if (fv != .string) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        break :blk fv.string;
    } else "iso";
    const out = if (std.mem.eql(u8, fmt, "iso"))
        try core.formatIso(a, uv.integer)
    else if (std.mem.eql(u8, fmt, "date"))
        try core.formatDate(a, uv.integer)
    else if (std.mem.eql(u8, fmt, "time"))
        try core.formatTime(a, uv.integer)
    else {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const q = try std.json.Stringify.valueAlloc(host.alloc, out, .{});
    defer host.alloc.free(q);
    return std.fmt.allocPrint(host.alloc, "{{\"unix\":{d},\"formatted\":{s}}}", .{ uv.integer, q });
}

fn toolAdd(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const base: i64 = if (o.get("value")) |vv|
        parseValueToUnix(vv) catch |e| {
            setErr(host, if (e == error.InvalidDateTime) "InvalidDateTime" else "InvalidArgs");
            return e;
        }
    else if (o.get("unix")) |uv| blk: {
        if (uv != .integer) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        break :blk uv.integer;
    } else {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const secs_extra = if (o.get("seconds")) |v| blk: {
        if (v != .integer or v.integer < -1000000000 or v.integer > 1000000000) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        break :blk v.integer;
    } else 0;
    const minutes = intField(o, "minutes", 0) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const hours = intField(o, "hours", 0) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const days = intField(o, "days", 0) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const delta = secs_extra + minutes * 60 + hours * 3600 + days * 86400;
    const result = std.math.add(i64, base, delta) catch {
        setErr(host, "InvalidDateTime");
        return error.InvalidDateTime;
    };
    const iso = try core.formatIso(a, result);
    const q = try std.json.Stringify.valueAlloc(host.alloc, iso, .{});
    defer host.alloc.free(q);
    return std.fmt.allocPrint(host.alloc, "{{\"unix\":{d},\"iso\":{s}}}", .{ result, q });
}

fn toolDiff(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const fv = o.get("from") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const tv = o.get("to") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const from = parseValueToUnix(fv) catch |e| {
        setErr(host, if (e == error.InvalidDateTime) "InvalidDateTime" else "InvalidArgs");
        return e;
    };
    const to = parseValueToUnix(tv) catch |e| {
        setErr(host, if (e == error.InvalidDateTime) "InvalidDateTime" else "InvalidArgs");
        return e;
    };
    const unit = if (o.get("unit")) |uv| blk: {
        if (uv != .string) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        break :blk uv.string;
    } else "seconds";
    var div: i64 = 1;
    if (std.mem.eql(u8, unit, "seconds")) div = 1 else if (std.mem.eql(u8, unit, "minutes")) div = 60 else if (std.mem.eql(u8, unit, "hours")) div = 3600 else if (std.mem.eql(u8, unit, "days")) div = 86400 else {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const diff = to - from;
    const val = @divTrunc(diff, div);
    const uq = try std.json.Stringify.valueAlloc(host.alloc, unit, .{});
    defer host.alloc.free(uq);
    return std.fmt.allocPrint(host.alloc, "{{\"fromUnix\":{d},\"toUnix\":{d},\"seconds\":{d},\"unit\":{s},\"value\":{d}}}", .{ from, to, diff, uq, val });
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "parse", .description = "解析 RFC3339 / 日期 / Unix 时间戳为 UTC 字段", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"value\":{}},\"required\":[\"value\"]}", .handler = toolParse },
        .{ .name = "format", .description = "把 Unix 时间戳格式化为 iso/date/time", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"unix\":{\"type\":\"integer\"},\"format\":{\"type\":\"string\",\"enum\":[\"iso\",\"date\",\"time\"]}},\"required\":[\"unix\"]}", .handler = toolFormat },
        .{ .name = "add", .description = "对时间添加秒/分/时/天", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"value\":{},\"unix\":{\"type\":\"integer\"},\"seconds\":{\"type\":\"integer\"},\"minutes\":{\"type\":\"integer\"},\"hours\":{\"type\":\"integer\"},\"days\":{\"type\":\"integer\"}}}", .handler = toolAdd },
        .{ .name = "diff", .description = "计算两个时间之差", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"from\":{},\"to\":{},\"unit\":{\"type\":\"string\"}},\"required\":[\"from\",\"to\"]}", .handler = toolDiff },
    };
    var server = Server.init(.{ .name = "datetime", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
