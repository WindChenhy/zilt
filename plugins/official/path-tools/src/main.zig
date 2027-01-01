//! `path-tools` 官方插件桌面入口（纯 Zig 原生、零权限）。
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

fn parseStyle(o: std.json.ObjectMap) !core.Style {
    const v = o.get("style") orelse return .posix;
    if (v != .string) return error.InvalidArgs;
    if (std.mem.eql(u8, v.string, "posix")) return .posix;
    if (std.mem.eql(u8, v.string, "windows")) return .windows;
    return error.InvalidArgs;
}

fn toolNormalize(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const pv = o.get("path") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (pv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const style = parseStyle(o) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const norm = core.normalize(a, pv.string, style) catch |e| {
        setErr(host, if (e == error.InvalidPath) "InvalidPath" else "OutOfMemory");
        return e;
    };
    const q = try std.json.Stringify.valueAlloc(host.alloc, norm, .{});
    defer host.alloc.free(q);
    return std.fmt.allocPrint(host.alloc, "{{\"path\":{s}}}", .{q});
}

fn toolSplit(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const pv = o.get("path") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (pv != .string or pv.string.len == 0 or pv.string.len > 1024) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const style = parseStyle(o) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const r = core.split(pv.string, style);
    const dq = try std.json.Stringify.valueAlloc(host.alloc, r.dir, .{});
    defer host.alloc.free(dq);
    const bq = try std.json.Stringify.valueAlloc(host.alloc, r.base, .{});
    defer host.alloc.free(bq);
    const sq = try std.json.Stringify.valueAlloc(host.alloc, r.stem, .{});
    defer host.alloc.free(sq);
    const eq = try std.json.Stringify.valueAlloc(host.alloc, r.ext, .{});
    defer host.alloc.free(eq);
    return std.fmt.allocPrint(host.alloc, "{{\"dir\":{s},\"base\":{s},\"stem\":{s},\"ext\":{s}}}", .{ dq, bq, sq, eq });
}

fn toolSanitize(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const nv = o.get("name") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (nv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    var repl: []const u8 = "_";
    if (o.get("replacement")) |rv| {
        if (rv != .string or rv.string.len > 8) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        repl = rv.string;
    }
    const out = core.sanitizeFilename(a, nv.string, repl) catch {
        setErr(host, "InvalidPath");
        return error.InvalidPath;
    };
    const q = try std.json.Stringify.valueAlloc(host.alloc, out, .{});
    defer host.alloc.free(q);
    return std.fmt.allocPrint(host.alloc, "{{\"name\":{s}}}", .{q});
}

fn toolSafe(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const pv = o.get("path") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (pv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const r = core.isSafeRelative(pv.string);
    if (r.reason) |reason| {
        const q = try std.json.Stringify.valueAlloc(host.alloc, reason, .{});
        defer host.alloc.free(q);
        return std.fmt.allocPrint(host.alloc, "{{\"safe\":false,\"reason\":{s}}}", .{q});
    }
    return host.alloc.dupe(u8, "{\"safe\":true,\"reason\":null}");
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "normalize", .description = "规范化路径（解析 ./.. 与重复分隔符）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"style\":{\"type\":\"string\",\"enum\":[\"posix\",\"windows\"]}},\"required\":[\"path\"]}", .handler = toolNormalize },
        .{ .name = "split", .description = "拆分路径为 dir/base/stem/ext", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"style\":{\"type\":\"string\",\"enum\":[\"posix\",\"windows\"]}},\"required\":[\"path\"]}", .handler = toolSplit },
        .{ .name = "sanitizeFilename", .description = "清洗跨平台安全文件名", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"replacement\":{\"type\":\"string\"}},\"required\":[\"name\"]}", .handler = toolSanitize },
        .{ .name = "isSafeRelative", .description = "检查路径是否为无逃逸相对路径", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}", .handler = toolSafe },
    };
    var server = Server.init(.{ .name = "path-tools", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
