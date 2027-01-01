//! `compress` 官方插件桌面入口（Zig + `plugin-kit`；文件经 `zilt/fs`，零裸文件/网络访问）。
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
    if (text.len > core.max_input_bytes * 2) return error.TooLarge;
    const n = std.base64.standard.Decoder.calcSizeForSlice(text) catch return error.InvalidBase64;
    if (n > core.max_input_bytes) return error.TooLarge;
    const buf = alloc.alloc(u8, n) catch return error.OutOfMemory;
    std.base64.standard.Decoder.decode(buf, text) catch {
        alloc.free(buf);
        return error.InvalidBase64;
    };
    return buf;
}

fn encodeB64(alloc: std.mem.Allocator, data: []const u8) ![]u8 {
    const n = std.base64.standard.Encoder.calcSize(data.len);
    const buf = alloc.alloc(u8, n) catch return error.OutOfMemory;
    _ = std.base64.standard.Encoder.encode(buf, data);
    return buf;
}

fn fsReadAll(host: *HostChannel, path: []const u8) ![]u8 {
    var reply = host.fsRead("appData", path) catch {
        setErr(host, "FsFailed");
        return error.FsFailed;
    };
    defer reply.deinit(host.alloc);
    switch (reply) {
        .ok => |body| {
            return kit.proxy.decodeReadData(host.alloc, body) catch {
                setErr(host, "FsFailed");
                return error.FsFailed;
            };
        },
        .err => |msg| {
            if (std.mem.indexOf(u8, msg, "NotFound") != null) {
                setErr(host, "NotFound");
                return error.NotFound;
            }
            if (std.mem.indexOf(u8, msg, "ScopeDenied") != null or std.mem.indexOf(u8, msg, "PathEscape") != null) {
                setErr(host, "ScopeDenied");
                return error.ScopeDenied;
            }
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
    }
}

fn fsWriteAll(host: *HostChannel, path: []const u8, data: []const u8) !void {
    var reply = host.fsWrite("appData", path, data) catch {
        setErr(host, "FsFailed");
        return error.FsFailed;
    };
    defer reply.deinit(host.alloc);
    switch (reply) {
        .ok => {},
        .err => {
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
    }
}

fn toolGzip(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const has_text = o.get("text") != null;
    const has_b64 = o.get("dataB64") != null;
    if (has_text == has_b64) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    var raw: []const u8 = undefined;
    if (o.get("text")) |tv| {
        if (tv != .string or tv.string.len > core.max_input_bytes) {
            setErr(host, if (tv == .string) "TooLarge" else "InvalidArgs");
            return if (tv == .string) error.TooLarge else error.InvalidArgs;
        }
        raw = tv.string;
    } else {
        const bv = o.get("dataB64").?;
        if (bv != .string) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        raw = decodeB64(a, bv.string) catch |e| {
            setErr(host, switch (e) {
                error.TooLarge => "TooLarge",
                error.InvalidBase64 => "InvalidArgs",
                else => "OutOfMemory",
            });
            return e;
        };
    }
    const gz = core.gzipCompress(a, raw) catch |e| {
        setErr(host, if (e == error.TooLarge) "TooLarge" else "OutOfMemory");
        return e;
    };
    const b64 = try encodeB64(host.alloc, gz);
    defer host.alloc.free(b64);
    const bq = try std.json.Stringify.valueAlloc(host.alloc, b64, .{});
    defer host.alloc.free(bq);
    return std.fmt.allocPrint(host.alloc, "{{\"dataB64\":{s},\"inputBytes\":{d},\"outputBytes\":{d}}}", .{ bq, raw.len, gz.len });
}

fn toolGunzip(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const bv = o.get("dataB64") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (bv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const gz = decodeB64(a, bv.string) catch |e| {
        setErr(host, switch (e) {
            error.TooLarge => "TooLarge",
            error.InvalidBase64 => "InvalidArgs",
            else => "OutOfMemory",
        });
        return e;
    };
    const raw = core.gunzipLimited(a, gz) catch |e| {
        setErr(host, switch (e) {
            error.TooLarge => "TooLarge",
            error.InvalidGzip => "InvalidGzip",
            else => "OutOfMemory",
        });
        return e;
    };
    const b64 = try encodeB64(host.alloc, raw);
    defer host.alloc.free(b64);
    const bq = try std.json.Stringify.valueAlloc(host.alloc, b64, .{});
    defer host.alloc.free(bq);
    return std.fmt.allocPrint(host.alloc, "{{\"dataB64\":{s},\"inputBytes\":{d},\"outputBytes\":{d}}}", .{ bq, gz.len, raw.len });
}

fn strArg(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    if (v != .string) return null;
    return v.string;
}

fn toolGzipFile(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const path = strArg(o, "path") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    core.validateRelPath(path) catch {
        setErr(host, "InvalidPath");
        return error.InvalidPath;
    };
    const out_path = strArg(o, "outPath") orelse try std.fmt.allocPrint(a, "{s}.gz", .{path});
    core.validateRelPath(out_path) catch {
        setErr(host, "InvalidPath");
        return error.InvalidPath;
    };
    const raw = try fsReadAll(host, path);
    defer host.alloc.free(raw);
    const gz = core.gzipCompress(host.alloc, raw) catch |e| {
        setErr(host, if (e == error.TooLarge) "TooLarge" else "OutOfMemory");
        return e;
    };
    defer host.alloc.free(gz);
    try fsWriteAll(host, out_path, gz);
    const pq = try std.json.Stringify.valueAlloc(host.alloc, path, .{});
    defer host.alloc.free(pq);
    const oq = try std.json.Stringify.valueAlloc(host.alloc, out_path, .{});
    defer host.alloc.free(oq);
    return std.fmt.allocPrint(host.alloc, "{{\"path\":{s},\"outPath\":{s},\"inputBytes\":{d},\"outputBytes\":{d}}}", .{ pq, oq, raw.len, gz.len });
}

fn toolGunzipFile(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const path = strArg(o, "path") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    core.validateRelPath(path) catch {
        setErr(host, "InvalidPath");
        return error.InvalidPath;
    };
    const out_path = strArg(o, "outPath") orelse blk: {
        if (std.mem.endsWith(u8, path, ".gz") and path.len > 3) break :blk path[0 .. path.len - 3];
        break :blk try std.fmt.allocPrint(a, "{s}.out", .{path});
    };
    core.validateRelPath(out_path) catch {
        setErr(host, "InvalidPath");
        return error.InvalidPath;
    };
    const gz = try fsReadAll(host, path);
    defer host.alloc.free(gz);
    const raw = core.gunzipLimited(host.alloc, gz) catch |e| {
        setErr(host, switch (e) {
            error.TooLarge => "TooLarge",
            error.InvalidGzip => "InvalidGzip",
            else => "OutOfMemory",
        });
        return e;
    };
    defer host.alloc.free(raw);
    try fsWriteAll(host, out_path, raw);
    const pq = try std.json.Stringify.valueAlloc(host.alloc, path, .{});
    defer host.alloc.free(pq);
    const oq = try std.json.Stringify.valueAlloc(host.alloc, out_path, .{});
    defer host.alloc.free(oq);
    return std.fmt.allocPrint(host.alloc, "{{\"path\":{s},\"outPath\":{s},\"inputBytes\":{d},\"outputBytes\":{d}}}", .{ pq, oq, gz.len, raw.len });
}

fn toolStatus(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    _ = args_json;
    _ = host;
    return std.heap.page_allocator.dupe(u8, "{\"version\":1,\"format\":\"gzip\",\"maxInputBytes\":4194304,\"maxOutputBytes\":8388608}") catch error.OutOfMemory;
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const obj_schema = "{\"type\":\"object\"}";
    const tools = [_]Tool{
        .{ .name = "gzip", .description = "gzip 压缩文本或 base64 字节（≤4 MiB）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"dataB64\":{\"type\":\"string\"}}}", .handler = toolGzip },
        .{ .name = "gunzip", .description = "解压 base64 gzip 字节（输出 ≤8 MiB）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"dataB64\":{\"type\":\"string\"}},\"required\":[\"dataB64\"]}", .handler = toolGunzip },
        .{ .name = "gzipFile", .description = "经 zilt/fs 压缩 appData 文件（默认写入 <path>.gz）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"outPath\":{\"type\":\"string\"}},\"required\":[\"path\"]}", .handler = toolGzipFile },
        .{ .name = "gunzipFile", .description = "经 zilt/fs 解压 appData 文件（默认去掉 .gz 或写 .out）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"outPath\":{\"type\":\"string\"}},\"required\":[\"path\"]}", .handler = toolGunzipFile },
        .{ .name = "status", .description = "返回插件能力与大小上限", .input_schema_json = obj_schema, .handler = toolStatus },
    };
    var server = Server.init(.{ .name = "compress", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
