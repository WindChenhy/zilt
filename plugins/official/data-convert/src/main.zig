//! `data-convert` 官方插件桌面入口（纯 Zig 原生、零权限）。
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

fn delimiterArg(o: std.json.ObjectMap) ?[]const u8 {
    if (o.get("delimiter")) |v| {
        if (v != .string) return null;
        return v.string;
    }
    return ",";
}

fn toolJsonToCsv(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const jv = o.get("json") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (jv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const delim_text = delimiterArg(o) orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const delim = core.parseDelimiter(delim_text) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const res = core.jsonToCsv(a, jv.string, delim) catch |e| {
        setErr(host, switch (e) {
            error.InvalidJson => "InvalidJson",
            error.TooLarge => "TooLarge",
            else => "OutOfMemory",
        });
        return e;
    };
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    const cq = try std.json.Stringify.valueAlloc(host.alloc, res.csv, .{});
    defer host.alloc.free(cq);
    try buf.print(host.alloc, "{{\"csv\":{s},\"rows\":{d},\"columns\":[", .{ cq, res.rows });
    for (res.columns, 0..) |c, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const q = try std.json.Stringify.valueAlloc(host.alloc, c, .{});
        defer host.alloc.free(q);
        try buf.appendSlice(host.alloc, q);
    }
    try buf.appendSlice(host.alloc, "]}");
    return buf.toOwnedSlice(host.alloc);
}

fn toolCsvToJson(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const cv = o.get("csv") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (cv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const delim_text = delimiterArg(o) orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const delim = core.parseDelimiter(delim_text) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    var typed = false;
    if (o.get("typed")) |tv| {
        if (tv != .bool) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        typed = tv.bool;
    }
    const res = core.csvToJson(a, cv.string, delim, typed) catch |e| {
        setErr(host, switch (e) {
            error.InvalidCsv => "InvalidCsv",
            error.TooLarge => "TooLarge",
            else => "OutOfMemory",
        });
        return e;
    };
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.print(host.alloc, "{{\"rows\":{s},\"count\":{d},\"columns\":[", .{ res.rows_json, res.count });
    for (res.columns, 0..) |c, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const q = try std.json.Stringify.valueAlloc(host.alloc, c, .{});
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
        .{ .name = "jsonToCsv", .description = "把 JSON 对象数组转换为 CSV/TSV", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"json\":{\"type\":\"string\"},\"delimiter\":{\"type\":\"string\"}},\"required\":[\"json\"]}", .handler = toolJsonToCsv },
        .{ .name = "csvToJson", .description = "把 CSV/TSV 转换为 JSON 对象数组", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"csv\":{\"type\":\"string\"},\"delimiter\":{\"type\":\"string\"},\"typed\":{\"type\":\"boolean\"}},\"required\":[\"csv\"]}", .handler = toolCsvToJson },
    };
    var server = Server.init(.{ .name = "data-convert", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
