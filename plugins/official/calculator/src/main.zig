//! `calculator` 官方插件桌面入口（纯 Zig 原生、零权限）。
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

fn toolEval(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const ev = o.get("expression") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (ev != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const res = core.eval(a, ev.string) catch |e| {
        setErr(host, switch (e) {
            error.InvalidExpression => "InvalidExpression",
            error.DivisionByZero => "DivisionByZero",
            error.NotFinite => "NotFinite",
            else => "OutOfMemory",
        });
        return e;
    };
    const fq = try std.json.Stringify.valueAlloc(host.alloc, res.formatted, .{});
    defer host.alloc.free(fq);
    return std.fmt.allocPrint(host.alloc, "{{\"value\":{s},\"formatted\":{s}}}", .{ res.formatted, fq });
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "eval", .description = "求值算术表达式（支持括号、^、% 与常用函数）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"expression\":{\"type\":\"string\"}},\"required\":[\"expression\"]}", .handler = toolEval },
    };
    var server = Server.init(.{ .name = "calculator", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
