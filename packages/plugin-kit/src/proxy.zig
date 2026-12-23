//! 宿主代理（反向 RPC 客户端）：插件 → `zilt/fs` / `zilt/http` / `zilt/settings`。
//! 参数与结果字段与 `src/zilt/plugin_host.zig` 对齐（code=-32010，message=错误名）。
const std = @import("std");
const protocol = @import("protocol.zig");

pub const Header = struct { name: []const u8, value: []const u8 };

pub const HttpOptions = struct {
    method: []const u8 = "GET",
    url: []const u8,
    headers: []const Header = &.{},
    body: []const u8 = "",
    timeout_ms: ?u32 = null,
};

fn base64Encode(alloc: std.mem.Allocator, data: []const u8) ![]u8 {
    const n = std.base64.standard.Encoder.calcSize(data.len);
    const buf = try alloc.alloc(u8, n);
    errdefer alloc.free(buf);
    _ = std.base64.standard.Encoder.encode(buf, data);
    return buf;
}

fn base64Decode(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    const n = std.base64.standard.Decoder.calcSizeForSlice(s) catch return error.InvalidBase64;
    const buf = try alloc.alloc(u8, n);
    errdefer alloc.free(buf);
    std.base64.standard.Decoder.decode(buf, s) catch return error.InvalidBase64;
    return buf;
}

/// zilt/fs read：`{op:"read",scope,path,offset?,len?}`。
pub fn fsReadParams(alloc: std.mem.Allocator, scope: []const u8, path: []const u8, offset: u64, len: ?usize) ![]u8 {
    const sc = try std.json.Stringify.valueAlloc(alloc, scope, .{});
    defer alloc.free(sc);
    const p = try std.json.Stringify.valueAlloc(alloc, path, .{});
    defer alloc.free(p);
    if (len) |l| {
        return std.fmt.allocPrint(alloc, "{{\"op\":\"read\",\"scope\":{s},\"path\":{s},\"offset\":{d},\"len\":{d}}}", .{ sc, p, offset, l });
    }
    if (offset != 0) {
        return std.fmt.allocPrint(alloc, "{{\"op\":\"read\",\"scope\":{s},\"path\":{s},\"offset\":{d}}}", .{ sc, p, offset });
    }
    return std.fmt.allocPrint(alloc, "{{\"op\":\"read\",\"scope\":{s},\"path\":{s}}}", .{ sc, p });
}

/// zilt/fs write：`data_b64` 自动编码；`append=true` 时追加而非覆盖。
pub fn fsWriteParams(alloc: std.mem.Allocator, scope: []const u8, path: []const u8, data: []const u8, append: bool) ![]u8 {
    const sc = try std.json.Stringify.valueAlloc(alloc, scope, .{});
    defer alloc.free(sc);
    const p = try std.json.Stringify.valueAlloc(alloc, path, .{});
    defer alloc.free(p);
    const b64 = try base64Encode(alloc, data);
    defer alloc.free(b64);
    return std.fmt.allocPrint(alloc, "{{\"op\":\"write\",\"scope\":{s},\"path\":{s},\"data_b64\":\"{s}\",\"append\":{s}}}", .{
        sc, p, b64, if (append) "true" else "false",
    });
}

pub fn fsSimpleParams(alloc: std.mem.Allocator, op: enum { list, stat }, scope: []const u8, path: []const u8) ![]u8 {
    const sc = try std.json.Stringify.valueAlloc(alloc, scope, .{});
    defer alloc.free(sc);
    const p = try std.json.Stringify.valueAlloc(alloc, path, .{});
    defer alloc.free(p);
    const name = switch (op) {
        .list => "list",
        .stat => "stat",
    };
    return std.fmt.allocPrint(alloc, "{{\"op\":\"{s}\",\"scope\":{s},\"path\":{s}}}", .{ name, sc, p });
}

pub fn httpParams(alloc: std.mem.Allocator, opts: HttpOptions) ![]u8 {
    const m = try std.json.Stringify.valueAlloc(alloc, opts.method, .{});
    defer alloc.free(m);
    const u = try std.json.Stringify.valueAlloc(alloc, opts.url, .{});
    defer alloc.free(u);
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(alloc);
    try buf.print(alloc, "{{\"method\":{s},\"url\":{s}", .{ m, u });
    if (opts.headers.len > 0) {
        try buf.appendSlice(alloc, ",\"headers\":{");
        for (opts.headers, 0..) |h, i| {
            if (i != 0) try buf.append(alloc, ',');
            const hn = try std.json.Stringify.valueAlloc(alloc, h.name, .{});
            defer alloc.free(hn);
            const hv = try std.json.Stringify.valueAlloc(alloc, h.value, .{});
            defer alloc.free(hv);
            try buf.print(alloc, "{s}:{s}", .{ hn, hv });
        }
        try buf.append(alloc, '}');
    }
    if (opts.body.len > 0) {
        const b64 = try base64Encode(alloc, opts.body);
        defer alloc.free(b64);
        try buf.print(alloc, ",\"body_b64\":\"{s}\"", .{b64});
    }
    if (opts.timeout_ms) |t| {
        try buf.print(alloc, ",\"timeout_ms\":{d}", .{t});
    }
    try buf.append(alloc, '}');
    return buf.toOwnedSlice(alloc);
}

pub fn settingsGetParams(alloc: std.mem.Allocator, key: []const u8) ![]u8 {
    const k = try std.json.Stringify.valueAlloc(alloc, key, .{});
    defer alloc.free(k);
    return std.fmt.allocPrint(alloc, "{{\"action\":\"get\",\"key\":{s}}}", .{k});
}

/// `value_json` 为 JSON 值原文（字符串需已加引号，或由调用方用 `jsonQuote` 生成）。
pub fn settingsSetParams(alloc: std.mem.Allocator, key: []const u8, value_json: []const u8) ![]u8 {
    const k = try std.json.Stringify.valueAlloc(alloc, key, .{});
    defer alloc.free(k);
    return std.fmt.allocPrint(alloc, "{{\"action\":\"set\",\"key\":{s},\"value\":{s}}}", .{ k, value_json });
}

pub fn settingsAllParams() []const u8 {
    return "{\"action\":\"all\"}";
}

pub fn jsonQuote(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    return std.json.Stringify.valueAlloc(alloc, s, .{});
}

fn fieldInt(json_text: []const u8, key: []const u8) !i64 {
    var parsed = std.json.parseFromSlice(std.json.Value, std.heap.page_allocator, json_text, .{}) catch return error.BadReply;
    defer parsed.deinit();
    if (parsed.value != .object) return error.BadReply;
    const v = parsed.value.object.get(key) orelse return error.BadReply;
    return switch (v) {
        .integer => |n| n,
        else => error.BadReply,
    };
}

pub fn parseWritten(result_json: []const u8) !u64 {
    const n = try fieldInt(result_json, "written");
    return if (n >= 0) @intCast(n) else error.BadReply;
}

pub fn parseHttpStatus(result_json: []const u8) !i64 {
    return fieldInt(result_json, "status");
}

/// `zilt/fs` read 的 `result.data_b64` 解码回原始字节（调用方释放）。
pub fn decodeReadData(alloc: std.mem.Allocator, result_json: []const u8) ![]u8 {
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, result_json, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.BadReply;
    const dv = parsed.value.object.get("data_b64") orelse return error.BadReply;
    if (dv != .string) return error.BadReply;
    return base64Decode(alloc, dv.string);
}

/// 提取对象字段的原始 JSON 文本（如 settings get 的 `"value"`；返回借用自新分配的切片，调用方释放）。
pub fn extractFieldJson(alloc: std.mem.Allocator, result_json: []const u8, key: []const u8) ![]u8 {
    var parsed = try std.json.parseFromSlice(std.json.Value, alloc, result_json, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.BadReply;
    const v = parsed.value.object.get(key) orelse return error.BadReply;
    return std.json.Stringify.valueAlloc(alloc, v, .{});
}

pub const Reply = union(enum) {
    ok: []u8,
    err: []u8,

    pub fn deinit(self: *Reply, alloc: std.mem.Allocator) void {
        switch (self.*) {
            .ok => |s| alloc.free(s),
            .err => |s| alloc.free(s),
        }
        self.* = undefined;
    }
};

pub const ProxyError = error{ HostRejected, HostUnavailable, OutOfMemory };

/// 阻塞式反向 RPC 调用（在工具回调里向宿主发请求并同步等待匹配 id 的回包）。
/// 跳过其它 id 的回包与非响应行（宿主在请求期间可能夹带通知）。
pub fn callReverse(
    alloc: std.mem.Allocator,
    rd: *std.Io.Reader,
    wr: *std.Io.Writer,
    next_id: *i64,
    method: []const u8,
    params_json: []const u8,
) !Reply {
    const id = next_id.*;
    next_id.* += 1;
    const line = try protocol.encodeRequest(alloc, id, method, params_json);
    defer alloc.free(line);
    wr.writeAll(line) catch return error.HostUnavailable;
    wr.writeAll("\n") catch return error.HostUnavailable;
    wr.flush() catch return error.HostUnavailable;

    while (true) {
        const maybe = rd.takeDelimiter('\n') catch return error.HostUnavailable;
        const raw = maybe orelse return error.HostUnavailable;
        if (raw.len > protocol.max_line_bytes) continue;
        const trimmed = std.mem.trim(u8, raw, " \t\r\n");
        if (trimmed.len == 0) continue;
        const parsed = std.json.parseFromSlice(std.json.Value, alloc, trimmed, .{}) catch continue;
        defer parsed.deinit();
        if (parsed.value != .object) continue;
        const obj = parsed.value.object;
        const id_v = obj.get("id") orelse continue;
        const matches = switch (id_v) {
            .integer => |n| n == id,
            else => false,
        };
        if (!matches) continue;
        if (obj.get("error")) |ev| {
            if (ev == .object) {
                const mv = ev.object.get("message");
                if (mv != null and mv.? == .string) return .{ .err = try alloc.dupe(u8, mv.?.string) };
            }
            return .{ .err = try alloc.dupe(u8, "HostError") };
        }
        if (obj.get("result")) |rv| {
            return .{ .ok = try std.json.Stringify.valueAlloc(alloc, rv, .{}) };
        }
        return .{ .err = try alloc.dupe(u8, "HostError") };
    }
}

test "proxy: 参数 JSON 形状与宿主契约一致" {
    const a = std.testing.allocator;
    const r = try fsReadParams(a, "appData", "notes/a.txt", 4, 16);
    defer a.free(r);
    try std.testing.expectEqualStrings("{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"notes/a.txt\",\"offset\":4,\"len\":16}", r);

    const w = try fsWriteParams(a, "appData", "b.bin", "hello", true);
    defer a.free(w);
    try std.testing.expectEqualStrings("{\"op\":\"write\",\"scope\":\"appData\",\"path\":\"b.bin\",\"data_b64\":\"aGVsbG8=\",\"append\":true}", w);

    const hp = try httpParams(a, .{ .method = "POST", .url = "https://api.x/v1", .headers = &.{.{ .name = "X-K", .value = "v" }}, .body = "hi", .timeout_ms = 5000 });
    defer a.free(hp);
    var parsed = try std.json.parseFromSlice(std.json.Value, a, hp, .{});
    defer parsed.deinit();
    const o = parsed.value.object;
    try std.testing.expectEqualStrings("POST", o.get("method").?.string);
    try std.testing.expectEqualStrings("aGk=", o.get("body_b64").?.string);
    try std.testing.expectEqual(@as(i64, 5000), o.get("timeout_ms").?.integer);

    const sg = try settingsGetParams(a, "theme");
    defer a.free(sg);
    try std.testing.expectEqualStrings("{\"action\":\"get\",\"key\":\"theme\"}", sg);
    const ss = try settingsSetParams(a, "theme", "\"dark\"");
    defer a.free(ss);
    try std.testing.expectEqualStrings("{\"action\":\"set\",\"key\":\"theme\",\"value\":\"dark\"}", ss);
}

test "proxy: read 解码 / written / status / value 字段解析" {
    const a = std.testing.allocator;
    const raw = try decodeReadData(a, "{\"data_b64\":\"aGVsbG8=\",\"len\":5}");
    defer a.free(raw);
    try std.testing.expectEqualStrings("hello", raw);
    try std.testing.expectEqual(@as(u64, 3), try parseWritten("{\"written\":3}"));
    try std.testing.expectEqual(@as(i64, 200), try parseHttpStatus("{\"status\":200,\"body_b64\":\"\",\"len\":0}"));
    const v = try extractFieldJson(a, "{\"value\":{\"dark\":true}}", "value");
    defer a.free(v);
    try std.testing.expectEqualStrings("{\"dark\":true}", v);
    try std.testing.expectError(error.BadReply, parseWritten("{}"));
}
