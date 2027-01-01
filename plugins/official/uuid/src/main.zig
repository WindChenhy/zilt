//! `uuid` 官方插件桌面入口（Zig + `plugin-kit`，进程外 MCP stdio，零权限）。
const std = @import("std");
const kit = @import("plugin_kit");
const core = @import("core.zig");

const Server = kit.server.Server;
const HostChannel = kit.server.HostChannel;
const Tool = kit.server.Tool;

const Ctx = struct { io: std.Io };

fn setErr(host: *HostChannel, name: []const u8) void {
    host.error_message = name;
}

fn parseObject(alloc: std.mem.Allocator, args_json: []const u8) !std.json.ObjectMap {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, args_json, .{}) catch return error.InvalidArgs;
    if (parsed.value != .object) return error.InvalidArgs;
    return parsed.value.object;
}

fn toolGenerate(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseObject(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };

    var version: u8 = 4;
    if (o.get("version")) |v| {
        if (v != .integer or (v.integer != 4 and v.integer != 7)) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        version = @intCast(v.integer);
    }
    var count: usize = 1;
    if (o.get("count")) |v| {
        if (v != .integer or v.integer < 1 or v.integer > 100) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        count = @intCast(v.integer);
    }

    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.print(host.alloc, "{{\"version\":{d},\"count\":{d},\"uuids\":[", .{ version, count });
    var i: usize = 0;
    while (i < count) : (i += 1) {
        if (i != 0) try buf.append(host.alloc, ',');
        var rnd: [16]u8 = undefined;
        std.Io.random(ctx.io, &rnd);
        const bytes = if (version == 4) core.makeV4(rnd) else blk: {
            const now_ns = std.Io.Timestamp.now(ctx.io, .real).nanoseconds;
            const ms_i = @divFloor(now_ns, std.time.ns_per_ms);
            const ms: u64 = if (ms_i < 0) 0 else @intCast(ms_i);
            break :blk core.makeV7(ms, rnd[0..10].*);
        };
        const text = try core.format(a, bytes);
        const q = try std.json.Stringify.valueAlloc(host.alloc, text, .{});
        defer host.alloc.free(q);
        try buf.appendSlice(host.alloc, q);
    }
    try buf.appendSlice(host.alloc, "]}");
    return buf.toOwnedSlice(host.alloc);
}

fn toolValidate(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseObject(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const uv = o.get("uuid") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (uv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const bytes = core.parse(uv.string) catch {
        return host.alloc.dupe(u8, "{\"valid\":false,\"version\":null,\"variant\":null,\"canonical\":null}");
    };
    const canonical = try core.format(a, bytes);
    const cq = try std.json.Stringify.valueAlloc(host.alloc, canonical, .{});
    defer host.alloc.free(cq);
    const vn = try std.json.Stringify.valueAlloc(host.alloc, core.variantName(bytes), .{});
    defer host.alloc.free(vn);
    return std.fmt.allocPrint(host.alloc, "{{\"valid\":true,\"version\":{d},\"variant\":{s},\"canonical\":{s}}}", .{ core.versionOf(bytes), vn, cq });
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx = Ctx{ .io = threaded.io() };
    const tools = [_]Tool{
        .{ .name = "generate", .description = "生成 UUID（默认 v4，可选 v7；count 1..100）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"version\":{\"type\":\"integer\",\"enum\":[4,7]},\"count\":{\"type\":\"integer\"}}}", .handler = toolGenerate },
        .{ .name = "validate", .description = "校验并规范化 UUID（返回版本与变体）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"uuid\":{\"type\":\"string\"}},\"required\":[\"uuid\"]}", .handler = toolValidate },
    };
    var server = Server.init(.{ .name = "uuid", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
