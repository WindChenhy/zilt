//! 独立 Zig 包（`packages/*`）到 `zilt` 模块的统一 import 接线。
//! v0.12.4：http_shared / net / ws_std / ws / sql / sqlite_ffi / plugin_kit。
//! v0.12.5：新增 mysql_driver / postgres_driver 纯线协议数据库驱动包。
//! 框架仓库 `build.zig` 与 vendored 模板工程 `build.zig` 共用本函数，
//! 避免桌面 / iOS / Android / 模板工程多处手工维护 import 表漂移。
const std = @import("std");

pub fn addTo(
    b: *std.Build,
    mod: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const http_dep = b.dependency("zilt_http_shared", .{ .target = target, .optimize = optimize });
    const ws_dep = b.dependency("zilt_ws_std", .{ .target = target, .optimize = optimize });
    const sql_dep = b.dependency("zilt_sqlite_ffi", .{ .target = target, .optimize = optimize });
    const pk_dep = b.dependency("zilt_plugin_kit", .{ .target = target, .optimize = optimize });
    const mysql_dep = b.dependency("zilt_mysql_driver", .{ .target = target, .optimize = optimize });
    const pg_dep = b.dependency("zilt_postgres_driver", .{ .target = target, .optimize = optimize });
    mod.addImport("http_shared", http_dep.module("http_shared"));
    mod.addImport("net", http_dep.module("net"));
    mod.addImport("ws_std", ws_dep.module("ws_std"));
    mod.addImport("ws", ws_dep.module("ws"));
    mod.addImport("sql", sql_dep.module("sql"));
    mod.addImport("sqlite_ffi", sql_dep.module("sqlite_ffi"));
    mod.addImport("plugin_kit", pk_dep.module("plugin_kit"));
    mod.addImport("mysql_driver", mysql_dep.module("mysql_driver"));
    mod.addImport("postgres_driver", pg_dep.module("postgres_driver"));
}

/// 返回各包的独立模块根（供框架仓库构建独立测试产物用）。
pub fn standaloneModules(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) [9]*std.Build.Module {
    const http_dep = b.dependency("zilt_http_shared", .{ .target = target, .optimize = optimize });
    const ws_dep = b.dependency("zilt_ws_std", .{ .target = target, .optimize = optimize });
    const sql_dep = b.dependency("zilt_sqlite_ffi", .{ .target = target, .optimize = optimize });
    const pk_dep = b.dependency("zilt_plugin_kit", .{ .target = target, .optimize = optimize });
    const mysql_dep = b.dependency("zilt_mysql_driver", .{ .target = target, .optimize = optimize });
    const pg_dep = b.dependency("zilt_postgres_driver", .{ .target = target, .optimize = optimize });
    return .{
        http_dep.module("http_shared"),   http_dep.module("net"),
        ws_dep.module("ws_std"),          ws_dep.module("ws"),
        sql_dep.module("sqlite_ffi"),     sql_dep.module("sql"),
        pk_dep.module("plugin_kit"),      mysql_dep.module("mysql_driver"),
        pg_dep.module("postgres_driver"),
    };
}
