//! v0.8.1：插件运行时权限（DESIGN_v0.7.7-v0.8.md §3.2 权限 v2）。
//!
//! 三层来源（后者覆盖前者）：
//!   1. manifest `permissions`（装载期校验，v0.7 语义不变）
//!   2. `<appData>/plugin-acl.json` 持久化授权（用户 prompt 后 remember）
//!   3. 会话内临时授权（不落盘）
//!
//! 本模块只负责持久化 ACL 的模型/解析/渲染/匹配（纯逻辑，单测覆盖）；
//! prompt 交互与 30s 超时在 plugin_host。

const std = @import("std");
const fs_api = @import("fs_api.zig");

pub const Kind = enum {
    fs,
    http,

    pub fn name(self: Kind) []const u8 {
        return @tagName(self);
    }

    pub fn fromString(s: []const u8) ?Kind {
        inline for (@typeInfo(Kind).@"enum".field_names) |f| {
            if (std.mem.eql(u8, f, s)) return @enumFromInt(@intFromEnum(@field(Kind, f)));
        }
        return null;
    }
};

/// 授权策略（`Config.plugin_permissions`；env `ZILT_PLUGIN_PERMISSIONS` 可覆盖）。
pub const Policy = enum {
    /// 保持 v0.7 行为：命中 manifest scope 即放行
    allow,
    /// 未命中持久化/会话授权 → 询问前端（30s 超时 → ScopeDenied）
    prompt,
    /// 只允许已持久化/会话授权的资源
    deny,

    pub fn name(self: Policy) []const u8 {
        return @tagName(self);
    }

    pub fn fromString(s: []const u8) ?Policy {
        inline for (@typeInfo(Policy).@"enum".field_names) |f| {
            if (std.mem.eql(u8, f, s)) return @enumFromInt(@intFromEnum(@field(Policy, f)));
        }
        return null;
    }
};

pub const Grant = struct {
    plugin: []const u8,
    kind: Kind,
    pattern: []const u8,
};

/// 一条已授权记录（来自持久化文件或会话内 grant）。
pub const Entry = struct {
    plugin: []const u8,
    fs: []const []const u8 = &.{},
    http: []const []const u8 = &.{},
};

pub const Acl = struct {
    /// 插件名升序；每条内部 fs/http 升序（确定性落盘）
    entries: []const Entry = &.{},

    pub fn find(self: Acl, plugin: []const u8) ?Entry {
        for (self.entries) |e| {
            if (std.mem.eql(u8, e.plugin, plugin)) return e;
        }
        return null;
    }
};

/// 解析 `plugin-acl.json`：`{ "github": { "fs": [...], "http": [...] } }`。
/// 未知键忽略（前向兼容）；非法形状报 InvalidAcl。
pub fn parse(alloc: std.mem.Allocator, text: []const u8) !Acl {
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, text, .{});
    const root = parsed.value;
    if (root != .object) return error.InvalidAcl;
    var list: std.ArrayListUnmanaged(Entry) = .empty;
    var it = root.object.iterator();
    while (it.next()) |kv| {
        if (kv.value_ptr.* != .object) return error.InvalidAcl;
        const o = kv.value_ptr.object;
        var fs_scopes: []const []const u8 = &.{};
        var http_scopes: []const []const u8 = &.{};
        if (o.get("fs")) |v| fs_scopes = try strList(alloc, v);
        if (o.get("http")) |v| http_scopes = try strList(alloc, v);
        try list.append(alloc, .{
            .plugin = try alloc.dupe(u8, kv.key_ptr.*),
            .fs = fs_scopes,
            .http = http_scopes,
        });
    }
    return .{ .entries = list.items };
}

fn strList(alloc: std.mem.Allocator, v: std.json.Value) ![]const []const u8 {
    if (v != .array) return error.InvalidAcl;
    const out = try alloc.alloc([]const u8, v.array.items.len);
    for (v.array.items, 0..) |item, i| {
        if (item != .string) return error.InvalidAcl;
        out[i] = try alloc.dupe(u8, item.string);
    }
    return out;
}

/// 渲染（确定性：插件名/模式升序，2 空格缩进）。
pub fn render(alloc: std.mem.Allocator, acl: Acl) ![]u8 {
    const sorted = try alloc.dupe(Entry, acl.entries);
    std.mem.sort(Entry, sorted, {}, struct {
        fn lt(_: void, a: Entry, b: Entry) bool {
            return std.mem.order(u8, a.plugin, b.plugin) == .lt;
        }
    }.lt);

    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("{\n");
    for (sorted, 0..) |e, i| {
        try w.writeAll("  ");
        try writeStr(w, e.plugin);
        try w.writeAll(": {\"fs\": ");
        try writeList(alloc, w, e.fs);
        try w.writeAll(", \"http\": ");
        try writeList(alloc, w, e.http);
        try w.writeAll("}");
        if (i + 1 < sorted.len) try w.writeAll(",");
        try w.writeAll("\n");
    }
    try w.writeAll("}\n");
    return out.toOwnedSlice();
}

fn writeList(alloc: std.mem.Allocator, w: *std.Io.Writer, items: []const []const u8) !void {
    const sorted = try alloc.dupe([]const u8, items);
    std.mem.sort([]const u8, sorted, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);
    try w.writeAll("[");
    for (sorted, 0..) |s, i| {
        if (i != 0) try w.writeAll(", ");
        try writeStr(w, s);
    }
    try w.writeAll("]");
}

fn writeStr(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeAll("\"");
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            else => try w.writeByte(c),
        }
    }
    try w.writeAll("\"");
}

/// 授权/撤销（返回新 Acl；幂等）。
pub fn grant(alloc: std.mem.Allocator, acl: Acl, g: Grant) !Acl {
    var out: std.ArrayListUnmanaged(Entry) = .empty;
    var found = false;
    for (acl.entries) |e| {
        if (!std.mem.eql(u8, e.plugin, g.plugin)) {
            try out.append(alloc, e);
            continue;
        }
        found = true;
        var fs_scopes = std.ArrayListUnmanaged([]const u8).fromOwnedSlice(try alloc.dupe([]const u8, e.fs));
        var http_scopes = std.ArrayListUnmanaged([]const u8).fromOwnedSlice(try alloc.dupe([]const u8, e.http));
        const target = switch (g.kind) {
            .fs => &fs_scopes,
            .http => &http_scopes,
        };
        var has = false;
        for (target.items) |it| {
            if (std.mem.eql(u8, it, g.pattern)) has = true;
        }
        if (!has) try target.append(alloc, try alloc.dupe(u8, g.pattern));
        try out.append(alloc, .{
            .plugin = e.plugin,
            .fs = fs_scopes.items,
            .http = http_scopes.items,
        });
    }
    if (!found) {
        try out.append(alloc, switch (g.kind) {
            .fs => .{ .plugin = try alloc.dupe(u8, g.plugin), .fs = try alloc.dupe([]const u8, &.{g.pattern}) },
            .http => .{ .plugin = try alloc.dupe(u8, g.plugin), .http = try alloc.dupe([]const u8, &.{g.pattern}) },
        });
    }
    return .{ .entries = out.items };
}

pub fn revoke(alloc: std.mem.Allocator, acl: Acl, g: Grant) !Acl {
    var out: std.ArrayListUnmanaged(Entry) = .empty;
    for (acl.entries) |e| {
        if (!std.mem.eql(u8, e.plugin, g.plugin)) {
            try out.append(alloc, e);
            continue;
        }
        var kept_fs: std.ArrayListUnmanaged([]const u8) = .empty;
        var kept_http: std.ArrayListUnmanaged([]const u8) = .empty;
        for (e.fs) |p| {
            if (!(g.kind == .fs and std.mem.eql(u8, p, g.pattern))) try kept_fs.append(alloc, p);
        }
        for (e.http) |p| {
            if (!(g.kind == .http and std.mem.eql(u8, p, g.pattern))) try kept_http.append(alloc, p);
        }
        try out.append(alloc, .{ .plugin = e.plugin, .fs = kept_fs.items, .http = kept_http.items });
    }
    return .{ .entries = out.items };
}

/// 资源是否已被授权（kind 桶内 glob 匹配）。
pub fn allows(acl: Acl, plugin: []const u8, kind: Kind, resource: []const u8) bool {
    const e = acl.find(plugin) orelse return false;
    const patterns = switch (kind) {
        .fs => e.fs,
        .http => e.http,
    };
    for (patterns) |p| {
        if (fs_api.globMatch(p, resource)) return true;
    }
    return false;
}

/// prompt 提示里展示给用户的资源粒度：manifest glob 形态
/// （fs 取 `scope/path` 的 scope + 首段；http 取 `scheme://host/**`）。
pub fn suggestPattern(alloc: std.mem.Allocator, kind: Kind, resource: []const u8) ![]const u8 {
    switch (kind) {
        .fs => {
            const slash = std.mem.indexOfScalar(u8, resource, '/') orelse return alloc.dupe(u8, resource);
            // appData/dir/file → appData/dir/**
            const rest = resource[slash + 1 ..];
            const second = std.mem.indexOfScalar(u8, rest, '/');
            if (second) |s| {
                return std.fmt.allocPrint(alloc, "{s}/**", .{resource[0 .. slash + 1 + s]});
            }
            return std.fmt.allocPrint(alloc, "{s}/**", .{resource[0..slash]});
        },
        .http => {
            const scheme_end = std.mem.indexOf(u8, resource, "://") orelse return alloc.dupe(u8, resource);
            const host_start = scheme_end + 3;
            const host_end = std.mem.indexOfScalarPos(u8, resource, host_start, '/') orelse resource.len;
            return std.fmt.allocPrint(alloc, "{s}/**", .{resource[0..host_end]});
        },
    }
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "v0.8.1: parse/render 往返（确定性 + 未知键忽略）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const acl = try parse(a,
        \\{"zeta":{"fs":["documents/**"],"http":["https://z/**"]},"alpha":{"fs":["appData/**"],"extra":1}}
    );
    try testing.expectEqual(@as(usize, 2), acl.entries.len);
    const alpha = acl.find("alpha").?;
    try testing.expectEqual(@as(usize, 1), alpha.fs.len);
    try testing.expect(alpha.http.len == 0);

    const text = try render(a, acl);
    // 插件名升序：alpha 在 zeta 前
    try testing.expect(std.mem.indexOf(u8, text, "\"alpha\"").? < std.mem.indexOf(u8, text, "\"zeta\"").?);
    const back = try parse(a, text);
    try testing.expectEqual(@as(usize, 2), back.entries.len);
    try testing.expectEqualStrings("documents/**", back.find("zeta").?.fs[0]);
}

test "v0.8.1: grant/revoke 幂等 + allows glob 匹配" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var acl: Acl = .{};
    acl = try grant(a, acl, .{ .plugin = "github", .kind = .http, .pattern = "https://api.github.com/**" });
    acl = try grant(a, acl, .{ .plugin = "github", .kind = .http, .pattern = "https://api.github.com/**" });
    try testing.expectEqual(@as(usize, 1), acl.find("github").?.http.len);
    try testing.expect(allows(acl, "github", .http, "https://api.github.com/user"));
    try testing.expect(!allows(acl, "github", .http, "https://evil.example/x"));
    try testing.expect(!allows(acl, "other", .http, "https://api.github.com/user"));

    acl = try grant(a, acl, .{ .plugin = "github", .kind = .fs, .pattern = "appData/**" });
    try testing.expectEqual(@as(usize, 1), acl.find("github").?.fs.len);

    acl = try revoke(a, acl, .{ .plugin = "github", .kind = .http, .pattern = "https://api.github.com/**" });
    try testing.expectEqual(@as(usize, 0), acl.find("github").?.http.len);
    try testing.expectEqual(@as(usize, 1), acl.find("github").?.fs.len);
    try testing.expect(!allows(acl, "github", .http, "https://api.github.com/user"));
}

test "v0.8.1: suggestPattern 收敛到常见粒度" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("appData/logs/**", try suggestPattern(a, .fs, "appData/logs/2026/12/01.txt"));
    try testing.expectEqualStrings("appData/**", try suggestPattern(a, .fs, "appData/x.txt"));
    try testing.expectEqualStrings("https://api.github.com/**", try suggestPattern(a, .http, "https://api.github.com/user/repos?x=1"));
}

test "v0.8.1: Policy/Kind 解析 + 非法 ACL" {
    try testing.expectEqual(Policy.prompt, Policy.fromString("prompt").?);
    try testing.expect(Policy.fromString("nope") == null);
    try testing.expectEqual(Kind.http, Kind.fromString("http").?);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectError(error.InvalidAcl, parse(arena.allocator(), "[]"));
    try testing.expectError(error.InvalidAcl, parse(arena.allocator(), "{\"p\":1}"));
}
