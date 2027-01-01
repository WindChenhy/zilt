//! `image-info` 官方插件桌面入口（Zig + `plugin-kit`；文件经 `zilt/fs`，零裸文件/网络访问）。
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
    if (text.len > core.max_bytes * 2) return error.TooLarge;
    const n = std.base64.standard.Decoder.calcSizeForSlice(text) catch return error.InvalidBase64;
    if (n > core.max_bytes) return error.TooLarge;
    const buf = alloc.alloc(u8, n) catch return error.OutOfMemory;
    std.base64.standard.Decoder.decode(buf, text) catch return error.InvalidBase64;
    return buf;
}

fn safeRelPath(path: []const u8) bool {
    if (path.len == 0 or path.len > 200) return false;
    if (path[0] == '/' or std.mem.indexOfScalar(u8, path, '\\') != null) return false;
    if (path.len >= 2 and std.ascii.isAlphabetic(path[0]) and path[1] == ':') return false;
    for (path) |c| if (c < 0x20 or c == 0x7f) return false;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return false;
    }
    return true;
}

fn fsReadAll(host: *HostChannel, path: []const u8) ![]u8 {
    var reply = host.fsRead("appData", path) catch {
        setErr(host, "FsFailed");
        return error.FsFailed;
    };
    defer reply.deinit(host.alloc);
    switch (reply) {
        .ok => |body| return kit.proxy.decodeReadData(host.alloc, body) catch {
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
        .err => |msg| {
            if (std.mem.indexOf(u8, msg, "NotFound") != null) {
                setErr(host, "NotFound");
                return error.NotFound;
            }
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
    }
}

fn toolProbe(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const has_path = o.get("path") != null;
    const has_b64 = o.get("dataB64") != null;
    if (has_path == has_b64) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    var data: []const u8 = undefined;
    if (o.get("path")) |pv| {
        if (pv != .string or !safeRelPath(pv.string)) {
            setErr(host, "InvalidPath");
            return error.InvalidPath;
        }
        data = try fsReadAll(host, pv.string);
    } else {
        const bv = o.get("dataB64").?;
        if (bv != .string) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        data = decodeB64(a, bv.string) catch |e| {
            setErr(host, switch (e) {
                error.TooLarge => "TooLarge",
                error.InvalidBase64 => "InvalidArgs",
                else => "OutOfMemory",
            });
            return e;
        };
    }
    const res = core.probe(data) catch |e| {
        setErr(host, switch (e) {
            error.UnsupportedFormat => "UnsupportedFormat",
            error.InvalidImage => "InvalidImage",
        });
        return e;
    };
    const fq = try std.json.Stringify.valueAlloc(host.alloc, res.format, .{});
    defer host.alloc.free(fq);
    return std.fmt.allocPrint(host.alloc, "{{\"format\":{s},\"width\":{d},\"height\":{d},\"bytes\":{d}}}", .{ fq, res.width, res.height, res.bytes });
}

fn toolStatus(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    _ = args_json;
    return host.alloc.dupe(u8, "{\"version\":1,\"formats\":[\"png\",\"jpeg\",\"gif\",\"webp\",\"bmp\"],\"maxBytes\":16777216}");
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "probe", .description = "探测 PNG/JPEG/GIF/WebP/BMP 尺寸（dataB64 或 appData path）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"dataB64\":{\"type\":\"string\"}}}", .handler = toolProbe },
        .{ .name = "status", .description = "返回支持的格式与大小上限", .input_schema_json = "{\"type\":\"object\"}", .handler = toolStatus },
    };
    var server = Server.init(.{ .name = "image-info", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
