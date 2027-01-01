//! `mime` 官方插件桌面入口（纯 Zig 原生、零权限）。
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

fn decodeB64(alloc: std.mem.Allocator, text: []const u8) ![]u8 {
    if (text.len > 8 * 1024 * 1024) return error.TooLarge;
    const n = std.base64.standard.Decoder.calcSizeForSlice(text) catch return error.InvalidBase64;
    const buf = alloc.alloc(u8, n) catch return error.OutOfMemory;
    std.base64.standard.Decoder.decode(buf, text) catch return error.InvalidBase64;
    return buf;
}

fn toolDetect(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    var name: ?[]const u8 = null;
    if (o.get("name")) |v| {
        if (v != .string or v.string.len == 0 or v.string.len > 1024) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        name = v.string;
    }
    var data: ?[]u8 = null;
    if (o.get("dataB64")) |v| {
        if (v != .string) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        data = decodeB64(a, v.string) catch |e| {
            setErr(host, if (e == error.TooLarge) "TooLarge" else "InvalidArgs");
            return e;
        };
    }
    if (name == null and data == null) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const d = core.detect(data, name);
    const mq = try std.json.Stringify.valueAlloc(host.alloc, d.mime, .{});
    defer host.alloc.free(mq);
    const eq = try std.json.Stringify.valueAlloc(host.alloc, d.ext, .{});
    defer host.alloc.free(eq);
    const sq = try std.json.Stringify.valueAlloc(host.alloc, d.source, .{});
    defer host.alloc.free(sq);
    return std.fmt.allocPrint(host.alloc, "{{\"mime\":{s},\"ext\":{s},\"source\":{s}}}", .{ mq, eq, sq });
}

fn toolParseHeader(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const hv = o.get("header") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (hv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const ct = core.parseContentType(a, hv.string) catch {
        setErr(host, "InvalidContentType");
        return error.InvalidContentType;
    };
    const mq = try std.json.Stringify.valueAlloc(host.alloc, ct.mime, .{});
    defer host.alloc.free(mq);
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.print(host.alloc, "{{\"mime\":{s},\"params\":[", .{mq});
    for (0..ct.param_count) |i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const nq = try std.json.Stringify.valueAlloc(host.alloc, ct.params[i].name, .{});
        defer host.alloc.free(nq);
        const vq = try std.json.Stringify.valueAlloc(host.alloc, ct.params[i].value, .{});
        defer host.alloc.free(vq);
        try buf.print(host.alloc, "{{\"name\":{s},\"value\":{s}}}", .{ nq, vq });
    }
    try buf.appendSlice(host.alloc, "]}");
    return buf.toOwnedSlice(host.alloc);
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "detect", .description = "按魔数/扩展名识别 MIME 类型", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"dataB64\":{\"type\":\"string\"}}}", .handler = toolDetect },
        .{ .name = "parseContentType", .description = "解析 Content-Type 头（type/subtype 与参数）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"header\":{\"type\":\"string\"}},\"required\":[\"header\"]}", .handler = toolParseHeader },
    };
    var server = Server.init(.{ .name = "mime", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
