//! `path-tools` 官方插件核心：跨平台路径规范化 / 拆分 / 文件名清洗 / 安全相对路径检查（纯 std）。
const std = @import("std");

pub const Style = enum { posix, windows };

pub const SplitResult = struct {
    dir: []const u8,
    base: []const u8,
    stem: []const u8,
    ext: []const u8,
};

fn isSep(c: u8, style: Style) bool {
    return c == '/' or (style == .windows and c == '\\');
}

fn hasControl(s: []const u8) bool {
    for (s) |c| if (c < 0x20 or c == 0x7f) return true;
    return false;
}

pub fn split(path: []const u8, style: Style) SplitResult {
    var cut: ?usize = null;
    var i = path.len;
    while (i > 0) {
        i -= 1;
        if (isSep(path[i], style)) {
            cut = i;
            break;
        }
    }
    var dir: []const u8 = "";
    var base: []const u8 = path;
    if (cut) |c| {
        base = path[c + 1 ..];
        if (c == 0) {
            dir = path[0..1];
        } else {
            // 去掉分隔符前的冗余尾部分隔符（`a//b` → dir `a`）
            var end = c;
            while (end > 0 and isSep(path[end - 1], style)) end -= 1;
            dir = if (end == 0 and c > 0 and isSep(path[0], style)) path[0..1] else path[0..end];
        }
    }
    var stem = base;
    var ext: []const u8 = "";
    if (base.len > 1) {
        var j = base.len;
        while (j > 1) {
            j -= 1;
            if (base[j] == '.') {
                ext = base[j..];
                stem = base[0..j];
                break;
            }
        }
    }
    return .{ .dir = dir, .base = base, .stem = stem, .ext = ext };
}

pub const NormalizeError = error{ InvalidPath, OutOfMemory };

/// 规范化路径：解析 `.`/`..`、折叠重复分隔符。POSIX 保留反斜杠为普通字符；
/// Windows 同时识别 `/` 与 `\`，输出统一使用 `\` 并保留盘符前缀。
pub fn normalize(alloc: std.mem.Allocator, path: []const u8, style: Style) NormalizeError![]u8 {
    if (path.len == 0 or path.len > 1024 or hasControl(path)) return error.InvalidPath;

    var rest = path;
    var drive: []const u8 = "";
    if (style == .windows and rest.len >= 2 and std.ascii.isAlphabetic(rest[0]) and rest[1] == ':') {
        drive = rest[0..2];
        rest = rest[2..];
    }
    const absolute = rest.len > 0 and isSep(rest[0], style);
    var prefix_root = absolute;
    if (style == .windows and drive.len == 2 and rest.len > 0 and isSep(rest[0], style)) prefix_root = true;

    var segs: std.ArrayListUnmanaged([]const u8) = .empty;
    defer segs.deinit(alloc);
    var it = std.mem.tokenizeAny(u8, rest, if (style == .windows) "/\\" else "/");
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            if (segs.items.len > 0 and !std.mem.eql(u8, segs.items[segs.items.len - 1], "..")) {
                _ = segs.pop();
            } else if (!absolute and drive.len == 0) {
                try segs.append(alloc, "..");
            }
            continue;
        }
        try segs.append(alloc, seg);
    }

    const sep: u8 = if (style == .windows) '\\' else '/';
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    if (drive.len > 0) try out.appendSlice(alloc, drive);
    if (absolute) try out.append(alloc, sep);
    if (segs.items.len == 0) {
        if (drive.len > 0) {
            try out.append(alloc, sep);
        } else if (!absolute) {
            try out.append(alloc, '.');
        }
        return out.toOwnedSlice(alloc);
    }
    for (segs.items, 0..) |seg, idx| {
        if (idx != 0) try out.append(alloc, sep);
        try out.appendSlice(alloc, seg);
    }
    return out.toOwnedSlice(alloc);
}

/// 清洗文件名：去掉路径前缀，替换非法字符，拒绝 `.`/`..` 并限制长度。
pub fn sanitizeFilename(alloc: std.mem.Allocator, name: []const u8, replacement: []const u8) ![]u8 {
    if (name.len == 0 or name.len > 1024) return error.InvalidPath;
    var base = name;
    var last: ?usize = null;
    for (name, 0..) |c, i| if (c == '/' or c == '\\') {
        last = i;
    };
    if (last) |idx| base = name[idx + 1 ..];

    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(alloc);
    const illegal = "<>:\"|?*";
    for (base) |c| {
        const bad = c < 0x20 or c == 0x7f or std.mem.indexOfScalar(u8, illegal, c) != null;
        if (bad) {
            try out.appendSlice(alloc, replacement);
        } else {
            try out.append(alloc, c);
        }
    }
    // 去掉尾部空格与点；开头空格也去掉，避免 Windows 隐藏/歧义文件名。
    var start: usize = 0;
    while (start < out.items.len and out.items[start] == ' ') start += 1;
    var end = out.items.len;
    while (end > start and (out.items[end - 1] == ' ' or out.items[end - 1] == '.')) end -= 1;
    var result = out.items[start..end];
    if (result.len == 0 or std.mem.eql(u8, result, ".") or std.mem.eql(u8, result, "..")) {
        return alloc.dupe(u8, "file") catch error.OutOfMemory;
    }
    if (result.len > 120) result = result[0..120];
    return alloc.dupe(u8, result) catch error.OutOfMemory;
}

pub const SafeCheck = struct {
    safe: bool,
    reason: ?[]const u8,
};

pub fn isSafeRelative(path: []const u8) SafeCheck {
    if (path.len == 0) return .{ .safe = false, .reason = "empty" };
    if (path.len > 1024) return .{ .safe = false, .reason = "too_long" };
    if (hasControl(path)) return .{ .safe = false, .reason = "control_char" };
    if (path[0] == '/') return .{ .safe = false, .reason = "absolute" };
    if (std.mem.indexOfScalar(u8, path, '\\') != null) return .{ .safe = false, .reason = "backslash" };
    if (path.len >= 2 and std.ascii.isAlphabetic(path[0]) and path[1] == ':') {
        return .{ .safe = false, .reason = "drive" };
    }
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0) return .{ .safe = false, .reason = "empty_segment" };
        if (std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) {
            return .{ .safe = false, .reason = "dot_segment" };
        }
    }
    return .{ .safe = true, .reason = null };
}

const testing = std.testing;

test "path-tools core: split 提取目录/文件名/扩展名" {
    const a = testing.allocator;
    const r = split("dir/file.tar.gz", .posix);
    try testing.expectEqualStrings("dir", r.dir);
    try testing.expectEqualStrings("file.tar.gz", r.base);
    try testing.expectEqualStrings("file.tar", r.stem);
    try testing.expectEqualStrings(".gz", r.ext);
    const hidden = split("/home/.bashrc", .posix);
    try testing.expectEqualStrings("", hidden.ext);
    try testing.expectEqualStrings(".bashrc", hidden.stem);
    const win = split("C:\\tmp\\a.txt", .windows);
    try testing.expectEqualStrings("C:\\tmp", win.dir);
    try testing.expectEqualStrings("a", win.stem);
    try testing.expectEqualStrings(".txt", win.ext);
    _ = a;
}

test "path-tools core: normalize 解析点段与重复分隔符" {
    const a = testing.allocator;
    const p1 = try normalize(a, "/a//b/./c/../d", .posix);
    defer a.free(p1);
    try testing.expectEqualStrings("/a/b/d", p1);
    const p2 = try normalize(a, "../../x/y/../z", .posix);
    defer a.free(p2);
    try testing.expectEqualStrings("../../x/z", p2);
    const p3 = try normalize(a, "C:/Users/../Windows//Tmp/./", .windows);
    defer a.free(p3);
    try testing.expectEqualStrings("C:\\Windows\\Tmp", p3);
    try testing.expectError(error.InvalidPath, normalize(a, "", .posix));
    try testing.expectError(error.InvalidPath, normalize(a, "bad\x00path", .posix));
}

test "path-tools core: sanitizeFilename 清洗非法字符与尾部点空格" {
    const a = testing.allocator;
    const n1 = try sanitizeFilename(a, "../dir/a<b>:c?.txt ", "_");
    defer a.free(n1);
    try testing.expectEqualStrings("a_b__c_.txt", n1);
    const n2 = try sanitizeFilename(a, "...", "_");
    defer a.free(n2);
    try testing.expectEqualStrings("file", n2);
    const n3 = try sanitizeFilename(a, "报告 2026.txt", "_");
    defer a.free(n3);
    try testing.expectEqualStrings("报告 2026.txt", n3);
}

test "path-tools core: isSafeRelative 拒绝逃逸与绝对路径" {
    try testing.expect(isSafeRelative("a/b.txt").safe);
    try testing.expect(!isSafeRelative("../a").safe);
    try testing.expect(!isSafeRelative("/etc/passwd").safe);
    try testing.expect(!isSafeRelative("C:/x").safe);
    try testing.expect(!isSafeRelative("a\\b").safe);
    try testing.expect(!isSafeRelative("a//b").safe);
    try testing.expectEqualStrings("dot_segment", isSafeRelative("a/./b").reason.?);
}
