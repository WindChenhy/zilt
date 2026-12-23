//! v0.1.17：SQL（SQLite）纯逻辑层。
//!
//! 实际的 sqlite3.dll 动态加载与 FFI 调用在平台层（Windows:
//! platform/windows/sqlite.zig，对齐 WebView2 loader 模式 —— 运行时发现、
//! 不静态链接）。本模块只包含跨平台的数据结构与行序列化，保证可单测。

const std = @import("std");

/// 绑定参数 / 结果值。用 kind + 可选字段的普通结构（而非 tagged union）——
/// std.json 对 void 载荷的 union 无法从 JSON 还原（"nul" / {"nul":null} 都失败，
/// 实测确认），结构形态对前端最友好：{kind:'text',text:'a'} / {kind:'int',int:1}
/// / {kind:'nul'}。
pub const SqlValue = struct {
    kind: Kind = .text,
    text: ?[]const u8 = null,
    int: i64 = 0,
    real: f64 = 0,

    pub const Kind = enum { text, int, real, nul };

    pub fn textOf(s: []const u8) SqlValue {
        return .{ .kind = .text, .text = s };
    }
    pub fn intOf(v: i64) SqlValue {
        return .{ .kind = .int, .int = v };
    }
    pub fn realOf(v: f64) SqlValue {
        return .{ .kind = .real, .real = v };
    }
    pub fn nul() SqlValue {
        return .{ .kind = .nul };
    }
};

/// 一次 query 的结果（全部内存归调用方 allocator）。
pub const QueryOutput = struct {
    columns: []const []const u8 = &.{},
    rows: []const []const SqlValue = &.{},
};

pub const SQLITE_ROW: c_int = 100;
pub const SQLITE_DONE: c_int = 101;
pub const SQLITE_OK: c_int = 0;
/// sqlite3_open_v2 flags：READWRITE | CREATE
pub const OPEN_FLAGS: c_int = 0x2 | 0x4;

/// 列值 → JSON 标量（不带列名）。
pub fn appendValueJson(out: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator, v: SqlValue) !void {
    switch (v.kind) {
        .nul => try out.appendSlice(alloc, "null"),
        .int => try out.print(alloc, "{d}", .{v.int}),
        .real => try out.print(alloc, "{d}", .{v.real}),
        .text => {
            try out.append(alloc, '"');
            try appendJsonEscaped(out, alloc, v.text orelse "");
            try out.append(alloc, '"');
        },
    }
}

/// 行集 → JSON 数组（[{"col":v,...},...]）。
pub fn serializeRows(alloc: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), q: QueryOutput) !void {
    try out.append(alloc, '[');
    for (q.rows, 0..) |row, ri| {
        if (ri != 0) try out.append(alloc, ',');
        try out.append(alloc, '{');
        for (row, 0..) |v, ci| {
            if (ci != 0) try out.append(alloc, ',');
            try out.append(alloc, '"');
            const name = if (ci < q.columns.len) q.columns[ci] else "";
            try appendJsonEscaped(out, alloc, name);
            try out.appendSlice(alloc, "\":");
            try appendValueJson(out, alloc, v);
        }
        try out.append(alloc, '}');
    }
    try out.append(alloc, ']');
}

/// 最小 JSON 字符串转义（对齐 std.json：控制字符 \\u00XX）。
pub fn appendJsonEscaped(out: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    for (s) |c| {
        switch (c) {
            '"' => try out.appendSlice(alloc, "\\\""),
            '\\' => try out.appendSlice(alloc, "\\\\"),
            '\n' => try out.appendSlice(alloc, "\\n"),
            '\r' => try out.appendSlice(alloc, "\\r"),
            '\t' => try out.appendSlice(alloc, "\\t"),
            else => {
                if (c < 0x20) {
                    try out.print(alloc, "\\u{x:0>4}", .{c});
                } else {
                    try out.append(alloc, c);
                }
            },
        }
    }
}

test "serializeRows builds named JSON array" {
    const a = std.testing.allocator;
    const columns = [_][]const u8{ "id", "name", "score" };
    const r0 = [_]SqlValue{ SqlValue.intOf(1), SqlValue.textOf("Alice"), SqlValue.realOf(9.5) };
    const r1 = [_]SqlValue{ SqlValue.intOf(2), SqlValue.textOf("Bo\"b"), SqlValue.nul() };
    const rows = [_][]const SqlValue{ &r0, &r1 };
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(a);
    try serializeRows(a, &out, .{ .columns = &columns, .rows = &rows });
    try std.testing.expectEqualStrings(
        \\[{"id":1,"name":"Alice","score":9.5},{"id":2,"name":"Bo\"b","score":null}]
    , out.items);
    // 产出必须是合法 JSON
    const parsed = try std.json.parseFromSlice(std.json.Value, a, out.items, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(usize, 2), parsed.value.array.items.len);
}

/// v0.12.0：参数数组 → JSON（Android JNI 桥与测试共用；与 runtime `ziltSqlParam` 同形）。
pub fn serializeParamsJson(alloc: std.mem.Allocator, params: []const SqlValue) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.append(alloc, '[');
    for (params, 0..) |p, i| {
        if (i != 0) try out.append(alloc, ',');
        switch (p.kind) {
            .text => {
                try out.appendSlice(alloc, "{\"kind\":\"text\",\"text\":\"");
                try appendJsonEscaped(&out, alloc, p.text orelse "");
                try out.appendSlice(alloc, "\"}");
            },
            .int => try out.print(alloc, "{{\"kind\":\"int\",\"int\":{d}}}", .{p.int}),
            .real => try out.print(alloc, "{{\"kind\":\"real\",\"real\":{d}}}", .{p.real}),
            .nul => try out.appendSlice(alloc, "{\"kind\":\"nul\"}"),
        }
    }
    try out.append(alloc, ']');
    return out.toOwnedSlice(alloc);
}

/// v0.12.0：migrate 语句 → JSON 字符串数组（Android JNI 桥）。
pub fn serializeStatementsJson(alloc: std.mem.Allocator, statements: []const []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.append(alloc, '[');
    for (statements, 0..) |st, i| {
        if (i != 0) try out.append(alloc, ',');
        try out.append(alloc, '"');
        try appendJsonEscaped(&out, alloc, st);
        try out.append(alloc, '"');
    }
    try out.append(alloc, ']');
    return out.toOwnedSlice(alloc);
}

test "v0.12.0: serializeParamsJson encodes typed params" {
    const a = std.testing.allocator;
    const params = [_]SqlValue{
        SqlValue.textOf("he\"llo\n"),
        SqlValue.intOf(-42),
        SqlValue.realOf(1.5),
        SqlValue.nul(),
    };
    const out = try serializeParamsJson(a, &params);
    defer a.free(out);
    try std.testing.expectEqualStrings(
        "[{\"kind\":\"text\",\"text\":\"he\\\"llo\\n\"},{\"kind\":\"int\",\"int\":-42},{\"kind\":\"real\",\"real\":1.5},{\"kind\":\"nul\"}]",
        out,
    );
    const parsed = try std.json.parseFromSlice(std.json.Value, a, out, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(usize, 4), parsed.value.array.items.len);
}

test "v0.12.0: serializeStatementsJson escapes statements" {
    const a = std.testing.allocator;
    const stmts = [_][]const u8{ "CREATE TABLE t (a TEXT)", "INSERT INTO t VALUES ('x\ny')" };
    const out = try serializeStatementsJson(a, &stmts);
    defer a.free(out);
    const parsed = try std.json.parseFromSlice([][]const u8, a, out, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(@as(usize, 2), parsed.value.len);
    try std.testing.expectEqualStrings(stmts[1], parsed.value[1]);
}

test "appendJsonEscaped handles control chars" {
    const a = std.testing.allocator;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(a);
    try appendJsonEscaped(&out, a, "a\x01\n\\\"");
    try std.testing.expectEqualStrings("a\\u0001\\n\\\\\\\"", out.items);
}

// ---------------------------------------------------------------------------
// v0.12.5：SQL 驱动抽象（Engine / 连接级 Driver VTable / 方言安全参数绑定）
// ---------------------------------------------------------------------------

pub const Engine = enum {
    sqlite,
    mysql,
    postgresql,

    /// 解析前端 `engine` 可选参数（`sqlite` 默认；`postgres` 别名 `postgresql`）。
    pub fn parse(raw: []const u8) !Engine {
        if (std.ascii.eqlIgnoreCase(raw, "sqlite")) return .sqlite;
        if (std.ascii.eqlIgnoreCase(raw, "mysql")) return .mysql;
        if (std.ascii.eqlIgnoreCase(raw, "postgresql") or std.ascii.eqlIgnoreCase(raw, "postgres")) return .postgresql;
        return error.UnsupportedSqlEngine;
    }

    pub fn label(self: Engine) []const u8 {
        return switch (self) {
            .sqlite => "sqlite",
            .mysql => "mysql",
            .postgresql => "postgresql",
        };
    }
};

/// 驱动会话句柄（具体驱动包分配，`close` 负责释放底层资源与句柄自身内存）。
pub const Connection = *anyopaque;

/// 连接级驱动接口：连接生命周期（openDriver/close）+ 参数绑定查询/执行 +
/// 事务（begin/commit/rollback）+ 迁移（事务内执行 + 记录版本）。
pub const DriverVTable = struct {
    close: *const fn (conn: Connection, alloc: std.mem.Allocator) void,
    query: *const fn (conn: Connection, alloc: std.mem.Allocator, sql: []const u8, params: []const SqlValue) anyerror![]u8,
    execute: *const fn (conn: Connection, alloc: std.mem.Allocator, sql: []const u8, params: []const SqlValue) anyerror![]u8,
    begin: *const fn (conn: Connection, alloc: std.mem.Allocator) anyerror!void,
    commit: *const fn (conn: Connection, alloc: std.mem.Allocator) anyerror!void,
    rollback: *const fn (conn: Connection, alloc: std.mem.Allocator) anyerror!void,
    migrate: *const fn (conn: Connection, alloc: std.mem.Allocator, statements: []const []const u8, version: i32) anyerror!void,
};

pub const OpenDriverFn = *const fn (alloc: std.mem.Allocator, target: []const u8) anyerror!DriverSession;

/// 打开的驱动会话（句柄 + vtable，调用方在用完时调用 `close`）。
pub const DriverSession = struct {
    engine: Engine,
    conn: Connection,
    vtable: *const DriverVTable,

    pub fn close(self: *DriverSession, alloc: std.mem.Allocator) void {
        self.vtable.close(self.conn, alloc);
    }
    pub fn query(self: DriverSession, alloc: std.mem.Allocator, sql_text: []const u8, params: []const SqlValue) anyerror![]u8 {
        return self.vtable.query(self.conn, alloc, sql_text, params);
    }
    pub fn execute(self: DriverSession, alloc: std.mem.Allocator, sql_text: []const u8, params: []const SqlValue) anyerror![]u8 {
        return self.vtable.execute(self.conn, alloc, sql_text, params);
    }
    pub fn begin(self: DriverSession, alloc: std.mem.Allocator) anyerror!void {
        return self.vtable.begin(self.conn, alloc);
    }
    pub fn commit(self: DriverSession, alloc: std.mem.Allocator) anyerror!void {
        return self.vtable.commit(self.conn, alloc);
    }
    pub fn rollback(self: DriverSession, alloc: std.mem.Allocator) anyerror!void {
        return self.vtable.rollback(self.conn, alloc);
    }
    pub fn migrate(self: DriverSession, alloc: std.mem.Allocator, statements: []const []const u8, version: i32) anyerror!void {
        return self.vtable.migrate(self.conn, alloc, statements, version);
    }
};

/// 参数绑定方言（决定文本转义与占位符形态）。
pub const BindDialect = enum {
    sqlite,
    mysql,
    postgresql,

    pub fn fromEngine(e: Engine) BindDialect {
        return switch (e) {
            .sqlite => .sqlite,
            .mysql => .mysql,
            .postgresql => .postgresql,
        };
    }
};

fn appendTextLiteral(out: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator, s: []const u8, dialect: BindDialect) !void {
    try out.append(alloc, '\'');
    for (s) |c| {
        switch (c) {
            '\'' => try out.appendSlice(alloc, "''"),
            '\\' => {
                if (dialect == .mysql) try out.appendSlice(alloc, "\\\\") else try out.append(alloc, c);
            },
            0 => {
                // PG text 本身禁止 0x00；MySQL 用 \0 转义；SQLite 文本 literal 避免 NUL。
                if (dialect == .mysql) {
                    try out.appendSlice(alloc, "\\0");
                } else {
                    return error.NulByteInTextParam;
                }
            },
            '\x1a' => {
                if (dialect == .mysql) try out.appendSlice(alloc, "\\Z") else try out.append(alloc, c);
            },
            else => try out.append(alloc, c),
        }
    }
    try out.append(alloc, '\'');
}

fn appendLiteral(out: *std.ArrayListUnmanaged(u8), alloc: std.mem.Allocator, v: SqlValue, dialect: BindDialect) !void {
    switch (v.kind) {
        .nul => try out.appendSlice(alloc, "NULL"),
        .int => try out.print(alloc, "{d}", .{v.int}),
        .real => {
            if (!std.math.isFinite(v.real)) return error.InvalidFloatParam;
            try out.print(alloc, "{d}", .{v.real});
        },
        .text => try appendTextLiteral(out, alloc, v.text orelse "", dialect),
    }
}

/// 安全参数绑定（字面量内联，严格转义；跳过字符串字面量/标识符/注释里的占位符）。
/// 占位符约定：`?` 顺序占位；PostgreSQL 额外支持 `$1..$n`（可重复、可乱序）。
/// 错误：参数不足 `MissingBindParam`、多余参数 `BindParamCountMismatch`、
/// PG 文本含 NUL `NulByteInTextParam`、非有限浮点 `InvalidFloatParam`。
pub fn bindSqlLiterals(alloc: std.mem.Allocator, query_text: []const u8, params: []const SqlValue, dialect: BindDialect) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);

    const State = enum { code, single_quote, double_quote, line_comment, block_comment };
    var state: State = .code;
    var block_depth: usize = 0;
    var next_q: usize = 0; // 顺序 `?` 下一个参数下标
    var used_dollar = false;

    var i: usize = 0;
    while (i < query_text.len) {
        const c = query_text[i];
        switch (state) {
            .single_quote => {
                try out.append(alloc, c);
                i += 1;
                if (c == '\\' and dialect == .mysql and i < query_text.len) {
                    try out.append(alloc, query_text[i]);
                    i += 1;
                } else if (c == '\'') {
                    if (i < query_text.len and query_text[i] == '\'') {
                        try out.append(alloc, '\'');
                        i += 1;
                    } else state = .code;
                }
            },
            .double_quote => {
                try out.append(alloc, c);
                i += 1;
                if (c == '\\' and dialect == .mysql and i < query_text.len) {
                    try out.append(alloc, query_text[i]);
                    i += 1;
                } else if (c == '"') {
                    if (i < query_text.len and query_text[i] == '"') {
                        try out.append(alloc, '"');
                        i += 1;
                    } else state = .code;
                }
            },
            .line_comment => {
                try out.append(alloc, c);
                i += 1;
                if (c == '\n') state = .code;
            },
            .block_comment => {
                if (c == '/' and i + 1 < query_text.len and query_text[i + 1] == '*') {
                    try out.appendSlice(alloc, "/*");
                    i += 2;
                    block_depth += 1;
                } else if (c == '*' and i + 1 < query_text.len and query_text[i + 1] == '/') {
                    try out.appendSlice(alloc, "*/");
                    i += 2;
                    block_depth -= 1;
                    if (block_depth == 0) state = .code;
                } else {
                    try out.append(alloc, c);
                    i += 1;
                }
            },
            .code => {
                if (c == '\'' ) {
                    try out.append(alloc, c);
                    i += 1;
                    state = .single_quote;
                } else if (c == '"') {
                    try out.append(alloc, c);
                    i += 1;
                    state = .double_quote;
                } else if (c == '-' and i + 1 < query_text.len and query_text[i + 1] == '-') {
                    try out.appendSlice(alloc, "--");
                    i += 2;
                    state = .line_comment;
                } else if (c == '/' and i + 1 < query_text.len and query_text[i + 1] == '*') {
                    try out.appendSlice(alloc, "/*");
                    i += 2;
                    block_depth = 1;
                    state = .block_comment;
                } else if (c == '?') {
                    if (next_q >= params.len) return error.MissingBindParam;
                    try appendLiteral(&out, alloc, params[next_q], dialect);
                    next_q += 1;
                    i += 1;
                } else if (c == '$' and dialect == .postgresql and i + 1 < query_text.len and std.ascii.isDigit(query_text[i + 1])) {
                    var j = i + 1;
                    var idx: usize = 0;
                    while (j < query_text.len and std.ascii.isDigit(query_text[j])) : (j += 1) {
                        idx = std.math.mul(usize, idx, 10) catch return error.MissingBindParam;
                        idx = std.math.add(usize, idx, query_text[j] - '0') catch return error.MissingBindParam;
                    }
                    if (idx == 0 or idx > params.len) return error.MissingBindParam;
                    try appendLiteral(&out, alloc, params[idx - 1], dialect);
                    used_dollar = true;
                    i = j;
                } else {
                    try out.append(alloc, c);
                    i += 1;
                }
            },
        }
    }

    // `$n` 与 `?` 混用或纯 `$n` 模式下允许复用参数；纯顺序模式必须参数数恰好一致。
    if (!used_dollar and next_q != params.len) return error.BindParamCountMismatch;
    return out.toOwnedSlice(alloc);
}

test "Engine.parse 默认 sqlite 与别名/未知拒绝" {
    try std.testing.expectEqual(Engine.sqlite, try Engine.parse("sqlite"));
    try std.testing.expectEqual(Engine.mysql, try Engine.parse("MYSQL"));
    try std.testing.expectEqual(Engine.postgresql, try Engine.parse("postgres"));
    try std.testing.expectEqual(Engine.postgresql, try Engine.parse("postgresql"));
    try std.testing.expectError(error.UnsupportedSqlEngine, Engine.parse("oracle"));
}

test "bindSqlLiterals 转义防注入并跳过引号/注释内的占位符" {
    const a = std.testing.allocator;
    const evil = "O'Reilly'); DROP TABLE users; --";
    const params = [_]SqlValue{ SqlValue.textOf(evil), SqlValue.intOf(7) };
    const out = try bindSqlLiterals(a, "INSERT INTO t (name, age) VALUES (?, ?) -- ? ignored\n/* ? */ WHERE note = 'a ? b'", &params, .mysql);
    defer a.free(out);
    try std.testing.expectEqualStrings(
        "INSERT INTO t (name, age) VALUES ('O''Reilly''); DROP TABLE users; --', 7) -- ? ignored\n/* ? */ WHERE note = 'a ? b'",
        out,
    );

    // PostgreSQL $n 占位（乱序 + 复用 + 字符串内的 $1 不替换）
    const p2 = [_]SqlValue{ SqlValue.textOf("x"), SqlValue.intOf(42) };
    const pg = try bindSqlLiterals(a, "SELECT $2, $1, '$1', $1 -- $2", &p2, .postgresql);
    defer a.free(pg);
    try std.testing.expectEqualStrings("SELECT 42, 'x', '$1', 'x' -- $2", pg);

    // 参数个数不匹配 / 越界拒绝
    try std.testing.expectError(error.MissingBindParam, bindSqlLiterals(a, "SELECT ?", &.{}, .mysql));
    try std.testing.expectError(error.BindParamCountMismatch, bindSqlLiterals(a, "SELECT 1", &params, .sqlite));
    // MySQL 反斜杠与 NUL 转义；PG 文本含 NUL 明确报错
    const mysql_esc = try bindSqlLiterals(a, "SELECT ?", &.{SqlValue.textOf("a\\b\x00c")}, .mysql);
    defer a.free(mysql_esc);
    try std.testing.expectEqualStrings("SELECT 'a\\\\b\\0c'", mysql_esc);
    try std.testing.expectError(error.NulByteInTextParam, bindSqlLiterals(a, "SELECT $1", &.{SqlValue.textOf("a\x00b")}, .postgresql));
}
