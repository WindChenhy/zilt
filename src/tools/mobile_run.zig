//! v0.11.2：`zilt mobile run` —— 真机 / 模拟器开发回路。
//!
//! 与 `mobile build` 的区别：build 只产出安装包；run 走完「构建 → 安装 → 启动 →
//! 日志流」，并把 dev server 地址交给壳工程（热重载）。
//!
//!   zilt mobile run --platform android [--device <serial>] [--dev-url http://127.0.0.1:5173]
//!   zilt mobile run --platform ios [--device <udid>] [--dev-url http://<host>.local:5173]
//!   --no-build  跳过构建（只重装 + 重启）
//!   --dry-run   只打印将要执行的命令（CI/文档用，不碰设备）
//!
//! 设计取舍：
//! - **不自己实现热重载**：壳工程把 dev URL 交给 WebView，热重载由前端 dev server
//!   （Vite 等）负责；改原生代码仍要重跑本命令。
//! - Android 走 `adb reverse`：设备用 `127.0.0.1:<port>` 访问开发机，不依赖局域网。
//! - iOS 走 `-ZiltDevURL` 启动参数（NSUserDefaults 自动接收）+ `.local` 主机名，
//!   这样 ATS 只需 `NSAllowsLocalNetworking`（不用全局放开明文）。
//! - 真机 iOS 安装需要已签名产物；本命令只装不签，签名失败时给出明确指引。

const std = @import("std");
const Io = std.Io;
const builtin = @import("builtin");

const print = std.debug.print;

pub const platform_android = "android";
pub const platform_ios = "ios";

pub const Opts = struct {
    platform: []const u8 = platform_android,
    device: ?[]const u8 = null,
    dev_url: ?[]const u8 = null,
    release: bool = false,
    no_build: bool = false,
    dry_run: bool = false,
};

pub const ParseError = error{ Usage, UnknownFlag, MissingValue, BadPlatform };

/// 解析参数（纯函数：不碰磁盘/进程，测试直接覆盖）。
pub fn parseArgs(raw: []const []const u8) ParseError!Opts {
    var o: Opts = .{};
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const a = raw[i];
        if (std.mem.eql(u8, a, "--platform") or std.mem.eql(u8, a, "-p")) {
            i += 1;
            if (i >= raw.len) return ParseError.MissingValue;
            o.platform = raw[i];
            if (!std.mem.eql(u8, o.platform, platform_android) and
                !std.mem.eql(u8, o.platform, platform_ios)) return ParseError.BadPlatform;
        } else if (std.mem.eql(u8, a, "--device") or std.mem.eql(u8, a, "-d")) {
            i += 1;
            if (i >= raw.len) return ParseError.MissingValue;
            o.device = raw[i];
        } else if (std.mem.eql(u8, a, "--dev-url")) {
            i += 1;
            if (i >= raw.len) return ParseError.MissingValue;
            o.dev_url = raw[i];
        } else if (std.mem.eql(u8, a, "--release")) {
            o.release = true;
        } else if (std.mem.eql(u8, a, "--no-build")) {
            o.no_build = true;
        } else if (std.mem.eql(u8, a, "--dry-run")) {
            o.dry_run = true;
        } else if (std.mem.startsWith(u8, a, "-")) {
            return ParseError.UnknownFlag;
        }
    }
    return o;
}

/// 从 `adb devices` 输出里挑第一台 `device` 状态的设备。
/// `override` 非空时原样返回（用户显式指定，不再校验）。
pub fn pickAndroidDevice(devices_output: []const u8, override: ?[]const u8) ?[]const u8 {
    if (override) |d| return d;
    var lines = std.mem.splitScalar(u8, devices_output, '\n');
    _ = lines.next(); // "List of devices attached"
    while (lines.next()) |line| {
        const t = std.mem.trim(u8, line, " \t\r");
        if (t.len == 0 or t[0] == '*') continue;
        var it = std.mem.tokenizeAny(u8, t, " \t");
        const serial = it.next() orelse continue;
        const state = it.next() orelse continue;
        if (std.mem.eql(u8, state, "device")) return serial;
    }
    return null;
}

/// 从 dev URL 里取端口（`http://127.0.0.1:5173` → 5173）。无端口时给 dev server 默认值。
pub fn parsePort(url: []const u8) u16 {
    const scheme_end = std.mem.indexOf(u8, url, "://") orelse return 5173;
    const rest = url[scheme_end + 3 ..];
    if (rest.len == 0) return 5173;
    // IPv6：[::1]:8080 —— 先跨过方括号再找端口冒号
    var host_end = std.mem.indexOfAny(u8, rest, ":/?#") orelse return 5173;
    if (rest[0] == '[') {
        const rb = std.mem.indexOfScalar(u8, rest, ']') orelse return 5173;
        host_end = rb;
    }
    if (rest.len <= host_end or rest[host_end] != ':') return 5173;
    const port_txt = rest[host_end + 1 ..];
    const end = std.mem.indexOfAny(u8, port_txt, "/?#") orelse port_txt.len;
    return std.fmt.parseInt(u16, port_txt[0..end], 10) catch 5173;
}

/// 从 `android/app/build.gradle.kts` 取 applicationId（模板里只有一个）。
pub fn androidAppId(text: []const u8) ?[]const u8 {
    const key = "applicationId";
    var idx: usize = 0;
    while (std.mem.indexOfPos(u8, text, idx, key)) |at| {
        var p = at + key.len;
        while (p < text.len and (text[p] == ' ' or text[p] == '\t')) p += 1;
        if (p < text.len and text[p] == '=') {
            p += 1;
            while (p < text.len and (text[p] == ' ' or text[p] == '\t')) p += 1;
            if (p < text.len and text[p] == '"') {
                const s = p + 1;
                const e = std.mem.indexOfScalarPos(u8, text, s, '"') orelse return null;
                return text[s..e];
            }
        }
        idx = at + key.len;
    }
    return null;
}

/// 从 `xcrun simctl list devices available` 里挑第一台 iPhone 的 UDID。
pub fn pickIosSimulator(list_output: []const u8, override: ?[]const u8) ?[]const u8 {
    if (override) |d| return d;
    var lines = std.mem.splitScalar(u8, list_output, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "iPhone") == null) continue;
        const open = std.mem.indexOfScalar(u8, line, '(') orelse continue;
        const close = std.mem.indexOfScalarPos(u8, line, open, ')') orelse continue;
        const id = std.mem.trim(u8, line[open + 1 .. close], " ");
        if (id.len == 36) return id;
    }
    return null;
}

const Ctx = struct {
    io: Io,
    env: *const std.process.Environ.Map,
    opts: Opts,

    fn runCapture(self: Ctx, argv: []const []const u8) ?[]u8 {
        const r = std.process.run(std.heap.page_allocator, self.io, .{
            .argv = argv,
            .environ_map = self.env,
        }) catch return null;
        std.heap.page_allocator.free(r.stderr);
        return r.stdout;
    }

    fn exec(self: Ctx, argv: []const []const u8) u8 {
        if (self.opts.dry_run) {
            print("  $", .{});
            for (argv) |a| print(" {s}", .{a});
            print("\n", .{});
            return 0;
        }
        var child = std.process.spawn(self.io, .{
            .argv = argv,
            .stdin = .inherit,
            .stdout = .inherit,
            .stderr = .inherit,
            .environ_map = self.env,
        }) catch |e| {
            print("zilt mobile run: 启动失败 {s}: {s}\n", .{ argv[0], @errorName(e) });
            return 1;
        };
        const term = child.wait(self.io) catch return 1;
        return switch (term) {
            .exited => |code| if (code == 0) 0 else code,
            else => 1,
        };
    }
};

pub fn run(raw_args: []const []const u8, env: *const std.process.Environ.Map) !u8 {
    const opts = parseArgs(raw_args) catch |e| {
        print("zilt mobile run: 参数错误（{s}）\n", .{@errorName(e)});
        printUsage();
        return 2;
    };
    var threaded: Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    const ctx = Ctx{ .io = threaded.io(), .env = env, .opts = opts };
    if (std.mem.eql(u8, opts.platform, platform_android)) return runAndroid(ctx);
    return runIos(ctx);
}

pub fn printUsage() void {
    print(
        \\zilt mobile run —— 真机 / 模拟器开发回路（v0.11.2）
        \\
        \\用法:
        \\  zilt mobile run --platform android [--device <serial>] [--dev-url http://127.0.0.1:5173]
        \\  zilt mobile run --platform ios [--device <udid>] [--dev-url http://<host>.local:5173]
        \\
        \\选项:
        \\  -p, --platform   android|ios（默认 android）
        \\  -d, --device     目标设备；Android 传 adb serial，iOS 传模拟器 UDID 或真机 UDID
        \\      --dev-url    前端 dev server 地址；给了就注入壳工程（热重载）
        \\      --release    构建 release 产物（Android=AAB，iOS=真机未签名）
        \\      --no-build   跳过构建，只装 + 启动
        \\      --dry-run    只打印命令，不执行
        \\
        \\真机 iOS 安装需要已签名 .app（`--release` 的产物未签名，签名由 Xcode/工作流负责）。
        \\
    , .{});
}

fn runAndroid(ctx: Ctx) !u8 {
    const a = std.heap.page_allocator;
    const apk = "android/app/build/outputs/apk/debug/app-debug.apk";

    if (!ctx.opts.no_build) {
        print("==> 构建 Android（assembleDebug）\n", .{});
        const is_win = builtin.os.tag == .windows;
        const gradlew: []const u8 = if (is_win) "android\\gradlew.bat" else "android/gradlew";
        const argv: []const []const u8 = if (is_win)
            &.{ "cmd.exe", "/c", gradlew, "-p", "android", "assembleDebug" }
        else
            &.{ "bash", "android/gradlew", "-p", "android", "assembleDebug" };
        const code = ctx.exec(argv);
        if (code != 0) {
            print("zilt mobile run: 构建失败（退出码 {d}）\n", .{code});
            return 1;
        }
    }

    // 设备：adb devices → 第一台 device 状态
    const serial: []const u8 = ctx.opts.device orelse blk: {
        if (ctx.opts.dry_run) break :blk "SERIAL";
        const out = ctx.runCapture(&.{ "adb", "devices" }) orelse {
            print("zilt mobile run: 找不到 adb（Android SDK platform-tools 未在 PATH）\n", .{});
            return 1;
        };
        defer a.free(out);
        break :blk pickAndroidDevice(out, null) orelse {
            print("zilt mobile run: 没有已连接的设备/模拟器（先 `adb devices` 确认授权）\n", .{});
            return 1;
        };
    };

    // dev server：设备侧统一走 127.0.0.1（adb reverse），避免局域网/防火墙差异
    var dev_url_arg: ?[]const u8 = null;
    if (ctx.opts.dev_url) |url| {
        const port = parsePort(url);
        const spec = try std.fmt.allocPrint(a, "tcp:{d}", .{port});
        defer a.free(spec);
        // 生命周期到进程结束：dev_url_arg 之后还要用（曾 defer 释放导致悬垂输出）
        const local_url = try std.fmt.allocPrint(a, "http://127.0.0.1:{d}", .{port});
        print("==> adb reverse {s}\n", .{spec});
        _ = ctx.exec(&.{ "adb", "-s", serial, "reverse", "--remove-all" });
        if (ctx.exec(&.{ "adb", "-s", serial, "reverse", spec, spec }) != 0) {
            print("zilt mobile run: adb reverse 失败（设备侧将无法访问 dev server）\n", .{});
        }
        dev_url_arg = local_url;
    }

    print("==> 安装 {s} → {s}\n", .{ apk, serial });
    if (ctx.exec(&.{ "adb", "-s", serial, "install", "-r", apk }) != 0) {
        print("zilt mobile run: 安装失败（产物不存在？先不带 --no-build 跑一次）\n", .{});
        return 1;
    }

    // applicationId：从 gradle 读（模板里唯一）
    const app_id = blk: {
        const text = Io.Dir.cwd().readFileAlloc(ctx.io, "android/app/build.gradle.kts", a, .limited(1 << 20)) catch {
            print("zilt mobile run: 读不到 android/app/build.gradle.kts\n", .{});
            return 1;
        };
        defer a.free(text);
        const id = androidAppId(text) orelse {
            print("zilt mobile run: gradle 里找不到 applicationId\n", .{});
            return 1;
        };
        // text 马上释放，必须拷出来再用
        break :blk try a.dupe(u8, id);
    };

    print("==> 启动 {s}\n", .{app_id});
    if (ctx.exec(&.{ "adb", "-s", serial, "shell", "am", "force-stop", app_id }) != 0) {}
    var start_args: [16][]const u8 = undefined;
    var n: usize = 0;
    for ([_][]const u8{ "adb", "-s", serial, "shell", "am", "start", "-S", "-W", "-n" }) |x| {
        start_args[n] = x;
        n += 1;
    }
    const component = try std.fmt.allocPrint(a, "{s}/.MainActivity", .{app_id});
    defer a.free(component);
    start_args[n] = component;
    n += 1;
    if (dev_url_arg) |u| {
        // 复用壳工程既有的 `ziltUrl` 额外键（MainActivity 已支持 http 地址）
        for ([_][]const u8{ "--es", "ziltUrl", u }) |x| {
            start_args[n] = x;
            n += 1;
        }
    }
    if (ctx.exec(start_args[0..n]) != 0) {
        print("zilt mobile run: 启动失败\n", .{});
        return 1;
    }

    print("\n==> 日志流（Ctrl-C 退出）\n", .{});
    return ctx.exec(&.{ "adb", "-s", serial, "logcat", "-s", "Zilt:I" });
}

fn runIos(ctx: Ctx) !u8 {
    const a = std.heap.page_allocator;
    if (builtin.os.tag != .macos) {
        print("zilt mobile run: iOS 只在 macOS 上可用（需要 Xcode）\n", .{});
        return 2;
    }
    const to_device = ctx.opts.device != null and ctx.opts.release;
    const mode: []const u8 = if (to_device) "device" else "simulator";

    if (!ctx.opts.no_build) {
        print("==> 构建 iOS（{s}）\n", .{mode});
        if (ctx.exec(&.{ "bash", "ios/build.sh", mode }) != 0) {
            print("zilt mobile run: 构建失败\n", .{});
            return 1;
        }
    }

    const app_path = if (to_device)
        "build/ios-device-arm64/ZiltApp.app"
    else
        "build/ios-simulator-arm64/ZiltApp.app";

    // bundle id：产物 Info.plist 是权威（build.sh 会把模板变量落成字面量）
    const plist = try std.fmt.allocPrint(a, "{s}/Info.plist", .{app_path});
    const bid_out = ctx.runCapture(&.{ "/usr/libexec/PlistBuddy", "-c", "Print :CFBundleIdentifier", plist });
    const bid = if (bid_out) |o| std.mem.trim(u8, o, " \r\n") else "";
    if (bid.len == 0) {
        print("zilt mobile run: 读不到 {s}/Info.plist 的 CFBundleIdentifier\n", .{app_path});
        return 1;
    }

    if (!to_device) {
        // list 的所有权留到函数结束（udid 是它的切片）
        const list = ctx.runCapture(&.{ "xcrun", "simctl", "list", "devices", "available" });
        const udid = if (ctx.opts.device) |d| d else blk: {
            const l = list orelse {
                print("zilt mobile run: `simctl list` 失败\n", .{});
                return 1;
            };
            break :blk pickIosSimulator(l, null) orelse {
                print("zilt mobile run: 没有可用的 iPhone 模拟器\n", .{});
                return 1;
            };
        };
        print("==> 模拟器 {s}\n", .{udid});
        if (ctx.exec(&.{ "xcrun", "simctl", "boot", udid }) != 0) {
            // 已启动时 simctl 返回非 0，属正常
        }
        if (ctx.exec(&.{ "xcrun", "simctl", "install", udid, app_path }) != 0) {
            print("zilt mobile run: 安装失败\n", .{});
            return 1;
        }
        print("\n==> 启动 + 控制台（Ctrl-C 退出）\n", .{});
        if (ctx.opts.dev_url) |u| {
            return ctx.exec(&.{
                "xcrun", "simctl", "launch", "--console", "--terminate-running-process",
                udid,  bid,   "-ZiltDevURL", u,
            });
        }
        return ctx.exec(&.{
            "xcrun", "simctl", "launch", "--console", "--terminate-running-process", udid, bid,
        });
    }

    const udid = ctx.opts.device.?;
    print("==> 真机安装 {s} → {s}\n", .{ app_path, udid });
    if (ctx.exec(&.{ "xcrun", "devicectl", "device", "install", "app", "--device", udid, app_path }) != 0) {
        print(
            \\
            \\zilt mobile run: 真机安装失败。常见原因：
            \\  1) 产物未签名——用 Xcode 或工作流签名后再装（本命令只装不签）
            \\  2) 设备未配对/未信任——`xcrun devicectl list devices` 确认
            \\
        , .{});
        return 1;
    }
    print("\n==> 启动 + 控制台（Ctrl-C 退出）\n", .{});
    if (ctx.opts.dev_url) |u| {
        return ctx.exec(&.{
            "xcrun", "devicectl", "device", "process", "launch", "--console",
            "--terminate-existing", "--device", udid, bid, "--", "-ZiltDevURL", u,
        });
    }
    return ctx.exec(&.{
        "xcrun", "devicectl", "device", "process", "launch", "--console",
        "--terminate-existing", "--device", udid, bid,
    });
}

// ---------------------------------------------------------------------------
// 单测（纯解析逻辑；不碰进程/设备）
// ---------------------------------------------------------------------------

test "v0.11.2: mobile run 参数解析" {
    const o = try parseArgs(&.{ "-p", "ios", "--device", "ABC", "--dev-url", "http://x.local:5173", "--no-build", "--dry-run" });
    try std.testing.expectEqualStrings("ios", o.platform);
    try std.testing.expectEqualStrings("ABC", o.device.?);
    try std.testing.expectEqualStrings("http://x.local:5173", o.dev_url.?);
    try std.testing.expect(o.no_build and o.dry_run);

    try std.testing.expectError(ParseError.BadPlatform, parseArgs(&.{"--platform", "windows"}));
    try std.testing.expectError(ParseError.MissingValue, parseArgs(&.{"--device"}));
    try std.testing.expectError(ParseError.UnknownFlag, parseArgs(&.{"--nope"}));
    // 默认 platform=android（无平台参数也不报错）
    const d = try parseArgs(&[_][]const u8{});
    try std.testing.expectEqualStrings("android", d.platform);
}

test "v0.11.2: adb devices 解析" {
    const sample = "List of devices attached\n" ++
        "R58M1234ABC\tdevice\n" ++
        "emulator-5554\toffline\n" ++
        "RF9X5678DEF\tdevice product:x model:y\n";
    try std.testing.expectEqualStrings("R58M1234ABC", pickAndroidDevice(sample, null).?);
    try std.testing.expectEqualStrings("RF9X5678DEF", pickAndroidDevice(
        "List of devices attached\nR58M1234ABC\tunauthorized\nRF9X5678DEF\tdevice\n",
        null,
    ).?);
    try std.testing.expect(pickAndroidDevice("List of devices attached\n\n", null) == null);
    try std.testing.expectEqualStrings("my-serial", pickAndroidDevice("", "my-serial").?);
}

test "v0.11.2: dev URL 端口解析" {
    try std.testing.expectEqual(@as(u16, 5173), parsePort("http://127.0.0.1:5173"));
    try std.testing.expectEqual(@as(u16, 5173), parsePort("http://127.0.0.1:5173/"));
    try std.testing.expectEqual(@as(u16, 3000), parsePort("https://mac.local:3000/app?x=1"));
    try std.testing.expectEqual(@as(u16, 5173), parsePort("http://mac.local/index.html"));
    try std.testing.expectEqual(@as(u16, 8080), parsePort("http://[::1]:8080"));
}

test "v0.11.2: gradle applicationId 解析" {
    const text =
        \\android {
        \\    defaultConfig {
        \\        applicationId = "app.zilt.demo"
        \\    }
        \\}
    ;
    try std.testing.expectEqualStrings("app.zilt.demo", androidAppId(text).?);
    try std.testing.expect(androidAppId("android { }") == null);
}

test "v0.11.2: iOS 模拟器挑选" {
    const list =
        \\== Devices ==
        \\-- iOS 26.0 --
        \\    iPhone 17 Pro (11111111-2222-3333-4444-555555555555) (Shutdown)
        \\    iPad Pro 11-inch (M4) (99999999-8888-7777-6666-555555555555) (Booted)
        \\
    ;
    try std.testing.expectEqualStrings("11111111-2222-3333-4444-555555555555", pickIosSimulator(list, null).?);
    try std.testing.expectEqualStrings("UDID", pickIosSimulator("", "UDID").?);
    try std.testing.expect(pickIosSimulator("-- iOS --\n    iPad (99999999-8888-7777-6666-555555555555) (Booted)\n", null) == null);
}
