//! HTTP 共享层（平台无关部分）——v0.10.5。
//!
//! 三端传输实现不同（Windows WinHTTP / Linux libsoup3 / macOS `std.http.Client` /
//! Android JNI+OkHttp / iOS NSURLSession），但**请求构造与事件载荷必须同形**，
//! 否则前端 `window.zilt.http.*` 会按平台分叉。本模块只放纯逻辑部分：
//!
//!   - 请求头解析（`"A: 1\r\nB: 2"` 单串 → name/value 对）
//!   - body / multipart 构建（复用 `net.zig`；base64 分片先解码）
//!   - 事件载荷：`httpResponse` / `httpChunk` / `httpUploadProgress`
//!     （与 Linux / Windows 逐字段同形，见各自 `emitHttp*`）
//!   - 明文 http 判定（移动端 `CleartextNotAllowed` 的前置）
//!
//! 刻意**不含**传输、TLS、代理——那些是平台语义，混进来会迫使移动端走桌面信任链。
const std = @import("std");
const net = @import("net");
/// 最小 multipart 分片契约（字段与桌面 `MultiPart` 对齐）。
pub const MultiPart = struct {
    name: []const u8,
    data: []const u8 = "",
    filename: ?[]const u8 = null,
    content_type: ?[]const u8 = null,
    encoding: []const u8 = "text",
};

/// 独立包默认请求结构（`buildBody` 接受任何含 `multipart` / `body` 字段的类型）。
pub const HttpRequest = struct {
    id: i64 = 0,
    url: []const u8 = "",
    method: []const u8 = "GET",
    headers: []const u8 = "",
    body: []const u8 = "",
    multipart: ?[]const MultiPart = null,
};

// ---------------------------------------------------------------------------
// 请求头
// ---------------------------------------------------------------------------

pub const Header = struct {
    name: []const u8,
    value: []const u8,
};

/// 解析 `"A: 1\r\nB: 2"`（分隔符 `\r\n` 或 `\n` 均可）。
/// 空行与无冒号行跳过（与 Linux / Windows 的宽容行为一致）；name/value 去首尾空白。
/// 返回的切片指向 `raw`，调用方保证其生命周期。
pub fn parseHeaders(alloc: std.mem.Allocator, raw: []const u8) ![]Header {
    var out: std.ArrayListUnmanaged(Header) = .empty;
    errdefer out.deinit(alloc);
    var it = std.mem.splitAny(u8, raw, "\r\n");
    while (it.next()) |line_raw| {
        const line = std.mem.trim(u8, line_raw, " \t");
        if (line.len == 0) continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const name = std.mem.trim(u8, line[0..colon], " \t");
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (name.len == 0) continue;
        try out.append(alloc, .{ .name = name, .value = value });
    }
    return out.toOwnedSlice(alloc);
}

/// 大小写不敏感取头值。
pub fn headerValue(headers: []const Header, name: []const u8) ?[]const u8 {
    for (headers) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, name)) return h.value;
    }
    return null;
}

// ---------------------------------------------------------------------------
// body / multipart
// ---------------------------------------------------------------------------

pub const Body = struct {
    data: []const u8,
    /// multipart 时非 null：调用方**必须**用它覆盖请求头里的 Content-Type
    /// （与 Linux / Windows「multipart 覆盖 body 并自动设置 Content-Type」同语义）。
    content_type: ?[]const u8 = null,
    _mp: ?net.Multipart = null,
    _decoded: [][]u8 = &.{},

    pub fn deinit(self: *Body, alloc: std.mem.Allocator) void {
        if (self._mp) |*m| m.deinit(alloc);
        for (self._decoded) |d| alloc.free(d);
        if (self._decoded.len > 0) alloc.free(self._decoded);
        self.* = undefined;
    }
};

/// 构造请求体：`req.multipart` 非空时覆盖 `req.body`（base64 分片先解码），
/// 否则原样返回 `req.body`（借用，不拷贝）。
pub fn buildBody(alloc: std.mem.Allocator, req: anytype) !Body {
    const parts = req.multipart orelse return .{ .data = req.body };

    var decoded = try alloc.alloc([]u8, parts.len);
    var decoded_n: usize = 0;
    errdefer {
        for (decoded[0..decoded_n]) |d| alloc.free(d);
        alloc.free(decoded);
    }
    var conv = try alloc.alloc(net.Part, parts.len);
    defer alloc.free(conv);
    for (parts, 0..) |mp, i| {
        var data = mp.data;
        if (std.ascii.eqlIgnoreCase(mp.encoding, "base64")) {
            // 解码失败 → 保留原文（与 Linux 一致：不因单个分片编码错误整体失败）
            if (net.base64DecodeAlloc(alloc, mp.data)) |dec| {
                decoded[decoded_n] = dec;
                decoded_n += 1;
                data = dec;
            } else |_| {}
        }
        conv[i] = .{ .name = mp.name, .data = data, .filename = mp.filename, .content_type = mp.content_type };
    }

    var boundary_buf: [32]u8 = undefined;
    const boundary = net.randomBoundary(&boundary_buf);
    var mp = try net.buildMultipart(alloc, boundary, conv);
    errdefer mp.deinit(alloc);

    // decoded 数组整体交给 Body（长度按实际解码数收缩，deinit 按 _decoded 释放）。
    // 注意：收缩时只释放外层数组，元素所有权转移给 shrunk（否则 deinit 会二次释放）。
    const owned_decoded = if (decoded_n == parts.len)
        decoded
    else blk: {
        const shrunk = try alloc.alloc([]u8, decoded_n);
        @memcpy(shrunk, decoded[0..decoded_n]);
        alloc.free(decoded);
        break :blk shrunk;
    };

    return .{
        .data = mp.body,
        .content_type = mp.content_type,
        ._mp = mp,
        ._decoded = owned_decoded,
    };
}

// ---------------------------------------------------------------------------
// 事件载荷（与 Linux / Windows 的 emitHttp* 逐字段同形）
// ---------------------------------------------------------------------------

/// `httpResponse`：`{"id":N,"status":N,"body":"…","err":null|"…"}`
pub fn responsePayload(
    alloc: std.mem.Allocator,
    id: i64,
    status: u16,
    body: []const u8,
    err: ?[]const u8,
) ![]u8 {
    const body_json = try std.json.Stringify.valueAlloc(alloc, body, .{});
    defer alloc.free(body_json);
    const err_json = if (err) |e|
        try std.json.Stringify.valueAlloc(alloc, e, .{})
    else
        try alloc.dupe(u8, "null");
    defer alloc.free(err_json);
    return std.fmt.allocPrint(
        alloc,
        "{{\"id\":{d},\"status\":{d},\"body\":{s},\"err\":{s}}}",
        .{ id, status, body_json, err_json },
    );
}

/// `httpChunk`：`{"id":N,"seq":N,"data":"<base64>"}`
pub fn chunkPayload(alloc: std.mem.Allocator, id: i64, seq: u64, data: []const u8) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    const encoded = try alloc.alloc(u8, encoder.calcSize(data.len));
    defer alloc.free(encoded);
    _ = encoder.encode(encoded, data);
    return std.fmt.allocPrint(
        alloc,
        "{{\"id\":{d},\"seq\":{d},\"data\":\"{s}\"}}",
        .{ id, seq, encoded },
    );
}

/// `httpUploadProgress`：`{"id":N,"written":N,"total":N}`
pub fn progressPayload(alloc: std.mem.Allocator, id: i64, written: u64, total: u64) ![]u8 {
    return std.fmt.allocPrint(
        alloc,
        "{{\"id\":{d},\"written\":{d},\"total\":{d}}}",
        .{ id, written, total },
    );
}

// ---------------------------------------------------------------------------
// 明文 http 判定（移动端）
// ---------------------------------------------------------------------------

/// URL 是否明文（scheme 为 `http`，大小写不敏感）。
/// 移动端平台默认禁明文（iOS ATS / Android network_security_config），
/// 需要可诊断的 `CleartextNotAllowed` 而不是平台层模糊失败。
pub fn isCleartext(url: []const u8) bool {
    const sep = std.mem.indexOf(u8, url, "://") orelse return false;
    return std.ascii.eqlIgnoreCase(url[0..sep], "http");
}

/// 取 URL 的 host（用于 Android `NetworkSecurityPolicy.isCleartextTrafficPermitted(host)`
/// 这类按域名的平台预检）。解析失败返回 null。
pub fn hostOf(url: []const u8) ?[]const u8 {
    const parsed = net.parseUrl(url) catch return null;
    return parsed.host;
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "http_shared: parseHeaders 解析 / 跳坏行 / trim" {
    const hs = try parseHeaders(testing.allocator, "A: 1\r\nBadLine\r\n  B :2  \r\n\r\nC: 3");
    defer testing.allocator.free(hs);
    try testing.expectEqual(@as(usize, 3), hs.len);
    try testing.expectEqualStrings("A", hs[0].name);
    try testing.expectEqualStrings("1", hs[0].value);
    try testing.expectEqualStrings("B", hs[1].name);
    try testing.expectEqualStrings("2", hs[1].value);
    try testing.expectEqualStrings("C", hs[2].name);
    try testing.expectEqualStrings("3", hs[2].value);
}

test "http_shared: parseHeaders 空串 → 空数组" {
    const hs = try parseHeaders(testing.allocator, "");
    defer testing.allocator.free(hs);
    try testing.expectEqual(@as(usize, 0), hs.len);
}

test "http_shared: headerValue 大小写不敏感" {
    const hs = try parseHeaders(testing.allocator, "Content-Type: application/json");
    defer testing.allocator.free(hs);
    try testing.expectEqualStrings("application/json", headerValue(hs, "content-type").?);
    try testing.expect(headerValue(hs, "accept") == null);
}

test "http_shared: buildBody 无 multipart → 借用 req.body" {
    const req: HttpRequest = .{ .id = 1, .url = "https://x", .body = "hello" };
    var body = try buildBody(testing.allocator, req);
    defer body.deinit(testing.allocator);
    try testing.expectEqualStrings("hello", body.data);
    try testing.expect(body.content_type == null);
}

test "http_shared: buildBody multipart 覆盖 body + base64 分片解码" {
    const req: HttpRequest = .{
        .id = 2,
        .url = "https://x",
        .body = "IGNORED",
        .multipart = &.{
            .{ .name = "text", .data = "plain" },
            .{ .name = "bin", .data = "aGVsbG8=", .encoding = "base64", .filename = "a.bin" },
        },
    };
    var body = try buildBody(testing.allocator, req);
    defer body.deinit(testing.allocator);
    // body 被 multipart 覆盖
    try testing.expect(std.mem.indexOf(u8, body.data, "IGNORED") == null);
    try testing.expect(std.mem.indexOf(u8, body.data, "plain") != null);
    // base64 分片已解码为原文
    try testing.expect(std.mem.indexOf(u8, body.data, "hello") != null);
    try testing.expect(std.mem.indexOf(u8, body.data, "aGVsbG8=") == null);
    try testing.expect(body.content_type != null);
    try testing.expect(std.mem.startsWith(u8, body.content_type.?, "multipart/form-data; boundary="));
}

test "http_shared: responsePayload 形状与 Linux/Windows 同形" {
    const p = try responsePayload(testing.allocator, 7, 200, "ok\"x", null);
    defer testing.allocator.free(p);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, p, .{});
    defer parsed.deinit();
    const o = parsed.value.object;
    try testing.expectEqual(@as(i64, 7), o.get("id").?.integer);
    try testing.expectEqual(@as(i64, 200), o.get("status").?.integer);
    try testing.expectEqualStrings("ok\"x", o.get("body").?.string);
    try testing.expect(o.get("err").? == .null);
}

test "http_shared: responsePayload 带 err" {
    const p = try responsePayload(testing.allocator, 1, 0, "", "Timeout");
    defer testing.allocator.free(p);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, p, .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("Timeout", parsed.value.object.get("err").?.string);
}

test "http_shared: chunkPayload base64 可解回原文" {
    const p = try chunkPayload(testing.allocator, 3, 9, "binary\x00data");
    defer testing.allocator.free(p);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, p, .{});
    defer parsed.deinit();
    const o = parsed.value.object;
    try testing.expectEqual(@as(i64, 3), o.get("id").?.integer);
    try testing.expectEqual(@as(i64, 9), o.get("seq").?.integer);
    const dec = try net.base64DecodeAlloc(testing.allocator, o.get("data").?.string);
    defer testing.allocator.free(dec);
    try testing.expectEqualStrings("binary\x00data", dec);
}

test "http_shared: progressPayload 形状" {
    const p = try progressPayload(testing.allocator, 4, 128, 1024);
    defer testing.allocator.free(p);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, p, .{});
    defer parsed.deinit();
    const o = parsed.value.object;
    try testing.expectEqual(@as(i64, 128), o.get("written").?.integer);
    try testing.expectEqual(@as(i64, 1024), o.get("total").?.integer);
}

test "http_shared: isCleartext / hostOf" {
    try testing.expect(isCleartext("http://example.com/a"));
    try testing.expect(isCleartext("HTTP://EXAMPLE.COM"));
    try testing.expect(!isCleartext("https://example.com"));
    try testing.expect(!isCleartext("not-a-url"));

    try testing.expectEqualStrings("example.com", hostOf("https://example.com/a?b=1").?);
    try testing.expectEqualStrings("127.0.0.1", hostOf("http://127.0.0.1:8080/x").?);
    try testing.expect(hostOf("garbage") == null);
}
