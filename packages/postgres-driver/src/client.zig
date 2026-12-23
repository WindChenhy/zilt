//! PostgreSQL 会话客户端（明文 TCP 线协议 Protocol 3.0，Simple Query）与 `sql.DriverSession` VTable 适配。
//! 每次 `openDriver` 建立真实连接并完成 Startup + 认证 + ReadyForQuery；任何连接/认证/查询失败均明确报错，
//! 绝不静默回退 SQLite。返回 JSON 格式与 SQLite 驱动完全一致：query → `[{"col":v,...}]`，execute → `{"changes":N,"last_id":0}`。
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
    arena: std.heap.ArenaAllocator, // 持有 DSN 字符串与 SCRAM first_bare 等会话期字符串
    threaded: std.Io.Threaded,
    stream: std.Io.net.Stream,
    rbuf: []u8,
    wbuf: []u8,
    sr: std.Io.net.Stream.Reader,
    sw: std.Io.net.Stream.Writer,

    fn writeBytes(self: *Client, bytes: []const u8) !void {
        self.sw.interface.writeAll(bytes) catch return error.DriverWriteFailed;
        self.sw.interface.flush() catch return error.DriverWriteFailed;
    }

    /// 发送带 1 字节类型的常规消息 `[type][len BE][payload]`（调用方自备完整 payload）。
    fn sendMsg(self: *Client, kind: u8, payload: []const u8) !void {
        if (payload.len + 4 > proto.max_message_size) return error.DriverProtocolError;
        var hdr: [5]u8 = undefined;
        hdr[0] = kind;
        std.mem.writeInt(u32, hdr[1..5], @intCast(payload.len + 4), .big);
        const w = &self.sw.interface;
        w.writeAll(&hdr) catch return error.DriverWriteFailed;
        if (payload.len > 0) w.writeAll(payload) catch return error.DriverWriteFailed;
        w.flush() catch return error.DriverWriteFailed;
    }

    fn readMsg(self: *Client) !proto.Message {
        return proto.readMessage(self.gpa, &self.sr.interface) catch return error.DriverReadFailed;
    }

    fn sendPassword(self: *Client, secret: []const u8, nul_terminate: bool) !void {
        const body = try proto.buildPasswordPayload(self.gpa, secret, nul_terminate);
        defer self.gpa.free(body);
        try self.sendMsg('p', body);
    }

    /// 发送 Simple Query（'Q'，负载末尾带 NUL）。供 BEGIN/COMMIT/DDL 与 execJson 共用。
    fn sendQuery(self: *Client, query_text: []const u8) !void {
        if (std.mem.indexOfScalar(u8, query_text, 0) != null) return error.DriverProtocolError;
        if (query_text.len + 5 > proto.max_message_size) return error.DriverProtocolError;
        var hdr: [5]u8 = undefined;
        hdr[0] = 'Q';
        std.mem.writeInt(u32, hdr[1..5], @intCast(query_text.len + 5), .big);
        const w = &self.sw.interface;
        w.writeAll(&hdr) catch return error.DriverWriteFailed;
        if (query_text.len > 0) w.writeAll(query_text) catch return error.DriverWriteFailed;
        w.writeAll(&.{0}) catch return error.DriverWriteFailed;
        w.flush() catch return error.DriverWriteFailed;
    }

    fn runSimpleOk(self: *Client, stmt_sql: []const u8) !void {
        try self.sendQuery(stmt_sql);
        while (true) {
            const m = try self.readMsg();
            defer self.gpa.free(m.payload);
            switch (m.kind) {
                'E' => {
                    var ea = std.heap.ArenaAllocator.init(self.gpa);
                    defer ea.deinit();
                    const ei = proto.parseErrorResponse(ea.allocator(), m.payload) catch {
                        std.debug.print("[pg] ERR (unparsed)\n", .{});
                        return error.DriverQueryFailed;
                    };
                    std.debug.print("[pg] ERR {s}: {s}\n", .{ ei.code, ei.message });
                    return error.DriverQueryFailed;
                },
                'Z' => return,
                else => {}, // T/D/C/I/N 等忽略
            }
        }
    }

    /// 执行简单查询并返回调用方 `out_alloc` 所有的 JSON 字符串。
    fn execJson(self: *Client, out_alloc: std.mem.Allocator, stmt_sql: []const u8, params: []const sql.SqlValue, collect: bool) ![]u8 {
        const bound = try sql.bindSqlLiterals(out_alloc, stmt_sql, params, .postgresql);
        defer out_alloc.free(bound);
        try self.sendQuery(bound);

        var arena_state = std.heap.ArenaAllocator.init(self.gpa);
        defer arena_state.deinit();
        const aa = arena_state.allocator();

        var col_names: []const []const u8 = &.{};
        var cols_info: []const proto.ColumnInfo = &.{};
        var rows: std.ArrayListUnmanaged([]const sql.SqlValue) = .empty;
        var changes: u64 = 0;

        while (true) {
            const m = try self.readMsg();
            defer self.gpa.free(m.payload);
            switch (m.kind) {
                'T' => {
                    const infos = proto.parseRowDescription(aa, m.payload) catch return error.DriverProtocolError;
                    cols_info = infos;
                    const names = try aa.alloc([]const u8, infos.len);
                    for (infos, 0..) |ci, idx| names[idx] = ci.name;
                    col_names = names;
                },
                'D' => {
                    if (collect) {
                        if (cols_info.len == 0) return error.DriverProtocolError;
                        const row = try proto.parseDataRow(aa, m.payload, cols_info);
                        try rows.append(aa, row);
                    }
                },
                'C' => {
                    changes = proto.commandCompleteChanges(m.payload);
                },
                'I', 'N', 'A', 'S', 'G' => {}, // EmptyQuery / Notice / Notification / ParameterStatus / CopyInResponse 头忽略
                'E' => {
                    const ei = proto.parseErrorResponse(aa, m.payload) catch {
                        return error.DriverQueryFailed;
                    };
                    std.debug.print("[pg] query ERR {s}: {s}\n", .{ ei.code, ei.message });
                    return error.DriverQueryFailed;
                },
                'Z' => break,
                else => {},
            }
        }

        if (collect) {
            var out: std.ArrayListUnmanaged(u8) = .empty;
            errdefer out.deinit(out_alloc);
            if (col_names.len == 0) {
                try out.appendSlice(out_alloc, "[]");
            } else {
                try sql.serializeRows(out_alloc, &out, .{ .columns = col_names, .rows = rows.items });
            }
            return out.toOwnedSlice(out_alloc);
        }
        return std.fmt.allocPrint(out_alloc, "{{\"changes\":{d},\"last_id\":0}}", .{changes});
    }

    fn ptr(conn: sql.Connection) *Client {
        return @ptrCast(@alignCast(conn));
    }

    fn vClose(conn: sql.Connection, alloc: std.mem.Allocator) void {
        const c = ptr(conn);
        // 尽力发送 Terminate（'X'，长度 4）并关闭 TCP
        const term = [_]u8{ 'X', 0x00, 0x00, 0x00, 0x04 };
        c.sw.interface.writeAll(&term) catch {};
        c.sw.interface.flush() catch {};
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
        return ptr(conn).runSimpleOk("BEGIN");
    }

    fn vCommit(conn: sql.Connection, alloc: std.mem.Allocator) anyerror!void {
        _ = alloc;
        return ptr(conn).runSimpleOk("COMMIT");
    }

    fn vRollback(conn: sql.Connection, alloc: std.mem.Allocator) anyerror!void {
        _ = alloc;
        return ptr(conn).runSimpleOk("ROLLBACK");
    }

    fn vMigrate(conn: sql.Connection, alloc: std.mem.Allocator, statements: []const []const u8, version: i32) anyerror!void {
        _ = alloc;
        if (version < 0) return error.InvalidMigrationVersion;
        const c = ptr(conn);
        try c.runSimpleOk("BEGIN");
        errdefer c.runSimpleOk("ROLLBACK") catch {};
        for (statements) |st| {
            const j = try c.execJson(c.gpa, st, &.{}, false);
            c.gpa.free(j);
        }
        try c.runSimpleOk("CREATE TABLE IF NOT EXISTS zilt_schema_migrations (id INT NOT NULL PRIMARY KEY, version INT NOT NULL)");
        const set_ver = try std.fmt.allocPrint(c.gpa, "INSERT INTO zilt_schema_migrations (id, version) VALUES (1, {d}) ON CONFLICT (id) DO UPDATE SET version = EXCLUDED.version", .{version});
        defer c.gpa.free(set_ver);
        try c.runSimpleOk(set_ver);
        try c.runSimpleOk("COMMIT");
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

/// 打开 PostgreSQL 连接并完成认证，返回 `sql.DriverSession`（调用方以同一 alloc 调用 `session.close(alloc)`）。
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
        std.debug.print("[pg] connect {s}:{d} failed: {s}\n", .{ t.host, t.port, @errorName(e) });
        return error.DriverConnectFailed;
    };
    errdefer c.stream.close(io);

    c.rbuf = try alloc.alloc(u8, rbuf_size);
    errdefer alloc.free(c.rbuf);
    c.wbuf = try alloc.alloc(u8, wbuf_size);
    errdefer alloc.free(c.wbuf);
    c.sr = c.stream.reader(io, c.rbuf);
    c.sw = c.stream.writer(io, c.wbuf);

    // StartupMessage（无类型字节：[len:4 BE][payload]）
    const startup_payload = try proto.buildStartupPayload(alloc, t.user, t.database);
    defer alloc.free(startup_payload);
    {
        var hdr: [4]u8 = undefined;
        std.mem.writeInt(u32, &hdr, @intCast(startup_payload.len + 4), .big);
        const w = &c.sw.interface;
        w.writeAll(&hdr) catch return error.DriverWriteFailed;
        w.writeAll(startup_payload) catch return error.DriverWriteFailed;
        w.flush() catch return error.DriverWriteFailed;
    }

    var authenticated = false;
    var first_bare: ?[]u8 = null;
    var expected_ssig: ?[32]u8 = null;
    var rounds: usize = 0;
    while (rounds < 24) : (rounds += 1) {
        const m = try c.readMsg();
        defer alloc.free(m.payload);

        switch (m.kind) {
            'R' => {
                if (m.payload.len < 4) return error.DriverProtocolError;
                const code = std.mem.readInt(u32, m.payload[0..4], .big);
                switch (code) {
                    0 => authenticated = true, // AuthenticationOk（后续跟 S/K/Z）
                    3 => { // CleartextPassword
                        try c.sendPassword(t.password, true);
                    },
                    5 => { // MD5Password（payload[4..8] 为 4 字节 salt）
                        if (m.payload.len < 8) return error.DriverProtocolError;
                        const salt4: *const [4]u8 = m.payload[4..8];
                        const tok = try auth.md5Password(alloc, t.user, t.password, salt4);
                        defer alloc.free(tok);
                        try c.sendPassword(tok, true);
                    },
                    10 => { // SASL：机制列表（NUL 分隔、双 NUL 结尾）
                        var found = false;
                        var it = std.mem.splitScalar(u8, m.payload[4..], 0);
                        while (it.next()) |mech| {
                            if (mech.len == 0) break;
                            if (std.mem.eql(u8, mech, "SCRAM-SHA-256")) found = true;
                        }
                        if (!found) return error.UnsupportedAuthMethod;

                        var rnd: [16]u8 = undefined;
                        io.random(&rnd);
                        var nonce_hex: [32]u8 = undefined;
                        const hex_chars = "0123456789abcdef";
                        for (rnd, 0..) |b, idx| {
                            nonce_hex[idx * 2] = hex_chars[b >> 4];
                            nonce_hex[idx * 2 + 1] = hex_chars[b & 0xf];
                        }
                        const bare = try auth.scramFirstBare(c.arena.allocator(), t.user, &nonce_hex);
                        first_bare = bare;
                        const full_first = try std.fmt.allocPrint(alloc, "n,,{s}", .{bare});
                        defer alloc.free(full_first);
                        const sasl_init = try proto.buildSaslInitialPayload(alloc, "SCRAM-SHA-256", full_first);
                        defer alloc.free(sasl_init);
                        try c.sendMsg('p', sasl_init);
                    },
                    11 => { // SASLContinue
                        const bare = first_bare orelse return error.DriverProtocolError;
                        const sfirst_raw = m.payload[4..];
                        const res = try auth.scramContinue(alloc, t.password, bare, sfirst_raw);
                        expected_ssig = res.server_signature;
                        defer alloc.free(res.client_final);
                        try c.sendMsg('p', res.client_final);
                    },
                    12 => { // SASLFinal（含服务端签名 v=）
                        const want = expected_ssig orelse return error.DriverProtocolError;
                        auth.verifyServerFinal(&want, m.payload[4..]) catch return error.DriverAuthFailed;
                    },
                    else => {
                        std.debug.print("[pg] unsupported auth code {d}\n", .{code});
                        return error.UnsupportedAuthMethod;
                    },
                }
            },
            'S', 'K', 'N' => {}, // ParameterStatus / BackendKeyData / NoticeResponse 忽略
            'Z' => {
                if (!authenticated) return error.DriverAuthFailed;
                return .{ .engine = .postgresql, .conn = c, .vtable = &Client.vtable };
            },
            'E' => {
                var ea = std.heap.ArenaAllocator.init(alloc);
                defer ea.deinit();
                const ei = proto.parseErrorResponse(ea.allocator(), m.payload) catch {
                    return error.DriverAuthFailed;
                };
                std.debug.print("[pg] startup ERR {s} ({s}): {s}\n", .{ ei.code, ei.severity, ei.message });
                // SQLSTATE 28xxx（invalid_password / invalid_authorization_specification）归为认证失败，其余归为连接被拒
                if (std.mem.startsWith(u8, ei.code, "28")) return error.DriverAuthFailed;
                return error.DriverConnectFailed;
            },
            'v' => return error.UnsupportedProtocol, // NegotiateProtocolVersion：不支持 _pq_ 扩展参数
            else => return error.DriverProtocolError,
        }
    }
    return error.DriverProtocolError;
}

test "pg client: 本地关闭端口连接失败明确返回 DriverConnectFailed（不回退 sqlite）" {
    try std.testing.expectError(error.DriverConnectFailed, openDriver(std.testing.allocator, "postgres://alice:pw@127.0.0.1:1/testdb"));
}

test "pg client: 跨引擎 URL 与不支持 sslmode 拒绝" {
    try std.testing.expectError(error.InvalidDriverTarget, openDriver(std.testing.allocator, "mysql://u@127.0.0.1/db"));
    try std.testing.expectError(error.UnsupportedTlsMode, openDriver(std.testing.allocator, "postgres://u@127.0.0.1:1/db?sslmode=require"));
}
