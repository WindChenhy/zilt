//! `template` 官方插件核心：`{{a.b}}` 占位符渲染、缺失跟踪与 HTML 转义（纯 std）。
const std = @import("std");

pub const Error = error{ InvalidTemplate, MissingVariable, TooLarge, OutOfMemory };

pub const RenderResult = struct {
    text: []u8,
    missing: []const []const u8,
};

pub const max_template: usize = 64 * 1024;
pub const max_output: usize = 256 * 1024;

fn htmlEscape(alloc: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), text: []const u8) !void {
    for (text) |c| {
        switch (c) {
            '&' => try out.appendSlice(alloc, "&amp;"),
            '<' => try out.appendSlice(alloc, "&lt;"),
            '>' => try out.appendSlice(alloc, "&gt;"),
            '"' => try out.appendSlice(alloc, "&quot;"),
            '\'' => try out.appendSlice(alloc, "&#39;"),
            else => try out.append(alloc, c),
        }
    }
}

fn validPath(path: []const u8) bool {
    if (path.len == 0 or path.len > 128) return false;
    var it = std.mem.splitScalar(u8, path, '.');
    while (it.next()) |seg| {
        if (seg.len == 0) return false;
        for (seg) |c| {
            if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-')) return false;
        }
    }
    return true;
}

const Tag = struct { start: usize, end: usize, path: []const u8 };

/// 扫描第一个 `{{ ... }}` 标签；无标签返回 null。
fn nextTag(alloc: std.mem.Allocator, text: []const u8, from: usize) Error!?Tag {
    const open = std.mem.indexOfPos(u8, text, from, "{{") orelse return null;
    const close_rel = std.mem.indexOfPos(u8, text, open + 2, "}}") orelse return error.InvalidTemplate;
    const raw = std.mem.trim(u8, text[open + 2 .. close_rel], " \t\r\n");
    if (!validPath(raw)) return error.InvalidTemplate;
    const path = try alloc.dupe(u8, raw);
    return .{ .start = open, .end = close_rel + 2, .path = path };
}

fn lookup(data: std.json.Value, path: []const u8) ?std.json.Value {
    if (data != .object) return null;
    var cur = data;
    var it = std.mem.splitScalar(u8, path, '.');
    while (it.next()) |seg| {
        if (cur != .object) return null;
        cur = cur.object.get(seg) orelse return null;
    }
    return cur;
}

fn valueToText(alloc: std.mem.Allocator, v: std.json.Value) Error![]const u8 {
    return switch (v) {
        .string => |s| s,
        .integer => |i| try std.fmt.allocPrint(alloc, "{d}", .{i}),
        .float => |f| try std.fmt.allocPrint(alloc, "{d}", .{f}),
        .bool => |b| if (b) "true" else "false",
        .null => "",
        else => std.json.Stringify.valueAlloc(alloc, v, .{}) catch return error.OutOfMemory,
    };
}

fn appendMissing(alloc: std.mem.Allocator, list: *std.ArrayListUnmanaged([]const u8), path: []const u8) !void {
    for (list.items) |p| if (std.mem.eql(u8, p, path)) return;
    try list.append(alloc, try alloc.dupe(u8, path));
}

pub fn render(alloc: std.mem.Allocator, template: []const u8, data: std.json.Value, strict: bool, escape_html: bool) Error!RenderResult {
    if (template.len > max_template) return error.TooLarge;
    if (data != .object) return error.InvalidTemplate;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    var missing: std.ArrayListUnmanaged([]const u8) = .empty;
    var pos: usize = 0;
    while (try nextTag(alloc, template, pos)) |tag| {
        try out.appendSlice(alloc, template[pos..tag.start]);
        if (out.items.len > max_output) return error.TooLarge;
        if (lookup(data, tag.path)) |v| {
            const text = try valueToText(alloc, v);
            if (escape_html) {
                try htmlEscape(alloc, &out, text);
            } else {
                try out.appendSlice(alloc, text);
            }
        } else {
            if (strict) return error.MissingVariable;
            try appendMissing(alloc, &missing, tag.path);
        }
        if (out.items.len > max_output) return error.TooLarge;
        pos = tag.end;
    }
    try out.appendSlice(alloc, template[pos..]);
    if (out.items.len > max_output) return error.TooLarge;
    return .{ .text = try out.toOwnedSlice(alloc), .missing = try missing.toOwnedSlice(alloc) };
}

fn strLessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

pub fn placeholders(alloc: std.mem.Allocator, template: []const u8) Error![]const []const u8 {
    if (template.len > max_template) return error.TooLarge;
    var list: std.ArrayListUnmanaged([]const u8) = .empty;
    var pos: usize = 0;
    while (try nextTag(alloc, template, pos)) |tag| {
        try appendMissing(alloc, &list, tag.path);
        pos = tag.end;
    }
    std.mem.sort([]const u8, list.items, {}, strLessThan);
    return list.toOwnedSlice(alloc);
}

const testing = std.testing;

fn parseData(a: std.mem.Allocator, text: []const u8) !std.json.Value {
    const p = try std.json.parseFromSlice(std.json.Value, a, text, .{});
    return p.value;
}

test "template core: 变量插值/嵌套路径/缺失与严格模式" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try parseData(a, "{\"name\":\"Zilt\",\"user\":{\"age\":3}}");
    const res = try render(a, "Hi {{ name }}, age {{user.age}}, {{missing}}", data, false, false);
    try testing.expectEqualStrings("Hi Zilt, age 3, ", res.text);
    try testing.expectEqual(@as(usize, 1), res.missing.len);
    try testing.expectEqualStrings("missing", res.missing[0]);
    try testing.expectError(error.MissingVariable, render(a, "{{nope}}", data, true, false));
}

test "template core: HTML 转义与 placeholders 排序" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try parseData(a, "{\"x\":\"<a&\\\"'>\"}");
    const res = try render(a, "{{x}}", data, false, true);
    try testing.expectEqualStrings("&lt;a&amp;&quot;&#39;&gt;", res.text);
    const list = try placeholders(a, "{{b}} {{a}} {{b}}");
    try testing.expectEqual(@as(usize, 2), list.len);
    try testing.expectEqualStrings("a", list[0]);
    try testing.expectEqualStrings("b", list[1]);
}

test "template core: 非法模板拒绝" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.InvalidTemplate, placeholders(a, "hello {{unclosed"));
    try testing.expectError(error.InvalidTemplate, placeholders(a, "{{}}"));
    try testing.expectError(error.InvalidTemplate, placeholders(a, "{{a..b}}"));
    try testing.expectError(error.InvalidTemplate, placeholders(a, "{{a b}}"));
}
