//! MySQL 会话客户端（TCP 线协议，同步阻塞 IO）与 `sql.Driver` VTable 适配。
//! 每次 `openDriver` 建立真实 TCP 连接并完成握手认证；任何连接/认证/查询失败均明确返回错误，
//! 绝不静默降级到 SQLite 或其他引擎。
const std = @import("std");
const sql = @import("sql");
const dsn = @import("dsn.zig");
const auth = @import("auth.zig");
const proto = @import("protocol.zig");

const rbuf_size: usize = 64 * 1024;
const wbuf_size: usize = 64 * 1024;

fn dial(io: std.Io, host: []const u8, port: u16) !std.Io.net.Stream {
    if (std.Io.net.IpAddress.resolve(io, host, port)) |addr| {
        return addr.connect(io, .{ .mode = .stream });
    } else |_| {}
    const hn = std.Io.net.HostName.init(host) catch return error.DriverConnectFailed;
    return hn.connect(io, port, .{ .mode = .stream });
}

pub const Client = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator,
    threaded: std.Io.Threaded,
    stream: std.Io.net.Stream,
    rbuf: []u8,
    wbuf: []u8,
    sr: std.Io.net.Stream.Reader,
    sw: std.Io.net.Stream.Writer,

    fn sendComQuery(self: *Client, query_text: []const u8) !void {
        const payload = try self.gpa.alloc(u8, query_text.len + 1);
        defer self.gpa.free(payload);
        payload[0] = proto.COM_QUERY;
        @memcpy(payload[1..], query_text);
        proto.writePacket(&self.sw.interface, 0, payload) catch return error.DriverWriteFailed;
    }

    fn readPacket(self: *Client) !proto.Packet {
        return proto.readPacket(self.gpa, &self.sr.interface) catch |e| {
            std.debug.print("[mysql] read packet failed: {s}\n", .{@errorName(e)});
            return error.DriverReadFailed;
        };
    }

    fn runOk(self: *Client, stmt_sql: []const u8) !void {
        try self.sendComQuery(stmt_sql);
        const p = try self.readPacket();
        defer self.gpa.free(p.payload);
        if (proto.isErrPacket(p.payload)) {
            const ei = proto.parseErrPacket(p.payload);
            std.debug.print("[mysql] ERR {d} ({s}): {s}\n", .{ ei.code, ei.sqlstate, ei.message });
            return error.DriverQueryFailed;
        }
        if (!proto.isOkPacket(p.payload)) return error.DriverProtocolError;
    }

    /// 发送查询并读取响应；`collect=true` 返回行集 JSON，`false` 返回 `{"changes":N,"last_id":M}`。
    fn execJson(self: *Client, out_alloc: std.mem.Allocator, stmt_sql: []const u8, params: []const sql.SqlValue, collect: bool) ![]u8 {
        const bound = try sql.bindSqlLiterals(out_alloc, stmt_sql, params, .mysql);
        defer out_alloc.free(bound);
        try self.sendComQuery(bound);

        var arena_state = std.heap.ArenaAllocator.init(self.gpa);
        defer arena_state.deinit();
        const aa = arena_state.allocator();

        const first = try self.readPacket();
        if (proto.isErrPacket(first.payload)) {
            const ei = proto.parseErrPacket(first.payload);
            std.debug.print("[mysql] ERR {d} ({s}): {s}\n", .{ ei.code, ei.sqlstate, ei.message });
            self.gpa.free(first.payload);
            return error.DriverQueryFailed;
        }
        if (proto.isOkPacket(first.payload)) {
            defer self.gpa.free(first.payload);
            if (collect) return out_alloc.dupe(u8, "[]");
            const ok = try proto.parseOkPacket(first.payload);
            return std.fmt.allocPrint(out_alloc, "{{\"changes\":{d},\"last_id\":{d}}}", .{ ok.affected_rows, ok.last_insert_id });
        }

        // 结果集：首包是列数 lenenc int
        var pos: usize = 0;
        const ncols_u64 = (try proto.readLenEncInt(first.payload, &pos)) orelse {
            self.gpa.free(first.payload);
            return error.DriverProtocolError;
        };
        self.gpa.free(first.payload);
        if (ncols_u64 == 0 or ncols_u64 > 4096) return error.DriverProtocolError;
        const ncols: usize = @intCast(ncols_u64);

        const names = try aa.alloc([]const u8, ncols);
        const types = try aa.alloc(u8, ncols);
        for (0..ncols) |ci| {
            const cp = try self.readPacket();
            defer self.gpa.free(cp.payload);
            if (proto.isErrPacket(cp.payload)) return error.DriverQueryFailed;
            const cd = proto.parseColumnDef(cp.payload) catch return error.DriverProtocolError;
            names[ci] = try aa.dupe(u8, cd.name);
            types[ci] = cd.type_code;
        }
        // 列定义 EOF
        {
            const eof = try self.readPacket();
            defer self.gpa.free(eof.payload);
            if (proto.isErrPacket(eof.payload)) return error.DriverQueryFailed;
            if (!proto.isEofPacket(eof.payload)) return error.DriverProtocolError;
        }

        var rows: std.ArrayListUnmanaged([]const sql.SqlValue) = .empty;
        while (true) {
            const rp = try self.readPacket();
            defer self.gpa.free(rp.payload);
            if (proto.isEofPacket(rp.payload)) break;
            if (proto.isErrPacket(rp.payload)) {
                const ei = proto.parseErrPacket(rp.payload);
                std.debug.print("[mysql] row ERR {d}: {s}\n", .{ ei.code, ei.message });
                return error.DriverQueryFailed;
            }
            const row = try proto.parseTextRow(aa, rp.payload, types);
            if (collect) try rows.append(aa, row);
        }

        if (!collect) return out_alloc.dupe(u8, "{\"changes\":0,\"last_id\":0}");
        var out: std.ArrayListUnmanaged(u8) = .empty;
        errdefer out.deinit(out_alloc);
        try sql.serializeRows(out_alloc, &out, .{ .columns = names, .rows = rows.items });
        return out.toOwnedSlice(out_alloc);
    }

    fn ptr(conn: sql.Connection) *Client {
        return @ptrCast(@alignCast(conn));
    }

    fn vClose(conn: sql.Connection, alloc: std.mem.Allocator) void {
        const c = ptr(conn);
        // 尽力发送 COM_QUIT（连接已断开时忽略错误）
        const quit = [_]u8{ proto.COM_QUIT };
        proto.writePacket(&c.sw.interface, 0, &quit) catch {};
        c.stream.close(c.threaded.io());
        c.gpa.free(c.rbuf);
        c.gpa.free(c.wbuf);
        c.threaded.deinit();
        c.arena.deinit();
        alloc.destroy(c);
    }

    fn vQuery(conn: sql.Connection, alloc: std.mem.Allocator, sql_text: []const u8, params: []const sql.SqlValue) anyerror![]u8 {
        return ptr(conn).execJson(alloc, sql_text, params, true);
    }

    fn vExecute(conn: sql.Connection, alloc: std.mem.Allocator, sql_text: []const u8, params: []const sql.SqlValue) anyerror![]u8 {
        return ptr(conn).execJson(alloc, sql_text, params, false);
    }

    fn vBegin(conn: sql.Connection, alloc: std.mem.Allocator) anyerror!void {
        _ = alloc;
        return ptr(conn).runOk("BEGIN");
    }

    fn vCommit(conn: sql.Connection, alloc: std.mem.Allocator) anyerror!void {
        _ = alloc;
        return ptr(conn).runOk("COMMIT");
    }

    fn vRollback(conn: sql.Connection, alloc: std.mem.Allocator) anyerror!void {
        _ = alloc;
        return ptr(conn).runOk("ROLLBACK");
    }

    fn vMigrate(conn: sql.Connection, alloc: std.mem.Allocator, statements: []const []const u8, version: i32) anyerror!void {
        _ = alloc;
        if (version < 0) return error.InvalidMigrationVersion;
        const c = ptr(conn);
        try c.runOk("BEGIN");
        errdefer c.runOk("ROLLBACK") catch {};
        for (statements) |st| {
            const j = try c.execJson(c.gpa, st, &.{}, false);
            c.gpa.free(j);
        }
        try c.runOk("CREATE TABLE IF NOT EXISTS zilt_schema_migrations (id INT NOT NULL PRIMARY KEY, version INT NOT NULL)");
        const set_ver = try std.fmt.allocPrint(c.gpa, "REPLACE INTO zilt_schema_migrations (id, version) VALUES (1, {d})", .{version});
        defer c.gpa.free(set_ver);
        try c.runOk(set_ver);
        try c.runOk("COMMIT");
    }

    const vtable = sql.DriverVTable{
        .close = vClose,
        .query = vQuery,
        .execute = vExecute,
        .begin = vBegin,
        .commit = vCommit,
        .rollback = vRollback,
        .migrate = vMigrate,
    };
};

/// 打开 MySQL 连接并完成认证，返回 `sql.DriverSession`（调用方负责 `session.close(alloc)`）。
pub fn openDriver(alloc: std.mem.Allocator, target_raw: []const u8) anyerror!sql.DriverSession {
    const c = try alloc.create(Client);
    c.* = .{
        .gpa = alloc,
        .arena = std.heap.ArenaAllocator.init(alloc),
        .threaded = undefined,
        .stream = undefined,
        .rbuf = &.{},
        .wbuf = &.{},
        .sr = undefined,
        .sw = undefined,
    };
    errdefer {
        c.arena.deinit();
        alloc.destroy(c);
    }

    const t = try dsn.parseTarget(c.arena.allocator(), target_raw);

    c.threaded = .init(alloc, .{});
    errdefer c.threaded.deinit();
    const io = c.threaded.io();

    c.stream = dial(io, t.host, t.port) catch |e| {
        std.debug.print("[mysql] connect {s}:{d} failed: {s}\n", .{ t.host, t.port, @errorName(e) });
        return error.DriverConnectFailed;
    };
    errdefer c.stream.close(io);

    c.rbuf = try alloc.alloc(u8, rbuf_size);
    errdefer alloc.free(c.rbuf);
    c.wbuf = try alloc.alloc(u8, wbuf_size);
    errdefer alloc.free(c.wbuf);
    c.sr = c.stream.reader(io, c.rbuf);
    c.sw = c.stream.writer(io, c.wbuf);

    // 握手包（seq=0）
    const hp = proto.readPacket(alloc, &c.sr.interface) catch return error.DriverReadFailed;
    if (proto.isErrPacket(hp.payload)) {
        const ei = proto.parseErrPacket(hp.payload);
        std.debug.print("[mysql] handshake ERR {d} ({s}): {s}\n", .{ ei.code, ei.sqlstate, ei.message });
        alloc.free(hp.payload);
        return error.DriverAuthFailed;
    }
    const hs = proto.parseHandshakeV10(hp.payload) catch |e| {
        alloc.free(hp.payload);
        return e;
    };
    const plugin_name = try c.arena.allocator().dupe(u8, hs.auth_plugin);
    alloc.free(hp.payload);

    const nonce = hs.salt[0..20];
    var token = try auth.tokenForPlugin(alloc, plugin_name, t.password, nonce);
    defer alloc.free(token);
    const resp = try proto.buildHandshakeResponse(alloc, hs.capabilities, t.user, token, t.database, plugin_name);
    defer alloc.free(resp);
    proto.writePacket(&c.sw.interface, 1, resp) catch return error.DriverWriteFailed;

    var expected_seq: u8 = 2;
    var rounds: usize = 0;
    while (rounds < 8) : (rounds += 1) {
        const rp = try proto.readPacket(alloc, &c.sr.interface);
        defer alloc.free(rp.payload);
        if (rp.seq != expected_seq) return error.DriverProtocolError;
        expected_seq +%= 1;
        if (rp.payload.len == 0) return error.DriverProtocolError;

        switch (rp.payload[0]) {
            0x00 => { // OK → 认证通过
                return .{ .engine = .mysql, .conn = c, .vtable = &Client.vtable };
            },
            0xff => {
                const ei = proto.parseErrPacket(rp.payload);
                std.debug.print("[mysql] auth ERR {d} ({s}): {s}\n", .{ ei.code, ei.sqlstate, ei.message });
                return error.DriverAuthFailed;
            },
            0xfe => { // AuthSwitchRequest
                const sw = proto.parseAuthSwitch(rp.payload) catch return error.DriverProtocolError;
                const new_tok = try auth.tokenForPlugin(alloc, sw.plugin, t.password, sw.salt);
                alloc.free(token);
                token = new_tok;
                proto.writePacket(&c.sw.interface, expected_seq, token) catch return error.DriverWriteFailed;
                expected_seq +%= 1;
            },
            0x01 => { // AuthMoreData（caching_sha2_password）
                if (rp.payload.len < 2) return error.DriverProtocolError;
                if (rp.payload[1] == 0x03) continue; // fast auth 成功，下一包应为 OK
                // 0x04 full auth 需 RSA 公钥或 TLS；驱动 v1 不静默发送明文密码
                if (rp.payload[1] == 0x04) return error.UnsupportedAuthMethod;
                return error.DriverProtocolError;
            },
            else => return error.DriverProtocolError,
        }
    }
    return error.DriverProtocolError;
}

test "mysql client: 本地关闭端口连接失败明确返回 DriverConnectFailed（不回退 sqlite）" {
    // 127.0.0.1:1 上无监听服务（与 ws_std 测试同样使用 1 号端口快速 ConnectionRefused）
    try std.testing.expectError(error.DriverConnectFailed, openDriver(std.testing.allocator, "mysql://root:pw@127.0.0.1:1/testdb"));
}

test "mysql client: 非法目标与跨引擎 URL 拒绝" {
    try std.testing.expectError(error.InvalidDriverTarget, openDriver(std.testing.allocator, "postgresql://u@127.0.0.1/db"));
}
