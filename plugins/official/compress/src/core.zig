//! `compress` 官方插件核心：gzip 压缩 / 解压（有界）与相对路径校验（纯 std）。
const std = @import("std");

pub const Error = error{ TooLarge, InvalidGzip, InvalidPath, OutOfMemory };

pub const max_input_bytes: usize = 4 * 1024 * 1024;
pub const max_output_bytes: usize = 8 * 1024 * 1024;

pub fn gzipCompress(alloc: std.mem.Allocator, raw: []const u8) Error![]u8 {
    if (raw.len > max_input_bytes) return error.TooLarge;
    var aw: std.Io.Writer.Allocating = .init(alloc);
    errdefer aw.deinit();
    aw.ensureTotalCapacity(256) catch return error.OutOfMemory;
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var comp = std.compress.flate.Compress.init(&aw.writer, &window, .gzip, .default) catch return error.OutOfMemory;
    comp.writer.writeAll(raw) catch return error.OutOfMemory;
    comp.finish() catch return error.OutOfMemory;
    return aw.toOwnedSlice() catch error.OutOfMemory;
}

/// 解压 gzip，输出上限 `max_output_bytes`；超限返回 TooLarge（防 gzip 炸弹）。
pub fn gunzipLimited(alloc: std.mem.Allocator, gz: []const u8) Error![]u8 {
    if (gz.len > max_input_bytes) return error.TooLarge;
    if (gz.len < 10) return error.InvalidGzip;
    if (gz[0] != 0x1f or gz[1] != 0x8b) return error.InvalidGzip;
    const cap = max_output_bytes + 1;
    const out = alloc.alloc(u8, cap) catch return error.OutOfMemory;
    errdefer alloc.free(out);
    var in: std.Io.Reader = .fixed(gz);
    var dec = std.compress.flate.Decompress.init(&in, .gzip, &.{});
    var ow: std.Io.Writer = .fixed(out);
    const n = dec.reader.streamRemaining(&ow) catch {
        if (ow.end >= max_output_bytes) return error.TooLarge;
        return error.InvalidGzip;
    };
    if (n != ow.end) return error.InvalidGzip;
    if (n > max_output_bytes) return error.TooLarge;
    return alloc.realloc(out, n) catch error.OutOfMemory;
}

fn hasControl(s: []const u8) bool {
    for (s) |c| if (c < 0x20 or c == 0x7f) return true;
    return false;
}

/// 校验 appData 内的安全相对路径（拒绝 ..、绝对路径、盘符、反斜杠与控制字符）。
pub fn validateRelPath(path: []const u8) Error!void {
    if (path.len == 0 or path.len > 200) return error.InvalidPath;
    if (hasControl(path)) return error.InvalidPath;
    if (path[0] == '/') return error.InvalidPath;
    if (std.mem.indexOfScalar(u8, path, '\\') != null) return error.InvalidPath;
    if (path.len >= 2 and std.ascii.isAlphabetic(path[0]) and path[1] == ':') return error.InvalidPath;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return error.InvalidPath;
    }
}

const testing = std.testing;

test "compress core: gzip 往返与压缩" {
    const a = testing.allocator;
    const raw = "hello zilt compress plugin hello zilt compress plugin hello zilt compress plugin hello zilt compress plugin hello zilt compress plugin hello zilt compress plugin hello zilt compress plugin hello zilt compress plugin hello zilt compress plugin hello zilt compress plugin ";
    const gz = try gzipCompress(a, raw);
    defer a.free(gz);
    try testing.expect(gz.len > 10 and gz.len < raw.len);
    try testing.expectEqual(@as(u8, 0x1f), gz[0]);
    try testing.expectEqual(@as(u8, 0x8b), gz[1]);
    const back = try gunzipLimited(a, gz);
    defer a.free(back);
    try testing.expectEqualStrings(raw, back);
}

test "compress core: 非法 gzip 与超限拒绝" {
    const a = testing.allocator;
    try testing.expectError(error.InvalidGzip, gunzipLimited(a, "not gzip data"));
    try testing.expectError(error.InvalidGzip, gunzipLimited(a, "\x1f\x8b" ++ "badbadbadbad"));
    const big = try a.alloc(u8, max_input_bytes + 1);
    defer a.free(big);
    @memset(big, 'a');
    try testing.expectError(error.TooLarge, gzipCompress(a, big));
}

test "compress core: 相对路径校验" {
    try validateRelPath("notes/a.txt.gz");
    try testing.expectError(error.InvalidPath, validateRelPath("../escape"));
    try testing.expectError(error.InvalidPath, validateRelPath("/abs"));
    try testing.expectError(error.InvalidPath, validateRelPath("C:/x"));
    try testing.expectError(error.InvalidPath, validateRelPath("a\\b"));
    try testing.expectError(error.InvalidPath, validateRelPath("a//b"));
}
