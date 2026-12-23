const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const http_dep = b.dependency("zilt_http_shared", .{ .target = target, .optimize = optimize });

    const ws_mod = b.addModule("ws", .{
        .root_source_file = b.path("src/ws.zig"),
        .target = target,
        .optimize = optimize,
    });
    const ws_std_mod = b.addModule("ws_std", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "ws", .module = ws_mod },
            .{ .name = "net", .module = http_dep.module("net") },
        },
    });

    const ws_tests = b.addTest(.{ .root_module = ws_mod });
    const ws_std_tests = b.addTest(.{ .root_module = ws_std_mod });
    const test_step = b.step("test", "Run ws_std / ws unit tests");
    test_step.dependOn(&b.addRunArtifact(ws_tests).step);
    test_step.dependOn(&b.addRunArtifact(ws_std_tests).step);
}
