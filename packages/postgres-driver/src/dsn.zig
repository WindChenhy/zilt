//! PostgreSQL 连接目标解析（`postgres://` / `postgresql://` URL、`key=value` libpq 风格 DSN、`host[:port]`）。
//! 返回切片全部由传入的 `alloc` 分配。默认端口 5432、默认用户 postgres（database 缺省回落为 user，与 libpq 一致）。
const std = @import("std");

pub const Target = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 5432,
    user: []const u8 = "postgres",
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

fn applyKv(t: *Target, alloc: std.mem.Allocator, k: []const u8, v: []const u8) !void {
    if (std.mem.eql(u8, k, "host")) {
        t.host = try alloc.dupe(u8, v);
    } else if (std.mem.eql(u8, k, "port")) {
        t.port = try parsePort(v);
    } else if (std.mem.eql(u8, k, "user")) {
        t.user = try alloc.dupe(u8, v);
    } else if (std.mem.eql(u8, k, "password")) {
        t.password = try alloc.dupe(u8, v);
    } else if (std.mem.eql(u8, k, "dbname") or std.mem.eql(u8, k, "database")) {
        t.database = try alloc.dupe(u8, v);
    } else if (std.mem.eql(u8, k, "sslmode")) {
        // 驱动 v1 为明文连接：仅接受 disable（其余 sslmode 明确拒绝，不静默忽略 TLS 要求）
        if (!std.mem.eql(u8, v, "disable")) return error.UnsupportedTlsMode;
    } else return error.InvalidDriverTarget;
}

pub fn parseTarget(alloc: std.mem.Allocator, raw: []const u8) !Target {
    const s = std.mem.trim(u8, raw, " \t\r\n");
    if (s.len == 0) return error.InvalidDriverTarget;

    var t = Target{};
    if (std.mem.startsWith(u8, s, "postgres://") or std.mem.startsWith(u8, s, "postgresql://")) {
        const scheme_len: usize = if (s[0] == 'p' and s.len >= "postgresql://".len and std.mem.eql(u8, s[0.."postgresql://".len], "postgresql://")) "postgresql://".len else "postgres://".len;
        const rest = s[scheme_len..];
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
            if (std.mem.indexOfScalar(u8, path_db, '?') != null) {
                // 支持 URL query 里的 sslmode=disable；其余 query 参数拒绝
                const q = path_db[std.mem.indexOfScalar(u8, path_db, '?').? + 1 ..];
                if (!std.mem.eql(u8, q, "sslmode=disable")) return error.UnsupportedTlsMode;
            }
            const db_part = if (std.mem.indexOfScalar(u8, path_db, '?')) |qi| path_db[0..qi] else path_db;
            if (db_part.len > 0) t.database = try percentDecode(alloc, db_part);
        }
    } else if (std.mem.indexOfScalar(u8, s, '=') != null) {
        // libpq 风格 key=value（支持单引号值内含空格与 \' 转义）
        var pos: usize = 0;
        while (pos < s.len) {
            while (pos < s.len and (s[pos] == ' ' or s[pos] == '\t' or s[pos] == '\n' or s[pos] == '\r')) pos += 1;
            if (pos >= s.len) break;
            const eq = std.mem.indexOfScalarPos(u8, s, pos, '=') orelse return error.InvalidDriverTarget;
            const key = std.mem.trim(u8, s[pos..eq], " \t");
            var vp = eq + 1;
            while (vp < s.len and s[vp] == ' ') vp += 1;
            var val: std.ArrayListUnmanaged(u8) = .empty;
            defer val.deinit(alloc);
            if (vp < s.len and s[vp] == '\'') {
                vp += 1;
                var closed = false;
                while (vp < s.len) {
                    const c = s[vp];
                    if (c == '\\' and vp + 1 < s.len) {
                        try val.append(alloc, s[vp + 1]);
                        vp += 2;
                    } else if (c == '\'') {
                        vp += 1;
                        closed = true;
                        break;
                    } else {
                        try val.append(alloc, c);
                        vp += 1;
                    }
                }
                if (!closed) return error.InvalidDriverTarget;
                if (vp < s.len and s[vp] != ' ' and s[vp] != '\t') return error.InvalidDriverTarget;
            } else {
                while (vp < s.len and s[vp] != ' ' and s[vp] != '\t' and s[vp] != '\n' and s[vp] != '\r') : (vp += 1) {
                    try val.append(alloc, s[vp]);
                }
            }
            try applyKv(&t, alloc, key, val.items);
            pos = vp;
        }
    } else {
        if (std.mem.indexOf(u8, s, "://") != null) return error.InvalidDriverTarget;
        try parseHostPort(alloc, s, &t.host, &t.port);
    }

    if (t.host.len == 0 or t.user.len == 0) return error.InvalidDriverTarget;
    if (t.database.len == 0) t.database = t.user;
    return t;
}

test "pg dsn: URL / 键值（含引号与 sslmode=disable）/ host:port / IPv6 / 非法拒绝" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const t1 = try parseTarget(a, "postgresql://alice:p%40ss@127.0.0.1:5433/app%20db");
    try std.testing.expectEqualStrings("127.0.0.1", t1.host);
    try std.testing.expectEqual(@as(u16, 5433), t1.port);
    try std.testing.expectEqualStrings("p@ss", t1.password);
    try std.testing.expectEqualStrings("app db", t1.database);

    const t2 = try parseTarget(a, "host=10.0.0.2 port=5433 user=app password='s3 cr3t' dbname=orders sslmode=disable");
    try std.testing.expectEqualStrings("s3 cr3t", t2.password);
    try std.testing.expectEqualStrings("orders", t2.database);

    const t3 = try parseTarget(a, "localhost");
    try std.testing.expectEqual(@as(u16, 5432), t3.port);
    try std.testing.expectEqualStrings("postgres", t3.user);
    try std.testing.expectEqualStrings("postgres", t3.database); // db 回落 user

    const t4 = try parseTarget(a, "postgres://[::1]:5434/testdb?sslmode=disable");
    try std.testing.expectEqualStrings("::1", t4.host);
    try std.testing.expectEqualStrings("testdb", t4.database);

    try std.testing.expectError(error.InvalidDriverTarget, parseTarget(a, "mysql://u@localhost/db"));
    try std.testing.expectError(error.UnsupportedTlsMode, parseTarget(a, "postgres://u@localhost/db?sslmode=require"));
    try std.testing.expectError(error.InvalidDriverTarget, parseTarget(a, "postgres://u@localhost:0/db"));
}
