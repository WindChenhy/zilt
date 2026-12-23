const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const sql_dep = b.dependency("zilt_sqlite_ffi", .{ .target = target, .optimize = optimize });

    const mod = b.addModule("postgres_driver", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "sql", .module = sql_dep.module("sql") }},
    });

    const tests = b.addTest(.{ .root_module = mod });
    const test_step = b.step("test", "Run postgres_driver unit tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
