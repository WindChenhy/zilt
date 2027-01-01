const std = @import("std");
const project = @import("src/project.zig");
const codegen = @import("src/tools/frontend_codegen.zig");
// v0.6.0c：flavor 解析与模板 build.zig 共用同一实现（src/tools/flavor_build.zig）。
const flavor_build = @import("src/tools/flavor_build.zig");

/// 官方纯 Zig 原生插件（共 20 个，含 vault）：统一编译安装到 zig-out/plugins/official/<name>/bin/，
/// 并把各自纯核心 `src/core.zig` 单测挂入 `zig build test` / `zig build test-packages`。
const native_official_plugins = [_][]const u8{
    "calculator", "color",      "compress",    "data-convert", "datetime",
    "dotenv",     "excel",      "image-info",  "json-schema",  "mime",
    "notes",      "path-tools", "s3",          "semver",       "template",
    "text-utils", "uuid",       "validate",    "vault",        "webhook",
};

/// 应用 exe 图标与 VERSIONINFO（Windows PE 资源，v0.1.15）：
/// 资源脚本在 build 期由 project.zig 插值生成（版本号不会漂移），
/// manifest 固定在 src/zilt/assets/app.manifest；project.icon 非空时 icon 指向自定义 .ico。
fn addAppIconResource(b: *std.Build, module: *std.Build.Module, icon_path: ?[]const u8, id: flavor_build.Identity) void {
    const res = @import("src/tools/win_res.zig");
    const assets_dir = "src/zilt/assets";

    var include: std.ArrayListUnmanaged(std.Build.LazyPath) = .empty;
    include.append(b.allocator, b.path(assets_dir)) catch @panic("OOM");

    var icon_file: ?[]const u8 = "zilt.ico";
    if (icon_path) |p| {
        icon_file = std.fs.path.basename(p);
        const dir = std.fs.path.dirname(p) orelse ".";
        if (!std.mem.eql(u8, dir, assets_dir)) include.append(b.allocator, b.path(dir)) catch @panic("OOM");
    }

    // manifest 与 rc 都在构建期生成：rc 里带上 manifest 的内容哈希，
    // 否则 resinator 不把 include 的 manifest 当依赖，改了 manifest 仍会命中旧缓存
    // （实测：改 manifest 后 exe 内嵌的仍是旧内容）。
    const manifest_text = res.renderManifest(b.allocator, .{
        .app_name = id.app_name,
        .publisher = id.publisher,
        .version = id.version,
        .exe_name = id.exe_name,
    }) catch @panic("OOM");

    const hash_comment = std.fmt.allocPrint(
        b.allocator,
        "manifest-hash {x}",
        .{std.hash.Wyhash.hash(0, manifest_text)},
    ) catch "manifest";

    const rc_text = res.renderRc(b.allocator, .{
        .app_name = id.app_name,
        .publisher = id.publisher,
        .version = id.version,
        .exe_name = id.exe_name,
        .icon_file = icon_file,
        .manifest_file = "app.manifest",
        .extra_comment = hash_comment,
    }) catch @panic("OOM");

    const wf = b.addWriteFiles();
    _ = wf.add("app.manifest", manifest_text);
    const rc = wf.add("zilt-app.rc", rc_text);
    include.append(b.allocator, wf.getDirectory()) catch @panic("OOM");
    module.addWin32ResourceFile(.{ .file = rc, .include_paths = include.items });
}

/// GTK 变体的 pkg-config 包名（v0.2.5：build() 里按 -Dgtk 赋值；
/// translate-c 的 include 与 linkLinuxWebviewLibs 共用）。
var gtk_pkg_name: []const u8 = "gtk+-3.0";
var webkit_pkg_name: []const u8 = "webkit2gtk-4.1";

/// pkg-config 的 `-I` 目录（构建 translate-c 需要头文件路径）。
///
/// 只在 linux 目标上调用；宿主没有 pkg-config 或缺少开发包时给出可执行的报错，
/// 而不是让 translate-c 抛一句 `'gtk/gtk.h' file not found`。
fn pkgConfigIncludeDirs(b: *std.Build, packages: []const []const u8) []const []const u8 {
    const alloc = b.allocator;
    const argv = alloc.alloc([]const u8, packages.len + 2) catch @panic("OOM");
    argv[0] = "pkg-config";
    argv[1] = "--cflags-only-I";
    @memcpy(argv[2..], packages);

    const result = std.process.run(alloc, b.graph.io, .{
        .argv = argv,
        .cwd = .inherit,
    }) catch {
        @panic("需要 pkg-config 才能构建 Linux 后端：sudo apt install pkg-config " ++
            "libgtk-4-dev libwebkitgtk-6.0-dev（GTK3 legacy：-Dgtk=gtk3 + libgtk-3-dev libwebkit2gtk-4.1-dev）");
    };
    defer {
        alloc.free(result.stdout);
        alloc.free(result.stderr);
    }
    if (result.term != .exited or result.term.exited != 0) {
        std.log.err("pkg-config 查询失败（{s}）：{s}", .{
            std.mem.join(alloc, " ", packages) catch "?",
            std.mem.trim(u8, result.stderr, " \r\n"),
        });
        @panic("缺少 GTK/WebKitGTK 开发包：sudo apt install libgtk-4-dev libwebkitgtk-6.0-dev" ++
            "（GTK3 legacy：-Dgtk=gtk3 + libgtk-3-dev libwebkit2gtk-4.1-dev）");
    }

    var dirs: std.ArrayListUnmanaged([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, result.stdout, " \t\r\n");
    while (it.next()) |tok| {
        if (std.mem.startsWith(u8, tok, "-I") and tok.len > 2) {
            dirs.append(alloc, alloc.dupe(u8, tok[2..]) catch @panic("OOM")) catch @panic("OOM");
        }
    }
    return dirs.items;
}

/// Linux 的 WebView 依赖（GTK3 + WebKit2GTK 4.1）。
///
/// 注意：Zig 的 `linkSystemLibrary` 会通过 pkg-config 拿到 `-l` 与 `-I`，但
/// **不会**补 `-L`（gtk 的 .pc 里也没有 `-L`，库都在发行版默认目录），链接器因此
/// 报 `unable to find dynamic system library "gtk-3"`。这里显式把 pkg-config 的
/// libdir 加进搜索路径。
fn linkLinuxWebviewLibs(b: *std.Build, module: *std.Build.Module) void {
    module.link_libc = true;
    for (pkgConfigLibDirs(b, &.{ gtk_pkg_name, webkit_pkg_name, "libsoup-3.0" })) |dir| {
        module.addLibraryPath(.{ .cwd_relative = dir });
    }
    module.linkSystemLibrary(gtk_pkg_name, .{});
    module.linkSystemLibrary(webkit_pkg_name, .{});
    module.linkSystemLibrary("libsoup-3.0", .{}); // scheme 响应头（CSP/security.headers）
    module.linkSystemLibrary("x11", .{}); // 全局快捷键 XGrabKey（v0.2.6）
    module.linkSystemLibrary("xext", .{}); // 窗口形状 mask（XShape；GTK4 无 shape API）
}

/// pkg-config 的库搜索目录：`--libs-only-L` 的 `-L` 加上 `--variable=libdir`。
/// 发行版通常前者为空，靠 libdir 兜底。
fn pkgConfigLibDirs(b: *std.Build, packages: []const []const u8) []const []const u8 {
    const alloc = b.allocator;
    var dirs: std.ArrayListUnmanaged([]const u8) = .empty;

    const appendUnique = struct {
        fn add(list: *std.ArrayListUnmanaged([]const u8), a: std.mem.Allocator, dir: []const u8) void {
            for (list.items) |existing| {
                if (std.mem.eql(u8, existing, dir)) return;
            }
            list.append(a, a.dupe(u8, dir) catch @panic("OOM")) catch @panic("OOM");
        }
    }.add;

    const ldflags = runPkgConfig(alloc, b, "--libs-only-L", packages) orelse return dirs.items;
    defer alloc.free(ldflags);
    var it = std.mem.tokenizeAny(u8, ldflags, " \t\r\n");
    while (it.next()) |tok| {
        if (std.mem.startsWith(u8, tok, "-L") and tok.len > 2) appendUnique(&dirs, alloc, tok[2..]);
    }

    for (packages) |pkg| {
        const argv = [_][]const u8{ "pkg-config", "--variable=libdir", pkg };
        const result = std.process.run(alloc, b.graph.io, .{ .argv = &argv, .cwd = .inherit }) catch continue;
        defer {
            alloc.free(result.stdout);
            alloc.free(result.stderr);
        }
        if (result.term != .exited or result.term.exited != 0) continue;
        const dir = std.mem.trim(u8, result.stdout, " \t\r\n");
        if (dir.len != 0) appendUnique(&dirs, alloc, dir);
    }
    return dirs.items;
}

/// 跑一次 pkg-config，返回 stdout（失败 null）。调用方负责 free。
fn runPkgConfig(alloc: std.mem.Allocator, b: *std.Build, flag: []const u8, packages: []const []const u8) ?[]u8 {
    const argv = alloc.alloc([]const u8, packages.len + 2) catch return null;
    argv[0] = "pkg-config";
    argv[1] = flag;
    @memcpy(argv[2..], packages);
    const result = std.process.run(alloc, b.graph.io, .{ .argv = argv, .cwd = .inherit }) catch return null;
    alloc.free(result.stderr);
    if (result.term != .exited or result.term.exited != 0) {
        alloc.free(result.stdout);
        return null;
    }
    return result.stdout;
}

/// 非 Windows 上的 Windows 专用 step：请保留名字（避免 `no step named ...`），
/// 但执行即失败并说明原因与后续计划——比悄悄不存在更有用。
fn windowsOnlyStep(b: *std.Build, name: []const u8, desc: []const u8, target_os: std.Target.Os.Tag) *std.Build.Step {
    const step = b.step(name, desc);
    const msg = b.fmt(
        "`{s}` 依赖 Win32（{s}），当前 target 是 {s}。\n" ++
            "Linux 支持在 v0.2 分阶段推进：工具层先从 Win32 文件/编码 API 解耦，" ++
            "再补 GTK 后端（v0.2.0 起分阶段拆分）。",
        .{ name, desc, @tagName(target_os) },
    );
    step.dependOn(&b.addFail(msg).step);
    return step;
}

/// macOS 框架链接：**所有宿主都用仓库内最小 tbd 桩**（含真 macOS）。
/// ObjC 类/selector 是运行时字符串，桩里只需 libobjc 的几个 C 符号；桩的
/// install-name 与真实 dylib 一致（/usr/lib/libobjc.A.dylib、/System/Library/
/// Frameworks/...），运行时加载器按 install-name 找真库——所以不需要 SDK
/// sysroot。实测：GitHub macos-15 上 Zig 0.17 不自动探测 SDK 框架路径
/// （"searched paths: none"），桩是唯一不依赖 Xcode 环境的方案。
fn linkMacosFrameworks(b: *std.Build, module: *std.Build.Module) void {
    module.link_libc = true; // std.c.getenv
    const stubs = b.path("src/zilt/platform/macos/stubs");
    module.addLibraryPath(stubs);
    module.addFrameworkPath(stubs);
    module.linkSystemLibrary("objc", .{});
    for ([_][]const u8{ "AppKit", "Foundation", "Carbon", "UserNotifications", "IOKit", "CoreFoundation" }) |fw| module.linkFramework(fw, .{});
}

/// macOS 尚未实装的 step：保留名字 + 给出可执行的原因（避免 `no step named`）。
fn macosPendingStep(b: *std.Build, name: []const u8, desc: []const u8, hint: []const u8) *std.Build.Step {
    const step = b.step(name, desc);
    step.dependOn(&b.addFail(b.fmt("`{s}` 在 macOS 上尚未实装：{s}", .{ name, hint })).step);
    return step;
}

/// Win32 导入库（未声明的 extern 会在链接期报 undefined symbol，
/// 因此按需显式列全；MinGW 自带这些导入库，无需 MSVC）。
fn linkWindowsLibs(module: *std.Build.Module) void {
    for ([_][]const u8{ "user32", "gdi32", "ole32", "advapi32", "comdlg32", "shell32", "wtsapi32", "userenv" }) |lib| {
        module.linkSystemLibrary(lib, .{});
    }
}

/// GitHub ubuntu runner 的 Android SDK 默认位置（env 未导出时兜底）。
fn defaultAndroidSdk(b: *std.Build) ?[]const u8 {
    const builtin = @import("builtin");
    if (builtin.os.tag != .linux) return null;
    const path = "/usr/local/lib/android/sdk";
    std.Io.Dir.accessAbsolute(b.graph.io, path, .{}) catch return null;
    return path;
}

/// v0.10.0：Android NDK 探测（CI/本地无需手动导出 NDK 路径）。
/// 解析顺序：ANDROID_NDK_ROOT / ANDROID_NDK_HOME → SDK/ndk/<候选版本>。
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

/// v0.10.0：Zig 交叉编译 Android 所需的 libc 路径文件（NDK sysroot）。
fn androidLibcFile(b: *std.Build, ndk_root: []const u8, triple: []const u8, api: u32) std.Build.LazyPath {
    const builtin = @import("builtin");
    const host_tag = if (builtin.os.tag == .windows)
        "windows-x86_64"
    else if (builtin.os.tag == .macos)
        "darwin-x86_64"
    else
        "linux-x86_64";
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

pub fn build(b: *std.Build) void {
    // 默认 windows-gnu：Zig 自带 MinGW 导入库，无 MSVC 的机器也能开箱构建。
    // 仅在 Windows 宿主生效——`.gnu` ABI 对 macOS 非法（native macos-gnu 无法
    // 提供 libc，CI macos-15 实测），其余宿主走原生探测。
    const default_target: std.Target.Query = if (@import("builtin").os.tag == .windows)
        .{ .abi = .gnu }
    else
        .{};
    const target = b.standardTargetOptions(.{
        .default_target = default_target,
    });
    const optimize = b.standardOptimizeOption(.{});

    // ---- 平台判定（v0.2.0）----
    // Windows 是当前唯一完整后端。非 Windows 上只保留「平台无关」的构建目标：
    //   1. 框架/工具单测（`zig build test`，已可在 Linux 全绿）；
    //   2. 应用 exe —— 它会在 platform/linux/backend.zig 的 @compileError 处停下，
    //      报出「后端未实现」。这是诚实失败，而不是链接一堆 Win32 导入库后的噪声。
    // Windows 专用工具（driver/dev/cli/bundle/keygen/sign/diff/pack/init）不参与
    // 默认 install，对应 step 保留名字但执行即给出原因（见 windowsOnlyStep）。
    const target_os = target.result.os.tag;
    const is_windows = target_os == .windows;
    const is_linux = target_os == .linux;
    const is_macos = target_os == .macos;

    // v0.6.0a/b：flavor + merge-patch。身份/前端在配置期解析一次，打包/资源/CLI/运行时共用。
    const flavor_name = b.option([]const u8, "flavor", "Flavor overlay: loads zilt.<flavor>.json (e.g. dev|beta|prod)");
    const config_path = b.option([]const u8, "config", "Extra JSON merge-patch file (highest priority)");
    const resolved = flavor_build.resolve(b, target_os, flavor_name, config_path, .{
        .app_name = project.app_name,
        .app_id = project.app_id,
        .version = project.version,
        .publisher = project.publisher,
        .channel = "stable",
        .exe_name = project.exe_name,
        .icon = project.icon,
        .single_instance_key = null,
    }, .{
        .dir = project.frontend.dir,
        .dist = project.frontend.dist,
        .dev_command = project.frontend.dev_command,
        .dev_url = project.frontend.dev_url,
        .build_command = project.frontend.build_command,
        .dev_proxy = project.frontend.dev_proxy,
        .wait_timeout_secs = project.frontend.wait_timeout_secs,
    });
    var identity = resolved.identity;
    if (is_windows and !std.mem.endsWith(u8, identity.exe_name, ".exe")) {
        identity.exe_name = b.fmt("{s}.exe", .{identity.exe_name});
    }
    const frontend = resolved.frontend;

    // ---- Linux：GTK 变体（v0.2.5；v0.6.1 起默认 GTK4）----
    // 默认 GTK4 + WebKitGTK 6.0（Ubuntu 24.04+/Debian 13+）；GTK3 legacy 一周期
    // 保留（-Dgtk=gtk3）。选项需先于 meta_opts（打包依赖名按变体投影）。
    const gtk_variant = b.option([]const u8, "gtk", "GTK toolkit variant: gtk4 (default) | gtk3 (legacy)") orelse "gtk4";
    if (!std.mem.eql(u8, gtk_variant, "gtk3") and !std.mem.eql(u8, gtk_variant, "gtk4")) {
        std.debug.print("invalid -Dgtk value (expected gtk4|gtk3)\n", .{});
        @panic("invalid -Dgtk value (expected gtk4|gtk3)");
    }

    const meta_opts_step = b.addOptions();
    meta_opts_step.addOption([]const u8, "flavor", flavor_name orelse "");
    meta_opts_step.addOption([]const u8, "app_name", identity.app_name);
    meta_opts_step.addOption([]const u8, "app_id", identity.app_id);
    meta_opts_step.addOption([]const u8, "publisher", identity.publisher);
    meta_opts_step.addOption([]const u8, "channel", identity.channel);
    meta_opts_step.addOption([]const u8, "version", identity.version);
    meta_opts_step.addOption([]const u8, "exe_name", identity.exe_name);
    meta_opts_step.addOption(?[]const u8, "icon", identity.icon);
    meta_opts_step.addOption(?[]const u8, "single_instance_key", identity.single_instance_key);
    meta_opts_step.addOption([]const u8, "frontend_dir", frontend.dir);
    meta_opts_step.addOption([]const u8, "frontend_dist", frontend.dist);
    meta_opts_step.addOption(?[]const u8, "frontend_dev_command", frontend.dev_command);
    meta_opts_step.addOption(?[]const u8, "frontend_dev_url", frontend.dev_url);
    meta_opts_step.addOption(?[]const u8, "frontend_build_command", frontend.build_command);
    meta_opts_step.addOption(bool, "frontend_dev_proxy", frontend.dev_proxy);
    meta_opts_step.addOption(u32, "frontend_wait_timeout_secs", frontend.wait_timeout_secs);
    // v0.6.1：打包依赖名（deb/rpm/AUR/AppImage）跟随 GTK 变体
    meta_opts_step.addOption(bool, "gtk4", is_linux and std.mem.eql(u8, gtk_variant, "gtk4"));
    const meta_opts = meta_opts_step.createModule();

    // ---- Linux：GTK 变体的 pkg-config 包名 ----
    gtk_pkg_name = if (std.mem.eql(u8, gtk_variant, "gtk4")) "gtk4" else "gtk+-3.0";
    webkit_pkg_name = if (std.mem.eql(u8, gtk_variant, "gtk4")) "webkitgtk-6.0" else "webkit2gtk-4.1";

    // ---- Linux：GTK3 + WebKit2GTK 4.1 绑定（v0.2.0）----
    // Zig 0.17 移除了 @cImport，改为构建期 translate-c：把 capi.h 翻成 Zig 模块。
    // 只在 linux 目标上创建，Windows 构建完全不产生这项成本（约 8 万行、首次 ~1 分钟，
    // 之后由构建缓存复用）。
    const gtk_mod: ?*std.Build.Module = if (is_linux) blk: {
        const tc = b.addTranslateC(.{
            .root_source_file = b.path("src/zilt/platform/linux/capi.h"),
            .target = target,
            .optimize = optimize,
        });
        for (pkgConfigIncludeDirs(b, &.{ gtk_pkg_name, webkit_pkg_name })) |dir| {
            tc.addSystemIncludePath(.{ .cwd_relative = dir });
        }
        break :blk tc.createModule();
    } else null;

    
// zilt 库模块
    const zilt_mod = b.addModule("zilt", .{
        .root_source_file = b.path("src/zilt/root.zig"),
        .target = target,
        .optimize = optimize,
        // v0.6.0b：运行时版本号来自 build graph（src/zilt/version.zig 读 options）；
        // 模板项目的 build.zig 也必须提供同名模块（见 templates/_common/build.zig.tmpl）。
        .imports = if (gtk_mod) |m|
            &.{
                std.Build.Module.Import{ .name = "app_meta_opts", .module = meta_opts },
                std.Build.Module.Import{ .name = "gtk", .module = m },
            }
        else
            &.{std.Build.Module.Import{ .name = "app_meta_opts", .module = meta_opts }},
    });
    @import("src/tools/package_imports.zig").addTo(b, zilt_mod, target, optimize);

    // ---- v0.6.0b/c：window/security overlay → 内容寻址的 flavor 模块 ----
    // 只生成 patch（缺省键不覆盖），应用侧在编译期应用到自己的基础声明上。
    const flavor_mod = flavor_build.addFlavorModule(b, zilt_mod, resolved.merged, target, optimize);

    // 打包器元数据（应用/打包/CLI 共用；v0.6.0a 起读 flavor options）
    const app_meta_mod = b.createModule(.{
        .root_source_file = b.path("src/app_meta.zig"),
        .imports = &.{
            .{ .name = "app_meta_opts", .module = meta_opts },
        },
    });

    // ---- 前端资产 codegen：遍历 dist → 生成 zilt-assets 模块 ----
    // （eager 执行：每次 zig build 都重新枚举，排序保证生成内容稳定 → 缓存友好）
    const dist = frontend.dist;
    // build runner 的 cwd 不保证是项目根——统一绝对路径（joinString）
    const dist_abs = b.root.joinString(b.allocator, dist) catch dist;
    const files = codegen.collectFiles(b.allocator, b.graph.io, dist_abs, &codegen.default_excludes) catch blk: {
        std.log.warn("[zilt] 前端 dist 遍历失败：资产表为空——先运行 `zig build frontend`", .{});
        break :blk &[_][]const u8{};
    };

    // ---- configure 缓存毒性声明（0.17 poisonCache API）----
    // zig build 会缓存 build.zig 求值结果（配置缓存）；下方 Win32 遍历/读取/落盘
    // 对求值缓存不可见——若保持 pure，前端任何变更（改/增/删文件）都不会重跑求值
    // 期 → 资产永不更新（实测踩坑）。dependOn* 声明式依赖也覆盖不了本场景：
    // 依赖集只能在上次求值时确定——新增文件不在旧依赖集内（实测漏新增），
    // 目录依赖遇 dist 缺失/被前端工具删除则 configure 直接 FileSystemFailure
    // 且缓存校验先于重求值（实测永久陷阱）。故按官方语义显式 poison：
    // configure 每次重跑（本段逻辑毫秒级），step 级编译缓存不受影响——内容寻址
    // 目录保证哈希不变时模块源字节不变 → 编译缓存仍命中，不会无谓重链。
    b.graph.poisonCache();

    // ---- 内容寻址资产目录（v0.1.5 修复）----
    // 之前的 WriteFiles 方案有两个实测坑：(1) addCopyFile 引用 dist 源文件，前端哈希
    // 改名后陈旧 manifest 因旧文件缺失直接构建失败；(2) 内联字节的 manifest 不跟踪
    // **同名文件内容变更**——原地编辑 app.js 后 zig build 命中缓存，exe 嵌入旧资产。
    // 改为：聚合内容哈希作目录名，把 assets.zig + payload/ 写成**真实文件**，模块
    // 直接指向该目录——内容变 → 目录名变 → 模块源必变 → 必然重编；旧目录保留，
    // 陈旧缓存引用永远安全。
    const assets_root = ".zilt-cache-assets";
    {
        var h = std.hash.Wyhash.init(0);
        for (files) |rel| {
            h.update(rel);
            const abs = codegen.fsJoin(b.allocator, dist_abs, rel) catch unreachable;
            defer b.allocator.free(abs);
            if (codegen.readFileAlloc(b.allocator, b.graph.io, abs)) |bytes| {
                h.update(bytes);
                b.allocator.free(bytes);
            }
        }
        // 哈希里混入生成器版本（gz 策略/表格式变化时也换目录）
        h.update("zilt-assets-v3");
        const dir_hash = h.final();
        codegen.payload_dir_buf = std.fmt.allocPrint(b.allocator, "{s}/{x:0>8}", .{ assets_root, dir_hash }) catch @panic("OOM");
    }
    const payload_dir = codegen.payload_dir_buf.?;
    const payload_dir_abs = b.root.joinString(b.allocator, payload_dir) catch payload_dir;
    codegen.ensureDirDeep(b.allocator, b.graph.io, payload_dir_abs) catch @panic("assets dir create failed");

    // ---- 资产预压缩（Phase C）：>8KB 且 gzip 收益 ≥10% 的文件只嵌 .gz ----
    const gz_flags = b.allocator.alloc(bool, files.len) catch @panic("OOM");
    for (files, 0..) |rel, i| {
        gz_flags[i] = false;
        const abs = codegen.fsJoin(b.allocator, dist_abs, rel) catch unreachable;
        defer b.allocator.free(abs);
        const bytes = codegen.readFileAlloc(b.allocator, b.graph.io, abs) orelse continue;
        defer b.allocator.free(bytes);
        if (bytes.len <= codegen.gzip_min_size) continue;
        const gz = codegen.gzipCompress(b.allocator, bytes) catch continue;
        defer b.allocator.free(gz);
        if (!codegen.gzipWorthwhile(bytes.len, gz.len)) continue;
        gz_flags[i] = true;
        const gz_dst = std.fmt.allocPrint(b.allocator, "{s}/payload/{s}.gz", .{ payload_dir_abs, rel }) catch unreachable;
        defer b.allocator.free(gz_dst);
        codegen.ensureDirDeep(b.allocator, b.graph.io, std.fs.path.dirname(gz_dst) orelse ".") catch @panic("mkdir failed");
        if (!codegen.writeFilePayload(b.allocator, b.graph.io, gz_dst, gz)) @panic("payload gz write failed");
    }
    const generated = codegen.generateAssetsZig(b.allocator, files, gz_flags) catch @panic("assets codegen OOM");
    const assets_zig_path = std.fmt.allocPrint(b.allocator, "{s}/assets.zig", .{payload_dir_abs}) catch unreachable;
    if (!codegen.writeFilePayload(b.allocator, b.graph.io, assets_zig_path, generated)) @panic("assets.zig write failed");
    for (files) |rel| {
        const fs_rel = codegen.fsJoin(b.allocator, dist_abs, rel) catch unreachable;
        defer b.allocator.free(fs_rel);
        const bytes = codegen.readFileAlloc(b.allocator, b.graph.io, fs_rel) orelse @panic("payload read failed");
        defer b.allocator.free(bytes);
        const payload_dst = std.fmt.allocPrint(b.allocator, "{s}/payload/{s}", .{ payload_dir_abs, rel }) catch unreachable;
        defer b.allocator.free(payload_dst);
        codegen.ensureDirDeep(b.allocator, b.graph.io, std.fs.path.dirname(payload_dst) orelse ".") catch @panic("mkdir failed");
        if (!codegen.writeFilePayload(b.allocator, b.graph.io, payload_dst, bytes)) @panic("payload write failed");
    }
    const assets_mod = b.createModule(.{
        .root_source_file = b.path(codegen.fsJoinRel(b.allocator, payload_dir, "assets.zig") catch unreachable),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
        },
    });
    // 注：资产在构建图求值期已生成（内容寻址、幂等），不再需要手动 assets step

    // 应用配置（命令/事件/资产）——主程序与 gen 工具共用
    const app_config_mod = b.createModule(.{
        .root_source_file = b.path("src/app_config.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
            .{ .name = "zilt_assets", .module = assets_mod },
            .{ .name = "flavor_gen", .module = flavor_mod },
        },
    });

    // 示例应用
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
            .{ .name = "app_config", .module = app_config_mod },
            .{ .name = "app_meta", .module = app_meta_mod },
            .{ .name = "flavor_gen", .module = flavor_mod },
        },
    });

    const exe = b.addExecutable(.{
        .name = flavor_build.exeStem(identity.exe_name),
        .root_module = exe_mod,
    });
    // libgmodule 的 dlopen/dlerror 等符号由 libc 提供（glibc 2.34+ 并入）；
    // ReleaseSafe 链接默认 --no-allow-shlib-undefined 会误报——显式允许
    exe.linker_allow_shlib_undefined = true;
    if (is_windows) {
        // GUI 子系统：双击/安装后运行不弹出控制台窗口（日志仍写 zilt.log）
        exe.subsystem = .windows;
        // Windows 系统库（Win32 extern 声明所需的导入库）
        linkWindowsLibs(exe_mod);
        addAppIconResource(b, exe_mod, identity.icon, identity);
    } else if (is_linux) {
        linkLinuxWebviewLibs(b, exe_mod);
    }

    b.installArtifact(exe);

    // ---- v0.3.4：侧车资源（project.resources）→ zig-out/bin/resources/**（exe 旁）----
    // 资源原样分发（无内容寻址）；目录缺失/为空静默跳过（模板项目未声明时零开销）。
    {
        // b.addInstallDirectory 是惰性 step（构建时由 install 拷贝）——configure 期
        // 只需判断目录是否存在（configure 缓存毒性由既有 poisonCache 兜底）。
        for (project.resources) |res_path| {
            var dir = std.Io.Dir.cwd();
            var io = std.Io.Threaded.init(b.allocator, .{});
            defer io.deinit();
            const st = dir.statFile(io.io(), res_path, .{}) catch continue;
            if (st.kind == .directory) {
                const inst = b.addInstallDirectory(.{
                    .source_dir = .{ .cwd_relative = res_path },
                    .install_dir = .{ .custom = b.fmt("bin/{s}", .{res_path}) },
                    .install_subdir = "",
                    .exclude_extensions = &.{},
                });
                b.getInstallStep().dependOn(&inst.step);
            } else {
                const inst = b.addInstallFileWithDir(.{ .cwd_relative = res_path }, .{ .custom = b.fmt("bin/{s}", .{res_path}) }, std.fs.path.basename(res_path));
                b.getInstallStep().dependOn(&inst.step);
            }
        }
    }

    // ---- v0.3.11 E1b：external_bin sidecar → exe 旁（<name>[.exe]）----
    // 源文件约定 bin/<name>-<triple>[.exe]（triple 由 target 推导）；缺失静默跳过。
    {
        const sidecar_triple = blk: {
            const os_tag = @tagName(target.result.os.tag);
            const arch_tag = @tagName(target.result.cpu.arch);
            break :blk std.fmt.allocPrint(b.allocator, "{s}-{s}-gnu", .{ arch_tag, os_tag }) catch "";
        };
        for (project.external_bin) |name| {
            const ext: []const u8 = if (target.result.os.tag == .windows) ".exe" else "";
            const src_name = std.fmt.allocPrint(b.allocator, "bin/{s}-{s}{s}", .{ name, sidecar_triple, ext }) catch continue;
            var dir = std.Io.Dir.cwd();
            var io_sidecar = std.Io.Threaded.init(b.allocator, .{});
            defer io_sidecar.deinit();
            _ = dir.statFile(io_sidecar.io(), src_name, .{}) catch continue; // 缺失跳过
            const dst_name = std.fmt.allocPrint(b.allocator, "{s}{s}", .{ name, ext }) catch continue;
            const inst = b.addInstallFileWithDir(.{ .cwd_relative = src_name }, .{ .custom = "bin" }, dst_name);
            b.getInstallStep().dependOn(&inst.step);
        }
    }

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run the demo app");
    run_step.dependOn(&run_cmd.step);

    // ---- 前端构建（build_command；vanilla 无构建步骤 → no-op） ----
    const frontend_step = b.step("frontend", "Build the frontend (project.frontend.build_command)");
    if (frontend.build_command) |cmd| {
        // build_command 是 shell 片段（`npm run build` 之类），需要对应平台的 shell：
        // Windows 用 cmd /C，其余用 sh -c（v0.2.0）。
        const fr = if (is_windows)
            b.addSystemCommand(&.{ "cmd", "/C", cmd })
        else
            b.addSystemCommand(&.{ "sh", "-c", cmd });
        fr.setCwd(b.path(frontend.dir));
        frontend_step.dependOn(&fr.step);
    } else {
        // 无构建命令（vanilla）：资产在构建图求值期已生成，无需动作
    }

    // ---- TS 绑定生成 → frontend/bindings/zilt.ts ----
    const gen_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/gen_bindings.zig"),
        // v0.7.3：生成器在构建期执行 → 必须保持 HOST（ARM64 交叉构建时也跑 x64）
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
            .{ .name = "app_config", .module = app_config_mod },
        },
    });
    const gen_exe = b.addExecutable(.{
        .name = "zilt-gen-bindings",
        .root_module = gen_mod,
    });
    const gen_run = b.addRunArtifact(gen_exe);
    const gen_step = b.step("gen", "Generate frontend TS bindings");
    gen_step.dependOn(&gen_run.step);

    // ---- v0.8.4：插件 API 文档生成 / 漂移检查 ----
    const plugin_api_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/gen_plugin_api.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "zilt", .module = zilt_mod }},
    });
    const plugin_api_exe = b.addExecutable(.{ .name = "zilt-gen-plugin-api", .root_module = plugin_api_mod });
    const plugin_api_run = b.addRunArtifact(plugin_api_exe);
    const plugin_api_step = b.step("gen-plugin-api", "Generate docs/PLUGIN_API.md");
    plugin_api_step.dependOn(&plugin_api_run.step);
    const plugin_api_check_run = b.addRunArtifact(plugin_api_exe);
    plugin_api_check_run.setEnvironmentVariable("ZILT_CHECK_PLUGIN_API", "1");
    const plugin_api_check_step = b.step("check-plugin-api", "Verify docs/PLUGIN_API.md matches the generator");
    plugin_api_check_step.dependOn(&plugin_api_check_run.step);

    // ---- v0.10.13：README / docs/ZILT.md 能力数字与 interface.zig 对照 ----
    const check_docs_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/check_docs.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "zilt", .module = zilt_mod }},
    });
    const check_docs_exe = b.addExecutable(.{ .name = "zilt-check-docs", .root_module = check_docs_mod });
    const check_docs_run = b.addRunArtifact(check_docs_exe);
    const check_docs_step = b.step("check-docs", "Verify README / docs/ZILT.md capability numbers against interface.zig");
    check_docs_step.dependOn(&check_docs_run.step);

    // ---- v0.11.6：1.0 治理门禁（API 冻结清单 / 弃用矩阵 / 安全文档归档）----
    const check_gov_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/check_governance.zig"),
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{.{ .name = "zilt", .module = zilt_mod }},
    });
    const check_gov_exe = b.addExecutable(.{ .name = "zilt-check-governance", .root_module = check_gov_mod });
    const check_gov_run = b.addRunArtifact(check_gov_exe);
    const check_gov_step = b.step("check-governance", "Verify API freeze list, deprecation matrix and security archive docs");
    check_gov_step.dependOn(&check_gov_run.step);

    // ---- capability 清单（v0.1.11）：构建时由编译期 security 配置生成 ----
    const cap_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/gen_capabilities.zig"),
        // v0.7.3：构建期执行 → HOST
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
            .{ .name = "app_config", .module = app_config_mod },
        },
    });
    const cap_exe = b.addExecutable(.{ .name = "zilt-gen-capabilities", .root_module = cap_mod });
    const cap_run = b.addRunArtifact(cap_exe);
    const cap_step = b.step("capabilities", "Generate the runtime capability manifest");
    cap_step.dependOn(&cap_run.step);
    gen_step.dependOn(&cap_run.step);
    // 清单是给前端用的构建期产物（不参与编译），Linux 上先不挂到默认 install：
    // 它会编译同一份 zilt_mod，从而遮蔽真正的「后端未实现」报错。
    if (is_windows) b.getInstallStep().dependOn(&cap_run.step);

    // ---- v0.1.17：WebDriver 自动化驱动（msedgedriver / WebKitWebDriver W3C 协议） ----
    const driver_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/driver.zig"),
        .target = target,
        .optimize = optimize,
        // Linux 侧 std.c.getenv / extern "c"（setenv/kill）需要 libc
        .link_libc = !is_windows,
    });
    const driver_exe = b.addExecutable(.{
        .name = "zilt-driver",
        .root_module = driver_mod,
    });
    if (is_windows) {
        driver_mod.linkSystemLibrary("shell32", .{});
        const driver_install = b.addInstallArtifact(driver_exe, .{});
        b.getInstallStep().dependOn(&driver_install.step);

        // e2e：对构建产物跑 WebDriver（无 msedgedriver 时 SKIP）
        const e2e_run = b.addRunArtifact(driver_exe);
        e2e_run.addArg(b.fmt("zig-out\\bin\\{s}.exe", .{exe.name}));
        e2e_run.step.dependOn(b.getInstallStep());
        const e2e_step = b.step("e2e", "Run WebDriver E2E against the built app (SKIP without msedgedriver)");
        e2e_step.dependOn(&e2e_run.step);
    } else if (is_linux) {
        // v0.2.9：WebKitWebDriver 后端（webkit2gtk-driver 包；缺失 SKIP(3)）
        const driver_install = b.addInstallArtifact(driver_exe, .{});
        b.getInstallStep().dependOn(&driver_install.step);
        const e2e_run = b.addRunArtifact(driver_exe);
        e2e_run.addArg(b.fmt("zig-out/bin/{s}", .{exe.name}));
        e2e_run.step.dependOn(b.getInstallStep());
        const e2e_step = b.step("e2e", "Run WebDriver E2E against the built app (SKIP without WebKitWebDriver)");
        e2e_step.dependOn(&e2e_run.step);
    } else {
        _ = windowsOnlyStep(b, "e2e", "WebDriver E2E", target_os);
    }

    // ---- v0.9.0：iOS 静态库（`libzilt.a`，device + 两种模拟器）----
    // 关键点：**静态归档允许未解析符号**，所以不需要 Apple SDK 也能构建——
    // Windows/Linux 上就能做「编译 + 归档」检查，真实链接/运行由 macOS CI（Xcode）承担。
    // 每个 ABI 都要一套独立的模块图（Zig 的模块绑定 target，不能跨目标复用）。
    {
        const ios_step = b.step("mobile-ios-lib", "构建 iOS 静态库（device + simulator，无需 Xcode）");
        const variants = [_]struct { name: []const u8, abi: []const u8 }{
            .{ .name = "ios-arm64", .abi = "aarch64-ios" },
            .{ .name = "ios-sim-arm64", .abi = "aarch64-ios-simulator" },
            .{ .name = "ios-sim-x64", .abi = "x86_64-ios-simulator" },
        };
        const assets_rel = codegen.fsJoinRel(b.allocator, payload_dir, "assets.zig") catch unreachable;
        for (variants) |v| {
            const q = std.Target.Query.parse(.{ .arch_os_abi = v.abi }) catch @panic("bad ios target");
            const ios_target = b.resolveTargetQuery(q);
            const zm = b.addModule(b.fmt("zilt-{s}", .{v.name}), .{
                .root_source_file = b.path("src/zilt/root.zig"),
                .target = ios_target,
                .optimize = optimize,
                .imports = &.{std.Build.Module.Import{ .name = "app_meta_opts", .module = meta_opts }},
            });
            @import("src/tools/package_imports.zig").addTo(b, zm, ios_target, optimize);
            const fm = flavor_build.addFlavorModule(b, zm, resolved.merged, ios_target, optimize);
            const am = b.createModule(.{
                .root_source_file = b.path(assets_rel),
                .target = ios_target,
                .optimize = optimize,
                .imports = &.{.{ .name = "zilt", .module = zm }},
            });
            const cfgm = b.createModule(.{
                .root_source_file = b.path("src/app_config.zig"),
                .target = ios_target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "zilt", .module = zm },
                    .{ .name = "zilt_assets", .module = am },
                    .{ .name = "flavor_gen", .module = fm },
                },
            });
            const metam = b.createModule(.{
                .root_source_file = b.path("src/app_meta.zig"),
                .target = ios_target,
                .optimize = optimize,
                .imports = &.{.{ .name = "app_meta_opts", .module = meta_opts }},
            });
            const mainm = b.createModule(.{
                .root_source_file = b.path("src/mobile_ios_main.zig"),
                .target = ios_target,
                .optimize = optimize,
                .link_libc = true,
                .imports = &.{
                    .{ .name = "zilt", .module = zm },
                    .{ .name = "app_config", .module = cfgm },
                    .{ .name = "app_meta", .module = metam },
                },
            });
            const lib = b.addLibrary(.{ .linkage = .static, .name = "zilt", .root_module = mainm });
            // 静态库默认**不带** compiler_rt：ld64 链接时会缺 __multf3/__netf2/roundf128
            // 等 f128 builtins（CI 首跑实证）。显式打进去，Xcode/clang 侧就不用再管。
            lib.bundle_compiler_rt = true;
            const install = b.addInstallArtifact(lib, .{
                .dest_dir = .{ .override = .{ .custom = b.fmt("ios/{s}", .{v.name}) } },
                .dest_sub_path = "libzilt.a",
            });
            ios_step.dependOn(&install.step);
        }
    }

    // ---- v0.10.0：Android 共享库（`libzilt.so`，NDK 双 ABI）----
    // Gradle 侧从 zig-out/android/jniLibs/<abi>/libzilt.so 打包；
    // 需要 Android SDK + NDK（ANDROID_NDK_ROOT 或 ANDROID_HOME/ndk/<r27>）。
    {
        const android_step = b.step("mobile-android-lib", "构建 Android 共享库（arm64-v8a + x86_64，需 NDK）");
        if (findAndroidNdk(b)) |ndk| {
            const android_api: u32 = 26;
            const builtin = @import("builtin");
            const host_tag = if (builtin.os.tag == .windows)
                "windows-x86_64"
            else if (builtin.os.tag == .macos)
                "darwin-x86_64"
            else
                "linux-x86_64";
            const variants = [_]struct {
                name: []const u8,
                abi: []const u8,
                triple: []const u8,
                jnilib: []const u8,
            }{
                .{ .name = "android-arm64", .abi = "aarch64-linux-android", .triple = "aarch64-linux-android", .jnilib = "arm64-v8a" },
                .{ .name = "android-x64", .abi = "x86_64-linux-android", .triple = "x86_64-linux-android", .jnilib = "x86_64" },
            };
            const assets_rel = codegen.fsJoinRel(b.allocator, payload_dir, "assets.zig") catch unreachable;
            for (variants) |v| {
                var q = std.Target.Query.parse(.{ .arch_os_abi = v.abi }) catch @panic("bad android target");
                // Zig 0.17 的 Android API level 走独立字段（不是 os_version_min）
                q.android_api_level = @intCast(android_api);
                const android_target = b.resolveTargetQuery(q);
                const zm = b.addModule(b.fmt("zilt-{s}", .{v.name}), .{
                    .root_source_file = b.path("src/zilt/root.zig"),
                    .target = android_target,
                    .optimize = optimize,
                    .imports = &.{std.Build.Module.Import{ .name = "app_meta_opts", .module = meta_opts }},
                });
                @import("src/tools/package_imports.zig").addTo(b, zm, android_target, optimize);
                const fm = flavor_build.addFlavorModule(b, zm, resolved.merged, android_target, optimize);
                const am = b.createModule(.{
                    .root_source_file = b.path(assets_rel),
                    .target = android_target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "zilt", .module = zm }},
                });
                const cfgm = b.createModule(.{
                    .root_source_file = b.path("src/app_config.zig"),
                    .target = android_target,
                    .optimize = optimize,
                    .imports = &.{
                        .{ .name = "zilt", .module = zm },
                        .{ .name = "zilt_assets", .module = am },
                        .{ .name = "flavor_gen", .module = fm },
                    },
                });
                const metam = b.createModule(.{
                    .root_source_file = b.path("src/app_meta.zig"),
                    .target = android_target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "app_meta_opts", .module = meta_opts }},
                });
                const mainm = b.createModule(.{
                    .root_source_file = b.path("src/mobile_android_main.zig"),
                    .target = android_target,
                    .optimize = optimize,
                    .link_libc = true,
                    .imports = &.{
                        .{ .name = "zilt", .module = zm },
                        .{ .name = "app_config", .module = cfgm },
                        .{ .name = "app_meta", .module = metam },
                    },
                });
                const sysroot = b.fmt("{s}/toolchains/llvm/prebuilt/{s}/sysroot", .{ ndk, host_tag });
                mainm.addLibraryPath(.{ .cwd_relative = b.fmt("{s}/usr/lib/{s}/{d}", .{ sysroot, v.triple, android_api }) });
                mainm.addLibraryPath(.{ .cwd_relative = b.fmt("{s}/usr/lib/{s}", .{ sysroot, v.triple }) });
                mainm.linkSystemLibrary("log", .{});
                const lib = b.addLibrary(.{ .linkage = .dynamic, .name = "zilt", .root_module = mainm });
                lib.setLibCFile(androidLibcFile(b, ndk, v.triple, android_api));
                lib.bundle_compiler_rt = true;
                const install = b.addInstallArtifact(lib, .{
                    .dest_dir = .{ .override = .{ .custom = b.fmt("android/jniLibs/{s}", .{v.jnilib}) } },
                    .dest_sub_path = "libzilt.so",
                });
                android_step.dependOn(&install.step);
            }
        } else {
            android_step.dependOn(&b.addFail(
                "`mobile-android-lib` 需要 Android NDK：设置 ANDROID_NDK_ROOT，或把 NDK 装在 " ++
                    "$ANDROID_HOME/ndk/<版本>（推荐 r27 = 27.0.12077973）。",
            ).step);
        }
    }

    // ---- v0.7.0：demo 插件（进程外插件回环冒烟用）----
    // 安装布局 zig-out/plugins/demo/{zilt-plugin.json, bin/demo-plugin(.exe)}——
    // 应用 Config.plugins 以 "zig-out/plugins/demo" 为来源装载。
    {
        const dp_mod = b.createModule(.{
            .root_source_file = b.path("src/tools/demo_plugin.zig"),
            .target = target,
            .optimize = optimize,
        });
        const dp_exe = b.addExecutable(.{
            .name = "demo-plugin",
            .root_module = dp_mod,
        });
        const dp_install = b.addInstallArtifact(dp_exe, .{
            .dest_dir = .{ .override = .{ .custom = "plugins/demo/bin" } },
        });
        b.getInstallStep().dependOn(&dp_install.step);
        const dp_manifest = b.addInstallFileWithDir(
            b.path("plugins/demo/zilt-plugin.json"),
            .{ .custom = "plugins/demo" },
            "zilt-plugin.json",
        );
        b.getInstallStep().dependOn(&dp_manifest.step);
        // v0.7.2：pilot-store 试点插件（Node，整目录安装）
        b.getInstallStep().dependOn(&b.addInstallDirectory(.{
            .source_dir = b.path("plugins/pilot-store"),
            .install_dir = .{ .custom = "plugins" },
            .install_subdir = "pilot-store",
        }).step);
        // v0.8.3：官方插件树（递归发现；安装后 zig-out/plugins/official/<name>/）
        b.getInstallStep().dependOn(&b.addInstallDirectory(.{
            .source_dir = b.path("plugins/official"),
            .install_dir = .{ .custom = "plugins" },
            .install_subdir = "official",
        }).step);
        // 官方 Zig 原生插件（纯 plugin-kit 进程外入口，不依赖 Node 运行时）：
        // 编译后安装到 zig-out/plugins/official/<name>/bin/<name>[.exe]，与上方复制的 manifest/README 合并为完整插件目录。
        {
            const native_kit_dep = b.dependency("zilt_plugin_kit", .{ .target = target, .optimize = optimize });
            for (native_official_plugins) |name| {
                const plugin_mod = b.createModule(.{
                    .root_source_file = b.path(b.fmt("plugins/official/{s}/src/main.zig", .{name})),
                    .target = target,
                    .optimize = optimize,
                });
                plugin_mod.addImport("plugin_kit", native_kit_dep.module("plugin_kit"));
                const plugin_exe = b.addExecutable(.{ .name = name, .root_module = plugin_mod });
                const plugin_install = b.addInstallArtifact(plugin_exe, .{
                    .dest_dir = .{ .override = .{ .custom = b.fmt("plugins/official/{s}/bin", .{name}) } },
                });
                b.getInstallStep().dependOn(&plugin_install.step);
            }
        }
    }

    // ---- dev：spawn dev 命令 → TCP 等待 → 应用直连 devUrl（HMR） ----
    const dev_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/dev.zig"),
        .target = target,
        .optimize = optimize,
    });
    const dev_exe = b.addExecutable(.{
        .name = "zilt-dev",
        .root_module = dev_mod,
    });
    if (is_windows) {
        dev_mod.linkSystemLibrary("ws2_32", .{});
        dev_mod.linkSystemLibrary("shell32", .{});
        // v0.1.17：dev 工具也装到 zig-out/bin（此前只在 zig-cache 里，用户拿不到）
        b.getInstallStep().dependOn(&b.addInstallArtifact(dev_exe, .{}).step);
        const dev_run = b.addRunArtifact(dev_exe);
        // v0.1.17：跑 zig-out/bin 的真实产物（而非 .zig-cache 内的 hash 目录副本）——
        // 热重启监视/重启都指向同一稳定路径；重建后 install 覆盖该文件即可触发。
        dev_run.addArg(b.fmt("zig-out\\bin\\{s}.exe", .{exe.name}));
        dev_run.addArg(frontend.dev_command orelse "-");
        dev_run.addArg(frontend.dev_url orelse "-");
        dev_run.addArg(std.fmt.allocPrint(b.allocator, "{d}", .{frontend.wait_timeout_secs}) catch "90");
        dev_run.addArg(frontend.dir);
        dev_run.addArg(if (frontend.dev_proxy) "1" else "-"); // 反代模式标志（Phase C）

        dev_run.step.dependOn(&gen_run.step);
        dev_run.step.dependOn(b.getInstallStep());
        const dev_step = b.step("dev", "Run frontend dev server + app (HMR)");
        dev_step.dependOn(&dev_run.step);
    } else if (is_macos or is_linux) {
        // macOS / Linux 的 dev 在下方 rel_app 声明后注册（scripts/dev.sh）
    } else {
        _ = windowsOnlyStep(b, "dev", "frontend dev server + app (HMR)", target_os);
    }

    // ---- 单元测试（框架 + 工具） ----
    // v0.3.19：Linux 测试图补入 gtk_compat 等模块后，测试产物会真实引用 gtk_init
    // （此前只有纯逻辑函数被分析，从未需要链接 GTK）——补上与 exe 相同的系统库。
    if (is_linux) {
        linkLinuxWebviewLibs(b, zilt_mod);
    } else if (is_macos) {
        // 测试产物同样引用 platform/mod → macos backend（std.c.getenv / objc_msgSend）
        linkMacosFrameworks(b, zilt_mod);
    }
    const unit_tests = b.addTest(.{ .root_module = zilt_mod });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run unit tests");
    // v0.12.4：独立包的独立测试套件（不依赖桌面壳；CI / 本地可单独 `zig build test-packages`）
    const packages_test_step = b.step("test-packages", "Run standalone packages unit tests");
    {
        for (@import("src/tools/package_imports.zig").standaloneModules(b, target, optimize)) |pm| {
            const t = b.addTest(.{ .root_module = pm });
            packages_test_step.dependOn(&b.addRunArtifact(t).step);
            test_step.dependOn(&b.addRunArtifact(t).step);
        }
        // 官方 Zig 插件纯核心模块（仅 std、无桌面壳依赖）单元测试同步纳入 zig build test。
        for (native_official_plugins) |name| {
            const core_mod = b.createModule(.{
                .root_source_file = b.path(b.fmt("plugins/official/{s}/src/core.zig", .{name})),
                .target = target,
                .optimize = optimize,
            });
            const core_tests = b.addTest(.{ .root_module = core_mod });
            const run_core = b.addRunArtifact(core_tests);
            packages_test_step.dependOn(&run_core.step);
            test_step.dependOn(&run_core.step);
        }
    }
    // v0.4.4：无 Mac 开发 macOS 时的交叉检查——只编译测试产物、不执行。
    // `zig build test -Dtarget=aarch64-macos -Dtest-compile-only=true`
    const test_compile_only = b.option(bool, "test-compile-only", "Compile test binaries without running them (cross-target check)") orelse false;
    if (!test_compile_only) test_step.dependOn(&run_unit_tests.step);

    const tools_test_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/tests.zig"),
        .target = target,
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
            .{ .name = "app_config", .module = app_config_mod },
        },
    });
    const tools_tests = b.addTest(.{ .root_module = tools_test_mod });
    const run_tools_tests = b.addRunArtifact(tools_tests);
    if (test_compile_only) {
        test_step.dependOn(&unit_tests.step);
        test_step.dependOn(&tools_tests.step);
    } else {
        test_step.dependOn(&run_tools_tests.step);
    }

    // ---- 打包器（exe → dist/ 便携 zip + NSIS 安装器） ----
    const rel_app_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = .ReleaseSafe, // 分发产物用 Release
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
            .{ .name = "app_config", .module = app_config_mod },
            .{ .name = "app_meta", .module = app_meta_mod },
            .{ .name = "flavor_gen", .module = flavor_mod },
        },
    });
    const rel_app = b.addExecutable(.{
        .name = flavor_build.exeStem(identity.exe_name),
        .root_module = rel_app_mod,
    });
    rel_app.linker_allow_shlib_undefined = true; // 同上（libgmodule 的 dl* 在 libc）
    if (is_windows) {
        rel_app.subsystem = .windows; // 分发产物无控制台窗口
        linkWindowsLibs(rel_app_mod);
        addAppIconResource(b, rel_app_mod, identity.icon, identity);
    } else if (is_linux) {
        linkLinuxWebviewLibs(b, rel_app_mod);
    } else if (is_macos) {
        linkMacosFrameworks(b, rel_app_mod);
    }

    // ---- v0.1.17：zilt CLI（doctor / info / version）----
    const cli_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/cli.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
            .{ .name = "app_meta", .module = app_meta_mod },
        },
    });
    // mobile_cli 的 getEnv 走 std.c.getenv（非 Windows）——显式链 libc，
    // 避免 Linux 上 std.c.getenv 在链接期缺符号。
    if (!is_windows) cli_mod.link_libc = true;
    const cli_exe = b.addExecutable(.{ .name = "zilt", .root_module = cli_mod });
    if (is_windows) {
        cli_mod.linkSystemLibrary("user32", .{});
        cli_mod.linkSystemLibrary("advapi32", .{});
        cli_mod.linkSystemLibrary("shell32", .{});
        b.installArtifact(cli_exe);

        // 便捷 step（0.17 的 Build 无 args 字段，故按子命令各建一个 step）
        const doctor_run = b.addRunArtifact(cli_exe);
        doctor_run.addArg("doctor");
        const doctor_step = b.step("doctor", "Run `zilt doctor` (build environment check)");
        doctor_step.dependOn(&doctor_run.step);

        const info_run = b.addRunArtifact(cli_exe);
        info_run.addArg("info");
        const info_step = b.step("info", "Run `zilt info` (project config summary)");
        info_step.dependOn(&info_run.step);
    } else {
        // v0.2.8：cli.zig 跨平台化（argv/文件检查走 Args.Iterator + std.Io；
        // doctor 平台分派：Windows 查 WebView2/makensis，Linux 查 pkg-config 链）
        b.installArtifact(cli_exe);
        const doctor_run = b.addRunArtifact(cli_exe);
        doctor_run.addArg("doctor");
        const doctor_step = b.step("doctor", "Run `zilt doctor` (build environment check)");
        doctor_step.dependOn(&doctor_run.step);

        const info_run = b.addRunArtifact(cli_exe);
        info_run.addArg("info");
        const info_step = b.step("info", "Run `zilt info` (project config summary)");
        info_step.dependOn(&info_run.step);
    }

    const bundle_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/bundle.zig"),
        // v0.7.3：打包工具保持 HOST（与 Linux pack 同款约束）——ARM64 交叉构建时
        // 工具本身必须是宿主可执行的 x64 exe，产物架构由 argv[2] 传入。
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
            .{ .name = "app_meta", .module = app_meta_mod },
        },
    });
    const bundle_exe = b.addExecutable(.{
        .name = "zilt-bundle",
        .root_module = bundle_mod,
    });
    if (is_windows) {
        bundle_mod.linkSystemLibrary("shell32", .{}); // CommandLineToArgvW
        const bundle_run = b.addRunArtifact(bundle_exe);
        bundle_run.addArtifactArg(rel_app); // argv[1] = Release exe 路径
        bundle_run.addArg(@tagName(target.result.cpu.arch)); // argv[2] = 产物架构
        const bundle_step = b.step("bundle", "Package distributables into dist/");
        bundle_step.dependOn(&bundle_run.step);
    } else {
        _ = windowsOnlyStep(b, "bundle", "package distributables into dist/", target_os);
    }

    // ---- 更新签名工具：keygen / sign ----
    // v0.3.1：三件套跨平台（env 走 Init.environ_map、文件走 std.Io、熵源 std.Io.random）
    const keygen = b.addExecutable(.{
        .name = "zilt-keygen",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tools/gen_keys.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const sign = b.addExecutable(.{
        .name = "zilt-sign",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tools/sign_update.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    // ---- 差分包生成（zilt-patch v1）----
    const diff_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/diff_patch.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
        },
    });
    const diff_exe = b.addExecutable(.{ .name = "zilt-diff", .root_module = diff_mod });

    // ---- 跨平台打包编排（msi/macos/appimage/deb/rpm/sign）----
    const pack_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/pack.zig"),
        // v0.7.3：同 bundle——工具保持 HOST，产物架构走 argv[2]
        .target = b.graph.host,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zilt", .module = zilt_mod },
            .{ .name = "app_meta", .module = app_meta_mod },
        },
    });
    const pack_exe = b.addExecutable(.{ .name = "zilt-pack", .root_module = pack_mod });

    // ---- init：项目模板创建 ----
    const init_mod = b.createModule(.{
        .root_source_file = b.path("src/tools/init.zig"),
        .target = target,
        .optimize = optimize,
    });
    const init_exe = b.addExecutable(.{
        .name = "zilt-init",
        .root_module = init_mod,
    });

    if (is_windows) {
        b.installArtifact(keygen);
        b.installArtifact(sign);

        b.installArtifact(diff_exe);

        b.installArtifact(pack_exe);
        const pack_run = b.addRunArtifact(pack_exe);
        pack_run.addArtifactArg(rel_app); // argv[1] = Release exe
        pack_run.addArg(@tagName(target.result.cpu.arch)); // argv[2] = 产物架构
        const pack_step = b.step("pack", "Cross-platform packaging (ZILT_PACK_TARGET=msi|macos|appimage|deb|rpm|sign)");
        pack_step.dependOn(&pack_run.step);

        init_mod.linkSystemLibrary("shell32", .{});
        init_mod.linkSystemLibrary("bcrypt", .{});
        const init_run = b.addRunArtifact(init_exe);
        const init_step = b.step("init", "Create a new project from a template (ZILT_INIT_TEMPLATE=vue ZILT_INIT_NAME=myapp zig build init)");
        init_step.dependOn(&init_run.step);
    } else if (is_macos) {
        // v0.5.3：macOS .app 打包 + DMG 脚本（pack_macos.zig，libc 文件操作，同 pack_linux）。
        // 跟随 query target：只在 macOS 原生（CI）运行；交叉编译检查时仅编译不执行。
        const pack_macos_mod = b.createModule(.{
            .root_source_file = b.path("src/pack_macos.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "app_meta_opts", .module = meta_opts },
            },
        });
        pack_macos_mod.link_libc = true;
        const pack_macos_exe = b.addExecutable(.{ .name = "zilt-pack", .root_module = pack_macos_mod });
        b.installArtifact(pack_macos_exe);
        const pack_macos_run = b.addRunArtifact(pack_macos_exe);
        pack_macos_run.addArtifactArg(rel_app); // argv[1] = 应用 exe
        const pack_macos_step = b.step("pack", "macOS packaging (.app bundle + bundle-dmg.sh; ZILT_PACK_OUT=<dir>)");
        pack_macos_step.dependOn(&pack_macos_run.step);
        _ = macosPendingStep(b, "init", "Create a new project from a template", "init 工具当前只在 Windows/Linux 分支安装");

        // `zig build dev`（scripts/dev.sh 跨平台 POSIX 实现：等待 dev_url →
        // 注入 ZILT_DEV_URL / ZILT_DEV_PROXY → 拉起应用；ZILT_DEV_WATCH=1 热重启）
        const dev_sh_macos = b.addSystemCommand(&.{"bash"});
        dev_sh_macos.addFileArg(b.path("scripts/dev.sh"));
        dev_sh_macos.addArtifactArg(rel_app); // argv[1] = 应用 exe
        dev_sh_macos.addArg(frontend.dev_command orelse "-");
        dev_sh_macos.addArg(frontend.dev_url orelse "-");
        dev_sh_macos.addArg(b.fmt("{d}", .{frontend.wait_timeout_secs}));
        dev_sh_macos.addArg(frontend.dir);
        dev_sh_macos.addArg(if (frontend.dev_proxy) "1" else "-");
        dev_sh_macos.step.dependOn(&gen_run.step);
        dev_sh_macos.step.dependOn(b.getInstallStep());
        const dev_step_macos = b.step("dev", "Run frontend dev server + app (HMR) — macOS（scripts/dev.sh）");
        dev_step_macos.dependOn(&dev_sh_macos.step);
    } else {
        // v0.3.1：更新签名/差分工具跨平台——Linux 发布流水线可生成补丁与清单
        b.installArtifact(keygen);
        b.installArtifact(sign);
        b.installArtifact(diff_exe);

        // v0.2.4：Linux 打包（deb/AppDir/squashfs/Flatpak manifest/rpm spec）。
        // zilt-pack-linux 需要 libc（std.c.getenv / Child）。
        const pack_linux_mod = b.createModule(.{
            .root_source_file = b.path("src/pack_linux.zig"),
            // v0.3.11 E4：pack 工具保持 HOST 目标（交叉编译时打包 TARGET 的 exe——
            // 工具若跟随 query 会在交叉场景产出一个跑不起来的 aarch64 工具）
            .target = b.graph.host,
            .optimize = optimize,
            // 直接路径引用 pack_formats/msix/app_meta（纯模块，不带 GTK 绑定）
            .imports = &.{
                .{ .name = "app_meta_opts", .module = meta_opts },
            },
        });
        pack_linux_mod.link_libc = true;
        const pack_linux_exe = b.addExecutable(.{ .name = "zilt-pack", .root_module = pack_linux_mod });
        b.installArtifact(pack_linux_exe);
        const pack_linux_run = b.addRunArtifact(pack_linux_exe);
        pack_linux_run.addArtifactArg(rel_app); // argv[1] = 应用 exe
        const pack_linux_step = b.step("pack", "Linux packaging (deb / AppDir / squashfs / flatpak / rpm spec)");
        pack_linux_step.dependOn(&pack_linux_run.step);

        // v0.2.8：init 移植 std.Io 后 Linux 同样可建项目（模板脚手架跨平台）
        const init_run_linux = b.addRunArtifact(init_exe);
        const init_step_linux = b.step("init", "Create a new project from a template (ZILT_INIT_TEMPLATE=vue ZILT_INIT_NAME=myapp zig build init)");
        init_step_linux.dependOn(&init_run_linux.step);
        b.installArtifact(init_exe);

        // v0.2.8：`zig build dev`（scripts/dev.sh——与 dev.zig 同编排语义：
        // spawn dev 命令 → TCP 等待 → 注入 ZILT_DEV_URL → 拉起；ZILT_DEV_WATCH=1 热重启）
        const dev_sh = b.addSystemCommand(&.{"bash"});
        dev_sh.addFileArg(b.path("scripts/dev.sh"));
        dev_sh.addArtifactArg(rel_app); // argv[1] = 应用 exe（zig-out/bin 稳定产物）
        dev_sh.addArg(frontend.dev_command orelse "-");
        dev_sh.addArg(frontend.dev_url orelse "-");
        dev_sh.addArg(b.fmt("{d}", .{frontend.wait_timeout_secs}));
        dev_sh.addArg(frontend.dir);
        dev_sh.addArg(if (frontend.dev_proxy) "1" else "-");
        dev_sh.step.dependOn(&gen_run.step);
        dev_sh.step.dependOn(b.getInstallStep());
        const dev_step_linux = b.step("dev", "Run frontend dev server + app (HMR) — Linux（scripts/dev.sh）");
        dev_step_linux.dependOn(&dev_sh.step);
    }
}
