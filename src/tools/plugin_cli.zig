//! v0.7.1 插件工具链（docs/ZILT.md §4.7）+ v0.7.7 分发/运维
//! （docs/ZILT.md §4.7）：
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
const semver_mod = @import("plugin_semver.zig");
const plugin_dev = @import("plugin_dev.zig");
const sdk_templates = @import("plugin_sdk_templates.zig");
const zip_unpack = @import("zip_unpack.zig");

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
    if (eqlStr(u8, sub, "publish")) return cmdPublish(g_alloc, args[1..]);
    if (eqlStr(u8, sub, "registry")) return cmdRegistry(g_alloc, args[1..]);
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
        \\                                可选 --with-settings（设置 schema + settings 工具）
        \\                                     --with-menu（app/tray 菜单贡献）
        \\                                布尔参数支持 --flag 与 --flag=true|false
        \\  plugin add <src|name[@ver]>   安装：registry 短名 / owner/repo / 本地路径 / git URL
        \\                                （写 plugins.lock.json；--dir / --rev / --yes）
        \\  plugin check <dir>            校验 manifest + entry 存在性 + 面打印（exit 0/1）
        \\  plugin publish <dir>          离线生成 registry v2（--out <file> / --registry <path>；
        \\                                可选 --sign-key <seed|file>、--sequence <n>）
        \\  plugin registry verify <loc>  验签 + v2 校验 + 防回滚（--pubkey / --prev / --require-signature）
        \\  plugin registry sign <file>   生成 .sig（--key <seed[,seed2]>，多种子输出多签信封）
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
        \\registry 来源: ZILT_PLUGIN_REGISTRIES（多源，; 或换行分隔，支持 loc|pubkey 钉公钥；高优先级在前）
        \\  回退 ZILT_PLUGIN_REGISTRY（单源）；验签公钥:
        \\  ZILT_PLUGIN_REGISTRY_PUBKEY（hex/base64，可用逗号/分号/空格配多把做轮换；配置后强制 .sig）
        \\  版本约束: name@^1.2.0 / name@>=1.0.0 <2.0.0 等 semver 范围（受 min_zilt 硬门槛约束）
        \\
    , .{});
}

// ---------------------------------------------------------------------------
// plugin new
// ---------------------------------------------------------------------------

fn cmdNew(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    var name: ?[]const u8 = null;
    var dir: ?[]const u8 = null;
    var with_settings = false;
    var with_menu = false;
    var kind: sdk_templates.Kind = .default;
    var kit_path: []const u8 = "packages/plugin-kit";
    var kit_path_explicit = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (eqlStr(u8, a, "--ts")) {
            if (kind == .zig) return usageErr("--ts and --zig are mutually exclusive");
            kind = .ts;
            continue;
        } else if (eqlStr(u8, a, "--zig")) {
            if (kind == .ts) return usageErr("--ts and --zig are mutually exclusive");
            kind = .zig;
            continue;
        } else if (std.mem.startsWith(u8, a, "--plugin-kit-path=")) {
            kit_path = a["--plugin-kit-path=".len..];
            kit_path_explicit = true;
            continue;
        } else if (eqlStr(u8, a, "--plugin-kit-path")) {
            i += 1;
            if (i >= args.len) return usageErr("--plugin-kit-path requires a value");
            kit_path = args[i];
            kit_path_explicit = true;
            continue;
        }
        if (eqlStr(u8, a, "--help") or eqlStr(u8, a, "-h")) {
            print("用法: zilt plugin new <name> [--ts|--zig] [--dir <目录>] [--plugin-kit-path <目录>] [--with-settings[=true|false]] [--with-menu[=true|false]]\n", .{});
            return 0;
        } else if (std.mem.startsWith(u8, a, "--dir=")) {
            dir = a["--dir=".len..];
        } else if (eqlStr(u8, a, "--dir")) {
            i += 1;
            if (i >= args.len) return usageErr("--dir 需要值（--dir <目录> 或 --dir=<目录>）");
            dir = args[i];
        } else if (std.mem.startsWith(u8, a, "--with-settings")) {
            with_settings = parseBoolFlag(a, "--with-settings") orelse return 2;
        } else if (std.mem.startsWith(u8, a, "--with-menu")) {
            with_menu = parseBoolFlag(a, "--with-menu") orelse return 2;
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

    if (kind == .ts or kind == .zig) {
        if (with_settings or with_menu) return usageErr("--ts/--zig templates already include a settings tool; --with-settings/--with-menu not supported");
        if (kind == .ts and kit_path_explicit) return usageErr("--plugin-kit-path is only valid with --zig");
        var kit_rel: []const u8 = kit_path;
        if (kind == .zig) {
            // Zig 0.17 build.zig.zon 的 .path 必须是相对 build root 的相对路径（拒绝绝对路径）
            const cwd_path = try std.process.currentPathAlloc(io, alloc);
            const abs_root = try std.fs.path.resolve(alloc, &.{ cwd_path, root });
            const abs_kit = try std.fs.path.resolve(alloc, &.{ cwd_path, kit_path });
            kit_rel = try std.fs.path.relativeAlloc(alloc, cwd_path, null, abs_root, abs_kit);
            if (std.fs.path.isAbsolute(kit_rel)) {
                return usageErr("--plugin-kit-path is on a different drive; pass a relative path or place the plugin on the same drive as plugin-kit");
            }
            // ZON 字符串里反斜杠会被当转义符，统一归一为正斜杠
            const mut_rel = try alloc.dupe(u8, kit_rel);
            for (mut_rel) |*ch| {
                if (ch.* == '\\') ch.* = '/';
            }
            kit_rel = mut_rel;
        }
        const sdk_files = if (kind == .ts)
            try sdk_templates.buildTsFiles(alloc, n)
        else
            try sdk_templates.buildZigFiles(alloc, n, kit_rel);
        try writeAll(io, root, sdk_files);
        if (kind == .ts) {
            print("plugin created: {s}/ (@zilt/plugin-sdk; entry bin/{s}.mjs)\n", .{ root, n });
            print("next steps:\n  1. cd {s} && npm install (or link @zilt/plugin-sdk locally)\n  2. zilt plugin check {s} / zilt plugin test {s}\n", .{ root, root, root });
        } else {
            print("plugin created: {s}/ (Zig plugin-kit SDK; run `zig build` to produce the entry binary)\n", .{root});
            print("next steps:\n  1. cd {s} && zig build && zig build test (check build.zig.zon .zilt_plugin_kit.path)\n  2. zilt plugin check {s} / zilt plugin test {s}\n", .{ root, root, root });
        }
        return 0;
    }

    const files = [_]FileSpec{
        .{ .path = "zilt-plugin.json", .data = try manifestTextOpts(alloc, n, with_settings, with_menu) },
        .{ .path = "bin/demo2.mjs", .data = try replaceName(alloc, nodeEntrySourceFor(with_settings), "<name>", n) },
        .{ .path = "bin/demo2-plugin.cmd", .data = "@echo off\r\nnode \"%~dp0demo2.mjs\" %*\r\n" },
        .{ .path = "bin/demo2-plugin", .data = shShim() },
        .{ .path = "README.md", .data = readmeText(n) },
    };
    try writeAll(io, root, &files);
    print("插件已生成: {s}/（Node MCP 插件；bin/demo2-plugin 双平台 shim exec node）\n", .{root});
    print("下一步:\n  1. 编辑 zilt-plugin.json 的 provides/permissions\n  2. 应用侧：Config.plugins 增 .{{ .path = \"{s}\" }}\n  3. zilt plugin check {s} 校验\n", .{ root, root });
    return 0;
}

/// `--flag` / `--flag=true|false`；非法值 → 打印原因并返回 null（调用方 exit 2）。
fn parseBoolFlag(arg: []const u8, flag: []const u8) ?bool {
    if (eqlStr(u8, arg, flag)) return true;
    if (arg.len > flag.len and arg[flag.len] == '=' and std.mem.startsWith(u8, arg, flag)) {
        const raw = arg[flag.len + 1 ..];
        if (eqlStr(u8, raw, "true") or eqlStr(u8, raw, "1")) return true;
        if (eqlStr(u8, raw, "false") or eqlStr(u8, raw, "0")) return false;
        print("zilt plugin new: {s} 只接受 true/false\n", .{flag});
        return null;
    }
    print("zilt plugin new: 未知参数 '{s}'\n", .{arg});
    return null;
}

fn usageErr(msg: []const u8) u8 {
    print("zilt plugin new: {s}\n", .{msg});
    return 2;
}

fn manifestText(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    return manifestTextOpts(alloc, name, false, false);
}

/// 生成 manifest：默认简单插件；--with-settings 增设置 schema 与 settings 命令；
/// --with-menu 增 app/tray 两个菜单贡献（均指向 hello）。
fn manifestTextOpts(alloc: std.mem.Allocator, name: []const u8, with_settings: bool, with_menu: bool) ![]u8 {
    const commands = if (with_settings) "\"hello\", \"settings\"" else "\"hello\"";
    const contributes = if (!with_settings and !with_menu)
        ""
    else
        try contributesText(alloc, with_settings, with_menu);
    defer if (contributes.len != 0) alloc.free(contributes);
    const suffix = if (contributes.len == 0) "" else ",\n  ";
    return std.fmt.allocPrint(alloc,
        \\{{
        \\  "name": "{s}",
        \\  "version": "0.1.0",
        \\  "description": "{s} — Zilt 插件（MCP stdio）",
        \\  "platforms": ["windows", "linux", "macos"],
        \\  "entry": {{"windows": "bin/demo2.mjs", "linux": "bin/demo2.mjs", "macos": "bin/demo2.mjs"}},
        \\  "provides": {{"commands": [{s}], "events": ["echoEvent"]}},
        \\  "subscribes": ["windowMoved"],
        \\  "permissions": {{}}{s}{s}
        \\}}
        \\
    , .{ name, name, commands, suffix, contributes });
}

fn contributesText(alloc: std.mem.Allocator, with_settings: bool, with_menu: bool) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.appendSlice(alloc, "\"contributes\": {");
    var needs_comma = false;
    if (with_settings) {
        try out.appendSlice(alloc,
            \\"settings": {
            \\      "type": "object",
            \\      "properties": {
            \\        "greeting": {"type": "string", "default": "hello"},
            \\        "count": {"type": "integer", "default": 1}
            \\      },
            \\      "required": ["greeting"]
            \\    }
        );
        needs_comma = true;
    }
    if (with_menu) {
        if (needs_comma) try out.appendSlice(alloc, ",\n    ");
        try out.appendSlice(alloc,
            \\"menus": [
            \\      {"location": "app", "id": "app-hello", "label": "Hello (app)", "command": "hello", "accel": "Ctrl+Alt+H"},
            \\      {"location": "tray", "id": "tray-hello", "label": "Hello (tray)", "command": "hello"}
            \\    ]
        );
    }
    try out.appendSlice(alloc, "}");
    return out.toOwnedSlice(alloc);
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

fn nodeEntrySourceFor(with_settings: bool) []const u8 {
    const entry = @import("plugin_node_entry.zig");
    return if (with_settings) entry.source_with_settings else entry.source;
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
    /// 可选覆盖目标平台 triple（如 `windows-x64`），缺省按当前 CLI 运行平台。
    target: ?[]const u8 = null,
    /// 允许覆盖已存在同名目录（走权限 diff 与可回滚替换）。
    force: bool = false,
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
        } else if (eqlStr(u8, a, "--force") or eqlStr(u8, a, "-f")) {
            o.force = true;
        } else if (std.mem.startsWith(u8, a, "--target=")) {
            o.target = a["--target=".len..];
        } else if (eqlStr(u8, a, "--target")) {
            i += 1;
            if (i >= args.len) return null;
            o.target = args[i];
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
    return addFromGit(alloc, o, git_url, o.rev, null, .{});
}

const ProvInfo = struct {
    registry: []const u8 = "",
    registry_sha256: []const u8 = "",
    registry_key: []const u8 = "",
    constraint: []const u8 = "",
};

const InstallResult = struct {
    dir: []const u8,
    name: []const u8,
    version: []const u8,
    rev: []const u8,
    tree_sha256: []const u8,
    manifest_sha256: []const u8,
    permissions: lock_mod.Perms,
    prov: ProvInfo = .{},
    target: []const u8 = "",
    archive_sha256: []const u8 = "",
};

fn addFromGit(
    alloc: std.mem.Allocator,
    o: AddOpts,
    git_url: []const u8,
    rev: ?[]const u8,
    expect_checksum: ?[]const u8,
    prov: ProvInfo,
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
        // 完整 sha 不能作 --branch（registry/publish 的 rev 就是 40 位 sha）→ 全量 clone 后 checkout
        if (r.len >= 40) {
            clone_argv.clearRetainingCapacity();
            clone_argv.appendSlice(alloc, &.{ "git", "-c", "core.autocrlf=false", "clone" }) catch return 1;
        } else {
            clone_argv.append(alloc, "--branch") catch return 1;
            clone_argv.append(alloc, r) catch return 1;
        }
    }
    clone_argv.append(alloc, git_url) catch return 1;
    clone_argv.append(alloc, tmp) catch return 1;

    spawnOrDie(clone_argv.items) catch return 1;
    if (rev) |r| {
        if (r.len >= 40) spawnOrDie(&.{ "git", "-c", "core.autocrlf=false", "-C", tmp, "checkout", r }) catch return 1;
    }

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
        .prov = prov,
    };
    writeLockEntry(alloc, result, git_url) catch |e| {
        print("zilt add: 写 plugins.lock.json 失败：{s}（插件已落位，可重新 verify 修复）\n", .{@errorName(e)});
    };
    printInstallSummary(o.json, result, git_url, "已安装");
    return 0;
}

fn addFromRegistry(alloc: std.mem.Allocator, o: AddOpts) !u8 {
    const q = registry_mod.parseQuery(o.src);
    const current_zilt = @import("zilt").version;
    const sources = loadMultiSources(alloc, true) catch |e| {
        print("zilt add: registry 不可用：{s}（设置 ZILT_PLUGIN_REGISTRIES 或 ZILT_PLUGIN_REGISTRY 为 URL 或本地路径）\n", .{@errorName(e)});
        return 1;
    };
    const hit = registry_mod.mergedFind(sources, q.name) orelse {
        print("zilt add: registry 里没有插件 '{s}'（用 plugin search 查）\n", .{q.name});
        return 1;
    };
    const src = sources[hit.source_index];
    const p = hit.plugin;
    const want_ver: ?[]const u8 = q.version orelse o.rev;
    const v_opt = p.pickConstraint(want_ver, current_zilt) catch {
        print("zilt add: 版本约束 '{s}' 非法\n", .{want_ver.?});
        return 1;
    };
    const v = v_opt orelse {
        // 区分 min_zilt 硬门槛拒绝与纯版本约束未命中（保留既有「需要 Zilt」提示）
        const any_v = p.pickConstraint(want_ver, "") catch null;
        if (any_v) |av| {
            if (av.min_zilt.len > 0) {
                print("zilt add: '{s}' v{s} 需要 Zilt >= {s}（当前 {s}）——拒绝安装\n", .{
                    p.name, av.version, av.min_zilt, current_zilt,
                });
                return 1;
            }
        }
        print("zilt add: '{s}' 没有满足版本约束 '{s}' 的版本\n", .{ q.name, want_ver orelse "latest" });
        return 1;
    };
    const repo = registry_mod.resolveRepo(alloc, src.reg, p.repo) catch |e| {
        print("zilt add: 解析 repo '{s}' 失败：{s}\n", .{ p.repo, @errorName(e) });
        return 1;
    };
    if (src.reg.version >= 2 and v.checksum.len == 0) {
        print("zilt add: registry v2 条目缺 checksum——拒绝安装\n", .{});
        return 1;
    }
    print("来源 registry: {s}\n", .{src.loc});
    print("registry: {s} v{s}（repo {s}，rev {s}）\n", .{ p.name, v.version, repo, if (v.rev.len > 0) v.rev else "-" });
    print("权限: fs={d} http={d}\n", .{ v.permissions.fs.len, v.permissions.http.len });
    for (v.permissions.fs) |s| print("  fs   {s}\n", .{s});
    for (v.permissions.http) |s| print("  http {s}\n", .{s});
    if (v.min_zilt.len > 0) print("min_zilt: {s}（当前 {s}）\n", .{ v.min_zilt, current_zilt });
    if (v.sandbox.len > 0) print("sandbox: {s}\n", .{v.sandbox});
    if (!o.yes) {
        // 无交互式确认通道（CLI 可能跑在 CI）：权限非空且未 --yes → 要求显式确认
        if (v.permissions.fs.len > 0 or v.permissions.http.len > 0) {
            print("zilt add: 安装需要确认权限——加 --yes 跳过（CI: --yes 或 ZILT_PLUGIN_PERMISSIONS=allow）\n", .{});
            if (!allowPermissionsByEnv()) return 1;
        }
    }

    if (v.targets.len > 0) {
        const triple = o.target orelse registry_mod.currentTargetTriple();
        if (registry_mod.selectTarget(v.targets, triple)) |art| {
            const art_url = registry_mod.resolveRepo(alloc, src.reg, art.url) catch art.url;
            const r = installFromTargetArchive(alloc, p.name, v, art, art_url, o.dest_root, true, o.force, null, .{
                .registry = src.loc,
                .registry_sha256 = src.index_sha256,
                .registry_key = src.key_fingerprint,
                .constraint = want_ver orelse "",
            }) catch |e| {
                print("zilt add: 预编译包安装失败（{s}）\n", .{@errorName(e)});
                return 1;
            };
            print("预编译目标: {s}（包 sha256 已验证）\n", .{art.target});
            printInstallSummary(o.json, r, art_url, "已安装");
            return 0;
        } else {
            print("提示：版本 {s} 无匹配 {s} 的预编译包，回退源码仓库安装\n", .{ v.version, triple });
        }
    }
    return addFromGit(alloc, o, repo, if (v.rev.len > 0) v.rev else null, if (v.checksum.len > 0) v.checksum else null, .{
        .registry = src.loc,
        .registry_sha256 = src.index_sha256,
        .registry_key = src.key_fingerprint,
        .constraint = want_ver orelse "",
    });
}

fn fetchArchiveBytes(alloc: std.mem.Allocator, loc: []const u8) ![]u8 {
    const io = toolIo();
    if (!isHttpUrl(loc)) {
        return Io.Dir.cwd().readFileAlloc(io, loc, alloc, .limited(zip_unpack.max_zip_bytes)) catch return error.ArchiveFetchFailed;
    }
    var client: std.http.Client = .{ .allocator = alloc, .io = io };
    defer client.deinit();
    var body: std.Io.Writer.Allocating = .init(alloc);
    errdefer body.deinit();
    const res = client.fetch(.{
        .location = .{ .url = loc },
        .response_writer = &body.writer,
        .method = .GET,
    }) catch return error.ArchiveFetchFailed;
    if (@intFromEnum(res.status) < 200 or @intFromEnum(res.status) >= 300) return error.ArchiveFetchFailed;
    const out = try body.toOwnedSlice();
    if (out.len > zip_unpack.max_zip_bytes) {
        alloc.free(out);
        return error.ArchiveTooLarge;
    }
    return out;
}

fn freeZipEntries(alloc: std.mem.Allocator, entries: []const zip_unpack.Entry) void {
    for (entries) |e| {
        alloc.free(e.path);
        if (!e.is_dir) alloc.free(e.data);
    }
    alloc.free(entries);
}

fn sha256PrefixedHex(alloc: std.mem.Allocator, bytes: []const u8) ![]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return std.fmt.allocPrint(alloc, "sha256:{x}", .{d});
}

fn confirmPermDiff(alloc: std.mem.Allocator, name: []const u8, old_p: lock_mod.Perms, new_p: lock_mod.Perms, yes: bool) bool {
    const d = lock_mod.permDiff(alloc, old_p, new_p);
    if (!d.any()) return true;
    print("{s}: 权限变化\n", .{name});
    for (d.fs_added) |s| print("  + fs   {s}\n", .{s});
    for (d.fs_removed) |s| print("  - fs   {s}\n", .{s});
    for (d.http_added) |s| print("  + http {s}\n", .{s});
    for (d.http_removed) |s| print("  - http {s}\n", .{s});
    if (!yes and !allowPermissionsByEnv()) {
        print("{s}: 权限变化需要确认——加 --yes 重新执行（未改动磁盘）\n", .{name});
        return false;
    }
    return true;
}

/// 可回滚目录替换：旧目录 → `<dest>.zilt-old`；新目录 tmp → `<dest>`；失败回滚旧目录。
fn replaceDirRollback(io: Io, tmp: []const u8, dest: []const u8) !void {
    if (std.fs.path.dirname(dest)) |parent| Io.Dir.cwd().createDirPath(io, parent) catch {};
    const old = try std.fmt.allocPrint(std.heap.page_allocator, "{s}.zilt-old", .{dest});
    Io.Dir.cwd().deleteTree(io, old) catch {};
    var had_old = false;
    if (Io.Dir.cwd().access(io, dest, .{})) |_| {
        Io.Dir.cwd().rename(dest, Io.Dir.cwd(), old, io) catch return error.MoveFailed;
        had_old = true;
    } else |_| {}
    Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), dest, io) catch {
        if (had_old) Io.Dir.cwd().rename(old, Io.Dir.cwd(), dest, io) catch {};
        return error.MoveFailed;
    };
    Io.Dir.cwd().deleteTree(io, old) catch {};
}

/// 预编译 targets 包安装 / 更新统一执行器：双哈希/包 sha256 校验 → 安全解压 → manifest/权限校验 → 可回滚落盘 → lock。
fn installFromTargetArchive(
    alloc: std.mem.Allocator,
    plugin_name: []const u8,
    v: registry_mod.Version,
    art: registry_mod.TargetArtifact,
    archive_url: []const u8,
    dest_root: []const u8,
    yes: bool,
    force: bool,
    old_lock: ?lock_mod.Plugin,
    prov: ProvInfo,
) !InstallResult {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    const io = toolIo();

    Io.Dir.cwd().createDirPath(io, dest_root) catch return error.DestCreateFailed;
    const tmp = try std.fmt.allocPrint(a, "{s}/.zilt-zip-tmp-{s}", .{ dest_root, plugin_name });
    Io.Dir.cwd().deleteTree(io, tmp) catch {};
    defer Io.Dir.cwd().deleteTree(io, tmp) catch {};

    // 1. 下载/读取 zip 字节并校验 sha256（不通过绝不解压）
    const zip_bytes = try fetchArchiveBytes(alloc, archive_url);
    defer alloc.free(zip_bytes);
    var digest_raw: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(zip_bytes, &digest_raw, .{});
    const zip_hex = try std.fmt.allocPrint(a, "{x}", .{digest_raw}); // 裸 hex（与 checksumMatches 约定一致）
    if (!checksumMatches(art.sha256, zip_hex)) {
        print("zilt: 预编译包 sha256 不匹配（index {s} ≠ 实际 sha256:{s}）——拒绝安装\n", .{ art.sha256, zip_hex });
        return error.ChecksumMismatch;
    }

    // 2. 安全解包（防 Zip Slip / 符号链接 / 炸弹 / CRC 篡改）
    const entries = zip_unpack.parseZipEntries(a, zip_bytes) catch |e| {
        print("zilt: 预编译包 zip 安全校验失败（{s}）——拒绝安装\n", .{@errorName(e)});
        return e;
    };
    try zip_unpack.writeEntriesToDir(io, a, entries, tmp);

    // 3. 解压目录 manifest 合法性与身份一致检查
    const m = readManifest(a, tmp) catch {
        print("zilt: 预编译包根目录缺少合法 zilt-plugin.json——拒绝安装\n", .{});
        return error.ManifestInvalid;
    };
    if (!std.mem.eql(u8, m.name, plugin_name)) {
        print("zilt: 预编译包插件名 {s} 与索引 {s} 不一致——拒绝安装\n", .{ m.name, plugin_name });
        return error.NameChanged;
    }

    const tree_tmp = lock_mod.treeHashPath(io, a, tmp) catch return error.HashFailed;
    if (art.tree_sha256) |want_tree| {
        if (!checksumMatches(want_tree, tree_tmp)) {
            print("zilt: 预编译包 tree_sha256 不匹配——拒绝安装\n", .{});
            return error.ChecksumMismatch;
        }
    }

    // 确保当前平台入口可执行（Linux/macOS 恢复 +x）
    const cur_plat: plugin_manifest.Platforms = switch (@import("builtin").os.tag) {
        .windows => .windows,
        .macos => .macos,
        else => .linux,
    };
    if (m.entry.forPlatform(cur_plat)) |erel| {
        const epath = try std.fmt.allocPrint(a, "{s}/{s}", .{ tmp, erel });
        zip_unpack.ensureExecutable(io, a, epath);
    }

    // 4. 目标路径与权限 diff / 覆盖策略
    const dest = if (old_lock) |lk| lk.dir else try std.fmt.allocPrint(a, "{s}/{s}", .{ dest_root, m.name });
    const new_perms = lock_mod.Perms{ .fs = m.fs_scopes, .http = m.http_scopes };
    if (old_lock) |lk| {
        if (!confirmPermDiff(alloc, plugin_name, lk.permissions, new_perms, yes)) return error.PermissionChanged;
        try replaceDirRollback(io, tmp, dest);
    } else {
        if (Io.Dir.cwd().access(io, dest, .{})) |_| {
            if (!force) {
                print("zilt add: '{s}' 已存在（先删除或加 --force；升级用 plugin update）\n", .{dest});
                return error.AlreadyInstalled;
            }
            if (!confirmPermDiff(alloc, plugin_name, .{}, new_perms, yes)) return error.PermissionChanged;
            try replaceDirRollback(io, tmp, dest);
        } else |_| {
            try replaceDirRollback(io, tmp, dest);
        }
    }

    const tree_final = lock_mod.treeHashPath(io, a, dest) catch tree_tmp;
    // 返回给调用方的所有字段均深拷贝到外层 alloc（避免局部 arena deinit 后悬空）
    const result: InstallResult = .{
        .dir = try alloc.dupe(u8, dest),
        .name = try alloc.dupe(u8, m.name),
        .version = try alloc.dupe(u8, m.version),
        .rev = try alloc.dupe(u8, if (v.rev.len > 0) v.rev else art.target),
        .tree_sha256 = try alloc.dupe(u8, tree_final),
        .manifest_sha256 = lock_mod.manifestHashPath(io, alloc, dest) catch "",
        .permissions = .{
            .fs = try dupStrListOwned(alloc, m.fs_scopes),
            .http = try dupStrListOwned(alloc, m.http_scopes),
        },
        .prov = prov,
        .target = try alloc.dupe(u8, art.target),
        .archive_sha256 = try alloc.dupe(u8, art.sha256),
    };
    writeLockEntry(alloc, result, archive_url) catch |e| {
        print("zilt: 写 plugins.lock.json 失败（{s}）\n", .{@errorName(e)});
        return e;
    };
    return result;
}

fn dupStrListOwned(alloc: std.mem.Allocator, items: []const []const u8) ![]const []const u8 {
    const out = try alloc.alloc([]const u8, items.len);
    for (items, 0..) |it, i| out[i] = try alloc.dupe(u8, it);
    return out;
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
        .version = r.version,
        .registry = r.prov.registry,
        .registry_sha256 = r.prov.registry_sha256,
        .registry_key = r.prov.registry_key,
        .constraint = r.prov.constraint,
        .target = r.target,
        .archive_sha256 = r.archive_sha256,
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
// plugin publish（v0.8.3：离线生成 v2 registry 条目）
// ---------------------------------------------------------------------------

const PublishOpts = struct {
    dir: []const u8 = "",
    out: ?[]const u8 = null,
    registry: ?[]const u8 = null,
    sign_key: ?[]const u8 = null,
    sequence: ?u64 = null,
    target_specs: []const []const u8 = &.{},
    target_url_prefix: []const u8 = "",
};

fn writeTextAtomic(io: Io, alloc: std.mem.Allocator, path: []const u8, text: []const u8) !void {
    const tmp = try std.fmt.allocPrint(alloc, "{s}.tmp", .{path});
    Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = text }) catch |e| return e;
    Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), path, io) catch |e| {
        Io.Dir.cwd().deleteFile(io, tmp) catch {};
        return e;
    };
}

fn parsePublishArgs(args: []const []const u8) ?PublishOpts {
    var o = PublishOpts{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.startsWith(u8, a, "--out=")) {
            o.out = a["--out=".len..];
        } else if (eqlStr(u8, a, "--out")) {
            i += 1;
            if (i >= args.len) return null;
            o.out = args[i];
        } else if (std.mem.startsWith(u8, a, "--registry=")) {
            o.registry = a["--registry=".len..];
        } else if (eqlStr(u8, a, "--registry")) {
            i += 1;
            if (i >= args.len) return null;
            o.registry = args[i];
        } else if (std.mem.startsWith(u8, a, "--sign-key=")) {
            o.sign_key = a["--sign-key=".len..];
        } else if (eqlStr(u8, a, "--sign-key")) {
            i += 1;
            if (i >= args.len) return null;
            o.sign_key = args[i];
        } else if (std.mem.startsWith(u8, a, "--sequence=")) {
            o.sequence = std.fmt.parseInt(u64, a["--sequence=".len..], 10) catch return null;
        } else if (eqlStr(u8, a, "--sequence")) {
            i += 1;
            if (i >= args.len) return null;
            o.sequence = std.fmt.parseInt(u64, args[i], 10) catch return null;
        } else if (std.mem.startsWith(u8, a, "--target=")) {
            const list = std.heap.page_allocator.alloc([]const u8, o.target_specs.len + 1) catch return null;
            @memcpy(list[0..o.target_specs.len], o.target_specs);
            list[o.target_specs.len] = a["--target=".len..];
            o.target_specs = list;
        } else if (eqlStr(u8, a, "--target")) {
            i += 1;
            if (i >= args.len) return null;
            const list = std.heap.page_allocator.alloc([]const u8, o.target_specs.len + 1) catch return null;
            @memcpy(list[0..o.target_specs.len], o.target_specs);
            list[o.target_specs.len] = args[i];
            o.target_specs = list;
        } else if (std.mem.startsWith(u8, a, "--target-url-prefix=")) {
            o.target_url_prefix = a["--target-url-prefix=".len..];
        } else if (eqlStr(u8, a, "--target-url-prefix")) {
            i += 1;
            if (i >= args.len) return null;
            o.target_url_prefix = args[i];
        } else if (a.len > 0 and a[0] == '-') {
            return null;
        } else if (o.dir.len == 0) {
            o.dir = a;
        } else {
            return null;
        }
    }
    if (o.dir.len == 0) return null;
    return o;
}

/// publish 的权威树哈希：git 仓库优先哈希 HEAD 的干净检出（与 `plugin add` 的
/// clone 字节一致，规避 Windows autocrlf 造成的工作树 CRLF 差异）；非 git 目录
/// 回退为直接哈希工作树。
fn canonicalTreeHash(alloc: std.mem.Allocator, io: Io, dir: []const u8, tag: []const u8) ![]u8 {
    const head_out = captureCmd(alloc, &.{ "git", "-C", dir, "rev-parse", "HEAD" });
    if (head_out) |out| {
        const head = std.mem.trim(u8, out, " \t\r\n");
        if (head.len > 0) {
            const tmp_root = getEnv(alloc, "TEMP") orelse getEnv(alloc, "TMPDIR") orelse ".";
            const tmp = try std.fmt.allocPrint(alloc, "{s}/zilt-publish-{s}-{s}", .{
                tmp_root, tag, head[0..@min(head.len, 12)],
            });
            defer Io.Dir.cwd().deleteTree(io, tmp) catch {};
            Io.Dir.cwd().deleteTree(io, tmp) catch {};
            spawnOrDie(&.{ "git", "-c", "core.autocrlf=false", "clone", "--no-hardlinks", dir, tmp }) catch return error.GitFailed;
            spawnOrDie(&.{ "git", "-c", "core.autocrlf=false", "-C", tmp, "checkout", "--detach", head }) catch return error.GitFailed;
            const git_dir = try std.fmt.allocPrint(alloc, "{s}/.git", .{tmp});
            Io.Dir.cwd().deleteTree(io, git_dir) catch {};
            return lock_mod.treeHashPath(io, alloc, tmp) catch return error.GitFailed;
        }
    }
    return lock_mod.treeHashPath(io, alloc, dir) catch return error.GitFailed;
}

/// 解析签名种子文本：支持直接给 64 hex（或 base64），也支持给存有种子文本的文件路径。
fn resolveSignKeyText(alloc: std.mem.Allocator, raw_in: []const u8) ?[]const u8 {
    const raw = std.mem.trim(u8, raw_in, " \t\r\n");
    if (raw.len == 0) return null;
    if (raw.len != 64 and std.mem.indexOfAny(u8, raw, "/\\.") != null) {
        if (Io.Dir.cwd().readFileAlloc(toolIo(), raw, alloc, .limited(65536))) |content| {
            const t = std.mem.trim(u8, content, " \t\r\n");
            if (t.len > 0) return t;
        } else |_| {}
    }
    return raw;
}

/// 预先计算签名文本（含尾换行）。审计整改：在写 registry 之前先生成签名，
/// 密钥非法/种子无效时 fail-fast，不会留下「新索引 + 旧签名」的半写状态。
fn computeSigText(alloc: std.mem.Allocator, rendered: []const u8, key_raw: []const u8) ![]u8 {
    const key_text = resolveSignKeyText(alloc, key_raw) orelse return error.PubkeyInvalid;
    const sig_body = try registry_mod.signRegistryMulti(alloc, rendered, key_text);
    defer alloc.free(sig_body);
    return std.fmt.allocPrint(alloc, "{s}\n", .{sig_body});
}

fn warnStaleSig(alloc: std.mem.Allocator, registry_path: []const u8) void {
    const sig_path = std.fmt.allocPrint(alloc, "{s}.sig", .{registry_path}) catch return;
    defer alloc.free(sig_path);
    if (Io.Dir.cwd().access(toolIo(), sig_path, .{})) |_| {
        print("警告：本次未签名，但存在旧签名 {s}（已与新索引字节不匹配）——请用 registry sign 补签或删除\n", .{sig_path});
    } else |_| {}
}

/// 写入 registry（原子替换）并按需写 `<registry>.sig`。
/// 审计整改（AUD-R7-05 补强）：签名内容在写 registry 之前已由调用方算好；
/// 若 `.sig` 阶段写失败，显式提示「registry 已更新、签名仍是旧的」以便补签，而非静默返回。
fn writeRegistryAndSig(
    io: Io,
    a: std.mem.Allocator,
    path: []const u8,
    rendered: []const u8,
    sig_text: ?[]const u8,
) !void {
    if (std.fs.path.dirname(path)) |d| Io.Dir.cwd().createDirPath(io, d) catch {};
    writeTextAtomic(io, a, path, rendered) catch |e| {
        print("zilt plugin publish: 写 {s} 失败：{s}\n", .{ path, @errorName(e) });
        return error.RegistryWriteFailed;
    };
    if (sig_text) |t| {
        const sig_path = try std.fmt.allocPrint(a, "{s}.sig", .{path});
        writeTextAtomic(io, a, sig_path, t) catch |e| {
            print("zilt plugin publish: registry 已写入 {s}，但签名 {s} 写入失败：{s}——请用 `zilt plugin registry sign` 补签\n", .{ path, sig_path, @errorName(e) });
            return error.SignatureWriteFailed;
        };
    }
}

fn buildPublishTargets(a: std.mem.Allocator, o: PublishOpts) ![]const registry_mod.TargetArtifact {
    if (o.target_specs.len == 0) return &.{};
    const out = try a.alloc(registry_mod.TargetArtifact, o.target_specs.len);
    for (o.target_specs, 0..) |spec, i| {
        const eq = std.mem.indexOfScalar(u8, spec, '=') orelse return error.InvalidTargetSpec;
        const name = spec[0..eq];
        const zip_loc = spec[eq + 1 ..];
        if (!registry_mod.validTargetName(name)) return error.InvalidTargetName;
        for (out[0..i]) |prev| {
            if (std.mem.eql(u8, prev.target, name)) return error.DuplicateTarget;
        }
        const io = toolIo();
        const zip_bytes = Io.Dir.cwd().readFileAlloc(io, zip_loc, a, .limited(zip_unpack.max_zip_bytes)) catch return error.ZipNotFound;
        const sha_hex = try sha256PrefixedHex(a, zip_bytes);
        // 提前校验 zip 可安全解压且根目录包含 zilt-plugin.json
        const entries = zip_unpack.parseZipEntries(a, zip_bytes) catch return error.InvalidZipPackage;
        var has_manifest = false;
        for (entries) |e| {
            if (!e.is_dir and std.mem.eql(u8, e.path, "zilt-plugin.json")) has_manifest = true;
        }
        if (!has_manifest) return error.ZipMissingManifest;

        const fname = std.fs.path.basename(zip_loc);
        const url: []const u8 = if (o.target_url_prefix.len > 0) blk: {
            const prefix = std.mem.trimEnd(u8, o.target_url_prefix, "/");
            break :blk try std.fmt.allocPrint(a, "{s}/{s}", .{ prefix, fname });
        } else try a.dupe(u8, fname);

        out[i] = .{ .target = name, .url = url, .sha256 = sha_hex };
    }
    return out;
}

fn cmdPublish(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    if (args.len == 0 or eqlStr(u8, args[0], "--help") or eqlStr(u8, args[0], "-h")) {
        print(
            \\用法: zilt plugin publish <dir> [--out <file>] [--registry <path>] [--sign-key <seed|file>] [--sequence <n>]
            \\  离线生成 registry v2 条目；不修改插件目录、不联网、不推送。
            \\  --out      写单插件 registry 到文件（原子写）
            \\  --registry 合并进本地 registry（版本严格递增；旧版本不可删除/篡改；自动递增非零 sequence）
            \\  --sign-key 写入后同时生成 <registry>.sig（可用 ZILT_REGISTRY_SIGN_KEY / ZILT_SIGN_KEY 替代；
            \\             逗号分隔多个种子生成多签信封，便于公钥轮换）
            \\  --sequence 显式指定单调序号（必须 > 既有非零 sequence）
            \\  --target   追加预编译平台包条目，格式 `<os-arch>=<本地 zip>`（可多次），离线计算 zip sha256
            \\  --target-url-prefix 可选下载 URL 前缀（未指定时 url 为 zip 文件名相对路径）
            \\  无输出参数  → 单插件 v2 registry JSON 打印到 stdout
            \\
        , .{});
        return if (args.len == 0) 2 else 0;
    }
    const o = parsePublishArgs(args) orelse {
        print("zilt plugin publish: 参数非法（publish <dir> [--out f] [--registry p] [--sign-key k] [--sequence n]）\n", .{});
        return 2;
    };
    const io = toolIo();
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();

    const m = readManifest(a, o.dir) catch {
        print("zilt plugin publish: manifest 缺失或非法（{s}/zilt-plugin.json）\n", .{o.dir});
        return 1;
    };
    const cur: plugin_manifest.Platforms = switch (@import("builtin").os.tag) {
        .windows => .windows,
        .macos => .macos,
        else => .linux,
    };
    const entry_rel = m.entry.forPlatform(cur) orelse {
        print("zilt plugin publish: manifest 未声明当前平台 {s} 的 entry\n", .{@tagName(cur)});
        return 1;
    };
    const entry_path = std.fmt.allocPrint(a, "{s}/{s}", .{ o.dir, entry_rel }) catch return 1;
    if (Io.Dir.cwd().access(io, entry_path, .{})) |_| {} else |_| {
        print("zilt plugin publish: entry 缺失（{s}）: {s}\n", .{ @tagName(cur), entry_rel });
        return 1;
    }
    if (m.contributes.settings_schema) |schema| {
        @import("zilt").plugin_settings.validateSchema(a, schema) catch |e| {
            print("zilt plugin publish: settings schema 非法：{s}\n", .{@errorName(e)});
            return 1;
        };
    }

    // 既有 registry（--registry 时）：版本递增检查 + 继承 repo/categories
    var existing: ?registry_mod.Registry = null;
    if (o.registry) |path| {
        const text = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20)) catch |e| switch (e) {
            error.FileNotFound => null,
            else => {
                print("zilt plugin publish: 读取 registry 失败：{s}\n", .{@errorName(e)});
                return 1;
            },
        };
        if (text) |bytes| {
            var reg = registry_mod.parse(a, bytes) catch |e| {
                print("zilt plugin publish: registry 解析失败：{s}\n", .{@errorName(e)});
                return 1;
            };
            reg.base_dir = path;
            existing = reg;
        }
    }

    const old_plugin: ?registry_mod.Plugin = if (existing) |reg| reg.find(m.name) else null;
    if (old_plugin) |p| {
        if (p.pick(null)) |highest| {
            if (registry_mod.cmpSemver(m.version, highest.version) != .gt) {
                print("zilt plugin publish: 版本未提升（现有最高 {s}，新版本 {s}）——拒绝\n", .{ highest.version, m.version });
                return 1;
            }
        }
    }

    const repo = blk: {
        if (old_plugin) |p| {
            if (p.repo.len > 0) break :blk p.repo;
        }
        const out = captureCmd(a, &.{ "git", "-C", o.dir, "remote", "get-url", "origin" }) orelse
            break :blk "";
        break :blk std.mem.trim(u8, out, " \t\r\n");
    };
    if (repo.len == 0) {
        print("zilt plugin publish: 无法确定 repo（registry 无既有条目且 git origin 缺失）\n", .{});
        return 1;
    }

    const rev = blk: {
        const out = captureCmd(a, &.{ "git", "-C", o.dir, "rev-parse", "HEAD" }) orelse break :blk "";
        break :blk std.mem.trim(u8, out, " \t\r\n");
    };
    const tree = canonicalTreeHash(a, io, o.dir, m.name) catch |e| {
        print("zilt plugin publish: 树哈希失败：{s}\n", .{@errorName(e)});
        return 1;
    };
    const checksum = std.fmt.allocPrint(a, "sha256:{s}", .{tree}) catch return 1;
    const pub_targets = buildPublishTargets(a, o) catch |e| {
        print("zilt plugin publish: --target 参数或 zip 包无效（{s}）——请检查 `<os-arch>=<本地 zip>` 格式及包根 zilt-plugin.json\n", .{@errorName(e)});
        return 1;
    };
    const new_version = registry_mod.Version{
        .version = m.version,
        .rev = rev,
        .checksum = checksum,
        .permissions = .{ .fs = m.fs_scopes, .http = m.http_scopes },
        .min_zilt = @import("zilt").version,
        .sandbox = @tagName(m.sandbox),
        .description = m.description,
        .targets = pub_targets,
    };

    var plugins: std.ArrayListUnmanaged(registry_mod.Plugin) = .empty;
    var replaced = false;
    if (existing) |reg| {
        for (reg.plugins) |p| {
            if (std.mem.eql(u8, p.name, m.name)) {
                var versions: std.ArrayListUnmanaged(registry_mod.Version) = .empty;
                versions.appendSlice(a, p.versions) catch return 1;
                versions.append(a, new_version) catch return 1;
                plugins.append(a, .{
                    .name = p.name,
                    .description = m.description,
                    .repo = repo,
                    .categories = p.categories,
                    .versions = versions.items,
                }) catch return 1;
                replaced = true;
            } else {
                plugins.append(a, p) catch return 1;
            }
        }
    }
    if (!replaced) {
        const one = a.alloc(registry_mod.Version, 1) catch return 1;
        one[0] = new_version;
        plugins.append(a, .{
            .name = m.name,
            .description = m.description,
            .repo = repo,
            .categories = &.{},
            .versions = one,
        }) catch return 1;
    }

    var seq: u64 = if (existing) |reg| reg.sequence else 0;
    if (o.sequence) |want_seq| {
        if (want_seq == 0 or (seq > 0 and want_seq <= seq)) {
            print("zilt plugin publish: sequence 必须为正且严格大于既有序号（当前 {d}，新 {d}）——拒绝\n", .{ seq, want_seq });
            return 1;
        }
        seq = want_seq;
    } else if (seq > 0) {
        seq += 1;
    }

    const doc = registry_mod.Registry{
        .version = 2,
        .updated_at = if (existing) |reg| reg.updated_at else "",
        .sequence = seq,
        .plugins = plugins.items,
    };
    if (existing) |prev| {
        registry_mod.verifyTransition(prev, doc) catch |e| {
            print("zilt plugin publish: 防回滚/历史不可变校验失败：{s}——拒绝写入\n", .{@errorName(e)});
            return 1;
        };
    }
    const rendered = registry_mod.render(a, doc) catch |e| {
        print("zilt plugin publish: 渲染 registry 失败：{s}\n", .{@errorName(e)});
        return 1;
    };

    const sign_key_raw: ?[]const u8 = if (o.sign_key) |sk| sk else blk: {
        if (getEnv(alloc, registry_mod.sign_key_env)) |v| {
            if (v.len > 0) break :blk v;
        }
        if (getEnv(alloc, "ZILT_SIGN_KEY")) |v| {
            if (v.len > 0) break :blk v;
        }
        break :blk null;
    };

    // 签名先算后写：密钥/种子错误时在写 registry 之前失败（不留半写状态）。
    // stdout 模式不落盘 .sig，无需计算签名（避免无用计算，也保持旧版仅提示不报错的行为）。
    const has_output = o.out != null or o.registry != null;
    var sig_text: ?[]u8 = null;
    if (has_output) {
        if (sign_key_raw) |sk| {
            sig_text = computeSigText(a, rendered, sk) catch |e| {
                print("zilt plugin publish: 签名生成失败：{s}（未写入 registry）\n", .{@errorName(e)});
                return 1;
            };
        }
    }

    if (o.out) |path| {
        writeRegistryAndSig(io, a, path, rendered, sig_text) catch return 1;
        print("registry 已写入: {s}（{s} v{s}）\n", .{ path, m.name, m.version });
        if (sig_text != null) print("签名已写入: {s}.sig\n", .{path}) else warnStaleSig(alloc, path);
        return 0;
    }
    if (o.registry) |path| {
        writeRegistryAndSig(io, a, path, rendered, sig_text) catch return 1;
        print("registry 已更新: {s}（{s} v{s}）\n", .{ path, m.name, m.version });
        if (sig_text != null) print("签名已写入: {s}.sig\n", .{path}) else warnStaleSig(alloc, path);
        return 0;
    }
    if (sign_key_raw != null) {
        print("提示：stdout 模式不落盘 .sig；请用 --out 或 --registry 指定索引文件\n", .{});
    }
    outJson(rendered);
    return 0;
}

// ---------------------------------------------------------------------------
// plugin registry verify / sign（v0.13.0：CI 索引验签与防回滚门禁）
// ---------------------------------------------------------------------------

fn registryFail(json: bool, code: []const u8, msg: []const u8) u8 {
    if (json) {
        const out = std.json.Stringify.valueAlloc(g_alloc, .{ .ok = false, .err = code, .msg = msg }, .{}) catch return 1;
        outJson(out);
    } else {
        print("zilt plugin registry: 失败（{s}）：{s}\n", .{ code, msg });
    }
    return 1;
}

fn cmdRegistry(alloc: std.mem.Allocator, args: []const []u8) !u8 {
    if (args.len == 0 or eqlStr(u8, args[0], "--help") or eqlStr(u8, args[0], "-h")) {
        print(
            \\用法: zilt plugin registry <verify|sign> ...
            \\  verify <loc> [--pubkey <keys>] [--sig <file>] [--prev <old-loc>] [--require-signature] [--json]
            \\    验签（支持多公钥 keyring / 多签信封 .sig）+ v1/v2 解析校验 + 相对 --prev 的防回滚检查。
            \\    --pubkey 缺省取 ZILT_PLUGIN_REGISTRY_PUBKEY；--require-signature 要求必须配置了公钥。
            \\  sign <file> [--key <seed[,seed2]>] [--out <sig-file>]
            \\    对索引原始字节做 ed25519 签名写 .sig（--key 或 ZILT_REGISTRY_SIGN_KEY / ZILT_SIGN_KEY）。
            \\
        , .{});
        return if (args.len == 0) 2 else 0;
    }
    const sub = args[0];
    const rest = args[1..];
    if (eqlStr(u8, sub, "sign")) {
        var file: ?[]const u8 = null;
        var key_arg: ?[]const u8 = null;
        var out: ?[]const u8 = null;
        var i: usize = 0;
        while (i < rest.len) : (i += 1) {
            const a = rest[i];
            if (std.mem.startsWith(u8, a, "--key=")) {
                key_arg = a["--key=".len..];
            } else if (eqlStr(u8, a, "--key")) {
                i += 1;
                if (i >= rest.len) return 2;
                key_arg = rest[i];
            } else if (std.mem.startsWith(u8, a, "--out=")) {
                out = a["--out=".len..];
            } else if (eqlStr(u8, a, "--out")) {
                i += 1;
                if (i >= rest.len) return 2;
                out = rest[i];
            } else if (std.mem.startsWith(u8, a, "-")) {
                return 2;
            } else if (file == null) {
                file = a;
            } else return 2;
        }
        const target = file orelse return 2;
        const raw_key = key_arg orelse getEnv(alloc, registry_mod.sign_key_env) orelse getEnv(alloc, "ZILT_SIGN_KEY") orelse {
            print("zilt plugin registry sign: 缺 --key（或设置 ZILT_REGISTRY_SIGN_KEY）\n", .{});
            return 2;
        };
        const bytes = Io.Dir.cwd().readFileAlloc(toolIo(), target, alloc, .limited(16 << 20)) catch |e| {
            print("zilt plugin registry sign: 读文件失败：{s}\n", .{@errorName(e)});
            return 1;
        };
        const key_text = resolveSignKeyText(alloc, raw_key) orelse {
            print("zilt plugin registry sign: 种子格式非法\n", .{});
            return 1;
        };
        const sig_body = registry_mod.signRegistryMulti(alloc, bytes, key_text) catch |e| {
            print("zilt plugin registry sign: 签名失败：{s}\n", .{@errorName(e)});
            return 1;
        };
        const out_path = if (out) |o_path| o_path else std.fmt.allocPrint(alloc, "{s}.sig", .{target}) catch return 1;
        const payload = std.fmt.allocPrint(alloc, "{s}\n", .{sig_body}) catch return 1;
        writeTextAtomic(toolIo(), alloc, out_path, payload) catch |e| {
            print("zilt plugin registry sign: 写签名失败：{s}\n", .{@errorName(e)});
            return 1;
        };
        print("签名已写入: {s}\n", .{out_path});
        return 0;
    }
    if (!eqlStr(u8, sub, "verify")) {
        print("zilt plugin registry: 未知子命令 '{s}'\n", .{sub});
        return 2;
    }

    var loc: ?[]const u8 = null;
    var pk_arg: ?[]const u8 = null;
    var sig_path: ?[]const u8 = null;
    var prev_loc: ?[]const u8 = null;
    var require_sig = false;
    var json = false;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const a = rest[i];
        if (std.mem.startsWith(u8, a, "--pubkey=")) {
            pk_arg = a["--pubkey=".len..];
        } else if (eqlStr(u8, a, "--pubkey")) {
            i += 1;
            if (i >= rest.len) return 2;
            pk_arg = rest[i];
        } else if (std.mem.startsWith(u8, a, "--sig=")) {
            sig_path = a["--sig=".len..];
        } else if (eqlStr(u8, a, "--sig")) {
            i += 1;
            if (i >= rest.len) return 2;
            sig_path = rest[i];
        } else if (std.mem.startsWith(u8, a, "--prev=")) {
            prev_loc = a["--prev=".len..];
        } else if (eqlStr(u8, a, "--prev")) {
            i += 1;
            if (i >= rest.len) return 2;
            prev_loc = rest[i];
        } else if (eqlStr(u8, a, "--require-signature")) {
            require_sig = true;
        } else if (eqlStr(u8, a, "--json")) {
            json = true;
        } else if (std.mem.startsWith(u8, a, "-")) {
            return 2;
        } else if (loc == null) {
            loc = a;
        } else {
            return 2;
        }
    }
    const target = loc orelse return 2;

    var pk: ?[]const u8 = pk_arg orelse getEnv(alloc, registry_mod.pubkey_env);
    if (pk != null and pk.?.len == 0) pk = null;
    if (pk == null and require_sig) return registryFail(json, "NoPubkey", "未配置公钥（--pubkey 或 ZILT_PLUGIN_REGISTRY_PUBKEY）");

    const bytes = fetchBytes(alloc, target) catch |e| return registryFail(json, @errorName(e), target);
    var sig: ?[]const u8 = null;
    if (sig_path) |sp| {
        sig = Io.Dir.cwd().readFileAlloc(toolIo(), sp, alloc, .limited(1 << 20)) catch |e| return registryFail(json, @errorName(e), sp);
    } else if (pk != null) {
        const sig_loc = try std.fmt.allocPrint(alloc, "{s}.sig", .{target});
        sig = fetchBytes(alloc, sig_loc) catch null;
    }

    const outcome = registry_mod.verifyKeyring(alloc, bytes, sig, pk) catch |e| {
        print("registry 验签失败：{s}（{s}）\n", .{ @errorName(e), target });
        return registryFail(json, @errorName(e), target);
    };
    const reg = registry_mod.parse(alloc, bytes) catch |e| return registryFail(json, @errorName(e), "registry JSON 解析/校验失败");

    if (prev_loc) |prev_target| {
        const prev_bytes = fetchBytes(alloc, prev_target) catch |e| return registryFail(json, @errorName(e), prev_target);
        const prev_reg = registry_mod.parse(alloc, prev_bytes) catch |e| return registryFail(json, @errorName(e), "prev registry 解析失败");
        registry_mod.verifyTransition(prev_reg, reg) catch |e| {
            return registryFail(json, @errorName(e), "防回滚/历史不可变校验失败（旧版本被删、改写或 sequence 回退）");
        };
    }

    const fp: []const u8 = if (outcome.has_fingerprint) (&outcome.key_fingerprint)[0..] else "";
    if (json) {
        const out = std.json.Stringify.valueAlloc(alloc, .{
            .ok = true,
            .loc = target,
            .sequence = reg.sequence,
            .plugins = reg.plugins.len,
            .verify = @tagName(outcome.result),
            .key_fingerprint = fp,
        }, .{}) catch return 1;
        outJson(out);
    } else {
        print("registry 校验通过: {s}（plugins={d} sequence={d} verify={s}）\n", .{ target, reg.plugins.len, reg.sequence, @tagName(outcome.result) });
    }
    return 0;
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

/// 递归扫描 `zilt-plugin.json`（跳过 .git / node_modules）；按 manifest 名去重。
fn scanPluginDirs(alloc: std.mem.Allocator, root: []const u8) !std.ArrayListUnmanaged(Scanned) {
    var raw: std.ArrayListUnmanaged(Scanned) = .empty;
    defer raw.deinit(alloc);
    try scanPluginDirsInto(alloc, root, &raw, 0);
    std.mem.sort(Scanned, raw.items, {}, struct {
        fn lt(_: void, a: Scanned, b: Scanned) bool {
            return std.mem.order(u8, a.root, b.root) == .lt;
        }
    }.lt);

    var out: std.ArrayListUnmanaged(Scanned) = .empty;
    var seen = std.StringHashMapUnmanaged(void){};
    for (raw.items) |s| {
        if (s.manifest) |m| {
            const entry = seen.getOrPut(alloc, m.name) catch continue;
            if (entry.found_existing) continue;
        }
        out.append(alloc, s) catch continue;
    }
    return out;
}

fn scanPluginDirsInto(
    alloc: std.mem.Allocator,
    root: []const u8,
    out: *std.ArrayListUnmanaged(Scanned),
    depth: u8,
) !void {
    if (depth > 8) return;
    const io = toolIo();
    var dir = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        switch (entry.kind) {
            .directory => {
                if (std.mem.eql(u8, entry.name, ".git") or std.mem.eql(u8, entry.name, "node_modules")) continue;
                const sub = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, entry.name });
                try scanPluginDirsInto(alloc, sub, out, depth + 1);
            },
            .file => {
                if (!std.mem.eql(u8, entry.name, "zilt-plugin.json")) continue;
                const m = readManifest(alloc, root) catch continue;
                try out.append(alloc, .{ .root = root, .manifest = m });
            },
            else => {},
        }
    }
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
                if (entry.version.len > 0 and !std.mem.eql(u8, entry.version, m.version)) {
                    try issues.append(alloc, .{ .code = "version_mismatch", .detail = m.version });
                    ok = false;
                }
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

/// update 时按版本号或 rev 匹配 registry 条目；未指定则取最高版本。
fn findRegistryVersion(p: registry_mod.Plugin, want: ?[]const u8) ?registry_mod.Version {
    if (want) |w| {
        for (p.versions) |v| {
            if (std.mem.eql(u8, v.version, w)) return v;
            if (v.rev.len > 0 and std.mem.eql(u8, v.rev, w)) return v;
        }
        return null;
    }
    return p.pick(null);
}

/// update 选版：显式 `rev_override`（版本/rev/范围）优先，其次 lock 的 `constraint`，最后最高兼容版本。
fn findUpdateVersion(p: registry_mod.Plugin, rev_override: ?[]const u8, constraint: []const u8, current_zilt: []const u8) ?registry_mod.Version {
    if (rev_override) |w| {
        if (findRegistryVersion(p, w)) |exact| return exact;
        return p.pickConstraint(w, current_zilt) catch null;
    }
    const range: ?[]const u8 = if (constraint.len > 0) constraint else null;
    return p.pickConstraint(range, current_zilt) catch null;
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

    // v0.8.3 / v0.13.0：显式配置 registry（单源或多源）时按最新兼容版本升级，
    // 校验 semver 约束 + min_zilt + checksum + 防降级；registry 不可用或未命中 → 保持原 source 行为。
    var source = entry.source;
    var registry_rev: ?[]const u8 = null;
    var registry_checksum: ?[]const u8 = null;
    var prov = ProvInfo{ .registry = entry.registry, .registry_sha256 = entry.registry_sha256, .registry_key = entry.registry_key, .constraint = entry.constraint };
    const current_zilt = @import("zilt").version;
    // 只有显式配置 registry 时才尝试 registry 路径（避免 update 默认联网）。
    if (getEnv(alloc, registry_mod.registry_env) != null or getEnv(alloc, registry_mod.registries_env) != null) {
        if (loadMultiSources(alloc, true)) |sources| {
            var found_idx: ?usize = null;
            // 优先使用 lock 记录的来源源；其次按 repo 匹配（同名去重：首个源优先）
            if (entry.registry.len > 0) {
                for (sources, 0..) |src, si| {
                    if (std.mem.eql(u8, src.loc, entry.registry) and src.reg.find(entry.name) != null) {
                        found_idx = si;
                        break;
                    }
                }
            }
            if (found_idx == null) {
                for (sources, 0..) |src, si| {
                    if (src.reg.find(entry.name)) |p| {
                        const resolved = registry_mod.resolveRepo(alloc, src.reg, p.repo) catch continue;
                        if (!std.mem.eql(u8, resolved, entry.source) and !std.mem.eql(u8, p.repo, entry.source)) continue;
                        found_idx = si;
                        break;
                    }
                }
            }
            if (found_idx) |si| {
                const src = sources[si];
                if (src.reg.find(entry.name)) |p| {
                    if (rev_override == null and entry.constraint.len > 0 and !semver_mod.isValidRange(entry.constraint)) {
                        print("{s}: lock 中版本约束 '{s}' 非法——中止\n", .{ entry.name, entry.constraint });
                        return error.InvalidConstraint;
                    }
                    const v_opt = findUpdateVersion(p, rev_override, entry.constraint, current_zilt);
                    if (v_opt) |v| {
                        if (!registry_mod.supportsZilt(current_zilt, v.min_zilt)) {
                            print("{s}: registry v{s} 需要 Zilt >= {s}（当前 {s}）——中止\n", .{
                                entry.name, v.version, v.min_zilt, current_zilt,
                            });
                            return error.IncompatibleZilt;
                        }
                        if (rev_override == null and entry.version.len > 0 and registry_mod.cmpSemver(v.version, entry.version) == .lt) {
                            print("{s}: 拒绝版本回滚（已装 v{s} > registry v{s}）——如需降级请显式 --rev\n", .{
                                entry.name, entry.version, v.version,
                            });
                            return error.RollbackVersion;
                        }
                        if (src.reg.version >= 2 and v.checksum.len == 0) {
                            print("{s}: registry v2 条目缺 checksum——中止\n", .{entry.name});
                            return error.ChecksumMissing;
                        }
                        const resolved = registry_mod.resolveRepo(alloc, src.reg, p.repo) catch entry.source;
                        source = resolved;
                        if (v.rev.len > 0) registry_rev = v.rev;
                        if (v.checksum.len > 0) registry_checksum = v.checksum;
                        prov = .{
                            .registry = src.loc,
                            .registry_sha256 = src.index_sha256,
                            .registry_key = src.key_fingerprint,
                            .constraint = entry.constraint,
                        };
                        // 若新版本提供匹配当前平台的预编译包，优先走预编译包升级（权限 diff 在函数内确认）
                        const triple_u = registry_mod.currentTargetTriple();
                        if (v.targets.len > 0) {
                            if (registry_mod.selectTarget(v.targets, triple_u)) |art_u| {
                                const art_url_u = registry_mod.resolveRepo(alloc, src.reg, art_u.url) catch art_u.url;
                                return installFromTargetArchive(alloc, entry.name, v, art_u, art_url_u, std.fs.path.dirname(entry.dir) orelse "plugins", yes, true, entry, prov);
                            }
                        }
                    } else if (rev_override == null and entry.constraint.len > 0) {
                        print("{s}: registry 无满足约束 '{s}' 的兼容版本——中止\n", .{ entry.name, entry.constraint });
                        return error.VersionNotFound;
                    }
                }
            }
        } else |_| {}
    }

    const io = toolIo();
    // 暂存目录必须与插件目录**同级**：落位时要删旧目录，不能把 tmp 一起删掉。
    const parent = std.fs.path.dirname(entry.dir) orelse ".";
    const tmp = try std.fmt.allocPrint(alloc, "{s}/.zilt-update-tmp-{s}", .{ parent, entry.name });
    Io.Dir.cwd().deleteTree(io, tmp) catch {};
    defer Io.Dir.cwd().deleteTree(io, tmp) catch {};

    // 默认取来源最新（不带 --rev 时不锁定旧 rev，否则 update 永远原地踏步）
    const want_rev = registry_rev orelse rev_override;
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
    try argv.append(alloc, source);
    try argv.append(alloc, tmp);
    spawnOrDie(argv.items) catch return error.GitFailed;
    if (want_rev != null and want_rev.?.len >= 40) {
        spawnOrDie(&.{ "git", "-c", "core.autocrlf=false", "-C", tmp, "checkout", want_rev.? }) catch return error.GitFailed;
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
    if (registry_checksum) |want| {
        if (!checksumMatches(want, tree)) {
            print("{s}: checksum 不匹配（registry {s} ≠ 实际 sha256:{s}）——中止，磁盘未改\n", .{ entry.name, want, tree });
            return error.ChecksumMismatch;
        }
    }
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
        .prov = prov,
    };
    try writeLockEntry(alloc, r, source);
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

/// 仅拉取/可达性失败允许回退到下一源；验签失败与解析/校验失败必须硬拒绝（防篡改索引被静默绕过）。
fn isFetchFailure(err: anyerror) bool {
    return err == error.RegistryNotFound or err == error.RegistryFetchFailed;
}

/// 取单个源：本地文件或 URL → keyring 验签 → 解析 → 记录索引 sha256 与公钥指纹。
fn loadOneRegistry(alloc: std.mem.Allocator, loc: []const u8, pk_override: ?[]const u8) !registry_mod.LoadedSource {
    const bytes = try fetchBytes(alloc, loc);
    var pk: ?[]const u8 = pk_override;
    if (pk == null) pk = getEnv(alloc, registry_mod.pubkey_env);
    if (pk != null and pk.?.len == 0) pk = null;

    var sig: ?[]const u8 = null;
    if (pk != null) {
        const sig_loc = try std.fmt.allocPrint(alloc, "{s}.sig", .{loc});
        sig = fetchBytes(alloc, sig_loc) catch null;
    }
    const outcome = registry_mod.verifyKeyring(alloc, bytes, sig, pk) catch |e| {
        print("registry 验签失败：{s}（{s}）——拒绝该索引（不静默回退绕过验签）\n", .{ @errorName(e), loc });
        return e;
    };
    switch (outcome.result) {
        .verified => print("registry: 签名已验证（{s}）\n", .{loc}),
        .no_pubkey => print("registry: 未配置 {s}——来源未验证（{s}）\n", .{ registry_mod.pubkey_env, loc }),
        .unsigned => print("registry: 未签名（{s}）\n", .{loc}),
    }
    var reg = try registry_mod.parse(alloc, bytes);
    reg.base_dir = loc;
    var sha: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &sha, .{});
    const sha_hex = try std.fmt.allocPrint(alloc, "{x}", .{sha});
    const fp: []const u8 = if (outcome.has_fingerprint) try alloc.dupe(u8, &outcome.key_fingerprint) else "";
    return .{
        .loc = try alloc.dupe(u8, loc),
        .reg = reg,
        .index_sha256 = sha_hex,
        .verify_status = outcome.result,
        .key_fingerprint = fp,
    };
}

/// 多源加载：`ZILT_PLUGIN_REGISTRIES` 优先，回退 `ZILT_PLUGIN_REGISTRY`。
/// 源按列表顺序尝试；拉取失败回退下一源，验签/解析失败立即整体拒绝。
/// `explicit_only = true` 时未显式配置任何源则返回 `RegistryNotFound`（避免 update 默认联网）。
fn loadMultiSources(alloc: std.mem.Allocator, explicit_only: bool) ![]registry_mod.LoadedSource {
    const multi_raw = getEnv(alloc, registry_mod.registries_env);
    const single_raw = getEnv(alloc, registry_mod.registry_env);
    const has_multi = multi_raw != null and std.mem.trim(u8, multi_raw.?, " \t\r\n;").len > 0;
    const has_single = single_raw != null and single_raw.?.len > 0;
    if (explicit_only and !has_multi and !has_single) return error.RegistryNotFound;

    const specs = try registry_mod.parseSources(alloc, multi_raw, single_raw, registry_mod.default_url);
    var out: std.ArrayListUnmanaged(registry_mod.LoadedSource) = .empty;
    var last_fetch_err: anyerror = error.RegistryNotFound;
    for (specs) |spec| {
        if (loadOneRegistry(alloc, spec.loc, spec.pubkey)) |loaded| {
            try out.append(alloc, loaded);
        } else |e| {
            if (isFetchFailure(e)) {
                last_fetch_err = e;
                print("registry 源拉取失败（{s}），回退下一源：{s}\n", .{ @errorName(e), spec.loc });
                continue;
            }
            // 验签失败 / 索引格式非法：绝不静默换源
            return e;
        }
    }
    if (out.items.len == 0) return last_fetch_err;
    return out.toOwnedSlice(alloc);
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
    const sources = loadMultiSources(alloc, false) catch |e| {
        print("zilt plugin search: registry 不可用：{s}\n", .{@errorName(e)});
        return 1;
    };
    const hits = registry_mod.mergedSearch(alloc, sources, kw) catch return 1;
    if (json) {
        var arr: std.ArrayListUnmanaged(u8) = .empty;
        arr.append(alloc, '[') catch return 1;
        for (hits, 0..) |p, i| {
            if (i != 0) arr.append(alloc, ',') catch return 1;
            const latest = p.pick(null);
            const hit = registry_mod.mergedFind(sources, p.name).?;
            const item = std.json.Stringify.valueAlloc(alloc, .{
                .name = p.name,
                .description = p.description,
                .repo = p.repo,
                .categories = p.categories,
                .version = if (latest) |v| v.version else "",
                .versions = p.versions.len,
                .min_zilt = if (latest) |v| v.min_zilt else "",
                .sandbox = if (latest) |v| v.sandbox else "",
                .registry = sources[hit.source_index].loc,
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
        if (latest) |v| {
            if (v.min_zilt.len > 0) print("  min_zilt: {s}\n", .{v.min_zilt});
            if (v.sandbox.len > 0) print("  sandbox: {s}\n", .{v.sandbox});
        }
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
    const sources = loadMultiSources(alloc, false) catch |e| {
        print("zilt plugin info: registry 不可用：{s}\n", .{@errorName(e)});
        return 1;
    };
    const hit = registry_mod.mergedFind(sources, q.name) orelse {
        print("zilt plugin info: registry 里没有 '{s}'\n", .{q.name});
        return 1;
    };
    const p = hit.plugin;
    const src = sources[hit.source_index];
    if (json) {
        const out = std.json.Stringify.valueAlloc(alloc, .{
            .name = p.name,
            .description = p.description,
            .repo = p.repo,
            .categories = p.categories,
            .versions = p.versions,
            .registry = src.loc,
        }, .{}) catch return 1;
        var buf: std.ArrayListUnmanaged(u8) = .empty;
        buf.appendSlice(alloc, out) catch return 1;
        buf.append(alloc, '\n') catch return 1;
        outJson(buf.items);
        return 0;
    }
    const cur_zilt = @import("zilt").version;
    const picked = (p.pickConstraint(q.version, "") catch null);
    print("{s} v{s}（{s}）\n", .{ p.name, if (picked) |v| v.version else "?", p.description });
    if (q.version) |want| {
        if (p.pickConstraint(want, cur_zilt) catch null) |cv| {
            _ = cv;
        } else {
            print("  提示：当前约束 '{s}' 在 Zilt {s} 的 min_zilt 门槛下无可用版本\n", .{ want, cur_zilt });
        }
    }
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
        if (v.targets.len > 0) {
            print("      targets: ", .{});
            for (v.targets, 0..) |t, ti| print("{s}{s}", .{ t.target, if (ti + 1 < v.targets.len) ", " else "\n" });
        }
        if (v.permissions.fs.len > 0 or v.permissions.http.len > 0) {
            for (v.permissions.fs) |s| print("      fs   {s}\n", .{s});
            for (v.permissions.http) |s| print("      http {s}\n", .{s});
        }
        if (v.min_zilt.len > 0) print("      min_zilt {s}\n", .{v.min_zilt});
        if (v.sandbox.len > 0) print("      sandbox {s}\n", .{v.sandbox});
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

const FileSpec = sdk_templates.FileSpec;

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
    try testing.expectEqual(@as(usize, 0), m.contributes.menus.len);
    try testing.expect(m.contributes.settings_schema == null);
}

test "v0.8.2: --with-settings/--with-menu 生成合法 manifest" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const both = try manifestTextOpts(a, "flagplug", true, true);
    const m = try plugin_manifest.parse(a, both);
    try testing.expectEqual(@as(usize, 2), m.commands.len);
    try testing.expectEqualStrings("settings", m.commands[1]);
    try testing.expect(m.contributes.settings_schema != null);
    try testing.expectEqual(@as(usize, 2), m.contributes.menus.len);
    try testing.expectEqual(plugin_manifest.MenuLocation.app, m.contributes.menus[0].location);
    try testing.expectEqual(plugin_manifest.MenuLocation.tray, m.contributes.menus[1].location);
    try testing.expectEqualStrings("hello", m.contributes.menus[0].command);
    try @import("zilt").plugin_settings.validateSchema(a, m.contributes.settings_schema.?);

    const settings_only = try manifestTextOpts(a, "settingsplug", true, false);
    const m2 = try plugin_manifest.parse(a, settings_only);
    try testing.expectEqual(@as(usize, 0), m2.contributes.menus.len);
    try testing.expect(m2.contributes.settings_schema != null);

    const menu_only = try manifestTextOpts(a, "menuplug", false, true);
    const m3 = try plugin_manifest.parse(a, menu_only);
    try testing.expect(m3.contributes.settings_schema == null);
    try testing.expectEqual(@as(usize, 2), m3.contributes.menus.len);
}

test "v0.8.2: 布尔参数解析接受 =true/false 并拒绝其它值" {
    try testing.expect(parseBoolFlag("--with-menu", "--with-menu").?);
    try testing.expect(parseBoolFlag("--with-menu=true", "--with-menu").?);
    try testing.expect(!parseBoolFlag("--with-menu=false", "--with-menu").?);
    try testing.expect(!parseBoolFlag("--with-menu=0", "--with-menu").?);
    try testing.expect(parseBoolFlag("--with-menu=1", "--with-menu").?);
    try testing.expect(parseBoolFlag("--with-menu=yes", "--with-menu") == null);
    try testing.expect(parseBoolFlag("--with-menu-extra", "--with-menu") == null);
}

test "v0.8.3: scanPluginDirs 递归发现并去重" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const io = testing.io;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const manifest = "{\"name\":\"alpha\",\"version\":\"1.0.0\",\"platforms\":[\"linux\"],\"entry\":{\"linux\":\"b.mjs\"}}";
    const manifest_beta = "{\"name\":\"beta\",\"version\":\"1.0.0\",\"platforms\":[\"linux\"],\"entry\":{\"linux\":\"b.mjs\"}}";
    try tmp.dir.createDirPath(io, "plugins/official/alpha");
    try tmp.dir.writeFile(io, .{ .sub_path = "plugins/official/alpha/zilt-plugin.json", .data = manifest });
    try tmp.dir.createDirPath(io, "plugins/official/beta");
    try tmp.dir.writeFile(io, .{ .sub_path = "plugins/official/beta/zilt-plugin.json", .data = manifest_beta });
    try tmp.dir.createDirPath(io, "plugins/dup/alpha");
    try tmp.dir.writeFile(io, .{ .sub_path = "plugins/dup/alpha/zilt-plugin.json", .data = manifest });
    try tmp.dir.createDirPath(io, "plugins/node_modules/skip");
    try tmp.dir.writeFile(io, .{ .sub_path = "plugins/node_modules/skip/zilt-plugin.json", .data = manifest_beta });
    var buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/plugins", .{tmp.sub_path});
    var scanned = try scanPluginDirs(a, root);
    defer scanned.deinit(a);
    try testing.expectEqual(@as(usize, 2), scanned.items.len);
    try testing.expectEqualStrings("alpha", scanned.items[0].manifest.?.name);
    try testing.expectEqualStrings("beta", scanned.items[1].manifest.?.name);
}

test "v0.8.3: parsePublishArgs 支持两种取值形态并拒绝多余参数" {
    const a = parsePublishArgs(&.{ "plug", "--out", "r.json" }).?;
    try testing.expectEqualStrings("plug", a.dir);
    try testing.expectEqualStrings("r.json", a.out.?);
    const b = parsePublishArgs(&.{ "--registry=reg.json", "plug" }).?;
    try testing.expectEqualStrings("plug", b.dir);
    try testing.expectEqualStrings("reg.json", b.registry.?);
    const c = parsePublishArgs(&.{ "plug", "--out=o.json", "--registry=r.json" }).?;
    try testing.expectEqualStrings("o.json", c.out.?);
    try testing.expectEqualStrings("r.json", c.registry.?);
    try testing.expect(parsePublishArgs(&.{}) == null);
    try testing.expect(parsePublishArgs(&.{ "a", "b" }) == null);
    try testing.expect(parsePublishArgs(&.{ "a", "--weird" }) == null);
    try testing.expect(parsePublishArgs(&.{ "a", "--out" }) == null);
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

test "v0.13.0: parsePublishArgs 支持 sign-key 与 sequence 并拒绝非法值" {
    const o = parsePublishArgs(&.{ "--sign-key", "abcd", "--sequence=7", "plug" }).?;
    try testing.expectEqualStrings("abcd", o.sign_key.?);
    try testing.expectEqual(@as(u64, 7), o.sequence.?);
    try testing.expect((parsePublishArgs(&.{ "plug", "--sequence=abc" })) == null);
    try testing.expect((parsePublishArgs(&.{ "plug", "--sequence" })) == null);
    try testing.expect((parsePublishArgs(&.{ "plug", "--sign-key" })) == null);
}
