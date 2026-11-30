//! v0.7.1 插件工具链（DESIGN_v0.7_plugins.md §2）：
//!   `zilt plugin new <name>` —— 脚手架：manifest + Node 入口 + 双平台 shim + README
//!   `zilt add <src>`        —— git-based 分发：clone 到 plugins/<name> + 权限注入提示
//!                             （src = owner/repo（GitHub）/ 本地路径 / 任意 git URL）
//!   `zilt plugin check <dir>` —— manifest 校验 + entry 存在性 + 面打印（CI 可消费）
//!
//! 生成的 Node 插件 = MCP stdio server 子集（与宿主 plugin_host 行协议对齐）；
//! bin/ 下双平台 shim（cmd / sh）exec `node <脚本>`——插件本身零构建。

const std = @import("std");
const Io = std.Io;
const plugin_manifest = @import("zilt").plugin_manifest;

const g_alloc = std.heap.page_allocator;

var g_threaded: Io.Threaded = undefined;
var g_threaded_ready = false;
fn toolIo() Io {
    if (!g_threaded_ready) {
        g_threaded = .init(g_alloc, .{});
        g_threaded_ready = true;
    }
    return g_threaded.io();
}

const print = std.debug.print;
const eqlStr = std.mem.eql;

pub fn mainCmd(args: []const []u8) !u8 {
    if (args.len == 0) {
        printPluginHelp();
        return 2;
    }
    const sub = args[0];
    if (eqlStr(u8, sub, "new")) return cmdNew(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "add")) return cmdAdd(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "check")) return cmdCheck(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "--help") or eqlStr(u8, sub, "-h") or eqlStr(u8, sub, "help")) {
        printPluginHelp();
        return 0;
    }
    print("zilt plugin: unknown sub-command '{s}'\n", .{sub});
    printPluginHelp();
    return 2;
}

fn printPluginHelp() void {
    print(
        \\用法: zilt plugin <sub-command>
        \\
        \\  plugin new <name>        脚手架生成 Node MCP 插件（manifest + bin shim + README）
        \\  plugin add <src> [dir]   git-based 安装：clone 到 plugins/<name>（默认）+
        \\                           权限注入提示（src = owner/repo / 本地路径 / git URL）
        \\  plugin check <dir>       校验 manifest + entry 存在性 + 面打印（exit 0/1）
        \\
    , .{});
}

// ---------------------------------------------------------------------------
// plugin new
// ---------------------------------------------------------------------------

fn cmdNew(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var name: ?[]const u8 = null;
    var dir: ?[]const u8 = null;
    for (args) |a| {
        if (eqlStr(u8, a, "--help") or eqlStr(u8, a, "-h")) {
            print("用法: zilt plugin new <name> [--dir <目录>]（默认目录 = <name>）\n", .{});
            return 0;
        } else if (std.mem.startsWith(u8, a, "--dir=")) {
            dir = a["--dir=".len..];
        } else if (eqlStr(u8, a, "--dir")) {
            return usageErr("--dir 需要值（--dir=<目录>）");
        } else if (name == null) {
            name = a;
        } else {
            return usageErr("多余参数");
        }
    }
    const n = name orelse return usageErr("缺少插件名");
    if (!plugin_manifest.validPluginName(n)) {
        print("zilt plugin new: 插件名非法（[a-z][a-z0-9-]*，≤32）\n", .{});
        return 2;
    }
    const root = dir orelse n;

    const io = toolIo();
    // 已存在 → 拒绝（防覆盖用户文件）
    if (Io.Dir.cwd().access(io, root, .{})) |_| {
        print("zilt plugin new: '{s}' 已存在\n", .{root});
        return 1;
    } else |_| {}

    const files = [_]FileSpec{
        .{ .path = "zilt-plugin.json", .data = try manifestText(alloc, n) },
        .{ .path = "bin/demo2.mjs", .data = try replaceName(alloc, nodeEntrySource(), "<name>", n) },
        .{ .path = "bin/demo2-plugin.cmd", .data = "@echo off\r\nnode \"%~dp0demo2.mjs\" %*\r\n" },
        .{ .path = "bin/demo2-plugin", .data = shShim() },
        .{ .path = "README.md", .data = readmeText(n) },
    };
    try writeAll(io, root, &files);
    print("插件已生成: {s}/（Node MCP 插件；bin/demo2-plugin 双平台 shim exec node）\n", .{root});
    print("下一步:\n  1. 编辑 zilt-plugin.json 的 provides/permissions\n  2. 应用侧：Config.plugins 增 .{{ .path = \"{s}\" }}\n  3. zilt plugin check {s} 校验\n", .{ root, root });
    return 0;
}

fn usageErr(msg: []const u8) u8 {
    print("zilt plugin new: {s}\n", .{msg});
    return 2;
}

fn manifestText(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    return std.fmt.allocPrint(alloc,
        \\{{
        \\  "name": "{s}",
        \\  "version": "0.1.0",
        \\  "description": "{s} — Zilt 插件（MCP stdio）",
        \\  "platforms": ["windows", "linux", "macos"],
        \\  "entry": {{"windows": "bin/demo2.mjs", "linux": "bin/demo2.mjs", "macos": "bin/demo2.mjs"}},
        \\  "provides": {{"commands": ["hello"], "events": ["echoEvent"]}},
        \\  "subscribes": ["windowMoved"],
        \\  "permissions": {{}}
        \\}}
    , .{ name, name });
}

fn shShim() []const u8 {
    return "#!/bin/sh\nexec node \"$(dirname \"$0\")/demo2.mjs\" \"$@\"\n";
}

fn readmeText(name: []const u8) []const u8 {
    return std.fmt.allocPrint(g_alloc,
        \\# {s}（Zilt 插件）
        \\
        \\Node MCP stdio 插件：宿主经 `plugin_host` spawn `bin/demo2-plugin`，
        \\走 initialize → tools/list → tools/call 行协议（一行一条 JSON-RPC）。
        \\
        \\## 开发
        \\- 工具面在 `bin/demo2.mjs` 的 `TOOLS` 与 `tools/call` 分支实现；
        \\  **每个响应必须单行**（宿主按 \\n 分帧）
        \\- manifest 的 `provides.commands` 必须覆盖 tools/list 返回的全部工具名
        \\  （宿主装载时校验，多出即拒绝）
        \\- 权限：manifest `permissions.fs/http` 声明 scope；fs/http 经宿主代理
        \\  （反向 `zilt/fs` / `zilt/http` 请求）执行，scope/路径逃逸/大小上限在宿主校验
        \\
        \\## 接入
        \\应用 `Config.plugins` 增 `.( .path = "<本目录>" )` 形态（Zig：.{{ .path = "<本目录>" }}）；
        \\前端调用 `zilt.invoke("<name>.<command>")`。
        \\
    , .{name}) catch "";
}

fn nodeEntrySource() []const u8 {
    return @import("plugin_node_entry.zig").source;
}

fn replaceName(alloc: std.mem.Allocator, src: []const u8, needle: []const u8, name: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    var i: usize = 0;
    while (i < src.len) {
        if (std.mem.startsWith(u8, src[i..], needle)) {
            try out.appendSlice(alloc, name);
            i += needle.len;
        } else {
            try out.append(alloc, src[i]);
            i += 1;
        }
    }
    return out.items;
}

// ---------------------------------------------------------------------------
// plugin add
// ---------------------------------------------------------------------------

fn cmdAdd(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var src: ?[]const u8 = null;
    var dest_root: []const u8 = "plugins";
    var rev: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.startsWith(u8, a, "--dir=")) {
            dest_root = a["--dir=".len..];
        } else if (eqlStr(u8, a, "--dir")) {
            i += 1;
            if (i >= args.len) return addErr("--dir 需要值", 2);
            dest_root = args[i];
        } else if (std.mem.startsWith(u8, a, "--rev=")) {
            rev = a["--rev=".len..];
        } else if (eqlStr(u8, a, "--rev")) {
            i += 1;
            if (i >= args.len) return addErr("--rev 需要值", 2);
            rev = args[i];
        } else if (std.mem.startsWith(u8, a, "-")) {
            return addErr("未知参数", 2);
        } else if (src == null) {
            src = a;
        } else {
            return addErr("多余参数", 2);
        }
    }
    const s = src orelse return addErr("缺少来源（owner/repo / 本地路径 / git URL）", 2);

    // owner/repo → GitHub URL；本地路径 / git URL 原样
    // owner/repo 识别收紧（E2E 取证：Windows 绝对路径含 '/' 被误判）：
    // 仅 `^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$`（恰一段 '/'，无盘符/协议/多段）→ GitHub URL；
    // 其余（git URL / 本地路径）原样。
    const git_url: []const u8 = blk: {
        if (looksLikeOwnerRepo(s)) {
            break :blk std.fmt.allocPrint(alloc, "https://github.com/{s}.git", .{s}) catch return 1;
        }
        break :blk s;
    };

    const io = toolIo();
    // v0.7.3：默认 plugins/ 可能不存在；git clone 不会为临时目标创建父目录。
    Io.Dir.cwd().createDirPath(io, dest_root) catch |err| {
        print("zilt add: 创建目录 '{s}' 失败：{s}\n", .{ dest_root, @errorName(err) });
        return 1;
    };
    // 先 clone 到临时目录读 manifest.name → 再落到 plugins/<name>
    const tmp = std.fmt.allocPrint(alloc, "{s}/.zilt-add-tmp", .{dest_root}) catch return 1;
    defer {
        Io.Dir.cwd().deleteTree(io, tmp) catch {};
    }
    var clone_argv: std.ArrayListUnmanaged([]const u8) = .empty;
    defer clone_argv.deinit(alloc);
    clone_argv.appendSlice(alloc, &.{ "git", "clone", "--depth", "1" }) catch return 1;
    if (rev) |r| {
        clone_argv.append(alloc, "--branch") catch return 1;
        clone_argv.append(alloc, r) catch return 1;
    }
    clone_argv.append(alloc, git_url) catch return 1;
    clone_argv.append(alloc, tmp) catch return 1;

    try spawnOrDie(clone_argv.items);
    // 删除 .git（分发物 = 工作树快照）
    const git_dir = std.fmt.allocPrint(alloc, "{s}/.git", .{tmp}) catch return 1;
    Io.Dir.cwd().deleteTree(io, git_dir) catch {};

    const m = readManifest(alloc, tmp) catch {
        return addErr("clone 成功但缺 zilt-plugin.json（或 manifest 非法）——不是 Zilt 插件仓库", 1);
    };
    const dest = std.fmt.allocPrint(alloc, "{s}/{s}", .{ dest_root, m.name }) catch return 1;
    if (Io.Dir.cwd().access(io, dest, .{})) |_| {
        print("zilt add: '{s}' 已存在（先删除或换 --dir）\n", .{dest});
        return 1;
    } else |_| {}
    // rename tmp → dest（同盘 rename 快；跨盘退化由 git 重 clone——v0.7.1 从简：先 rename，失败报错）
    Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), dest, io) catch {
        return addErr("移动 clone 结果失败（跨盘？）", 1);
    };

    print("已安装: {s}（{s} v{s}）\n", .{ dest, m.name, m.version });
    // 权限注入提示（不静默改用户文件）
    print("\n接入步骤（不自动改应用文件）:\n", .{});
    if (m.commands.len > 0) {
        print("  1. capability 的 commands 增通配: \"", .{});
        for (m.commands, 0..) |c, idx| {
            print("{s}.{s}{s}", .{ m.name, c, if (idx + 1 < m.commands.len) "," else "" });
        }
        print("\"（或 \"*.\" 通配应用面）\n", .{});
    }
    print("  2. Config.plugins 增: .{{ .path = \"{s}\" }}\n", .{dest});
    if (m.fs_scopes.len > 0 or m.http_scopes.len > 0) {
        print("  3. 插件声明权限 fs={d} http={d}——scope 校验在宿主执行点（deny 优先）\n", .{ m.fs_scopes.len, m.http_scopes.len });
    }
    return 0;
}

/// `owner/repo` 形态识别（GitHub 简写）：恰一个 '/'，两段非空，
/// 不含盘符/协议/前导斜杠。
pub fn looksLikeOwnerRepo(s: []const u8) bool {
    if (s.len == 0) return false;
    if (std.mem.startsWith(u8, s, "/") or std.mem.startsWith(u8, s, "\\")) return false;
    if (std.mem.indexOf(u8, s, "://") != null) return false;
    if (s.len >= 2 and s[1] == ':') return false; // 盘符 C:/
    const slash = std.mem.indexOfScalar(u8, s, '/') orelse return false;
    if (std.mem.indexOfScalarPos(u8, s, slash + 1, '/') != null) return false; // 多段路径
    const owner = s[0..slash];
    const repo = s[slash + 1 ..];
    if (owner.len == 0 or repo.len == 0) return false;
    if (!std.ascii.isAlphanumeric(owner[0])) return false; // ./local、.git 等相对形态是本地路径
    for (owner) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_' and c != '.') return false;
    }
    for (repo) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_' and c != '.') return false;
    }
    return true;
}

fn readManifest(alloc: std.mem.Allocator, root: []const u8) !plugin_manifest.Manifest {
    const path = try std.fmt.allocPrint(alloc, "{s}/zilt-plugin.json", .{root});
    const io = toolIo();
    const text = Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(1 << 20)) catch return error.ManifestInvalid;
    return plugin_manifest.parse(alloc, text) catch error.ManifestInvalid;
}

fn spawnOrDie(argv: []const []const u8) !void {
    const io = toolIo();
    // 0.17：std.process.spawn(io, options) + wait(io)（Child.run 已移除）
    var child = std.process.spawn(io, .{ .argv = argv }) catch return error.GitFailed;
    const term = child.wait(io) catch return error.GitFailed;
    switch (term) {
        .exited => |code| if (code != 0) {
            print("zilt add: git 失败（exit {d}）\n", .{code});
            return error.GitFailed;
        },
        else => return error.GitFailed,
    }
}

fn addErr(msg: []const u8, code: u8) u8 {
    print("zilt add: {s}\n", .{msg});
    return code;
}

// ---------------------------------------------------------------------------
// plugin check
// ---------------------------------------------------------------------------

fn cmdCheck(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    if (args.len == 0 or eqlStr(u8, args[0], "--help") or eqlStr(u8, args[0], "-h")) {
        print("用法: zilt plugin check <插件目录>（manifest 校验 + entry 存在性；exit 0/1）\n", .{});
        return if (args.len == 0) 2 else 0;
    }
    const root = args[0];
    const io = toolIo();
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();

    const m = readManifest(a, root) catch {
        print("[fail] manifest 缺失或非法: {s}/zilt-plugin.json\n", .{root});
        return 1;
    };
    print("[ok]   manifest: {s} v{s}（platforms: ", .{ m.name, m.version });
    for (m.platforms, 0..) |p, idx| {
        print("{s}{s}", .{ @tagName(p), if (idx + 1 < m.platforms.len) "," else "" });
    }
    print("）\n", .{});

    const cur: plugin_manifest.Platforms = switch (@import("builtin").os.tag) {
        .windows => .windows,
        .macos => .macos,
        else => .linux,
    };
    var issues: usize = 0;
    if (m.entry.forPlatform(cur)) |rel| {
        const p = std.fmt.allocPrint(a, "{s}/{s}", .{ root, rel }) catch return 1;
        if (Io.Dir.cwd().access(io, p, .{})) |_| {
            print("[ok]   entry（{s}）: {s}\n", .{ @tagName(cur), rel });
        } else |_| {
            print("[fail] entry 缺失（{s}）: {s}\n", .{ @tagName(cur), rel });
            issues += 1;
        }
    } else {
        print("[fail] 当前平台 {s} 无 entry\n", .{@tagName(cur)});
        issues += 1;
    }
    print("[info] provides: commands={d} events={d} subscribes={d}\n", .{ m.commands.len, m.events.len, m.subscribes.len });
    print("[info] permissions: fs={d} http={d}（scope 校验在宿主执行点）\n", .{ m.fs_scopes.len, m.http_scopes.len });
    if (issues == 0) {
        print("plugin check: all passed\n", .{});
        return 0;
    }
    print("plugin check: {d} issue(s)\n", .{issues});
    return 1;
}

// ---------------------------------------------------------------------------
// 文件写入助手
// ---------------------------------------------------------------------------

const FileSpec = struct { path: []const u8, data: []const u8 };

fn writeAll(io: Io, root: []const u8, files: []const FileSpec) !void {
    Io.Dir.cwd().createDirPath(io, root) catch {};
    for (files) |f| {
        const p = try std.fmt.allocPrint(g_alloc, "{s}/{s}", .{ root, f.path });
        if (std.fs.path.dirname(p)) |d| Io.Dir.cwd().createDirPath(io, d) catch {};
        Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = f.data }) catch return error.WriteFailed;
    }
    // Linux/macOS：sh shim 需要执行位（Windows .cmd 无此要求）
    if (@import("builtin").os.tag != .windows) {
        for (files) |f| {
            if (std.mem.indexOfScalar(u8, f.path, '.') == null or std.mem.endsWith(u8, f.path, "/demo2-plugin")) {
                const p = try std.fmt.allocPrint(g_alloc, "{s}/{s}", .{ root, f.path });
                setExecBit(io, p);
            }
        }
    }
}

fn setExecBit(io: Io, path: []const u8) void {
    // 0.17 无 posix.fchmodat / Io.File.Stat.mode —— chmod 走 std.c（libc 已链接）
    _ = io;
    if (@import("builtin").os.tag == .windows) return;
    if (std.c.chmod(@ptrCast(path), 0o755) != 0) {
        print("zilt plugin new: chmod failed (manual chmod +x {s})\n", .{path});
    }
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "manifestText 产物过 plugin_manifest.parse" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const text = try manifestText(arena.allocator(), "my-plug");
    const m = try plugin_manifest.parse(arena.allocator(), text);
    try testing.expectEqualStrings("my-plug", m.name);
    try testing.expectEqual(@as(usize, 1), m.commands.len);
    try testing.expectEqualStrings("hello", m.commands[0]);
    try testing.expect(m.entry.forPlatform(.windows) != null);
    try testing.expect(m.entry.forPlatform(.linux) != null);
}

test "looksLikeOwnerRepo 识别收紧" {
    try testing.expect(looksLikeOwnerRepo("windchenhy/zilt-plugins"));
    try testing.expect(looksLikeOwnerRepo("a/b.git"));
    // 否定：绝对路径 / 盘符 / 多段 / 协议 / 空段
    try testing.expect(!looksLikeOwnerRepo("C:/Users/x/repo"));
    try testing.expect(!looksLikeOwnerRepo("/tmp/plug-src"));
    try testing.expect(!looksLikeOwnerRepo("./local"));
    try testing.expect(!looksLikeOwnerRepo("a/b/c"));
    try testing.expect(!looksLikeOwnerRepo("https://github.com/a/b"));
    try testing.expect(!looksLikeOwnerRepo("a/"));
}

test "shShim exec node 同目录脚本" {
    const sh = shShim();
    try testing.expect(std.mem.startsWith(u8, sh, "#!/bin/sh"));
    try testing.expect(std.mem.indexOf(u8, sh, "node") != null);
    try testing.expect(std.mem.indexOf(u8, sh, "demo2.mjs") != null);
}
