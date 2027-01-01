//! `validate` 官方插件核心：邮箱 / URL / IPv4 / 主机名 / Luhn / JSON 校验（纯 std）。
const std = @import("std");

pub const UrlInfo = struct {
    valid: bool = false,
    scheme: ?[]const u8 = null,
    host: ?[]const u8 = null,
    port: ?u16 = null,
};

fn isAlphaNum(c: u8) bool {
    return std.ascii.isAlphanumeric(c);
}

pub fn validEmail(value: []const u8) bool {
    if (value.len < 3 or value.len > 254) return false;
    for (value) |c| if (c <= 0x20 or c == 0x7f) return false;
    const at = std.mem.indexOfScalar(u8, value, '@') orelse return false;
    if (std.mem.indexOfScalarPos(u8, value, at + 1, '@') != null) return false;
    const local = value[0..at];
    const domain = value[at + 1 ..];
    if (local.len == 0 or local.len > 64 or domain.len == 0 or domain.len > 253) return false;
    if (local[0] == '.' or local[local.len - 1] == '.') return false;
    var prev_dot = false;
    for (local) |c| {
        const allowed = isAlphaNum(c) or std.mem.indexOfScalar(u8, "!#$%&'*+-/=?^_`{|}~.", c) != null;
        if (!allowed) return false;
        if (c == '.') {
            if (prev_dot) return false;
            prev_dot = true;
        } else {
            prev_dot = false;
        }
    }
    if (std.mem.indexOfScalar(u8, domain, '.') == null) return false;
    var it = std.mem.splitScalar(u8, domain, '.');
    while (it.next()) |label| {
        if (!validHostLabel(label)) return false;
    }
    return true;
}

fn validHostLabel(label: []const u8) bool {
    if (label.len == 0 or label.len > 63) return false;
    if (label[0] == '-' or label[label.len - 1] == '-') return false;
    for (label) |c| {
        if (!isAlphaNum(c) and c != '-') return false;
    }
    return true;
}

pub fn validHostname(value: []const u8) bool {
    if (value.len == 0 or value.len > 253) return false;
    if (value[value.len - 1] == '.') return false;
    var it = std.mem.splitScalar(u8, value, '.');
    while (it.next()) |label| {
        if (!validHostLabel(label)) return false;
    }
    return true;
}

pub fn parseUrl(value: []const u8) UrlInfo {
    if (value.len < 4 or value.len > 2048) return .{};
    for (value) |c| if (c <= 0x20 or c == 0x7f) return .{};
    const sep = std.mem.indexOf(u8, value, "://") orelse return .{};
    const scheme = value[0..sep];
    if (scheme.len == 0 or !std.ascii.isAlphabetic(scheme[0])) return .{};
    for (scheme[1..]) |c| {
        if (!isAlphaNum(c) and c != '+' and c != '-' and c != '.') return .{};
    }
    var rest = value[sep + 3 ..];
    if (std.mem.indexOfScalar(u8, rest, '#') != null) rest = rest[0..std.mem.indexOfScalar(u8, rest, '#').?];
    if (std.mem.indexOfScalar(u8, rest, '?') != null) rest = rest[0..std.mem.indexOfScalar(u8, rest, '?').?];
    if (std.mem.indexOfScalar(u8, rest, '/') != null) rest = rest[0..std.mem.indexOfScalar(u8, rest, '/').?];
    if (rest.len == 0) return .{};
    if (std.mem.indexOfScalar(u8, rest, '@') != null) return .{};
    var host = rest;
    var port: ?u16 = null;
    if (std.mem.lastIndexOfScalar(u8, rest, ':')) |colon| {
        host = rest[0..colon];
        const ptxt = rest[colon + 1 ..];
        if (ptxt.len == 0 or ptxt.len > 5) return .{};
        const p = std.fmt.parseInt(u16, ptxt, 10) catch return .{};
        if (p == 0) return .{};
        port = p;
    }
    if (host.len == 0 or host.len > 253) return .{};
    var is_ip = true;
    var dots: usize = 0;
    for (host) |c| {
        if (c == '.') dots += 1;
        if (!(isAlphaNum(c) or c == '-')) is_ip = false;
    }
    if (is_ip) {
        if (!validIpv4(host)) return .{};
    } else if (!validHostname(host)) {
        return .{};
    }
    return .{ .valid = true, .scheme = scheme, .host = host, .port = port };
}

pub fn validIpv4(value: []const u8) bool {
    if (value.len < 7 or value.len > 15) return false;
    var it = std.mem.splitScalar(u8, value, '.');
    var parts: usize = 0;
    while (it.next()) |part| {
        parts += 1;
        if (parts > 4 or part.len == 0 or part.len > 3) return false;
        for (part) |c| if (!std.ascii.isDigit(c)) return false;
        const n = std.fmt.parseInt(u16, part, 10) catch return false;
        if (n > 255) return false;
    }
    return parts == 4;
}

pub fn validLuhn(value: []const u8) bool {
    var digits: [32]u8 = undefined;
    var n: usize = 0;
    for (value) |c| {
        if (c == ' ' or c == '-') continue;
        if (!std.ascii.isDigit(c) or n >= digits.len) return false;
        digits[n] = c - '0';
        n += 1;
    }
    if (n < 12 or n > 19) return false;
    var sum: u32 = 0;
    var from_right: usize = 0;
    var i = n;
    while (i > 0) {
        i -= 1;
        var d: u32 = digits[i];
        if (from_right % 2 == 1) {
            d *= 2;
            if (d > 9) d -= 9;
        }
        sum += d;
        from_right += 1;
    }
    return (sum % 10) == 0;
}

pub fn validJson(alloc: std.mem.Allocator, text: []const u8) bool {
    if (text.len > 1024 * 1024) return false;
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, text, .{}) catch return false;
    parsed.deinit();
    return true;
}

const testing = std.testing;

test "validate core: email 正负用例" {
    try testing.expect(validEmail("user@example.com"));
    try testing.expect(validEmail("first.last+tag@sub.example.co"));
    try testing.expect(!validEmail("no-at.example.com"));
    try testing.expect(!validEmail("a..b@example.com"));
    try testing.expect(!validEmail("a@b"));
    try testing.expect(!validEmail("a b@example.com"));
}

test "validate core: URL 解析与非法拒绝" {
    const ok = parseUrl("https://example.com:8443/a?b=1#c");
    try testing.expect(ok.valid);
    try testing.expectEqualStrings("https", ok.scheme.?);
    try testing.expectEqualStrings("example.com", ok.host.?);
    try testing.expectEqual(@as(?u16, 8443), ok.port);
    try testing.expect(parseUrl("https://192.168.0.1/x").valid);
    try testing.expect(!parseUrl("not a url").valid);
    try testing.expect(!parseUrl("https://user:pass@example.com/").valid);
    try testing.expect(!parseUrl("https:///path").valid);
    try testing.expect(!parseUrl("https://example.com:99999/").valid);
}

test "validate core: IPv4 / hostname / Luhn / JSON" {
    try testing.expect(validIpv4("192.168.0.1"));
    try testing.expect(!validIpv4("256.1.1.1"));
    try testing.expect(!validIpv4("1.2.3"));
    try testing.expect(validHostname("api-v2.example.com"));
    try testing.expect(!validHostname("-bad.example.com"));
    try testing.expect(validLuhn("4111 1111 1111 1111"));
    try testing.expect(!validLuhn("4111 1111 1111 1112"));
    try testing.expect(validJson(testing.allocator, "{\"a\":[1,2]}"));
    try testing.expect(!validJson(testing.allocator, "{bad"));
}
