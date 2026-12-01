//! v0.7.1 插件工具链（DESIGN_v0.7_plugins.md §2）+ v0.7.7 分发/运维
//! （DESIGN_v0.7.7-v0.8.md §1）：
//!
//!   `zilt plugin new <name>`     —— 脚手架：manifest + Node 入口 + 双平台 shim + README
//!   `zilt plugin add <src>`      —— 安装：registry 短名（`name[@ver]`）/ owner/repo /
//!                                  本地路径 / git URL；写 `plugins.lock.json`
//!   `zilt plugin check <dir>`    —— manifest 校验 + entry 存在性 + 面打印
//!   `zilt plugin list`           —— 扫描 plugins/* + lock（name/version/面/权限/lock 状态）
//!   `zilt plugin update <name>`  —— 重新解析 rev → 权限 diff → 落位 → 更新 lock
//!   `zilt plugin remove <name>`  —— 删目录 + lock 条目（被 Config.plugins 引用则拒绝）
//!   `zilt plugin verify`         —— 重算树/清单哈希 + 权限快照，比对 lock
//!   `zilt plugin search/info`    —— 静态 registry v1 查询
//!   `zilt plugin logs <name>`    —— 读插件日志（-f 跟随）
//!   `zilt plugin status`         —— 读宿主写出的 `<appData>/plugins/state.json`
//!
//! 输出约定：人类可读信息走 stderr（std.debug.print）；`--json` 结果走 **stdout**
//! （CI/脚本可直接管道给 jq，不受 stderr 噪声干扰）。
//!
//! 生成的 Node 插件 = MCP stdio server 子集（与宿主 plugin_host 行协议对齐）；
//! bin/ 下双平台 shim（cmd / sh）exec `node <脚本>`——插件本身零构建。

const std = @import("std");
const Io = std.Io;
const plugin_manifest = @import("zilt").plugin_manifest;
const lock_mod = @import("plugin_lock.zig");
const registry_mod = @import("plugin_registry.zig");
const plugin_dev = @import("plugin_dev.zig");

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
    if (eqlStr(u8, sub, "list")) return cmdList(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "update")) return cmdUpdate(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "remove")) return cmdRemove(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "verify")) return cmdVerify(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "search")) return cmdSearch(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "info")) return cmdInfo(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "logs")) return cmdLogs(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "status")) return cmdStatus(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "dev")) return cmdDev(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "test")) return cmdTest(g_alloc, args[1..]);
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
        \\  plugin new <name>             脚手架生成 Node MCP 插件（manifest + bin shim + README）
        \\  plugin add <src|name[@ver]>   安装：registry 短名 / owner/repo / 本地路径 / git URL
        \\                                （写 plugins.lock.json；--dir / --rev / --yes）
        \\  plugin check <dir>            校验 manifest + entry 存在性 + 面打印（exit 0/1）
        \\  plugin list [--json]          列出已装插件（含 lock 状态）
        \\  plugin update <name|--all>    按来源重新解析 rev → 权限 diff → 落位 → 更新 lock
        \\  plugin remove <name>          删除插件目录 + lock 条目（--force 跳过引用检查）
        \\  plugin verify [--json]        重算树/清单哈希 + 权限快照，比对 lock（exit 0/1）
        \\  plugin search [kw] [--json]   查静态 registry
        \\  plugin info <name> [--json]   查看 registry 条目（版本/权限）
        \\  plugin logs <name> [-f]       打印插件日志（日志目录由 app_id 解析）
        \\  plugin status [--json]        读宿主写出的插件状态快照
        \\  plugin dev <dir> [--call n=json]  独立 MCP 宿主：握手/tools-list/调用 + 文件变更重握手
        \\  plugin test <dir>             跑 zilt-plugin.test.json（calls + expect；失败 exit 1）
        \\
        \\registry 来源: ZILT_PLUGIN_REGISTRY（URL 或本地路径）；验签公钥:
        \\  ZILT_PLUGIN_REGISTRY_PUBKEY（hex/base64，配置后强制 registry.json.sig）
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
// plugin add（git / registry）
// ---------------------------------------------------------------------------

const AddOpts = struct {
    src: []const u8 = "",
    dest_root: []const u8 = "plugins",
    rev: ?[]const u8 = null,
    yes: bool = false,
    json: bool = false,
};

fn parseAddArgs(args: []const []const u8) !?AddOpts {
    var o = AddOpts{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.startsWith(u8, a, "--dir=")) {
            o.dest_root = a["--dir=".len..];
        } else if (eqlStr(u8, a, "--dir")) {
            i += 1;
            if (i >= args.len) return null;
            o.dest_root = args[i];
        } else if (std.mem.startsWith(u8, a, "--rev=")) {
            o.rev = a["--rev=".len..];
        } else if (eqlStr(u8, a, "--rev")) {
            i += 1;
            if (i >= args.len) return null;
            o.rev = args[i];
        } else if (eqlStr(u8, a, "--yes") or eqlStr(u8, a, "-y")) {
            o.yes = true;
        } else if (eqlStr(u8, a, "--json")) {
            o.json = true;
        } else if (std.mem.startsWith(u8, a, "-")) {
            return null;
        } else if (o.src.len == 0) {
            o.src = a;
        } else {
            return null;
        }
    }
    if (o.src.len == 0) return null;
    return o;
}

fn cmdAdd(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    const o = (parseAddArgs(args) catch null) orelse {
        print("zilt plugin add: 参数非法（add <src|name[@ver]> [--dir d] [--rev r] [--yes] [--json]）\n", .{});
        return 2;
    };
    // registry 短名（无路径分隔符）→ 查 registry；否则按 git 来源
    if (registry_mod.looksLikeRegistryName(o.src)) return addFromRegistry(alloc, o);
    const git_url = if (looksLikeOwnerRepo(o.src))
        (std.fmt.allocPrint(alloc, "https://github.com/{s}.git", .{o.src}) catch return 1)
    else
        o.src;
    return addFromGit(alloc, o, git_url, o.rev, null);
}

const InstallResult = struct {
    dir: []const u8,
    name: []const u8,
    version: []const u8,
    rev: []const u8,
    tree_sha256: []const u8,
    manifest_sha256: []const u8,
    permissions: lock_mod.Perms,
};

fn addFromGit(
    alloc: std.mem.Allocator,
    o: AddOpts,
    git_url: []const u8,
    rev: ?[]const u8,
    expect_checksum: ?[]const u8,
) !u8 {
    const io = toolIo();
    Io.Dir.cwd().createDirPath(io, o.dest_root) catch |err| {
        print("zilt add: 创建目录 '{s}' 失败：{s}\n", .{ o.dest_root, @errorName(err) });
        return 1;
    };
    const tmp = std.fmt.allocPrint(alloc, "{s}/.zilt-add-tmp", .{o.dest_root}) catch return 1;
    defer Io.Dir.cwd().deleteTree(io, tmp) catch {};

    var clone_argv: std.ArrayListUnmanaged([]const u8) = .empty;
    defer clone_argv.deinit(alloc);
    // core.autocrlf=false：树哈希按文件字节算，Windows 上默认 CRLF 转换会让
    // 同一仓库的哈希与 Linux/macOS 不一致（R-0.7.7a）。
    clone_argv.appendSlice(alloc, &.{ "git", "-c", "core.autocrlf=false", "clone", "--depth", "1" }) catch return 1;
    if (rev) |r| {
        clone_argv.append(alloc, "--branch") catch return 1;
        clone_argv.append(alloc, r) catch return 1;
    }
    clone_argv.append(alloc, git_url) catch return 1;
    clone_argv.append(alloc, tmp) catch return 1;

    spawnOrDie(clone_argv.items) catch return 1;

    // clone 后立刻取 HEAD（删 .git 之前），lock 里记录可复现 rev
    const resolved_rev: []const u8 = blk: {
        const out = captureCmd(alloc, &.{ "git", "-C", tmp, "rev-parse", "HEAD" }) orelse break :blk rev orelse "";
        break :blk std.mem.trim(u8, out, " \t\r\n");
    };
    // 删除 .git（分发物 = 工作树快照）
    const git_dir = std.fmt.allocPrint(alloc, "{s}/.git", .{tmp}) catch return 1;
    Io.Dir.cwd().deleteTree(io, git_dir) catch {};

    const m = readManifest(alloc, tmp) catch {
        print("zilt add: clone 成功但缺 zilt-plugin.json（或 manifest 非法）——不是 Zilt 插件仓库\n", .{});
        return 1;
    };
    const dest = std.fmt.allocPrint(alloc, "{s}/{s}", .{ o.dest_root, m.name }) catch return 1;
    if (Io.Dir.cwd().access(io, dest, .{})) |_| {
        print("zilt add: '{s}' 已存在（先删除或换 --dir；升级用 plugin update）\n", .{dest});
        return 1;
    } else |_| {}

    // checksum（registry 提供时）先校验：不通过不落位
    const tree = lock_mod.treeHashPath(io, alloc, tmp) catch |e| {
        print("zilt add: 树哈希失败：{s}\n", .{@errorName(e)});
        return 1;
    };
    if (expect_checksum) |cs| {
        if (!checksumMatches(cs, tree)) {
            print("zilt add: checksum 不匹配（registry {s} ≠ 实际 sha256:{s}）——拒绝安装\n", .{ cs, tree });
            return 1;
        }
    }

    Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), dest, io) catch {
        print("zilt add: 移动 clone 结果失败（跨盘？）\n", .{});
        return 1;
    };

    const result: InstallResult = .{
        .dir = dest,
        .name = m.name,
        .version = m.version,
        .rev = resolved_rev,
        .tree_sha256 = tree,
        .manifest_sha256 = lock_mod.manifestHashPath(io, alloc, dest) catch "",
        .permissions = .{ .fs = m.fs_scopes, .http = m.http_scopes },
    };
    writeLockEntry(alloc, result, git_url) catch |e| {
        print("zilt add: 写 plugins.lock.json 失败：{s}（插件已落位，可重新 verify 修复）\n", .{@errorName(e)});
    };
    printInstallSummary(o.json, result, git_url, "已安装");
    return 0;
}

fn addFromRegistry(alloc: std.mem.Allocator, o: AddOpts) !u8 {
    const q = registry_mod.parseQuery(o.src);
    const reg = loadRegistry(alloc) catch |e| {
        print("zilt add: registry 不可用：{s}（设置 ZILT_PLUGIN_REGISTRY 为 URL 或本地路径）\n", .{@errorName(e)});
        return 1;
    };
    const p = reg.find(q.name) orelse {
        print("zilt add: registry 里没有插件 '{s}'（用 plugin search 查）\n", .{q.name});
        return 1;
    };
    const want_ver: ?[]const u8 = q.version orelse o.rev;
    const v = p.pick(want_ver) orelse {
        print("zilt add: '{s}' 没有版本 '{s}'\n", .{ q.name, q.version orelse o.rev orelse "latest" });
        return 1;
    };
    print("registry: {s} v{s}（repo {s}，rev {s}）\n", .{ p.name, v.version, p.repo, if (v.rev.len > 0) v.rev else "-" });
    print("权限: fs={d} http={d}\n", .{ v.permissions.fs.len, v.permissions.http.len });
    for (v.permissions.fs) |s| print("  fs   {s}\n", .{s});
    for (v.permissions.http) |s| print("  http {s}\n", .{s});
    if (v.min_zilt.len > 0) print("提示: min_zilt={s}（本工具不做版本硬校验）\n", .{v.min_zilt});
    if (!o.yes) {
        // 无交互式确认通道（CLI 可能跑在 CI）：权限非空且未 --yes → 要求显式确认
        if (v.permissions.fs.len > 0 or v.permissions.http.len > 0) {
            print("zilt add: 安装需要确认权限——加 --yes 跳过（CI: --yes 或 ZILT_PLUGIN_PERMISSIONS=allow）\n", .{});
            if (!allowPermissionsByEnv()) return 1;
        }
    }
    return addFromGit(alloc, o, p.repo, if (v.rev.len > 0) v.rev else null, if (v.checksum.len > 0) v.checksum else null);
}

fn allowPermissionsByEnv() bool {
    const v = getEnv(g_alloc, "ZILT_PLUGIN_PERMISSIONS") orelse return false;
    return std.mem.eql(u8, v, "allow");
}

/// 跨平台 env（Windows 走 win32：`zilt` exe 不链 libc，std.c.getenv 会触发链接要求）。
fn getEnv(alloc: std.mem.Allocator, name: []const u8) ?[]const u8 {
    if (comptime @import("builtin").os.tag == .windows) {
        const w = @import("zilt").platform_windows.win32;
        const v = w.getEnvUtf8(alloc, name) orelse return null;
        if (v.len == 0) {
            alloc.free(v);
            return null;
        }
        return v;
    }
    const name_z = alloc.allocSentinel(u8, name.len, 0) catch return null;
    defer alloc.free(name_z);
    @memcpy(name_z[0..name.len], name);
    const v = std.c.getenv(name_z.ptr) orelse return null;
    return alloc.dupe(u8, std.mem.span(v)) catch null;
}

/// `sha256:<hex>` / 裸 hex 两种写法都接受。
fn checksumMatches(expected: []const u8, actual_hex: []const u8) bool {
    var e = expected;
    if (std.mem.startsWith(u8, e, "sha256:")) e = e["sha256:".len..];
    return std.ascii.eqlIgnoreCase(e, actual_hex);
}

fn writeLockEntry(alloc: std.mem.Allocator, r: InstallResult, source: []const u8) !void {
    const io = toolIo();
    const old = lock_mod.read(io, alloc, lock_mod.default_path) catch lock_mod.empty;
    const now = lock_mod.nowIso(io, alloc) catch "";
    const updated = try lock_mod.upsert(alloc, old, .{
        .name = r.name,
        .dir = r.dir,
        .source = source,
        .rev = r.rev,
        .manifest_sha256 = r.manifest_sha256,
        .tree_sha256 = r.tree_sha256,
        .permissions = r.permissions,
        .installed_at = now,
    });
    try lock_mod.writeAtomic(io, alloc, lock_mod.default_path, updated);
}

fn printInstallSummary(json: bool, r: InstallResult, source: []const u8, verb: []const u8) void {
    if (json) {
        const out = std.json.Stringify.valueAlloc(g_alloc, .{
            .ok = true,
            .name = r.name,
            .version = r.version,
            .dir = r.dir,
            .source = source,
            .rev = r.rev,
            .tree_sha256 = r.tree_sha256,
            .manifest_sha256 = r.manifest_sha256,
            .fs = r.permissions.fs,
            .http = r.permissions.http,
        }, .{}) catch return;
        outJson(out);
    }
    print("{s}: {s}（{s} v{s}，rev {s}，tree {s}）\n", .{
        verb, r.dir, r.name, r.version, if (r.rev.len > 0) r.rev else "-", r.tree_sha256[0..@min(r.tree_sha256.len, 12)],
    });
    print("lock: {s}（plugins.lock.json）\n", .{lock_mod.default_path});
    if (r.permissions.fs.len > 0 or r.permissions.http.len > 0) {
        print("权限: fs={d} http={d}（scope 校验在宿主执行点，deny 优先）\n", .{ r.permissions.fs.len, r.permissions.http.len });
    }
    print("接入步骤（不自动改应用文件）:\n  1. capability 的 commands 增 \"{s}.*\" 或逐条\n  2. Config.plugins 增: .{{ .path = \"{s}\" }}\n", .{ r.name, r.dir });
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
    var child = std.process.spawn(io, .{ .argv = argv }) catch return error.GitFailed;
    const term = child.wait(io) catch return error.GitFailed;
    switch (term) {
        .exited => |code| if (code != 0) {
            print("zilt plugin: git 失败（exit {d}）\n", .{code});
            return error.GitFailed;
        },
        else => return error.GitFailed,
    }
}

fn captureCmd(alloc: std.mem.Allocator, argv: []const []const u8) ?[]u8 {
    const io = toolIo();
    var child = std.process.spawn(io, .{
        .argv = argv,
        .stdout = .pipe,
        .stderr = .ignore,
    }) catch return null;
    const stdout = child.stdout orelse return null;
    var rbuf: [4096]u8 = undefined;
    var rd = stdout.reader(io, &rbuf);
    const txt = rd.interface.allocRemaining(alloc, .limited(256 * 1024)) catch null;
    _ = child.wait(io) catch {};
    return txt;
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
// plugin list
// ---------------------------------------------------------------------------

const Scanned = struct {
    root: []const u8,
    manifest: ?plugin_manifest.Manifest = null,
    locked: bool = false,
    lock_entry: ?lock_mod.Plugin = null,
};

/// 扫描 `<dirs>/*/zilt-plugin.json`：plugins/ 下有 manifest 的目录即候选。
fn scanPluginDirs(alloc: std.mem.Allocator, root: []const u8) !std.ArrayListUnmanaged(Scanned) {
    const io = toolIo();
    var out: std.ArrayListUnmanaged(Scanned) = .empty;
    var dir = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return out;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .directory) continue;
        const sub = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, entry.name });
        const m = readManifest(alloc, sub) catch continue;
        try out.append(alloc, .{ .root = sub, .manifest = m });
    }
    return out;
}

fn cmdList(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var json = false;
    var root: []const u8 = "plugins";
    for (args) |a| {
        if (eqlStr(u8, a, "--json")) json = true else if (std.mem.startsWith(u8, a, "--dir=")) root = a["--dir=".len..] else {
            print("用法: zilt plugin list [--json] [--dir=<plugins 根>]\n", .{});
            return 2;
        }
    }
    const io = toolIo();
    const lk = lock_mod.read(io, alloc, lock_mod.default_path) catch lock_mod.empty;

    var scanned = try scanPluginDirs(alloc, root);
    defer scanned.deinit(alloc);
    // lock 里有但目录里没有的条目也要报（缺目录 = 异常态）
    for (lk.plugins) |entry| {
        var found = false;
        for (scanned.items) |s| {
            if (s.manifest) |m| {
                if (std.mem.eql(u8, m.name, entry.name)) found = true;
            }
        }
        if (!found) try scanned.append(alloc, .{ .root = entry.dir, .locked = true, .lock_entry = entry });
    }
    for (scanned.items) |*s| {
        if (s.manifest) |m| {
            if (lock_mod.find(lk, m.name)) |le| {
                s.locked = true;
                s.lock_entry = le;
            }
        }
    }

    if (json) {
        var arr: std.ArrayListUnmanaged(u8) = .empty;
        arr.append(alloc, '[') catch return 1;
        for (scanned.items, 0..) |s, i| {
            if (i != 0) arr.append(alloc, ',') catch return 1;
            const item = if (s.manifest) |m| std.json.Stringify.valueAlloc(alloc, .{
                .name = m.name,
                .version = m.version,
                .dir = s.root,
                .platforms = m.platforms,
                .commands = m.commands,
                .events = m.events,
                .fs = m.fs_scopes,
                .http = m.http_scopes,
                .locked = s.locked,
                .source = if (s.lock_entry) |le| le.source else "",
                .rev = if (s.lock_entry) |le| le.rev else "",
                .tree_sha256 = if (s.lock_entry) |le| le.tree_sha256 else "",
            }, .{}) catch return 1 else std.json.Stringify.valueAlloc(alloc, .{
                .name = if (s.lock_entry) |le| le.name else "",
                .dir = s.root,
                .locked = true,
                .missing = true,
                .source = if (s.lock_entry) |le| le.source else "",
                .rev = if (s.lock_entry) |le| le.rev else "",
                .tree_sha256 = if (s.lock_entry) |le| le.tree_sha256 else "",
            }, .{}) catch return 1;
            arr.appendSlice(alloc, item) catch return 1;
        }
        arr.append(alloc, ']') catch return 1;
        arr.append(alloc, '\n') catch return 1;
        outJson(arr.items);
        return 0;
    }

    if (scanned.items.len == 0) {
        print("（{s}/ 下没有插件；用 zilt plugin add <name> 安装）\n", .{root});
        return 0;
    }
    print("{s:<14} {s:<9} {s:<6} {s:<5} {s:<26} {s}\n", .{ "NAME", "VERSION", "LOCK", "CMDS", "PERMISSIONS", "DIR" });
    for (scanned.items) |s| {
        if (s.manifest) |m| {
            print("{s:<14} {s:<9} {s:<6} {d:<5} fs={d} http={d}             {s}\n", .{
                m.name, m.version, if (s.locked) "yes" else "no", m.commands.len, m.fs_scopes.len, m.http_scopes.len, s.root,
            });
        } else {
            print("{s:<14} {s:<9} {s:<6} {s:<5} {s:<26} {s}（目录缺失）\n", .{
                if (s.lock_entry) |le| le.name else "?", "-", "yes", "-", "-", s.root,
            });
        }
    }
    print("（lock: {s}，共 {d} 条）\n", .{ lock_mod.default_path, lk.plugins.len });
    return 0;
}

// ---------------------------------------------------------------------------
// plugin verify
// ---------------------------------------------------------------------------

const VerifyIssue = struct {
    code: []const u8,
    detail: []const u8,
};

fn cmdVerify(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var json = false;
    for (args) |a| {
        if (eqlStr(u8, a, "--json")) json = true else if (eqlStr(u8, a, "--help") or eqlStr(u8, a, "-h")) {
            print("用法: zilt plugin verify [--json]（重算树/清单哈希 + 权限快照，比对 lock）\n", .{});
            return 0;
        } else {
            print("zilt plugin verify: 未知参数 '{s}'\n", .{a});
            return 2;
        }
    }
    const io = toolIo();
    const lk = lock_mod.read(io, alloc, lock_mod.default_path) catch |e| {
        print("zilt plugin verify: 读 {s} 失败：{s}\n", .{ lock_mod.default_path, @errorName(e) });
        return 1;
    };
    if (lk.plugins.len == 0) {
        if (json) outJson("{\"ok\":true,\"plugins\":[]}\n");
        print("plugin verify: lock 为空（无可校验条目）\n", .{});
        return 0;
    }

    var results: std.ArrayListUnmanaged(u8) = .empty;
    var bad: usize = 0;
    if (json) results.append(alloc, '[') catch return 1;

    for (lk.plugins, 0..) |entry, idx| {
        var issues: std.ArrayListUnmanaged(VerifyIssue) = .empty;
        var ok = true;

        // 目录存在？
        if (Io.Dir.cwd().access(io, entry.dir, .{})) |_| {
            // 树哈希
            const th = lock_mod.treeHashPath(io, alloc, entry.dir) catch |e| blk: {
                try issues.append(alloc, .{ .code = "tree_unreadable", .detail = @errorName(e) });
                ok = false;
                break :blk "";
            };
            if (th.len > 0 and entry.tree_sha256.len > 0 and !std.mem.eql(u8, th, entry.tree_sha256)) {
                try issues.append(alloc, .{ .code = "tree_mismatch", .detail = th });
                ok = false;
            }
            const mh = lock_mod.manifestHashPath(io, alloc, entry.dir) catch "";
            if (mh.len > 0 and entry.manifest_sha256.len > 0 and !std.mem.eql(u8, mh, entry.manifest_sha256)) {
                try issues.append(alloc, .{ .code = "manifest_mismatch", .detail = mh });
                ok = false;
            }
            // 权限漂移：manifest 现状 vs lock 快照（改了 manifest 权限 = 需人工确认）
            if (readManifest(alloc, entry.dir)) |m| {
                const d = lock_mod.permDiff(alloc, entry.permissions, .{ .fs = m.fs_scopes, .http = m.http_scopes });
                if (d.any()) {
                    try issues.append(alloc, .{ .code = "permissions_drift", .detail = "manifest 权限与 lock 快照不一致" });
                    ok = false;
                }
            } else |_| {
                try issues.append(alloc, .{ .code = "manifest_invalid", .detail = entry.dir });
                ok = false;
            }
        } else |_| {
            try issues.append(alloc, .{ .code = "missing_dir", .detail = entry.dir });
            ok = false;
        }

        if (!ok) bad += 1;
        if (json) {
            if (idx != 0) results.append(alloc, ',') catch return 1;
            const item = std.json.Stringify.valueAlloc(alloc, .{
                .name = entry.name,
                .dir = entry.dir,
                .ok = ok,
                .issues = issues.items,
            }, .{}) catch return 1;
            results.appendSlice(alloc, item) catch return 1;
        } else {
            if (ok) {
                print("[ok]   {s}（{s}）\n", .{ entry.name, entry.dir });
            } else {
                print("[fail] {s}（{s}）\n", .{ entry.name, entry.dir });
                for (issues.items) |is| print("       - {s}: {s}\n", .{ is.code, is.detail });
            }
        }
    }

    if (json) {
        const tail = std.fmt.allocPrint(alloc, "],\n \"ok\":{s},\n \"failed\":{d}\n}}\n", .{
            if (bad == 0) "true" else "false", bad,
        }) catch return 1;
        results.appendSlice(alloc, tail) catch return 1;
        // 前置 {"plugins": 由这里补上（避免先拼后拼的复杂度）
        var full: std.ArrayListUnmanaged(u8) = .empty;
        full.appendSlice(alloc, "{\"plugins\":") catch return 1;
        full.appendSlice(alloc, results.items) catch return 1;
        outJson(full.items);
    }
    if (bad == 0) {
        print("plugin verify: {d} 个插件全部通过\n", .{lk.plugins.len});
        return 0;
    }
    print("plugin verify: {d}/{d} 个插件校验失败\n", .{ bad, lk.plugins.len });
    return 1;
}

// ---------------------------------------------------------------------------
// plugin update
// ---------------------------------------------------------------------------

fn cmdUpdate(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var name: ?[]const u8 = null;
    var all = false;
    var rev: ?[]const u8 = null;
    var yes = false;
    var json = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (eqlStr(u8, a, "--all")) {
            all = true;
        } else if (eqlStr(u8, a, "--yes") or eqlStr(u8, a, "-y")) {
            yes = true;
        } else if (eqlStr(u8, a, "--json")) {
            json = true;
        } else if (std.mem.startsWith(u8, a, "--rev=")) {
            rev = a["--rev=".len..];
        } else if (eqlStr(u8, a, "--rev")) {
            i += 1;
            if (i >= args.len) {
                print("zilt plugin update: --rev 需要值\n", .{});
                return 2;
            }
            rev = args[i];
        } else if (std.mem.startsWith(u8, a, "-")) {
            print("zilt plugin update: 未知参数 '{s}'\n", .{a});
            return 2;
        } else if (name == null) {
            name = a;
        } else {
            print("zilt plugin update: 多余参数\n", .{});
            return 2;
        }
    }
    if (name == null and !all) {
        print("用法: zilt plugin update <name|--all> [--rev <rev>] [--yes] [--json]\n", .{});
        return 2;
    }

    const io = toolIo();
    const lk = lock_mod.read(io, alloc, lock_mod.default_path) catch lock_mod.empty;
    if (lk.plugins.len == 0) {
        print("zilt plugin update: lock 为空（先 zilt plugin add）\n", .{});
        return 1;
    }

    var updated: std.ArrayListUnmanaged(u8) = .empty;
    if (json) updated.append(alloc, '[') catch return 1;
    var failures: usize = 0;
    var first = true;

    for (lk.plugins) |entry| {
        if (!all and !std.mem.eql(u8, name.?, entry.name)) continue;
        const r = updateOne(alloc, entry, rev, yes) catch |e| {
            print("[fail] {s}: {s}\n", .{ entry.name, @errorName(e) });
            failures += 1;
            if (json) {
                if (!first) updated.append(alloc, ',') catch return 1;
                first = false;
                const item = std.json.Stringify.valueAlloc(alloc, .{
                    .name = entry.name,
                    .ok = false,
                    .err = @errorName(e),
                }, .{}) catch return 1;
                updated.appendSlice(alloc, item) catch return 1;
            }
            continue;
        };
        if (json) {
            if (!first) updated.append(alloc, ',') catch return 1;
            first = false;
            const item = std.json.Stringify.valueAlloc(alloc, .{
                .name = r.name,
                .ok = true,
                .version = r.version,
                .rev = r.rev,
                .dir = r.dir,
            }, .{}) catch return 1;
            updated.appendSlice(alloc, item) catch return 1;
        }
        print("[ok]   {s} → v{s}（rev {s}）\n", .{ r.name, r.version, if (r.rev.len > 0) r.rev else "-" });
    }

    if (name != null and !all) {
        var exists = false;
        for (lk.plugins) |entry| {
            if (std.mem.eql(u8, name.?, entry.name)) exists = true;
        }
        if (!exists) {
            print("zilt plugin update: lock 里没有 '{s}'\n", .{name.?});
            return 1;
        }
    }

    if (json) {
        updated.append(alloc, ']') catch return 1;
        updated.append(alloc, '\n') catch return 1;
        outJson(updated.items);
    }
    return if (failures == 0) 0 else 1;
}

/// 单个插件升级：clone → 权限 diff → （需 --yes）→ 替换目录 → 更新 lock。
fn updateOne(
    alloc: std.mem.Allocator,
    entry: lock_mod.Plugin,
    rev_override: ?[]const u8,
    yes: bool,
) !InstallResult {
    if (entry.source.len == 0) {
        print("{s}: lock 无 source（无法解析来源）——重装一次 plugin add\n", .{entry.name});
        return error.NoSource;
    }
    const io = toolIo();
    // 暂存目录必须与插件目录**同级**：落位时要删旧目录，不能把 tmp 一起删掉。
    const parent = std.fs.path.dirname(entry.dir) orelse ".";
    const tmp = try std.fmt.allocPrint(alloc, "{s}/.zilt-update-tmp-{s}", .{ parent, entry.name });
    Io.Dir.cwd().deleteTree(io, tmp) catch {};
    defer Io.Dir.cwd().deleteTree(io, tmp) catch {};

    // 默认取来源最新（不带 --rev 时不锁定旧 rev，否则 update 永远原地踏步）
    const want_rev = rev_override;
    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    defer argv.deinit(alloc);
    try argv.appendSlice(alloc, &.{ "git", "-c", "core.autocrlf=false", "clone", "--depth", "1" });
    if (want_rev) |r| {
        // rev 可能是 tag/branch 或完整 sha：sha 不能作 --branch，回退到全量 clone
        if (r.len >= 40) {
            argv.clearRetainingCapacity();
            try argv.appendSlice(alloc, &.{ "git", "-c", "core.autocrlf=false", "clone" });
        } else {
            try argv.append(alloc, "--branch");
            try argv.append(alloc, r);
        }
    }
    try argv.append(alloc, entry.source);
    try argv.append(alloc, tmp);
    spawnOrDie(argv.items) catch return error.GitFailed;
    if (want_rev != null and want_rev.?.len >= 40) {
        spawnOrDie(&.{ "git", "-C", tmp, "checkout", want_rev.? }) catch return error.GitFailed;
    }
    const resolved_rev: []const u8 = blk: {
        const out = captureCmd(alloc, &.{ "git", "-C", tmp, "rev-parse", "HEAD" }) orelse break :blk want_rev orelse "";
        break :blk std.mem.trim(u8, out, " \t\r\n");
    };
    const git_dir2 = try std.fmt.allocPrint(alloc, "{s}/.git", .{tmp});
    Io.Dir.cwd().deleteTree(io, git_dir2) catch {};

    const m = readManifest(alloc, tmp) catch return error.ManifestInvalid;
    if (!std.mem.eql(u8, m.name, entry.name)) return error.NameChanged;

    // 权限 diff：新增/删除 scope 逐条打印；有差异且未 --yes → 中止（不改磁盘）
    const d = lock_mod.permDiff(alloc, entry.permissions, .{ .fs = m.fs_scopes, .http = m.http_scopes });
    if (d.any()) {
        print("{s}: 权限变化\n", .{entry.name});
        for (d.fs_added) |s| print("  + fs   {s}\n", .{s});
        for (d.fs_removed) |s| print("  - fs   {s}\n", .{s});
        for (d.http_added) |s| print("  + http {s}\n", .{s});
        for (d.http_removed) |s| print("  - http {s}\n", .{s});
        if (!yes and !allowPermissionsByEnv()) {
            print("{s}: 权限变化需要确认——加 --yes 重新执行（未改动磁盘）\n", .{entry.name});
            return error.PermissionChanged;
        }
    }

    const tree = try lock_mod.treeHashPath(io, alloc, tmp);
    // 替换（可回滚）：旧目录 → `.zilt-old`；tmp → 正式目录；失败则回滚
    Io.Dir.cwd().createDirPath(io, parent) catch {};
    const old = try std.fmt.allocPrint(alloc, "{s}.zilt-old", .{entry.dir});
    Io.Dir.cwd().deleteTree(io, old) catch {};
    var had_old = false;
    if (Io.Dir.cwd().access(io, entry.dir, .{})) |_| {
        Io.Dir.cwd().rename(entry.dir, Io.Dir.cwd(), old, io) catch return error.MoveFailed;
        had_old = true;
    } else |_| {}
    Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), entry.dir, io) catch {
        if (had_old) Io.Dir.cwd().rename(old, Io.Dir.cwd(), entry.dir, io) catch {};
        return error.MoveFailed;
    };
    Io.Dir.cwd().deleteTree(io, old) catch {};

    const r: InstallResult = .{
        .dir = entry.dir,
        .name = m.name,
        .version = m.version,
        .rev = resolved_rev,
        .tree_sha256 = tree,
        .manifest_sha256 = lock_mod.manifestHashPath(io, alloc, entry.dir) catch "",
        .permissions = .{ .fs = m.fs_scopes, .http = m.http_scopes },
    };
    try writeLockEntry(alloc, r, entry.source);
    return r;
}

// ---------------------------------------------------------------------------
// plugin remove
// ---------------------------------------------------------------------------

fn cmdRemove(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var name: ?[]const u8 = null;
    var force = false;
    for (args) |a| {
        if (eqlStr(u8, a, "--force") or eqlStr(u8, a, "-f")) {
            force = true;
        } else if (eqlStr(u8, a, "--help") or eqlStr(u8, a, "-h")) {
            print("用法: zilt plugin remove <name> [--force]（被 Config.plugins 引用时默认拒绝）\n", .{});
            return 0;
        } else if (std.mem.startsWith(u8, a, "-")) {
            print("zilt plugin remove: 未知参数 '{s}'\n", .{a});
            return 2;
        } else if (name == null) {
            name = a;
        } else {
            print("zilt plugin remove: 多余参数\n", .{});
            return 2;
        }
    }
    const n = name orelse {
        print("用法: zilt plugin remove <name> [--force]\n", .{});
        return 2;
    };

    const io = toolIo();
    const lk = lock_mod.read(io, alloc, lock_mod.default_path) catch lock_mod.empty;
    const entry = lock_mod.find(lk, n);
    const dir: []const u8 = if (entry) |e| e.dir else try std.fmt.allocPrint(alloc, "plugins/{s}", .{n});

    const exists = if (Io.Dir.cwd().access(io, dir, .{})) |_| true else |_| false;
    if (!exists and entry == null) {
        print("zilt plugin remove: 没有插件 '{s}'（lock 与 plugins/ 均无）\n", .{n});
        return 1;
    }

    // 引用检查：应用源码里仍声明 `.path = "<dir>"` → 拒绝（除非 --force）
    if (!force) {
        if (findReferences(alloc, dir)) |hit| {
            print("zilt plugin remove: '{s}' 仍被 {s} 引用——先删掉 Config.plugins 条目，或用 --force\n", .{ n, hit });
            return 1;
        }
    }

    Io.Dir.cwd().deleteTree(io, dir) catch |e| {
        print("zilt plugin remove: 删除 '{s}' 失败：{s}\n", .{ dir, @errorName(e) });
        return 1;
    };
    if (entry != null) {
        const next = lock_mod.remove(alloc, lk, n) catch return 1;
        lock_mod.writeAtomic(io, alloc, lock_mod.default_path, next) catch |e| {
            print("zilt plugin remove: 更新 lock 失败：{s}\n", .{@errorName(e)});
            return 1;
        };
    }
    print("已移除: {s}（{s}{s}）\n", .{ n, dir, if (entry != null) " + lock 条目" else "" });
    return 0;
}

/// 在 src/ 与 frontend/ 的文本里找 `.path = "<dir>"` 形态的引用；返回首个命中文件。
fn findReferences(alloc: std.mem.Allocator, dir: []const u8) ?[]const u8 {
    const io = toolIo();
    const needle = std.fmt.allocPrint(alloc, "\"{s}\"", .{dir}) catch return null;
    for ([_][]const u8{ "src", "frontend" }) |root| {
        var d = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch continue;
        defer d.close(io);
        var walker = d.walk(alloc) catch continue;
        defer walker.deinit();
        while (walker.next(io) catch null) |e| {
            if (e.kind != .file) continue;
            if (!std.mem.endsWith(u8, e.path, ".zig") and !std.mem.endsWith(u8, e.path, ".js") and
                !std.mem.endsWith(u8, e.path, ".ts") and !std.mem.endsWith(u8, e.path, ".json")) continue;
            const text = d.readFileAlloc(io, e.path, alloc, .limited(2 << 20)) catch continue;
            if (std.mem.indexOf(u8, text, needle) != null) {
                return std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, e.path }) catch null;
            }
        }
    }
    return null;
}

// ---------------------------------------------------------------------------
// plugin search / info（registry v1）
// ---------------------------------------------------------------------------

fn registryLocation(alloc: std.mem.Allocator) ![]const u8 {
    if (getEnv(alloc, registry_mod.registry_env)) |s| {
        if (s.len > 0) return s;
    }
    return alloc.dupe(u8, registry_mod.default_url);
}

fn isHttpUrl(s: []const u8) bool {
    return std.mem.startsWith(u8, s, "http://") or std.mem.startsWith(u8, s, "https://");
}

fn fetchBytes(alloc: std.mem.Allocator, loc: []const u8) ![]u8 {
    const io = toolIo();
    if (!isHttpUrl(loc)) {
        return Io.Dir.cwd().readFileAlloc(io, loc, alloc, .limited(16 << 20)) catch |e| switch (e) {
            error.FileNotFound => error.RegistryNotFound,
            else => e,
        };
    }
    var client: std.http.Client = .{ .allocator = alloc, .io = io };
    defer client.deinit();
    var body: std.Io.Writer.Allocating = .init(alloc);
    errdefer body.deinit();
    const res = client.fetch(.{
        .location = .{ .url = loc },
        .response_writer = &body.writer,
        .method = .GET,
    }) catch return error.RegistryFetchFailed;
    if (@intFromEnum(res.status) < 200 or @intFromEnum(res.status) >= 300) return error.RegistryFetchFailed;
    return body.toOwnedSlice();
}

/// 取 registry：本地文件或 URL → 可选验签 → 解析。
fn loadRegistry(alloc: std.mem.Allocator) !registry_mod.Registry {
    const loc = try registryLocation(alloc);
    const bytes = try fetchBytes(alloc, loc);

    const pk: ?[]const u8 = getEnv(alloc, registry_mod.pubkey_env);
    var sig: ?[]const u8 = null;
    if (pk != null and pk.?.len > 0) {
        const sig_loc = try std.fmt.allocPrint(alloc, "{s}.sig", .{loc});
        sig = fetchBytes(alloc, sig_loc) catch null;
    }
    const vr = registry_mod.verifySignature(bytes, sig, pk) catch |e| {
        print("registry 验签失败：{s}（{s}）\n", .{ @errorName(e), loc });
        return e;
    };
    switch (vr) {
        .verified => print("registry: 签名已验证（{s}）\n", .{loc}),
        .no_pubkey => print("registry: 未配置 {s}——来源未验证（{s}）\n", .{ registry_mod.pubkey_env, loc }),
        .unsigned => print("registry: 未签名（{s}）\n", .{loc}),
    }
    return registry_mod.parse(alloc, bytes);
}

fn cmdSearch(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var kw: []const u8 = "";
    var json = false;
    for (args) |a| {
        if (eqlStr(u8, a, "--json")) {
            json = true;
        } else if (std.mem.startsWith(u8, a, "-")) {
            print("zilt plugin search: 未知参数 '{s}'\n", .{a});
            return 2;
        } else kw = a;
    }
    const reg = loadRegistry(alloc) catch |e| {
        print("zilt plugin search: registry 不可用：{s}\n", .{@errorName(e)});
        return 1;
    };
    const hits = reg.search(alloc, kw) catch return 1;
    if (json) {
        var arr: std.ArrayListUnmanaged(u8) = .empty;
        arr.append(alloc, '[') catch return 1;
        for (hits, 0..) |p, i| {
            if (i != 0) arr.append(alloc, ',') catch return 1;
            const latest = p.pick(null);
            const item = std.json.Stringify.valueAlloc(alloc, .{
                .name = p.name,
                .description = p.description,
                .repo = p.repo,
                .categories = p.categories,
                .version = if (latest) |v| v.version else "",
                .versions = p.versions.len,
            }, .{}) catch return 1;
            arr.appendSlice(alloc, item) catch return 1;
        }
        arr.append(alloc, ']') catch return 1;
        arr.append(alloc, '\n') catch return 1;
        outJson(arr.items);
        return 0;
    }
    if (hits.len == 0) {
        print("（no match: '{s}'）\n", .{kw});
        return 0;
    }
    for (hits) |p| {
        const latest = p.pick(null);
        print("{s:<16} {s:<9} {s}\n", .{ p.name, if (latest) |v| v.version else "-", p.description });
        if (p.categories.len > 0) {
            print("  categories: ", .{});
            for (p.categories, 0..) |c, i| print("{s}{s}", .{ c, if (i + 1 < p.categories.len) "," else "" });
            print("\n", .{});
        }
    }
    print("共 {d} 个（安装: zilt plugin add <name>[@version]）\n", .{hits.len});
    return 0;
}

fn cmdInfo(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var name: ?[]const u8 = null;
    var json = false;
    for (args) |a| {
        if (eqlStr(u8, a, "--json")) {
            json = true;
        } else if (std.mem.startsWith(u8, a, "-")) {
            print("zilt plugin info: 未知参数 '{s}'\n", .{a});
            return 2;
        } else if (name == null) name = a else {
            print("zilt plugin info: 多余参数\n", .{});
            return 2;
        }
    }
    const q = registry_mod.parseQuery(name orelse {
        print("用法: zilt plugin info <name>[@version] [--json]\n", .{});
        return 2;
    });
    const reg = loadRegistry(alloc) catch |e| {
        print("zilt plugin info: registry 不可用：{s}\n", .{@errorName(e)});
        return 1;
    };
    const p = reg.find(q.name) orelse {
        print("zilt plugin info: registry 里没有 '{s}'\n", .{q.name});
        return 1;
    };
    if (json) {
        const out = std.json.Stringify.valueAlloc(alloc, .{
            .name = p.name,
            .description = p.description,
            .repo = p.repo,
            .categories = p.categories,
            .versions = p.versions,
        }, .{}) catch return 1;
        var buf: std.ArrayListUnmanaged(u8) = .empty;
        buf.appendSlice(alloc, out) catch return 1;
        buf.append(alloc, '\n') catch return 1;
        outJson(buf.items);
        return 0;
    }
    print("{s} v{s}（{s}）\n", .{ p.name, if (p.pick(q.version)) |v| v.version else "?", p.description });
    print("repo: {s}\n", .{p.repo});
    if (p.categories.len > 0) {
        print("categories: ", .{});
        for (p.categories, 0..) |c, i| print("{s}{s}", .{ c, if (i + 1 < p.categories.len) "," else "" });
        print("\n", .{});
    }
    print("versions:\n", .{});
    for (p.versions) |v| {
        print("  {s:<10} rev={s} checksum={s}\n", .{
            v.version,
            if (v.rev.len > 0) v.rev else "-",
            if (v.checksum.len > 0) v.checksum else "-",
        });
        if (v.permissions.fs.len > 0 or v.permissions.http.len > 0) {
            for (v.permissions.fs) |s| print("      fs   {s}\n", .{s});
            for (v.permissions.http) |s| print("      http {s}\n", .{s});
        }
        if (v.min_zilt.len > 0) print("      min_zilt {s}\n", .{v.min_zilt});
    }
    return 0;
}

// ---------------------------------------------------------------------------
// plugin logs / status（appData 解析）
// ---------------------------------------------------------------------------

/// app_id：优先 `zilt.config.json` 的 app_id，其次 `src/project.zig`，最后默认值。
fn projectAppId(alloc: std.mem.Allocator) []const u8 {
    const io = toolIo();
    if (Io.Dir.cwd().readFileAlloc(io, "zilt.config.json", alloc, .limited(1 << 20))) |text| {
        if (std.json.parseFromSlice(std.json.Value, alloc, text, .{})) |parsed| {
            if (parsed.value == .object) {
                if (parsed.value.object.get("app_id")) |v| {
                    if (v == .string) return alloc.dupe(u8, v.string) catch "app.zilt.desktop";
                }
            }
        } else |_| {}
    } else |_| {}

    if (Io.Dir.cwd().readFileAlloc(io, "src/project.zig", alloc, .limited(1 << 20))) |text| {
        if (extractZigString(text, "app_id")) |v| return alloc.dupe(u8, v) catch "app.zilt.desktop";
    } else |_| {}
    return "app.zilt.desktop";
}

/// 从 Zig 源码取 `pub const <key> = "value";`
fn extractZigString(text: []const u8, key: []const u8) ?[]const u8 {
    const needle = std.fmt.allocPrint(g_alloc, "const {s} = \"", .{key}) catch return null;
    defer g_alloc.free(needle);
    const at = std.mem.indexOf(u8, text, needle) orelse return null;
    const start = at + needle.len;
    const end = std.mem.indexOfScalarPos(u8, text, start, '"') orelse return null;
    return text[start..end];
}

/// `<appData>`（与后端一致）：Windows %LOCALAPPDATA%\<app_id>；
/// macOS ~/Library/Application Support/<app_id>；Linux $XDG_DATA_HOME|~/.local/share/<app_id>。
fn appDataRoot(alloc: std.mem.Allocator, app_id: []const u8) ?[]const u8 {
    const tag = @import("builtin").os.tag;
    if (tag == .windows) {
        const lad = getEnv(alloc, "LOCALAPPDATA") orelse return null;
        return std.fmt.allocPrint(alloc, "{s}\\{s}", .{ lad, app_id }) catch null;
    }
    if (tag == .macos) {
        const home = getEnv(alloc, "HOME") orelse return null;
        return std.fmt.allocPrint(alloc, "{s}/Library/Application Support/{s}", .{ home, app_id }) catch null;
    }
    if (getEnv(alloc, "XDG_DATA_HOME")) |xdg| {
        if (xdg.len > 0) return std.fmt.allocPrint(alloc, "{s}/{s}", .{ xdg, app_id }) catch null;
    }
    const home = getEnv(alloc, "HOME") orelse return null;
    return std.fmt.allocPrint(alloc, "{s}/.local/share/{s}", .{ home, app_id }) catch null;
}

fn pluginStatePath(alloc: std.mem.Allocator) ?[]const u8 {
    const root = appDataRoot(alloc, projectAppId(alloc)) orelse return null;
    return std.fmt.allocPrint(alloc, "{s}/plugins/state.json", .{root}) catch null;
}

fn cmdStatus(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var json = false;
    for (args) |a| {
        if (eqlStr(u8, a, "--json")) json = true else {
            print("用法: zilt plugin status [--json]\n", .{});
            return 2;
        }
    }
    const io = toolIo();
    const path = pluginStatePath(alloc) orelse {
        print("zilt plugin status: 无法解析 appData 目录（缺 HOME/LOCALAPPDATA）\n", .{});
        return 1;
    };
    const text = Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(1 << 20)) catch |e| switch (e) {
        error.FileNotFound => {
            if (json) outJson("{\"plugins\":[]}\n");
            print("（无状态快照：{s}——应用运行过且装载插件后生成）\n", .{path});
            return 0;
        },
        else => {
            print("zilt plugin status: 读 {s} 失败：{s}\n", .{ path, @errorName(e) });
            return 1;
        },
    };
    if (json) {
        var buf: std.ArrayListUnmanaged(u8) = .empty;
        buf.appendSlice(alloc, text) catch return 1;
        if (text.len == 0 or text[text.len - 1] != '\n') buf.append(alloc, '\n') catch return 1;
        outJson(buf.items);
        return 0;
    }
    print("{s}\n", .{text});
    return 0;
}

fn cmdLogs(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var name: ?[]const u8 = null;
    var follow = false;
    var json = false;
    for (args) |a| {
        if (eqlStr(u8, a, "-f") or eqlStr(u8, a, "--follow")) {
            follow = true;
        } else if (eqlStr(u8, a, "--json")) {
            json = true;
        } else if (std.mem.startsWith(u8, a, "-")) {
            print("zilt plugin logs: 未知参数 '{s}'\n", .{a});
            return 2;
        } else if (name == null) name = a else {
            print("zilt plugin logs: 多余参数\n", .{});
            return 2;
        }
    }
    const n = name orelse {
        print("用法: zilt plugin logs <name> [-f] [--json]\n", .{});
        return 2;
    };
    const root = appDataRoot(alloc, projectAppId(alloc)) orelse {
        print("zilt plugin logs: 无法解析 appData 目录\n", .{});
        return 1;
    };
    const path = std.fmt.allocPrint(alloc, "{s}/plugins/{s}.log", .{ root, n }) catch return 1;
    const io = toolIo();
    var file = Io.Dir.cwd().openFile(io, path, .{}) catch {
        if (json) outJson("{\"lines\":[]}\n");
        print("（无日志：{s}）\n", .{path});
        return 0;
    };
    // 读全文（旋转上限 4 MiB × 3，单文件不会超过 4 MiB）
    var rbuf: [64 * 1024]u8 = undefined;
    var rd = file.reader(io, &rbuf);
    const text = rd.interface.allocRemaining(alloc, .limited(8 << 20)) catch "";
    if (json) {
        var lines: std.ArrayListUnmanaged([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\r\n"), '\n');
        while (it.next()) |l| {
            if (l.len == 0) continue;
            lines.append(alloc, std.mem.trimEnd(u8, l, "\r")) catch {};
        }
        const out = std.json.Stringify.valueAlloc(alloc, .{ .plugin = n, .path = path, .lines = lines.items }, .{}) catch return 1;
        var buf: std.ArrayListUnmanaged(u8) = .empty;
        buf.appendSlice(alloc, out) catch return 1;
        buf.append(alloc, '\n') catch return 1;
        outJson(buf.items);
        if (!follow) return 0;
    } else {
        print("{s}", .{text});
    }
    if (!follow) return 0;

    // -f：轮询追加（插件日志无 inotify 依赖；200ms 足够开发回路）
    var offset = text.len;
    print("-- following {s}（Ctrl+C 退出）--\n", .{path});
    while (true) {
        io.sleep(.fromMilliseconds(200), .awake) catch {};
        var f2 = Io.Dir.cwd().openFile(io, path, .{}) catch continue;
        defer f2.close(io);
        var b2: [64 * 1024]u8 = undefined;
        var r2 = f2.reader(io, &b2);
        const all = r2.interface.allocRemaining(alloc, .limited(8 << 20)) catch continue;
        if (all.len < offset) offset = 0; // 轮转/截断 → 重头读
        if (all.len > offset) {
            print("{s}", .{all[offset..]});
            offset = all.len;
        }
    }
}

// ---------------------------------------------------------------------------
// plugin dev / test（v0.7.8-c）
// ---------------------------------------------------------------------------

fn cmdDev(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var dir: ?[]const u8 = null;
    var call: ?[]const u8 = null;
    var watch = true;
    var json = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.startsWith(u8, a, "--call=")) {
            call = a["--call=".len..];
        } else if (eqlStr(u8, a, "--call")) {
            i += 1;
            if (i >= args.len) return 2;
            call = args[i];
        } else if (eqlStr(u8, a, "--no-watch")) {
            watch = false;
        } else if (eqlStr(u8, a, "--json")) {
            json = true;
        } else if (eqlStr(u8, a, "--help") or eqlStr(u8, a, "-h")) {
            print("用法: zilt plugin dev <dir> [--call name=json] [--no-watch] [--json]\n", .{});
            return 0;
        } else if (std.mem.startsWith(u8, a, "-")) {
            print("zilt plugin dev: 未知参数 '{s}'\n", .{a});
            return 2;
        } else if (dir == null) {
            dir = a;
        } else {
            print("zilt plugin dev: 多余参数\n", .{});
            return 2;
        }
    }
    const d = dir orelse {
        print("用法: zilt plugin dev <dir> [--call name=json] [--no-watch] [--json]\n", .{});
        return 2;
    };
    return plugin_dev.runDev(alloc, d, call, watch, json);
}

fn cmdTest(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var dir: ?[]const u8 = null;
    var json = false;
    for (args) |a| {
        if (eqlStr(u8, a, "--json")) {
            json = true;
        } else if (eqlStr(u8, a, "--help") or eqlStr(u8, a, "-h")) {
            print("用法: zilt plugin test <dir> [--json]（读 zilt-plugin.test.json；失败 exit 1）\n", .{});
            return 0;
        } else if (std.mem.startsWith(u8, a, "-")) {
            print("zilt plugin test: 未知参数 '{s}'\n", .{a});
            return 2;
        } else if (dir == null) {
            dir = a;
        } else {
            print("zilt plugin test: 多余参数\n", .{});
            return 2;
        }
    }
    const d = dir orelse {
        print("用法: zilt plugin test <dir> [--json]\n", .{});
        return 2;
    };
    return plugin_dev.runTest(alloc, d, json);
}

// ---------------------------------------------------------------------------
// 输出 / 文件写入助手
// ---------------------------------------------------------------------------

/// `--json` 走 stdout（与 stderr 的人读输出分离）。
fn outJson(text: []const u8) void {
    var threaded: Io.Threaded = .init(g_alloc, .{});
    const io = threaded.io();
    var buf: [8192]u8 = undefined;
    var w = Io.File.stdout().writer(io, &buf);
    w.interface.writeAll(text) catch {};
    w.interface.flush() catch {};
}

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

test "v0.7.7: checksumMatches 接受 sha256: 前缀与裸 hex（大小写不敏感）" {
    try testing.expect(checksumMatches("sha256:ABCD", "abcd"));
    try testing.expect(checksumMatches("abcd", "abcd"));
    try testing.expect(!checksumMatches("sha256:abce", "abcd"));
}

test "v0.7.7: extractZigString 取 app_id" {
    const src =
        \\pub const app_name = "Zilt";
        \\pub const version = "0.7.6";
        \\pub const app_id = "app.zilt.desktop";
    ;
    try testing.expectEqualStrings("app.zilt.desktop", extractZigString(src, "app_id").?);
    try testing.expectEqualStrings("0.7.6", extractZigString(src, "version").?);
    try testing.expect(extractZigString(src, "nope") == null);
}

test "v0.7.7: parseAddArgs 解析与拒绝" {
    const a1 = (try parseAddArgs(&.{ "github@0.1.0", "--yes" })).?;
    try testing.expectEqualStrings("github@0.1.0", a1.src);
    try testing.expect(a1.yes);
    const a2 = (try parseAddArgs(&.{ "owner/repo", "--dir=plugins", "--rev", "v1" })).?;
    try testing.expectEqualStrings("plugins", a2.dest_root);
    try testing.expectEqualStrings("v1", a2.rev.?);
    try testing.expect((try parseAddArgs(&.{})) == null);
    try testing.expect((try parseAddArgs(&.{"--weird"})) == null);
}
