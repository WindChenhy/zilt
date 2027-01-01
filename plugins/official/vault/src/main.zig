//! `vault` 官方插件桌面入口（Zig + `plugin-kit`，进程外 MCP stdio）。
//!
//! 文件持久化 100% 经宿主反向代理 `zilt/fs`（scope `appData`，固定落在 `vaults/` 目录），
//! 插件进程内不调用 `std.fs` / `std.http` / `std.net`；口令绝不写盘、不进 settings、不打日志。
const std = @import("std");
const kit = @import("plugin_kit");
const core = @import("core.zig");

const Server = kit.server.Server;
const HostChannel = kit.server.HostChannel;
const Tool = kit.server.Tool;

const max_key_len: usize = 128;
const max_value_bytes: usize = 64 * 1024;
const max_entries: usize = 10000;

const Ctx = struct {
    io: std.Io,
    sess: Session,
};

/// 单活动会话：持有当前保险库的相对路径、派生 key 与 salt（无口令明文）、解密后的键值 map。
const Session = struct {
    alloc: std.mem.Allocator = std.heap.page_allocator,
    unlocked: bool = false,
    rel_path: ?[]const u8 = null, // 例如 "vaults/main.vault.json"
    key: [core.key_length]u8 = @splat(0),
    salt: [core.salt_length]u8 = @splat(0),
    map: std.StringHashMapUnmanaged([]u8) = .empty,

    fn clearContents(self: *Session) void {
        var it = self.map.keyIterator();
        while (it.next()) |k| self.alloc.free(k.*);
        self.map.clearRetainingCapacity();
    }

    fn lockAndWipe(self: *Session) void {
        self.clearContents();
        self.map.deinit(self.alloc);
        self.map = .empty;
        core.wipeKey(&self.key);
        self.salt = @splat(0);
        if (self.rel_path) |p| self.alloc.free(p);
        self.rel_path = null;
        self.unlocked = false;
    }

    fn setEntry(self: *Session, key: []const u8, value: []const u8) !void {
        if (self.map.getEntry(key)) |existing| {
            self.alloc.free(existing.value_ptr.*);
            const nv = try self.alloc.dupe(u8, value);
            existing.value_ptr.* = nv;
            return;
        }
        const nk = try self.alloc.dupe(u8, key);
        errdefer self.alloc.free(nk);
        const nv = try self.alloc.dupe(u8, value);
        errdefer self.alloc.free(nv);
        try self.map.put(self.alloc, nk, nv);
    }

    fn removeEntry(self: *Session, key: []const u8) bool {
        if (self.map.fetchRemove(key)) |kv| {
            self.alloc.free(kv.key);
            self.alloc.free(kv.value);
            return true;
        }
        return false;
    }
};

fn setErr(host: *HostChannel, name: []const u8) void {
    host.error_message = name;
}

/// 将用户传入的 path 规范化为 `vaults/<name>.vault.json`（单层文件名，严格白名单防逃逸）。
fn normalizePath(alloc: std.mem.Allocator, raw: []const u8) ![]const u8 {
    if (raw.len == 0 or raw.len > 80) return error.InvalidPath;
    var base = raw;
    const suffix = ".vault.json";
    if (std.mem.endsWith(u8, raw, suffix)) base = raw[0 .. raw.len - suffix.len];
    if (base.len == 0) return error.InvalidPath;
    for (base, 0..) |c, i| {
        const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '-' or c == '_';
        if (!ok) return error.InvalidPath;
        if (i == 0 and !((c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9'))) return error.InvalidPath;
    }
    return std.fmt.allocPrint(alloc, "vaults/{s}.vault.json", .{base}) catch error.OutOfMemory;
}

fn validKey(k: []const u8) bool {
    if (k.len == 0 or k.len > max_key_len) return false;
    for (k) |c| if (c < 0x20 or c == 0x7f) return false;
    return true;
}

fn kvLessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

/// 将内存 map 按 key 字典序序列化为规范 JSON 对象字符串（排序确定性 + JSON 安全转义）。
fn serializeMap(alloc: std.mem.Allocator, map: *const std.StringHashMapUnmanaged([]u8)) ![]u8 {
    const keys = try alloc.alloc([]const u8, map.count());
    defer alloc.free(keys);
    var i: usize = 0;
    var it = map.keyIterator();
    while (it.next()) |k| : (i += 1) keys[i] = k.*;
    std.mem.sort([]const u8, keys, {}, kvLessThan);

    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(alloc);
    try buf.append(alloc, '{');
    for (keys, 0..) |k, idx| {
        if (idx != 0) try buf.append(alloc, ',');
        const kj = try std.json.Stringify.valueAlloc(alloc, k, .{});
        defer alloc.free(kj);
        const vj = try std.json.Stringify.valueAlloc(alloc, map.get(k).?, .{});
        defer alloc.free(vj);
        try buf.appendSlice(alloc, kj);
        try buf.append(alloc, ':');
        try buf.appendSlice(alloc, vj);
    }
    try buf.append(alloc, '}');
    return buf.toOwnedSlice(alloc);
}

/// 解析解密后的明文 JSON 并填入 session map（键/值复制进 sess.alloc 长期持有）。
fn loadMapFromPlain(sess: *Session, plain_json: []const u8) !usize {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var parsed = try std.json.parseFromSlice(std.json.Value, a, plain_json, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidPlaintext;
    if (parsed.value.object.count() > max_entries) return error.PayloadTooLarge;

    var fresh: std.StringHashMapUnmanaged([]u8) = .empty;
    errdefer {
        var it = fresh.keyIterator();
        while (it.next()) |k| sess.alloc.free(k.*);
        fresh.deinit(sess.alloc);
    }
    var it = parsed.value.object.iterator();
    while (it.next()) |kv| {
        const key = kv.key_ptr.*;
        if (!validKey(key)) return error.InvalidPlaintext;
        const vv = kv.value_ptr.*;
        if (vv != .string) return error.InvalidPlaintext;
        const nk = try sess.alloc.dupe(u8, key);
        errdefer sess.alloc.free(nk);
        const nv = try sess.alloc.dupe(u8, vv.string);
        errdefer sess.alloc.free(nv);
        try fresh.put(sess.alloc, nk, nv);
    }
    sess.clearContents();
    sess.map.deinit(sess.alloc);
    sess.map = fresh;
    return sess.map.count();
}

/// 用会话内缓存的 key/salt + 新随机 nonce 加密并写盘。
fn persistSession(ctx: *Ctx, host: *HostChannel) !void {
    const sess = &ctx.sess;
    const rel = sess.rel_path orelse return error.VaultLocked;
    const plain = serializeMap(host.alloc, &sess.map) catch return error.OutOfMemory;
    defer host.alloc.free(plain);
    if (plain.len > core.max_plain_bytes) {
        setErr(host, "TooLarge");
        return error.PayloadTooLarge;
    }
    const env = core.encryptWithKey(host.alloc, ctx.io, sess.key, sess.salt, plain) catch |e| {
        setErr(host, if (e == error.PayloadTooLarge) "TooLarge" else "CryptoError");
        return e;
    };
    defer host.alloc.free(env);

    var reply = host.fsWrite("appData", rel, env) catch {
        setErr(host, "FsFailed");
        return error.FsFailed;
    };
    defer reply.deinit(host.alloc);
    switch (reply) {
        .ok => return,
        .err => |msg| {
            _ = msg;
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
    }
}

fn toolCreate(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var parsed = std.json.parseFromSlice(std.json.Value, a, args_json, .{}) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const o = parsed.value.object;
    const path_v = o.get("path") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const pw_v = o.get("password") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (path_v != .string or pw_v != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    var overwrite = false;
    if (o.get("overwrite")) |ov| {
        if (ov != .bool) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        overwrite = ov.bool;
    }

    const rel = normalizePath(host.alloc, path_v.string) catch {
        setErr(host, "InvalidPath");
        return error.InvalidPath;
    };
    defer host.alloc.free(rel);

    core.checkPassword(pw_v.string) catch {
        setErr(host, "WeakPassword");
        return error.WeakPassword;
    };

    // 默认拒绝覆盖已存在保险库文件
    var read_reply = host.fsRead("appData", rel) catch {
        setErr(host, "FsFailed");
        return error.FsFailed;
    };
    defer read_reply.deinit(host.alloc);
    switch (read_reply) {
        .ok => {
            if (!overwrite) {
                setErr(host, "AlreadyExists");
                return error.AlreadyExists;
            }
        },
        .err => |m| {
            if (std.mem.indexOf(u8, m, "NotFound") == null) {
                setErr(host, "FsFailed");
                return error.FsFailed;
            }
        },
    }

    const created = core.createEnvelope(host.alloc, ctx.io, pw_v.string, "{}") catch |e| {
        setErr(host, if (e == error.WeakPassword) "WeakPassword" else "CryptoError");
        return e;
    };
    defer host.alloc.free(created.envelope);

    var wreply = host.fsWrite("appData", rel, created.envelope) catch {
        setErr(host, "FsFailed");
        return error.FsFailed;
    };
    defer wreply.deinit(host.alloc);
    switch (wreply) {
        .err => {
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
        .ok => {},
    }

    ctx.sess.lockAndWipe();
    ctx.sess.key = created.key;
    ctx.sess.salt = created.salt;
    ctx.sess.rel_path = ctx.sess.alloc.dupe(u8, rel) catch {
        core.wipeKey(&ctx.sess.key);
        setErr(host, "OutOfMemory");
        return error.OutOfMemory;
    };
    ctx.sess.unlocked = true;

    const path_q = try std.json.Stringify.valueAlloc(host.alloc, rel, .{});
    defer host.alloc.free(path_q);
    return std.fmt.allocPrint(host.alloc, "{{\"ok\":true,\"created\":true,\"path\":{s}}}", .{path_q});
}

fn toolOpen(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var parsed = std.json.parseFromSlice(std.json.Value, a, args_json, .{}) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const o = parsed.value.object;
    const path_v = o.get("path") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const pw_v = o.get("password") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (path_v != .string or pw_v != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }

    const rel = normalizePath(host.alloc, path_v.string) catch {
        setErr(host, "InvalidPath");
        return error.InvalidPath;
    };
    defer host.alloc.free(rel);

    core.checkPassword(pw_v.string) catch {
        setErr(host, "WeakPassword");
        return error.WeakPassword;
    };

    var reply = host.fsRead("appData", rel) catch {
        setErr(host, "FsFailed");
        return error.FsFailed;
    };
    defer reply.deinit(host.alloc);

    const file_bytes: []u8 = switch (reply) {
        .ok => |payload| blk: {
            var p = std.json.parseFromSlice(std.json.Value, a, payload, .{}) catch {
                setErr(host, "FsFailed");
                return error.FsFailed;
            };
            defer p.deinit();
            if (p.value != .object) {
                setErr(host, "FsFailed");
                return error.FsFailed;
            }
            const b64v = p.value.object.get("data_b64") orelse {
                setErr(host, "FsFailed");
                return error.FsFailed;
            };
            if (b64v != .string) {
                setErr(host, "FsFailed");
                return error.FsFailed;
            }
            const n = std.base64.standard.Decoder.calcSizeForSlice(b64v.string) catch {
                setErr(host, "InvalidVaultFormat");
                return error.InvalidVaultFormat;
            };
            if (n > core.max_envelope_bytes) {
                setErr(host, "TooLarge");
                return error.PayloadTooLarge;
            }
            const bytes = host.alloc.alloc(u8, n) catch return error.OutOfMemory;
            std.base64.standard.Decoder.decode(bytes, b64v.string) catch {
                host.alloc.free(bytes);
                setErr(host, "InvalidVaultFormat");
                return error.InvalidVaultFormat;
            };
            break :blk bytes;
        },
        .err => |m| {
            if (std.mem.indexOf(u8, m, "NotFound") != null) {
                setErr(host, "VaultNotFound");
                return error.VaultNotFound;
            }
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
    };
    defer host.alloc.free(file_bytes);

    var opened = core.openEnvelope(host.alloc, ctx.io, pw_v.string, file_bytes) catch |e| {
        switch (e) {
            error.AuthenticationFailed => setErr(host, "AuthenticationFailed"),
            error.WeakPassword => setErr(host, "WeakPassword"),
            error.PayloadTooLarge => setErr(host, "TooLarge"),
            else => setErr(host, "InvalidVaultFormat"),
        }
        return e;
    };
    defer host.alloc.free(opened.plain_json);
    errdefer core.wipeKey(&opened.key);

    // 先分配新路径并解析明文 KV 成功后，再原子替换会话状态（避免半更新状态）
    const new_rel = ctx.sess.alloc.dupe(u8, rel) catch return error.OutOfMemory;
    const count = loadMapFromPlain(&ctx.sess, opened.plain_json) catch {
        ctx.sess.alloc.free(new_rel);
        setErr(host, "InvalidVaultFormat");
        return error.InvalidVaultFormat;
    };
    _ = count;
    if (ctx.sess.rel_path) |p| ctx.sess.alloc.free(p);
    ctx.sess.rel_path = new_rel;
    ctx.sess.key = opened.key;
    ctx.sess.salt = opened.salt;
    ctx.sess.unlocked = true;

    const path_q = try std.json.Stringify.valueAlloc(host.alloc, rel, .{});
    defer host.alloc.free(path_q);
    return std.fmt.allocPrint(host.alloc, "{{\"ok\":true,\"keys\":{d},\"path\":{s}}}", .{ ctx.sess.map.count(), path_q });
}

fn toolSet(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    if (!ctx.sess.unlocked) {
        setErr(host, "VaultLocked");
        return error.VaultLocked;
    }
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var parsed = std.json.parseFromSlice(std.json.Value, a, args_json, .{}) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const kv = parsed.value.object.get("key") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const vv = parsed.value.object.get("value") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (kv != .string or vv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    if (!validKey(kv.string)) {
        setErr(host, "InvalidKey");
        return error.InvalidKey;
    }
    if (vv.string.len > max_value_bytes) {
        setErr(host, "TooLarge");
        return error.TooLarge;
    }
    if (!ctx.sess.map.contains(kv.string) and ctx.sess.map.count() >= max_entries) {
        setErr(host, "TooLarge");
        return error.TooLarge;
    }

    try ctx.sess.setEntry(kv.string, vv.string);
    try persistSession(ctx, host);
    return std.fmt.allocPrint(host.alloc, "{{\"ok\":true,\"size\":{d}}}", .{vv.string.len});
}

fn toolGet(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    if (!ctx.sess.unlocked) {
        setErr(host, "VaultLocked");
        return error.VaultLocked;
    }
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var parsed = std.json.parseFromSlice(std.json.Value, a, args_json, .{}) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const kv = parsed.value.object.get("key") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (kv != .string or !validKey(kv.string)) {
        setErr(host, "InvalidKey");
        return error.InvalidKey;
    }
    if (ctx.sess.map.get(kv.string)) |val| {
        const vj = try std.json.Stringify.valueAlloc(host.alloc, val, .{});
        defer host.alloc.free(vj);
        return std.fmt.allocPrint(host.alloc, "{{\"found\":true,\"value\":{s}}}", .{vj});
    }
    return host.alloc.dupe(u8, "{\"found\":false,\"value\":null}");
}

fn toolDelete(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    if (!ctx.sess.unlocked) {
        setErr(host, "VaultLocked");
        return error.VaultLocked;
    }
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var parsed = std.json.parseFromSlice(std.json.Value, a, args_json, .{}) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const kv = parsed.value.object.get("key") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (kv != .string or !validKey(kv.string)) {
        setErr(host, "InvalidKey");
        return error.InvalidKey;
    }
    const removed = ctx.sess.removeEntry(kv.string);
    try persistSession(ctx, host);
    return std.fmt.allocPrint(host.alloc, "{{\"ok\":true,\"deleted\":{s}}}", .{if (removed) "true" else "false"});
}

fn toolKeys(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    _ = args_json;
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    if (!ctx.sess.unlocked) {
        setErr(host, "VaultLocked");
        return error.VaultLocked;
    }
    const keys = try host.alloc.alloc([]const u8, ctx.sess.map.count());
    defer host.alloc.free(keys);
    var i: usize = 0;
    var it = ctx.sess.map.keyIterator();
    while (it.next()) |k| : (i += 1) keys[i] = k.*;
    std.mem.sort([]const u8, keys, {}, kvLessThan);

    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.appendSlice(host.alloc, "{\"keys\":[");
    for (keys, 0..) |k, idx| {
        if (idx != 0) try buf.append(host.alloc, ',');
        const kj = try std.json.Stringify.valueAlloc(host.alloc, k, .{});
        defer host.alloc.free(kj);
        try buf.appendSlice(host.alloc, kj);
    }
    try buf.appendSlice(host.alloc, "]}");
    return buf.toOwnedSlice(host.alloc);
}

fn toolLock(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    _ = args_json;
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    ctx.sess.lockAndWipe();
    return host.alloc.dupe(u8, "{\"ok\":true,\"locked\":true}");
}

fn toolStatus(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    _ = args_json;
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    const sess = &ctx.sess;
    if (sess.rel_path) |p| {
        const pq = try std.json.Stringify.valueAlloc(host.alloc, p, .{});
        defer host.alloc.free(pq);
        return std.fmt.allocPrint(host.alloc, "{{\"locked\":{s},\"path\":{s},\"keyCount\":{d}}}", .{ if (sess.unlocked) "false" else "true", pq, sess.map.count() });
    }
    return std.fmt.allocPrint(host.alloc, "{{\"locked\":true,\"path\":null,\"keyCount\":0}}", .{});
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();

    var ctx = Ctx{ .io = threaded.io(), .sess = .{} };
    defer ctx.sess.lockAndWipe();

    const obj_schema = "{\"type\":\"object\"}";
    const tools = [_]Tool{
        .{ .name = "create", .description = "创建并解锁新保险库（默认拒绝覆盖）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"password\":{\"type\":\"string\"},\"overwrite\":{\"type\":\"boolean\"}},\"required\":[\"path\",\"password\"]}", .handler = toolCreate },
        .{ .name = "open", .description = "用口令打开并解锁已有保险库", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"password\":{\"type\":\"string\"}},\"required\":[\"path\",\"password\"]}", .handler = toolOpen },
        .{ .name = "set", .description = "写入字符串键值并加密落盘", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"key\":{\"type\":\"string\"},\"value\":{\"type\":\"string\"}},\"required\":[\"key\",\"value\"]}", .handler = toolSet },
        .{ .name = "get", .description = "读取键值（不存在返回 found:false）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"key\":{\"type\":\"string\"}},\"required\":[\"key\"]}", .handler = toolGet },
        .{ .name = "delete", .description = "删除指定键并加密落盘（幂等）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"key\":{\"type\":\"string\"}},\"required\":[\"key\"]}", .handler = toolDelete },
        .{ .name = "keys", .description = "按字典序列出全部键名", .input_schema_json = obj_schema, .handler = toolKeys },
        .{ .name = "lock", .description = "锁定保险库并清零内存中的密钥与明文", .input_schema_json = obj_schema, .handler = toolLock },
        .{ .name = "status", .description = "查询锁定状态、当前路径与键数（不含值）", .input_schema_json = obj_schema, .handler = toolStatus },
    };

    var server = Server.init(.{
        .name = "vault",
        .version = "1.0.0",
        .tools = &tools,
        .ctx = &ctx,
    });
    try server.serveStdio(std.heap.page_allocator);
}
