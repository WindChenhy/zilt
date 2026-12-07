//! v0.10.4：受限文件访问的共享实现（macOS / iOS / Android 复用）。
//!
//! 背景：`system_api.Request.fs` 在 Windows / Linux 各自于 backend 内实现
//! （`runFsOp`），而 macOS / iOS / Android 的 `systemEntry` 此前**完全没有** `.fs`
//! 分支——一律降级 `SystemNotAvailable`。本模块把「scope 解析 + 逃逸检查 + ACL 判定
//! + 全量操作」抽出来给这三个后端用，语义与桌面逐项对齐：
//!
//!   * 相对路径必须过 `fs_api.isSafeRelative`（拒绝绝对路径 / 盘符 / UNC / `..` /
//!     NUL / `:`），拼接走 `fs_api.joinChecked`；
//!   * 非 app 私有 scope 需 ACL 命中（`security.scopeAllowedWith`），
//!     app 私有 scope（appData/appConfig/appCache）默认放行——与桌面 `fsAllowed` 一致；
//!   * 读 / 写大小上限沿用 `fs_api.Limits`；
//!   * 返回 JSON 形状与桌面同构（readDir `[{name,dir,size}]`、stat
//!     `{dir,size,modified,created,attributes}`、roots `{scope:abs}`）。
//!
//! ## 移动端 scope 边界（v0.10.4 决策）
//!
//! 移动端**只**提供 app 私有目录（appData / appConfig / appCache / temp）：
//! Android SAF 返回 `content://` URI 而非路径，`documents` / `downloads` 等用户目录
//! 在移动端没有路径模型；用户文件访问走 picker（`window.zilt.mobile.pick`）。
//! 集合外的 scope 一律 `error.ScopeUnavailable`——与「根目录解析失败」同一个错误，
//! 前端只需处理一种；日志里区分原因。
//!
//! `.watch` / `.unwatch` / `.read_stream` 依赖平台事件封送与后台线程（桌面的
//! `fs_watch` / `FsStreamJob`），本模块不提供，返回 `FsWatchNotAvailable` /
//! `FsStreamNotAvailable`——不做假实现。
const std = @import("std");
/// 转出给后端写 scope resolver 用（避免三端各自再 import 一次）。
pub const fs_api = @import("fs_api.zig");
const system_api = @import("system_api.zig");
const security = @import("security.zig");
const acl_store = @import("acl_store.zig");
const log = @import("log.zig");

const Allocator = std.mem.Allocator;

/// scope → 绝对根目录（平台特定）。返回 null = 本平台无该 scope 的路径模型。
/// 返回值归 `alloc` 所有。
pub const RootResolver = *const fn (ctx: *anyopaque, alloc: Allocator, scope: fs_api.Scope) ?[]u8;

pub const Env = struct {
    /// 后端自有 allocator（读文件缓冲、路径拼接等临时分配）。
    alloc: Allocator,
    ctx: *anyopaque,
    resolve_root: RootResolver,
    /// 本平台**有路径模型**的 scope 集合；集合外 → `error.ScopeUnavailable`。
    available: []const fs_api.Scope,
    acl: *acl_store.Grants,
    security_options: security.Options,
    limits: fs_api.Limits = .{},
};

/// 移动端可用 scope（v0.10.4 决策：仅 app 私有目录 + temp）。
pub const mobile_scopes = [_]fs_api.Scope{ .app_data, .app_config, .app_cache, .temp };

/// 桌面可用 scope（对齐 Linux `roots` 的枚举顺序）。
pub const desktop_scopes = [_]fs_api.Scope{
    .app_data, .app_config, .app_cache, .home, .desktop, .documents,
    .downloads, .pictures, .videos, .temp, .exe,
};

// ---------------------------------------------------------------------------
// 惰性线程同步 Io（与 Linux backend 的 `sharedIo()` 同模式）
// ---------------------------------------------------------------------------

var g_io: std.Io.Threaded = undefined;
var g_io_ready = false;

/// 惰性线程同步 Io。转出给后端在 resolver 里做零散 IO（如取可执行文件路径）。
pub fn sharedIo() std.Io {
    if (!g_io_ready) {
        g_io = .init(std.heap.page_allocator, .{});
        g_io_ready = true;
    }
    return g_io.io();
}

// ---------------------------------------------------------------------------
// scope / ACL
// ---------------------------------------------------------------------------

/// 与桌面 `fsScopeOf` 同语义：null / 空串 → appData。
pub fn scopeOf(name: ?[]const u8) !fs_api.Scope {
    const n = name orelse return .app_data;
    if (n.len == 0) return .app_data;
    return fs_api.Scope.fromName(n) catch error.UnknownScope;
}

fn scopeAvailable(env: Env, scope: fs_api.Scope) bool {
    for (env.available) |s| {
        if (s == scope) return true;
    }
    return false;
}

/// 与桌面 `fsAllowed` 同语义：app 私有 scope 默认放行，其余需 ACL 命中。
pub fn allowed(env: Env, scope: fs_api.Scope, rel: []const u8, alloc: Allocator) bool {
    if (scope.isAppPrivate()) return true;
    const res = fs_api.resourceString(alloc, scope, rel) catch return false;
    defer alloc.free(res);
    return env.acl.allowed(env.security_options, "fs", res);
}

/// 解析 scope 根并拼接相对路径。`scope` 不在 `available` 或根不可解析 →
/// `error.ScopeUnavailable`（与桌面「根目录解析失败」同一错误）。
fn resolvePath(env: Env, scope: fs_api.Scope, rel: []const u8, alloc: Allocator) ![]u8 {
    if (!scopeAvailable(env, scope)) {
        log.print("[fs] scope '{s}' has no path model on this platform", .{scope.name()});
        return error.ScopeUnavailable;
    }
    const root = env.resolve_root(env.ctx, alloc, scope) orelse {
        log.print("[fs] scope '{s}' root unavailable", .{scope.name()});
        return error.ScopeUnavailable;
    };
    defer alloc.free(root);
    return fs_api.joinChecked(alloc, root, rel);
}

// ---------------------------------------------------------------------------
// 底层 IO
// ---------------------------------------------------------------------------

fn readFile(env: Env, path: []const u8, max: usize) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(sharedIo(), path, env.alloc, .limited(max)) catch |err| switch (err) {
        error.FileNotFound => error.FileNotFound,
        else => error.ReadFailed,
    };
}

fn writeFile(path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(path)) |dir| {
        std.Io.Dir.cwd().createDirPath(sharedIo(), dir) catch {};
    }
    try std.Io.Dir.cwd().writeFile(sharedIo(), .{ .sub_path = path, .data = data });
}

/// append = 读旧 + 拼接 + 整写（与 Linux `fsAppendFile` 同实现，不依赖 O_APPEND）。
fn appendFile(env: Env, path: []const u8, data: []const u8) !void {
    const old = readFile(env, path, env.limits.max_read) catch "";
    defer if (old.len > 0) env.alloc.free(old);
    const merged = try std.mem.concat(env.alloc, u8, &.{ old, data });
    defer env.alloc.free(merged);
    try writeFile(path, merged);
}

fn fileSizeOf(path: []const u8) ?u64 {
    const st = std.Io.Dir.cwd().statFile(sharedIo(), path, .{}) catch return null;
    return st.size;
}

fn deleteTree(path: []const u8) bool {
    std.Io.Dir.cwd().deleteTree(sharedIo(), path) catch return false;
    return true;
}

/// stat JSON（形状与 Windows / Linux 同构）。`created` 无 birth time 通道，恒 0；
/// `modified` 取 `Stat.mtime`（Linux 侧历史实现恒 0，本模块给真实值——字段形状不变）。
fn statJson(alloc: Allocator, path: []const u8) ?[]u8 {
    const st = std.Io.Dir.cwd().statFile(sharedIo(), path, .{}) catch return null;
    return std.fmt.allocPrint(
        alloc,
        "{{\"dir\":{s},\"size\":{d},\"modified\":{d},\"created\":{d},\"attributes\":{d}}}",
        .{
            if (st.kind == .directory) "true" else "false",
            st.size,
            st.mtime.toMilliseconds(),
            0,
            @backingInt(st.kind),
        },
    ) catch null;
}

/// readDir JSON：`[{name, dir, size}]`（形状与 Windows / Linux 一致）。
fn listDirJson(env: Env, alloc: Allocator, path: []const u8) ![]u8 {
    var dir = std.Io.Dir.cwd().openDir(sharedIo(), path, .{ .iterate = true }) catch return error.FileNotFound;
    defer dir.close(sharedIo());
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.append(alloc, '[');
    var it = dir.iterate();
    var first = true;
    while (it.next(sharedIo()) catch null) |entry| {
        if (std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) continue;
        if (!first) try out.append(alloc, ',');
        first = false;
        const is_dir = entry.kind == .directory;
        var size: u64 = 0;
        if (!is_dir) {
            const full = std.fmt.allocPrint(env.alloc, "{s}/{s}", .{ path, entry.name }) catch continue;
            defer env.alloc.free(full);
            size = fileSizeOf(full) orelse 0;
        }
        const name_json = try std.json.Stringify.valueAlloc(alloc, entry.name, .{});
        defer alloc.free(name_json);
        const chunk = try std.fmt.allocPrint(alloc, "{{\"name\":{s},\"dir\":{},\"size\":{d}}}", .{ name_json, is_dir, size });
        defer alloc.free(chunk);
        try out.appendSlice(alloc, chunk);
    }
    try out.append(alloc, ']');
    return out.toOwnedSlice(alloc);
}

// ---------------------------------------------------------------------------
// 复合操作
// ---------------------------------------------------------------------------

fn writeOp(env: Env, w: system_api.FsWrite, append: bool, alloc: Allocator) !system_api.Result {
    const scope = try scopeOf(w.scope);
    if (!allowed(env, scope, w.path, alloc)) return error.PermissionDenied;
    if (w.data.len > env.limits.max_write) return error.FileTooLarge;
    const path = try resolvePath(env, scope, w.path, alloc);
    defer alloc.free(path);
    if (append) {
        appendFile(env, path, w.data) catch return error.WriteFailed;
    } else {
        writeFile(path, w.data) catch return error.WriteFailed;
    }
    log.print("[fs] {s} {d} bytes -> {s}/{s}", .{
        if (append) "appended" else "wrote", w.data.len, scope.name(), w.path,
    });
    return .{ .ok = true };
}

/// rename / copy 共用（与 Linux `fsTransferOp` 同语义：源与目标各自过 ACL）。
fn transferOp(env: Env, m: system_api.FsMove, is_copy: bool, alloc: Allocator) !system_api.Result {
    const from_scope = try scopeOf(m.scope);
    const to_scope = try scopeOf(m.to_scope orelse m.scope);
    if (!allowed(env, from_scope, m.from, alloc)) return error.PermissionDenied;
    if (!allowed(env, to_scope, m.to, alloc)) return error.PermissionDenied;
    const from = try resolvePath(env, from_scope, m.from, alloc);
    defer alloc.free(from);
    const to = try resolvePath(env, to_scope, m.to, alloc);
    defer alloc.free(to);
    if (std.fs.path.dirname(to)) |dir| {
        std.Io.Dir.cwd().createDirPath(sharedIo(), dir) catch {};
    }
    if (is_copy) {
        const data = readFile(env, from, env.limits.max_read) catch return error.CopyFailed;
        defer env.alloc.free(data);
        writeFile(to, data) catch return error.CopyFailed;
    } else {
        std.Io.Dir.renameAbsolute(from, to, sharedIo()) catch return error.RenameFailed;
    }
    return .{ .ok = true };
}

/// 单目标操作（exists / remove / mkdir / remove_dir / read_dir / stat）共用的前置：
/// scope 解析 + ACL + 路径拼接。
fn targetOp(env: Env, scope_name: ?[]const u8, rel: []const u8, alloc: Allocator) ![]u8 {
    const scope = try scopeOf(scope_name);
    if (!allowed(env, scope, rel, alloc)) return error.PermissionDenied;
    return resolvePath(env, scope, rel, alloc);
}

// ---------------------------------------------------------------------------
// 入口
// ---------------------------------------------------------------------------

/// 幂等创建所有可用 scope 根。首次使用 fs 前调用一次（移动端 Library/Caches、
/// shared_prefs 等目录不会自动存在）。失败仅记日志——根不可用时对应 scope 的
/// 操作仍按 `ScopeUnavailable` 处理，不影响其它 scope。
pub fn ensureRoots(env: Env) void {
    for (env.available) |sc| {
        const root = env.resolve_root(env.ctx, env.alloc, sc) orelse continue;
        defer env.alloc.free(root);
        std.Io.Dir.cwd().createDirPath(sharedIo(), root) catch |err| {
            log.print("[fs] scope '{s}' root not creatable: {s}", .{ sc.name(), @errorName(err) });
        };
    }
}

/// 与桌面 `runFsOp` 同语义。`alloc` 是调用方 allocator（结果 JSON 的所有权）。
pub fn runOp(env: Env, op: system_api.FsOp, alloc: Allocator) !system_api.Result {
    switch (op) {
        // 依赖平台事件封送 / 后台线程，本模块不提供（不做假实现）
        .watch, .unwatch, .read_stream => {
            log.print("[fs] watch/stream not available on this backend", .{});
            return switch (op) {
                .read_stream => error.FsStreamNotAvailable,
                else => error.FsWatchNotAvailable,
            };
        },
        .roots => {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            errdefer out.deinit(alloc);
            try out.append(alloc, '{');
            var first = true;
            for (env.available) |sc| {
                const r = env.resolve_root(env.ctx, alloc, sc) orelse continue;
                defer alloc.free(r);
                if (!first) try out.append(alloc, ',');
                first = false;
                try out.print(alloc, "\"{s}\":", .{sc.name()});
                const lit = try std.json.Stringify.valueAlloc(alloc, r, .{});
                defer alloc.free(lit);
                try out.appendSlice(alloc, lit);
            }
            try out.append(alloc, '}');
            return .{ .json = try out.toOwnedSlice(alloc) };
        },
        .read => |t| {
            const path = try targetOp(env, t.scope, t.path, alloc);
            defer alloc.free(path);
            const bytes = try readFile(env, path, env.limits.max_read);
            defer env.alloc.free(bytes);
            return .{ .json = try std.json.Stringify.valueAlloc(alloc, bytes, .{}) };
        },
        .write => |w| return writeOp(env, w, false, alloc),
        .append => |w| return writeOp(env, w, true, alloc),
        .rename => |m| return transferOp(env, m, false, alloc),
        .copy => |m| return transferOp(env, m, true, alloc),
        .exists => |t| {
            const path = try targetOp(env, t.scope, t.path, alloc);
            defer alloc.free(path);
            return .{ .ok = fileSizeOf(path) != null };
        },
        .remove => |t| {
            const path = try targetOp(env, t.scope, t.path, alloc);
            defer alloc.free(path);
            std.Io.Dir.cwd().deleteFile(sharedIo(), path) catch return .{ .ok = false };
            return .{ .ok = true };
        },
        .mkdir => |t| {
            const path = try targetOp(env, t.scope, t.path, alloc);
            defer alloc.free(path);
            std.Io.Dir.cwd().createDirPath(sharedIo(), path) catch return .{ .ok = false };
            return .{ .ok = true };
        },
        .remove_dir => |t| {
            const path = try targetOp(env, t.scope, t.path, alloc);
            defer alloc.free(path);
            return .{ .ok = deleteTree(path) };
        },
        .read_dir => |t| {
            const path = try targetOp(env, t.scope, t.path, alloc);
            defer alloc.free(path);
            return .{ .json = try listDirJson(env, alloc, path) };
        },
        .stat => |t| {
            const path = try targetOp(env, t.scope, t.path, alloc);
            defer alloc.free(path);
            return .{ .json = statJson(alloc, path) orelse return error.FileNotFound };
        },
    }
}

// ---------------------------------------------------------------------------
// 单测（纯逻辑：scope 解析 / ACL 判定 / 不可用 scope）
// ---------------------------------------------------------------------------

const testing = std.testing;

fn testRoot(_: *anyopaque, alloc: Allocator, scope: fs_api.Scope) ?[]u8 {
    // 只给 app 私有 scope 与 temp 造根，其余返回 null（模拟移动端边界）
    return switch (scope) {
        .app_data => alloc.dupe(u8, "/tmp/zilt-test/appData") catch null,
        .app_config => alloc.dupe(u8, "/tmp/zilt-test/appConfig") catch null,
        .app_cache => alloc.dupe(u8, "/tmp/zilt-test/appCache") catch null,
        .temp => alloc.dupe(u8, "/tmp/zilt-test/temp") catch null,
        else => null,
    };
}

fn testEnv(acl: *acl_store.Grants) Env {
    return .{
        .alloc = testing.allocator,
        .ctx = undefined,
        .resolve_root = testRoot,
        .available = &mobile_scopes,
        .acl = acl,
        .security_options = .{},
    };
}

fn noopRead(_: *anyopaque, _: Allocator, _: []const u8) ?[]u8 {
    return null;
}

fn noopWrite(_: *anyopaque, _: []const u8, _: []const u8) bool {
    return true;
}

test "fs_shared: scopeOf 默认 appData，未知 scope 报错" {
    try testing.expectEqual(fs_api.Scope.app_data, try scopeOf(null));
    try testing.expectEqual(fs_api.Scope.app_data, try scopeOf(""));
    try testing.expectEqual(fs_api.Scope.documents, try scopeOf("documents"));
    try testing.expectError(error.UnknownScope, scopeOf("nope"));
}

test "fs_shared: app 私有 scope 免 ACL，其余需授权" {
    var acl = acl_store.Grants.init(testing.allocator, .{ .ctx = undefined, .read_fn = noopRead, .write_fn = noopWrite }, null);
    defer acl.deinit();
    const env = testEnv(&acl);

    // app 私有：无需 capability 即放行
    try testing.expect(allowed(env, .app_data, "a.txt", testing.allocator));
    // 非私有且未启用 ACL（无 scopes、无 grants）→ aclEnforced=false → 放行
    try testing.expect(allowed(env, .documents, "a.txt", testing.allocator));

    // 启用 ACL 后，非私有 scope 未命中 → 拒绝
    var env2 = testEnv(&acl);
    env2.security_options = .{
        .capabilities = &.{.{ .name = "main", .scopes = &.{"fs:documents/**"} }},
    };
    try testing.expect(allowed(env2, .documents, "a.txt", testing.allocator));
    try testing.expect(!allowed(env2, .downloads, "a.txt", testing.allocator));
    // app 私有仍免检
    try testing.expect(allowed(env2, .app_data, "a.txt", testing.allocator));
}

test "fs_shared: 移动端边界——集合外 scope 报 ScopeUnavailable（不是 PermissionDenied）" {
    var acl = acl_store.Grants.init(testing.allocator, .{ .ctx = undefined, .read_fn = noopRead, .write_fn = noopWrite }, null);
    defer acl.deinit();
    const env = testEnv(&acl);

    // documents 不在 mobile_scopes → ScopeUnavailable
    try testing.expectError(
        error.ScopeUnavailable,
        runOp(env, .{ .exists = .{ .path = "a.txt", .scope = "documents" } }, testing.allocator),
    );
    // 逃逸路径优先被 joinChecked 拒（PathEscape）
    try testing.expectError(
        error.PathEscape,
        runOp(env, .{ .exists = .{ .path = "../escape.txt", .scope = "appData" } }, testing.allocator),
    );
    // 绝对路径同样被拒
    try testing.expectError(
        error.PathEscape,
        runOp(env, .{ .exists = .{ .path = "/etc/passwd", .scope = "appData" } }, testing.allocator),
    );
}

test "fs_shared: watch / read_stream 明确不可用（不做假实现）" {
    var acl = acl_store.Grants.init(testing.allocator, .{ .ctx = undefined, .read_fn = noopRead, .write_fn = noopWrite }, null);
    defer acl.deinit();
    const env = testEnv(&acl);

    try testing.expectError(
        error.FsWatchNotAvailable,
        runOp(env, .{ .unwatch = 1 }, testing.allocator),
    );
    try testing.expectError(
        error.FsStreamNotAvailable,
        runOp(env, .{ .read_stream = .{ .path = "a.bin", .scope = "appData", .chunk_size = 4096 } }, testing.allocator),
    );
}

test "fs_shared: roots 只列本平台可用 scope" {
    var acl = acl_store.Grants.init(testing.allocator, .{ .ctx = undefined, .read_fn = noopRead, .write_fn = noopWrite }, null);
    defer acl.deinit();
    const env = testEnv(&acl);

    const r = try runOp(env, .roots, testing.allocator);
    defer testing.allocator.free(r.json);
    // 四个移动端 scope 都在，且不含 documents
    try testing.expect(std.mem.indexOf(u8, r.json, "\"appData\"") != null);
    try testing.expect(std.mem.indexOf(u8, r.json, "\"temp\"") != null);
    try testing.expect(std.mem.indexOf(u8, r.json, "\"documents\"") == null);
}
