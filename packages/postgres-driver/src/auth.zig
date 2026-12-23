//! PostgreSQL 认证算法：MD5 密码响应与 SCRAM-SHA-256（RFC 5802 / RFC 7677，TLS 关闭故 gs2 = `n,,`）。
//! 纯函数便于独立测试向量校验；SCRAM 强制校验服务端 `v=` 签名，防止伪造服务器窃取后续交互。
const std = @import("std");
const Md5 = std.crypto.hash.Md5;
const Sha256 = std.crypto.hash.sha2.Sha256;
const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;

const hex_chars = "0123456789abcdef";

fn toHexLower(bytes: []const u8, out: []u8) void {
    for (bytes, 0..) |b, i| {
        out[i * 2] = hex_chars[b >> 4];
        out[i * 2 + 1] = hex_chars[b & 0xf];
    }
}

fn md5HexUpdate(parts: []const []const u8) [32]u8 {
    var h = Md5.init(.{});
    for (parts) |p| h.update(p);
    var digest: [16]u8 = undefined;
    h.final(&digest);
    var hex: [32]u8 = undefined;
    toHexLower(&digest, &hex);
    return hex;
}

/// `md5` + md5_hex(md5_hex(password ++ user) ++ salt4)
pub fn md5Password(alloc: std.mem.Allocator, user: []const u8, password: []const u8, salt4: *const [4]u8) ![]u8 {
    const inner = md5HexUpdate(&.{ password, user });
    const outer = md5HexUpdate(&.{ &inner, salt4 });
    return std.fmt.allocPrint(alloc, "md5{s}", .{outer});
}

fn saslNameEscaper(alloc: std.mem.Allocator, user: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    for (user) |c| {
        switch (c) {
            ',' => try out.appendSlice(alloc, "=2C"),
            '=' => try out.appendSlice(alloc, "=3D"),
            else => try out.append(alloc, c),
        }
    }
    return out.toOwnedSlice(alloc);
}

/// `client-first-message-bare` = `n=<esc_user>,r=<client_nonce>`（gs2-header 固定为 `n,,`）。
pub fn scramFirstBare(alloc: std.mem.Allocator, user: []const u8, client_nonce: []const u8) ![]u8 {
    if (std.mem.indexOfScalar(u8, client_nonce, ',') != null) return error.DriverProtocolError;
    const esc_user = try saslNameEscaper(alloc, user);
    defer alloc.free(esc_user);
    return std.fmt.allocPrint(alloc, "n={s},r={s}", .{ esc_user, client_nonce });
}

pub const ServerFirst = struct {
    nonce: []const u8,
    salt_b64: []const u8,
    iterations: u32,
};

pub fn parseServerFirst(alloc: std.mem.Allocator, raw: []const u8) !ServerFirst {
    _ = alloc;
    var it = std.mem.splitScalar(u8, raw, ',');
    var nonce: ?[]const u8 = null;
    var salt_b64: ?[]const u8 = null;
    var iterations: u32 = 0;
    while (it.next()) |kv| {
        if (kv.len < 3 or kv[1] != '=') return error.DriverAuthFailed;
        switch (kv[0]) {
            'm' => return error.UnsupportedAuthMethod, // RFC 5802：m= 为预留强制扩展，必须拒绝
            'r' => nonce = kv[2..],
            's' => salt_b64 = kv[2..],
            'i' => {
                iterations = std.fmt.parseInt(u32, kv[2..], 10) catch return error.DriverAuthFailed;
            },
            else => {},
        }
    }
    if (nonce == null or salt_b64 == null or iterations < 1 or iterations > 10_000_000) return error.DriverAuthFailed;
    return .{ .nonce = nonce.?, .salt_b64 = salt_b64.?, .iterations = iterations };
}

pub const ScramContinue = struct {
    client_final: []u8, // 调用方 alloc 释放
    server_signature: [32]u8,
};

/// 计算 SCRAM-SHA-256 客户端最终消息与服务端预期签名。`server_first_raw` 必须为收到的原始字符串（参与 authMessage）。
pub fn scramContinue(
    alloc: std.mem.Allocator,
    password: []const u8,
    client_first_bare: []const u8,
    server_first_raw: []const u8,
) !ScramContinue {
    const sf = try parseServerFirst(alloc, server_first_raw);
    // 服务端 nonce 必须严格扩展客户端 nonce（RFC 5802 强制要求，防重放）
    const r_pos = std.mem.lastIndexOf(u8, client_first_bare, ",r=") orelse return error.DriverProtocolError;
    const client_nonce = client_first_bare[r_pos + 3 ..];
    if (sf.nonce.len <= client_nonce.len or !std.mem.startsWith(u8, sf.nonce, client_nonce)) return error.DriverAuthFailed;

    const salt_size = std.base64.standard.Decoder.calcSizeForSlice(sf.salt_b64) catch return error.DriverAuthFailed;
    const salt_buf = try alloc.alloc(u8, salt_size);
    defer alloc.free(salt_buf);
    std.base64.standard.Decoder.decode(salt_buf, sf.salt_b64) catch return error.DriverAuthFailed;

    var dk: [32]u8 = undefined;
    std.crypto.pwhash.pbkdf2(&dk, password, salt_buf, sf.iterations, HmacSha256) catch return error.DriverAuthFailed;

    var client_key: [32]u8 = undefined;
    HmacSha256.create(&client_key, "Client Key", &dk);
    var stored_key: [32]u8 = undefined;
    Sha256.hash(&client_key, &stored_key, .{});

    const final_without_proof = try std.fmt.allocPrint(alloc, "c=biws,r={s}", .{sf.nonce});
    defer alloc.free(final_without_proof);
    const auth_message = try std.fmt.allocPrint(alloc, "{s},{s},{s}", .{ client_first_bare, server_first_raw, final_without_proof });
    defer alloc.free(auth_message);

    var client_sig: [32]u8 = undefined;
    HmacSha256.create(&client_sig, auth_message, &stored_key);
    var proof: [32]u8 = undefined;
    for (0..32) |i| proof[i] = client_key[i] ^ client_sig[i];

    const b64_len = std.base64.standard.Encoder.calcSize(32);
    var b64_buf: [44]u8 = undefined;
    std.debug.assert(b64_len == b64_buf.len);
    const proof_b64 = std.base64.standard.Encoder.encode(&b64_buf, &proof);
    const client_final = try std.fmt.allocPrint(alloc, "{s},p={s}", .{ final_without_proof, proof_b64 });
    errdefer alloc.free(client_final);

    var server_key: [32]u8 = undefined;
    HmacSha256.create(&server_key, "Server Key", &dk);
    var server_sig: [32]u8 = undefined;
    HmacSha256.create(&server_sig, auth_message, &server_key);

    return .{ .client_final = client_final, .server_signature = server_sig };
}

/// 校验服务端 SASLFinal（`R` code 12）消息：`v=<base64>` 且签名常量时间相等；`e=` 或缺失均拒绝。
pub fn verifyServerFinal(expected: *const [32]u8, msg: []const u8) !void {
    if (!std.mem.startsWith(u8, msg, "v=")) return error.DriverAuthFailed;
    const b64 = msg[2..];
    var buf: [64]u8 = undefined;
    const n = std.base64.standard.Decoder.calcSizeForSlice(b64) catch return error.DriverAuthFailed;
    if (n > buf.len) return error.DriverAuthFailed;
    std.base64.standard.Decoder.decode(buf[0..n], b64) catch return error.DriverAuthFailed;
    if (n != expected.len) return error.DriverAuthFailed;
    var diff: u8 = 0;
    for (buf[0..n], expected[0..]) |a, b| diff |= a ^ b;
    if (diff != 0) return error.DriverAuthFailed;
}

test "pg auth: MD5 独立 Python hashlib 向量 + 用户不同 token 不同" {
    const a = std.testing.allocator;
    const salt = [4]u8{ 0x12, 0x34, 0x56, 0x78 };
    const tok = try md5Password(a, "alice", "secret_pw", &salt);
    defer a.free(tok);
    try std.testing.expectEqualStrings("md55b5dc92cd77120e66247669cb379a68a", tok);

    const tok2 = try md5Password(a, "bob", "secret_pw", &salt);
    defer a.free(tok2);
    try std.testing.expect(!std.mem.eql(u8, tok, tok2));
}

test "pg auth: SCRAM-SHA-256 独立 Python hashlib/hmac 向量 + 服务端签名校验 + m= 拒绝" {
    const a = std.testing.allocator;
    const bare = try scramFirstBare(a, "al,ice=x", "rnonce123");
    defer a.free(bare);
    try std.testing.expectEqualStrings("n=al=2Cice=3Dx,r=rnonce123", bare);

    // 用 user=alice 的裸消息做完整向量（bare2 与 bare 无关，互不干扰）
    const bare_alice = try scramFirstBare(a, "alice", "rnonce123");
    defer a.free(bare_alice);
    const sf_raw = "r=rnonce123srv,s=c2FsdDEyMw==,i=4096";
    const res = try scramContinue(a, "pencil", bare_alice, sf_raw);
    defer a.free(res.client_final);
    try std.testing.expectEqualStrings("c=biws,r=rnonce123srv,p=w/H3l8LH3CbdPvbzc12e+m+sDB04MWzzuo3s/f8rrks=", res.client_final);

    const good = "v=Phpf69h+nIJHnAnxwC7/QagZoIPZdDDdNKBPQ+NuuXI=";
    try verifyServerFinal(&res.server_signature, good);
    // 签名不符（末位非 padding 字符改动）/ e= 错误 / 非 v= 一律拒绝
    try std.testing.expectError(error.DriverAuthFailed, verifyServerFinal(&res.server_signature, "v=Phpf69h+nIJHnAnxwC7/QagZoIPZdDDdNKBPQ+NuuXA="));
    try std.testing.expectError(error.DriverAuthFailed, verifyServerFinal(&res.server_signature, "e=other-error"));
    try std.testing.expectError(error.DriverAuthFailed, verifyServerFinal(&res.server_signature, "bad"));

    // m= 强制扩展拒绝；服务端 nonce 未扩展客户端 nonce 拒绝
    try std.testing.expectError(error.UnsupportedAuthMethod, parseServerFirst(a, "m=x,r=rnonce123srv,s=c2FsdDEyMw==,i=4096"));
    const replay_res = scramContinue(a, "pencil", bare_alice, "r=othernonce,s=c2FsdDEyMw==,i=4096");
    if (replay_res) |r| {
        const rr = r;
        a.free(rr.client_final);
        return error.TestExpectedEqual;
    } else |_| {}
}
