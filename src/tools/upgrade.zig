//! `zilt upgrade`（v0.6.5）——升级已有项目的 vendored 框架源码。
//!
//! vendored 边界（与 init.zig scaffold 同一份约定）：
//!   `src/zilt/**`（框架核心）+ `src/tools/**`（工具链）+ `packages/**` + `src/pack_linux.zig` 等。
//! 应用自有文件（src/main.zig、src/commands.zig、src/events.zig、src/app_*.zig、
//! src/project.zig、frontend/**、zilt.config.json 等）**一概不动**。
//! 唯一例外（v0.12.4）：旧工程缺少独立包依赖/模块接线时，`build.zig` / `build.zig.zon`
//! 会做最小幂等补齐（原文件先备份），否则新 `src/zilt` 薄转发层无法编译。
//!
//! 流程：`--check` 只报告版本差；否则 backup（`<target>/.zilt-upgrade-backup/`，
//! 旧 vendored 树原样保留——目标项目对 vendored 源码的本地修改不会被静默丢弃）→
//! 删除旧树 → copyTree 复制新源码 → 报告下一步（zig build）。
//!
//! 版本来源：两侧各读 `src/project.zig` 的 `pub const version = "X.Y.Z"` 字面量
//! （v0.6.0b 起的版本单源约定；vendored 项目同样携带 src/project.zig）。

const std = @import("std");
const Io = std.Io;
const init_mod = @import("init.zig");

const alloc = std.heap.page_allocator;

/// vendored 集合（目录 + 单文件）——升级时整体替换的唯一范围。
pub const vendored_dirs = [_][]const u8{ "src/zilt", "src/tools", "packages" };
pub const vendored_files = [_][]const u8{
    "src/pack_linux.zig",
    // v0.10.0：移动端入口（模板 build.zig 的 mobile-*-lib 步骤引用）
    "src/mobile_ios_main.zig",
    "src/mobile_android_main.zig",
};

var g_threaded: Io.Threaded = undefined;
var g_threaded_ready = false;
fn toolIo() Io {
    if (!g_threaded_ready) {
        g_threaded = .init(alloc, .{});
        g_threaded_ready = true;
    }
    return g_threaded.io();
}

/// 从 project.zig 内容提取 `pub const version = "X.Y.Z"` 字面量。
/// 非法（缺失/空/含引号反斜杠）返回 null——调用方据此报错而不是猜测。
pub fn extractVersion(content: []const u8) ?[]const u8 {
    const needle = "pub const version = \"";
    const start = std.mem.indexOf(u8, content, needle) orelse return null;
    const rest = content[start + needle.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return null;
    const v = rest[0..end];
    if (v.len == 0 or v.len > 32) return null;
    for (v) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '-' and c != '+') return null;
    }
    return v;
}

/// 读 `<root>/src/project.zig` 并提取版本。文件缺失/解析失败 → null。
pub fn versionAt(root: []const u8) ?[]const u8 {
    var buf: [512]u8 = undefined;
    const path = std.fmt.bufPrint(&buf, "{s}/src/project.zig", .{root}) catch return null;
    const io = toolIo();
    const data = Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(1 << 20)) catch return null;
    defer alloc.free(data);
    const v = extractVersion(data) orelse return null;
    return alloc.dupe(u8, v) catch null;
}

pub const Plan = struct {
    target_root: []const u8,
    framework_root: []const u8,
    from_version: ?[]const u8,
    to_version: ?[]const u8,

    pub fn upToDate(self: Plan) bool {
        const from = self.from_version orelse return false;
        const to = self.to_version orelse return false;
        return std.mem.eql(u8, from, to);
    }

    pub fn describe(self: Plan, w: anytype) !void {
        try w.print("framework: {s}\n  version {s} → {s}\n  replaces: ", .{
            self.framework_root,
            self.from_version orelse "(missing src/project.zig)",
            self.to_version orelse "(missing src/project.zig)",
        });
        for (vendored_dirs, 0..) |d, i| {
            if (i > 0) try w.writeAll(", ");
            try w.writeAll(d);
        }
        for (vendored_files) |f| try w.print(", {s}", .{f});
        try w.writeAll("\n  untouched: 应用自有文件（main/commands/events/app_*/project.zig/frontend/配置）；build.zig/.zon 仅在缺包接线时最小补齐并备份\n");
    }
};

/// 组装升级计划（不落盘）。两侧路径都按「cwd 相对」解析。
pub fn plan(target_root: []const u8, framework_root: []const u8) Plan {
    return .{
        .target_root = target_root,
        .framework_root = framework_root,
        .from_version = versionAt(target_root),
        .to_version = versionAt(framework_root),
    };
}

pub const ExecError = error{
    TargetMissing,
    TargetNotVendored,
    FrameworkMissing,
    OutOfMemory,
};

/// 执行升级：backup → 删旧树 → copyTree。
/// backup 目录：`<target>/.zilt-upgrade-backup/<旧版本>-<unix 秒>/`（旧版本未知用 unknown）。
/// 返回 backup 目录路径（调用方打印下一步指引）。
pub fn execute(p: Plan) ExecError![]u8 {
    const io = toolIo();
    const cwd = Io.Dir.cwd();

    // 目标必须是 vendored 项目：src/zilt 与 src/project.zig 都在
    var probe_buf: [512]u8 = undefined;
    const probe = std.fmt.bufPrint(&probe_buf, "{s}/src/zilt", .{p.target_root}) catch return error.OutOfMemory;
    cwd.access(io, probe, .{}) catch return error.TargetNotVendored;
    const pz = std.fmt.bufPrint(&probe_buf, "{s}/src/project.zig", .{p.target_root}) catch return error.OutOfMemory;
    cwd.access(io, pz, .{}) catch return error.TargetNotVendored;
    // 框架侧同理
    const fw = std.fmt.bufPrint(&probe_buf, "{s}/src/zilt", .{p.framework_root}) catch return error.OutOfMemory;
    cwd.access(io, fw, .{}) catch return error.FrameworkMissing;

    // backup：把旧树 move 到 .zilt-upgrade-backup/<tag>/
    const from = p.from_version orelse "unknown";
    // wall clock → unix 秒（0.17 经 Io.Clock.real；std.time.timestamp 已移除）
    const now_ns = Io.Timestamp.now(toolIo(), .real).nanoseconds;
    const unix_secs: i64 = @intCast(@divFloor(now_ns, std.time.ns_per_s));
    const backup_tag = std.fmt.allocPrint(alloc, "{s}-{d}", .{ from, unix_secs }) catch return error.OutOfMemory;
    defer alloc.free(backup_tag);
    const backup_root = std.fmt.allocPrint(alloc, "{s}/.zilt-upgrade-backup/{s}", .{ p.target_root, backup_tag }) catch return error.OutOfMemory;
    defer alloc.free(backup_root);

    for (vendored_dirs) |d| {
        const src_path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ p.target_root, d });
        defer alloc.free(src_path);
        const dst_path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ backup_root, d });
        defer alloc.free(dst_path);
        // 旧版本目标可能尚无新增目录（如 0.12.4 前的 packages/）——不存在则无需备份/删除
        if (cwd.access(io, src_path, .{})) |_| {} else |_| continue;
        cwd.rename(src_path, cwd, dst_path, io) catch {
            // rename 跨卷会失败（EXDEV）→ 退化为 copy+delete（vendored 树不大）
            init_mod.copyTree(src_path, dst_path, false) catch return error.TargetMissing;
            cwd.deleteTree(io, src_path) catch {};
        };
    }
    for (vendored_files) |f| {
        const src_path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ p.target_root, f });
        defer alloc.free(src_path);
        const dst_path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ backup_root, f });
        defer alloc.free(dst_path);
        if (std.fs.path.dirname(dst_path)) |dst_dir| mkDirAll(dst_dir);
        cwd.copyFile(src_path, cwd, dst_path, io, .{}) catch {
            // copyFile 失败则原样保留旧文件并删除目标副本（backup 不完整时报告）
            cwd.deleteTree(io, dst_path) catch {};
            return error.TargetMissing;
        };
        cwd.deleteTree(io, src_path) catch {};
    }

    // 复制新 vendored 源码（copyTree 无占位符替换——框架源码是字面文件）
    for (vendored_dirs) |d| {
        const src_path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ p.framework_root, d });
        defer alloc.free(src_path);
        const dst_path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ p.target_root, d });
        defer alloc.free(dst_path);
        init_mod.copyTree(src_path, dst_path, false) catch return error.FrameworkMissing;
    }
    for (vendored_files) |f| {
        const src_path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ p.framework_root, f });
        defer alloc.free(src_path);
        const dst_path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ p.target_root, f });
        defer alloc.free(dst_path);
        if (std.fs.path.dirname(dst_path)) |dst_dir| mkDirAll(dst_dir);
        cwd.copyFile(src_path, cwd, dst_path, io, .{}) catch return error.FrameworkMissing;
    }

    // v0.12.4：新 src/zilt 薄转发模块需要 zilt_mod 上的包 import（package_imports.addTo）与 .path 依赖。
    // 对缺少接线的旧工程做最小、幂等补齐（原文件先备份进 backup_root）；已有接线的新工程完全不动。
    try ensurePackageWiring(p.target_root, backup_root);

    return alloc.dupe(u8, backup_root) catch error.OutOfMemory;
}

fn mkDirAll(path: []const u8) void {
    const io = toolIo();
    var buf: [512]u8 = undefined;
    if (path.len >= buf.len) return;
    @memcpy(buf[0..path.len], path);
    Io.Dir.cwd().createDirPath(io, buf[0..path.len]) catch {};
}

const ZonPkgDep = struct { key: []const u8, line: []const u8 };
const six_pkg_deps = [_]ZonPkgDep{
    .{ .key = "zilt_http_shared", .line = "\n        .zilt_http_shared = .{ .path = \"packages/http-shared\" }," },
    .{ .key = "zilt_ws_std", .line = "\n        .zilt_ws_std = .{ .path = \"packages/ws-std\" }," },
    .{ .key = "zilt_sqlite_ffi", .line = "\n        .zilt_sqlite_ffi = .{ .path = \"packages/sqlite-ffi\" }," },
    .{ .key = "zilt_plugin_kit", .line = "\n        .zilt_plugin_kit = .{ .path = \"packages/plugin-kit\" }," },
    .{ .key = "zilt_mysql_driver", .line = "\n        .zilt_mysql_driver = .{ .path = \"packages/mysql-driver\" }," },
    .{ .key = "zilt_postgres_driver", .line = "\n        .zilt_postgres_driver = .{ .path = \"packages/postgres-driver\" }," },
};

/// 纯文本转换：为旧 `build.zig.zon` 逐个补齐缺失的六个独立包依赖与 `"packages"` 打包路径。
/// 全部已存在（或缺少必要锚点无法补齐）→ 返回 null（不改写）。支持从 0.12.4（4 个包）部分升级。
pub fn wireZonText(a: std.mem.Allocator, content: []const u8) !?[]u8 {
    const dep_anchor = ".dependencies = .{";
    const deps_pos = std.mem.indexOf(u8, content, dep_anchor);

    var missing_count: usize = 0;
    for (six_pkg_deps) |d| {
        if (std.mem.indexOf(u8, content, d.key) == null) missing_count += 1;
    }
    const paths_anchor = ".paths = .{";
    const need_paths = std.mem.indexOf(u8, content, "\"packages\"") == null and
        std.mem.indexOf(u8, content, paths_anchor) != null;
    if (missing_count == 0 and !need_paths) return null;
    if (missing_count > 0 and deps_pos == null) return null; // 缺依赖但无锚点 → 保守不改写

    var with_deps = std.ArrayListUnmanaged(u8).empty;
    errdefer with_deps.deinit(a);
    if (deps_pos) |p| {
        const deps_insert = p + dep_anchor.len;
        try with_deps.appendSlice(a, content[0..deps_insert]);
        for (six_pkg_deps) |d| {
            if (std.mem.indexOf(u8, content, d.key) == null) try with_deps.appendSlice(a, d.line);
        }
        try with_deps.appendSlice(a, content[deps_insert..]);
    } else {
        try with_deps.appendSlice(a, content);
    }

    if (need_paths) {
        const paths_pos = std.mem.indexOf(u8, with_deps.items, paths_anchor).?;
        const insert_at = paths_pos + paths_anchor.len;
        var out = std.ArrayListUnmanaged(u8).empty;
        errdefer out.deinit(a);
        try out.appendSlice(a, with_deps.items[0..insert_at]);
        try out.appendSlice(a, "\n        \"packages\",");
        try out.appendSlice(a, with_deps.items[insert_at..]);
        with_deps.deinit(a);
        return try out.toOwnedSlice(a);
    }
    return try with_deps.toOwnedSlice(a);
}

/// 纯文本转换：在 `zilt_mod` 创建语句后插入 `package_imports.addTo` 调用。
/// 已含 `package_imports` 或缺少锚点 → 返回 null（不改写）。
pub fn wireBuildText(a: std.mem.Allocator, content: []const u8) !?[]u8 {
    if (std.mem.indexOf(u8, content, "src/tools/package_imports.zig") != null) return null;
    const anchor = "const zilt_mod = b.addModule(\"zilt\"";
    const start = std.mem.indexOf(u8, content, anchor) orelse return null;
    const close_rel = std.mem.indexOf(u8, content[start..], "\n    });") orelse return null;
    const after_close_paren = start + close_rel + "\n    });".len; // 指向 `});` 末尾的 `;`
    const stmt_end_rel = std.mem.indexOfScalar(u8, content[after_close_paren..], '\n') orelse return null;
    const insert_at = after_close_paren + stmt_end_rel + 1;
    return try std.fmt.allocPrint(a, "{s}    @import(\"src/tools/package_imports.zig\").addTo(b, zilt_mod, target, optimize);\n{s}", .{
        content[0..insert_at],
        content[insert_at..],
    });
}

fn ensurePackageWiring(target_root: []const u8, backup_root: []const u8) ExecError!void {
    const io = toolIo();
    const cwd = Io.Dir.cwd();
    const Spec = struct { file: []const u8, wire: *const fn (std.mem.Allocator, []const u8) anyerror!?[]u8 };
    const specs = [_]Spec{
        .{ .file = "build.zig.zon", .wire = wireZonText },
        .{ .file = "build.zig", .wire = wireBuildText },
    };
    for (specs) |s| {
        const path = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ target_root, s.file });
        defer alloc.free(path);
        const content = cwd.readFileAlloc(io, path, alloc, .limited(16 << 20)) catch continue;
        defer alloc.free(content);
        const next = (s.wire(alloc, content) catch return error.OutOfMemory) orelse continue;
        defer alloc.free(next);
        // 改写前先把原文件原样备份（若备份目录中已有同名文件则不覆盖）
        const bak = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ backup_root, s.file });
        defer alloc.free(bak);
        if (std.fs.path.dirname(bak)) |d| mkDirAll(d);
        if (cwd.access(io, bak, .{})) |_| {} else |_| {
            cwd.writeFile(io, .{ .sub_path = bak, .data = content }) catch return error.TargetMissing;
        }
        cwd.writeFile(io, .{ .sub_path = path, .data = next }) catch return error.TargetMissing;
    }
}

// ---------------------------------------------------------------------------
// 单测
// ---------------------------------------------------------------------------

const testing = std.testing;

test "extractVersion parses semver literal and rejects junk" {
    try testing.expectEqualStrings("0.6.4", extractVersion("pub const version = \"0.6.4\";").?);
    try testing.expectEqualStrings("1.2.3-beta.1", extractVersion("x\npub const version = \"1.2.3-beta.1\";\ny").?);
    try testing.expect(extractVersion("pub const version = ;") == null);
    try testing.expect(extractVersion("pub const version = \"\";") == null);
    try testing.expect(extractVersion("pub const version = \"0.6.4\"extra") != null); // 引号截断即版本
    try testing.expect(extractVersion("no version here") == null);
    // 含非法字符（引号内的反斜杠/空格）拒绝
    try testing.expect(extractVersion("pub const version = \"0.6.\\\\x\";") == null);
    try testing.expect(extractVersion("pub const version = \"0.6.4 x\";") == null);
}

test "vendored set covers the scaffold boundary and stays path-safe" {
    // 与 init.zig scaffold 的 vendored 集合一致（防漂移：init 改边界必须同步这里）
    try testing.expectEqual(@as(usize, 3), vendored_dirs.len);
    try testing.expectEqualStrings("src/zilt", vendored_dirs[0]);
    try testing.expectEqualStrings("src/tools", vendored_dirs[1]);
    try testing.expectEqualStrings("packages", vendored_dirs[2]);
    try testing.expectEqualStrings("src/pack_linux.zig", vendored_files[0]);
    // 全部相对路径（upgrade 拼接 target/framework root，绝不接受绝对路径穿越）
    for (vendored_dirs ++ vendored_files) |p| {
        try testing.expect(!std.fs.path.isAbsolute(p));
        try testing.expect(std.mem.indexOf(u8, p, "..") == null);
    }
}

test "wireZonText 逐个补齐六个包依赖与 packages path，支持 0.12.4 部分升级且幂等" {
    const a = testing.allocator;
    const orig = ".{\n    .name = .demo,\n    .dependencies = .{\n        .other = .{ .path = \"../other\" },\n    },\n    .paths = .{\n        \"src\",\n    },\n}\n";
    const wired = (try wireZonText(a, orig)).?;
    defer a.free(wired);
    for (six_pkg_deps) |d| try testing.expect(std.mem.indexOf(u8, wired, d.key) != null);
    try testing.expect(std.mem.indexOf(u8, wired, ".other = .{ .path = \"../other\" }") != null);
    try testing.expect(std.mem.indexOf(u8, wired, "\"packages\",") != null);
    try testing.expect(try wireZonText(a, wired) == null); // 幂等
    try testing.expect(try wireZonText(a, ".{}") == null); // 无锚点不改写

    // 0.12.4 状态：已有前 4 个包与 "packages"，只补 mysql / postgres 两个
    const partial_0124 = ".{\n    .dependencies = .{\n        .zilt_http_shared = .{ .path = \"packages/http-shared\" },\n        .zilt_ws_std = .{ .path = \"packages/ws-std\" },\n        .zilt_sqlite_ffi = .{ .path = \"packages/sqlite-ffi\" },\n        .zilt_plugin_kit = .{ .path = \"packages/plugin-kit\" },\n    },\n    .paths = .{ \"packages\", \"src\" },\n}\n";
    const wired2 = (try wireZonText(a, partial_0124)).?;
    defer a.free(wired2);
    try testing.expect(std.mem.indexOf(u8, wired2, "zilt_mysql_driver") != null);
    try testing.expect(std.mem.indexOf(u8, wired2, "zilt_postgres_driver") != null);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, wired2, "zilt_plugin_kit"));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, wired2, "\"packages\""));
    try testing.expect(try wireZonText(a, wired2) == null);
}

test "wireBuildText 在 zilt_mod 语句后插入 package_imports，且幂等" {
    const a = testing.allocator;
    const orig = "pub fn build(b: *std.Build) void {\n    const zilt_mod = b.addModule(\"zilt\", .{\n        .target = target,\n    });\n    b.installArtifact(exe);\n}\n";
    const wired = (try wireBuildText(a, orig)).?;
    defer a.free(wired);
    try testing.expect(std.mem.indexOf(u8, wired, "    });\n    @import(\"src/tools/package_imports.zig\").addTo(b, zilt_mod, target, optimize);\n") != null);
    try testing.expect(try wireBuildText(a, wired) == null); // 幂等
    try testing.expect(try wireBuildText(a, "const other = 1;") == null); // 无锚点不改写
}

test "plan.upToDate compares both sides" {
    const p = Plan{
        .target_root = "t",
        .framework_root = "f",
        .from_version = "0.6.4",
        .to_version = "0.6.4",
    };
    try testing.expect(p.upToDate());
    const p2 = Plan{ .target_root = "t", .framework_root = "f", .from_version = "0.5.0", .to_version = "0.6.4" };
    try testing.expect(!p2.upToDate());
    const p3 = Plan{ .target_root = "t", .framework_root = "f", .from_version = null, .to_version = "0.6.4" };
    try testing.expect(!p3.upToDate());
}
