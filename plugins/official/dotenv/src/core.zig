//! `dotenv` 官方插件核心：`.env` 解析与确定性序列化（纯 std）。
const std = @import("std");

pub const Entry = struct { key: []const u8, value: []const u8 };
pub const KV = struct { key: []const u8, value: []const u8 };

pub const Error = error{ InvalidDotenv, TooLarge, OutOfMemory };

fn isValidKey(key: []const u8) bool {
    if (key.len == 0 or key.len > 128) return false;
    if (!(std.ascii.isAlphabetic(key[0]) or key[0] == '_')) return false;
    for (key[1..]) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    }
    return true;
}

fn parseQuoted(alloc: std.mem.Allocator, raw: []const u8, quote: u8) Error![]const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    var i: usize = 1;
    var closed = false;
    while (i < raw.len) {
        const c = raw[i];
        if (quote == '"' and c == '\\' and i + 1 < raw.len) {
            i += 1;
            const esc = raw[i];
            const mapped: u8 = switch (esc) {
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                '"' => '"',
                '\\' => '\\',
                '$' => '$',
                else => esc,
            };
            try out.append(alloc, mapped);
            i += 1;
            continue;
        }
        if (c == quote) {
            closed = true;
            i += 1;
            break;
        }
        try out.append(alloc, c);
        i += 1;
    }
    if (!closed) return error.InvalidDotenv;
    const rest = std.mem.trim(u8, raw[i..], " \t");
    if (rest.len > 0 and rest[0] != '#') return error.InvalidDotenv;
    return out.toOwnedSlice(alloc);
}

fn parseValue(alloc: std.mem.Allocator, raw_in: []const u8) Error![]const u8 {
    const raw = std.mem.trim(u8, raw_in, " \t");
    if (raw.len == 0) return alloc.dupe(u8, "") catch error.OutOfMemory;
    if (raw[0] == '"' or raw[0] == '\'') return parseQuoted(alloc, raw, raw[0]);
    var end = raw.len;
    for (raw, 0..) |c, i| {
        if (c == '#' and (i == 0 or raw[i - 1] == ' ' or raw[i - 1] == '\t')) {
            end = i;
            break;
        }
    }
    const val = std.mem.trim(u8, raw[0..end], " \t");
    return alloc.dupe(u8, val) catch error.OutOfMemory;
}

/// 解析 `.env` 文本：支持 `export`、单/双引号、转义、行内注释；重复键后者覆盖前者（保持首次出现的顺序）。
pub fn parse(alloc: std.mem.Allocator, text: []const u8) Error![]Entry {
    if (text.len > 256 * 1024) return error.TooLarge;
    var entries: std.ArrayListUnmanaged(Entry) = .empty;
    errdefer entries.deinit(alloc);
    var line_no: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        line_no += 1;
        if (line_no > 10000) return error.TooLarge;
        var line = raw_line;
        if (line.len > 0 and line[line.len - 1] == '\r') line = line[0 .. line.len - 1];
        var trimmed = std.mem.trim(u8, line, " \t");
        if (trimmed.len == 0 or trimmed[0] == '#') continue;
        if (std.mem.startsWith(u8, trimmed, "export ") or std.mem.startsWith(u8, trimmed, "export\t")) {
            trimmed = std.mem.trim(u8, trimmed[7..], " \t");
        }
        const eq = std.mem.indexOfScalar(u8, trimmed, '=') orelse return error.InvalidDotenv;
        const key = std.mem.trim(u8, trimmed[0..eq], " \t");
        if (!isValidKey(key)) return error.InvalidDotenv;
        const val = try parseValue(alloc, trimmed[eq + 1 ..]);
        if (val.len > 64 * 1024) return error.TooLarge;
        var found = false;
        for (entries.items) |*e| {
            if (std.mem.eql(u8, e.key, key)) {
                e.value = val;
                found = true;
                break;
            }
        }
        if (!found) {
            if (entries.items.len >= 1000) return error.TooLarge;
            const key_copy = alloc.dupe(u8, key) catch return error.OutOfMemory;
            try entries.append(alloc, .{ .key = key_copy, .value = val });
        }
    }
    return entries.toOwnedSlice(alloc);
}

fn needsQuote(value: []const u8) bool {
    if (value.len == 0) return true;
    for (value) |c| {
        if (c <= 0x20 or c == 0x7f or c == '#' or c == '"' or c == '\'' or c == '\\' or c == '=' or c == '$' or c == '`') return true;
    }
    return false;
}

fn appendQuoted(alloc: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), value: []const u8) !void {
    try out.append(alloc, '"');
    for (value) |c| {
        switch (c) {
            '\n' => try out.appendSlice(alloc, "\\n"),
            '\r' => try out.appendSlice(alloc, "\\r"),
            '\t' => try out.appendSlice(alloc, "\\t"),
            '"' => try out.appendSlice(alloc, "\\\""),
            '\\' => try out.appendSlice(alloc, "\\\\"),
            else => try out.append(alloc, c),
        }
    }
    try out.append(alloc, '"');
}

fn kvLessThan(_: void, a: KV, b: KV) bool {
    return std.mem.order(u8, a.key, b.key) == .lt;
}

/// 按 key 字典序序列化；必要时双引号包裹并转义。
pub fn serialize(alloc: std.mem.Allocator, pairs: []const KV) Error![]u8 {
    if (pairs.len > 1000) return error.TooLarge;
    const sorted = alloc.alloc(KV, pairs.len) catch return error.OutOfMemory;
    defer alloc.free(sorted);
    for (pairs, 0..) |p, i| {
        if (!isValidKey(p.key)) return error.InvalidDotenv;
        if (p.value.len > 64 * 1024) return error.TooLarge;
        sorted[i] = p;
    }
    std.mem.sort(KV, sorted, {}, kvLessThan);
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    for (sorted) |p| {
        try out.appendSlice(alloc, p.key);
        try out.append(alloc, '=');
        if (needsQuote(p.value)) {
            try appendQuoted(alloc, &out, p.value);
        } else {
            try out.appendSlice(alloc, p.value);
        }
        try out.append(alloc, '\n');
    }
    return out.toOwnedSlice(alloc);
}

const testing = std.testing;

test "dotenv core: parse 支持注释/export/引号/转义/重复键" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        "# comment\n" ++
        "export A=1\n" ++
        "B=\"hi there\\nline2\" # inline\n" ++
        "C='literal # not comment'\n" ++
        "D=plain value # comment\n" ++
        "A=2\n";
    const entries = try parse(a, text);
    try testing.expectEqual(@as(usize, 4), entries.len);
    try testing.expectEqualStrings("A", entries[0].key);
    try testing.expectEqualStrings("2", entries[0].value);
    try testing.expectEqualStrings("hi there\nline2", entries[1].value);
    try testing.expectEqualStrings("literal # not comment", entries[2].value);
    try testing.expectEqualStrings("plain value", entries[3].value);
}

test "dotenv core: parse 非法输入拒绝" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.InvalidDotenv, parse(a, "NO_EQUALS\n"));
    try testing.expectError(error.InvalidDotenv, parse(a, "1BAD=value\n"));
    try testing.expectError(error.InvalidDotenv, parse(a, "A=\"unterminated\n"));
    try testing.expectError(error.InvalidDotenv, parse(a, "A=\"x\" trailing\n"));
}

test "dotenv core: serialize 排序与引号转义" {
    const a = testing.allocator;
    const out = try serialize(a, &.{
        .{ .key = "B", .value = "hello world" },
        .{ .key = "A", .value = "1" },
        .{ .key = "C", .value = "line\n\"q\"" },
    });
    defer a.free(out);
    try testing.expectEqualStrings("A=1\nB=\"hello world\"\nC=\"line\\n\\\"q\\\"\"\n", out);
}
