//! v0.10.4：ACL 运行时授权表（平台无关）——iOS / Android / macOS 复用。
//!
//! 背景：`.capability_acl` 一直在 `ios_capabilities` / `android_capabilities` 里登记，
//! 但这两个后端此前**没有任何** ACL 强制（`aclAllowed` 只存在于 Linux/Windows），
//! 属「清单有、实现无」的反向漂移；macOS 同样缺失。v0.10.4 补齐，并把同一语义
//! 抽成本模块，避免三个后端各写一份导致再次分叉。
//!
//! 判定一律委托 `security.scopeAllowedWith`，与 Linux/Windows 逐字同语义：
//!   * 未启用 ACL（capability 未声明 scopes 且无运行时授权）→ 放行；
//!   * 启用后：`capability.scopes` ∪ 运行时 grants 任一模式命中即放行，否则拒绝。
//!
//! 落盘格式与 Linux/Windows 一致：`{storage_root}/acl.json` 是 JSON 字符串数组，
//! 每项为 `"<kind>:<pattern>"`（如 `"fs:documents/**"`、`"http:https://api.x/*"`）。
//! 运行时授权只**追加**到判定集合，不覆盖编译期 capability —— 与桌面一致。
const std = @import("std");
const security = @import("security.zig");
const system_api = @import("system_api.zig");
const log = @import("log.zig");

const Allocator = std.mem.Allocator;

/// 最小文件 IO（读整文件 / 写整文件）。签名与 `mobile_store.FileOps` 的
/// `read_fn` / `write_fn` 逐字一致，iOS / Android 可直接传现有实现，
/// macOS 用 `readTextFile` / `writeTextFile` 的薄适配。
pub const Io = struct {
    ctx: *anyopaque,
    read_fn: *const fn (ctx: *anyopaque, alloc: Allocator, path: []const u8) ?[]u8,
    write_fn: *const fn (ctx: *anyopaque, path: []const u8, data: []const u8) bool,
};

pub const Grants = struct {
    alloc: Allocator,
    io: Io,
    /// `{storage_root}/acl.json`；null = 不持久化（授权仅存活于本次进程）。
    path: ?[]u8 = null,
    items: std.ArrayListUnmanaged([]const u8) = .empty,
    loaded: bool = false,

    pub fn init(alloc: Allocator, io: Io, path: ?[]u8) Grants {
        return .{ .alloc = alloc, .io = io, .path = path };
    }

    pub fn deinit(self: *Grants) void {
        for (self.items.items) |g| self.alloc.free(g);
        self.items.deinit(self.alloc);
        if (self.path) |p| self.alloc.free(p);
        self.* = undefined;
    }

    /// 幂等载入（`initStorage` 可能被多个窗口/多次调用，与 Windows 同注释）。
    pub fn ensureLoaded(self: *Grants) void {
        if (self.loaded) return;
        self.loaded = true;
        const path = self.path orelse return;
        const bytes = self.io.read_fn(self.io.ctx, self.alloc, path) orelse return;
        defer self.alloc.free(bytes);
        var parsed = std.json.parseFromSlice([]const []const u8, self.alloc, bytes, .{}) catch {
            log.print("[acl] invalid acl.json（从空表开始）", .{});
            return;
        };
        defer parsed.deinit();
        for (parsed.value) |g| {
            const copy = self.alloc.dupe(u8, g) catch continue;
            self.items.append(self.alloc, copy) catch self.alloc.free(copy);
        }
        log.print("[acl] loaded {d} grants", .{self.items.items.len});
    }

    /// 与 Linux / Windows 的 `aclAllowed` 同语义。
    pub fn allowed(self: *Grants, options: security.Options, kind: []const u8, resource: []const u8) bool {
        self.ensureLoaded();
        return security.scopeAllowedWith(options, self.items.items, kind, resource);
    }

    /// 与 Linux / Windows 的 `runAclOp` 同语义（list / grant / revoke）。
    pub fn runOp(self: *Grants, op: system_api.AclOp, alloc: Allocator) !system_api.Result {
        self.ensureLoaded();
        switch (op) {
            .list => return .{ .json = try std.json.Stringify.valueAlloc(alloc, self.items.items, .{}) },
            .grant => |g| {
                if (g.kind.len == 0 or g.pattern.len == 0) return error.InvalidPattern;
                const pat = try std.fmt.allocPrint(self.alloc, "{s}:{s}", .{ g.kind, g.pattern });
                defer self.alloc.free(pat);
                for (self.items.items) |cur| {
                    if (std.mem.eql(u8, cur, pat)) return .{ .ok = true };
                }
                const copy = try self.alloc.dupe(u8, pat);
                errdefer self.alloc.free(copy);
                try self.items.append(self.alloc, copy);
                self.persist();
                log.print("[acl] granted {s}", .{pat});
                return .{ .ok = true };
            },
            .revoke => |g| {
                const pat = try std.fmt.allocPrint(self.alloc, "{s}:{s}", .{ g.kind, g.pattern });
                defer self.alloc.free(pat);
                var removed: usize = 0;
                var i: usize = 0;
                while (i < self.items.items.len) {
                    if (!std.mem.eql(u8, self.items.items[i], pat)) {
                        i += 1;
                        continue;
                    }
                    self.alloc.free(self.items.orderedRemove(i));
                    removed += 1;
                }
                if (removed > 0) self.persist();
                log.print("[acl] revoked {s} ({d})", .{ pat, removed });
                return .{ .ok = removed > 0 };
            },
        }
    }

    fn persist(self: *Grants) void {
        const path = self.path orelse return;
        const json = std.json.Stringify.valueAlloc(self.alloc, self.items.items, .{}) catch return;
        defer self.alloc.free(json);
        if (!self.io.write_fn(self.io.ctx, path, json)) {
            log.print("[acl] persist failed", .{});
        }
    }
};

// ---------------------------------------------------------------------------
// 单测：与桌面语义对齐（不依赖任何平台后端）
// ---------------------------------------------------------------------------

const testing = std.testing;

fn noopRead(_: *anyopaque, _: Allocator, _: []const u8) ?[]u8 {
    return null;
}

fn noopWrite(_: *anyopaque, _: []const u8, _: []const u8) bool {
    return true;
}

fn testIo() Io {
    return .{ .ctx = undefined, .read_fn = noopRead, .write_fn = noopWrite };
}

test "acl_store: 未启用 ACL 时放行（与 security.scopeAllowedWith 一致）" {
    var g = Grants.init(testing.allocator, testIo(), null);
    defer g.deinit();
    // 无 capability scopes、无运行时授权 → aclEnforced=false → 放行
    try testing.expect(g.allowed(.{}, "fs", "documents/a.txt"));
    try testing.expect(g.allowed(.{}, "http", "https://api.example.com/x"));
}

test "acl_store: 启用后未命中模式则拒绝" {
    var g = Grants.init(testing.allocator, testIo(), null);
    defer g.deinit();
    const opts = security.Options{
        .capabilities = &.{.{ .name = "main", .scopes = &.{"fs:documents/**"} }},
    };
    try testing.expect(g.allowed(opts, "fs", "documents/a.txt"));
    try testing.expect(!g.allowed(opts, "fs", "downloads/a.txt"));
    try testing.expect(!g.allowed(opts, "http", "https://api.example.com/x"));
}

test "acl_store: grant / list / revoke 往返" {
    var g = Grants.init(testing.allocator, testIo(), null);
    defer g.deinit();

    // grant
    const r1 = try g.runOp(.{ .grant = .{ .kind = "fs", .pattern = "documents/**" } }, testing.allocator);
    try testing.expect(r1.ok);
    // 幂等：重复 grant 不追加
    const r2 = try g.runOp(.{ .grant = .{ .kind = "fs", .pattern = "documents/**" } }, testing.allocator);
    try testing.expect(r2.ok);
    try testing.expectEqual(@as(usize, 1), g.items.items.len);

    // list
    const l = try g.runOp(.list, testing.allocator);
    defer testing.allocator.free(l.json);
    try testing.expectEqualStrings("[\"fs:documents/**\"]", l.json);

    // 运行时授权进入判定集合
    const opts = security.Options{
        .capabilities = &.{.{ .name = "main", .scopes = &.{"fs:appData/**"} }},
    };
    try testing.expect(g.allowed(opts, "fs", "documents/a.txt"));
    try testing.expect(!g.allowed(opts, "fs", "downloads/a.txt"));

    // revoke
    const r3 = try g.runOp(.{ .revoke = .{ .kind = "fs", .pattern = "documents/**" } }, testing.allocator);
    try testing.expect(r3.ok);
    try testing.expectEqual(@as(usize, 0), g.items.items.len);
    // 撤销后不再放行（此时只剩编译期 appData）
    try testing.expect(!g.allowed(opts, "fs", "documents/a.txt"));

    // 撤销不存在的模式 → ok=false
    const r4 = try g.runOp(.{ .revoke = .{ .kind = "fs", .pattern = "documents/**" } }, testing.allocator);
    try testing.expect(!r4.ok);
}

test "acl_store: 空 kind/pattern 拒绝" {
    var g = Grants.init(testing.allocator, testIo(), null);
    defer g.deinit();
    try testing.expectError(error.InvalidPattern, g.runOp(.{ .grant = .{ .kind = "", .pattern = "x" } }, testing.allocator));
    try testing.expectError(error.InvalidPattern, g.runOp(.{ .grant = .{ .kind = "fs", .pattern = "" } }, testing.allocator));
}
