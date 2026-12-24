//! v0.13.4：热重载状态保留的纯逻辑契约（零 IO）。
//! 前端 `frontend/dev_state.js` 在 dev 重建后恢复 tab / 滚动 / 焦点 / 输入草稿；
//! 本模块定义状态 schema 上限、键净化与合并策略，供单测与文档同源校验。

const std = @import("std");

pub const STORAGE_KEY = "zilt.dev.state.v1";
pub const SCHEMA_VERSION: u32 = 1;
pub const MAX_BYTES: usize = 64 * 1024;
pub const MAX_ENTRIES: usize = 100;
pub const MAX_KEY_LEN: usize = 128;
pub const MAX_VALUE_LEN: usize = 4096;

pub const Error = error{
    InvalidJson,
    InvalidSchema,
    TooLarge,
    TooManyEntries,
    InvalidKey,
};

pub const State = struct {
    version: u32 = SCHEMA_VERSION,
    active_tab: []const u8 = "",
    scroll: []const Entry = &.{},
    focus: ?[]const u8 = null,
    selection: ?Selection = null,
    drafts: []const Entry = &.{},
};

pub const Entry = struct {
    key: []const u8,
    value: []const u8,
};

pub const Selection = struct {
    start: u32,
    end: u32,
};

/// 键净化：只允许 ASCII 字母/数字/`_` /`-` /`.` /`:` /`#`，长度 1..MAX_KEY_LEN。
pub fn validKey(key: []const u8) bool {
    if (key.len == 0 or key.len > MAX_KEY_LEN) return false;
    for (key) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-' and c != '.' and c != ':' and c != '#') return false;
    }
    return true;
}

fn strField(v: std.json.Value) ?[]const u8 {
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

pub fn freeEntries(alloc: std.mem.Allocator, entries: []const Entry) void {
    for (entries) |e| {
        alloc.free(e.key);
        alloc.free(e.value);
    }
    alloc.free(entries);
}

fn parseEntries(alloc: std.mem.Allocator, arr: std.json.Value, count: *usize) Error![]const Entry {
    if (arr != .array) return error.InvalidSchema;
    var out: std.ArrayListUnmanaged(Entry) = .empty;
    errdefer {
        for (out.items) |e| { alloc.free(e.key); alloc.free(e.value); }
        out.deinit(alloc);
    }
    for (arr.array.items) |item| {
        if (item != .object) return error.InvalidSchema;
        const key = strField(item.object.get("key") orelse return error.InvalidSchema) orelse return error.InvalidSchema;
        const value = strField(item.object.get("value") orelse return error.InvalidSchema) orelse return error.InvalidSchema;
        if (!validKey(key)) return error.InvalidKey;
        if (value.len > MAX_VALUE_LEN) return error.TooLarge;
        count.* += 1;
        if (count.* > MAX_ENTRIES) return error.TooManyEntries;
        const k = alloc.dupe(u8, key) catch return error.TooLarge;
        errdefer alloc.free(k);
        const v = alloc.dupe(u8, value) catch return error.TooLarge;
        errdefer alloc.free(v);
        out.append(alloc, .{ .key = k, .value = v }) catch return error.TooLarge;
    }
    return out.toOwnedSlice(alloc) catch error.TooLarge;
}

/// 解析并校验 dev 状态 JSON（严格版本与上限，拒绝非法键与超大载荷）。
pub fn parse(alloc: std.mem.Allocator, text: []const u8) Error!State {
    if (text.len > MAX_BYTES) return error.TooLarge;
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, text, .{}) catch return error.InvalidJson;
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidSchema;
    const root = parsed.value.object;
    const version_v = root.get("version") orelse return error.InvalidSchema;
    const version: u32 = switch (version_v) {
        .integer => |n| if (n >= 0 and n <= std.math.maxInt(u32)) @intCast(n) else return error.InvalidSchema,
        else => return error.InvalidSchema,
    };
    if (version != SCHEMA_VERSION) return error.InvalidSchema;
    var entries_count: usize = 0;
    const active_tab = if (root.get("activeTab")) |v| (strField(v) orelse return error.InvalidSchema) else "";
    if (active_tab.len > 0 and !validKey(active_tab)) return error.InvalidKey;
    const focus = if (root.get("focus")) |v| blk: {
        if (v == .null) break :blk null;
        const s = strField(v) orelse return error.InvalidSchema;
        if (!validKey(s)) return error.InvalidKey;
        break :blk s;
    } else null;
    var selection: ?Selection = null;
    if (root.get("selection")) |sv| {
        if (sv != .null) {
            if (sv != .object) return error.InvalidSchema;
            const start = sv.object.get("start") orelse return error.InvalidSchema;
            const end = sv.object.get("end") orelse return error.InvalidSchema;
            if (start != .integer or end != .integer or start.integer < 0 or end.integer < 0 or
                start.integer > std.math.maxInt(u32) or end.integer > std.math.maxInt(u32)) return error.InvalidSchema;
            selection = .{ .start = @intCast(start.integer), .end = @intCast(end.integer) };
        }
    }
    const tab_dup = alloc.dupe(u8, active_tab) catch return error.TooLarge;
    errdefer alloc.free(tab_dup);
    const focus_dup = if (focus) |f| (alloc.dupe(u8, f) catch return error.TooLarge) else null;
    errdefer if (focus_dup) |f| alloc.free(f);
    const scroll = if (root.get("scroll")) |v| try parseEntries(alloc, v, &entries_count) else &.{};
    errdefer freeEntries(alloc, scroll);
    const drafts = if (root.get("drafts")) |v| try parseEntries(alloc, v, &entries_count) else &.{};
    errdefer freeEntries(alloc, drafts);
    return .{
        .version = version,
        .active_tab = tab_dup,
        .scroll = scroll,
        .focus = focus_dup,
        .selection = selection,
        .drafts = drafts,
    };
}

/// 合并两次快照：新快照的非空字段覆盖旧值，空字段沿用旧值（用于重建瞬间的部分写入）。
pub fn merge(base: State, incoming: State) State {
    return .{
        .version = SCHEMA_VERSION,
        .active_tab = if (incoming.active_tab.len > 0) incoming.active_tab else base.active_tab,
        .scroll = if (incoming.scroll.len > 0) incoming.scroll else base.scroll,
        .focus = incoming.focus orelse base.focus,
        .selection = incoming.selection orelse base.selection,
        .drafts = if (incoming.drafts.len > 0) incoming.drafts else base.drafts,
    };
}

test "dev_state: 键净化与上限" {
    try std.testing.expect(validKey("tab:settings#1"));
    try std.testing.expect(validKey("input.search-box"));
    try std.testing.expect(!validKey(""));
    try std.testing.expect(!validKey("../escape"));
    try std.testing.expect(!validKey("a\x00b"));
    try std.testing.expect(!validKey("a b"));
    const long: [MAX_KEY_LEN + 1]u8 = @splat('a');
    try std.testing.expect(!validKey(&long));
}

test "dev_state: 解析与往返" {
    const alloc = std.testing.allocator;
    const text =
        \\{"version":1,"activeTab":"tab:one","focus":"input.q","selection":{"start":2,"end":4},
        \\ "scroll":[{"key":"main","value":"120"}],"drafts":[{"key":"input.q","value":"zig"}]}
    ;
    const s = try parse(alloc, text);
    defer alloc.free(s.active_tab);
    defer if (s.focus) |f| alloc.free(f);
    defer freeEntries(alloc, s.scroll);
    defer freeEntries(alloc, s.drafts);
    try std.testing.expectEqualStrings("tab:one", s.active_tab);
    try std.testing.expectEqualStrings("input.q", s.focus.?);
    try std.testing.expectEqual(@as(u32, 2), s.selection.?.start);
    try std.testing.expectEqual(@as(u32, 4), s.selection.?.end);
    try std.testing.expectEqual(@as(usize, 1), s.scroll.len);
    try std.testing.expectEqualStrings("zig", s.drafts[0].value);
}

test "dev_state: 拒绝非法版本 / 非法键 / 超大载荷" {
    const alloc = std.testing.allocator;
    try std.testing.expectError(error.InvalidSchema, parse(alloc, "{\"version\":2}"));
    try std.testing.expectError(error.InvalidJson, parse(alloc, "{broken"));
    try std.testing.expectError(error.InvalidKey, parse(alloc, "{\"version\":1,\"activeTab\":\"../x\"}"));
    try std.testing.expectError(error.InvalidKey, parse(alloc, "{\"version\":1,\"drafts\":[{\"key\":\"../x\",\"value\":\"1\"}]}"));
    const huge: [MAX_BYTES + 1]u8 = @splat('x');
    try std.testing.expectError(error.TooLarge, parse(alloc, &huge));
}

test "dev_state: 部分快照合并保留旧字段" {
    const alloc = std.testing.allocator;
    const base = try parse(alloc, "{\"version\":1,\"activeTab\":\"tab:a\",\"focus\":\"input.a\",\"drafts\":[{\"key\":\"input.a\",\"value\":\"hello\"}]}");
    defer alloc.free(base.active_tab);
    defer if (base.focus) |f| alloc.free(f);
    defer freeEntries(alloc, base.drafts);
    const inc = try parse(alloc, "{\"version\":1,\"scroll\":[{\"key\":\"main\",\"value\":\"80\"}]}");
    defer alloc.free(inc.active_tab);
    defer freeEntries(alloc, inc.scroll);
    const merged = merge(base, inc);
    try std.testing.expectEqualStrings("tab:a", merged.active_tab);
    try std.testing.expectEqualStrings("input.a", merged.focus.?);
    try std.testing.expectEqualStrings("hello", merged.drafts[0].value);
    try std.testing.expectEqual(@as(usize, 1), merged.scroll.len);
}
