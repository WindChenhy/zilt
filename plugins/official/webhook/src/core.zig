//! `webhook` 官方插件核心：HTTPS Webhook URL 与头部校验、JSON 请求体构造辅助（纯 std）。
const std = @import("std");

pub const Error = error{ InvalidUrl, InvalidHeader, TooLarge, OutOfMemory };

pub const max_payload: usize = 512 * 1024;

fn hasControlOrSpace(s: []const u8) bool {
    for (s) |c| if (c <= 0x20 or c == 0x7f) return true;
    return false;
}

/// 仅允许 https:// 绝对 URL；拒绝内嵌凭据、空白/控制字符与空主机。
pub fn validateUrl(value: []const u8) Error!void {
    if (value.len < 9 or value.len > 2048) return error.InvalidUrl;
    if (hasControlOrSpace(value)) return error.InvalidUrl;
    const prefix = "https://";
    if (!std.ascii.eqlIgnoreCase(value[0..prefix.len], prefix)) return error.InvalidUrl;
    var rest = value[prefix.len..];
    if (std.mem.indexOfAny(u8, rest, "?#")) |i| rest = rest[0..i];
    if (std.mem.indexOfScalar(u8, rest, '/')) |i| rest = rest[0..i];
    if (rest.len == 0) return error.InvalidUrl;
    if (std.mem.indexOfScalar(u8, rest, '@') != null) return error.InvalidUrl;
    var host = rest;
    if (std.mem.lastIndexOfScalar(u8, rest, ':')) |colon| {
        host = rest[0..colon];
        const ptxt = rest[colon + 1 ..];
        if (ptxt.len == 0 or ptxt.len > 5) return error.InvalidUrl;
        const port = std.fmt.parseInt(u16, ptxt, 10) catch return error.InvalidUrl;
        if (port == 0) return error.InvalidUrl;
    }
    if (host.len == 0 or host.len > 253) return error.InvalidUrl;
    if (host[0] == '.' or host[host.len - 1] == '.') return error.InvalidUrl;
    for (host) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == '.')) return error.InvalidUrl;
    }
}

fn isTokenChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", c) != null;
}

/// 校验自定义请求头名/值：拒绝换行注入与逐跳/长度控制类头。
pub fn validateHeader(name: []const u8, value: []const u8) Error!void {
    if (name.len == 0 or name.len > 128 or value.len > 1024) return error.InvalidHeader;
    for (name) |c| if (!isTokenChar(c)) return error.InvalidHeader;
    for (value) |c| if (c == '\r' or c == '\n' or c == 0) return error.InvalidHeader;
    const forbidden = [_][]const u8{ "host", "content-length", "transfer-encoding", "connection" };
    for (forbidden) |f| {
        if (std.ascii.eqlIgnoreCase(name, f)) return error.InvalidHeader;
    }
}

fn startsWithDigitDot(s: []const u8) bool {
    // 域名不能以数字段开头时仍需允许 IP；这里只做基础结构校验，详细 URL 解析由宿主完成。
    return s.len > 0 and std.ascii.isDigit(s[0]);
}

pub fn looksLikeHost(host: []const u8) bool {
    if (host.len == 0 or host.len > 253) return false;
    var it = std.mem.splitScalar(u8, host, '.');
    while (it.next()) |label| {
        if (label.len == 0 or label.len > 63) return false;
        if (label[0] == '-' or label[label.len - 1] == '-') return false;
        for (label) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-')) return false;
    }
    _ = startsWithDigitDot;
    return true;
}

const testing = std.testing;

test "webhook core: URL 仅 https 且拒绝凭据/空白" {
    try validateUrl("https://hooks.example.com/path?x=1");
    try testing.expectError(error.InvalidUrl, validateUrl("http://hooks.example.com/path"));
    try testing.expectError(error.InvalidUrl, validateUrl("https://user:pass@hooks.example.com/path"));
    try testing.expectError(error.InvalidUrl, validateUrl("https://hooks.example.com/bad path"));
    try testing.expectError(error.InvalidUrl, validateUrl("https:///path"));
    try testing.expectError(error.InvalidUrl, validateUrl("https://example.com:99999/"));
}

test "webhook core: 头部校验拒绝 CRLF 与危险头" {
    try validateHeader("Authorization", "Bearer abc");
    try validateHeader("X-Custom-Id", "123");
    try testing.expectError(error.InvalidHeader, validateHeader("Bad Name", "v"));
    try testing.expectError(error.InvalidHeader, validateHeader("X-Test", "a\r\nb"));
    try testing.expectError(error.InvalidHeader, validateHeader("Host", "evil.com"));
    try testing.expectError(error.InvalidHeader, validateHeader("Content-Length", "10"));
}

test "webhook core: 主机结构辅助校验" {
    try testing.expect(looksLikeHost("hooks.example.com"));
    try testing.expect(!looksLikeHost("-bad.com"));
    try testing.expect(!looksLikeHost("bad..com"));
}
