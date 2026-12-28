//! v1.0.1-e：WebView 数据分区（profile）与每窗代理的纯逻辑辅助。
//!
//! 平台无关：macOS / iOS 用它把 partition 名映射为 `WKWebsiteDataStore`
//! 的 `NSUUID`（`dataStoreForIdentifier:`，macOS 14+/iOS 17+）；也负责把
//! `window.create({proxy})` / `webviews.create({partition})` 的输入规范化，
//! 防止路径穿越/非法建议值进入系统 API。
const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const max_partition_len = 64;

/// 与 Linux `sanitizePartition` 同口径：仅保留 `[A-Za-z0-9_-]`，其它字符（含 `.` `/`）
/// 替换为 `_`；截断到 64 字节；结果为空回落 `"default"`。返回 owned slice。
pub fn sanitizePartition(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    for (raw) |ch| {
        if (out.items.len >= max_partition_len) break;
        const ok = (ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or
            (ch >= '0' and ch <= '9') or ch == '-' or ch == '_';
        try out.append(alloc, if (ok) ch else '_');
    }
    if (out.items.len == 0) try out.appendSlice(alloc, "default");
    return out.toOwnedSlice(alloc);
}

/// 规范化后的分区名是否可用（非空、<=64、仅安全字符）。macOS/iOS 的
/// `webview.clearStorage({partition})` 删除入口用它做输入校验。
pub fn validPartitionName(name: []const u8) bool {
    if (name.len == 0 or name.len > max_partition_len) return false;
    for (name) |ch| {
        const ok = (ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or
            (ch >= '0' and ch <= '9') or ch == '-' or ch == '_';
        if (!ok) return false;
    }
    return true;
}

fn derive(domain: []const u8, parts: []const []const u8) [16]u8 {
    var h = Sha256.init(.{});
    h.update(domain);
    for (parts) |p| {
        h.update(&[_]u8{0x1f});
        h.update(p);
    }
    var digest: [32]u8 = undefined;
    h.final(&digest);
    var u: [16]u8 = undefined;
    @memcpy(&u, digest[0..16]);
    // RFC 4122 v5（name-based）版本位 + variant 位
    u[6] = (u[6] & 0x0f) | 0x50;
    u[8] = (u[8] & 0x3f) | 0x80;
    return u;
}

/// 分区 → 确定性 UUID（同一 app_id + partition 跨进程稳定）。
/// 输入先按 `sanitizePartition` 语义规范化由调用方完成。
pub fn partitionUuid(app_id: []const u8, partition: []const u8) [16]u8 {
    return derive("zilt.partition.v1", &.{ app_id, partition });
}

/// 每窗代理 → 独立数据存储 UUID（`window.create({proxy})` 的窗口用独立
/// WKWebsiteDataStore，避免代理设置泄漏到共享默认存储）。
pub fn proxyUuid(proxy: []const u8) [16]u8 {
    return derive("zilt.proxy.v1", &.{proxy});
}

/// `[16]u8` → 小写 8-4-4-4-12 UUID 字符串（`NSUUID initWithUUIDBytes:` 用同一字节序）。
pub fn formatUuid(u: [16]u8) [36]u8 {
    const hex = "0123456789abcdef";
    var out: [36]u8 = undefined;
    var oi: usize = 0;
    for (u, 0..) |b, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            out[oi] = '-';
            oi += 1;
        }
        out[oi] = hex[b >> 4];
        out[oi + 1] = hex[b & 0x0f];
        oi += 2;
    }
    return out;
}

/// 每窗代理串解析结果（WKProxyConfiguration 需要 type/host/port 三项）。
/// 语义与 Linux `webkit_network_proxy_settings_new(proxy_uri)` 对齐：
///   - `127.0.0.1:7890` / `http://host:port` → HTTP
///   - `https://host:port` → HTTPS
///   - `socks5://host:port` / `socks://host:port` / `socks5h://host:port` → SOCKS
///   - 支持 `[::1]:1080` 形式的 IPv6 字面量（host 去掉方括号）
///   - userinfo（`user:pass@host:port`）被忽略（账号密码不走 `window.create` 的 proxy 字段）
pub const Proxy = struct {
    kind: Kind,
    host: []const u8,
    port: u16,

    pub const Kind = enum { http, https, socks };

    /// WebKit `WKProxyType` 枚举值（WKProxyTypeHTTP=1 / HTTPS=2 / SOCKS=3；
    /// 0 为 WKProxyTypeDirect 不使用）。
    pub fn wkProxyType(self: Proxy) u8 {
        return switch (self.kind) {
            .http => 1,
            .https => 2,
            .socks => 3,
        };
    }
};

pub fn parseProxy(raw_in: []const u8) ?Proxy {
    const raw = std.mem.trim(u8, raw_in, " \t\r\n");
    if (raw.len == 0) return null;
    var kind: Proxy.Kind = .http;
    var rest = raw;
    if (std.mem.indexOf(u8, raw, "://")) |idx| {
        const scheme_part = raw[0..idx];
        const low = std.ascii.eqlIgnoreCase;
        if (low(scheme_part, "http")) {
            kind = .http;
        } else if (low(scheme_part, "https")) {
            kind = .https;
        } else if (low(scheme_part, "socks") or low(scheme_part, "socks5") or low(scheme_part, "socks5h")) {
            kind = .socks;
        } else {
            return null;
        }
        rest = raw[idx + 3 ..];
    }
    if (rest.len == 0) return null;
    // userinfo：最后一个 '@' 之前丢弃（host 部分不可能含 '@'）
    if (std.mem.lastIndexOfScalar(u8, rest, '@')) |at| {
        rest = rest[at + 1 ..];
    }
    if (rest.len == 0) return null;
    // 路径/查询/片段不属于代理地址（`http://host:8080/path` 按 host:port 取）
    if (std.mem.indexOfAny(u8, rest, "/?#")) |end| rest = rest[0..end];
    if (rest.len == 0) return null;

    var host: []const u8 = undefined;
    var port_str: []const u8 = undefined;
    if (rest[0] == '[') {
        const close = std.mem.indexOfScalar(u8, rest, ']') orelse return null;
        host = rest[1..close];
        const after = rest[close + 1 ..];
        if (after.len < 2 or after[0] != ':') return null;
        port_str = after[1..];
    } else {
        const colon = std.mem.lastIndexOfScalar(u8, rest, ':') orelse return null;
        host = rest[0..colon];
        port_str = rest[colon + 1 ..];
    }
    if (host.len == 0 or host.len > 255) return null;
    // 主机名/地址不允许空白或路径/查询字符（防止把 URI 尾巴当端口）
    for (host) |ch| {
        if (std.ascii.isWhitespace(ch) or ch == '/' or ch == '?' or ch == '#' or ch == '@') return null;
    }
    if (port_str.len == 0 or port_str.len > 5) return null;
    for (port_str) |ch| {
        if (!std.ascii.isDigit(ch)) return null;
    }
    const port = std.fmt.parseInt(u16, port_str, 10) catch return null;
    if (port == 0) return null;
    return .{ .kind = kind, .host = host, .port = port };
}

const testing = std.testing;

test "webview_profile: sanitizePartition 与 Linux 同口径（替换/截断/default）" {
    const a = testing.allocator;
    const s1 = try sanitizePartition(a, "../etc/passwd");
    defer a.free(s1);
    try testing.expectEqualStrings("___etc_passwd", s1);
    try testing.expect(validPartitionName(s1));

    const s2 = try sanitizePartition(a, "");
    defer a.free(s2);
    try testing.expectEqualStrings("default", s2);

    var long_buf: [80]u8 = undefined;
    @memset(&long_buf, 'a');
    const long_in: []const u8 = &long_buf;
    const s3 = try sanitizePartition(a, long_in);
    defer a.free(s3);
    try testing.expectEqual(@as(usize, max_partition_len), s3.len);

    try testing.expect(validPartitionName("login-2_x"));
    try testing.expect(!validPartitionName(""));
    try testing.expect(!validPartitionName("a/b"));
    try testing.expect(!validPartitionName("a b"));
    try testing.expect(!validPartitionName(long_in));
}

test "webview_profile: 确定性 UUID（版本位/稳定性/隔离性/格式化）" {
    const id1 = partitionUuid("app.one", "login");
    const id2 = partitionUuid("app.one", "login");
    try testing.expectEqual(id1, id2);
    // RFC 4122 v5 版本位 + variant 位
    try testing.expectEqual(@as(u8, 0x50), id1[6] & 0xf0);
    try testing.expectEqual(@as(u8, 0x80), id1[8] & 0xc0);
    // 不同 partition / 不同 app_id 必须是不同 UUID
    const other_part = partitionUuid("app.one", "pay");
    const other_app = partitionUuid("app.two", "login");
    try testing.expect(!std.mem.eql(u8, &id1, &other_part));
    try testing.expect(!std.mem.eql(u8, &id1, &other_app));
    // 代理与分区命名空间隔离
    const proxy_as_part = proxyUuid("login");
    try testing.expect(!std.mem.eql(u8, &id1, &proxy_as_part));
    const p_a = proxyUuid("127.0.0.1:7890");
    const p_b = proxyUuid("127.0.0.1:7890");
    const p_c = proxyUuid("127.0.0.1:7891");
    try testing.expectEqual(p_a, p_b);
    try testing.expect(!std.mem.eql(u8, &p_a, &p_c));

    const s = formatUuid(id1);
    try testing.expectEqual(@as(usize, 36), s.len);
    try testing.expectEqual(@as(u8, '-'), s[8]);
    try testing.expectEqual(@as(u8, '-'), s[13]);
    try testing.expectEqual(@as(u8, '-'), s[18]);
    try testing.expectEqual(@as(u8, '-'), s[23]);
    try testing.expectEqual(id1[0], std.fmt.parseInt(u8, s[0..2], 16) catch unreachable);
    try testing.expectEqual(id1[15], std.fmt.parseInt(u8, s[34..36], 16) catch unreachable);
}

test "webview_profile: parseProxy 规范（host:port/协议前缀/IPv6/userinfo/非法输入）" {
    const p0 = parseProxy("127.0.0.1:7890").?;
    try testing.expectEqual(Proxy.Kind.http, p0.kind);
    try testing.expectEqualStrings("127.0.0.1", p0.host);
    try testing.expectEqual(@as(u16, 7890), p0.port);
    try testing.expectEqual(@as(u8, 1), p0.wkProxyType());

    const p1 = parseProxy("http://proxy.local:8080/path").?;
    try testing.expectEqual(Proxy.Kind.http, p1.kind);
    try testing.expectEqualStrings("proxy.local", p1.host);
    try testing.expectEqual(@as(u16, 8080), p1.port);

    const p2 = parseProxy("https://secure.local:443").?;
    try testing.expectEqual(Proxy.Kind.https, p2.kind);
    try testing.expectEqual(@as(u8, 2), p2.wkProxyType());

    const p3 = parseProxy("socks5://user:pass@[::1]:1080").?;
    try testing.expectEqual(Proxy.Kind.socks, p3.kind);
    try testing.expectEqualStrings("::1", p3.host);
    try testing.expectEqual(@as(u16, 1080), p3.port);
    try testing.expectEqual(@as(u8, 3), p3.wkProxyType());

    try testing.expect(parseProxy("") == null);
    try testing.expect(parseProxy("127.0.0.1") == null);
    try testing.expect(parseProxy("127.0.0.1:0") == null);
    try testing.expect(parseProxy("127.0.0.1:99999") == null);
    try testing.expect(parseProxy("ftp://127.0.0.1:21") == null);
    try testing.expect(parseProxy(":8080") == null);
    try testing.expect(parseProxy("[::1]") == null);
    try testing.expect(parseProxy("host with space:80") == null);
}
