//! `zilt upgrade`（v0.6.5）——升级已有项目的 vendored 框架源码。
//!
//! vendored 边界（与 init.zig scaffold 同一份约定，init.zig:95-104）：
//!   `src/zilt/**`（框架核心）+ `src/tools/**`（工具链）+ `src/pack_linux.zig`。
//! 应用自有文件（src/main.zig、src/commands.zig、src/events.zig、src/app_*.zig、
//! src/project.zig、frontend/**、build.zig、zilt.config.json 等）**一概不动**。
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
pub const vendored_dirs = [_][]const u8{ "src/zilt", "src/tools" };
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
        try w.writeAll("\n  untouched: 应用自有文件（main/commands/events/app_*/project.zig/frontend/build.zig/配置）\n");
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

    return alloc.dupe(u8, backup_root) catch error.OutOfMemory;
}

fn mkDirAll(path: []const u8) void {
    const io = toolIo();
    var buf: [512]u8 = undefined;
    if (path.len >= buf.len) return;
    @memcpy(buf[0..path.len], path);
    Io.Dir.cwd().createDirPath(io, buf[0..path.len]) catch {};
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
    try testing.expectEqual(@as(usize, 2), vendored_dirs.len);
    try testing.expectEqualStrings("src/zilt", vendored_dirs[0]);
    try testing.expectEqualStrings("src/tools", vendored_dirs[1]);
    try testing.expectEqualStrings("src/pack_linux.zig", vendored_files[0]);
    // 全部相对路径（upgrade 拼接 target/framework root，绝不接受绝对路径穿越）
    for (vendored_dirs ++ vendored_files) |p| {
        try testing.expect(!std.fs.path.isAbsolute(p));
        try testing.expect(std.mem.indexOf(u8, p, "..") == null);
    }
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
