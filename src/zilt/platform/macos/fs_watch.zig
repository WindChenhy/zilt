//! macOS 目录监视（v0.10.6）：kqueue + 逐目录事件 + 树扫描 diff。
//!
//! **为什么不是 FSEvents**：FSEvents 是 C 回调 API，但要用 `FSEventStreamSetDispatchQueue`
//! 或 CFRunLoop 驱动，会把 CoreFoundation / libdispatch 拉进依赖面；本仓库走「只用
//! libc + AppKit」的路线，因此选 kqueue。
//!
//! **语义差异（如实记录）**：kqueue 的 `EVFILT_VNODE` 只告诉你「这个目录有变化」，
//! 不告诉你是哪个文件、是新建还是删除。为了对齐 Linux inotify / Windows
//! ReadDirectoryChangesW 的 **per-path** 事件（`added` / `modified` / `removed`），
//! 本模块在事件到达时**重扫该目录**并与快照 diff：
//!   - 新增条目 → `added`；mtime/size 变化 → `modified`；消失 → `removed`
//!   - v1.0.1-d：同一次重扫里「消失的旧路径」与「新增的新路径」若 **inode 相同且类型相同**，
//!     配对为 `renamed_old` + `renamed_new`（对齐 Linux inotify MOVED_FROM/MOVED_TO）
//!   - 目录本身增删按相对路径上报，并对新目录补挂 watch（recursive 时）
//!
//! 每个被监视目录一个 fd（`O_EVTONLY`）挂 `EVFILT_VNODE`；递归时启动即遍历补挂，
//! 运行期新目录在重扫时补挂。事件回调在**监视线程**触发，宿主自行封送到 UI 线程。

const std = @import("std");
const builtin = @import("builtin");
const log = @import("../../log.zig");
const sys = @import("../../sys.zig");

const Allocator = std.mem.Allocator;

/// 本模块的惰性线程同步 Io（目录遍历/stat 用）。
var g_io: std.Io.Threaded = undefined;
var g_io_ready = false;
fn moduleIo() std.Io {
    if (!g_io_ready) {
        g_io = .init(std.heap.page_allocator, .{});
        g_io_ready = true;
    }
    return g_io.io();
}

// ---- kqueue 常量（<sys/event.h>；std.c 未完整导出，这里自持）----
const Kevent = extern struct {
    ident: usize,
    filter: i16,
    flags: u16,
    fflags: u32,
    data: isize,
    udata: ?*anyopaque,
};

const Timespec = extern struct { sec: c_long, nsec: c_long };

extern "c" fn kqueue() c_int;
/// O_EVTONLY 打开（std.c.open 在 0.17 要求 O 结构体，这里直接用原生 open 以便传
/// darwin 特有的 0x8000；不设 O_CLOEXEC 之外的副作用）。
extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
extern "c" fn kevent(
    kq: c_int,
    change: ?[*]const Kevent,
    nchange: c_int,
    events: ?[*]Kevent,
    nevents: c_int,
    timeout: ?*const Timespec,
) c_int;

const EV_ADD: u16 = 0x0001;
const EV_CLEAR: u16 = 0x0020;
const EVFILT_VNODE: i16 = -4;
// <sys/event.h>（darwin）：NOTE_DELETE=0x1 / NOTE_WRITE=0x2 / NOTE_EXTEND=0x4 /
// NOTE_ATTRIB=0x8 / NOTE_LINK=0x10 / NOTE_RENAME=0x20 / NOTE_REVOKE=0x40
const NOTE_DELETE: u32 = 0x0001;
const NOTE_WRITE: u32 = 0x0002;
const NOTE_EXTEND: u32 = 0x0004;
const NOTE_RENAME: u32 = 0x0020;
const O_EVTONLY: c_int = 0x8000;

/// 目录事件掩码：写入/扩展/删除/改名。
const VNODE_MASK: u32 = NOTE_WRITE | NOTE_EXTEND | NOTE_DELETE | NOTE_RENAME;

/// 事件动作名（与 Linux / Windows payload 对齐）。
pub const action_added = "added";
pub const action_removed = "removed";
pub const action_modified = "modified";
pub const action_renamed_old = "renamed_old";
pub const action_renamed_new = "renamed_new";

/// 一个被监视目录。
const DirWatch = struct {
    fd: c_int,
    /// 绝对路径（kqueue ident = fd，用于回查目录）
    abs: []u8,
    /// 相对根的目录路径（"" = 根）
    rel: []u8,
};

/// 快照条目（文件/目录都记；目录只用于「新增目录 → 补挂 watch」）。
/// v1.0.1-d：inode 用于同一次 diff 内把 delete+create 配对为 rename。
const Entry = struct {
    mtime_ms: i64,
    size: u64,
    is_dir: bool,
    inode: u64 = 0,
};

pub const Watch = struct {
    id: i64,
    alloc: Allocator,
    root: []u8,
    recursive: bool,
    kq: c_int,
    dirs: std.ArrayListUnmanaged(DirWatch) = .empty,
    /// 相对路径 → 快照（仅监视线程/spawn 前访问）
    snap: std.StringHashMapUnmanaged(Entry) = .empty,
    stopping: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    thread: ?std.Thread = null,
    on_event: *const fn (ctx: ?*anyopaque, id: i64, action: []const u8, path: []const u8) void,
    ctx: ?*anyopaque,

    fn emit(self: *Watch, action: []const u8, rel: []const u8) void {
        self.on_event(self.ctx, self.id, action, rel);
    }

    fn joinEmit(self: *Watch, action: []const u8, dir_rel: []const u8, name: []const u8) void {
        if (dir_rel.len == 0) return self.emit(action, name);
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const joined = std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir_rel, name }) catch return;
        self.emit(action, joined);
    }

    /// 打开目录并挂 EVFILT_VNODE（已挂过则跳过）。返回 false = 跳过/失败。
    fn addDir(self: *Watch, abs: []const u8, rel: []const u8) bool {
        for (self.dirs.items) |d| {
            if (std.mem.eql(u8, d.abs, abs)) return false;
        }
        const abs_z = self.alloc.allocSentinel(u8, abs.len, 0) catch return false;
        defer self.alloc.free(abs_z);
        @memcpy(abs_z[0..abs.len], abs);
        const fd = open(abs_z.ptr, O_EVTONLY);
        if (fd < 0) return false;
        errdefer _ = std.c.close(fd);

        var changes = [_]Kevent{.{
            .ident = @intCast(fd),
            .filter = EVFILT_VNODE,
            .flags = EV_ADD | EV_CLEAR,
            .fflags = VNODE_MASK,
            .data = 0,
            .udata = null,
        }};
        if (kevent(self.kq, &changes, 1, null, 0, null) < 0) return false;

        const abs_copy = self.alloc.dupe(u8, abs) catch return false;
        errdefer self.alloc.free(abs_copy);
        const rel_copy = self.alloc.dupe(u8, rel) catch return false;
        self.dirs.append(self.alloc, .{ .fd = fd, .abs = abs_copy, .rel = rel_copy }) catch {
            self.alloc.free(rel_copy);
            return false;
        };
        return true;
    }

    /// 扫描一个目录（非递归，只取直接子项），写进 `out`（元素 rel 为相对根路径）。
    fn scanDir(self: *Watch, out: *std.ArrayListUnmanaged(ScanEntry), dir_abs: []const u8, dir_rel: []const u8) void {
        var dir = std.Io.Dir.cwd().openDir(moduleIo(), dir_abs, .{ .iterate = true }) catch return;
        defer dir.close(moduleIo());
        var it = dir.iterate();
        while (it.next(moduleIo()) catch null) |e| {
            if (std.mem.eql(u8, e.name, ".") or std.mem.eql(u8, e.name, "..")) continue;
            const rel = if (dir_rel.len == 0)
                self.alloc.dupe(u8, e.name) catch continue
            else
                std.fmt.allocPrint(self.alloc, "{s}/{s}", .{ dir_rel, e.name }) catch continue;
            const abs = std.fmt.allocPrint(self.alloc, "{s}/{s}", .{ dir_abs, e.name }) catch {
                self.alloc.free(rel);
                continue;
            };
            const st = std.Io.Dir.cwd().statFile(moduleIo(), abs, .{}) catch {
                self.alloc.free(rel);
                self.alloc.free(abs);
                continue;
            };
            const is_dir = st.kind == .directory;
            out.append(self.alloc, .{
                .rel = rel,
                .abs = abs,
                .mtime_ms = st.mtime.toMilliseconds(),
                .size = st.size,
                .is_dir = is_dir,
                .inode = @intCast(st.inode),
            }) catch {
                self.alloc.free(rel);
                self.alloc.free(abs);
            };
        }
    }

    /// 对某个目录做「扫描 → diff → 发事件 → 更新快照」，并在 recursive 时补挂新目录。
    /// v1.0.1-d：同一批 diff 内按 inode 配对 rename（renamed_old + renamed_new）。
    fn rescan(self: *Watch, dir_abs: []const u8, dir_rel: []const u8) void {
        var scans: std.ArrayListUnmanaged(ScanEntry) = .empty;
        defer {
            for (scans.items) |s| {
                self.alloc.free(s.rel);
                self.alloc.free(s.abs);
            }
            scans.deinit(self.alloc);
        }
        self.scanDir(&scans, dir_abs, dir_rel);

        // 1) 先找出快照里消失的直接子项（rename 配对需要旧 inode）
        var removed: std.ArrayListUnmanaged([]u8) = .empty;
        defer {
            for (removed.items) |k| self.alloc.free(k);
            removed.deinit(self.alloc);
        }
        {
            var it = self.snap.iterator();
            while (it.next()) |kv| {
                const key = kv.key_ptr.*;
                const parent = std.fs.path.dirname(key) orelse "";
                if (!std.mem.eql(u8, parent, dir_rel)) continue;
                var seen = false;
                for (scans.items) |s| {
                    if (std.mem.eql(u8, s.rel, key)) {
                        seen = true;
                        break;
                    }
                }
                if (!seen) {
                    const copy = self.alloc.dupe(u8, key) catch continue;
                    removed.append(self.alloc, copy) catch self.alloc.free(copy);
                }
            }
        }
        const consumed: ?[]bool = self.alloc.alloc(bool, scans.items.len) catch null;
        defer if (consumed) |c| self.alloc.free(c);
        if (consumed) |c| @memset(c, false);

        // 2) 重命名配对：同 inode（非 0）且同类型，目标路径为本次新建
        if (consumed) |c| {
            for (removed.items) |old_key| {
                const old_entry = self.snap.get(old_key) orelse continue;
                if (old_entry.inode == 0) continue;
                for (scans.items, 0..) |s, idx| {
                    if (c[idx]) continue;
                    if (s.inode != old_entry.inode or s.is_dir != old_entry.is_dir) continue;
                    if (self.snap.get(s.rel) != null) continue;
                    c[idx] = true;
                    self.joinEmit(action_renamed_old, "", old_key);
                    self.joinEmit(action_renamed_new, "", s.rel);
                    if (s.is_dir and self.recursive) _ = self.addDir(s.abs, s.rel);
                    const removed_kv = self.snap.fetchRemove(old_key) orelse break;
                    self.alloc.free(removed_kv.key);
                    const gop = self.snap.getOrPut(self.alloc, s.rel) catch break;
                    if (gop.found_existing) {
                        self.alloc.free(gop.key_ptr.*);
                    } else {
                        gop.key_ptr.* = self.alloc.dupe(u8, s.rel) catch {
                            _ = self.snap.remove(s.rel);
                            break;
                        };
                    }
                    gop.value_ptr.* = .{ .mtime_ms = s.mtime_ms, .size = s.size, .is_dir = s.is_dir, .inode = s.inode };
                    break;
                }
            }
        }

        // 3) 其余新增 / 修改（跳过已作为 rename 目标消费的扫描项）
        for (scans.items, 0..) |s, idx| {
            if (consumed) |c| {
                if (c[idx]) continue;
            }
            const gop = self.snap.getOrPut(self.alloc, s.rel) catch continue;
            if (!gop.found_existing) {
                gop.key_ptr.* = self.alloc.dupe(u8, s.rel) catch {
                    _ = self.snap.remove(s.rel);
                    continue;
                };
                gop.value_ptr.* = .{ .mtime_ms = s.mtime_ms, .size = s.size, .is_dir = s.is_dir, .inode = s.inode };
                // 新目录：递归时补挂 watch（其内容由后续事件驱动）
                if (s.is_dir and self.recursive) {
                    const rel = gop.key_ptr.*;
                    _ = self.addDir(s.abs, rel);
                }
                self.joinEmit(action_added, "", s.rel);
            } else if (gop.value_ptr.mtime_ms != s.mtime_ms or gop.value_ptr.size != s.size) {
                gop.value_ptr.* = .{ .mtime_ms = s.mtime_ms, .size = s.size, .is_dir = s.is_dir, .inode = s.inode };
                self.joinEmit(action_modified, "", s.rel);
            }
        }

        // 4) 仍未配对的消失条目 → removed
        for (removed.items) |key| {
            const owned = self.snap.fetchRemove(key) orelse continue;
            self.joinEmit(action_removed, "", key);
            self.alloc.free(owned.key);
            // 被删目录 → 关掉它的 fd（仍挂在 dirs 里的按 rel 匹配）
            if (owned.value.is_dir) self.dropDir(key);
        }
    }

    fn dropDir(self: *Watch, rel: []const u8) void {
        var i: usize = 0;
        while (i < self.dirs.items.len) {
            if (!std.mem.eql(u8, self.dirs.items[i].rel, rel)) {
                i += 1;
                continue;
            }
            const d = self.dirs.swapRemove(i);
            var changes = [_]Kevent{.{
                .ident = @intCast(d.fd),
                .filter = EVFILT_VNODE,
                .flags = 0x0002, // EV_DELETE
                .fflags = 0,
                .data = 0,
                .udata = null,
            }};
            _ = kevent(self.kq, &changes, 1, null, 0, null);
            _ = std.c.close(d.fd);
            self.alloc.free(d.abs);
            self.alloc.free(d.rel);
        }
    }

    fn run(self: *Watch) void {
        var events: [8]Kevent = undefined;
        while (!self.stopping.load(.acquire)) {
            // 200ms 轮询超时：kqueue 没有 kqueuefd 级的「关闭即醒」，超时循环足够
            // （stop 延迟 ≤200ms，事件本身仍是即时唤醒）。
            var ts = Timespec{ .sec = 0, .nsec = 200 * std.time.ns_per_ms };
            const n = kevent(self.kq, null, 0, &events, events.len, &ts);
            if (n <= 0) continue;
            for (events[0..@intCast(n)]) |ev| {
                // 找到触发目录
                for (self.dirs.items) |d| {
                    if (d.fd != @as(c_int, @intCast(ev.ident))) continue;
                    self.rescan(d.abs, d.rel);
                    break;
                }
            }
        }
    }
};

const ScanEntry = struct {
    rel: []u8,
    abs: []u8,
    mtime_ms: i64,
    size: u64,
    is_dir: bool,
    inode: u64 = 0,
};

/// 启动监视（线程随 start 创建）。
pub fn start(
    alloc: Allocator,
    id: i64,
    root_abs: []const u8,
    recursive: bool,
    on_event: *const fn (ctx: ?*anyopaque, id: i64, action: []const u8, path: []const u8) void,
    ctx: ?*anyopaque,
) !*Watch {
    const kq = kqueue();
    if (kq < 0) return error.KqueueUnavailable;
    errdefer _ = std.c.close(kq);

    // 根必须存在，否则明确报 FileNotFound（与 Linux 一致）
    _ = std.Io.Dir.cwd().statFile(moduleIo(), root_abs, .{}) catch return error.FileNotFound;

    const w = try alloc.create(Watch);
    errdefer alloc.destroy(w);
    const root = try alloc.dupe(u8, root_abs);
    errdefer alloc.free(root);
    w.* = .{
        .id = id,
        .alloc = alloc,
        .root = root,
        .recursive = recursive,
        .kq = kq,
        .on_event = on_event,
        .ctx = ctx,
    };

    if (!w.addDir(root_abs, "")) return error.KqueueUnavailable;
    w.rescan(root_abs, "");

    w.thread = std.Thread.spawn(.{ .stack_size = sys.threadStackSize(256 * 1024) }, Watch.run, .{w}) catch |e| {
        cleanup(w);
        return e;
    };
    return w;
}

fn cleanup(w: *Watch) void {
    var i: usize = 0;
    while (i < w.dirs.items.len) : (i += 1) {
        const d = w.dirs.items[i];
        _ = std.c.close(d.fd);
        w.alloc.free(d.abs);
        w.alloc.free(d.rel);
    }
    w.dirs.deinit(w.alloc);
    var it = w.snap.iterator();
    while (it.next()) |kv| w.alloc.free(kv.key_ptr.*);
    w.snap.deinit(w.alloc);
    w.alloc.free(w.root);
}

/// 停止并释放（置标志 → join → 清理）。幂等。
pub fn stop(w: *Watch) void {
    w.stopping.store(true, .release);
    if (w.thread) |t| {
        t.join();
        w.thread = null;
    }
    _ = std.c.close(w.kq);
    const alloc = w.alloc;
    cleanup(w);
    alloc.destroy(w);
    log.print("[fs] watch stopped", .{});
}

// ---------------------------------------------------------------------------
// 测试：diff 语义（纯逻辑，可在任意平台跑）
// ---------------------------------------------------------------------------

const testing = std.testing;

fn testDiff(
    snap: *std.StringHashMapUnmanaged(Entry),
    alloc: Allocator,
    dir_rel: []const u8,
    scans: []const ScanEntry,
    out: *std.ArrayListUnmanaged([]const u8),
) !void {
    // 与 rescan 同一套 diff：先收集消失项 → inode 配对 rename → 新增/修改 → 剩余删除
    var removed: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (removed.items) |k| alloc.free(k);
        removed.deinit(alloc);
    }
    var it0 = snap.iterator();
    while (it0.next()) |kv| {
        const key = kv.key_ptr.*;
        const parent = std.fs.path.dirname(key) orelse "";
        if (!std.mem.eql(u8, parent, dir_rel)) continue;
        var seen = false;
        for (scans) |s| {
            if (std.mem.eql(u8, s.rel, key)) {
                seen = true;
                break;
            }
        }
        if (!seen) try removed.append(alloc, try alloc.dupe(u8, key));
    }
    const consumed = try alloc.alloc(bool, scans.len);
    defer alloc.free(consumed);
    @memset(consumed, false);
    for (removed.items) |old_key| {
        const old_entry = snap.get(old_key) orelse continue;
        if (old_entry.inode == 0) continue;
        for (scans, 0..) |s, idx| {
            if (consumed[idx]) continue;
            if (s.inode != old_entry.inode or s.is_dir != old_entry.is_dir) continue;
            if (snap.get(s.rel) != null) continue;
            consumed[idx] = true;
            try out.append(alloc, try std.fmt.allocPrint(alloc, "renamed_old:{s}", .{old_key}));
            try out.append(alloc, try std.fmt.allocPrint(alloc, "renamed_new:{s}", .{s.rel}));
            const removed_kv = snap.fetchRemove(old_key) orelse break;
            alloc.free(removed_kv.key);
            const gop = try snap.getOrPut(alloc, s.rel);
            if (!gop.found_existing) gop.key_ptr.* = try alloc.dupe(u8, s.rel);
            gop.value_ptr.* = .{ .mtime_ms = s.mtime_ms, .size = s.size, .is_dir = s.is_dir, .inode = s.inode };
            break;
        }
    }
    for (scans, 0..) |s, idx| {
        if (consumed[idx]) continue;
        const gop = try snap.getOrPut(alloc, s.rel);
        if (!gop.found_existing) {
            gop.key_ptr.* = try alloc.dupe(u8, s.rel);
            gop.value_ptr.* = .{ .mtime_ms = s.mtime_ms, .size = s.size, .is_dir = s.is_dir, .inode = s.inode };
            try out.append(alloc, try std.fmt.allocPrint(alloc, "added:{s}", .{s.rel}));
        } else if (gop.value_ptr.mtime_ms != s.mtime_ms or gop.value_ptr.size != s.size) {
            gop.value_ptr.* = .{ .mtime_ms = s.mtime_ms, .size = s.size, .is_dir = s.is_dir, .inode = s.inode };
            try out.append(alloc, try std.fmt.allocPrint(alloc, "modified:{s}", .{s.rel}));
        }
    }
    for (removed.items) |key| {
        const owned = snap.fetchRemove(key) orelse continue;
        try out.append(alloc, try std.fmt.allocPrint(alloc, "removed:{s}", .{owned.key}));
        alloc.free(owned.key);
    }
}

fn scan(rel: []const u8, mtime: i64, size: u64) ScanEntry {
    return .{ .rel = @constCast(rel), .abs = @constCast(rel), .mtime_ms = mtime, .size = size, .is_dir = false };
}

test "fs_watch(macos): diff 产出 added/modified/removed" {
    var snap: std.StringHashMapUnmanaged(Entry) = .empty;
    defer {
        var it = snap.iterator();
        while (it.next()) |kv| testing.allocator.free(kv.key_ptr.*);
        snap.deinit(testing.allocator);
    }
    var out: std.ArrayListUnmanaged([]const u8) = .empty;
    defer {
        for (out.items) |s| testing.allocator.free(s);
        out.deinit(testing.allocator);
    }

    // 第一次扫描：两个文件都是新增
    var first = [_]ScanEntry{ scan("a.txt", 100, 10), scan("b.txt", 200, 20) };
    try testDiff(&snap, testing.allocator, "", &first, &out);
    try testing.expectEqual(@as(usize, 2), out.items.len);

    // 第二次：a 改 mtime、b 消失、c 新增
    // clearRetainingCapacity 只清长度不释放元素，先逐条 free 再复用容量。
    for (out.items) |s| testing.allocator.free(s);
    out.clearRetainingCapacity();
    var second = [_]ScanEntry{ scan("a.txt", 101, 10), scan("c.txt", 300, 30) };
    try testDiff(&snap, testing.allocator, "", &second, &out);
    // 顺序：修改 a → 新增 c → 删除 b（快照迭代顺序决定后两者，这里只校验集合）
    try testing.expectEqual(@as(usize, 3), out.items.len);
    var has_mod = false;
    var has_added = false;
    var has_removed = false;
    for (out.items) |s| {
        if (std.mem.eql(u8, s, "modified:a.txt")) has_mod = true;
        if (std.mem.eql(u8, s, "added:c.txt")) has_added = true;
        if (std.mem.eql(u8, s, "removed:b.txt")) has_removed = true;
    }
    try testing.expect(has_mod and has_added and has_removed);

    // 子目录条目不参与父目录的删除判定
    for (out.items) |s| testing.allocator.free(s);
    out.clearRetainingCapacity();
    var third = [_]ScanEntry{scan("sub/x.txt", 400, 40)};
    try testDiff(&snap, testing.allocator, "sub", &third, &out);
    try testing.expectEqual(@as(usize, 1), out.items.len);
    try testing.expectEqualStrings("added:sub/x.txt", out.items[0]);
}

test "fs_watch(macos): v1.0.1-d 同 inode 消失+新增配对为 renamed_old/renamed_new" {
    var snap: std.StringHashMapUnmanaged(Entry) = .empty;
    defer {
        var it = snap.iterator();
        while (it.next()) |kv| testing.allocator.free(kv.key_ptr.*);
        snap.deinit(testing.allocator);
    }
    var out: std.ArrayListUnmanaged([]const u8) = .empty;
    defer {
        for (out.items) |s| testing.allocator.free(s);
        out.deinit(testing.allocator);
    }

    // 首次：old.txt(inode=7) 与 keep.txt(inode=9)
    var first = [_]ScanEntry{ scan("old.txt", 100, 10), scan("keep.txt", 200, 20) };
    first[0].inode = 7;
    first[1].inode = 9;
    try testDiff(&snap, testing.allocator, "", &first, &out);
    for (out.items) |s| testing.allocator.free(s);
    out.clearRetainingCapacity();

    // 第二次：old.txt → new.txt（同 inode 7），keep.txt 不变
    var second = [_]ScanEntry{ scan("new.txt", 100, 10), scan("keep.txt", 200, 20) };
    second[0].inode = 7;
    second[1].inode = 9;
    try testDiff(&snap, testing.allocator, "", &second, &out);
    try testing.expectEqual(@as(usize, 2), out.items.len);
    try testing.expectEqualStrings("renamed_old:old.txt", out.items[0]);
    try testing.expectEqualStrings("renamed_new:new.txt", out.items[1]);
    // 快照：旧键已移除，新键存在且带 inode
    try testing.expect(snap.get("old.txt") == null);
    try testing.expectEqual(@as(u64, 7), snap.get("new.txt").?.inode);

    // 第三次：同 inode 但类型不同（目录 vs 文件）不配对 → removed + added
    for (out.items) |s| testing.allocator.free(s);
    out.clearRetainingCapacity();
    var third = [_]ScanEntry{ scan("dir_or_file", 100, 10), scan("keep.txt", 200, 20) };
    third[0].inode = 7;
    third[0].is_dir = true;
    third[1].inode = 9;
    try testDiff(&snap, testing.allocator, "", &third, &out);
    try testing.expectEqual(@as(usize, 2), out.items.len);
    var has_old = false;
    var has_new = false;
    for (out.items) |s| {
        if (std.mem.eql(u8, s, "removed:new.txt")) has_old = true;
        if (std.mem.eql(u8, s, "added:dir_or_file")) has_new = true;
    }
    try testing.expect(has_old and has_new);
}
