//! `excel` 官方插件桌面入口（Zig + `plugin-kit`；文件经 `zilt/fs`，零裸文件/网络访问）。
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

fn decodeB64(alloc: std.mem.Allocator, text: []const u8) ![]u8 {
    if (text.len > core.max_xlsx_bytes * 2) return error.TooLarge;
    const n = std.base64.standard.Decoder.calcSizeForSlice(text) catch return error.InvalidBase64;
    if (n > core.max_xlsx_bytes) return error.TooLarge;
    const buf = alloc.alloc(u8, n) catch return error.OutOfMemory;
    std.base64.standard.Decoder.decode(buf, text) catch return error.InvalidBase64;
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

fn countCells(rows: std.json.Value) usize {
    if (rows != .array) return 0;
    var n: usize = 0;
    for (rows.array.items) |r| {
        if (r == .array) n += r.array.items.len;
    }
    return n;
}

fn writeOutput(host: *HostChannel, bytes: []const u8, rows: usize, cells: usize, sheet: []const u8) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b64 = try encodeB64(a, bytes);
    const bq = try std.json.Stringify.valueAlloc(host.alloc, b64, .{});
    defer host.alloc.free(bq);
    const sq = try std.json.Stringify.valueAlloc(host.alloc, sheet, .{});
    defer host.alloc.free(sq);
    return std.fmt.allocPrint(host.alloc, "{{\"dataB64\":{s},\"sheet\":{s},\"rows\":{d},\"cells\":{d},\"bytes\":{d}}}", .{ bq, sq, rows, cells, bytes.len });
}

fn toolWriteXlsx(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const rv = o.get("rows") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (rv != .array) {
        setErr(host, "InvalidXlsx");
        return error.InvalidXlsx;
    }
    var sheet_name: ?[]const u8 = null;
    if (o.get("sheetName")) |sv| {
        if (sv != .string) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        sheet_name = sv.string;
    }
    const bytes = core.writeXlsx(a, rv, sheet_name) catch |e| {
        setErr(host, switch (e) {
            error.InvalidXlsx => "InvalidXlsx",
            error.TooLarge => "TooLarge",
            else => "OutOfMemory",
        });
        return e;
    };
    return writeOutput(host, bytes, rv.array.items.len, countCells(rv), sheet_name orelse "Sheet1");
}

fn toolWriteXlsxFile(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const path_v = o.get("path") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (path_v != .string or !safeRelPath(path_v.string)) {
        setErr(host, "InvalidPath");
        return error.InvalidPath;
    }
    const rv = o.get("rows") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (rv != .array) {
        setErr(host, "InvalidXlsx");
        return error.InvalidXlsx;
    }
    var sheet_name: ?[]const u8 = null;
    if (o.get("sheetName")) |sv| {
        if (sv != .string) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        sheet_name = sv.string;
    }
    const bytes = core.writeXlsx(a, rv, sheet_name) catch |e| {
        setErr(host, switch (e) {
            error.InvalidXlsx => "InvalidXlsx",
            error.TooLarge => "TooLarge",
            else => "OutOfMemory",
        });
        return e;
    };
    try fsWriteAll(host, path_v.string, bytes);
    const pq = try std.json.Stringify.valueAlloc(host.alloc, path_v.string, .{});
    defer host.alloc.free(pq);
    return std.fmt.allocPrint(host.alloc, "{{\"ok\":true,\"path\":{s},\"bytes\":{d}}}", .{ pq, bytes.len });
}

fn readOutput(host: *HostChannel, res: core.ReadResult) ![]u8 {
    const sq = try std.json.Stringify.valueAlloc(host.alloc, res.sheet_name, .{});
    defer host.alloc.free(sq);
    return std.fmt.allocPrint(host.alloc, "{{\"sheet\":{s},\"rows\":{s},\"rowCount\":{d},\"colCount\":{d}}}", .{ sq, res.rows_json, res.row_count, res.col_count });
}

fn toolReadXlsx(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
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
    const bytes = decodeB64(a, bv.string) catch |e| {
        setErr(host, switch (e) {
            error.TooLarge => "TooLarge",
            error.InvalidBase64 => "InvalidArgs",
            else => "OutOfMemory",
        });
        return e;
    };
    const res = core.readXlsx(a, bytes) catch |e| {
        setErr(host, switch (e) {
            error.InvalidXlsx => "InvalidXlsx",
            error.TooLarge => "TooLarge",
            error.UnsupportedZip => "UnsupportedZip",
            else => "OutOfMemory",
        });
        return e;
    };
    return readOutput(host, res);
}

fn toolReadXlsxFile(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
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
    if (pv != .string or !safeRelPath(pv.string)) {
        setErr(host, "InvalidPath");
        return error.InvalidPath;
    }
    const bytes = try fsReadAll(host, pv.string);
    defer host.alloc.free(bytes);
    const res = core.readXlsx(a, bytes) catch |e| {
        setErr(host, switch (e) {
            error.InvalidXlsx => "InvalidXlsx",
            error.TooLarge => "TooLarge",
            error.UnsupportedZip => "UnsupportedZip",
            else => "OutOfMemory",
        });
        return e;
    };
    return readOutput(host, res);
}

fn toolStatus(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    _ = args_json;
    return host.alloc.dupe(u8, "{\"version\":1,\"format\":\"xlsx\",\"maxRows\":10000,\"maxColumns\":200,\"maxBytes\":8388608}");
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "writeXlsx", .description = "把二维数组写为最小 XLSX（base64 返回）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"rows\":{\"type\":\"array\"},\"sheetName\":{\"type\":\"string\"}},\"required\":[\"rows\"]}", .handler = toolWriteXlsx },
        .{ .name = "writeXlsxFile", .description = "经 zilt/fs 把 XLSX 写入 appData 文件", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"rows\":{\"type\":\"array\"},\"sheetName\":{\"type\":\"string\"},\"path\":{\"type\":\"string\"}},\"required\":[\"rows\",\"path\"]}", .handler = toolWriteXlsxFile },
        .{ .name = "readXlsx", .description = "读取 base64 XLSX 的首个工作表", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"dataB64\":{\"type\":\"string\"}},\"required\":[\"dataB64\"]}", .handler = toolReadXlsx },
        .{ .name = "readXlsxFile", .description = "经 zilt/fs 读取 appData XLSX 文件", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}", .handler = toolReadXlsxFile },
        .{ .name = "status", .description = "返回格式与行列/大小上限", .input_schema_json = "{\"type\":\"object\"}", .handler = toolStatus },
    };
    var server = Server.init(.{ .name = "excel", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
