//! v0.9.0：移动端 CLI（`zilt mobile init|doctor`）。
//!
//! 设计：DESIGN_v0.9-v0.10_mobile.md §6.1。首版只做 iOS；Android 在 v0.10 补。
//!
//!   zilt mobile init --platform ios [-d 项目目录] [-n 应用名] [--force]
//!   zilt mobile doctor [--platform ios|android]
//!
//! `init` 只补缺失文件（幂等；`--force` 才覆盖），模板来自 `templates/mobile/ios/`：
//!   ios/Info.plist · main.m · build.sh · project.yml（可选 xcodegen）

const std = @import("std");
const Io = std.Io;
const builtin = @import("builtin");
const meta = @import("app_meta");

const print = std.debug.print;
const alloc = std.heap.page_allocator;

var g_threaded: Io.Threaded = undefined;
var g_ready = false;
fn toolIo() Io {
    if (!g_ready) {
        g_threaded = .init(alloc, .{});
        g_ready = true;
    }
    return g_threaded.io();
}

/// 模板从**磁盘**读（不 @embedFile：模板在 src/ 之外，Zig 不允许跨包嵌入）。
/// 解析顺序：`ZILT_ROOT` 环境变量 → 可执行文件所在目录（`zig-out/bin/zilt` →
/// 上两级）→ 当前目录。这样在仓库任意位置都能跑 `zilt mobile init -d <路径>`
/// （CI 里一直用 `ZILT_ROOT=$PWD` 约定，见 dev-plugin-e2e.sh）。
fn templatesRoot(a: std.mem.Allocator) ![]u8 {
    if (getEnv(a, "ZILT_ROOT")) |root| {
        defer a.free(root);
        return std.fmt.allocPrint(a, "{s}/templates/mobile/ios", .{root});
    }
    if (std.process.executablePathAlloc(toolIo(), a)) |exe| {
        defer a.free(exe);
        // <root>/zig-out/bin/zilt(.exe) → 三层 dirname 才是仓库根
        if (std.fs.path.dirname(exe)) |bin| {
            if (std.fs.path.dirname(bin)) |zig_out| {
                if (std.fs.path.dirname(zig_out)) |root| {
                    const cand = try std.fmt.allocPrint(a, "{s}/templates/mobile/ios", .{root});
                    if (Io.Dir.cwd().access(toolIo(), cand, .{})) |_| return cand else |_| a.free(cand);
                }
            }
        }
    } else |_| {}
    return a.dupe(u8, "templates/mobile/ios");
}

/// 父进程环境（Zig 0.17 的 spawn 在 environ_map = null 时**不继承**，必须显式传，
/// 否则 `bash ios/build.sh` 里 `zig`/`xcrun` 都找不到——CI 实证 exit 127）。
var g_env: ?*const std.process.Environ.Map = null;

pub fn mainCmd(args: []const []const u8, env: *const std.process.Environ.Map) !u8 {
    g_env = env;
    const sub = if (args.len > 0) args[0] else "help";
    if (std.mem.eql(u8, sub, "init")) return runInit(args[1..]);
    if (std.mem.eql(u8, sub, "doctor")) return runDoctor(args[1..]);
    if (std.mem.eql(u8, sub, "build")) return runBuild(args[1..]);
    if (std.mem.eql(u8, sub, "help") or std.mem.eql(u8, sub, "--help") or std.mem.eql(u8, sub, "-h")) {
        printHelp();
        return 0;
    }
    print("zilt mobile: 未知子命令 '{s}'\n\n", .{sub});
    printHelp();
    return 2;
}

fn printHelp() void {
    print(
        \\zilt mobile —— 移动端工程与工具链（v0.9 起）
        \\
        \\用法:
        \\  zilt mobile init --platform ios [-d 目录] [-n 应用名] [--force]
        \\  zilt mobile build --platform ios [--release] [--arch arm64|x86_64]
        \\  zilt mobile doctor [--platform ios|android]
        \\
        \\说明:
        \\  init   在现有 Zilt 项目里生成 ios/ 壳工程（Info.plist / main.m / build.sh /
        \\         PrivacyInfo.xcprivacy / project.yml）
        \\  build  包一层 ios/build.sh：默认模拟器；--release 走 device（未签名，需自行 codesign）
        \\  doctor 检查本机工具链（iOS 需要 macOS + Xcode）
        \\
    , .{});
}

/// `zilt mobile build`：包装 `ios/build.sh`（设计 §6.1）。
fn runBuild(raw_args: []const []const u8) !u8 {
    var platform: []const u8 = "ios";
    var release = false;
    var arch: ?[]const u8 = null;
    var i: usize = 0;
    while (i < raw_args.len) : (i += 1) {
        const a = raw_args[i];
        if (std.mem.eql(u8, a, "--platform") or std.mem.eql(u8, a, "-p")) {
            i += 1;
            if (i >= raw_args.len) return usageErr("--platform 需要参数");
            platform = raw_args[i];
        } else if (std.mem.eql(u8, a, "--release")) {
            release = true;
        } else if (std.mem.eql(u8, a, "--arch")) {
            i += 1;
            if (i >= raw_args.len) return usageErr("--arch 需要参数");
            arch = raw_args[i];
        } else if (std.mem.startsWith(u8, a, "-")) {
            return usageErr(a);
        }
    }
    if (!std.mem.eql(u8, platform, "ios")) {
        print("zilt mobile build: 首版只支持 --platform ios（Android 在 v0.10）\n", .{});
        return 2;
    }
    if (Io.Dir.cwd().access(toolIo(), "ios/build.sh", .{})) |_| {} else |_| {
        print("zilt mobile build: 找不到 ios/build.sh（先运行 zilt mobile init --platform ios）\n", .{});
        return 1;
    }

    const mode: []const u8 = if (release) "device" else "simulator";
    var argv_buf: [4][]const u8 = undefined;
    var n: usize = 0;
    argv_buf[n] = "bash";
    n += 1;
    argv_buf[n] = "ios/build.sh";
    n += 1;
    argv_buf[n] = mode;
    n += 1;
    if (arch) |az| {
        argv_buf[n] = az;
        n += 1;
    }
    print("zilt mobile build: ios/build.sh {s}{s}\n", .{ mode, if (release) "（--release：真机，未签名）" else "" });
    var child = std.process.spawn(toolIo(), .{
        .argv = argv_buf[0..n],
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
        .environ_map = g_env,
    }) catch |e| {
        print("zilt mobile build: 启动失败 {s}\n", .{@errorName(e)});
        return 1;
    };
    const term = child.wait(toolIo()) catch return 1;
    return switch (term) {
        .exited => |code| if (code == 0) 0 else code,
        else => 1,
    };
}

const InitOpts = struct {
    platform: []const u8 = "ios",
    dest: []const u8 = ".",
    name: []const u8 = "ZiltApp",
    version: []const u8 = meta.version,
    force: bool = false,
};

fn runInit(raw_args: []const []const u8) !u8 {
    var o: InitOpts = .{};
    var i: usize = 0;
    while (i < raw_args.len) : (i += 1) {
        const a = raw_args[i];
        if (std.mem.eql(u8, a, "--platform") or std.mem.eql(u8, a, "-p")) {
            i += 1;
            if (i >= raw_args.len) return usageErr("--platform 需要参数");
            o.platform = raw_args[i];
        } else if (std.mem.eql(u8, a, "-d") or std.mem.eql(u8, a, "--dest")) {
            i += 1;
            if (i >= raw_args.len) return usageErr("-d 需要参数");
            o.dest = raw_args[i];
        } else if (std.mem.eql(u8, a, "-n") or std.mem.eql(u8, a, "--name")) {
            i += 1;
            if (i >= raw_args.len) return usageErr("-n 需要参数");
            o.name = raw_args[i];
        } else if (std.mem.eql(u8, a, "--force")) {
            o.force = true;
        } else if (std.mem.startsWith(u8, a, "-")) {
            return usageErr(a);
        }
    }
    if (!std.mem.eql(u8, o.platform, "ios")) {
        print("zilt mobile init: 首版只支持 --platform ios（Android 计划在 v0.10.0）\n", .{});
        return 2;
    }

    const app_id = try appIdAlloc(alloc, o.name);
    defer alloc.free(app_id);

    const dir = try std.fmt.allocPrint(alloc, "{s}/ios", .{o.dest});
    defer alloc.free(dir);
    _ = Io.Dir.cwd().createDirPathStatus(toolIo(), dir, .default_dir) catch |e| {
        print("zilt mobile init: 创建目录失败 {s}: {s}\n", .{ dir, @errorName(e) });
        return 1;
    };

    var written: usize = 0;
    var skipped: usize = 0;
    const root = try templatesRoot(alloc);
    defer alloc.free(root);
    const names = [_][]const u8{ "Info.plist", "main.m", "build.sh", "project.yml", "PrivacyInfo.xcprivacy" };
    for (names) |n| {
        const tpl_path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, n });
        defer alloc.free(tpl_path);
        const content = Io.Dir.cwd().readFileAlloc(toolIo(), tpl_path, alloc, .limited(1 << 20)) catch {
            print("zilt mobile init: 读不到模板 {s}（请在 Zilt 框架仓库根目录执行）\n", .{tpl_path});
            return 1;
        };
        defer alloc.free(content);
        try emit(dir, n, content, o, app_id, &written, &skipped);
    }

    print("✓ iOS 壳工程就绪：{s}（写入 {d}，跳过 {d}）\n", .{ dir, written, skipped });
    print(
        \\
        \\下一步:
        \\  ./ios/build.sh                 # 模拟器构建（macOS + Xcode）
        \\  xcrun simctl boot 'iPhone 15'  # 然后安装 build/ios-simulator-*/ZiltApp.app
        \\  # 可选：brew install xcodegen && (cd ios && xcodegen generate)
        \\
    , .{});
    return 0;
}

fn emit(
    dir: []const u8,
    name: []const u8,
    content: []const u8,
    o: InitOpts,
    app_id: []const u8,
    written: *usize,
    skipped: *usize,
) !void {
    const path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ dir, name });
    defer alloc.free(path);

    if (!o.force) {
        if (Io.Dir.cwd().access(toolIo(), path, .{})) |_| {
            skipped.* += 1;
            print("  = 跳过已存在 {s}\n", .{path});
            return;
        } else |_| {}
    }

    const id_prefix = try appIdPrefixAlloc(alloc, app_id);
    defer alloc.free(id_prefix);
    const out = try substitute(alloc, content, &.{
        .{ .key = "__APP_NAME__", .val = o.name },
        .{ .key = "__APP_ID__", .val = app_id },
        .{ .key = "__APP_ID_PREFIX__", .val = id_prefix },
        .{ .key = "__APP_VERSION__", .val = o.version },
    });
    defer alloc.free(out);

    Io.Dir.cwd().writeFile(toolIo(), .{ .sub_path = path, .data = out }) catch |e| {
        print("zilt mobile init: 写 {s} 失败: {s}\n", .{ path, @errorName(e) });
        return error.WriteFailed;
    };
    if (std.mem.eql(u8, name, "build.sh")) {
        // 可执行位不在这里设（Zig 0.17 已移除 std.posix.chmod）：提示用户 chmod
        print("    （提示：chmod +x {s} 后可直接 ./ios/build.sh）\n", .{path});
    }
    written.* += 1;
    print("  + {s}\n", .{path});
}

fn usageErr(arg: []const u8) u8 {
    print("zilt mobile init: 无法识别的参数 '{s}'（见 zilt mobile help）\n", .{arg});
    return 2;
}

// ---------------------------------------------------------------------------
// doctor
// ---------------------------------------------------------------------------

fn runDoctor(raw_args: []const []const u8) !u8 {
    var platform: []const u8 = "ios";
    var i: usize = 0;
    while (i < raw_args.len) : (i += 1) {
        if (std.mem.eql(u8, raw_args[i], "--platform") or std.mem.eql(u8, raw_args[i], "-p")) {
            i += 1;
            if (i < raw_args.len) platform = raw_args[i];
        }
    }
    if (!std.mem.eql(u8, platform, "ios")) {
        print("zilt mobile doctor: 首版只支持 --platform ios\n", .{});
        return 2;
    }

    print("zilt mobile doctor（ios）\n", .{});
    var ok: usize = 0;
    var missing: usize = 0;
    const checks = [_]struct { name: []const u8, argv: []const []const u8 }{
        .{ .name = "xcodebuild", .argv = &.{ "xcodebuild", "-version" } },
        .{ .name = "xcrun", .argv = &.{ "xcrun", "--version" } },
        .{ .name = "simctl", .argv = &.{ "xcrun", "simctl", "help" } },
    };
    for (checks) |c| {
        if (probe(c.argv)) {
            print("  [ok]   {s}\n", .{c.name});
            ok += 1;
        } else {
            print("  [缺失] {s}\n", .{c.name});
            missing += 1;
        }
    }
    if (builtin.os.tag != .macos) {
        print("\n提示: 当前宿主是 {s}；iOS 构建/模拟器需要 macOS（CI 上由 macos-15 runner 承担）。\n", .{@tagName(builtin.os.tag)});
    } else if (missing > 0) {
        print("\n提示: 安装 Xcode 后执行 `xcode-select --install`，再同意许可 `sudo xcodebuild -license accept`。\n", .{});
    } else {
        print("\n全部就绪（{d} 项）。下一步：zilt mobile init --platform ios\n", .{ok});
    }
    return if (missing == 0) 0 else 1;
}

/// 跑一个命令，返回是否成功（stdout/stderr 丢弃）。
fn probe(argv: []const []const u8) bool {
    var child = std.process.spawn(toolIo(), .{
        .argv = argv,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
        .environ_map = g_env,
    }) catch return false;
    const term = child.wait(toolIo()) catch return false;
    return switch (term) {
        .exited => |code| code == 0,
        else => false,
    };
}

// ---------------------------------------------------------------------------
// 小工具
// ---------------------------------------------------------------------------

/// 跨平台 env（Windows 走 win32：`zilt` exe 不链 libc，std.c.getenv 会触发链接要求）。
fn getEnv(a: std.mem.Allocator, name: []const u8) ?[]u8 {
    if (comptime builtin.os.tag == .windows) {
        const w = @import("zilt").platform_windows.win32;
        const v = w.getEnvUtf8(a, name) orelse return null;
        if (v.len == 0) {
            a.free(v);
            return null;
        }
        return v;
    }
    const name_z = a.allocSentinel(u8, name.len, 0) catch return null;
    defer a.free(name_z);
    @memcpy(name_z[0..name.len], name);
    const v = std.c.getenv(name_z.ptr) orelse return null;
    return a.dupe(u8, std.mem.span(v)) catch null;
}

const Replacement = struct { key: []const u8, val: []const u8 };

fn substitute(a: std.mem.Allocator, input: []const u8, reps: []const Replacement) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(a);
    var rest = input;
    while (rest.len > 0) {
        var best: ?struct { idx: usize, rep: Replacement } = null;
        for (reps) |r| {
            if (std.mem.indexOf(u8, rest, r.key)) |idx| {
                if (best == null or idx < best.?.idx) best = .{ .idx = idx, .rep = r };
            }
        }
        const hit = best orelse {
            try out.appendSlice(a, rest);
            break;
        };
        try out.appendSlice(a, rest[0..hit.idx]);
        try out.appendSlice(a, hit.rep.val);
        rest = rest[hit.idx + hit.rep.key.len ..];
    }
    return out.toOwnedSlice(a);
}

/// 项目名 → bundle id（`Zilt Demo` → `app.ziltdemo`，与 init.zig 同规则）。
fn appIdAlloc(a: std.mem.Allocator, name: []const u8) ![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(a);
    try buf.appendSlice(a, "app.");
    for (name) |ch| {
        if (std.ascii.isAlphanumeric(ch)) {
            try buf.append(a, std.ascii.toLower(ch));
        }
    }
    if (buf.items.len == 4) try buf.appendSlice(a, "ziltapp");
    return buf.toOwnedSlice(a);
}

/// bundle id 前缀（project.yml 的 bundleIdPrefix：`app.ziltdemo` → `app`）。
fn appIdPrefixAlloc(a: std.mem.Allocator, app_id: []const u8) ![]u8 {
    if (std.mem.indexOfScalar(u8, app_id, '.')) |dot| return a.dupe(u8, app_id[0..dot]);
    return a.dupe(u8, "app");
}

test "mobile init: bundle id 派生" {
    const a = std.testing.allocator;
    const id = try appIdAlloc(a, "Zilt Demo");
    defer a.free(id);
    try std.testing.expectEqualStrings("app.ziltdemo", id);
    const id2 = try appIdAlloc(a, "my-app");
    defer a.free(id2);
    try std.testing.expectEqualStrings("app.myapp", id2);
}

test "mobile init: 占位符替换" {
    const a = std.testing.allocator;
    const out = try substitute(a, "name=__APP_NAME__; id=__APP_ID__; v=__APP_VERSION__", &.{
        .{ .key = "__APP_NAME__", .val = "Demo" },
        .{ .key = "__APP_ID__", .val = "app.demo" },
        .{ .key = "__APP_VERSION__", .val = "0.9.0" },
    });
    defer a.free(out);
    try std.testing.expectEqualStrings("name=Demo; id=app.demo; v=0.9.0", out);
}
