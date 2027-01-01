//! `vault` 官方插件核心加密与快照格式模块（纯 Zig `std`，零桌面壳依赖、零 IO 副作用）。
//!
//! 设计说明：
//!   - KDF：Argon2id（OWASP 基线：t=2、m=19456 KiB(19 MiB)、p=1），盐 16 字节随机。
//!   - 加密：XChaCha20-Poly1305（24 字节随机 nonce + 16 字节 tag），AAD 绑定 `"zilt-vault-v1"`。
//!   - 信封（Envelope）为自描述 JSON（含版本、KDF 参数与盐、算法标识、密文/tag 的 base64）。
//!   - 读取信封时对 KDF 参数做严格范围钳制（防篡改文件指定超大内存/超高迭代造成 DoS）。
//!   - 会话层可持有 `deriveKey` 得到的 `key` 与同一份 `salt`，后续写盘调用 `encryptWithKey`
//!     只需生成新随机 nonce（无需保留明文口令，也不需每次重跑 Argon2）。
const std = @import("std");

const argon2 = std.crypto.pwhash.argon2;
const XChaCha = std.crypto.aead.chacha_poly.XChaCha20Poly1305;

pub const salt_length: usize = 16;
pub const key_length: usize = 32;
pub const nonce_length: usize = 24;
pub const max_plain_bytes: usize = 4 * 1024 * 1024; // 4 MiB 明文上限
pub const max_envelope_bytes: usize = max_plain_bytes * 2 + 16384;

/// OWASP Argon2id 推荐基线（19 MiB, t=2, p=1）。m 单位为 KiB。
pub const default_params = argon2.Params{ .t = 2, .m = 19456, .p = 1 };

const format_name = "zilt-vault";
const kdf_alg = "argon2id";
const cipher_alg = "xchacha20poly1305";
const aad = "zilt-vault-v1";

pub const Error = error{
    WeakPassword,
    InvalidEnvelope,
    UnsupportedFormat,
    AuthenticationFailed,
    PayloadTooLarge,
    OutOfMemory,
};

pub const Created = struct {
    envelope: []u8,
    key: [key_length]u8,
    salt: [salt_length]u8,
};

pub const Opened = struct {
    key: [key_length]u8,
    salt: [salt_length]u8,
    plain_json: []u8,
};

const KdfJson = struct {
    alg: []const u8 = kdf_alg,
    t: u32,
    m: u32,
    p: u32,
    salt_b64: []const u8,
};

const CipherJson = struct {
    alg: []const u8 = cipher_alg,
    nonce_b64: []const u8,
    data_b64: []const u8,
    tag_b64: []const u8,
};

const EnvelopeJson = struct {
    format: []const u8 = format_name,
    version: u32 = 1,
    kdf: KdfJson,
    cipher: CipherJson,
};

fn b64Encode(alloc: std.mem.Allocator, bytes: []const u8) Error![]u8 {
    const n = std.base64.standard.Encoder.calcSize(bytes.len);
    const buf = alloc.alloc(u8, n) catch return error.OutOfMemory;
    _ = std.base64.standard.Encoder.encode(buf, bytes);
    return buf;
}

fn b64Decode(alloc: std.mem.Allocator, s: []const u8, expected_len: ?usize, max_len: usize) Error![]u8 {
    const size = std.base64.standard.Decoder.calcSizeForSlice(s) catch return error.InvalidEnvelope;
    if (expected_len) |want| {
        if (size != want) return error.InvalidEnvelope;
    }
    if (size > max_len) return error.PayloadTooLarge;
    const buf = alloc.alloc(u8, size) catch return error.OutOfMemory;
    std.base64.standard.Decoder.decode(buf, s) catch {
        alloc.free(buf);
        return error.InvalidEnvelope;
    };
    return buf;
}

pub fn checkPassword(password: []const u8) Error!void {
    if (password.len < 8 or password.len > 1024) return error.WeakPassword;
}

pub fn deriveKeyWithParams(alloc: std.mem.Allocator, io: std.Io, password: []const u8, salt: []const u8, params: argon2.Params) Error![key_length]u8 {
    try checkPassword(password);
    var key: [key_length]u8 = undefined;
    argon2.kdf(alloc, &key, password, salt, params, .argon2id, io) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidEnvelope,
    };
    return key;
}

pub fn deriveKey(alloc: std.mem.Allocator, io: std.Io, password: []const u8, salt: []const u8) Error![key_length]u8 {
    return deriveKeyWithParams(alloc, io, password, salt, default_params);
}

/// 使用会话内派生 key 与盐加密新快照（每次生成新随机 nonce）。
pub fn encryptWithKey(alloc: std.mem.Allocator, io: std.Io, key: [key_length]u8, salt: [salt_length]u8, plain_json: []const u8) Error![]u8 {
    if (plain_json.len > max_plain_bytes) return error.PayloadTooLarge;

    var nonce: [nonce_length]u8 = undefined;
    std.Io.random(io, &nonce);
    const cipher_buf = alloc.alloc(u8, plain_json.len) catch return error.OutOfMemory;
    defer alloc.free(cipher_buf);
    var tag: [XChaCha.tag_length]u8 = undefined;
    XChaCha.encrypt(cipher_buf, &tag, plain_json, aad, nonce, key);

    const salt_b64 = try b64Encode(alloc, &salt);
    defer alloc.free(salt_b64);
    const nonce_b64 = try b64Encode(alloc, &nonce);
    defer alloc.free(nonce_b64);
    const data_b64 = try b64Encode(alloc, cipher_buf);
    defer alloc.free(data_b64);
    const tag_b64 = try b64Encode(alloc, &tag);
    defer alloc.free(tag_b64);

    return std.json.Stringify.valueAlloc(alloc, EnvelopeJson{
        .kdf = .{ .t = default_params.t, .m = default_params.m, .p = default_params.p, .salt_b64 = salt_b64 },
        .cipher = .{ .nonce_b64 = nonce_b64, .data_b64 = data_b64, .tag_b64 = tag_b64 },
    }, .{}) catch return error.OutOfMemory;
}

/// 用口令创建新信封（新随机盐 + Argon2id 派生 key + 随机 nonce 加密）。
pub fn createEnvelope(alloc: std.mem.Allocator, io: std.Io, password: []const u8, plain_json: []const u8) Error!Created {
    try checkPassword(password);
    if (plain_json.len > max_plain_bytes) return error.PayloadTooLarge;

    var salt: [salt_length]u8 = undefined;
    std.Io.random(io, &salt);
    const key = try deriveKey(alloc, io, password, &salt);
    const env = try encryptWithKey(alloc, io, key, salt, plain_json);
    return .{ .envelope = env, .key = key, .salt = salt };
}

fn strProp(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    if (v != .string) return null;
    return v.string;
}

fn intProp(obj: std.json.ObjectMap, key: []const u8) ?u32 {
    const v = obj.get(key) orelse return null;
    if (v != .integer or v.integer < 0) return null;
    return std.math.cast(u32, v.integer) orelse null;
}

/// 用口令解封保险库信封；认证失败（口令错误/密文或 tag 被篡改）返回 `AuthenticationFailed`。
pub fn openEnvelope(alloc: std.mem.Allocator, io: std.Io, password: []const u8, envelope_text: []const u8) Error!Opened {
    try checkPassword(password);
    if (envelope_text.len > max_envelope_bytes) return error.PayloadTooLarge;

    var parsed = std.json.parseFromSlice(std.json.Value, alloc, envelope_text, .{}) catch return error.InvalidEnvelope;
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidEnvelope;
    const root = parsed.value.object;

    const fmt = strProp(root, "format") orelse return error.InvalidEnvelope;
    const ver = intProp(root, "version") orelse return error.InvalidEnvelope;
    if (!std.mem.eql(u8, fmt, format_name) or ver != 1) return error.UnsupportedFormat;

    const kv = root.get("kdf") orelse return error.InvalidEnvelope;
    if (kv != .object) return error.InvalidEnvelope;
    const cv = root.get("cipher") orelse return error.InvalidEnvelope;
    if (cv != .object) return error.InvalidEnvelope;

    const kalg = strProp(kv.object, "alg") orelse return error.InvalidEnvelope;
    const calg = strProp(cv.object, "alg") orelse return error.InvalidEnvelope;
    if (!std.mem.eql(u8, kalg, kdf_alg) or !std.mem.eql(u8, calg, cipher_alg)) return error.UnsupportedFormat;

    const t = intProp(kv.object, "t") orelse return error.InvalidEnvelope;
    const m = intProp(kv.object, "m") orelse return error.InvalidEnvelope;
    const p = intProp(kv.object, "p") orelse return error.InvalidEnvelope;
    // KDF 参数范围钳制：防止篡改文件指定超大内存/迭代次数触发 DoS。
    if (t < 1 or t > 10 or m < 8192 or m > 262144 or (m % 8) != 0 or p < 1 or p > 4 or m / 8 < p) {
        return error.InvalidEnvelope;
    }

    const salt_b64 = strProp(kv.object, "salt_b64") orelse return error.InvalidEnvelope;
    const nonce_b64 = strProp(cv.object, "nonce_b64") orelse return error.InvalidEnvelope;
    const data_b64 = strProp(cv.object, "data_b64") orelse return error.InvalidEnvelope;
    const tag_b64 = strProp(cv.object, "tag_b64") orelse return error.InvalidEnvelope;

    const salt_slice = try b64Decode(alloc, salt_b64, salt_length, salt_length);
    defer alloc.free(salt_slice);
    const nonce_slice = try b64Decode(alloc, nonce_b64, nonce_length, nonce_length);
    defer alloc.free(nonce_slice);
    const tag_slice = try b64Decode(alloc, tag_b64, XChaCha.tag_length, XChaCha.tag_length);
    defer alloc.free(tag_slice);
    const cipher_slice = try b64Decode(alloc, data_b64, null, max_plain_bytes);
    defer alloc.free(cipher_slice);

    var salt: [salt_length]u8 = undefined;
    @memcpy(&salt, salt_slice);
    var nonce: [nonce_length]u8 = undefined;
    @memcpy(&nonce, nonce_slice);
    var tag: [XChaCha.tag_length]u8 = undefined;
    @memcpy(&tag, tag_slice);

    const params = argon2.Params{ .t = t, .m = m, .p = @intCast(p) };
    const key = try deriveKeyWithParams(alloc, io, password, &salt, params);

    const plain_buf = alloc.alloc(u8, cipher_slice.len) catch return error.OutOfMemory;
    errdefer alloc.free(plain_buf);
    XChaCha.decrypt(plain_buf, cipher_slice, tag, aad, nonce, key) catch return error.AuthenticationFailed;

    return .{ .key = key, .salt = salt, .plain_json = plain_buf };
}

pub fn wipeKey(key: *[key_length]u8) void {
    std.crypto.secureZero(u8, key);
}

// ---------------------------------------------------------------------------
// 纯逻辑单元测试
// ---------------------------------------------------------------------------

const testing = std.testing;

fn testIo(threaded: *std.Io.Threaded) std.Io {
    return threaded.io();
}

test "vault core: 创建与口令解封往返（Unicode 多键）且信封不含明文" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = testIo(&threaded);

    const plain = "{\"api\":\"密钥值🚀-üß-123\",\"note\":\"hello\"}";
    const created = try createEnvelope(a, io, "correct horse battery", plain);
    try testing.expect(std.mem.indexOf(u8, created.envelope, "api") == null); // 键名也在密文内

    const opened = try openEnvelope(a, io, "correct horse battery", created.envelope);
    try testing.expectEqualStrings(plain, opened.plain_json);
    try testing.expectEqualSlices(u8, &created.key, &opened.key);
    try testing.expectEqualSlices(u8, &created.salt, &opened.salt);
}

test "vault core: 会话内 key/salt 写新快照后仍可用口令解开；每次 nonce 不同" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = testIo(&threaded);

    const created = try createEnvelope(a, io, "password-123456", "{\"k\":\"v1\"}");
    const env1 = try encryptWithKey(a, io, created.key, created.salt, "{\"k\":\"v2-updated\"}");
    const env2 = try encryptWithKey(a, io, created.key, created.salt, "{\"k\":\"v2-updated\"}");
    // 同一明文两次加密密文不同（随机 nonce）
    try testing.expect(!std.mem.eql(u8, env1, env2));
    // 用口令解最新快照成功
    const opened = try openEnvelope(a, io, "password-123456", env1);
    try testing.expectEqualStrings("{\"k\":\"v2-updated\"}", opened.plain_json);
}

test "vault core: 错误口令、密文篡改、tag 篡改一律 AuthenticationFailed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = testIo(&threaded);

    const created = try createEnvelope(a, io, "password-123456", "{\"secret\":\"hello\"}");
    try testing.expectError(error.AuthenticationFailed, openEnvelope(a, io, "wrong-password-999", created.envelope));

    // 篡改 data_b64 第一个 base64 字符（保持合法 base64 与等长）
    var parsed = try std.json.parseFromSlice(std.json.Value, a, created.envelope, .{});
    defer parsed.deinit();
    const data_b64_orig = parsed.value.object.get("cipher").?.object.get("data_b64").?.string;
    const mutated = try std.fmt.allocPrint(a, "{c}{s}", .{ if (data_b64_orig[0] == 'A') @as(u8, 'B') else @as(u8, 'A'), data_b64_orig[1..] });
    const bad1 = try replaceStringField(a, created.envelope, "data_b64", data_b64_orig, mutated);
    try testing.expectError(error.AuthenticationFailed, openEnvelope(a, io, "password-123456", bad1));

    // 篡改 tag_b64 首字符
    const tag_b64_orig = parsed.value.object.get("cipher").?.object.get("tag_b64").?.string;
    const mutated_tag = try std.fmt.allocPrint(a, "{c}{s}", .{ if (tag_b64_orig[0] == 'A') @as(u8, 'B') else @as(u8, 'A'), tag_b64_orig[1..] });
    const bad2 = try replaceStringField(a, created.envelope, "tag_b64", tag_b64_orig, mutated_tag);
    try testing.expectError(error.AuthenticationFailed, openEnvelope(a, io, "password-123456", bad2));
}

fn replaceStringField(alloc: std.mem.Allocator, doc: []const u8, key: []const u8, old_val: []const u8, new_val: []const u8) ![]u8 {
    const needle = try std.fmt.allocPrint(alloc, "\"{s}\":\"{s}\"", .{ key, old_val });
    const replacement = try std.fmt.allocPrint(alloc, "\"{s}\":\"{s}\"", .{ key, new_val });
    const idx = std.mem.indexOf(u8, doc, needle) orelse return error.TestSetupFailed;
    return std.fmt.allocPrint(alloc, "{s}{s}{s}", .{ doc[0..idx], replacement, doc[idx + needle.len ..] });
}

test "vault core: 弱口令、超大明文、信封格式与 KDF 参数篡改拒绝" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var threaded: std.Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = testIo(&threaded);

    try testing.expectError(error.WeakPassword, createEnvelope(a, io, "short", "{}"));

    const big = try a.alloc(u8, max_plain_bytes + 1);
    @memset(big, 'x');
    try testing.expectError(error.PayloadTooLarge, createEnvelope(a, io, "password-123456", big));

    const created = try createEnvelope(a, io, "password-123456", "{\"ok\":true}");
    // format 不符
    const bad_fmt = try replaceOnceOwned(a, created.envelope, "\"format\":\"zilt-vault\"", "\"format\":\"evil\"");
    try testing.expectError(error.UnsupportedFormat, openEnvelope(a, io, "password-123456", bad_fmt));

    // version 不符
    const bad_ver = try replaceOnceOwned(a, created.envelope, "\"version\":1", "\"version\":2");
    try testing.expectError(error.UnsupportedFormat, openEnvelope(a, io, "password-123456", bad_ver));

    // KDF m 参数被篡改放大到超出范围（防 DoS）
    const tampered_m = try replaceOnceOwned(a, created.envelope, "\"m\":19456", "\"m\":99999999");
    try testing.expectError(error.InvalidEnvelope, openEnvelope(a, io, "password-123456", tampered_m));
}

fn replaceOnceOwned(alloc: std.mem.Allocator, haystack: []const u8, needle: []const u8, replacement: []const u8) ![]u8 {
    const idx = std.mem.indexOf(u8, haystack, needle) orelse return error.TestSetupFailed;
    return std.fmt.allocPrint(alloc, "{s}{s}{s}", .{ haystack[0..idx], replacement, haystack[idx + needle.len ..] });
}
