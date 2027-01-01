//! v0.7.7：插件分发锁文件（`plugins.lock.json`）+ 树哈希（docs/ZILT.md §4.7）。
//!
//! 目的：让「装了什么、从哪来、内容有没有被改、权限有没有漂移」可复现、可审计。
//!
//! 树哈希规范（R-0.7.7a：防跨平台漂移，写死不可协商）：
//!   - 相对路径统一 `/` 分隔，按**字节序**排序；
//!   - 排除 `.git/`、`node_modules/`、`plugins.lock.json` 自身；
//!   - 符号链接**拒绝**（`error.SymlinkInTree`）——链接目标不进哈希，
//!     否则同一棵树在 Windows/Linux 上哈希不同；
//!   - 每个文件：`path\0sha256hex\0` 依次喂入外层 sha256，输出 hex。
//!
//! 纯逻辑之外只有文件 IO（Io.Dir），无平台 API 依赖——三平台单测同跑。

const std = @import("std");
const Io = std.Io;

pub const Sha256 = std.crypto.hash.sha2.Sha256;

/// 单文件哈希上限：插件目录里出现 >64 MiB 单文件视为异常（防哈希期 OOM）。
pub const MAX_FILE_BYTES: usize = 64 * 1024 * 1024;

pub const Error = error{
    SymlinkInTree,
    FileTooLarge,
    ReadFailed,
    OutOfMemory,
};

/// 一个插件在 lock 里的记录（字段与 DESIGN §1.1 的 JSON 一一对应）。
pub const Plugin = struct {
    name: []const u8,
    /// 相对项目根（永远 `/` 分隔）
    dir: []const u8,
    /// 来源：git URL / 本地路径 / registry 的 repo
    source: []const u8 = "",
    /// 解析后的 git rev（registry 安装时为版本标签）
    rev: []const u8 = "",
    manifest_sha256: []const u8 = "",
    tree_sha256: []const u8 = "",
    permissions: Perms = .{},
    installed_at: []const u8 = "",
    /// v0.13.0：安装时版本号（用于 update 防降级）与 registry 来源摘要；空 = 非 registry 安装或旧 lock。
    version: []const u8 = "",
    registry: []const u8 = "",
    /// 安装时所用 registry JSON 原始字节 sha256（hex）。
    registry_sha256: []const u8 = "",
    /// 验签命中的 ed25519 公钥指纹（sha256(pubkey) 前 8 字节 hex）；未验签为空。
    registry_key: []const u8 = "",
    /// 安装/更新约束（如 `^1.0.0`），`plugin update` 默认在约束内升级。
    constraint: []const u8 = "",
    /// 预编译 targets 安装可选字段（非空才写）：命中平台标识与压缩包 sha256；树哈希语义不变。
    target: []const u8 = "",
    archive_sha256: []const u8 = "",
};

pub const Perms = struct {
    fs: []const []const u8 = &.{},
    http: []const []const u8 = &.{},
};

pub const Lock = struct {
    version: u32 = 1,
    plugins: []const Plugin = &.{},
};

pub const empty: Lock = .{};

// ---------------------------------------------------------------------------
// 哈希
// ---------------------------------------------------------------------------

/// 单文件 sha256（hex，小写）。
pub fn hashFile(io: Io, alloc: std.mem.Allocator, dir: Io.Dir, rel: []const u8) Error![]u8 {
    var file = dir.openFile(io, rel, .{}) catch return error.ReadFailed;
    defer file.close(io);
    var rbuf: [64 * 1024]u8 = undefined;
    var rd = file.reader(io, &rbuf);
    var hasher = Sha256.init(.{});
    var total: usize = 0;
    while (true) {
        const n = rd.interface.readSliceShort(&rbuf) catch return error.ReadFailed;
        if (n == 0) break;
        total += n;
        if (total > MAX_FILE_BYTES) return error.FileTooLarge;
        hasher.update(rbuf[0..n]);
    }
    return hexAlloc(alloc, &hasher.finalResult());
}

/// 树哈希（root 目录句柄）。
pub fn treeHash(io: Io, alloc: std.mem.Allocator, dir: Io.Dir) Error![]u8 {
    var walker = dir.walk(alloc) catch return error.ReadFailed;
    defer walker.deinit();

    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    defer {
        for (paths.items) |p| alloc.free(p);
        paths.deinit(alloc);
    }
    while (walker.next(io) catch return error.ReadFailed) |entry| {
        if (entry.kind == .sym_link) return error.SymlinkInTree;
        if (entry.kind != .file) continue;
        if (excluded(entry.path)) continue;
        const norm = try normalize(alloc, entry.path);
        paths.append(alloc, norm) catch {
            alloc.free(norm);
            return error.OutOfMemory;
        };
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);

    var hasher = Sha256.init(.{});
    for (paths.items) |p| {
        const h = try hashFile(io, alloc, dir, p);
        defer alloc.free(h);
        hasher.update(p);
        hasher.update("\x00");
        hasher.update(h);
        hasher.update("\x00");
    }
    return hexAlloc(alloc, &hasher.finalResult());
}

/// 树哈希（路径形态：cdc 相对或绝对）。
pub fn treeHashPath(io: Io, alloc: std.mem.Allocator, root: []const u8) Error![]u8 {
    var dir = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return error.ReadFailed;
    defer dir.close(io);
    return treeHash(io, alloc, dir);
}

/// manifest 哈希（字节原样 sha256；不做规范化——改一个空格也算篡改）。
pub fn manifestHash(io: Io, alloc: std.mem.Allocator, dir: Io.Dir) Error![]u8 {
    return hashFile(io, alloc, dir, "zilt-plugin.json");
}

pub fn manifestHashPath(io: Io, alloc: std.mem.Allocator, root: []const u8) Error![]u8 {
    var dir = Io.Dir.cwd().openDir(io, root, .{}) catch return error.ReadFailed;
    defer dir.close(io);
    return manifestHash(io, alloc, dir);
}

fn hexAlloc(alloc: std.mem.Allocator, bytes: []const u8) Error![]u8 {
    const out = alloc.alloc(u8, bytes.len * 2) catch return error.OutOfMemory;
    _ = std.fmt.bufPrint(out, "{x}", .{bytes}) catch unreachable;
    return out;
}

/// 排除规则：任意路径段为 `.git` / `node_modules`，或文件名为 lock 自身。
fn excluded(path: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, path, "/\\");
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, ".git") or std.mem.eql(u8, seg, "node_modules")) return true;
    }
    const base = std.fs.path.basename(path);
    return std.mem.eql(u8, base, "plugins.lock.json");
}

fn normalize(alloc: std.mem.Allocator, path: []const u8) Error![]u8 {
    const out = alloc.dupe(u8, path) catch return error.OutOfMemory;
    for (out) |*c| {
        if (c.* == '\\') c.* = '/';
    }
    return out;
}

// ---------------------------------------------------------------------------
// 权限 diff（update 的 `--yes` 判据）
// ---------------------------------------------------------------------------

pub const PermDiff = struct {
    fs_added: []const []const u8 = &.{},
    fs_removed: []const []const u8 = &.{},
    http_added: []const []const u8 = &.{},
    http_removed: []const []const u8 = &.{},

    pub fn any(self: PermDiff) bool {
        return self.fs_added.len > 0 or self.fs_removed.len > 0 or
            self.http_added.len > 0 or self.http_removed.len > 0;
    }
};

pub fn permDiff(alloc: std.mem.Allocator, old: Perms, new: Perms) PermDiff {
    const D = struct {
        fn minus(a: std.mem.Allocator, from: []const []const u8, against_any: []const []const u8) []const []const u8 {
            var out: std.ArrayListUnmanaged([]const u8) = .empty;
            for (from) |x| {
                var hit = false;
                for (against_any) |y| {
                    if (std.mem.eql(u8, x, y)) hit = true;
                }
                if (!hit) out.append(a, x) catch {};
            }
            return out.items;
        }
    };
    return .{
        .fs_added = D.minus(alloc, new.fs, old.fs),
        .fs_removed = D.minus(alloc, old.fs, new.fs),
        .http_added = D.minus(alloc, new.http, old.http),
        .http_removed = D.minus(alloc, old.http, new.http),
    };
}

// ---------------------------------------------------------------------------
// 序列化
// ---------------------------------------------------------------------------

/// 解析 lock。缺 `version` 视为 1；未知顶层字段忽略（前向兼容读）。
pub fn parse(alloc: std.mem.Allocator, text: []const u8) !Lock {
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, text, .{});
    const root = parsed.value;
    if (root != .object) return error.InvalidLock;
    const version: u32 = blk: {
        const v = root.object.get("version") orelse break :blk 1;
        if (v != .integer or v.integer < 0) return error.InvalidLock;
        break :blk @intCast(v.integer);
    };
    const pv = root.object.get("plugins") orelse return .{ .version = version };
    if (pv != .object) return error.InvalidLock;
    var list: std.ArrayListUnmanaged(Plugin) = .empty;
    var it = pv.object.iterator();
    while (it.next()) |kv| {
        const body = kv.value_ptr.*;
        if (body != .object) return error.InvalidLock;
        const o = body.object;
        const perms_v = o.get("permissions");
        var perms = Perms{};
        if (perms_v) |p| {
            if (p != .object) return error.InvalidLock;
            if (p.object.get("fs")) |f| perms.fs = try strList(alloc, f);
            if (p.object.get("http")) |h| perms.http = try strList(alloc, h);
        }
        list.append(alloc, .{
            .name = try alloc.dupe(u8, kv.key_ptr.*),
            .dir = if (o.get("dir")) |v| try dupStr(alloc, v) else "",
            .source = if (o.get("source")) |v| try dupStr(alloc, v) else "",
            .rev = if (o.get("rev")) |v| try dupStr(alloc, v) else "",
            .manifest_sha256 = if (o.get("manifest_sha256")) |v| try dupStr(alloc, v) else "",
            .tree_sha256 = if (o.get("tree_sha256")) |v| try dupStr(alloc, v) else "",
            .permissions = perms,
            .installed_at = if (o.get("installed_at")) |v| try dupStr(alloc, v) else "",
            .version = try optDupStr(alloc, o, "version"),
            .registry = try optDupStr(alloc, o, "registry"),
            .registry_sha256 = try optDupStr(alloc, o, "registry_sha256"),
            .registry_key = try optDupStr(alloc, o, "registry_key"),
            .constraint = try optDupStr(alloc, o, "constraint"),
            .target = try optDupStr(alloc, o, "target"),
            .archive_sha256 = try optDupStr(alloc, o, "archive_sha256"),
        }) catch return error.OutOfMemory;
    }
    return .{ .version = version, .plugins = list.items };
}

fn dupStr(alloc: std.mem.Allocator, v: std.json.Value) ![]const u8 {
    if (v != .string) return error.InvalidLock;
    return alloc.dupe(u8, v.string);
}

fn optDupStr(alloc: std.mem.Allocator, o: std.json.ObjectMap, key: []const u8) ![]const u8 {
    if (o.get(key)) |v| return dupStr(alloc, v);
    return "";
}

fn strList(alloc: std.mem.Allocator, v: std.json.Value) ![]const []const u8 {
    if (v != .array) return error.InvalidLock;
    const out = try alloc.alloc([]const u8, v.array.items.len);
    for (v.array.items, 0..) |item, i| out[i] = try dupStr(alloc, item);
    return out;
}

/// 渲染（确定性：插件名升序、权限列表升序；2 空格缩进，末行换行）。
pub fn render(alloc: std.mem.Allocator, lock: Lock) ![]u8 {
    const sorted = try alloc.dupe(Plugin, lock.plugins);
    defer alloc.free(sorted);
    std.mem.sort(Plugin, sorted, {}, struct {
        fn lt(_: void, a: Plugin, b: Plugin) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lt);

    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("{\n  \"version\": ");
    try w.print("{d}", .{lock.version});
    try w.writeAll(",\n  \"plugins\": {");
    if (sorted.len == 0) {
        try w.writeAll("}\n}\n");
        return out.toOwnedSlice();
    }
    try w.writeAll("\n");
    for (sorted, 0..) |p, i| {
        try w.writeAll("    ");
        try writeJsonString(w, p.name);
        try w.writeAll(": {\n      \"dir\": ");
        try writeJsonString(w, p.dir);
        try w.writeAll(",\n      \"source\": ");
        try writeJsonString(w, p.source);
        try w.writeAll(",\n      \"rev\": ");
        try writeJsonString(w, p.rev);
        try w.writeAll(",\n      \"manifest_sha256\": ");
        try writeJsonString(w, p.manifest_sha256);
        try w.writeAll(",\n      \"tree_sha256\": ");
        try writeJsonString(w, p.tree_sha256);
        try w.writeAll(",\n      \"permissions\": {\"fs\": ");
        try writeStrList(alloc, w, p.permissions.fs);
        try w.writeAll(", \"http\": ");
        try writeStrList(alloc, w, p.permissions.http);
        try w.writeAll("},\n      \"installed_at\": ");
        try writeJsonString(w, p.installed_at);
        // 可选来源/约束字段：非空才输出，保证旧 lock 渲染逐字节不变
        const Extra = struct { key: []const u8, val: []const u8 };
        for ([_]Extra{
            .{ .key = "version", .val = p.version },
            .{ .key = "registry", .val = p.registry },
            .{ .key = "registry_sha256", .val = p.registry_sha256 },
            .{ .key = "registry_key", .val = p.registry_key },
            .{ .key = "constraint", .val = p.constraint },
            .{ .key = "target", .val = p.target },
            .{ .key = "archive_sha256", .val = p.archive_sha256 },
        }) |ex| {
            if (ex.val.len == 0) continue;
            try w.writeAll(",\n      ");
            try writeJsonString(w, ex.key);
            try w.writeAll(": ");
            try writeJsonString(w, ex.val);
        }
        try w.writeAll("\n    }");
        if (i + 1 < sorted.len) try w.writeAll(",");
        try w.writeAll("\n");
    }
    try w.writeAll("  }\n}\n");
    return out.toOwnedSlice();
}

fn writeStrList(alloc: std.mem.Allocator, w: *std.Io.Writer, items: []const []const u8) !void {
    const sorted = try alloc.dupe([]const u8, items);
    defer alloc.free(sorted);
    std.mem.sort([]const u8, sorted, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);
    try w.writeAll("[");
    for (sorted, 0..) |s, i| {
        if (i != 0) try w.writeAll(", ");
        try writeJsonString(w, s);
    }
    try w.writeAll("]");
}

fn writeJsonString(w: *std.Io.Writer, s: []const u8) !void {
    try w.writeAll("\"");
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => {
                if (c < 0x20) {
                    try w.print("\\u{x:0>4}", .{c});
                } else try w.writeByte(c);
            },
        }
    }
    try w.writeAll("\"");
}

// ---------------------------------------------------------------------------
// 文件 IO
// ---------------------------------------------------------------------------

pub const default_path = "plugins.lock.json";

/// 读 lock；文件不存在 → 空 lock（不是错误：未用过 v0.7.7 CLI 的项目）。
pub fn read(io: Io, alloc: std.mem.Allocator, path: []const u8) !Lock {
    const text = Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(8 << 20)) catch |e| switch (e) {
        error.FileNotFound => return empty,
        else => return e,
    };
    return parse(alloc, text);
}

/// 原子写：同目录 `.tmp` → rename（崩溃不会留半截 JSON）。
pub fn writeAtomic(io: Io, alloc: std.mem.Allocator, path: []const u8, lock: Lock) !void {
    const text = try render(alloc, lock);
    const tmp = try std.fmt.allocPrint(alloc, "{s}.tmp", .{path});
    Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = text }) catch |e| return e;
    Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), path, io) catch |e| {
        Io.Dir.cwd().deleteFile(io, tmp) catch {};
        return e;
    };
}

/// 插入或替换（同名覆盖），保持列表唯一。
pub fn upsert(alloc: std.mem.Allocator, lock: Lock, p: Plugin) !Lock {
    var out: std.ArrayListUnmanaged(Plugin) = .empty;
    for (lock.plugins) |it| {
        if (std.mem.eql(u8, it.name, p.name)) continue;
        try out.append(alloc, it);
    }
    try out.append(alloc, p);
    return .{ .version = lock.version, .plugins = out.items };
}

pub fn remove(alloc: std.mem.Allocator, lock: Lock, name: []const u8) !Lock {
    var out: std.ArrayListUnmanaged(Plugin) = .empty;
    for (lock.plugins) |it| {
        if (std.mem.eql(u8, it.name, name)) continue;
        try out.append(alloc, it);
    }
    return .{ .version = lock.version, .plugins = out.items };
}

pub fn find(lock: Lock, name: []const u8) ?Plugin {
    for (lock.plugins) |it| {
        if (std.mem.eql(u8, it.name, name)) return it;
    }
    return null;
}

/// UTC ISO8601（`2026-12-01T00:00:00Z`；秒精度，无小数——lock 便于人读）。
pub fn nowIso(io: Io, alloc: std.mem.Allocator) ![]u8 {
    const secs = Io.Timestamp.now(io, .real).toSeconds();
    const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(secs, 0)) };
    const day = es.getEpochDay();
    const yd = day.calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    return std.fmt.allocPrint(alloc, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        yd.year,
        md.month.numeric(),
        md.day_index + 1,
        ds.getHoursIntoDay(),
        ds.getMinutesIntoHour(),
        ds.getSecondsIntoMinute(),
    });
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "v0.7.7: 树哈希确定性与排除规则" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const io = testing.io;
    const a = testing.allocator;

    try tmp.dir.writeFile(io, .{ .sub_path = "zilt-plugin.json", .data = "{\"name\":\"x\"}" });
    try tmp.dir.createDirPath(io, "bin");
    try tmp.dir.writeFile(io, .{ .sub_path = "bin/run.mjs", .data = "console.log(1)" });
    try tmp.dir.createDirPath(io, ".git");
    try tmp.dir.writeFile(io, .{ .sub_path = ".git/HEAD", .data = "ref" });

    const h1 = try treeHash(io, a, tmp.dir);
    defer a.free(h1);
    try testing.expectEqual(@as(usize, 64), h1.len);

    // 排除项变动不影响哈希
    try tmp.dir.writeFile(io, .{ .sub_path = ".git/HEAD", .data = "changed" });
    const h2 = try treeHash(io, a, tmp.dir);
    defer a.free(h2);
    try testing.expectEqualStrings(h1, h2);

    // 内容变动改变哈希
    try tmp.dir.writeFile(io, .{ .sub_path = "bin/run.mjs", .data = "console.log(2)" });
    const h3 = try treeHash(io, a, tmp.dir);
    defer a.free(h3);
    try testing.expect(!std.mem.eql(u8, h1, h3));

    // manifest 单文件哈希独立可算
    const mh = try manifestHash(io, a, tmp.dir);
    defer a.free(mh);
    try testing.expectEqual(@as(usize, 64), mh.len);
    try testing.expect(!std.mem.eql(u8, mh, h3));
}

test "v0.7.7: render/parse 往返（排序 + 权限 + 空集合）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const lock: Lock = .{ .plugins = &.{
        .{
            .name = "zeta",
            .dir = "plugins/zeta",
            .source = "https://example.com/z.git",
            .rev = "abc",
            .manifest_sha256 = "11",
            .tree_sha256 = "22",
            .permissions = .{ .fs = &.{"appData/**"}, .http = &.{ "https://a/**", "https://b/**" } },
            .installed_at = "2026-12-01T00:00:00Z",
        },
        .{ .name = "alpha", .dir = "plugins/alpha" },
    } };
    const text = try render(a, lock);
    // 插件名升序
    try testing.expect(std.mem.indexOf(u8, text, "\"alpha\"").? < std.mem.indexOf(u8, text, "\"zeta\"").?);
    // 权限列表升序
    const ia = std.mem.indexOf(u8, text, "https://a/**").?;
    const ib = std.mem.indexOf(u8, text, "https://b/**").?;
    try testing.expect(ia < ib);

    const back = try parse(a, text);
    try testing.expectEqual(@as(u32, 1), back.version);
    try testing.expectEqual(@as(usize, 2), back.plugins.len);
    const z = find(back, "zeta").?;
    try testing.expectEqualStrings("plugins/zeta", z.dir);
    try testing.expectEqualStrings("https://example.com/z.git", z.source);
    try testing.expectEqual(@as(usize, 1), z.permissions.fs.len);
    try testing.expectEqual(@as(usize, 2), z.permissions.http.len);

    // 空 lock 往返
    const empty_text = try render(a, empty);
    try testing.expectEqualStrings("{\n  \"version\": 1,\n  \"plugins\": {}\n}\n", empty_text);
    const empty_back = try parse(a, empty_text);
    try testing.expectEqual(@as(usize, 0), empty_back.plugins.len);
}

test "v0.7.7: upsert/remove 唯一性与 permDiff" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var l: Lock = .{};
    l = try upsert(a, l, .{ .name = "b", .dir = "plugins/b" });
    l = try upsert(a, l, .{ .name = "a", .dir = "plugins/a" });
    l = try upsert(a, l, .{ .name = "b", .dir = "plugins/b2" });
    try testing.expectEqual(@as(usize, 2), l.plugins.len);
    try testing.expectEqualStrings("plugins/b2", find(l, "b").?.dir);

    l = try remove(a, l, "a");
    try testing.expectEqual(@as(usize, 1), l.plugins.len);
    try testing.expect(find(l, "a") == null);

    const d = permDiff(a, .{
        .fs = &.{"appData/**"},
        .http = &.{"https://old/**"},
    }, .{
        .fs = &.{ "appData/**", "documents/**" },
        .http = &.{"https://new/**"},
    });
    try testing.expect(d.any());
    try testing.expectEqual(@as(usize, 1), d.fs_added.len);
    try testing.expectEqualStrings("documents/**", d.fs_added[0]);
    try testing.expectEqual(@as(usize, 0), d.fs_removed.len);
    try testing.expectEqualStrings("https://new/**", d.http_added[0]);
    try testing.expectEqualStrings("https://old/**", d.http_removed[0]);

    const same = permDiff(a, .{ .fs = &.{"x/**"} }, .{ .fs = &.{"x/**"} });
    try testing.expect(!same.any());
}

test "v0.7.7: nowIso 形态（YYYY-MM-DDTHH:MM:SSZ）" {
    const iso = try nowIso(testing.io, testing.allocator);
    defer testing.allocator.free(iso);
    try testing.expectEqual(@as(usize, 20), iso.len);
    try testing.expect(iso[4] == '-' and iso[10] == 'T' and iso[19] == 'Z');
    try testing.expectEqualStrings("20", iso[0..2]);
}

test "v0.13.0: lock 来源摘要与约束字段往返 + 旧格式字节不变" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const legacy = Lock{ .plugins = &.{.{ .name = "p", .dir = "plugins/p", .installed_at = "2026-12-01T00:00:00Z" }} };
    const legacy_text = try render(a, legacy);
    const legacy_back = try parse(a, legacy_text);
    try testing.expectEqualStrings("", legacy_back.plugins[0].version);
    try testing.expectEqualStrings("", legacy_back.plugins[0].registry);
    const re_rendered = try render(a, legacy_back);
    try testing.expectEqualStrings(legacy_text, re_rendered);
    try testing.expect(std.mem.indexOf(u8, legacy_text, "\"constraint\"") == null);

    const rich = Lock{ .plugins = &.{.{
        .name = "p",
        .dir = "plugins/p",
        .source = "https://example.com/p.git",
        .version = "1.2.0",
        .registry = "https://registry.example.com/registry.json",
        .registry_sha256 = "deadbeef",
        .registry_key = "0123456789abcdef",
        .constraint = "^1.0.0",
    }} };
    const text = try render(a, rich);
    const back = try parse(a, text);
    const p = find(back, "p").?;
    try testing.expectEqualStrings("1.2.0", p.version);
    try testing.expectEqualStrings("https://registry.example.com/registry.json", p.registry);
    try testing.expectEqualStrings("deadbeef", p.registry_sha256);
    try testing.expectEqualStrings("0123456789abcdef", p.registry_key);
    try testing.expectEqualStrings("^1.0.0", p.constraint);
}

test "plugin_lock targets 可选字段：非空才写且向后兼容" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ar = arena.allocator();

    const legacy = try render(ar, .{ .plugins = &.{.{ .name = "p", .dir = "plugins/p" }} });
    try testing.expect(std.mem.indexOf(u8, legacy, "\"target\"") == null);
    try testing.expect(std.mem.indexOf(u8, legacy, "archive_sha256") == null);

    const rich = try render(ar, .{ .plugins = &.{.{
        .name = "p",
        .dir = "plugins/p",
        .tree_sha256 = "abc123",
        .target = "windows-x64",
        .archive_sha256 = "sha256:0123456789abcdef",
    }} });
    const back = try parse(ar, rich);
    try testing.expectEqualStrings("windows-x64", back.plugins[0].target);
    try testing.expectEqualStrings("sha256:0123456789abcdef", back.plugins[0].archive_sha256);
    try testing.expectEqualStrings("abc123", back.plugins[0].tree_sha256);
}
