//! `color` 官方插件桌面入口（纯 Zig 原生、零权限）。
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

fn colorToJson(host: *HostChannel, c: core.Color) ![]u8 {
    const a = host.alloc;
    const hex = try core.formatHex(a, c);
    defer a.free(hex);
    const q = try std.json.Stringify.valueAlloc(a, hex, .{});
    defer a.free(q);
    return std.fmt.allocPrint(a, "{{\"r\":{d},\"g\":{d},\"b\":{d},\"a\":{d},\"hex\":{s}}}", .{ c.r, c.g, c.b, c.a, q });
}

fn toolParse(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const value = strArg(o, "value") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const c = core.parse(value) catch {
        setErr(host, "InvalidColor");
        return error.InvalidColor;
    };
    return colorToJson(host, c);
}

fn toolFormat(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const value = strArg(o, "value") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const fmt = strArg(o, "format") orelse "hex";
    const c = core.parse(value) catch {
        setErr(host, "InvalidColor");
        return error.InvalidColor;
    };
    const formatted = if (std.mem.eql(u8, fmt, "hex"))
        try core.formatHex(a, c)
    else if (std.mem.eql(u8, fmt, "rgb") or std.mem.eql(u8, fmt, "rgba"))
        try core.formatRgb(a, c)
    else if (std.mem.eql(u8, fmt, "hsl") or std.mem.eql(u8, fmt, "hsla"))
        try core.formatHsl(a, c)
    else {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const fq = try std.json.Stringify.valueAlloc(host.alloc, formatted, .{});
    defer host.alloc.free(fq);
    return std.fmt.allocPrint(host.alloc, "{{\"format\":\"{s}\",\"value\":{s}}}", .{ fmt, fq });
}

fn toolContrast(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const fgv = strArg(o, "foreground") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const bgv = strArg(o, "background") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const fg = core.parse(fgv) catch {
        setErr(host, "InvalidColor");
        return error.InvalidColor;
    };
    const bg = core.parse(bgv) catch {
        setErr(host, "InvalidColor");
        return error.InvalidColor;
    };
    const ratio = core.contrastRatio(fg, bg);
    const rq = try std.json.Stringify.valueAlloc(host.alloc, ratio, .{});
    defer host.alloc.free(rq);
    return std.fmt.allocPrint(host.alloc, "{{\"ratio\":{s},\"wcagAA\":{s},\"wcagAAA\":{s},\"wcagAALarge\":{s}}}", .{
        rq,
        if (ratio >= 4.5) "true" else "false",
        if (ratio >= 7.0) "true" else "false",
        if (ratio >= 3.0) "true" else "false",
    });
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "parse", .description = "解析 CSS 颜色（#hex / rgb / rgba / hsl / hsla）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"value\":{\"type\":\"string\"}},\"required\":[\"value\"]}", .handler = toolParse },
        .{ .name = "format", .description = "把颜色转换为 hex / rgb / hsl", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"value\":{\"type\":\"string\"},\"format\":{\"type\":\"string\",\"enum\":[\"hex\",\"rgb\",\"hsl\"]}},\"required\":[\"value\"]}", .handler = toolFormat },
        .{ .name = "contrast", .description = "计算两色 WCAG 对比度与 AA/AAA 通过性", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"foreground\":{\"type\":\"string\"},\"background\":{\"type\":\"string\"}},\"required\":[\"foreground\",\"background\"]}", .handler = toolContrast },
    };
    var server = Server.init(.{ .name = "color", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
