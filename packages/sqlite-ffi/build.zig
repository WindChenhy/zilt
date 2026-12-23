const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const sql_mod = b.addModule("sql", .{
        .root_source_file = b.path("src/sql.zig"),
        .target = target,
        .optimize = optimize,
    });
    const ffi_mod = b.addModule("sqlite_ffi", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true, // std.c.getenv / DynLib 在 Linux 上要求显式链接 libc
        .imports = &.{.{ .name = "sql", .module = sql_mod }},
    });

    const sql_tests = b.addTest(.{ .root_module = sql_mod });
    const ffi_tests = b.addTest(.{ .root_module = ffi_mod });
    const test_step = b.step("test", "Run sqlite_ffi / sql unit tests");
    test_step.dependOn(&b.addRunArtifact(sql_tests).step);
    test_step.dependOn(&b.addRunArtifact(ffi_tests).step);
}
