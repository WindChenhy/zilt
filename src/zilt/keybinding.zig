//! v1.0.1-d：窗口级按键绑定匹配（平台无关纯逻辑）。
//!
//! 语义与 Windows `mergeKeyBindingAccel` / Linux `matchKeyBinding` 一致：
//! `Config.Hotkey.key` 为大写单字符 A-Z / 0-9 或 F1-F12；修饰符必须完全一致
//! （不允许「未声明的修饰键被按下也算匹配」）。
const std = @import("std");
const Config = @import("config.zig").Config;

pub const Mods = struct {
    ctrl: bool = false,
    alt: bool = false,
    shift: bool = false,
    win: bool = false,

    pub fn eql(a: Mods, b: Mods) bool {
        return a.ctrl == b.ctrl and a.alt == b.alt and a.shift == b.shift and a.win == b.win;
    }
};

/// 规范化按键名：单字符统一大写；F1-F12 大小写不敏感保留（"f7" → "F7"）。
/// 无法识别返回 null。
pub fn normalizeKey(raw: []const u8, buf: *[4]u8) ?[]const u8 {
    if (raw.len == 1) {
        buf[0] = std.ascii.toUpper(raw[0]);
        return buf[0..1];
    }
    if (raw.len >= 2 and raw.len <= 3 and (raw[0] == 'F' or raw[0] == 'f')) {
        var out: [3]u8 = undefined;
        out[0] = 'F';
        for (raw[1..], 1..) |c, i| {
            if (!std.ascii.isDigit(c)) return null;
            out[i] = c;
        }
        const n = std.fmt.parseInt(u8, out[1..raw.len], 10) catch return null;
        if (n < 1 or n > 12) return null;
        @memcpy(buf[0..raw.len], out[0..raw.len]);
        return buf[0..raw.len];
    }
    return null;
}

/// 在 bindings 中查找与 (key, mods) 匹配的绑定，返回其 id。
pub fn match(bindings: []const Config.Hotkey, key: []const u8, mods: Mods) ?[]const u8 {
    var kbuf: [4]u8 = undefined;
    const want = normalizeKey(key, &kbuf) orelse return null;
    for (bindings) |hk| {
        var hbuf: [4]u8 = undefined;
        const have = normalizeKey(hk.key, &hbuf) orelse continue;
        if (!std.mem.eql(u8, have, want)) continue;
        const bm = Mods{ .ctrl = hk.ctrl, .alt = hk.alt, .shift = hk.shift, .win = hk.win };
        if (bm.eql(mods)) return hk.id;
    }
    return null;
}

const testing = std.testing;

test "keybinding: normalizeKey 单字符/功能键/非法" {
    var buf: [4]u8 = undefined;
    try testing.expectEqualStrings("N", normalizeKey("n", &buf).?);
    try testing.expectEqualStrings("7", normalizeKey("7", &buf).?);
    try testing.expectEqualStrings("F7", normalizeKey("f7", &buf).?);
    try testing.expectEqualStrings("F12", normalizeKey("F12", &buf).?);
    try testing.expect(normalizeKey("F13", &buf) == null);
    try testing.expect(normalizeKey("F0", &buf) == null);
    try testing.expectEqualStrings("F", normalizeKey("F", &buf).?); // 单字符键 F，不是功能键
    try testing.expect(normalizeKey("n ", &buf) == null);
    try testing.expect(normalizeKey("", &buf) == null);
}

test "keybinding: match 要求键位与修饰符完全一致" {
    const bindings = [_]Config.Hotkey{
        .{ .id = "save", .key = "S", .ctrl = true },
        .{ .id = "quick", .key = "N", .ctrl = true, .alt = true },
        .{ .id = "help", .key = "F7" },
    };
    try testing.expectEqualStrings("save", match(&bindings, "s", .{ .ctrl = true }).?);
    try testing.expect(match(&bindings, "s", .{}) == null);
    try testing.expect(match(&bindings, "s", .{ .ctrl = true, .shift = true }) == null);
    try testing.expectEqualStrings("quick", match(&bindings, "N", .{ .ctrl = true, .alt = true }).?);
    try testing.expectEqualStrings("help", match(&bindings, "f7", .{}).?);
    try testing.expect(match(&bindings, "f8", .{}) == null);
    try testing.expect(match(&bindings, "x", .{ .ctrl = true }) == null);
}
