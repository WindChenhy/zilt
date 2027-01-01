//! `notes` 官方插件核心：笔记名规范化与全文匹配（纯 std）。
const std = @import("std");

pub const Error = error{ InvalidName, TooLarge, OutOfMemory };

pub const max_content_bytes: usize = 256 * 1024;

/// 规范化笔记名：允许 `[A-Za-z0-9_-]`（可选 `.md` 后缀），固定映射到 `notes/<name>.md`。
pub fn normalizePath(alloc: std.mem.Allocator, raw: []const u8) Error![]u8 {
    if (raw.len == 0 or raw.len > 80) return error.InvalidName;
    var base = raw;
    if (std.mem.endsWith(u8, raw, ".md") and raw.len > 3) base = raw[0 .. raw.len - 3];
    if (base.len == 0 or base.len > 64) return error.InvalidName;
    for (base, 0..) |c, i| {
        const ok = std.ascii.isAlphanumeric(c) or c == '-' or c == '_';
        if (!ok) return error.InvalidName;
        if (i == 0 and !std.ascii.isAlphanumeric(c)) return error.InvalidName;
    }
    return std.fmt.allocPrint(alloc, "notes/{s}.md", .{base}) catch error.OutOfMemory;
}

pub const Match = struct {
    line: usize,
    text: []const u8,
};

fn lower(c: u8) u8 {
    return std.ascii.toLower(c);
}

pub fn indexOfIgnoreCase(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0 or needle.len > haystack.len) return null;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var ok = true;
        for (needle, 0..) |nc, j| {
            if (lower(haystack[i + j]) != lower(nc)) {
                ok = false;
                break;
            }
        }
        if (ok) return i;
    }
    return null;
}

/// 在笔记内容中按行做大小写不敏感子串匹配（最多返回 `limit` 条）。
pub fn searchContent(alloc: std.mem.Allocator, content: []const u8, query: []const u8, limit: usize) Error![]Match {
    var out: std.ArrayListUnmanaged(Match) = .empty;
    if (query.len == 0 or query.len > 128) return error.InvalidName;
    if (content.len > max_content_bytes) return error.TooLarge;
    var line_no: usize = 0;
    var it = std.mem.splitScalar(u8, content, '\n');
    while (it.next()) |raw_line| {
        line_no += 1;
        var line = raw_line;
        if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
        if (indexOfIgnoreCase(line, query) != null) {
            if (out.items.len >= limit) break;
            const text = if (line.len > 240) line[0..240] else line;
            try out.append(alloc, .{ .line = line_no, .text = try alloc.dupe(u8, text) });
        }
    }
    return out.toOwnedSlice(alloc);
}

const testing = std.testing;

test "notes core: 笔记名白名单与规范化" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try normalizePath(a, "my-note_1");
    try testing.expectEqualStrings("notes/my-note_1.md", p);
    const p2 = try normalizePath(a, "todo.md");
    try testing.expectEqualStrings("notes/todo.md", p2);
    try testing.expectError(error.InvalidName, normalizePath(a, "../escape"));
    try testing.expectError(error.InvalidName, normalizePath(a, "a/b"));
    try testing.expectError(error.InvalidName, normalizePath(a, "bad name"));
    try testing.expectError(error.InvalidName, normalizePath(a, ""));
}

test "notes core: 行匹配大小写不敏感与 limit" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const matches = try searchContent(a, "Alpha\nbeta ZILT\ngamma zilt zilt\n", "zilt", 2);
    try testing.expectEqual(@as(usize, 2), matches.len);
    try testing.expectEqual(@as(usize, 2), matches[0].line);
    try testing.expectEqualStrings("beta ZILT", matches[0].text);
    try testing.expectEqual(@as(usize, 3), matches[1].line);
    try testing.expectError(error.InvalidName, searchContent(a, "x", "", 5));
}
