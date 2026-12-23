//! v0.10.0：移动端构建步骤（`mobile-ios-lib` / `mobile-android-lib`）。
//!
//! 同时被框架仓库的 build.zig 与 `templates/_common/build.zig.tmpl`（用户项目）
//! 复用：模板项目 `zilt new` 会 vendor `src/tools/**`，因此这里只需调用一次：
//!
//! ```zig
//! mobile_build.addSteps(b, .{
//!     .payload_dir = payload_dir,
//!     .meta_opts = meta_opts,
//!     .merged = resolved.merged,
//!     .optimize = optimize,
//! });
//! ```
//!
//! iOS 产出 `zig-out/ios/<variant>/libzilt.a`；Android 产出
//! `zig-out/android/jniLibs/<abi>/libzilt.so`（Gradle 从这里打包）。

const std = @import("std");
const flavor_build = @import("flavor_build.zig");

pub const Options = struct {
    /// 内容寻址资产目录（相对项目根，含 assets.zig）
    payload_dir: []const u8,
    /// 构建期 options 模块（app_meta_opts）
    meta_opts: *std.Build.Module,
    /// flavor 合并结果
    merged: std.json.Value,
    optimize: std.builtin.OptimizeMode,
};

pub fn addSteps(b: *std.Build, o: Options) void {
    addIos(b, o);
    addAndroid(b, o);
}

fn targetModules(
    b: *std.Build,
    o: Options,
    target: std.Build.ResolvedTarget,
    prefix: []const u8,
    root_file: []const u8,
    link_libc: bool,
) *std.Build.Module {
    const zm = b.addModule(b.fmt("zilt-{s}", .{prefix}), .{
        .root_source_file = b.path("src/zilt/root.zig"),
        .target = target,
        .optimize = o.optimize,
        .imports = &.{std.Build.Module.Import{ .name = "app_meta_opts", .module = o.meta_opts }},
    });
    // v0.12.4：src/zilt 薄转发模块依赖 packages/ 独立包（vendored 工程与框架共用接线）
    @import("package_imports.zig").addTo(b, zm, target, o.optimize);
    const fm = flavor_build.addFlavorModule(b, zm, o.merged, target, o.optimize);
    const am = b.createModule(.{
        .root_source_file = b.path(b.fmt("{s}/assets.zig", .{o.payload_dir})),
        .target = target,
        .optimize = o.optimize,
        .imports = &.{.{ .name = "zilt", .module = zm }},
    });
    const cfgm = b.createModule(.{
        .root_source_file = b.path("src/app_config.zig"),
        .target = target,
        .optimize = o.optimize,
        .imports = &.{
            .{ .name = "zilt", .module = zm },
            .{ .name = "zilt_assets", .module = am },
            .{ .name = "flavor_gen", .module = fm },
        },
    });
    const metam = b.createModule(.{
        .root_source_file = b.path("src/app_meta.zig"),
        .target = target,
        .optimize = o.optimize,
        .imports = &.{.{ .name = "app_meta_opts", .module = o.meta_opts }},
    });
    return b.createModule(.{
        .root_source_file = b.path(root_file),
        .target = target,
        .optimize = o.optimize,
        .link_libc = link_libc,
        .imports = &.{
            .{ .name = "zilt", .module = zm },
            .{ .name = "app_config", .module = cfgm },
            .{ .name = "app_meta", .module = metam },
        },
    });
}

fn addIos(b: *std.Build, o: Options) void {
    const step = b.step("mobile-ios-lib", "构建 iOS 静态库（device + simulator，无需 Xcode）");
    // 静态库允许未解析符号：Windows/Linux 上也能做编译检查
    const variants = [_]struct { name: []const u8, abi: []const u8 }{
        .{ .name = "ios-arm64", .abi = "aarch64-ios" },
        .{ .name = "ios-sim-arm64", .abi = "aarch64-ios-simulator" },
        .{ .name = "ios-sim-x64", .abi = "x86_64-ios-simulator" },
    };
    for (variants) |v| {
        const q = std.Target.Query.parse(.{ .arch_os_abi = v.abi }) catch @panic("bad ios target");
        const target = b.resolveTargetQuery(q);
        const mainm = targetModules(b, o, target, v.name, "src/mobile_ios_main.zig", true);
        const lib = b.addLibrary(.{ .linkage = .static, .name = "zilt", .root_module = mainm });
        // 静态库默认不带 compiler_rt（ld64 会缺 f128 builtins）
        lib.bundle_compiler_rt = true;
        const install = b.addInstallArtifact(lib, .{
            .dest_dir = .{ .override = .{ .custom = b.fmt("ios/{s}", .{v.name}) } },
            .dest_sub_path = "libzilt.a",
        });
        step.dependOn(&install.step);
    }
}

fn addAndroid(b: *std.Build, o: Options) void {
    const step = b.step("mobile-android-lib", "构建 Android 共享库（arm64-v8a + x86_64，需 NDK）");
    const ndk = findAndroidNdk(b) orelse {
        step.dependOn(&b.addFail(
            "`mobile-android-lib` 需要 Android NDK：设置 ANDROID_NDK_ROOT，或把 NDK 装在 " ++
                "$ANDROID_HOME/ndk/<版本>（推荐 r27 = 27.0.12077973）。",
        ).step);
        return;
    };
    const builtin = @import("builtin");
    const host_tag = if (builtin.os.tag == .windows)
        "windows-x86_64"
    else if (builtin.os.tag == .macos)
        "darwin-x86_64"
    else
        "linux-x86_64";
    const android_api: u32 = 26;
    const variants = [_]struct {
        name: []const u8,
        abi: []const u8,
        triple: []const u8,
        jnilib: []const u8,
    }{
        .{ .name = "android-arm64", .abi = "aarch64-linux-android", .triple = "aarch64-linux-android", .jnilib = "arm64-v8a" },
        .{ .name = "android-x64", .abi = "x86_64-linux-android", .triple = "x86_64-linux-android", .jnilib = "x86_64" },
    };
    for (variants) |v| {
        var q = std.Target.Query.parse(.{ .arch_os_abi = v.abi }) catch @panic("bad android target");
        q.android_api_level = @intCast(android_api);
        const target = b.resolveTargetQuery(q);
        const mainm = targetModules(b, o, target, v.name, "src/mobile_android_main.zig", true);
        const sysroot = b.fmt("{s}/toolchains/llvm/prebuilt/{s}/sysroot", .{ ndk, host_tag });
        mainm.addLibraryPath(.{ .cwd_relative = b.fmt("{s}/usr/lib/{s}/{d}", .{ sysroot, v.triple, android_api }) });
        mainm.addLibraryPath(.{ .cwd_relative = b.fmt("{s}/usr/lib/{s}", .{ sysroot, v.triple }) });
        mainm.linkSystemLibrary("log", .{});
        const lib = b.addLibrary(.{ .linkage = .dynamic, .name = "zilt", .root_module = mainm });
        lib.setLibCFile(androidLibcFile(b, ndk, v.triple, android_api, host_tag));
        lib.bundle_compiler_rt = true;
        const install = b.addInstallArtifact(lib, .{
            .dest_dir = .{ .override = .{ .custom = b.fmt("android/jniLibs/{s}", .{v.jnilib}) } },
            .dest_sub_path = "libzilt.so",
        });
        step.dependOn(&install.step);
    }
}

/// NDK 探测：ANDROID_NDK_ROOT / ANDROID_NDK_HOME → SDK/ndk/<候选版本>。
fn findAndroidNdk(b: *std.Build) ?[]const u8 {
    const builtin = @import("builtin");
    const host_tag = if (builtin.os.tag == .windows)
        "windows-x86_64"
    else if (builtin.os.tag == .macos)
        "darwin-x86_64"
    else
        "linux-x86_64";

    const valid = struct {
        fn check(bld: *std.Build, root: []const u8, host: []const u8) bool {
            const sysroot = std.fmt.allocPrint(
                bld.allocator,
                "{s}/toolchains/llvm/prebuilt/{s}/sysroot",
                .{ root, host },
            ) catch return false;
            defer bld.allocator.free(sysroot);
            std.Io.Dir.accessAbsolute(bld.graph.io, sysroot, .{}) catch return false;
            return true;
        }
    };

    if (b.graph.environ_map.get("ANDROID_NDK_ROOT")) |root| {
        if (valid.check(b, root, host_tag)) return b.dupe(root);
    }
    if (b.graph.environ_map.get("ANDROID_NDK_HOME")) |root| {
        if (valid.check(b, root, host_tag)) return b.dupe(root);
    }
    const sdk = b.graph.environ_map.get("ANDROID_HOME") orelse
        b.graph.environ_map.get("ANDROID_SDK_ROOT") orelse
        defaultAndroidSdk(b) orelse return null;
    const versions = [_][]const u8{
        "27.0.12077973", "28.2.13676358", "27.2.12479018", "28.0.13004108",
        "26.3.11579264", "26.1.10909125", "25.2.9519653",  "24.0.8215888",
    };
    for (versions) |v| {
        const root = std.fmt.allocPrint(b.allocator, "{s}/ndk/{s}", .{ sdk, v }) catch return null;
        if (valid.check(b, root, host_tag)) return root;
        b.allocator.free(root);
    }
    return null;
}

fn defaultAndroidSdk(b: *std.Build) ?[]const u8 {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux) return null;
    const path = "/usr/local/lib/android/sdk";
    std.Io.Dir.accessAbsolute(b.graph.io, path, .{}) catch return null;
    return path;
}

/// Zig 交叉编译 Android 所需的 libc 路径文件（NDK sysroot）。
fn androidLibcFile(
    b: *std.Build,
    ndk_root: []const u8,
    triple: []const u8,
    api: u32,
    host_tag: []const u8,
) std.Build.LazyPath {
    const sysroot = std.fmt.allocPrint(
        b.allocator,
        "{s}/toolchains/llvm/prebuilt/{s}/sysroot",
        .{ ndk_root, host_tag },
    ) catch @panic("OOM");
    const libdir = std.fmt.allocPrint(
        b.allocator,
        "{s}/usr/lib/{s}/{d}",
        .{ sysroot, triple, api },
    ) catch @panic("OOM");
    const text = std.fmt.allocPrint(
        b.allocator,
        "include_dir={s}/usr/include\n" ++
            "sys_include_dir={s}/usr/include/{s}\n" ++
            "cc_dir={s}\n" ++
            "crt_dir={s}\n" ++
            "msvc_lib_dir=\n" ++
            "kernel32_lib_dir=\n" ++
            "darwin_sdk_dir=\n",
        .{ sysroot, sysroot, triple, libdir, libdir },
    ) catch @panic("OOM");
    const wf = b.addWriteFiles();
    return wf.add(b.fmt("android-libc-{s}.txt", .{triple}), text);
}
