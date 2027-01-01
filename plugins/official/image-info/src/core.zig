//! `image-info` 官方插件核心：PNG / JPEG / GIF / WebP / BMP 尺寸探测（纯 std）。
const std = @import("std");

pub const Error = error{ UnsupportedFormat, InvalidImage };

pub const Probe = struct {
    format: []const u8,
    width: u32,
    height: u32,
    bytes: usize,
};

pub const max_bytes: usize = 16 * 1024 * 1024;

fn startsWith(b: []const u8, prefix: []const u8) bool {
    return b.len >= prefix.len and std.mem.eql(u8, b[0..prefix.len], prefix);
}

fn readU16BE(b: []const u8, off: usize) ?u16 {
    if (off + 2 > b.len) return null;
    return (@as(u16, b[off]) << 8) | b[off + 1];
}

fn readU16LE(b: []const u8, off: usize) ?u16 {
    if (off + 2 > b.len) return null;
    return @as(u16, b[off]) | (@as(u16, b[off + 1]) << 8);
}

fn readU32BE(b: []const u8, off: usize) ?u32 {
    if (off + 4 > b.len) return null;
    return (@as(u32, b[off]) << 24) | (@as(u32, b[off + 1]) << 16) | (@as(u32, b[off + 2]) << 8) | b[off + 3];
}

fn readU32LE(b: []const u8, off: usize) ?u32 {
    if (off + 4 > b.len) return null;
    return @as(u32, b[off]) | (@as(u32, b[off + 1]) << 8) | (@as(u32, b[off + 2]) << 16) | (@as(u32, b[off + 3]) << 24);
}

fn readU24LE(b: []const u8, off: usize) ?u32 {
    if (off + 3 > b.len) return null;
    return @as(u32, b[off]) | (@as(u32, b[off + 1]) << 8) | (@as(u32, b[off + 2]) << 16);
}

fn probePng(data: []const u8) Error!Probe {
    if (data.len < 24) return error.InvalidImage;
    if (!std.mem.eql(u8, data[12..16], "IHDR")) return error.InvalidImage;
    const w = readU32BE(data, 16) orelse return error.InvalidImage;
    const h = readU32BE(data, 20) orelse return error.InvalidImage;
    if (w == 0 or h == 0) return error.InvalidImage;
    return .{ .format = "png", .width = w, .height = h, .bytes = data.len };
}

fn probeGif(data: []const u8) Error!Probe {
    if (data.len < 10) return error.InvalidImage;
    const w = readU16LE(data, 6) orelse return error.InvalidImage;
    const h = readU16LE(data, 8) orelse return error.InvalidImage;
    if (w == 0 or h == 0) return error.InvalidImage;
    return .{ .format = "gif", .width = w, .height = h, .bytes = data.len };
}

fn probeBmp(data: []const u8) Error!Probe {
    if (data.len < 26) return error.InvalidImage;
    const dib_size = readU32LE(data, 14) orelse return error.InvalidImage;
    var w: u32 = 0;
    var h: u32 = 0;
    if (dib_size == 12) {
        w = readU16LE(data, 18) orelse return error.InvalidImage;
        h = readU16LE(data, 20) orelse return error.InvalidImage;
    } else if (dib_size >= 40) {
        const wi = readU32LE(data, 18) orelse return error.InvalidImage;
        const hi_raw = readU32LE(data, 22) orelse return error.InvalidImage;
        const wi_s: i32 = @bitCast(wi);
        const hi_s: i32 = @bitCast(hi_raw);
        if (wi_s <= 0) return error.InvalidImage;
        w = @intCast(wi_s);
        h = @intCast(if (hi_s < 0) -hi_s else hi_s);
    } else return error.InvalidImage;
    if (w == 0 or h == 0) return error.InvalidImage;
    return .{ .format = "bmp", .width = w, .height = h, .bytes = data.len };
}

fn probeWebp(data: []const u8) Error!Probe {
    if (data.len < 20) return error.InvalidImage;
    const chunk = data[12..16];
    if (std.mem.eql(u8, chunk, "VP8X")) {
        if (data.len < 30) return error.InvalidImage;
        const w = (readU24LE(data, 24) orelse return error.InvalidImage) + 1;
        const h = (readU24LE(data, 27) orelse return error.InvalidImage) + 1;
        return .{ .format = "webp", .width = w, .height = h, .bytes = data.len };
    }
    if (std.mem.eql(u8, chunk, "VP8L")) {
        if (data.len < 25) return error.InvalidImage;
        if (data[20] != 0x2f) return error.InvalidImage;
        const bits = readU32LE(data, 21) orelse return error.InvalidImage;
        const w = (bits & 0x3fff) + 1;
        const h = ((bits >> 14) & 0x3fff) + 1;
        return .{ .format = "webp", .width = w, .height = h, .bytes = data.len };
    }
    if (std.mem.eql(u8, chunk, "VP8 ")) {
        if (data.len < 30) return error.InvalidImage;
        if (data[23] != 0x9d or data[24] != 0x01 or data[25] != 0x2a) return error.InvalidImage;
        const w = (readU16LE(data, 26) orelse return error.InvalidImage) & 0x3fff;
        const h = (readU16LE(data, 28) orelse return error.InvalidImage) & 0x3fff;
        if (w == 0 or h == 0) return error.InvalidImage;
        return .{ .format = "webp", .width = w, .height = h, .bytes = data.len };
    }
    return error.InvalidImage;
}

fn probeJpeg(data: []const u8) Error!Probe {
    if (data.len < 4) return error.InvalidImage;
    var i: usize = 2;
    while (i + 1 < data.len) {
        if (data[i] != 0xff) {
            i += 1;
            continue;
        }
        while (i < data.len and data[i] == 0xff) i += 1;
        if (i >= data.len) break;
        const marker = data[i];
        i += 1;
        if (marker == 0xd8 or marker == 0xd9 or (marker >= 0xd0 and marker <= 0xd7)) continue;
        if (marker == 0xda) break;
        const seg_len = readU16BE(data, i) orelse return error.InvalidImage;
        if (seg_len < 2) return error.InvalidImage;
        const seg_end = i + seg_len;
        if (seg_end > data.len) return error.InvalidImage;
        const is_sof = (marker >= 0xc0 and marker <= 0xc3) or (marker >= 0xc5 and marker <= 0xc7) or (marker >= 0xc9 and marker <= 0xcb) or (marker >= 0xcd and marker <= 0xcf);
        if (is_sof) {
            if (seg_len < 7) return error.InvalidImage;
            const h = readU16BE(data, i + 3) orelse return error.InvalidImage;
            const w = readU16BE(data, i + 5) orelse return error.InvalidImage;
            if (w == 0 or h == 0) return error.InvalidImage;
            return .{ .format = "jpeg", .width = w, .height = h, .bytes = data.len };
        }
        i = seg_end;
    }
    return error.InvalidImage;
}

pub fn probe(data: []const u8) Error!Probe {
    if (data.len > max_bytes) return error.InvalidImage;
    if (startsWith(data, "\x89PNG\r\n\x1a\n")) return probePng(data);
    if (startsWith(data, "\xff\xd8\xff")) return probeJpeg(data);
    if (startsWith(data, "GIF87a") or startsWith(data, "GIF89a")) return probeGif(data);
    if (data.len >= 12 and startsWith(data, "RIFF") and std.mem.eql(u8, data[8..12], "WEBP")) return probeWebp(data);
    if (startsWith(data, "BM")) return probeBmp(data);
    return error.UnsupportedFormat;
}

const testing = std.testing;

test "image-info core: PNG/GIF/BMP 尺寸探测" {
    var png: [24]u8 = @splat(0);
    @memcpy(png[0..8], "\x89PNG\r\n\x1a\n");
    @memcpy(png[12..16], "IHDR");
    png[16] = 0;
    png[17] = 0;
    png[18] = 0x01;
    png[19] = 0x02; // w=258
    png[20] = 0;
    png[21] = 0;
    png[22] = 0x00;
    png[23] = 0x40; // h=64
    const p = try probe(&png);
    try testing.expectEqualStrings("png", p.format);
    try testing.expectEqual(@as(u32, 258), p.width);
    try testing.expectEqual(@as(u32, 64), p.height);

    var gif: [10]u8 = @splat(0);
    @memcpy(gif[0..6], "GIF89a");
    gif[6] = 10;
    gif[8] = 20;
    const g = try probe(&gif);
    try testing.expectEqualStrings("gif", g.format);
    try testing.expectEqual(@as(u32, 10), g.width);
    try testing.expectEqual(@as(u32, 20), g.height);

    var bmp: [26]u8 = @splat(0);
    @memcpy(bmp[0..2], "BM");
    bmp[14] = 40; // DIB header size 40
    bmp[18] = 3;
    bmp[22] = 4;
    bmp[26 - 1] = 0;
    const b = try probe(&bmp);
    try testing.expectEqualStrings("bmp", b.format);
    try testing.expectEqual(@as(u32, 3), b.width);
    try testing.expectEqual(@as(u32, 4), b.height);
}

test "image-info core: JPEG SOF 解析" {
    // SOI + APP0(len 2) + SOF0(len 9: precision 8, h=2, w=3)
    const jpeg = [_]u8{
        0xff, 0xd8,
        0xff, 0xe0,
        0x00, 0x02,
        0xff, 0xc0,
        0x00, 0x09,
        0x08, 0x00,
        0x02, 0x00,
        0x03, 0x01,
        0x01, 0x11,
        0x00, 0xff,
        0xd9,
    };
    const p = try probe(&jpeg);
    try testing.expectEqualStrings("jpeg", p.format);
    try testing.expectEqual(@as(u32, 3), p.width);
    try testing.expectEqual(@as(u32, 2), p.height);
}

test "image-info core: WebP VP8X/VP8L 与非法输入" {
    var vp8x: [30]u8 = @splat(0);
    @memcpy(vp8x[0..4], "RIFF");
    @memcpy(vp8x[8..12], "WEBP");
    @memcpy(vp8x[12..16], "VP8X");
    vp8x[24] = 9; // w=10
    vp8x[27] = 4; // h=5
    const w1 = try probe(&vp8x);
    try testing.expectEqualStrings("webp", w1.format);
    try testing.expectEqual(@as(u32, 10), w1.width);
    try testing.expectEqual(@as(u32, 5), w1.height);

    var vp8l: [25]u8 = @splat(0);
    @memcpy(vp8l[0..4], "RIFF");
    @memcpy(vp8l[8..12], "WEBP");
    @memcpy(vp8l[12..16], "VP8L");
    vp8l[20] = 0x2f;
    vp8l[21] = 0x09; // width-1 = 9, height-1 = 0
    const w2 = try probe(&vp8l);
    try testing.expectEqual(@as(u32, 10), w2.width);
    try testing.expectEqual(@as(u32, 1), w2.height);

    try testing.expectError(error.UnsupportedFormat, probe("hello world"));
    try testing.expectError(error.InvalidImage, probe("\x89PNG\r\n\x1a\nshort"));
}
