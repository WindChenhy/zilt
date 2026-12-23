//! MySQL 客户端/服务器线协议纯编解码（Protocol::Text）：
//! 包分帧（3 字节 LE 长度 + 1 字节序列号）、HandshakeV10 / HandshakeResponse41、
//! OK / ERR / EOF / AuthSwitch / AuthMoreData、ColumnDefinition41、长度编码整数与字符串。
const std = @import("std");

pub const max_packet_payload: usize = 0x00ff_ffff; // 16 MiB - 1（协议单包上限）
pub const io_read_limit: usize = max_packet_payload + 4;

// Client capability flags（只列驱动用到的子集）
pub const CLIENT_LONG_PASSWORD: u32 = 0x0000_0001;
pub const CLIENT_CONNECT_WITH_DB: u32 = 0x0000_0008;
pub const CLIENT_PROTOCOL_41: u32 = 0x0000_0200;
pub const CLIENT_TRANSACTIONS: u32 = 0x0000_2000;
pub const CLIENT_SECURE_CONNECTION: u32 = 0x0000_8000;
pub const CLIENT_MULTI_RESULTS: u32 = 0x0002_0000;
pub const CLIENT_PLUGIN_AUTH: u32 = 0x0008_0000;

pub const COM_QUIT: u8 = 0x01;
pub const COM_QUERY: u8 = 0x03;

pub const Packet = struct {
    seq: u8,
    payload: []u8,
};

/// 精确读满 `dst`（`readSliceShort` 只保证返回可用部分，循环直到填满或 EOF）。
pub fn readExact(rd: *std.Io.Reader, dst: []u8) !void {
    var off: usize = 0;
    while (off < dst.len) {
        const n = try rd.readSliceShort(dst[off..]);
        if (n == 0) return error.EndOfStream;
        off += n;
    }
}

pub fn readPacket(alloc: std.mem.Allocator, rd: *std.Io.Reader) !Packet {
    var hdr: [4]u8 = undefined;
    try readExact(rd, &hdr);
    const len: usize = @as(usize, hdr[0]) | (@as(usize, hdr[1]) << 8) | (@as(usize, hdr[2]) << 16);
    if (len == 0 or len > max_packet_payload) return error.DriverProtocolError;
    const buf = try alloc.alloc(u8, len);
    errdefer alloc.free(buf);
    try readExact(rd, buf);
    return .{ .seq = hdr[3], .payload = buf };
}

pub fn writePacket(wr: *std.Io.Writer, seq: u8, payload: []const u8) !void {
    if (payload.len > max_packet_payload) return error.PacketTooLarge;
    const len: u32 = @intCast(payload.len);
    const hdr = [4]u8{ @truncate(len), @truncate(len >> 8), @truncate(len >> 16), seq };
    try wr.writeAll(&hdr);
    try wr.writeAll(payload);
    try wr.flush();
}

pub fn encodePacket(alloc: std.mem.Allocator, seq: u8, payload: []const u8) ![]u8 {
    if (payload.len > max_packet_payload) return error.PacketTooLarge;
    const out = try alloc.alloc(u8, payload.len + 4);
    const len: u32 = @intCast(payload.len);
    out[0] = @truncate(len);
    out[1] = @truncate(len >> 8);
    out[2] = @truncate(len >> 16);
    out[3] = seq;
    @memcpy(out[4..], payload);
    return out;
}

fn readCString(payload: []const u8, pos: *usize) ![]const u8 {
    if (pos.* > payload.len) return error.DriverProtocolError;
    const end = std.mem.indexOfScalar(u8, payload[pos.*..], 0) orelse return error.DriverProtocolError;
    const s = payload[pos.* .. pos.* + end];
    pos.* += end + 1;
    return s;
}

pub const HandshakeV10 = struct {
    server_version: []const u8,
    connection_id: u32,
    salt: [20]u8,
    salt_len: usize = 20,
    capabilities: u32,
    charset: u8,
    auth_plugin: []const u8,
};

pub fn parseHandshakeV10(payload: []const u8) !HandshakeV10 {
    if (payload.len > 0 and payload[0] == 0xff) return error.DriverAuthFailed;
    if (payload.len < 1 or payload[0] != 10) return error.UnsupportedProtocol;

    var pos: usize = 1;
    const server_version = try readCString(payload, &pos);
    if (pos + 4 + 8 + 1 + 2 > payload.len) return error.DriverProtocolError;
    const conn_id = std.mem.readInt(u32, payload[pos..][0..4], .little);
    pos += 4;
    var salt: [20]u8 = @splat(0);
    @memcpy(salt[0..8], payload[pos .. pos + 8]);
    pos += 8;
    pos += 1; // filler
    const cap_low = std.mem.readInt(u16, payload[pos..][0..2], .little);
    pos += 2;

    var caps: u32 = cap_low;
    var charset: u8 = 0x21;
    var plugin: []const u8 = "mysql_native_password";
    if (pos >= payload.len) {
        return .{ .server_version = server_version, .connection_id = conn_id, .salt = salt, .salt_len = 8, .capabilities = caps, .charset = charset, .auth_plugin = plugin };
    }
    if (pos + 1 + 2 + 2 + 1 + 10 > payload.len) return error.DriverProtocolError;
    charset = payload[pos];
    pos += 1;
    pos += 2; // status_flags
    const cap_high = std.mem.readInt(u16, payload[pos..][0..2], .little);
    pos += 2;
    caps |= @as(u32, cap_high) << 16;
    const auth_data_len: usize = payload[pos];
    pos += 1;
    pos += 10; // reserved

    var salt_len: usize = 8;
    if ((caps & CLIENT_PLUGIN_AUTH) != 0 and auth_data_len > 8) {
        const seg_want = @max(@as(usize, 13), auth_data_len - 8);
        if (pos > payload.len) return error.DriverProtocolError;
        const seg_taken = @min(seg_want, payload.len - pos);
        const seg = payload[pos .. pos + seg_taken];
        // salt 有效部分为 20 - 8 = 12 字节（末尾常带一个 NUL 终止符）
        const usable = @min(@as(usize, 12), if (seg.len > 0 and seg[seg.len - 1] == 0) seg.len - 1 else seg.len);
        if (seg_taken > 0) {
            // 显式 usize 端点：避免 Zig 0.17 切片界把字面量 8 窄化为 u4 再算 8 + usable
            const salt2_end: usize = @as(usize, 8) + usable;
            @memcpy(salt[8..salt2_end], seg[0..usable]);
            salt_len = salt2_end;
        }
        pos += seg_taken;
        if (pos < payload.len) {
            plugin = readCString(payload, &pos) catch "";
        }
    }
    if (plugin.len == 0) plugin = "mysql_native_password";
    return .{ .server_version = server_version, .connection_id = conn_id, .salt = salt, .salt_len = salt_len, .capabilities = caps, .charset = charset, .auth_plugin = plugin };
}

/// 解析 AuthSwitchRequest（首字节 0xfe）：返回插件名与新 salt（剥离末尾 NUL）。
pub fn parseAuthSwitch(payload: []const u8) !struct { plugin: []const u8, salt: []const u8 } {
    if (payload.len < 2 or payload[0] != 0xfe) return error.DriverProtocolError;
    var pos: usize = 1;
    const plugin = try readCString(payload, &pos);
    var salt = payload[pos..];
    if (salt.len > 0 and salt[salt.len - 1] == 0) salt = salt[0 .. salt.len - 1];
    return .{ .plugin = plugin, .salt = salt };
}

pub fn buildHandshakeResponse(
    alloc: std.mem.Allocator,
    server_caps: u32,
    user: []const u8,
    auth_token: []const u8,
    database: []const u8,
    plugin_name: []const u8,
) ![]u8 {
    var flags: u32 = CLIENT_LONG_PASSWORD | CLIENT_PROTOCOL_41 | CLIENT_TRANSACTIONS | CLIENT_SECURE_CONNECTION | CLIENT_MULTI_RESULTS;
    // CLIENT_PLUGIN_AUTH 需服务端也支持才带插件名；测试/现代服务端恒支持
    if ((server_caps & CLIENT_PLUGIN_AUTH) != 0) flags |= CLIENT_PLUGIN_AUTH;
    const with_db = database.len > 0;
    if (with_db) flags |= CLIENT_CONNECT_WITH_DB;

    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    var hdr_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &hdr_buf, flags, .little);
    try out.appendSlice(alloc, &hdr_buf);
    var maxp: [4]u8 = undefined;
    std.mem.writeInt(u32, &maxp, 16 * 1024 * 1024, .little);
    try out.appendSlice(alloc, &maxp);
    try out.append(alloc, 0x21); // utf8_general_ci（跨版本通用字符集 id）
    const zeros: [23]u8 = @splat(0);
    try out.appendSlice(alloc, &zeros);
    try out.appendSlice(alloc, user);
    try out.append(alloc, 0);
    // CLIENT_SECURE_CONNECTION 下认证响应为 1 字节长度前缀
    if (auth_token.len > 255) return error.DriverProtocolError;
    try out.append(alloc, @intCast(auth_token.len));
    try out.appendSlice(alloc, auth_token);
    if (with_db) {
        try out.appendSlice(alloc, database);
        try out.append(alloc, 0);
    }
    if ((flags & CLIENT_PLUGIN_AUTH) != 0) {
        try out.appendSlice(alloc, plugin_name);
        try out.append(alloc, 0);
    }
    return out.toOwnedSlice(alloc);
}

// ---------------------------------------------------------------------------
// 长度编码整数 / 字符串（Protocol::LengthEncodedInteger）
// ---------------------------------------------------------------------------

pub fn readLenEncInt(buf: []const u8, pos: *usize) !?u64 {
    if (pos.* >= buf.len) return error.DriverProtocolError;
    const b0 = buf[pos.*];
    pos.* += 1;
    switch (b0) {
        0xfb => return null, // NULL
        0xfc => {
            if (pos.* + 2 > buf.len) return error.DriverProtocolError;
            const v = std.mem.readInt(u16, buf[pos.*..][0..2], .little);
            pos.* += 2;
            return v;
        },
        0xfd => {
            if (pos.* + 3 > buf.len) return error.DriverProtocolError;
            const v = @as(u64, buf[pos.*]) | (@as(u64, buf[pos.* + 1]) << 8) | (@as(u64, buf[pos.* + 2]) << 16);
            pos.* += 3;
            return v;
        },
        0xfe => {
            if (pos.* + 8 > buf.len) return error.DriverProtocolError;
            const v = std.mem.readInt(u64, buf[pos.*..][0..8], .little);
            pos.* += 8;
            return v;
        },
        0xff => return error.DriverProtocolError,
        else => return b0,
    }
}

pub fn readLenEncStr(buf: []const u8, pos: *usize) !?[]const u8 {
    const n = (try readLenEncInt(buf, pos)) orelse return null;
    if (n > buf.len or pos.* + n > buf.len) return error.DriverProtocolError;
    const s = buf[pos.* .. pos.* + @as(usize, @intCast(n))];
    pos.* += @intCast(n);
    return s;
}

pub fn appendLenEncInt(out: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator, v: u64) !void {
    if (v < 0xfb) {
        try out.append(alloc, @intCast(v));
    } else if (v <= 0xffff) {
        try out.append(alloc, 0xfc);
        var b: [2]u8 = undefined;
        std.mem.writeInt(u16, &b, @intCast(v), .little);
        try out.appendSlice(alloc, &b);
    } else if (v <= 0xff_ffff) {
        try out.append(alloc, 0xfd);
        try out.append(alloc, @truncate(v));
        try out.append(alloc, @truncate(v >> 8));
        try out.append(alloc, @truncate(v >> 16));
    } else {
        try out.append(alloc, 0xfe);
        var b: [8]u8 = undefined;
        std.mem.writeInt(u64, &b, v, .little);
        try out.appendSlice(alloc, &b);
    }
}

pub fn appendLenEncStr(out: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    try appendLenEncInt(out, alloc, s.len);
    try out.appendSlice(alloc, s);
}

// ---------------------------------------------------------------------------
// OK / ERR / EOF / ColumnDefinition
// ---------------------------------------------------------------------------

pub const OkPacket = struct { affected_rows: u64, last_insert_id: u64, status_flags: u16, warnings: u16 };

pub fn isOkPacket(payload: []const u8) bool {
    return payload.len >= 1 and payload[0] == 0x00;
}

pub fn parseOkPacket(payload: []const u8) !OkPacket {
    if (!isOkPacket(payload)) return error.DriverProtocolError;
    var pos: usize = 1;
    const aff = (try readLenEncInt(payload, &pos)) orelse 0;
    const lid = (try readLenEncInt(payload, &pos)) orelse 0;
    var status: u16 = 0;
    var warns: u16 = 0;
    if (pos + 2 <= payload.len) {
        status = std.mem.readInt(u16, payload[pos..][0..2], .little);
        pos += 2;
    }
    if (pos + 2 <= payload.len) warns = std.mem.readInt(u16, payload[pos..][0..2], .little);
    return .{ .affected_rows = aff, .last_insert_id = lid, .status_flags = status, .warnings = warns };
}

pub const ErrInfo = struct { code: u16, sqlstate: []const u8, message: []const u8 };

pub fn isErrPacket(payload: []const u8) bool {
    return payload.len >= 1 and payload[0] == 0xff;
}

pub fn parseErrPacket(payload: []const u8) ErrInfo {
    if (payload.len < 3) return .{ .code = 0, .sqlstate = "", .message = payload };
    const code = std.mem.readInt(u16, payload[1..3], .little);
    if (payload.len >= 9 and payload[3] == '#') {
        return .{ .code = code, .sqlstate = payload[4..9], .message = payload[9..] };
    }
    return .{ .code = code, .sqlstate = "", .message = payload[3..] };
}

pub fn isEofPacket(payload: []const u8) bool {
    return payload.len >= 1 and payload.len < 9 and payload[0] == 0xfe;
}

/// 把一行 text 协议数据解析为 `SqlValue` 数组；文本一律 `dupe` 进 `arena_alloc`（包缓冲可立即释放）。
pub fn parseTextRow(arena_alloc: std.mem.Allocator, row_payload: []const u8, types: []const u8) ![]sql.SqlValue {
    if (types.len == 0) return error.DriverProtocolError;
    const row = try arena_alloc.alloc(sql.SqlValue, types.len);
    var pos: usize = 0;
    for (types, 0..) |tc, i| {
        const raw = (try readLenEncStr(row_payload, &pos)) orelse {
            row[i] = sql.SqlValue.nul();
            continue;
        };
        row[i] = switch (tc) {
            // TINY(1) SHORT(2) LONG(3) LONGLONG(8) INT24(9)
            0x01, 0x02, 0x03, 0x08, 0x09 => blk: {
                const v = std.fmt.parseInt(i64, raw, 10) catch break :blk sql.SqlValue.textOf(try arena_alloc.dupe(u8, raw));
                break :blk sql.SqlValue.intOf(v);
            },
            // FLOAT(4) DOUBLE(5)
            0x04, 0x05 => blk: {
                const v = std.fmt.parseFloat(f64, raw) catch break :blk sql.SqlValue.textOf(try arena_alloc.dupe(u8, raw));
                if (!std.math.isFinite(v)) break :blk sql.SqlValue.textOf(try arena_alloc.dupe(u8, raw));
                break :blk sql.SqlValue.realOf(v);
            },
            else => sql.SqlValue.textOf(try arena_alloc.dupe(u8, raw)),
        };
    }
    return row;
}

const sql = @import("sql");

pub const ColumnDef = struct { name: []const u8, type_code: u8 };

/// 解析 ColumnDefinition41：前 6 个 lenenc 串依次为 catalog/schema/table/org_table/name/org_name。
pub fn parseColumnDef(payload: []const u8) !ColumnDef {
    var pos: usize = 0;
    var name: []const u8 = "";
    for (0..6) |i| {
        const s = (try readLenEncStr(payload, &pos)) orelse return error.DriverProtocolError;
        if (i == 4) name = s;
    }
    // fixed-length fields 长度前缀（典型 0x0c = 12）
    _ = (try readLenEncInt(payload, &pos)) orelse return error.DriverProtocolError;
    // 固定字段内：charset 2B + column_length 4B = 6B，随后 1B type
    if (pos + 7 > payload.len) return error.DriverProtocolError;
    return .{ .name = name, .type_code = payload[pos + 6] };
}

test "mysql protocol: packet framing + HandshakeV10 + HandshakeResponse41 + 包解析往返" {
    const a = std.testing.allocator;
    // 1) encodePacket / readPacket 往返
    const framed = try encodePacket(a, 7, "abc");
    defer a.free(framed);
    var rd = std.Io.Reader.fixed(framed);
    const pkt = try readPacket(a, &rd);
    defer a.free(pkt.payload);
    try std.testing.expectEqual(@as(u8, 7), pkt.seq);
    try std.testing.expectEqualStrings("abc", pkt.payload);

    // 2) 构造典型 HandshakeV10（salt1 8B + salt2 12B + NUL）
    const caps: u32 = CLIENT_PROTOCOL_41 | CLIENT_PLUGIN_AUTH | CLIENT_SECURE_CONNECTION;
    var hs: std.ArrayListUnmanaged(u8) = .empty;
    defer hs.deinit(a);
    try hs.appendSlice(a, &.{ 10 });
    try hs.appendSlice(a, "8.0.36-0ubuntu0.22.04.1\x00");
    var u32b: [4]u8 = undefined;
    std.mem.writeInt(u32, &u32b, 12345, .little);
    try hs.appendSlice(a, &u32b);
    try hs.appendSlice(a, "12345678"); // salt1
    try hs.appendSlice(a, &.{0}); // filler
    var u16b: [2]u8 = undefined;
    std.mem.writeInt(u16, &u16b, @truncate(caps), .little);
    try hs.appendSlice(a, &u16b);
    try hs.appendSlice(a, &.{ 0x21, 0x02, 0x00 }); // charset, status(2)
    std.mem.writeInt(u16, &u16b, @truncate(caps >> 16), .little);
    try hs.appendSlice(a, &u16b);
    try hs.append(a, 21); // auth_plugin_data_len
    for (0..10) |_| try hs.append(a, 0); // 10 字节 reserved
    try hs.appendSlice(a, "abcdefghijkl\x00"); // salt2 12B + NUL（共 13B）
    try hs.appendSlice(a, "mysql_native_password\x00");

    const parsed = try parseHandshakeV10(hs.items);
    try std.testing.expectEqual(@as(u32, 12345), parsed.connection_id);
    try std.testing.expectEqualStrings("mysql_native_password", parsed.auth_plugin);
    try std.testing.expectEqualStrings("abcdefghijkl", parsed.salt[8..20]);
    try std.testing.expectEqualStrings("12345678", parsed.salt[0..8]);

    // 3) HandshakeResponse41 含 user / token / db / plugin，布局可解析
    const resp = try buildHandshakeResponse(a, caps, "root", "tok", "appdb", "mysql_native_password");
    defer a.free(resp);
    try std.testing.expectEqual(caps | CLIENT_LONG_PASSWORD | CLIENT_TRANSACTIONS | CLIENT_MULTI_RESULTS | CLIENT_CONNECT_WITH_DB, std.mem.readInt(u32, resp[0..4], .little));
    try std.testing.expectEqual(@as(usize, 32), std.mem.indexOf(u8, resp, "root\x00") orelse 0);

    // 4) OK / ERR / ColumnDefinition / 行 lenenc 解析
    const ok = try parseOkPacket(&.{ 0x00, 0x03, 0x07, 0x02, 0x00, 0x00, 0x00 });
    try std.testing.expectEqual(@as(u64, 3), ok.affected_rows);
    try std.testing.expectEqual(@as(u64, 7), ok.last_insert_id);

    const err_payload = "\xff\x15\x04#HY000Access denied for user 'root'@'localhost'";
    const ei = parseErrPacket(err_payload);
    try std.testing.expectEqual(@as(u16, 1045), ei.code);
    try std.testing.expectEqualStrings("HY000", ei.sqlstate);

    var col: std.ArrayListUnmanaged(u8) = .empty;
    defer col.deinit(a);
    for ([_][]const u8{ "def", "appdb", "users", "users", "user_name", "user_name" }) |s| try appendLenEncStr(&col, a, s);
    try col.appendSlice(a, &.{ 0x0c, 0x21, 0x00, 0x20, 0x00, 0x00, 0x00, 0xfd, 0x00, 0x00, 0x00, 0x00, 0x00 }); // 13B
    const cd = try parseColumnDef(col.items);
    try std.testing.expectEqualStrings("user_name", cd.name);
    try std.testing.expectEqual(@as(u8, 0xfd), cd.type_code);

    // 5) 行数据包 lenenc：NULL(0xfb) 与普通串
    const rowbuf = [_]u8{ 0xfb, 0x03, 'a', 'b', 'c' };
    var rpos: usize = 0;
    try std.testing.expect(try readLenEncStr(&rowbuf, &rpos) == null);
    try std.testing.expectEqualStrings("abc", (try readLenEncStr(&rowbuf, &rpos)).?);
    try std.testing.expect(isEofPacket(&.{ 0xfe, 0x00, 0x00, 0x02, 0x00 }));

    // 6) parseTextRow 类型映射（INT → int、DOUBLE → real、NULL → nul、VARCHAR → text）
    var row_arena = std.heap.ArenaAllocator.init(a);
    defer row_arena.deinit();
    var rb: std.ArrayListUnmanaged(u8) = .empty;
    defer rb.deinit(a);
    try appendLenEncStr(&rb, a, "42");
    try appendLenEncStr(&rb, a, "3.5");
    try rb.append(a, 0xfb);
    try appendLenEncStr(&rb, a, "007"); // VARCHAR 数字外观字符串保持文本
    const vals = try parseTextRow(row_arena.allocator(), rb.items, &.{ 0x03, 0x05, 0xfd, 0xfd });
    try std.testing.expectEqual(@as(i64, 42), vals[0].int);
    try std.testing.expectEqual(@as(f64, 3.5), vals[1].real);
    try std.testing.expectEqual(sql.SqlValue.Kind.nul, vals[2].kind);
    try std.testing.expectEqualStrings("007", vals[3].text.?);
}
