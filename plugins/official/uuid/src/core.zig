//! `uuid` 官方插件核心：RFC 4122/9562 UUID v4 / v7 生成与解析（纯 std，无 IO）。
const std = @import("std");

pub const Error = error{ InvalidUuid, OutOfMemory };

fn hexVal(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

/// 解析标准 36 字符连字符 UUID（也接受 32 位纯 hex），返回 16 字节。
pub fn parse(text: []const u8) Error![16]u8 {
    var out: [16]u8 = undefined;
    if (text.len == 36) {
        if (text[8] != '-' or text[13] != '-' or text[18] != '-' or text[23] != '-') return error.InvalidUuid;
        const groups = [_]struct { start: usize, len: usize }{
            .{ .start = 0, .len = 8 },
            .{ .start = 9, .len = 4 },
            .{ .start = 14, .len = 4 },
            .{ .start = 19, .len = 4 },
            .{ .start = 24, .len = 12 },
        };
        var pos: usize = 0;
        for (groups) |g| {
            var i: usize = 0;
            while (i + 1 < g.len) : (i += 2) {
                const hi = hexVal(text[g.start + i]) orelse return error.InvalidUuid;
                const lo = hexVal(text[g.start + i + 1]) orelse return error.InvalidUuid;
                out[pos] = (hi << 4) | lo;
                pos += 1;
            }
        }
        return out;
    }
    if (text.len == 32) {
        var i: usize = 0;
        while (i < 16) : (i += 1) {
            const hi = hexVal(text[i * 2]) orelse return error.InvalidUuid;
            const lo = hexVal(text[i * 2 + 1]) orelse return error.InvalidUuid;
            out[i] = (hi << 4) | lo;
        }
        return out;
    }
    return error.InvalidUuid;
}

pub fn format(alloc: std.mem.Allocator, bytes: [16]u8) Error![]u8 {
    const hex = "0123456789abcdef";
    var buf: [36]u8 = undefined;
    var out_i: usize = 0;
    for (bytes, 0..) |b, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            buf[out_i] = '-';
            out_i += 1;
        }
        buf[out_i] = hex[b >> 4];
        buf[out_i + 1] = hex[b & 0x0f];
        out_i += 2;
    }
    return alloc.dupe(u8, &buf) catch error.OutOfMemory;
}

pub fn versionOf(bytes: [16]u8) u8 {
    return (bytes[6] >> 4) & 0x0f;
}

pub fn variantName(bytes: [16]u8) []const u8 {
    const b = bytes[8];
    if ((b & 0x80) == 0) return "NCS";
    if ((b & 0xc0) == 0x80) return "RFC4122";
    if ((b & 0xe0) == 0xc0) return "Microsoft";
    return "Future";
}

/// 用 16 字节随机源构造 UUID v4（版本位置 4，变体位置 10xx）。
pub fn makeV4(random: [16]u8) [16]u8 {
    var b = random;
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    return b;
}

/// 用 Unix 毫秒时间戳 + 10 字节随机源构造 UUID v7（前 48 位大端时间戳）。
pub fn makeV7(unix_ms: u64, random: [10]u8) [16]u8 {
    var b: [16]u8 = undefined;
    b[0] = @truncate(unix_ms >> 40);
    b[1] = @truncate(unix_ms >> 32);
    b[2] = @truncate(unix_ms >> 24);
    b[3] = @truncate(unix_ms >> 16);
    b[4] = @truncate(unix_ms >> 8);
    b[5] = @truncate(unix_ms);
    b[6] = 0x70 | (random[0] & 0x0f);
    b[7] = random[1];
    b[8] = 0x80 | (random[2] & 0x3f);
    b[9] = random[3];
    b[10] = random[4];
    b[11] = random[5];
    b[12] = random[6];
    b[13] = random[7];
    b[14] = random[8];
    b[15] = random[9];
    return b;
}

const testing = std.testing;

test "uuid core: parse/format 往返与变体/版本识别" {
    const text = "550e8400-e29b-41d4-a716-446655440000";
    const bytes = try parse(text);
    try testing.expectEqual(@as(u8, 4), versionOf(bytes));
    try testing.expectEqualStrings("RFC4122", variantName(bytes));
    const out = try format(testing.allocator, bytes);
    defer testing.allocator.free(out);
    try testing.expectEqualStrings(text, out);
    const compact = try parse("550e8400e29b41d4a716446655440000");
    try testing.expectEqualSlices(u8, &bytes, &compact);
}

test "uuid core: 非法输入拒绝（长度/连字符/非 hex）" {
    try testing.expectError(error.InvalidUuid, parse(""));
    try testing.expectError(error.InvalidUuid, parse("550e8400-e29b-41d4-a716-44665544000z"));
    try testing.expectError(error.InvalidUuid, parse("550e8400e29b-41d4-a716-446655440000"));
    try testing.expectError(error.InvalidUuid, parse("550e8400-e29b-41d4-a716-4466554400001"));
}

test "uuid core: v4/v7 位布局确定性" {
    const v4 = makeV4(@splat(0xab));
    try testing.expectEqual(@as(u8, 4), versionOf(v4));
    try testing.expectEqualStrings("RFC4122", variantName(v4));
    try testing.expectEqual(@as(u8, 0xab), v4[0]);

    const v7 = makeV7(0x018f5a3d2c40, @splat(0x11));
    try testing.expectEqual(@as(u8, 7), versionOf(v7));
    try testing.expectEqualStrings("RFC4122", variantName(v7));
    try testing.expectEqualSlices(u8, &.{ 0x01, 0x8f, 0x5a, 0x3d, 0x2c, 0x40 }, v7[0..6]);
    try testing.expectEqual(@as(u8, 0x71), v7[6]);
    try testing.expectEqual(@as(u8, 0x91), v7[8]);
}
