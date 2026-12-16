//! v0.11.5：`zilt shot` —— 启动应用并截图保存 PNG（CLI 截图门禁）。
//!
//! 约定：CLI 拉起目标应用并通过环境变量交接截图任务，后端在页面导航完成后
//! 调用 WebView 截图（Windows: CDP `Page.captureScreenshot`）写文件后退出。
//! CLI 只负责参数解析、启动、校验产物与退出码，不直接操作 WebView。
//!
//! 平台边界：当前仅 Windows 后端实装（macOS / Linux 真机验证暂缓，其他平台
//! 明确报错而不是空等）；参数/PNG 校验纯逻辑跨平台可单测。

const std = @import("std");
const builtin = @import("builtin");

const Io = std.Io;
const print = std.debug.print;

pub const Options = struct {
    app: ?[]const u8 = null,
    out: []const u8 = "zilt-shot.png",
    settle_ms: u32 = 500,
    timeout_ms: u32 = 20000,
    help: bool = false,
};

pub const ParseError = error{
    MissingValue,
    UnknownOption,
    InvalidValue,
};

fn parseIntArg(text: []const u8) ?u32 {
    return std.fmt.parseInt(u32, text, 10) catch null;
}

/// 解析 `zilt shot` 参数（纯逻辑：跨平台单测覆盖）。
pub fn parseArgs(args: anytype) ParseError!Options {
    var opts: Options = .{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "-h")) {
            opts.help = true;
            return opts;
        }
        if (std.mem.eql(u8, a, "-o") or std.mem.eql(u8, a, "--out")) {
            if (i + 1 >= args.len) return error.MissingValue;
            i += 1;
            if (args[i].len == 0) return error.InvalidValue;
            opts.out = args[i];
            continue;
        }
        if (std.mem.startsWith(u8, a, "--out=")) {
            const v = a["--out=".len..];
            if (v.len == 0) return error.InvalidValue;
            opts.out = v;
            continue;
        }
        if (std.mem.eql(u8, a, "--settle")) {
            if (i + 1 >= args.len) return error.MissingValue;
            i += 1;
            opts.settle_ms = parseIntArg(args[i]) orelse return error.InvalidValue;
            continue;
        }
        if (std.mem.startsWith(u8, a, "--settle=")) {
            opts.settle_ms = parseIntArg(a["--settle=".len..]) orelse return error.InvalidValue;
            continue;
        }
        if (std.mem.eql(u8, a, "--timeout")) {
            if (i + 1 >= args.len) return error.MissingValue;
            i += 1;
            opts.timeout_ms = parseIntArg(args[i]) orelse return error.InvalidValue;
            continue;
        }
        if (std.mem.startsWith(u8, a, "--timeout=")) {
            opts.timeout_ms = parseIntArg(a["--timeout=".len..]) orelse return error.InvalidValue;
            continue;
        }
        if (std.mem.startsWith(u8, a, "-")) return error.UnknownOption;
        if (opts.app != null) return error.UnknownOption;
        opts.app = a;
    }
    if (opts.settle_ms > 120_000) return error.InvalidValue;
    if (opts.timeout_ms < 1000 or opts.timeout_ms > 600_000) return error.InvalidValue;
    if (opts.settle_ms + 1000 > opts.timeout_ms) return error.InvalidValue;
    return opts;
}

/// PNG 魔数校验（89 50 4E 47 0D 0A 1A 0A）。
pub fn pngHeaderOk(bytes: []const u8) bool {
    const sig = "\x89PNG\r\n\x1a\n";
    return bytes.len >= sig.len and std.mem.eql(u8, bytes[0..sig.len], sig);
}

/// 读取 PNG IHDR 的宽高（非 PNG / 截断返回 null）。
pub fn pngDimensions(bytes: []const u8) ?struct { width: u32, height: u32 } {
    if (!pngHeaderOk(bytes) or bytes.len < 24) return null;
    const width = std.mem.readInt(u32, bytes[16..20], .big);
    const height = std.mem.readInt(u32, bytes[20..24], .big);
    if (width == 0 or height == 0) return null;
    return .{ .width = width, .height = height };
}

fn printHelp() void {
    print(
        \\用法: zilt shot [app-path] [-o out.png] [--settle <ms>] [--timeout <ms>]
        \\  启动应用并在页面就绪后截图保存 PNG，成功后应用自动退出。
        \\  app-path      目标应用路径（缺省: ZILT_SHOT_APP 或同目录 zilt-app.exe）
        \\  -o, --out     输出文件（缺省 zilt-shot.png）
        \\  --settle      导航完成后等待渲染的毫秒数（缺省 500）
        \\  --timeout     应用与截图超时毫秒（缺省 20000，范围 1000..600000）
        \\  注：当前仅 Windows 实装；macOS / Linux 真机验证暂缓。
        \\
    , .{});
}

/// `zilt shot` 入口（返回进程退出码）。
pub fn run(init: std.process.Init, alloc: std.mem.Allocator, args: anytype) u8 {
    const opts = parseArgs(args) catch |err| {
        switch (err) {
            error.MissingValue => print("zilt shot: 选项缺少取值\n", .{}),
            error.InvalidValue => print("zilt shot: 参数取值非法（--settle/--timeout/--out）\n", .{}),
            error.UnknownOption => print("zilt shot: 未知参数或重复的应用路径\n", .{}),
        }
        printHelp();
        return 2;
    };
    if (opts.help) {
        printHelp();
        return 0;
    }
    if (builtin.os.tag != .windows) {
        print("zilt shot: 当前版本仅 Windows 实装（macOS / Linux 真机验证暂缓）\n", .{});
        return 2;
    }

    var owned_app: ?[]u8 = null;
    defer if (owned_app) |p| alloc.free(p);
    const app_path: []const u8 = opts.app orelse blk: {
        if (init.environ_map.get("ZILT_SHOT_APP")) |p| {
            if (p.len > 0) break :blk p;
        }
        const exe = std.process.executablePathAlloc(init.io, alloc) catch {
            print("zilt shot: 无法定位 zilt 可执行文件（请显式传 app 路径）\n", .{});
            return 1;
        };
        defer alloc.free(exe);
        const dir = std.fs.path.dirname(exe) orelse ".";
        const name = if (builtin.os.tag == .windows) "zilt-app.exe" else "zilt-app";
        owned_app = std.fs.path.join(alloc, &.{ dir, name }) catch null;
        if (owned_app == null) {
            print("zilt shot: 路径分配失败\n", .{});
            return 1;
        }
        break :blk owned_app.?;
    };

    _ = std.Io.Dir.cwd().statFile(init.io, app_path, .{}) catch {
        print("zilt shot: 找不到应用 '{s}'（先 zig build，或显式传 app 路径）\n", .{app_path});
        return 2;
    };

    var env = init.environ_map.clone(alloc) catch {
        print("zilt shot: 环境变量克隆失败\n", .{});
        return 1;
    };
    defer env.deinit();
    env.put("ZILT_SHOT_OUT", opts.out) catch {
        print("zilt shot: 设置 ZILT_SHOT_OUT 失败\n", .{});
        return 1;
    };
    const settle_s = std.fmt.allocPrint(alloc, "{d}", .{opts.settle_ms}) catch {
        print("zilt shot: out of memory\n", .{});
        return 1;
    };
    defer alloc.free(settle_s);
    const timeout_s = std.fmt.allocPrint(alloc, "{d}", .{opts.timeout_ms}) catch {
        print("zilt shot: out of memory\n", .{});
        return 1;
    };
    defer alloc.free(timeout_s);
    env.put("ZILT_SHOT_SETTLE_MS", settle_s) catch {
        print("zilt shot: 设置 ZILT_SHOT_SETTLE_MS 失败\n", .{});
        return 1;
    };
    env.put("ZILT_SHOT_TIMEOUT_MS", timeout_s) catch {
        print("zilt shot: 设置 ZILT_SHOT_TIMEOUT_MS 失败\n", .{});
        return 1;
    };

    // 清掉旧产物：应用失败时不能把旧图当成功
    std.Io.Dir.cwd().deleteFile(init.io, opts.out) catch {};

    var child = std.process.spawn(init.io, .{
        .argv = &.{app_path},
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .inherit,
        .environ_map = &env,
    }) catch |err| {
        print("zilt shot: 启动应用失败: {s}\n", .{@errorName(err)});
        return 1;
    };
    const term = child.wait(init.io) catch |err| {
        print("zilt shot: 等待应用退出失败: {s}\n", .{@errorName(err)});
        return 1;
    };
    const exit_code: u8 = switch (term) {
        .exited => |code| @intCast(code),
        else => 1,
    };
    if (exit_code != 0) {
        print("zilt shot: 应用退出码 {d}（截图未完成；详见 zilt.log）\n", .{exit_code});
        return 1;
    }

    const st = std.Io.Dir.cwd().statFile(init.io, opts.out, .{}) catch {
        print("zilt shot: 应用已退出但产物 '{s}' 不存在（当前后端可能尚未实装 screenshot）\n", .{opts.out});
        return 1;
    };
    if (st.kind != .file or st.size < 100) {
        print("zilt shot: 产物 '{s}' 无效（size={d}）\n", .{ opts.out, st.size });
        return 1;
    }
    const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, opts.out, alloc, .limited(64 * 1024 * 1024)) catch {
        print("zilt shot: 无法读取产物 '{s}'\n", .{opts.out});
        return 1;
    };
    defer alloc.free(bytes);
    if (!pngHeaderOk(bytes)) {
        print("zilt shot: 产物 '{s}' 不是合法 PNG（魔数不匹配）\n", .{opts.out});
        return 1;
    }
    if (pngDimensions(bytes)) |dim| {
        print("zilt shot: saved {s} ({d} bytes, {d}x{d})\n", .{ opts.out, bytes.len, dim.width, dim.height });
    } else {
        print("zilt shot: saved {s} ({d} bytes)\n", .{ opts.out, bytes.len });
    }
    return 0;
}

// ---------------------------------------------------------------------------
// 测试（纯逻辑；不需要启动应用）
// ---------------------------------------------------------------------------

const testing = std.testing;

test "v0.11.5: shot parseArgs defaults and positional app" {
    const empty = [_][]const u8{};
    const o = try parseArgs(empty[0..]);
    try testing.expectEqualStrings("zilt-shot.png", o.out);
    try testing.expectEqual(@as(u32, 500), o.settle_ms);
    try testing.expectEqual(@as(u32, 20000), o.timeout_ms);
    try testing.expect(o.app == null);

    const argv = [_][]const u8{ "zig-out/bin/zilt-app.exe", "-o", "out.png", "--settle", "250", "--timeout=15000" };
    const o2 = try parseArgs(argv[0..]);
    try testing.expectEqualStrings("zig-out/bin/zilt-app.exe", o2.app.?);
    try testing.expectEqualStrings("out.png", o2.out);
    try testing.expectEqual(@as(u32, 250), o2.settle_ms);
    try testing.expectEqual(@as(u32, 15000), o2.timeout_ms);
}

test "v0.11.5: shot parseArgs rejects bad options" {
    const a = [_][]const u8{"-o"};
    try testing.expectError(error.MissingValue, parseArgs(a[0..]));
    const b = [_][]const u8{"--settle"};
    try testing.expectError(error.MissingValue, parseArgs(b[0..]));
    const c = [_][]const u8{"--out="};
    try testing.expectError(error.InvalidValue, parseArgs(c[0..]));
    const d = [_][]const u8{"--settle=abc"};
    try testing.expectError(error.InvalidValue, parseArgs(d[0..]));
    const e = [_][]const u8{"--timeout=10"};
    try testing.expectError(error.InvalidValue, parseArgs(e[0..]));
    const f = [_][]const u8{ "--settle=2000", "--timeout=2000" };
    try testing.expectError(error.InvalidValue, parseArgs(f[0..]));
    const g = [_][]const u8{"--bogus"};
    try testing.expectError(error.UnknownOption, parseArgs(g[0..]));
    const h2 = [_][]const u8{ "a.exe", "b.exe" };
    try testing.expectError(error.UnknownOption, parseArgs(h2[0..]));
    const h = [_][]const u8{"--help"};
    const help_opts = try parseArgs(h[0..]);
    try testing.expect(help_opts.help);
}

test "v0.11.5: shot png header and dimensions" {
    var png: [32]u8 = @splat(0);
    @memcpy(png[0..8], "\x89PNG\r\n\x1a\n");
    std.mem.writeInt(u32, png[16..20], 960, .big);
    std.mem.writeInt(u32, png[20..24], 700, .big);
    try testing.expect(pngHeaderOk(&png));
    const dim = pngDimensions(&png).?;
    try testing.expectEqual(@as(u32, 960), dim.width);
    try testing.expectEqual(@as(u32, 700), dim.height);

    var bad = png;
    bad[0] = 'P';
    try testing.expect(!pngHeaderOk(&bad));
    try testing.expect(pngDimensions(&bad) == null);
    try testing.expect(pngDimensions(png[0..10]) == null);

    png[16] = 0;
    png[17] = 0;
    png[18] = 0;
    png[19] = 0;
    try testing.expect(pngDimensions(&png) == null);
}
