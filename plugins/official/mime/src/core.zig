//! `mime` 官方插件核心：按魔数 / 扩展名识别 MIME 类型与 Content-Type 解析（纯 std）。
const std = @import("std");

pub const Detection = struct {
    mime: []const u8,
    ext: []const u8,
    source: []const u8,
};

const ExtMime = struct { ext: []const u8, mime: []const u8 };

const table = [_]ExtMime{
    .{ .ext = "txt", .mime = "text/plain" },
    .{ .ext = "log", .mime = "text/plain" },
    .{ .ext = "ini", .mime = "text/plain" },
    .{ .ext = "md", .mime = "text/markdown" },
    .{ .ext = "markdown", .mime = "text/markdown" },
    .{ .ext = "html", .mime = "text/html" },
    .{ .ext = "htm", .mime = "text/html" },
    .{ .ext = "css", .mime = "text/css" },
    .{ .ext = "js", .mime = "text/javascript" },
    .{ .ext = "mjs", .mime = "text/javascript" },
    .{ .ext = "json", .mime = "application/json" },
    .{ .ext = "xml", .mime = "application/xml" },
    .{ .ext = "csv", .mime = "text/csv" },
    .{ .ext = "tsv", .mime = "text/tab-separated-values" },
    .{ .ext = "yaml", .mime = "application/yaml" },
    .{ .ext = "yml", .mime = "application/yaml" },
    .{ .ext = "toml", .mime = "application/toml" },
    .{ .ext = "pdf", .mime = "application/pdf" },
    .{ .ext = "zip", .mime = "application/zip" },
    .{ .ext = "gz", .mime = "application/gzip" },
    .{ .ext = "tar", .mime = "application/x-tar" },
    .{ .ext = "zst", .mime = "application/zstd" },
    .{ .ext = "png", .mime = "image/png" },
    .{ .ext = "jpg", .mime = "image/jpeg" },
    .{ .ext = "jpeg", .mime = "image/jpeg" },
    .{ .ext = "gif", .mime = "image/gif" },
    .{ .ext = "webp", .mime = "image/webp" },
    .{ .ext = "svg", .mime = "image/svg+xml" },
    .{ .ext = "ico", .mime = "image/x-icon" },
    .{ .ext = "bmp", .mime = "image/bmp" },
    .{ .ext = "mp3", .mime = "audio/mpeg" },
    .{ .ext = "wav", .mime = "audio/wav" },
    .{ .ext = "ogg", .mime = "audio/ogg" },
    .{ .ext = "mp4", .mime = "video/mp4" },
    .{ .ext = "webm", .mime = "video/webm" },
    .{ .ext = "wasm", .mime = "application/wasm" },
    .{ .ext = "exe", .mime = "application/vnd.microsoft.portable-executable" },
    .{ .ext = "bin", .mime = "application/octet-stream" },
};

fn startsWith(b: []const u8, prefix: []const u8) bool {
    return b.len >= prefix.len and std.mem.eql(u8, b[0..prefix.len], prefix);
}

pub fn extensionOfName(name: []const u8) ?[]const u8 {
    var i = name.len;
    while (i > 0) {
        i -= 1;
        if (name[i] == '/' or name[i] == '\\') return null;
        if (name[i] == '.') {
            if (i + 1 >= name.len) return null;
            return name[i + 1 ..];
        }
    }
    return null;
}

pub fn mimeForExt(ext: []const u8) ?[]const u8 {
    for (table) |e| {
        if (std.ascii.eqlIgnoreCase(e.ext, ext)) return e.mime;
    }
    return null;
}

fn canonicalExtForMime(mime: []const u8) []const u8 {
    for (table) |e| {
        if (std.mem.eql(u8, e.mime, mime)) {
            if (std.mem.eql(u8, e.ext, "jpeg")) return "jpg";
            return e.ext;
        }
    }
    return "bin";
}

fn isTexty(data: []const u8) bool {
    for (data) |c| {
        if (c == 0) return false;
        if (c < 0x09 or (c > 0x0d and c < 0x20)) return false;
    }
    return true;
}

fn sniffText(data: []const u8) []const u8 {
    var i: usize = 0;
    if (data.len >= 3 and startsWith(data, "\xef\xbb\xbf")) i = 3;
    while (i < data.len and (data[i] == ' ' or data[i] == '\t' or data[i] == '\r' or data[i] == '\n')) i += 1;
    const rest = data[i..];
    if (rest.len == 0) return "text/plain";
    if (rest[0] == '{' or rest[0] == '[') return "application/json";
    if (startsWith(rest, "<?xml")) return "application/xml";
    if (rest.len >= 5 and std.ascii.eqlIgnoreCase(rest[0..5], "<!doc")) return "text/html";
    if (rest.len >= 5 and std.ascii.eqlIgnoreCase(rest[0..5], "<html")) return "text/html";
    if (isTexty(rest)) return "text/plain";
    return "application/octet-stream";
}

fn magicMime(data: []const u8) ?[]const u8 {
    if (data.len == 0) return null;
    if (startsWith(data, "\x89PNG\r\n\x1a\n")) return "image/png";
    if (startsWith(data, "\xff\xd8\xff")) return "image/jpeg";
    if (startsWith(data, "GIF87a") or startsWith(data, "GIF89a")) return "image/gif";
    if (data.len >= 12 and startsWith(data, "RIFF") and std.mem.eql(u8, data[8..12], "WEBP")) return "image/webp";
    if (data.len >= 12 and startsWith(data, "RIFF") and std.mem.eql(u8, data[8..12], "WAVE")) return "audio/wav";
    if (startsWith(data, "%PDF-")) return "application/pdf";
    if (startsWith(data, "PK\x03\x04") or startsWith(data, "PK\x05\x06")) return "application/zip";
    if (startsWith(data, "\x1f\x8b")) return "application/gzip";
    if (startsWith(data, "OggS")) return "audio/ogg";
    if (startsWith(data, "\x28\xb5\x2f\xfd")) return "application/zstd";
    if (startsWith(data, "\x7fELF")) return "application/x-elf";
    if (startsWith(data, "ID3")) return "audio/mpeg";
    if (data.len >= 2 and data[0] == 0xff and (data[1] == 0xfb or data[1] == 0xf3 or data[1] == 0xf2)) return "audio/mpeg";
    if (startsWith(data, "BM") and data.len >= 14) return "image/bmp";
    return null;
}

pub fn detect(data: ?[]const u8, name: ?[]const u8) Detection {
    if (data) |d| {
        if (magicMime(d)) |m| return .{ .mime = m, .ext = canonicalExtForMime(m), .source = "magic" };
    }
    if (name) |n| {
        if (extensionOfName(n)) |ext| {
            if (mimeForExt(ext)) |m| {
                return .{ .mime = m, .ext = ext, .source = "extension" };
            }
        }
    }
    if (data) |d| {
        const m = sniffText(d);
        return .{ .mime = m, .ext = canonicalExtForMime(m), .source = "sniff" };
    }
    return .{ .mime = "application/octet-stream", .ext = "bin", .source = "fallback" };
}

pub const Param = struct { name: []const u8, value: []const u8 };
pub const ContentType = struct {
    mime: []const u8,
    params: [16]Param = undefined,
    param_count: usize = 0,
};

fn isTokenChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", c) != null;
}

fn validToken(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!isTokenChar(c)) return false;
    return true;
}

pub const ParseError = error{ InvalidContentType, OutOfMemory };

fn lowerDup(alloc: std.mem.Allocator, text: []const u8) ParseError![]u8 {
    const out = alloc.alloc(u8, text.len) catch return error.OutOfMemory;
    for (text, 0..) |c, i| out[i] = std.ascii.toLower(c);
    return out;
}

fn stripQuotes(s: []const u8) []const u8 {
    if (s.len >= 2 and s[0] == '"' and s[s.len - 1] == '"') return s[1 .. s.len - 1];
    return s;
}

/// 解析 `type/subtype; k=v; k2="v2"`（参数名小写、去引号、上限 16 个）。
pub fn parseContentType(alloc: std.mem.Allocator, header: []const u8) ParseError!ContentType {
    const text = std.mem.trim(u8, header, " \t\r\n");
    if (text.len == 0 or text.len > 1024) return error.InvalidContentType;
    const semi = std.mem.indexOfScalar(u8, text, ';') orelse text.len;
    const mime_raw = std.mem.trim(u8, text[0..semi], " \t");
    const slash = std.mem.indexOfScalar(u8, mime_raw, '/') orelse return error.InvalidContentType;
    if (std.mem.indexOfScalarPos(u8, mime_raw, slash + 1, '/') != null) return error.InvalidContentType;
    const typ = std.mem.trim(u8, mime_raw[0..slash], " \t");
    const sub = std.mem.trim(u8, mime_raw[slash + 1 ..], " \t");
    if (!validToken(typ) or !validToken(sub)) return error.InvalidContentType;
    const mime = try lowerDup(alloc, mime_raw);
    var out = ContentType{ .mime = mime };
    if (semi >= text.len) return out;

    var it = std.mem.splitScalar(u8, text[semi + 1 ..], ';');
    while (it.next()) |raw| {
        const item = std.mem.trim(u8, raw, " \t");
        if (item.len == 0) continue;
        if (out.param_count >= out.params.len) return error.InvalidContentType;
        const eq = std.mem.indexOfScalar(u8, item, '=') orelse return error.InvalidContentType;
        const key_raw = std.mem.trim(u8, item[0..eq], " \t");
        const val_raw = std.mem.trim(u8, item[eq + 1 ..], " \t");
        if (!validToken(key_raw) or val_raw.len == 0) return error.InvalidContentType;
        const key = try lowerDup(alloc, key_raw);
        const val = stripQuotes(val_raw);
        const val_copy = alloc.dupe(u8, val) catch return error.OutOfMemory;
        out.params[out.param_count] = .{ .name = key, .value = val_copy };
        out.param_count += 1;
    }
    return out;
}

const testing = std.testing;

test "mime core: 扩展名 / 魔数识别" {
    const d1 = detect(null, "report.pdf");
    try testing.expectEqualStrings("application/pdf", d1.mime);
    try testing.expectEqualStrings("pdf", d1.ext);
    try testing.expectEqualStrings("extension", d1.source);
    const png = "\x89PNG\r\n\x1a\n" ++ "rest";
    const d2 = detect(png, "wrong.txt");
    try testing.expectEqualStrings("image/png", d2.mime);
    try testing.expectEqualStrings("magic", d2.source);
    const d3 = detect("{\"a\":1}", null);
    try testing.expectEqualStrings("application/json", d3.mime);
    try testing.expectEqualStrings("sniff", d3.source);
}

test "mime core: 未知扩展名与空输入回退" {
    const d1 = detect(null, "file.unknownext");
    try testing.expectEqualStrings("application/octet-stream", d1.mime);
    try testing.expectEqualStrings("fallback", d1.source);
    const d2 = detect(null, null);
    try testing.expectEqualStrings("application/octet-stream", d2.mime);
}

test "mime core: Content-Type 解析（参数小写/去引号/非法拒绝）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ct = try parseContentType(a, "Text/HTML; Charset=UTF-8; Boundary=\"abc123\"");
    try testing.expectEqualStrings("text/html", ct.mime);
    try testing.expectEqual(@as(usize, 2), ct.param_count);
    try testing.expectEqualStrings("charset", ct.params[0].name);
    try testing.expectEqualStrings("UTF-8", ct.params[0].value);
    try testing.expectEqualStrings("boundary", ct.params[1].name);
    try testing.expectEqualStrings("abc123", ct.params[1].value);
    try testing.expectError(error.InvalidContentType, parseContentType(a, "no-slash"));
    try testing.expectError(error.InvalidContentType, parseContentType(a, "text/html; badparam"));
}
