//! PostgreSQL Protocol 3.0 纯编解码（大端整数 + 1 字节类型 / Int32 长度消息帧，Simple Query）。
const std = @import("std");
const sql = @import("sql");

pub const max_message_size: usize = 64 * 1024 * 1024; // 防御单消息声明超大长度

pub const Message = struct {
    kind: u8,
    payload: []u8,
};

pub fn readExact(rd: *std.Io.Reader, dst: []u8) !void {
    var off: usize = 0;
    while (off < dst.len) {
        const n = try rd.readSliceShort(dst[off..]);
        if (n == 0) return error.EndOfStream;
        off += n;
    }
}

pub fn readMessage(alloc: std.mem.Allocator, rd: *std.Io.Reader) !Message {
    var hdr: [5]u8 = undefined;
    try readExact(rd, &hdr);
    const len_u32 = std.mem.readInt(u32, hdr[1..5], .big);
    if (len_u32 < 4 or len_u32 > max_message_size) return error.DriverProtocolError;
    const body_len: usize = len_u32 - 4;
    const payload = try alloc.alloc(u8, body_len);
    errdefer alloc.free(payload);
    if (body_len > 0) try readExact(rd, payload);
    return .{ .kind = hdr[0], .payload = payload };
}

/// 编码常规服务端/前端消息：`[type:1][len:4 BE][payload]`。
pub fn encodeMessage(alloc: std.mem.Allocator, kind: u8, payload: []const u8) ![]u8 {
    if (payload.len + 4 > max_message_size) return error.DriverProtocolError;
    const out = try alloc.alloc(u8, payload.len + 5);
    out[0] = kind;
    std.mem.writeInt(u32, out[1..5], @intCast(payload.len + 4), .big);
    @memcpy(out[5..], payload);
    return out;
}

fn appendBe32(list: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator, v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .big);
    try list.appendSlice(alloc, &b);
}

fn appendCString(list: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    if (std.mem.indexOfScalar(u8, s, 0) != null) return error.DriverProtocolError;
    try list.appendSlice(alloc, s);
    try list.append(alloc, 0);
}

/// StartupMessage（无类型字节）：长度 + 协议版本 196608 + key/value C 串对 + 终止 NUL。
pub fn buildStartupPayload(alloc: std.mem.Allocator, user: []const u8, database: []const u8) ![]u8 {
    var body: std.ArrayListUnmanaged(u8) = .empty;
    errdefer body.deinit(alloc);
    try appendBe32(&body, alloc, 196608); // Protocol 3.0
    try appendCString(&body, alloc, "user");
    try appendCString(&body, alloc, user);
    if (database.len > 0) {
        try appendCString(&body, alloc, "database");
        try appendCString(&body, alloc, database);
    }
    try appendCString(&body, alloc, "application_name");
    try appendCString(&body, alloc, "zilt");
    try body.append(alloc, 0);
    return body.toOwnedSlice(alloc);
}

/// SASLInitialResponse 的 `'p'` 消息体：`mechanism\0` + Int32BE 响应长度 + 初始响应字节。
pub fn buildSaslInitialPayload(alloc: std.mem.Allocator, mech: []const u8, initial: []const u8) ![]u8 {
    var body: std.ArrayListUnmanaged(u8) = .empty;
    errdefer body.deinit(alloc);
    try appendCString(&body, alloc, mech);
    try appendBe32(&body, alloc, @intCast(initial.len));
    try body.appendSlice(alloc, initial);
    return body.toOwnedSlice(alloc);
}

/// 认证消息 `'p'` 负载：Cleartext/MD5 需末尾 NUL；SCRAM 响应不加 NUL。
pub fn buildPasswordPayload(alloc: std.mem.Allocator, secret: []const u8, nul_terminate: bool) ![]u8 {
    if (std.mem.indexOfScalar(u8, secret, 0) != null) return error.DriverProtocolError;
    const extra: usize = if (nul_terminate) 1 else 0;
    const out = try alloc.alloc(u8, secret.len + extra);
    @memcpy(out[0..secret.len], secret);
    if (nul_terminate) out[secret.len] = 0;
    return out;
}

fn readCStringAt(payload: []const u8, pos: *usize) ![]const u8 {
    if (pos.* > payload.len) return error.DriverProtocolError;
    const end = std.mem.indexOfScalar(u8, payload[pos.*..], 0) orelse return error.DriverProtocolError;
    const s = payload[pos.* .. pos.* + end];
    pos.* += end + 1;
    return s;
}

pub const ColumnInfo = struct { name: []const u8, type_oid: u32 };

/// 解析 RowDescription（'T'）：Int16 列数 + 每列 name cstr + table_oid(4) + col_attr(2) +
/// type_oid(4) + type_size(2) + type_mod(4) + format(2)（共 18 字节固定尾字段）。
pub fn parseRowDescription(arena: std.mem.Allocator, payload: []const u8) ![]ColumnInfo {
    if (payload.len < 2) return error.DriverProtocolError;
    const count = std.mem.readInt(u16, payload[0..2], .big);
    const cols = try arena.alloc(ColumnInfo, count);
    var pos: usize = 2;
    for (cols) |*c| {
        const name = try readCStringAt(payload, &pos);
        if (pos + 18 > payload.len) return error.DriverProtocolError;
        const type_oid = std.mem.readInt(u32, payload[pos + 6 ..][0..4], .big);
        const fmt_code = std.mem.readInt(u16, payload[pos + 16 ..][0..2], .big);
        if (fmt_code != 0) return error.UnsupportedProtocol; // 只请求/接受 text 格式
        pos += 18;
        c.* = .{ .name = try arena.dupe(u8, name), .type_oid = type_oid };
    }
    if (pos != payload.len) return error.DriverProtocolError;
    return cols;
}

fn colValueText(arena: std.mem.Allocator, raw: []const u8, oid: u32) !sql.SqlValue {
    switch (oid) {
        // int8(20) / int2(21) / int4(23) / oid(26)
        20, 21, 23, 26 => {
            const v = std.fmt.parseInt(i64, raw, 10) catch return sql.SqlValue.textOf(try arena.dupe(u8, raw));
            return sql.SqlValue.intOf(v);
        },
        // bool(16)：PG 文本协议为 t/f → int 1/0（与 SQLite 布尔存储一致）
        16 => {
            if (raw.len == 1 and raw[0] == 't') return sql.SqlValue.intOf(1);
            if (raw.len == 1 and raw[0] == 'f') return sql.SqlValue.intOf(0);
            return sql.SqlValue.textOf(try arena.dupe(u8, raw));
        },
        // float4(700) / float8(701)
        700, 701 => {
            const v = std.fmt.parseFloat(f64, raw) catch return sql.SqlValue.textOf(try arena.dupe(u8, raw));
            if (!std.math.isFinite(v)) return sql.SqlValue.textOf(try arena.dupe(u8, raw));
            return sql.SqlValue.realOf(v);
        },
        // numeric(1700) 与其余类型保留文本（避免精度丢失或 JSON 非法值）
        else => return sql.SqlValue.textOf(try arena.dupe(u8, raw)),
    }
}

/// 解析 DataRow（'D'）：Int16 列数 + 每列 Int32BE 长度（-1 = NULL）+ 原始字节（text 格式）。
pub fn parseDataRow(arena: std.mem.Allocator, payload: []const u8, cols: []const ColumnInfo) ![]sql.SqlValue {
    if (payload.len < 2) return error.DriverProtocolError;
    const count = std.mem.readInt(u16, payload[0..2], .big);
    if (count != cols.len) return error.DriverProtocolError;
    const row = try arena.alloc(sql.SqlValue, count);
    var pos: usize = 2;
    for (cols, 0..) |c, i| {
        if (pos + 4 > payload.len) return error.DriverProtocolError;
        const raw_len_u32 = std.mem.readInt(u32, payload[pos..][0..4], .big);
        const raw_len: i32 = @bitCast(raw_len_u32);
        pos += 4;
        if (raw_len == -1) {
            row[i] = sql.SqlValue.nul();
        } else if (raw_len < 0) {
            return error.DriverProtocolError;
        } else {
            const n: usize = @intCast(raw_len);
            if (n > payload.len or pos > payload.len - n) return error.DriverProtocolError;
            row[i] = try colValueText(arena, payload[pos .. pos + n], c.type_oid);
            pos += n;
        }
    }
    if (pos != payload.len) return error.DriverProtocolError;
    return row;
}

pub const ErrorInfo = struct { code: []const u8, message: []const u8, severity: []const u8 };

/// 解析 ErrorResponse / NoticeResponse 字段列表（code 'C'、message 'M'、severity 'S'）。
/// 字符串全部 dupe 到 `alloc`（调用方用 arena 统一释放）。
pub fn parseErrorResponse(alloc: std.mem.Allocator, payload: []const u8) !ErrorInfo {
    var pos: usize = 0;
    var code: []const u8 = "";
    var message: []const u8 = "";
    var severity: []const u8 = "";
    while (pos < payload.len and payload[pos] != 0) {
        const ftype = payload[pos];
        pos += 1;
        const val = try readCStringAt(payload, &pos);
        switch (ftype) {
            'C' => code = val,
            'M' => message = val,
            'S' => severity = val,
            else => {},
        }
    }
    return .{
        .code = try alloc.dupe(u8, code),
        .message = try alloc.dupe(u8, message),
        .severity = try alloc.dupe(u8, severity),
    };
}

/// 从 CommandComplete tag（如 `INSERT 0 5` / `UPDATE 7` / `SELECT 3` / `BEGIN`）提取处理行数。
pub fn commandCompleteChanges(payload: []const u8) u64 {
    var s = payload;
    while (s.len > 0 and s[s.len - 1] == 0) s = s[0 .. s.len - 1];
    const end = std.mem.lastIndexOfScalar(u8, s, ' ') orelse return 0;
    return std.fmt.parseInt(u64, s[end + 1 ..], 10) catch 0;
}

test "pg protocol: 消息帧往返 / Startup / RowDescription+DataRow / CommandComplete / ErrorResponse" {
    const a = std.testing.allocator;
    // 1) encodeMessage + readMessage 往返（含多字节 UTF-8 与大端长度）
    const framed = try encodeMessage(a, 'D', "\x00\x01\x00\x00\x00\x02hi");
    defer a.free(framed);
    try std.testing.expectEqual(@as(u8, 'D'), framed[0]);
    try std.testing.expectEqual(@as(u32, 12), std.mem.readInt(u32, framed[1..5], .big));
    var rd = std.Io.Reader.fixed(framed);
    const m = try readMessage(a, &rd);
    defer a.free(m.payload);
    try std.testing.expectEqual(@as(u8, 'D'), m.kind);
    try std.testing.expectEqualSlices(u8, "\x00\x01\x00\x00\x00\x02hi", m.payload);

    // 2) StartupPayload 以协议版本 196608 开头、包含 user/database、末尾 NUL
    const sp = try buildStartupPayload(a, "alice", "appdb");
    defer a.free(sp);
    try std.testing.expectEqual(@as(u32, 196608), std.mem.readInt(u32, sp[0..4], .big));
    try std.testing.expect(sp[sp.len - 1] == 0);
    try std.testing.expect(std.mem.indexOf(u8, sp, "user\x00alice\x00") != null);
    try std.testing.expect(std.mem.indexOf(u8, sp, "database\x00appdb\x00") != null);

    // 3) RowDescription 两列（int4=23、varchar=1043），format 均 text(0)
    var td: std.ArrayListUnmanaged(u8) = .empty;
    defer td.deinit(a);
    try td.appendSlice(a, &.{ 0x00, 0x02 });
    for ([_][]const u8{ "id", "name" }, 0..) |col_name, idx| {
        try td.appendSlice(a, col_name);
        try td.append(a, 0);
        try appendBe32(&td, a, 0); // table_oid
        try td.appendSlice(a, &.{ 0x00, 0x01 }); // attr
        try appendBe32(&td, a, if (idx == 0) 23 else 1043);
        try td.appendSlice(a, &.{ 0x00, 0x04 }); // size
        try appendBe32(&td, a, 0); // typmod
        try td.appendSlice(a, &.{ 0x00, 0x00 }); // format=text
    }
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const cols = try parseRowDescription(arena.allocator(), td.items);
    try std.testing.expectEqual(@as(usize, 2), cols.len);
    try std.testing.expectEqualStrings("name", cols[1].name);

    // DataRow: id=42, name=NULL
    const drow = "\x00\x02\x00\x00\x00\x0242\xff\xff\xff\xff";
    const vals = try parseDataRow(arena.allocator(), drow, cols);
    try std.testing.expectEqual(@as(i64, 42), vals[0].int);
    try std.testing.expectEqual(sql.SqlValue.Kind.nul, vals[1].kind);

    // 4) CommandComplete affected rows 解析
    try std.testing.expectEqual(@as(u64, 5), commandCompleteChanges("INSERT 0 5\x00"));
    try std.testing.expectEqual(@as(u64, 7), commandCompleteChanges("UPDATE 7\x00"));
    try std.testing.expectEqual(@as(u64, 0), commandCompleteChanges("BEGIN\x00"));

    // 5) ErrorResponse 字段解析（末尾 0）
    const errp = "SFATAL\x00C28P01\x00Mpassword authentication failed\x00\x00";
    const ei = try parseErrorResponse(a, errp);
    defer a.free(ei.code);
    defer a.free(ei.message);
    defer a.free(ei.severity);
    try std.testing.expectEqualStrings("28P01", ei.code);
    try std.testing.expectEqualStrings("FATAL", ei.severity);
    try std.testing.expectEqualStrings("password authentication failed", ei.message);
}
