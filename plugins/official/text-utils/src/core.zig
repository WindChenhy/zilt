//! `text-utils` 官方插件核心：文本统计 / 命名转换 / slug / 安全截断（纯 std）。
const std = @import("std");

pub const Stats = struct {
    bytes: usize,
    chars: usize,
    words: usize,
    lines: usize,
};

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0b or c == 0x0c;
}

pub fn countCodepoints(text: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        i += @min(@as(usize, len), text.len - i);
        n += 1;
    }
    return n;
}

pub fn stats(text: []const u8) Stats {
    var words: usize = 0;
    var in_word = false;
    for (text) |c| {
        if (isSpace(c)) {
            in_word = false;
        } else if (!in_word) {
            in_word = true;
            words += 1;
        }
    }
    var lines: usize = 0;
    if (text.len > 0) {
        for (text) |c| if (c == '\n') {
            lines += 1;
        };
        if (text[text.len - 1] != '\n') lines += 1;
    }
    return .{
        .bytes = text.len,
        .chars = countCodepoints(text),
        .words = words,
        .lines = lines,
    };
}

pub const CaseMode = enum { lower, upper, title, snake, kebab, camel, pascal };

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c);
}

pub fn transformCase(alloc: std.mem.Allocator, text: []const u8, mode: CaseMode) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    switch (mode) {
        .lower => {
            try out.ensureTotalCapacity(alloc, text.len);
            for (text) |c| out.appendAssumeCapacity(std.ascii.toLower(c));
        },
        .upper => {
            try out.ensureTotalCapacity(alloc, text.len);
            for (text) |c| out.appendAssumeCapacity(std.ascii.toUpper(c));
        },
        .title => {
            var at_word_start = true;
            try out.ensureTotalCapacity(alloc, text.len);
            for (text) |c| {
                if (isSpace(c)) {
                    out.appendAssumeCapacity(c);
                    at_word_start = true;
                } else {
                    out.appendAssumeCapacity(if (at_word_start) std.ascii.toUpper(c) else std.ascii.toLower(c));
                    at_word_start = false;
                }
            }
        },
        .snake, .kebab, .camel, .pascal => {
            var first = true;
            var i: usize = 0;
            while (i < text.len) {
                while (i < text.len and !isWordChar(text[i])) i += 1;
                const start = i;
                while (i < text.len and isWordChar(text[i])) i += 1;
                if (i == start) break;
                const word = text[start..i];
                if (mode == .snake or mode == .kebab) {
                    if (!first) try out.append(alloc, if (mode == .snake) '_' else '-');
                    for (word) |c| try out.append(alloc, std.ascii.toLower(c));
                } else {
                    const capitalize_first = mode == .pascal or !first;
                    for (word, 0..) |c, wi| {
                        const ch = if (wi == 0 and capitalize_first) std.ascii.toUpper(c) else std.ascii.toLower(c);
                        try out.append(alloc, ch);
                    }
                }
                first = false;
            }
        },
    }
    return out.toOwnedSlice(alloc);
}

pub fn slugify(alloc: std.mem.Allocator, text: []const u8, separator: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    var pending_sep = false;
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c)) {
            if (pending_sep and out.items.len > 0) try out.appendSlice(alloc, separator);
            pending_sep = false;
            try out.append(alloc, std.ascii.toLower(c));
        } else {
            pending_sep = true;
        }
    }
    return out.toOwnedSlice(alloc);
}

pub fn prefixByCodepoints(text: []const u8, max_cp: usize) []const u8 {
    var i: usize = 0;
    var n: usize = 0;
    while (i < text.len and n < max_cp) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        i += @min(@as(usize, len), text.len - i);
        n += 1;
    }
    return text[0..i];
}

pub const Truncated = struct { text: []u8, truncated: bool };

pub fn truncate(alloc: std.mem.Allocator, text: []const u8, max_cp: usize, suffix: []const u8) !Truncated {
    const total = countCodepoints(text);
    if (total <= max_cp) return .{ .text = try alloc.dupe(u8, text), .truncated = false };
    const suffix_cp = countCodepoints(suffix);
    const prefix_cp = if (max_cp > suffix_cp) max_cp - suffix_cp else max_cp;
    const head = prefixByCodepoints(text, prefix_cp);
    const use_suffix = max_cp > suffix_cp;
    const out = alloc.alloc(u8, head.len + (if (use_suffix) suffix.len else 0)) catch return error.OutOfMemory;
    @memcpy(out[0..head.len], head);
    if (use_suffix) @memcpy(out[head.len..], suffix);
    return .{ .text = out, .truncated = true };
}

const testing = std.testing;

test "text-utils core: stats 统计（含 Unicode 与行数）" {
    const s = stats("hello world\n");
    try testing.expectEqual(@as(usize, 12), s.bytes);
    try testing.expectEqual(@as(usize, 12), s.chars);
    try testing.expectEqual(@as(usize, 2), s.words);
    try testing.expectEqual(@as(usize, 1), s.lines);
    const u = stats("你好 世界");
    try testing.expectEqual(@as(usize, 13), u.bytes);
    try testing.expectEqual(@as(usize, 5), u.chars);
    try testing.expectEqual(@as(usize, 2), u.words);
    try testing.expectEqual(@as(usize, 0), stats("").lines);
}

test "text-utils core: 命名转换与 slugify" {
    const a = testing.allocator;
    const snake = try transformCase(a, "Hello World_Foo-Bar", .snake);
    defer a.free(snake);
    try testing.expectEqualStrings("hello_world_foo_bar", snake);
    const camel = try transformCase(a, "hello world_foo", .camel);
    defer a.free(camel);
    try testing.expectEqualStrings("helloWorldFoo", camel);
    const pascal = try transformCase(a, "hello world_foo", .pascal);
    defer a.free(pascal);
    try testing.expectEqualStrings("HelloWorldFoo", pascal);
    const slug = try slugify(a, "Hello, Zilt World! 2026", "-");
    defer a.free(slug);
    try testing.expectEqualStrings("hello-zilt-world-2026", slug);
}

test "text-utils core: 安全截断不破坏 UTF-8" {
    const a = testing.allocator;
    const t = try truncate(a, "你好世界abc", 6, "...");
    defer a.free(t.text);
    try testing.expect(t.truncated);
    try testing.expectEqualStrings("你好世...", t.text);
    const same = try truncate(a, "abc", 5, "...");
    defer a.free(same.text);
    try testing.expect(!same.truncated);
    try testing.expectEqualStrings("abc", same.text);
    const tight = try truncate(a, "你好世界", 2, "...");
    defer a.free(tight.text);
    try testing.expectEqualStrings("你好", tight.text);
}
