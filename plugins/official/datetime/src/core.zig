//! `datetime` 官方插件核心：UTC RFC3339 / Unix 时间戳解析、格式化与日期算术（纯 std）。
const std = @import("std");

pub const Error = error{ InvalidDateTime, OutOfMemory };

pub const Fields = struct {
    unix: i64,
    year: i32,
    month: u8,
    day: u8,
    hour: u8,
    minute: u8,
    second: u8,
    weekday: []const u8,
};

const weekday_names = [_][]const u8{ "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" };

fn isLeap(y: i32) bool {
    return (@mod(y, 4) == 0 and @mod(y, 100) != 0) or @mod(y, 400) == 0;
}

fn daysInMonth(y: i32, m: u8) u8 {
    return switch (m) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (isLeap(y)) 29 else 28,
        else => 0,
    };
}

pub fn daysFromCivil(y_in: i32, m: u8, d: u8) i64 {
    var y: i64 = y_in;
    const mm: i64 = m;
    y -= if (mm <= 2) 1 else 0;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const doy = @divTrunc(153 * (mm + (if (mm > 2) @as(i64, -3) else @as(i64, 9))) + 2, 5) + @as(i64, d) - 1;
    const doe = yoe * 365 + @divTrunc(yoe, 4) - @divTrunc(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

pub const Civil = struct { year: i32, month: u8, day: u8 };

pub fn civilFromDays(z_in: i64) Civil {
    const z = z_in + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divTrunc(doe - @divTrunc(doe, 1460) + @divTrunc(doe, 36524) - @divTrunc(doe, 146096), 365);
    var y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divTrunc(yoe, 4) - @divTrunc(yoe, 100));
    const mp = @divTrunc(5 * doy + 2, 153);
    const d = doy - @divTrunc(153 * mp + 2, 5) + 1;
    const m = mp + (if (mp < 10) @as(i64, 3) else @as(i64, -9));
    y += if (m <= 2) 1 else 0;
    return .{ .year = @intCast(y), .month = @intCast(m), .day = @intCast(d) };
}

fn parseFixedDigits(text: []const u8, start: usize, len: usize) ?u32 {
    if (start + len > text.len) return null;
    var n: u32 = 0;
    for (text[start .. start + len]) |c| {
        if (!std.ascii.isDigit(c)) return null;
        n = n * 10 + (c - '0');
    }
    return n;
}

fn parseDateTimeAt(text: []const u8, allow_offset: bool) Error!i64 {
    if (text.len < 10 or text.len > 64) return error.InvalidDateTime;
    const year_i = parseFixedDigits(text, 0, 4) orelse return error.InvalidDateTime;
    if (text[4] != '-' or text[7] != '-') return error.InvalidDateTime;
    const month_i = parseFixedDigits(text, 5, 2) orelse return error.InvalidDateTime;
    const day_i = parseFixedDigits(text, 8, 2) orelse return error.InvalidDateTime;
    if (year_i < 1 or year_i > 9999) return error.InvalidDateTime;
    const year: i32 = @intCast(year_i);
    if (month_i < 1 or month_i > 12) return error.InvalidDateTime;
    const month: u8 = @intCast(month_i);
    if (day_i < 1 or day_i > daysInMonth(year, month)) return error.InvalidDateTime;
    const day: u8 = @intCast(day_i);
    var hour: u8 = 0;
    var minute: u8 = 0;
    var second: u8 = 0;
    var offset_secs: i64 = 0;
    if (text.len == 10) {
        // date only
    } else {
        if (text[10] != 'T' and text[10] != 't' and text[10] != ' ') return error.InvalidDateTime;
        if (text.len < 19 or text[13] != ':' or text[16] != ':') return error.InvalidDateTime;
        const h = parseFixedDigits(text, 11, 2) orelse return error.InvalidDateTime;
        const mi = parseFixedDigits(text, 14, 2) orelse return error.InvalidDateTime;
        const s = parseFixedDigits(text, 17, 2) orelse return error.InvalidDateTime;
        if (h > 23 or mi > 59 or s > 59) return error.InvalidDateTime;
        hour = @intCast(h);
        minute = @intCast(mi);
        second = @intCast(s);
        var i: usize = 19;
        if (i < text.len and text[i] == '.') {
            i += 1;
            const start = i;
            while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
            if (i == start) return error.InvalidDateTime;
        }
        if (i >= text.len) {
            // 无时区后缀按 UTC 处理
        } else if (text[i] == 'Z' or text[i] == 'z') {
            i += 1;
            if (i != text.len) return error.InvalidDateTime;
        } else if (allow_offset and (text[i] == '+' or text[i] == '-')) {
            const sign: i64 = if (text[i] == '-') -1 else 1;
            i += 1;
            const oh = parseFixedDigits(text, i, 2) orelse return error.InvalidDateTime;
            i += 2;
            if (i < text.len and text[i] == ':') i += 1;
            const om = parseFixedDigits(text, i, 2) orelse return error.InvalidDateTime;
            i += 2;
            if (i != text.len or oh > 23 or om > 59) return error.InvalidDateTime;
            offset_secs = sign * (@as(i64, oh) * 3600 + @as(i64, om) * 60);
        } else return error.InvalidDateTime;
    }
    const days = daysFromCivil(year, month, day);
    return days * 86400 + @as(i64, hour) * 3600 + @as(i64, minute) * 60 + @as(i64, second) - offset_secs;
}

/// 解析 RFC3339（支持 Z 与 ±HH:MM 偏移）、`YYYY-MM-DD` 或纯整数 Unix 秒字符串。
pub fn parse(text_in: []const u8) Error!i64 {
    const text = std.mem.trim(u8, text_in, " \t\r\n");
    if (text.len == 0) return error.InvalidDateTime;
    // 整数 Unix 时间戳（可带负号）
    var digits = text;
    if (digits[0] == '-' or digits[0] == '+') digits = digits[1..];
    if (digits.len > 0 and digits.len <= 12) {
        var all_digits = true;
        for (digits) |c| if (!std.ascii.isDigit(c)) {
            all_digits = false;
            break;
        };
        if (all_digits) {
            return std.fmt.parseInt(i64, text, 10) catch error.InvalidDateTime;
        }
    }
    return parseDateTimeAt(text, true);
}

pub fn fields(unix: i64) Fields {
    const days = @divFloor(unix, 86400);
    const rem = @mod(unix, 86400);
    const c = civilFromDays(days);
    const wd: usize = @intCast(@mod(days + 4, 7));
    return .{
        .unix = unix,
        .year = c.year,
        .month = c.month,
        .day = c.day,
        .hour = @intCast(@divTrunc(rem, 3600)),
        .minute = @intCast(@divTrunc(@mod(rem, 3600), 60)),
        .second = @intCast(@mod(rem, 60)),
        .weekday = weekday_names[wd],
    };
}

pub fn formatIso(alloc: std.mem.Allocator, unix: i64) Error![]u8 {
    const f = fields(unix);
    const year: u32 = if (f.year >= 0) @intCast(f.year) else 0;
    return std.fmt.allocPrint(alloc, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ year, f.month, f.day, f.hour, f.minute, f.second }) catch error.OutOfMemory;
}

pub fn formatDate(alloc: std.mem.Allocator, unix: i64) Error![]u8 {
    const f = fields(unix);
    const year: u32 = if (f.year >= 0) @intCast(f.year) else 0;
    return std.fmt.allocPrint(alloc, "{d:0>4}-{d:0>2}-{d:0>2}", .{ year, f.month, f.day }) catch error.OutOfMemory;
}

pub fn formatTime(alloc: std.mem.Allocator, unix: i64) Error![]u8 {
    const f = fields(unix);
    return std.fmt.allocPrint(alloc, "{d:0>2}:{d:0>2}:{d:0>2}", .{ f.hour, f.minute, f.second }) catch error.OutOfMemory;
}

const testing = std.testing;

test "datetime core: 解析/格式化往返与偏移" {
    const a = testing.allocator;
    const t = try parse("2026-01-01T00:00:00Z");
    try testing.expectEqual(@as(i64, 1767225600), t);
    const iso = try formatIso(a, t);
    defer a.free(iso);
    try testing.expectEqualStrings("2026-01-01T00:00:00Z", iso);
    const f = fields(t);
    try testing.expectEqual(@as(i32, 2026), f.year);
    try testing.expectEqualStrings("Thursday", f.weekday);
    try testing.expectEqual(@as(i64, t), try parse("2026-01-01T08:00:00+08:00"));
    try testing.expectEqual(@as(i64, 1709164800), try parse("2024-02-29"));
    try testing.expectEqual(@as(i64, t), try parse("1767225600"));
}

test "datetime core: 闰年与负时间戳边界" {
    try testing.expectError(error.InvalidDateTime, parse("2025-02-29"));
    try testing.expectError(error.InvalidDateTime, parse("2026-13-01"));
    try testing.expectError(error.InvalidDateTime, parse("not-a-date"));
    const zero_iso = try formatIso(testing.allocator, 0);
    defer testing.allocator.free(zero_iso);
    try testing.expectEqualStrings("1970-01-01T00:00:00Z", zero_iso);
    const neg = try formatIso(testing.allocator, -1);
    defer testing.allocator.free(neg);
    try testing.expectEqualStrings("1969-12-31T23:59:59Z", neg);
}

test "datetime core: add 与 diff 计算" {
    const t = try parse("2026-01-01T00:00:00Z");
    const t2 = t + 3661;
    const iso = try formatIso(testing.allocator, t2);
    defer testing.allocator.free(iso);
    try testing.expectEqualStrings("2026-01-01T01:01:01Z", iso);
    const f = fields(t2);
    try testing.expectEqual(@as(u8, 1), f.hour);
    try testing.expectEqual(@as(u8, 1), f.minute);
    try testing.expectEqual(@as(u8, 1), f.second);
}
