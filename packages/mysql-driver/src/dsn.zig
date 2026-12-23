//! MySQL 连接目标解析（`mysql://user:pass@host:port/db` / `host=...` 键值 DSN / `host[:port]`）。
//! 返回切片全部由传入的 `alloc` 分配（调用方用 arena 或统一释放）。
const std = @import("std");

pub const Target = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 3306,
    user: []const u8 = "root",
    password: []const u8 = "",
    database: []const u8 = "",
};

fn hexVal(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

pub fn percentDecode(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '%') {
            if (i + 2 >= s.len) return error.InvalidDriverTarget;
            const hi = hexVal(s[i + 1]) orelse return error.InvalidDriverTarget;
            const lo = hexVal(s[i + 2]) orelse return error.InvalidDriverTarget;
            try out.append(alloc, (hi << 4) | lo);
            i += 3;
        } else {
            try out.append(alloc, s[i]);
            i += 1;
        }
    }
    return out.toOwnedSlice(alloc);
}

fn parsePort(raw: []const u8) !u16 {
    const p = std.fmt.parseInt(u16, raw, 10) catch return error.InvalidDriverTarget;
    if (p == 0) return error.InvalidDriverTarget;
    return p;
}

fn parseHostPort(alloc: std.mem.Allocator, authority: []const u8, out_host: *[]const u8, out_port: *u16) !void {
    if (authority.len == 0) return error.InvalidDriverTarget;
    if (authority[0] == '[') {
        const close = std.mem.indexOfScalar(u8, authority, ']') orelse return error.InvalidDriverTarget;
        out_host.* = try alloc.dupe(u8, authority[1..close]);
        if (close + 1 < authority.len) {
            if (authority[close + 1] != ':') return error.InvalidDriverTarget;
            out_port.* = try parsePort(authority[close + 2 ..]);
        }
        return;
    }
    if (std.mem.lastIndexOfScalar(u8, authority, ':')) |colon| {
        // 未加方括号的多冒号视为纯 IPv6 字面量（不带端口）
        if (std.mem.indexOfScalar(u8, authority, ':') != colon) {
            out_host.* = try alloc.dupe(u8, authority);
            return;
        }
        out_host.* = try alloc.dupe(u8, authority[0..colon]);
        out_port.* = try parsePort(authority[colon + 1 ..]);
        return;
    }
    out_host.* = try alloc.dupe(u8, authority);
}

pub fn parseTarget(alloc: std.mem.Allocator, raw: []const u8) !Target {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0) return error.InvalidDriverTarget;

    var t = Target{};
    if (std.mem.startsWith(u8, s, "mysql://")) {
        const rest = s["mysql://".len..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
        const authority = rest[0..slash];
        const path_db = if (slash < rest.len) rest[slash + 1 ..] else "";

        if (std.mem.lastIndexOfScalar(u8, authority, '@')) |at| {
            const ui = authority[0..at];
            const hp = authority[at + 1 ..];
            if (std.mem.indexOfScalar(u8, ui, ':')) |colon| {
                t.user = try percentDecode(alloc, ui[0..colon]);
                t.password = try percentDecode(alloc, ui[colon + 1 ..]);
            } else {
                t.user = try percentDecode(alloc, ui);
            }
            try parseHostPort(alloc, hp, &t.host, &t.port);
        } else {
            try parseHostPort(alloc, authority, &t.host, &t.port);
        }
        if (path_db.len > 0) {
            // db 名不允许带查询参数 `?`（当前未定义 URL query 选项，明确拒绝避免误解）
            if (std.mem.indexOfScalar(u8, path_db, '?') != null) return error.InvalidDriverTarget;
            t.database = try percentDecode(alloc, path_db);
        }
    } else if (std.mem.indexOfScalar(u8, s, '=') != null) {
        var it = std.mem.tokenizeAny(u8, s, " \t\r\n");
        while (it.next()) |tok| {
            const eq = std.mem.indexOfScalar(u8, tok, '=') orelse return error.InvalidDriverTarget;
            const k = tok[0..eq];
            const v = tok[eq + 1 ..];
            if (std.mem.eql(u8, k, "host")) {
                t.host = try alloc.dupe(u8, v);
            } else if (std.mem.eql(u8, k, "port")) {
                t.port = try parsePort(v);
            } else if (std.mem.eql(u8, k, "user")) {
                t.user = try alloc.dupe(u8, v);
            } else if (std.mem.eql(u8, k, "password")) {
                t.password = try alloc.dupe(u8, v);
            } else if (std.mem.eql(u8, k, "database") or std.mem.eql(u8, k, "dbname")) {
                t.database = try alloc.dupe(u8, v);
            } else return error.InvalidDriverTarget;
        }
    } else {
        // 纯 `host` 或 `host:port`（含 IPv6 [::1]:3306）；带 `://` 的非 mysql 方案一律拒绝
        if (std.mem.indexOf(u8, s, "://") != null) return error.InvalidDriverTarget;
        try parseHostPort(alloc, s, &t.host, &t.port);
    }

    if (t.host.len == 0 or t.user.len == 0) return error.InvalidDriverTarget;
    return t;
}

test "mysql dsn: URL / 键值 / host:port / IPv6 / 非法拒绝" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const t1 = try parseTarget(a, "mysql://root:p%40ss@127.0.0.1:3307/my%20db");
    try std.testing.expectEqualStrings("127.0.0.1", t1.host);
    try std.testing.expectEqual(@as(u16, 3307), t1.port);
    try std.testing.expectEqualStrings("p@ss", t1.password);
    try std.testing.expectEqualStrings("my db", t1.database);

    const t2 = try parseTarget(a, "host=10.0.0.2 port=3308 user=app password=xyz database=orders");
    try std.testing.expectEqualStrings("10.0.0.2", t2.host);
    try std.testing.expectEqual(@as(u16, 3308), t2.port);
    try std.testing.expectEqualStrings("app", t2.user);
    try std.testing.expectEqualStrings("orders", t2.database);

    const t3 = try parseTarget(a, "localhost");
    try std.testing.expectEqual(@as(u16, 3306), t3.port);
    try std.testing.expectEqualStrings("root", t3.user);

    const t4 = try parseTarget(a, "mysql://[::1]:3309/testdb");
    try std.testing.expectEqualStrings("::1", t4.host);
    try std.testing.expectEqual(@as(u16, 3309), t4.port);

    try std.testing.expectError(error.InvalidDriverTarget, parseTarget(a, "postgresql://u@localhost/db"));
    try std.testing.expectError(error.InvalidDriverTarget, parseTarget(a, "mysql://u@localhost:0/db"));
    try std.testing.expectError(error.InvalidDriverTarget, parseTarget(a, "mysql://u@localhost:99999/db"));
}
