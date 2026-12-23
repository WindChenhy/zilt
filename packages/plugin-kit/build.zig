const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const kit_mod = b.addModule("plugin_kit", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const tests = b.addTest(.{ .root_module = kit_mod });
    const test_step = b.step("test", "Run plugin_kit unit tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
