const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const net_mod = b.addModule("net", .{
        .root_source_file = b.path("src/net.zig"),
        .target = target,
        .optimize = optimize,
    });
    const http_mod = b.addModule("http_shared", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "net", .module = net_mod }},
    });

    const net_tests = b.addTest(.{ .root_module = net_mod });
    const http_tests = b.addTest(.{ .root_module = http_mod });
    const test_step = b.step("test", "Run http_shared / net unit tests");
    test_step.dependOn(&b.addRunArtifact(net_tests).step);
    test_step.dependOn(&b.addRunArtifact(http_tests).step);
}
