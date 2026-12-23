//! v0.12.5：非 SQLite 网络数据库（MySQL / PostgreSQL）统一分发入口。
//! 五端平台 `backend.runSqlOp` 在 `engine != .sqlite` 时调用本模块；`engine == .sqlite`
//! 保持各平台既有 SQLite 路径（桌面 sqlite3 动态加载、Android JNI SQLiteDatabase）原封不动。
//! 错误（连接失败、认证失败、不支持认证/加密方式、SQL 语法/执行错误、参数绑定不匹配）一律原样上抛，
//! 绝不静默回退 SQLite 或伪造成功结果。
const std = @import("std");
const system_api = @import("system_api.zig");
const shared_sql = @import("sql.zig");
const mysql_driver = @import("mysql_driver");
const pg_driver = @import("postgres_driver");

pub fn engineOf(op: system_api.SqlOp) shared_sql.Engine {
    return switch (op) {
        .query => |q| q.engine,
        .execute => |q| q.engine,
        .migrate => |m| m.engine,
    };
}

fn opTag(op: system_api.SqlOp) []const u8 {
    return switch (op) {
        .query => "query",
        .execute => "execute",
        .migrate => "migrate",
    };
}

/// 执行一次非 SQLite SQL 操作（打开独立会话 → 执行 → close）。`alloc` 同时用于会话句柄分配与 close 释放。
pub fn runSqlNetworkOp(op: system_api.SqlOp, alloc: std.mem.Allocator) !system_api.Result {
    const eng = engineOf(op);
    const target: []const u8 = switch (op) {
        .query => |q| q.db,
        .execute => |q| q.db,
        .migrate => |m| m.db,
    };

    var session: shared_sql.DriverSession = switch (eng) {
        .mysql => mysql_driver.openDriver(alloc, target),
        .postgresql => pg_driver.openDriver(alloc, target),
        .sqlite => return error.UnexpectedSqliteEngine, // .sqlite 必须走平台原生路径
    } catch |e| {
        std.debug.print("[sql][{s}] open {s} failed: {s}\n", .{ eng.label(), opTag(op), @errorName(e) });
        return e;
    };
    defer session.close(alloc);

    switch (op) {
        .query => |q| {
            const out = session.query(alloc, q.sql, q.params) catch |e| {
                std.debug.print("[sql][{s}] query failed: {s}\n", .{ eng.label(), @errorName(e) });
                return e;
            };
            return .{ .json = out };
        },
        .execute => |q| {
            const out = session.execute(alloc, q.sql, q.params) catch |e| {
                std.debug.print("[sql][{s}] execute failed: {s}\n", .{ eng.label(), @errorName(e) });
                return e;
            };
            return .{ .json = out };
        },
        .migrate => |m| {
            session.migrate(alloc, m.statements, m.version) catch |e| {
                std.debug.print("[sql][{s}] migrate v{d} failed: {s}\n", .{ eng.label(), m.version, @errorName(e) });
                return e;
            };
            return .{ .ok = true };
        },
    }
}

test "sql_drivers: engineOf 与 builtin engine 解析（默认 sqlite / 别名 / 未知拒绝）" {
    const builtin = @import("builtin.zig");
    const req_default = try builtin.systemRequestFromArgs("__zilt.sql", .{ .action = "query", .db = "a.db", .sql = "SELECT 1" });
    try std.testing.expectEqual(shared_sql.Engine.sqlite, engineOf(req_default.sql));

    const req_pg = try builtin.systemRequestFromArgs("__zilt.sql", .{ .action = "query", .db = "postgres://u@h/db", .sql = "SELECT 1", .engine = "postgres" });
    try std.testing.expectEqual(shared_sql.Engine.postgresql, engineOf(req_pg.sql));
    try std.testing.expect(req_pg.sql == .query);

    const req_my_mig = try builtin.systemRequestFromArgs("__zilt.sql", .{ .action = "migrate", .db = "mysql://u:p@h/db", .version = 2, .engine = "MYSQL" });
    try std.testing.expectEqual(shared_sql.Engine.mysql, engineOf(req_my_mig.sql));

    try std.testing.expectError(error.UnsupportedSqlEngine, builtin.systemRequestFromArgs("__zilt.sql", .{ .action = "query", .db = "x", .sql = "SELECT 1", .engine = "oracle" }));
}

test "sql_drivers: 非 SQLite 错误如实上抛（.sqlite 误入 / 非法 DSN / 连接拒绝）" {
    const a = std.testing.allocator;
    // .sqlite 不允许走本网络分发
    try std.testing.expectError(error.UnexpectedSqliteEngine, runSqlNetworkOp(.{ .query = .{ .db = "x.db", .sql = "SELECT 1" } }, a));

    // 非法 MySQL 端口 DSN：在打开 TCP 前即返回 InvalidDriverTarget
    try std.testing.expectError(error.InvalidDriverTarget, runSqlNetworkOp(.{ .execute = .{
        .engine = .mysql,
        .db = "mysql://root:pw@127.0.0.1:0/db",
        .sql = "SELECT 1",
    } }, a));

    // PG sslmode=require 明确返回 UnsupportedTlsMode（不静默用明文）
    try std.testing.expectError(error.UnsupportedTlsMode, runSqlNetworkOp(.{ .query = .{
        .engine = .postgresql,
        .db = "postgres://u@127.0.0.1:1/db?sslmode=require",
        .sql = "SELECT 1",
    } }, a));

    // 关闭端口（127.0.0.1:1）真实连接失败返回 DriverConnectFailed，绝不回退 SQLite
    try std.testing.expectError(error.DriverConnectFailed, runSqlNetworkOp(.{ .query = .{
        .engine = .mysql,
        .db = "mysql://root:pw@127.0.0.1:1/db",
        .sql = "SELECT 1",
    } }, a));
}
