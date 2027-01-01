//! `s3` 官方插件核心：AWS Signature V4 签名、S3 URL/查询规范化与 ListObjects XML 提取（纯 std）。
const std = @import("std");

pub const Error = error{ InvalidArgs, InvalidUrl, OutOfMemory };

pub const empty_sha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

pub const Header = struct {
    name: []const u8,
    value: []const u8,
};

pub const SignInput = struct {
    method: []const u8 = "GET",
    url: []const u8,
    region: []const u8,
    service: []const u8 = "s3",
    access_key: []const u8,
    secret_key: []const u8,
    session_token: ?[]const u8 = null,
    amz_date: []const u8,
    payload_hash: []const u8 = empty_sha256,
    extra_headers: []const Header = &.{},
};

pub const SignOutput = struct {
    authorization: []u8,
    signature: []u8,
    signed_headers: []u8,
    canonical_request: []u8,
    string_to_sign: []u8,
    host: []u8,
    amz_date: []u8,
    payload_hash: []u8,
    headers: []Header,
};

const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const Sha256 = std.crypto.hash.sha2.Sha256;

const ParsedUrl = struct {
    host: []const u8,
    path: []const u8,
    query: []const u8,
};

fn parseUrl(url: []const u8) Error!ParsedUrl {
    if (url.len < 9 or url.len > 2048) return error.InvalidUrl;
    for (url) |c| if (c <= 0x20 or c == 0x7f) return error.InvalidUrl;
    if (!std.ascii.eqlIgnoreCase(url[0..8], "https://")) return error.InvalidUrl;
    var rest = url[8..];
    const hash = std.mem.indexOfScalar(u8, rest, '#') orelse rest.len;
    rest = rest[0..hash];
    var authority_end = rest.len;
    for (rest, 0..) |c, i| {
        if (c == '/' or c == '?') {
            authority_end = i;
            break;
        }
    }
    const host = rest[0..authority_end];
    if (host.len == 0 or host.len > 255) return error.InvalidUrl;
    if (std.mem.indexOfScalar(u8, host, '@') != null) return error.InvalidUrl;
    var path_and_query = rest[authority_end..];
    var query: []const u8 = "";
    if (std.mem.indexOfScalar(u8, path_and_query, '?')) |qidx| {
        query = path_and_query[qidx + 1 ..];
        path_and_query = path_and_query[0..qidx];
    }
    const path = if (path_and_query.len == 0) "/" else path_and_query;
    if (path[0] != '/') return error.InvalidUrl;
    return .{ .host = host, .path = path, .query = query };
}

fn isUnreserved(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~';
}

fn isHex(c: u8) bool {
    return std.ascii.isHex(c);
}

fn hexUpper(c: u8) u8 {
    return std.ascii.toUpper(c);
}

/// AWS URI 编码：保留合法的 `%XX` 转义（并统一大写），其余按 RFC 3986 unreserved 编码。
pub fn uriEncode(alloc: std.mem.Allocator, text: []const u8, encode_slash: bool) Error![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    const hex_digits = "0123456789ABCDEF";
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        if (c == '%' and i + 2 < text.len and isHex(text[i + 1]) and isHex(text[i + 2])) {
            try out.append(alloc, '%');
            try out.append(alloc, hexUpper(text[i + 1]));
            try out.append(alloc, hexUpper(text[i + 2]));
            i += 3;
            continue;
        }
        if (isUnreserved(c) or (c == '/' and !encode_slash)) {
            try out.append(alloc, c);
        } else {
            try out.append(alloc, '%');
            try out.append(alloc, hex_digits[c >> 4]);
            try out.append(alloc, hex_digits[c & 0x0f]);
        }
        i += 1;
    }
    return out.toOwnedSlice(alloc);
}

fn normalizeHeaderValue(alloc: std.mem.Allocator, value_in: []const u8) Error![]u8 {
    const trimmed = std.mem.trim(u8, value_in, " \t");
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    var last_space = false;
    for (trimmed) |c| {
        if (c == ' ' or c == '\t') {
            if (!last_space) try out.append(alloc, ' ');
            last_space = true;
        } else {
            try out.append(alloc, c);
            last_space = false;
        }
    }
    return out.toOwnedSlice(alloc);
}

fn lowerTrimDup(alloc: std.mem.Allocator, text: []const u8) Error![]u8 {
    const t = std.mem.trim(u8, text, " \t");
    const out = alloc.alloc(u8, t.len) catch return error.OutOfMemory;
    for (t, 0..) |c, i| out[i] = std.ascii.toLower(c);
    return out;
}

const CanonHeader = struct { name: []u8, value: []u8 };

fn canonHeaderLessThan(_: void, a: CanonHeader, b: CanonHeader) bool {
    return std.mem.order(u8, a.name, b.name) == .lt;
}

const QueryPair = struct { name: []u8, value: []u8 };

fn queryLessThan(_: void, a: QueryPair, b: QueryPair) bool {
    const n = std.mem.order(u8, a.name, b.name);
    if (n != .eq) return n == .lt;
    return std.mem.order(u8, a.value, b.value) == .lt;
}

fn canonicalQuery(alloc: std.mem.Allocator, query: []const u8) Error![]u8 {
    if (query.len == 0) return alloc.dupe(u8, "") catch error.OutOfMemory;
    var pairs: std.ArrayListUnmanaged(QueryPair) = .empty;
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |part| {
        if (part.len == 0) continue;
        var name_raw = part;
        var val_raw: []const u8 = "";
        if (std.mem.indexOfScalar(u8, part, '=')) |eq| {
            name_raw = part[0..eq];
            val_raw = part[eq + 1 ..];
        }
        const en = try uriEncode(alloc, name_raw, true);
        const ev = try uriEncode(alloc, val_raw, true);
        try pairs.append(alloc, .{ .name = en, .value = ev });
    }
    std.mem.sort(QueryPair, pairs.items, {}, queryLessThan);
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    for (pairs.items, 0..) |p, i| {
        if (i != 0) try out.append(alloc, '&');
        try out.appendSlice(alloc, p.name);
        try out.append(alloc, '=');
        try out.appendSlice(alloc, p.value);
    }
    return out.toOwnedSlice(alloc);
}

fn sha256Hex(alloc: std.mem.Allocator, data: []const u8) Error![]u8 {
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(data, &digest, .{});
    const hex = "0123456789abcdef";
    const out = alloc.alloc(u8, digest.len * 2) catch return error.OutOfMemory;
    for (digest, 0..) |b, i| {
        out[i * 2] = hex[b >> 4];
        out[i * 2 + 1] = hex[b & 0x0f];
    }
    return out;
}

pub fn sha256HexOf(alloc: std.mem.Allocator, data: []const u8) Error![]u8 {
    return sha256Hex(alloc, data);
}

fn hmacSha256(key: []const u8, data: []const u8) [HmacSha256.mac_length]u8 {
    var h = HmacSha256.init(key);
    h.update(data);
    var out: [HmacSha256.mac_length]u8 = undefined;
    h.final(&out);
    return out;
}

fn hexEncode(alloc: std.mem.Allocator, bytes: []const u8) Error![]u8 {
    const hex = "0123456789abcdef";
    const out = alloc.alloc(u8, bytes.len * 2) catch return error.OutOfMemory;
    for (bytes, 0..) |b, i| {
        out[i * 2] = hex[b >> 4];
        out[i * 2 + 1] = hex[b & 0x0f];
    }
    return out;
}

fn formatAmzDateBuf(buf: []u8, unix_secs: i64) []const u8 {
    const secs: u64 = if (unix_secs < 0) 0 else @intCast(unix_secs);
    const es: std.time.epoch.EpochSeconds = .{ .secs = secs };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    return std.fmt.bufPrint(buf, "{d:0>4}{d:0>2}{d:0>2}T{d:0>2}{d:0>2}{d:0>2}Z", .{
        yd.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
    }) catch "";
}

/// 把 Unix 秒格式化为 SigV4 所需的 `YYYYMMDDTHHMMSSZ`（UTC）。
pub fn formatAmzDate(alloc: std.mem.Allocator, unix_secs: i64) Error![]u8 {
    var buf: [32]u8 = undefined;
    const s = formatAmzDateBuf(&buf, unix_secs);
    return alloc.dupe(u8, s) catch error.OutOfMemory;
}

pub fn sign(alloc: std.mem.Allocator, input: SignInput) Error!SignOutput {
    if (input.access_key.len == 0 or input.secret_key.len == 0 or input.region.len == 0 or input.amz_date.len != 16) return error.InvalidArgs;
    if (input.method.len == 0 or input.method.len > 16) return error.InvalidArgs;
    if (input.payload_hash.len == 0 or input.payload_hash.len > 128) return error.InvalidArgs;
    const parsed = try parseUrl(input.url);

    // 规范 URI / 查询
    const canon_uri = try uriEncode(alloc, parsed.path, false);
    const canon_query = try canonicalQuery(alloc, parsed.query);

    // 收集并排序规范头（小写名 + 折叠空白值）
    var headers: std.ArrayListUnmanaged(CanonHeader) = .empty;
    try headers.append(alloc, .{ .name = try alloc.dupe(u8, "host"), .value = try alloc.dupe(u8, parsed.host) });
    try headers.append(alloc, .{ .name = try alloc.dupe(u8, "x-amz-content-sha256"), .value = try alloc.dupe(u8, input.payload_hash) });
    try headers.append(alloc, .{ .name = try alloc.dupe(u8, "x-amz-date"), .value = try alloc.dupe(u8, input.amz_date) });
    if (input.session_token) |tok| {
        if (tok.len > 0) try headers.append(alloc, .{ .name = try alloc.dupe(u8, "x-amz-security-token"), .value = try alloc.dupe(u8, tok) });
    }
    for (input.extra_headers) |h| {
        if (h.name.len == 0) return error.InvalidArgs;
        const name = try lowerTrimDup(alloc, h.name);
        const value = try normalizeHeaderValue(alloc, h.value);
        for (headers.items) |existing| {
            if (std.mem.eql(u8, existing.name, name)) return error.InvalidArgs;
        }
        try headers.append(alloc, .{ .name = name, .value = value });
    }
    std.mem.sort(CanonHeader, headers.items, {}, canonHeaderLessThan);

    var canon_headers_buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer canon_headers_buf.deinit(alloc);
    var signed_buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer signed_buf.deinit(alloc);
    for (headers.items, 0..) |h, i| {
        try canon_headers_buf.appendSlice(alloc, h.name);
        try canon_headers_buf.append(alloc, ':');
        try canon_headers_buf.appendSlice(alloc, h.value);
        try canon_headers_buf.append(alloc, '\n');
        if (i != 0) try signed_buf.append(alloc, ';');
        try signed_buf.appendSlice(alloc, h.name);
    }
    const signed_headers = try signed_buf.toOwnedSlice(alloc);
    const canon_headers = try canon_headers_buf.toOwnedSlice(alloc);

    const canonical_request = std.fmt.allocPrint(alloc, "{s}\n{s}\n{s}\n{s}\n{s}\n{s}", .{
        input.method, canon_uri, canon_query, canon_headers, signed_headers, input.payload_hash,
    }) catch return error.OutOfMemory;

    const date = input.amz_date[0..8];
    const scope = std.fmt.allocPrint(alloc, "{s}/{s}/{s}/aws4_request", .{ date, input.region, input.service }) catch return error.OutOfMemory;
    const req_hash = try sha256Hex(alloc, canonical_request);
    const string_to_sign = std.fmt.allocPrint(alloc, "AWS4-HMAC-SHA256\n{s}\n{s}\n{s}", .{ input.amz_date, scope, req_hash }) catch return error.OutOfMemory;

    const k_secret = std.fmt.allocPrint(alloc, "AWS4{s}", .{input.secret_key}) catch return error.OutOfMemory;
    const k_date = hmacSha256(k_secret, date);
    const k_region = hmacSha256(&k_date, input.region);
    const k_service = hmacSha256(&k_region, input.service);
    const k_signing = hmacSha256(&k_service, "aws4_request");
    const sig = hmacSha256(&k_signing, string_to_sign);
    const signature = try hexEncode(alloc, &sig);

    const authorization = std.fmt.allocPrint(alloc, "AWS4-HMAC-SHA256 Credential={s}/{s}, SignedHeaders={s}, Signature={s}", .{
        input.access_key, scope, signed_headers, signature,
    }) catch return error.OutOfMemory;

    const out_headers = alloc.alloc(Header, headers.items.len) catch return error.OutOfMemory;
    for (headers.items, 0..) |h, i| out_headers[i] = .{ .name = h.name, .value = h.value };

    return .{
        .authorization = authorization,
        .signature = signature,
        .signed_headers = signed_headers,
        .canonical_request = canonical_request,
        .string_to_sign = string_to_sign,
        .host = try alloc.dupe(u8, parsed.host),
        .amz_date = try alloc.dupe(u8, input.amz_date),
        .payload_hash = try alloc.dupe(u8, input.payload_hash),
        .headers = out_headers,
    };
}

/// 从 XML 中提取所有 `<tag>...</tag>` 文本（简单非命名空间扫描，只用于 ListObjectsV2 响应）。
pub fn extractXmlTags(alloc: std.mem.Allocator, xml: []const u8, tag: []const u8) Error![]const []const u8 {
    var out: std.ArrayListUnmanaged([]const u8) = .empty;
    const open = std.fmt.allocPrint(alloc, "<{s}>", .{tag}) catch return error.OutOfMemory;
    defer alloc.free(open);
    const close = std.fmt.allocPrint(alloc, "</{s}>", .{tag}) catch return error.OutOfMemory;
    defer alloc.free(close);
    var pos: usize = 0;
    var count: usize = 0;
    while (std.mem.indexOfPos(u8, xml, pos, open)) |start| {
        const val_start = start + open.len;
        const end = std.mem.indexOfPos(u8, xml, val_start, close) orelse break;
        if (val_end_ok(end, val_start)) {
            try out.append(alloc, xml[val_start..end]);
            count += 1;
            if (count >= 1000) break;
        }
        pos = end + close.len;
    }
    return out.toOwnedSlice(alloc);
}

fn val_end_ok(end: usize, start: usize) bool {
    return end >= start;
}

pub fn firstXmlTag(xml: []const u8, tag: []const u8) ?[]const u8 {
    var open_buf: [128]u8 = undefined;
    var close_buf: [128]u8 = undefined;
    if (tag.len + 2 > open_buf.len) return null;
    const open = std.fmt.bufPrint(&open_buf, "<{s}>", .{tag}) catch return null;
    const close = std.fmt.bufPrint(&close_buf, "</{s}>", .{tag}) catch return null;
    const start = std.mem.indexOf(u8, xml, open) orelse return null;
    const val_start = start + open.len;
    const end = std.mem.indexOfPos(u8, xml, val_start, close) orelse return null;
    return xml[val_start..end];
}

const testing = std.testing;

test "s3 core: AWS SigV4 官方测试向量（GET Object + Range）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const res = try sign(a, .{
        .method = "GET",
        .url = "https://examplebucket.s3.amazonaws.com/test.txt",
        .region = "us-east-1",
        .service = "s3",
        .access_key = "AKIAIOSFODNN7EXAMPLE",
        .secret_key = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
        .amz_date = "20130524T000000Z",
        .extra_headers = &.{.{ .name = "Range", .value = "bytes=0-9" }},
    });
    try testing.expectEqualStrings("f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41", res.signature);
    try testing.expectEqualStrings(
        "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41",
        res.authorization,
    );
}

test "s3 core: canonical query 排序/编码与 URL 拒绝" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const q = try canonicalQuery(a, "prefix=a/b&list-type=2&marker=x%20y");
    try testing.expectEqualStrings("list-type=2&marker=x%20y&prefix=a%2Fb", q);
    const enc = try uriEncode(a, "a/b c", true);
    try testing.expectEqualStrings("a%2Fb%20c", enc);
    try testing.expectError(error.InvalidUrl, sign(a, .{
        .url = "http://bucket.example.com/x",
        .region = "us-east-1",
        .access_key = "a",
        .secret_key = "b",
        .amz_date = "20260101T000000Z",
    }));
}

test "s3 core: XML 标签提取与日期格式化" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const xml = "<ListBucketResult><IsTruncated>false</IsTruncated><Contents><Key>a.txt</Key></Contents><Contents><Key>b/c.txt</Key></Contents></ListBucketResult>";
    const keys = try extractXmlTags(a, xml, "Key");
    try testing.expectEqual(@as(usize, 2), keys.len);
    try testing.expectEqualStrings("a.txt", keys[0]);
    try testing.expectEqualStrings("b/c.txt", keys[1]);
    try testing.expectEqualStrings("false", firstXmlTag(xml, "IsTruncated").?);
    const d = try formatAmzDate(a, 1767225600);
    try testing.expectEqualStrings("20260101T000000Z", d);
}
