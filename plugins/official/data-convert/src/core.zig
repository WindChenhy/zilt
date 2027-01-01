//! `data-convert` 官方插件核心：JSON 对象数组 ↔ CSV/TSV 转换（纯 std）。
const std = @import("std");

pub const Error = error{ InvalidJson, InvalidCsv, TooLarge, OutOfMemory };

pub const JsonToCsvResult = struct {
    csv: []u8,
    rows: usize,
    columns: []const []const u8,
};

pub const CsvToJsonResult = struct {
    rows_json: []u8,
    count: usize,
    columns: []const []const u8,
};

const max_rows: usize = 10000;
const max_columns: usize = 200;
const max_field: usize = 64 * 1024;
const max_text: usize = 4 * 1024 * 1024;

fn delimiterByte(text: ?[]const u8) !u8 {
    const s = text orelse return ',';
    if (s.len != 1) return error.InvalidCsv;
    const c = s[0];
    if (c == ',' or c == '\t' or c == ';') return c;
    return error.InvalidCsv;
}

pub fn parseDelimiter(text: ?[]const u8) !u8 {
    return delimiterByte(text);
}

fn csvEscape(alloc: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), cell: []const u8, delim: u8) !void {
    var needs_quote = false;
    for (cell) |c| {
        if (c == delim or c == '"' or c == '\n' or c == '\r') {
            needs_quote = true;
            break;
        }
    }
    if (!needs_quote) {
        try out.appendSlice(alloc, cell);
        return;
    }
    try out.append(alloc, '"');
    for (cell) |c| {
        if (c == '"') try out.append(alloc, '"');
        try out.append(alloc, c);
    }
    try out.append(alloc, '"');
}

fn valueToCell(alloc: std.mem.Allocator, v: std.json.Value) ![]const u8 {
    return switch (v) {
        .string => |s| s,
        .integer => |i| try std.fmt.allocPrint(alloc, "{d}", .{i}),
        .float => |f| try std.fmt.allocPrint(alloc, "{d}", .{f}),
        .bool => |b| if (b) "true" else "false",
        .null => "",
        else => try std.json.Stringify.valueAlloc(alloc, v, .{}),
    };
}

pub fn jsonToCsv(alloc: std.mem.Allocator, json_text: []const u8, delim: u8) Error!JsonToCsvResult {
    if (json_text.len > max_text) return error.TooLarge;
    var parsed = std.json.parseFromSlice(std.json.Value, alloc, json_text, .{}) catch return error.InvalidJson;
    defer parsed.deinit();
    if (parsed.value != .array) return error.InvalidJson;
    const items = parsed.value.array.items;
    if (items.len > max_rows) return error.TooLarge;

    var columns: std.ArrayListUnmanaged([]const u8) = .empty;
    for (items) |item| {
        if (item != .object) return error.InvalidJson;
        var it = item.object.iterator();
        while (it.next()) |kv| {
            if (kv.key_ptr.*.len == 0) return error.InvalidJson;
            var found = false;
            for (columns.items) |c| {
                if (std.mem.eql(u8, c, kv.key_ptr.*)) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                if (columns.items.len >= max_columns) return error.TooLarge;
                const ck = try alloc.dupe(u8, kv.key_ptr.*);
                try columns.append(alloc, ck);
            }
        }
    }

    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    if (columns.items.len > 0) {
        for (columns.items, 0..) |c, i| {
            if (i != 0) try out.append(alloc, delim);
            try csvEscape(alloc, &out, c, delim);
        }
        try out.append(alloc, '\n');
    }
    for (items) |item| {
        for (columns.items, 0..) |c, i| {
            if (i != 0) try out.append(alloc, delim);
            const cell = if (item.object.get(c)) |v| try valueToCell(alloc, v) else "";
            if (cell.len > max_field) return error.TooLarge;
            try csvEscape(alloc, &out, cell, delim);
        }
        try out.append(alloc, '\n');
    }
    return .{ .csv = try out.toOwnedSlice(alloc), .rows = items.len, .columns = try columns.toOwnedSlice(alloc) };
}

const Row = []const []const u8;

fn parseCsvRows(alloc: std.mem.Allocator, text: []const u8, delim: u8) Error![]Row {
    if (text.len > max_text) return error.TooLarge;
    var rows: std.ArrayListUnmanaged(Row) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (rows.items.len >= max_rows) return error.TooLarge;
        var fields: std.ArrayListUnmanaged([]const u8) = .empty;
        var done_row = false;
        while (!done_row) {
            if (fields.items.len >= max_columns) return error.TooLarge;
            var buf: std.ArrayListUnmanaged(u8) = .empty;
            if (i < text.len and text[i] == '"') {
                i += 1;
                var closed = false;
                while (i < text.len) {
                    if (text[i] == '"') {
                        if (i + 1 < text.len and text[i + 1] == '"') {
                            try buf.append(alloc, '"');
                            i += 2;
                        } else {
                            i += 1;
                            closed = true;
                            break;
                        }
                    } else {
                        try buf.append(alloc, text[i]);
                        if (buf.items.len > max_field) return error.TooLarge;
                        i += 1;
                    }
                }
                if (!closed) return error.InvalidCsv;
                if (i < text.len and text[i] != delim and text[i] != '\n' and text[i] != '\r') return error.InvalidCsv;
            } else {
                while (i < text.len and text[i] != delim and text[i] != '\n' and text[i] != '\r') {
                    try buf.append(alloc, text[i]);
                    if (buf.items.len > max_field) return error.TooLarge;
                    i += 1;
                }
            }
            try fields.append(alloc, try buf.toOwnedSlice(alloc));
            if (i < text.len and text[i] == delim) {
                i += 1;
                if (i == text.len) {
                    try fields.append(alloc, "");
                    done_row = true;
                }
                continue;
            }
            if (i < text.len and text[i] == '\r') {
                i += 1;
                if (i < text.len and text[i] == '\n') i += 1;
                done_row = true;
            } else if (i < text.len and text[i] == '\n') {
                i += 1;
                done_row = true;
            } else {
                done_row = true;
            }
        }
        try rows.append(alloc, try fields.toOwnedSlice(alloc));
    }
    return try rows.toOwnedSlice(alloc);
}

const CellType = enum { string, null, boolean, integer, float };

fn detectType(cell: []const u8, typed: bool) CellType {
    if (!typed) return .string;
    if (std.mem.eql(u8, cell, "null")) return .null;
    if (std.mem.eql(u8, cell, "true") or std.mem.eql(u8, cell, "false")) return .boolean;
    if (cell.len > 0) {
        var numeric = true;
        var has_dot = false;
        var has_exp = false;
        for (cell, 0..) |c, idx| {
            if (idx == 0 and (c == '-' or c == '+')) {
                if (c == '+') numeric = false;
                continue;
            }
            if (std.ascii.isDigit(c)) continue;
            if (c == '.' and !has_dot and !has_exp) {
                has_dot = true;
                continue;
            }
            if ((c == 'e' or c == 'E') and idx > 0 and !has_exp) {
                has_exp = true;
                continue;
            }
            if ((c == '+' or c == '-') and idx > 0 and (cell[idx - 1] == 'e' or cell[idx - 1] == 'E')) continue;
            numeric = false;
            break;
        }
        if (numeric) {
            if (!has_dot and !has_exp) {
                if (std.fmt.parseInt(i64, cell, 10)) |_| {
                    // 拒绝前导零（JSON 不允许 01；也避免把邮编等误转为数字）
                    const digits = if (cell[0] == '-') cell[1..] else cell;
                    if (digits.len == 1 or digits[0] != '0') return .integer;
                } else |_| {}
            } else {
                if (std.fmt.parseFloat(f64, cell)) |f| {
                    if (std.math.isFinite(f)) return .float;
                } else |_| {}
            }
        }
    }
    return .string;
}

pub fn csvToJson(alloc: std.mem.Allocator, csv_text: []const u8, delim: u8, typed: bool) Error!CsvToJsonResult {
    const rows = try parseCsvRows(alloc, csv_text, delim);
    if (rows.len == 0) {
        const empty = try alloc.dupe(u8, "[]");
        return .{ .rows_json = @constCast(empty), .count = 0, .columns = &.{} };
    }
    const headers = rows[0];
    if (headers.len == 0) return error.InvalidCsv;
    for (headers, 0..) |h, i| {
        if (h.len == 0) return error.InvalidCsv;
        for (headers[0..i]) |prev| {
            if (std.mem.eql(u8, prev, h)) return error.InvalidCsv;
        }
    }
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.append(alloc, '[');
    for (rows[1..], 0..) |row, ri| {
        if (row.len > headers.len) return error.InvalidCsv;
        if (ri != 0) try out.append(alloc, ',');
        try out.append(alloc, '{');
        for (headers, 0..) |h, ci| {
            if (ci != 0) try out.append(alloc, ',');
            const hq = try std.json.Stringify.valueAlloc(alloc, h, .{});
            try out.appendSlice(alloc, hq);
            try out.append(alloc, ':');
            const cell = if (ci < row.len) row[ci] else "";
            switch (detectType(cell, typed)) {
                .string => {
                    const cq = try std.json.Stringify.valueAlloc(alloc, cell, .{});
                    try out.appendSlice(alloc, cq);
                },
                .null => try out.appendSlice(alloc, "null"),
                .boolean => try out.appendSlice(alloc, cell),
                .integer => {
                    const iv = std.fmt.parseInt(i64, cell, 10) catch return error.InvalidCsv;
                    try out.print(alloc, "{d}", .{iv});
                },
                .float => {
                    const fv = std.fmt.parseFloat(f64, cell) catch return error.InvalidCsv;
                    const fq = try std.json.Stringify.valueAlloc(alloc, fv, .{});
                    try out.appendSlice(alloc, fq);
                },
            }
        }
        try out.append(alloc, '}');
    }
    try out.append(alloc, ']');
    return .{ .rows_json = try out.toOwnedSlice(alloc), .count = rows.len - 1, .columns = headers };
}

const testing = std.testing;

test "data-convert core: JSON 对象数组 → CSV（列并集/转义/换行）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const res = try jsonToCsv(a,
        \\[{"a":1,"b":"he said \"hi\""},{"b":"line1\nline2","c":true}]
    , ',');
    try testing.expectEqual(@as(usize, 2), res.rows);
    try testing.expectEqual(@as(usize, 3), res.columns.len);
    try testing.expectEqualStrings(
        "a,b,c\n1,\"he said \"\"hi\"\"\",\n,\"line1\nline2\",true\n",
        res.csv,
    );
}

test "data-convert core: CSV → JSON（引号/换行/类型推断）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const res = try csvToJson(a, "a,b,c\n1,\"x,y\",true\n", ',', true);
    try testing.expectEqual(@as(usize, 1), res.count);
    try testing.expectEqualStrings("[{\"a\":1,\"b\":\"x,y\",\"c\":true}]", res.rows_json);
    const typed_off = try csvToJson(a, "a,b\n1,2\n", ',', false);
    try testing.expectEqualStrings("[{\"a\":\"1\",\"b\":\"2\"}]", typed_off.rows_json);
    const empty = try csvToJson(a, "", ',', false);
    try testing.expectEqual(@as(usize, 0), empty.count);
    try testing.expectEqualStrings("[]", empty.rows_json);
}

test "data-convert core: 非法 CSV/JSON 拒绝" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.InvalidJson, jsonToCsv(a, "{}", ','));
    try testing.expectError(error.InvalidJson, jsonToCsv(a, "[1,2]", ','));
    try testing.expectError(error.InvalidCsv, csvToJson(a, "a,b\n1\n2,3,4\n", ',', false));
    try testing.expectError(error.InvalidCsv, csvToJson(a, "a,a\n1,2\n", ',', false));
    try testing.expectError(error.InvalidCsv, csvToJson(a, "a,b\n\"unterminated\n", ',', false));
    try testing.expectError(error.InvalidCsv, csvToJson(a, "a,b\n\"x\"junk,2\n", ',', false));
}
