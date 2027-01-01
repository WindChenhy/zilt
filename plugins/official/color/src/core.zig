//! `color` 官方插件核心：CSS 颜色解析、hex/rgb/hsl 转换与 WCAG 对比度（纯 std）。
const std = @import("std");

pub const Color = struct { r: u8, g: u8, b: u8, a: u8 = 255 };

pub const Error = error{ InvalidColor, OutOfMemory };

fn hexDigit(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

fn parseByte(s: []const u8) ?u8 {
    const t = std.mem.trim(u8, s, " \t");
    if (t.len == 0 or t.len > 3) return null;
    const v = std.fmt.parseInt(u16, t, 10) catch return null;
    if (v > 255) return null;
    return @intCast(v);
}

fn parseAlpha(s: []const u8) ?u8 {
    const t = std.mem.trim(u8, s, " \t");
    if (t.len == 0) return null;
    if (std.mem.indexOfScalar(u8, t, '.') != null) {
        const f = std.fmt.parseFloat(f64, t) catch return null;
        if (f < 0 or f > 1) return null;
        return @intFromFloat(@round(f * 255.0));
    }
    const v = std.fmt.parseInt(u16, t, 10) catch return null;
    if (v <= 255) return @intCast(v);
    return null;
}

fn hslToRgb(h: f64, s: f64, l: f64) Color {
    var hh = h;
    while (hh < 0) hh += 360;
    hh = @mod(hh, 360) / 360.0;
    const ss = s / 100.0;
    const ll = l / 100.0;
    if (ss == 0) {
        const v: u8 = @intFromFloat(@round(ll * 255.0));
        return .{ .r = v, .g = v, .b = v };
    }
    const q = if (ll < 0.5) ll * (1 + ss) else ll + ss - ll * ss;
    const p = 2 * ll - q;
    const hue2 = struct {
        fn f(t_in: f64, pp: f64, qq: f64) f64 {
            var t = t_in;
            if (t < 0) t += 1;
            if (t > 1) t -= 1;
            if (t < 1.0 / 6.0) return pp + (qq - pp) * 6 * t;
            if (t < 0.5) return qq;
            if (t < 2.0 / 3.0) return pp + (qq - pp) * (2.0 / 3.0 - t) * 6;
            return pp;
        }
    }.f;
    const r = hue2(hh + 1.0 / 3.0, p, q);
    const g = hue2(hh, p, q);
    const b = hue2(hh - 1.0 / 3.0, p, q);
    return .{
        .r = @intFromFloat(@round(r * 255.0)),
        .g = @intFromFloat(@round(g * 255.0)),
        .b = @intFromFloat(@round(b * 255.0)),
    };
}

fn splitArgs(inner: []const u8) ?struct { items: [4][]const u8, len: usize } {
    var out: [4][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, inner, ',');
    while (it.next()) |raw| {
        if (n >= 4) return null;
        out[n] = std.mem.trim(u8, raw, " \t");
        n += 1;
    }
    return .{ .items = out, .len = n };
}

pub fn parse(value: []const u8) Error!Color {
    const text = std.mem.trim(u8, value, " \t\r\n");
    if (text.len == 0 or text.len > 128) return error.InvalidColor;
    if (text[0] == '#') {
        const h = text[1..];
        if (h.len != 3 and h.len != 4 and h.len != 6 and h.len != 8) return error.InvalidColor;
        var bytes: [4]u8 = .{ 0, 0, 0, 255 };
        if (h.len == 3 or h.len == 4) {
            for (0..h.len) |i| {
                const d = hexDigit(h[i]) orelse return error.InvalidColor;
                bytes[i] = (d << 4) | d;
            }
            if (h.len == 3) bytes[3] = 255;
        } else {
            var i: usize = 0;
            while (i < h.len / 2) : (i += 1) {
                const hi = hexDigit(h[i * 2]) orelse return error.InvalidColor;
                const lo = hexDigit(h[i * 2 + 1]) orelse return error.InvalidColor;
                bytes[i] = (hi << 4) | lo;
            }
            if (h.len == 6) bytes[3] = 255;
        }
        return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
    }
    const open = std.mem.indexOfScalar(u8, text, '(') orelse return error.InvalidColor;
    if (text.len < open + 2 or text[text.len - 1] != ')') return error.InvalidColor;
    const name = std.mem.trim(u8, text[0..open], " \t");
    const args = splitArgs(text[open + 1 .. text.len - 1]) orelse return error.InvalidColor;

    if (std.ascii.eqlIgnoreCase(name, "rgb") or std.ascii.eqlIgnoreCase(name, "rgba")) {
        if (args.len != 3 and args.len != 4) return error.InvalidColor;
        if (args.len == 4 and std.ascii.eqlIgnoreCase(name, "rgb")) return error.InvalidColor;
        const r = parseByte(args.items[0]) orelse return error.InvalidColor;
        const g = parseByte(args.items[1]) orelse return error.InvalidColor;
        const b = parseByte(args.items[2]) orelse return error.InvalidColor;
        var a: u8 = 255;
        if (args.len == 4) a = parseAlpha(args.items[3]) orelse return error.InvalidColor;
        return .{ .r = r, .g = g, .b = b, .a = a };
    }
    if (std.ascii.eqlIgnoreCase(name, "hsl") or std.ascii.eqlIgnoreCase(name, "hsla")) {
        if (args.len != 3 and args.len != 4) return error.InvalidColor;
        if (args.len == 4 and std.ascii.eqlIgnoreCase(name, "hsl")) return error.InvalidColor;
        var buf: [3][]const u8 = undefined;
        for (0..3) |i| {
            var raw = args.items[i];
            if (i > 0) {
                if (raw.len == 0 or raw[raw.len - 1] != '%') return error.InvalidColor;
                raw = raw[0 .. raw.len - 1];
            }
            const f = std.fmt.parseFloat(f64, raw) catch return error.InvalidColor;
            if (f < 0 or f > (if (i == 0) @as(f64, 360) else @as(f64, 100))) return error.InvalidColor;
            buf[i] = raw;
        }
        const h = std.fmt.parseFloat(f64, buf[0]) catch return error.InvalidColor;
        const s = std.fmt.parseFloat(f64, buf[1]) catch return error.InvalidColor;
        const l = std.fmt.parseFloat(f64, buf[2]) catch return error.InvalidColor;
        var c = hslToRgb(h, s, l);
        if (args.len == 4) c.a = parseAlpha(args.items[3]) orelse return error.InvalidColor;
        return c;
    }
    return error.InvalidColor;
}

pub fn formatHex(alloc: std.mem.Allocator, c: Color) Error![]u8 {
    return if (c.a == 255)
        std.fmt.allocPrint(alloc, "#{x:0>2}{x:0>2}{x:0>2}", .{ c.r, c.g, c.b }) catch error.OutOfMemory
    else
        std.fmt.allocPrint(alloc, "#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ c.r, c.g, c.b, c.a }) catch error.OutOfMemory;
}

fn alphaText(buf: []u8, a: u8) []const u8 {
    if (a == 255) return "1";
    if (a == 0) return "0";
    const thousandths: u32 = @intFromFloat(@round(@as(f64, @floatFromInt(a)) * 1000.0 / 255.0));
    return std.fmt.bufPrint(buf, "0.{d:0>3}", .{thousandths}) catch "0";
}

pub fn formatRgb(alloc: std.mem.Allocator, c: Color) Error![]u8 {
    if (c.a == 255) {
        return std.fmt.allocPrint(alloc, "rgb({d}, {d}, {d})", .{ c.r, c.g, c.b }) catch error.OutOfMemory;
    }
    var buf: [8]u8 = undefined;
    return std.fmt.allocPrint(alloc, "rgba({d}, {d}, {d}, {s})", .{ c.r, c.g, c.b, alphaText(&buf, c.a) }) catch error.OutOfMemory;
}

pub fn formatHsl(alloc: std.mem.Allocator, c: Color) Error![]u8 {
    const rf = @as(f64, @floatFromInt(c.r)) / 255.0;
    const gf = @as(f64, @floatFromInt(c.g)) / 255.0;
    const bf = @as(f64, @floatFromInt(c.b)) / 255.0;
    const mx = @max(rf, @max(gf, bf));
    const mn = @min(rf, @min(gf, bf));
    const l = (mx + mn) / 2.0;
    var h: f64 = 0;
    var s: f64 = 0;
    if (mx != mn) {
        const d = mx - mn;
        s = if (l > 0.5) d / (2.0 - mx - mn) else d / (mx + mn);
        if (mx == rf) {
            h = (gf - bf) / d + (if (gf < bf) @as(f64, 6) else @as(f64, 0));
        } else if (mx == gf) {
            h = (bf - rf) / d + 2;
        } else {
            h = (rf - gf) / d + 4;
        }
        h *= 60.0;
    }
    const hi: u32 = @intFromFloat(@round(h));
    const si: u32 = @intFromFloat(@round(s * 100.0));
    const li: u32 = @intFromFloat(@round(l * 100.0));
    if (c.a == 255) {
        return std.fmt.allocPrint(alloc, "hsl({d}, {d}%, {d}%)", .{ hi, si, li }) catch error.OutOfMemory;
    }
    var buf: [8]u8 = undefined;
    return std.fmt.allocPrint(alloc, "hsla({d}, {d}%, {d}%, {s})", .{ hi, si, li, alphaText(&buf, c.a) }) catch error.OutOfMemory;
}

fn linearize(v: u8) f64 {
    const s = @as(f64, @floatFromInt(v)) / 255.0;
    return if (s <= 0.03928) s / 12.92 else std.math.pow(f64, (s + 0.055) / 1.055, 2.4);
}

pub fn relativeLuminance(c: Color) f64 {
    return 0.2126 * linearize(c.r) + 0.7152 * linearize(c.g) + 0.0722 * linearize(c.b);
}

pub fn contrastRatio(a: Color, b: Color) f64 {
    const la = relativeLuminance(a);
    const lb = relativeLuminance(b);
    const hi = @max(la, lb);
    const lo = @min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
}

const testing = std.testing;

test "color core: 解析 hex / rgb / rgba / hsl" {
    const c1 = try parse("#f00");
    try testing.expectEqual(@as(u8, 255), c1.r);
    try testing.expectEqual(@as(u8, 0), c1.g);
    try testing.expectEqual(@as(u8, 255), c1.a);
    const c2 = try parse("#11223380");
    try testing.expectEqual(@as(u8, 0x11), c2.r);
    try testing.expectEqual(@as(u8, 0x80), c2.a);
    const c3 = try parse("rgba(10, 20, 30, 0.5)");
    try testing.expectEqual(@as(u8, 10), c3.r);
    try testing.expectEqual(@as(u8, 128), c3.a);
    const c4 = try parse("hsl(120, 100%, 50%)");
    try testing.expectEqual(@as(u8, 0), c4.r);
    try testing.expectEqual(@as(u8, 255), c4.g);
    try testing.expectEqual(@as(u8, 0), c4.b);
}

test "color core: 非法颜色拒绝" {
    try testing.expectError(error.InvalidColor, parse(""));
    try testing.expectError(error.InvalidColor, parse("#12"));
    try testing.expectError(error.InvalidColor, parse("rgb(300, 0, 0)"));
    try testing.expectError(error.InvalidColor, parse("hsl(120, 50, 50)"));
    try testing.expectError(error.InvalidColor, parse("rgb(1,2,3,4)"));
}

test "color core: 格式化与 WCAG 对比度" {
    const a = testing.allocator;
    const red = try parse("#ff0000");
    const hx = try formatHex(a, red);
    defer a.free(hx);
    try testing.expectEqualStrings("#ff0000", hx);
    const rgb = try formatRgb(a, red);
    defer a.free(rgb);
    try testing.expectEqualStrings("rgb(255, 0, 0)", rgb);
    const hsl = try formatHsl(a, red);
    defer a.free(hsl);
    try testing.expectEqualStrings("hsl(0, 100%, 50%)", hsl);
    const white = try parse("#fff");
    const black = try parse("#000");
    try testing.expectApproxEqAbs(@as(f64, 21.0), contrastRatio(white, black), 0.01);
    try testing.expect(contrastRatio(white, black) >= 7.0);
}
