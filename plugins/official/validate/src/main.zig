//! `validate` 官方插件桌面入口（纯 Zig 原生、零权限）。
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

fn valueArg(o: std.json.ObjectMap) ?[]const u8 {
    const v = o.get("value") orelse return null;
    if (v != .string) return null;
    return v.string;
}

fn boolJson(host: *HostChannel, ok: bool) ![]u8 {
    return host.alloc.dupe(u8, if (ok) "{\"valid\":true}" else "{\"valid\":false}");
}

fn toolEmail(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const o = parseArgs(arena.allocator(), args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const v = valueArg(o) orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    return boolJson(host, core.validEmail(v));
}

fn toolHostname(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const o = parseArgs(arena.allocator(), args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const v = valueArg(o) orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    return boolJson(host, core.validHostname(v));
}

fn toolIpv4(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const o = parseArgs(arena.allocator(), args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const v = valueArg(o) orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    return boolJson(host, core.validIpv4(v));
}

fn toolLuhn(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const o = parseArgs(arena.allocator(), args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const v = valueArg(o) orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    return boolJson(host, core.validLuhn(v));
}

fn toolJson(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const o = parseArgs(arena.allocator(), args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const v = valueArg(o) orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    return boolJson(host, core.validJson(arena.allocator(), v));
}

fn toolUrl(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const v = valueArg(o) orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const info = core.parseUrl(v);
    if (!info.valid) {
        return host.alloc.dupe(u8, "{\"valid\":false,\"scheme\":null,\"host\":null,\"port\":null}");
    }
    const sq = try std.json.Stringify.valueAlloc(host.alloc, info.scheme.?, .{});
    defer host.alloc.free(sq);
    const hq = try std.json.Stringify.valueAlloc(host.alloc, info.host.?, .{});
    defer host.alloc.free(hq);
    if (info.port) |p| {
        return std.fmt.allocPrint(host.alloc, "{{\"valid\":true,\"scheme\":{s},\"host\":{s},\"port\":{d}}}", .{ sq, hq, p });
    }
    return std.fmt.allocPrint(host.alloc, "{{\"valid\":true,\"scheme\":{s},\"host\":{s},\"port\":null}}", .{ sq, hq });
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const schema = "{\"type\":\"object\",\"properties\":{\"value\":{\"type\":\"string\"}},\"required\":[\"value\"]}";
    const tools = [_]Tool{
        .{ .name = "email", .description = "校验邮箱地址格式", .input_schema_json = schema, .handler = toolEmail },
        .{ .name = "url", .description = "解析并校验 URL（scheme/host/port）", .input_schema_json = schema, .handler = toolUrl },
        .{ .name = "ipv4", .description = "校验 IPv4 地址", .input_schema_json = schema, .handler = toolIpv4 },
        .{ .name = "hostname", .description = "校验 DNS 主机名", .input_schema_json = schema, .handler = toolHostname },
        .{ .name = "luhn", .description = "校验银行卡号 Luhn 校验和", .input_schema_json = schema, .handler = toolLuhn },
        .{ .name = "json", .description = "校验 JSON 文本格式", .input_schema_json = schema, .handler = toolJson },
    };
    var server = Server.init(.{ .name = "validate", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
