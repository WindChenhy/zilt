//! MySQL 认证 token 计算（纯 std.crypto，无外部库）：
//!   - `mysql_native_password`：SHA1(password) XOR SHA1(nonce ++ SHA1(SHA1(password)))
//!   - `caching_sha2_password`（fast auth）：SHA256(password) XOR SHA256(SHA256(SHA256(password)) ++ nonce)
const std = @import("std");

pub fn nativePassword(alloc: std.mem.Allocator, password: []const u8, nonce: []const u8) ![]u8 {
    if (password.len == 0) return alloc.alloc(u8, 0);
    if (nonce.len < 20) return error.InvalidNonce;
    const Sha1 = std.crypto.hash.Sha1;
    var h1: [Sha1.digest_length]u8 = undefined;
    var h2: [Sha1.digest_length]u8 = undefined;
    var h3: [Sha1.digest_length]u8 = undefined;
    Sha1.hash(password, &h1, .{});
    Sha1.hash(&h1, &h2, .{});
    var buf: [20 + Sha1.digest_length]u8 = undefined;
    @memcpy(buf[0..20], nonce[0..20]);
    @memcpy(buf[20..], &h2);
    Sha1.hash(&buf, &h3, .{});

    const out = try alloc.alloc(u8, Sha1.digest_length);
    for (out, 0..) |*b, i| b.* = h1[i] ^ h3[i];
    return out;
}

pub fn cachingSha2Fast(alloc: std.mem.Allocator, password: []const u8, nonce: []const u8) ![]u8 {
    if (password.len == 0) return alloc.alloc(u8, 0);
    if (nonce.len < 20) return error.InvalidNonce;
    const Sha256 = std.crypto.hash.sha2.Sha256;
    var h1: [Sha256.digest_length]u8 = undefined;
    var h2: [Sha256.digest_length]u8 = undefined;
    var h3: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(password, &h1, .{});
    Sha256.hash(&h1, &h2, .{});
    // 注意与 mysql_native_password 顺序不同：这里是 SHA256(h2 ++ nonce)（native 是 SHA1(nonce ++ h2)）
    var buf: [Sha256.digest_length + 20]u8 = undefined;
    @memcpy(buf[0..Sha256.digest_length], &h2);
    @memcpy(buf[Sha256.digest_length..], nonce[0..20]);
    Sha256.hash(&buf, &h3, .{});

    const out = try alloc.alloc(u8, Sha256.digest_length);
    for (out, 0..) |*b, i| b.* = h1[i] ^ h3[i];
    return out;
}

/// 按插件名分派 token 计算；不支持插件返回 `UnsupportedAuthMethod`（不静默尝试明文）。
pub fn tokenForPlugin(alloc: std.mem.Allocator, plugin: []const u8, password: []const u8, nonce: []const u8) ![]u8 {
    if (plugin.len == 0 or std.mem.eql(u8, plugin, "mysql_native_password")) {
        return nativePassword(alloc, password, nonce);
    }
    if (std.mem.eql(u8, plugin, "caching_sha2_password")) {
        return cachingSha2Fast(alloc, password, nonce);
    }
    return error.UnsupportedAuthMethod;
}

test "mysql auth: 独立 Python hashlib 向量对齐 + 空密码 + 未知插件拒绝" {
    const a = std.testing.allocator;
    var nonce: [20]u8 = undefined;
    for (&nonce, 0..) |*b, i| b.* = @intCast(i + 1);

    const nat = try nativePassword(a, "s3cret", &nonce);
    defer a.free(nat);
    const expected_nat = "f66fdd3ff855d9349a0ddb50c4a1a535fb412465";
    var got_hex: [40]u8 = undefined;
    const hex_chars = "0123456789abcdef";
    for (nat, 0..) |byte, i| {
        got_hex[i * 2] = hex_chars[byte >> 4];
        got_hex[i * 2 + 1] = hex_chars[byte & 0xf];
    }
    try std.testing.expectEqualStrings(expected_nat, &got_hex);

    const sha = try cachingSha2Fast(a, "s3cret", &nonce);
    defer a.free(sha);
    const expected_sha = "3f3a9a7786fd9be9a006eed686b4e6b76484fdc06dc15685df5f8793574b84fc";
    var sha_hex: [64]u8 = undefined;
    for (sha, 0..) |byte, i| {
        sha_hex[i * 2] = hex_chars[byte >> 4];
        sha_hex[i * 2 + 1] = hex_chars[byte & 0xf];
    }
    try std.testing.expectEqualStrings(expected_sha, &sha_hex);

    const empty = try tokenForPlugin(a, "mysql_native_password", "", &nonce);
    defer a.free(empty);
    try std.testing.expectEqual(@as(usize, 0), empty.len);

    try std.testing.expectError(error.UnsupportedAuthMethod, tokenForPlugin(a, "sha256_password", "x", &nonce));
}
