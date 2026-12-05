//! v0.10.3：移动端加密 store 的统一语义。
//!
//! iOS 与 Android 的「加密落盘」机制不同（Keychain 可存任意值；Android Keystore
//! 只托管密钥），但前端 API 必须完全一致。本模块把差异收敛到 `SecretOps`：
//!
//!   * store.json 只保存 `secret:` 标记（与 macOS/Linux 的钥匙串形态一致）；
//!   * 真实值由平台 secret 后端持有（iOS Keychain / Android Keystore 加密文件）；
//!   * `get` 透明解密、`all` 返回明文、`remove` 同时删除密钥材料；
//!   * secret 后端不可用时回退明文（与桌面 `store_encrypted` 的文档化降级一致）。
//!
//! 文件读写由平台注入（iOS 走 Foundation，Android 走 Io/POSIX），因此本模块
//! 可以在任意宿主上做单元测试。

const std = @import("std");
const store_mod = @import("store.zig");
const system_api = @import("system_api.zig");

const Allocator = std.mem.Allocator;

/// store.json 加密标记（与 macOS/Linux/Windows 语义一致）。
pub const marker = "secret:";

/// 平台密钥材料后端。`get` 返回值归 allocator 所有。
pub const SecretOps = struct {
    ctx: *anyopaque,
    get_fn: *const fn (ctx: *anyopaque, alloc: Allocator, key: []const u8) ?[]u8,
    set_fn: *const fn (ctx: *anyopaque, key: []const u8, value: []const u8) anyerror!void,
    delete_fn: *const fn (ctx: *anyopaque, key: []const u8) bool,
};

/// 平台文件 IO（移动端沙盒路径由平台提供）。
pub const FileOps = struct {
    ctx: *anyopaque,
    read_fn: *const fn (ctx: *anyopaque, alloc: Allocator, path: []const u8) ?[]u8,
    write_fn: *const fn (ctx: *anyopaque, path: []const u8, data: []const u8) bool,
    mkdir_fn: *const fn (ctx: *anyopaque, path: []const u8) void,
};

pub const Session = struct {
    alloc: Allocator,
    store: store_mod.Store,
    root: []u8,
    path: []u8,
    files: FileOps,
    secret: ?SecretOps = null,

    pub fn init(
        alloc: Allocator,
        root: []const u8,
        files: FileOps,
        secret: ?SecretOps,
    ) !Session {
        const root_copy = try alloc.dupe(u8, root);
        errdefer alloc.free(root_copy);
        const path = try std.fmt.allocPrint(alloc, "{s}/store.json", .{root});
        errdefer alloc.free(path);
        files.mkdir_fn(files.ctx, root);

        var session = Session{
            .alloc = alloc,
            .store = store_mod.Store.init(alloc),
            .root = root_copy,
            .path = path,
            .files = files,
            .secret = secret,
        };
        if (files.read_fn(files.ctx, alloc, path)) |bytes| {
            defer alloc.free(bytes);
            session.store.fromJson(bytes) catch {};
        }
        return session;
    }

    pub fn deinit(self: *Session) void {
        self.store.deinit();
        self.alloc.free(self.root);
        self.alloc.free(self.path);
        self.* = undefined;
    }

    pub fn handle(self: *Session, op: system_api.StoreOp, alloc: Allocator) !system_api.Result {
        switch (op) {
            .get => |key| {
                const value = try self.resolve(alloc, key);
                if (value == null) return .{ .json = try alloc.dupe(u8, "null") };
                defer alloc.free(value.?);
                return .{ .json = try std.json.Stringify.valueAlloc(alloc, value.?, .{}) };
            },
            .set => |kv| {
                if (self.secret) |secret| {
                    secret.set_fn(secret.ctx, kv.key, kv.value) catch {
                        // 与桌面一致：加密后端失败 → 明文回退（日志由平台侧打）
                        try self.store.set(kv.key, kv.value);
                        self.persist();
                        return .{ .ok = true };
                    };
                    try self.store.set(kv.key, marker);
                } else {
                    try self.store.set(kv.key, kv.value);
                }
                self.persist();
                return .{ .ok = true };
            },
            .remove => |key| {
                const existed = self.store.remove(key);
                var deleted = false;
                if (self.secret) |secret| deleted = secret.delete_fn(secret.ctx, key);
                if (existed or deleted) self.persist();
                return .{ .ok = existed or deleted };
            },
            .keys => {
                const keys = try self.store.keys(alloc);
                defer alloc.free(keys);
                return .{ .json = try std.json.Stringify.valueAlloc(alloc, keys, .{}) };
            },
            .all => return .{ .json = try self.allJson(alloc) },
        }
    }

    /// 取明文值：`secret:` 标记走密钥后端，其余直接返回。返回 null = 不存在。
    fn resolve(self: *Session, alloc: Allocator, key: []const u8) !?[]u8 {
        const raw = self.store.get(key) orelse return null;
        if (!std.mem.startsWith(u8, raw, marker)) return try alloc.dupe(u8, raw);
        const secret = self.secret orelse return error.KeyringUnavailable;
        return secret.get_fn(secret.ctx, alloc, key);
    }

    /// `store.all()` 返回明文对象（不能泄漏 `secret:` 标记）。
    fn allJson(self: *Session, alloc: Allocator) ![]u8 {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        errdefer out.deinit(alloc);
        try out.append(alloc, '{');
        var it = self.store.map.iterator();
        var first = true;
        while (it.next()) |entry| {
            const key = entry.key_ptr.*;
            const raw = entry.value_ptr.*;
            var resolved: ?[]u8 = null;
            defer if (resolved) |v| alloc.free(v);
            const value: []const u8 = if (std.mem.startsWith(u8, raw, marker)) blk: {
                const secret = self.secret orelse continue;
                resolved = secret.get_fn(secret.ctx, alloc, key) orelse continue;
                break :blk resolved.?;
            } else raw;
            if (!first) try out.append(alloc, ',');
            first = false;
            const k = try std.json.Stringify.valueAlloc(alloc, key, .{});
            defer alloc.free(k);
            const v = try std.json.Stringify.valueAlloc(alloc, value, .{});
            defer alloc.free(v);
            try out.appendSlice(alloc, k);
            try out.append(alloc, ':');
            try out.appendSlice(alloc, v);
        }
        try out.append(alloc, '}');
        return out.toOwnedSlice(alloc);
    }

    fn persist(self: *Session) void {
        const json = self.store.toJson(self.alloc) catch return;
        defer self.alloc.free(json);
        if (!self.files.write_fn(self.files.ctx, self.path, json)) return;
        self.store.dirty = false;
    }
};

const testing = std.testing;

const MockSecret = struct {
    map: std.StringHashMapUnmanaged([]u8) = .empty,

    fn get(ctx: *anyopaque, alloc: Allocator, key: []const u8) ?[]u8 {
        const self: *MockSecret = @ptrCast(@alignCast(ctx));
        const v = self.map.get(key) orelse return null;
        return alloc.dupe(u8, v) catch null;
    }
    fn set(ctx: *anyopaque, key: []const u8, value: []const u8) anyerror!void {
        const self: *MockSecret = @ptrCast(@alignCast(ctx));
        if (self.map.getEntry(key)) |e| {
            testing.allocator.free(e.value_ptr.*);
            e.value_ptr.* = try testing.allocator.dupe(u8, value);
            return;
        }
        const k = try testing.allocator.dupe(u8, key);
        const v = try testing.allocator.dupe(u8, value);
        try self.map.put(testing.allocator, k, v);
    }
    fn del(ctx: *anyopaque, key: []const u8) bool {
        const self: *MockSecret = @ptrCast(@alignCast(ctx));
        if (self.map.fetchRemove(key)) |kv| {
            testing.allocator.free(kv.key);
            testing.allocator.free(kv.value);
            return true;
        }
        return false;
    }
    fn ops(self: *MockSecret) SecretOps {
        return .{ .ctx = self, .get_fn = get, .set_fn = set, .delete_fn = del };
    }
    fn deinit(self: *MockSecret) void {
        var it = self.map.iterator();
        while (it.next()) |e| {
            testing.allocator.free(e.key_ptr.*);
            testing.allocator.free(e.value_ptr.*);
        }
        self.map.deinit(testing.allocator);
    }
};

const MockFiles = struct {
    data: ?[]u8 = null,

    fn read(ctx: *anyopaque, alloc: Allocator, _: []const u8) ?[]u8 {
        const self: *MockFiles = @ptrCast(@alignCast(ctx));
        return alloc.dupe(u8, self.data orelse return null) catch null;
    }
    fn write(ctx: *anyopaque, _: []const u8, data: []const u8) bool {
        const self: *MockFiles = @ptrCast(@alignCast(ctx));
        if (self.data) |d| testing.allocator.free(d);
        self.data = testing.allocator.dupe(u8, data) catch return false;
        return true;
    }
    fn mkdir(_: *anyopaque, _: []const u8) void {}
    fn ops(self: *MockFiles) FileOps {
        return .{ .ctx = self, .read_fn = read, .write_fn = write, .mkdir_fn = mkdir };
    }
};

test "v0.10.3: 加密 store 对前端语义与明文一致（get/all/remove）" {
    var secret = MockSecret{};
    defer secret.deinit();
    var files = MockFiles{};
    defer if (files.data) |d| testing.allocator.free(d);

    var session = try Session.init(testing.allocator, "/tmp/zilt-test", files.ops(), secret.ops());
    defer session.deinit();

    _ = try session.handle(.{ .set = .{ .key = "token", .value = "abc123" } }, testing.allocator);
    // store.json 内是标记，不是明文
    try testing.expectEqualStrings(marker, session.store.get("token").?);
    const got = try session.handle(.{ .get = "token" }, testing.allocator);
    defer testing.allocator.free(got.json);
    try testing.expectEqualStrings("\"abc123\"", got.json);

    const all = try session.handle(.all, testing.allocator);
    defer testing.allocator.free(all.json);
    try testing.expectEqualStrings("{\"token\":\"abc123\"}", all.json);

    const removed = try session.handle(.{ .remove = "token" }, testing.allocator);
    try testing.expect(removed.ok);
    try testing.expect(session.store.get("token") == null);
    try testing.expect(secret.map.get("token") == null);
}

test "v0.10.3: 无密钥后端时回退明文（文档化降级）" {
    var files = MockFiles{};
    defer if (files.data) |d| testing.allocator.free(d);
    var session = try Session.init(testing.allocator, "/tmp/zilt-test", files.ops(), null);
    defer session.deinit();
    _ = try session.handle(.{ .set = .{ .key = "plain", .value = "v" } }, testing.allocator);
    try testing.expectEqualStrings("v", session.store.get("plain").?);
    const got = try session.handle(.{ .get = "plain" }, testing.allocator);
    defer testing.allocator.free(got.json);
    try testing.expectEqualStrings("\"v\"", got.json);
}
