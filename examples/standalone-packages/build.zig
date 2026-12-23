const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const http_dep = b.dependency("zilt_http_shared", .{ .target = target, .optimize = optimize });
    const ws_dep = b.dependency("zilt_ws_std", .{ .target = target, .optimize = optimize });
    const sql_dep = b.dependency("zilt_sqlite_ffi", .{ .target = target, .optimize = optimize });
    const kit_dep = b.dependency("zilt_plugin_kit", .{ .target = target, .optimize = optimize });
    const mysql_dep = b.dependency("zilt_mysql_driver", .{ .target = target, .optimize = optimize });
    const pg_dep = b.dependency("zilt_postgres_driver", .{ .target = target, .optimize = optimize });

    const imports: []const std.Build.Module.Import = &.{
        .{ .name = "http_shared", .module = http_dep.module("http_shared") },
        .{ .name = "ws_std", .module = ws_dep.module("ws_std") },
        .{ .name = "sqlite_ffi", .module = sql_dep.module("sqlite_ffi") },
        .{ .name = "plugin_kit", .module = kit_dep.module("plugin_kit") },
        .{ .name = "mysql_driver", .module = mysql_dep.module("mysql_driver") },
        .{ .name = "postgres_driver", .module = pg_dep.module("postgres_driver") },
    };

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = imports,
    });
    const exe = b.addExecutable(.{ .name = "standalone-packages-demo", .root_module = exe_mod });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    const run_step = b.step("run", "Run standalone packages demo");
    run_step.dependOn(&run_cmd.step);

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = imports,
    });
    const unit_tests = b.addTest(.{ .root_module = test_mod });
    const test_step = b.step("test", "Run standalone example unit tests");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
}
