//! `semver` 官方插件核心：SemVer 2.0 解析 / 比较 / 范围满足 / 升级（纯 std）。
const std = @import("std");

pub const Error = error{ InvalidVersion, InvalidRange, OutOfMemory };

pub const Version = struct {
    major: u64,
    minor: u64,
    patch: u64,
    pre: []const []const u8 = &.{},
    build: []const []const u8 = &.{},
};

const Part = struct {
    major: ?u64 = null,
    minor: ?u64 = null,
    patch: ?u64 = null,
    pre: []const []const u8 = &.{},
    build: []const []const u8 = &.{},
    has_pre: bool = false,
    wildcard: bool = false,
};

fn isNumericId(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

fn validIdent(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '-')) return false;
    }
    return true;
}

fn parseNumericPart(s: []const u8) ?struct { n: ?u64, wildcard: bool } {
    if (s.len == 0) return null;
    if (std.mem.eql(u8, s, "x") or std.mem.eql(u8, s, "X") or std.mem.eql(u8, s, "*")) return .{ .n = null, .wildcard = true };
    if (s.len > 1 and s[0] == '0') return null;
    if (!isNumericId(s)) return null;
    const n = std.fmt.parseInt(u64, s, 10) catch return null;
    return .{ .n = n, .wildcard = false };
}

fn parsePartial(alloc: std.mem.Allocator, text: []const u8) Error!Part {
    if (text.len == 0 or text.len > 256) return error.InvalidVersion;
    var core = text;
    var build_slice: ?[]const u8 = null;
    if (std.mem.indexOfScalar(u8, core, '+')) |plus| {
        build_slice = core[plus + 1 ..];
        core = core[0..plus];
        if (build_slice.?.len == 0) return error.InvalidVersion;
    }
    var pre_slice: ?[]const u8 = null;
    if (std.mem.indexOfScalar(u8, core, '-')) |dash| {
        pre_slice = core[dash + 1 ..];
        core = core[0..dash];
        if (pre_slice.?.len == 0) return error.InvalidVersion;
    }
    var part = Part{};
    var it = std.mem.splitScalar(u8, core, '.');
    var idx: usize = 0;
    var saw_wild = false;
    while (it.next()) |seg| {
        if (idx >= 3) return error.InvalidVersion;
        const parsed = parseNumericPart(seg) orelse return error.InvalidVersion;
        if (saw_wild and !parsed.wildcard) return error.InvalidVersion;
        if (parsed.wildcard) saw_wild = true;
        switch (idx) {
            0 => part.major = parsed.n,
            1 => part.minor = parsed.n,
            2 => part.patch = parsed.n,
            else => unreachable,
        }
        idx += 1;
    }
    if (idx == 0) return error.InvalidVersion;
    part.wildcard = saw_wild;
    if (pre_slice) |ps| {
        var pre_list: std.ArrayListUnmanaged([]const u8) = .empty;
        var pit = std.mem.splitScalar(u8, ps, '.');
        while (pit.next()) |id| {
            if (!validIdent(id)) return error.InvalidVersion;
            if (isNumericId(id) and id.len > 1 and id[0] == '0') return error.InvalidVersion;
            try pre_list.append(alloc, id);
        }
        part.pre = try pre_list.toOwnedSlice(alloc);
        part.has_pre = true;
    }
    if (build_slice) |bs| {
        var build_list: std.ArrayListUnmanaged([]const u8) = .empty;
        var bit = std.mem.splitScalar(u8, bs, '.');
        while (bit.next()) |id| {
            if (!validIdent(id)) return error.InvalidVersion;
            try build_list.append(alloc, id);
        }
        part.build = try build_list.toOwnedSlice(alloc);
    }
    return part;
}

pub fn parse(alloc: std.mem.Allocator, text: []const u8) Error!Version {
    const p = try parsePartial(alloc, text);
    if (p.major == null or p.minor == null or p.patch == null or p.wildcard) return error.InvalidVersion;
    return .{
        .major = p.major.?,
        .minor = p.minor.?,
        .patch = p.patch.?,
        .pre = p.pre,
        .build = p.build,
    };
}

fn cmpU64(a: u64, b: u64) i32 {
    if (a < b) return -1;
    if (a > b) return 1;
    return 0;
}

fn cmpId(a: []const u8, b: []const u8) i32 {
    const an = isNumericId(a);
    const bn = isNumericId(b);
    if (an and bn) {
        const ai = std.fmt.parseInt(u64, a, 10) catch return if (std.mem.order(u8, a, b) == .lt) -1 else 1;
        const bi = std.fmt.parseInt(u64, b, 10) catch return if (std.mem.order(u8, a, b) == .lt) -1 else 1;
        return cmpU64(ai, bi);
    }
    if (an and !bn) return -1;
    if (!an and bn) return 1;
    return switch (std.mem.order(u8, a, b)) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
}

pub fn comparePre(a: []const []const u8, b: []const []const u8) i32 {
    if (a.len == 0 and b.len == 0) return 0;
    if (a.len == 0) return 1;
    if (b.len == 0) return -1;
    const n = @min(a.len, b.len);
    for (0..n) |i| {
        const c = cmpId(a[i], b[i]);
        if (c != 0) return c;
    }
    return cmpU64(a.len, b.len);
}

pub fn compare(a: Version, b: Version) i32 {
    const major = cmpU64(a.major, b.major);
    if (major != 0) return major;
    const minor = cmpU64(a.minor, b.minor);
    if (minor != 0) return minor;
    const patch = cmpU64(a.patch, b.patch);
    if (patch != 0) return patch;
    return comparePre(a.pre, b.pre);
}

fn fill(part: Part) Version {
    return .{ .major = part.major orelse 0, .minor = part.minor orelse 0, .patch = part.patch orelse 0, .pre = part.pre };
}

fn upperOf(part: Part) Error!Version {
    if (part.major == null) return error.InvalidRange;
    if (part.minor == null) {
        return .{ .major = std.math.add(u64, part.major.?, 1) catch return error.InvalidRange, .minor = 0, .patch = 0 };
    }
    return .{ .major = part.major.?, .minor = std.math.add(u64, part.minor.?, 1) catch return error.InvalidRange, .patch = 0 };
}

fn tokenMatches(alloc: std.mem.Allocator, v: Version, token_in: []const u8, allow_pre: *bool) Error!bool {
    var token = std.mem.trim(u8, token_in, " \t\r\n,");
    if (token.len == 0) return true;
    if (std.mem.eql(u8, token, "*") or std.mem.eql(u8, token, "x") or std.mem.eql(u8, token, "X")) return true;

    var op: enum { eq, lt, le, gt, ge, caret, tilde } = .eq;
    if (std.mem.startsWith(u8, token, ">=")) {
        op = .ge;
        token = token[2..];
    } else if (std.mem.startsWith(u8, token, "<=")) {
        op = .le;
        token = token[2..];
    } else if (std.mem.startsWith(u8, token, ">")) {
        op = .gt;
        token = token[1..];
    } else if (std.mem.startsWith(u8, token, "<")) {
        op = .lt;
        token = token[1..];
    } else if (std.mem.startsWith(u8, token, "=")) {
        op = .eq;
        token = token[1..];
    } else if (std.mem.startsWith(u8, token, "^")) {
        op = .caret;
        token = token[1..];
    } else if (std.mem.startsWith(u8, token, "~")) {
        op = .tilde;
        token = token[1..];
    }
    if (token.len == 0) return error.InvalidRange;
    const p = parsePartial(alloc, token) catch return error.InvalidRange;
    if (p.has_pre) allow_pre.* = true;
    const lower = fill(p);
    switch (op) {
        .eq => {
            if (p.wildcard or p.minor == null or p.patch == null) {
                if (compare(v, lower) < 0) return false;
                const up = try upperOf(p);
                return compare(v, up) < 0;
            }
            return compare(v, lower) == 0;
        },
        .ge => return compare(v, lower) >= 0,
        .gt => return compare(v, lower) > 0,
        .le => return compare(v, lower) <= 0,
        .lt => return compare(v, lower) < 0,
        .tilde => {
            if (compare(v, lower) < 0) return false;
            const up = try upperOf(p);
            return compare(v, up) < 0;
        },
        .caret => {
            if (compare(v, lower) < 0) return false;
            const up = if (p.major.? > 0)
                Version{ .major = std.math.add(u64, p.major.?, 1) catch return error.InvalidRange, .minor = 0, .patch = 0 }
            else if (p.minor == null)
                Version{ .major = 1, .minor = 0, .patch = 0 }
            else if (p.minor.? > 0 or p.patch == null)
                Version{ .major = 0, .minor = std.math.add(u64, p.minor.?, 1) catch return error.InvalidRange, .patch = 0 }
            else
                Version{ .major = 0, .minor = 0, .patch = std.math.add(u64, p.patch.?, 1) catch return error.InvalidRange };
            return compare(v, up) < 0;
        },
    }
}

fn altMatches(alloc: std.mem.Allocator, v: Version, alt_raw: []const u8) Error!bool {
    const alt = std.mem.trim(u8, alt_raw, " \t\r\n");
    if (alt.len == 0) return error.InvalidRange;
    var allow_pre = false;
    if (std.mem.indexOf(u8, alt, " - ")) |dash_at| {
        const left = std.mem.trim(u8, alt[0..dash_at], " \t");
        const right_raw = std.mem.trim(u8, alt[dash_at + 3 ..], " \t");
        if (left.len == 0 or right_raw.len == 0) return error.InvalidRange;
        // 右侧不允许再有空白（避免把复杂范围误解析为连字符范围）
        if (std.mem.indexOfAny(u8, right_raw, " \t") != null) return error.InvalidRange;
        const lp = parsePartial(alloc, left) catch return error.InvalidRange;
        const rp = parsePartial(alloc, right_raw) catch return error.InvalidRange;
        if (lp.has_pre or rp.has_pre) allow_pre = true;
        const lower = fill(lp);
        var ok = compare(v, lower) >= 0;
        if (ok) {
            if (rp.wildcard or rp.minor == null or rp.patch == null) {
                const up = try upperOf(rp);
                ok = compare(v, up) < 0;
            } else {
                ok = compare(v, fill(rp)) <= 0;
            }
        }
        if (!ok) return false;
        if (v.pre.len > 0 and !allow_pre) return false;
        return true;
    }
    var it = std.mem.tokenizeAny(u8, alt, " \t,");
    var any = false;
    while (it.next()) |tok| {
        any = true;
        if (!try tokenMatches(alloc, v, tok, &allow_pre)) return false;
    }
    if (!any) return error.InvalidRange;
    if (v.pre.len > 0 and !allow_pre) return false;
    return true;
}

pub fn satisfies(alloc: std.mem.Allocator, v: Version, range_text: []const u8) Error!bool {
    const text = std.mem.trim(u8, range_text, " \t\r\n");
    if (text.len == 0) return error.InvalidRange;
    var alts = std.mem.splitSequence(u8, text, "||");
    var any_alt = false;
    while (alts.next()) |alt| {
        any_alt = true;
        if (try altMatches(alloc, v, alt)) return true;
    }
    if (!any_alt) return error.InvalidRange;
    return false;
}

pub fn bump(alloc: std.mem.Allocator, v: Version, part: []const u8) Error![]u8 {
    if (std.mem.eql(u8, part, "major")) {
        return std.fmt.allocPrint(alloc, "{d}.0.0", .{std.math.add(u64, v.major, 1) catch return error.InvalidVersion}) catch error.OutOfMemory;
    }
    if (std.mem.eql(u8, part, "minor")) {
        return std.fmt.allocPrint(alloc, "{d}.{d}.0", .{ v.major, std.math.add(u64, v.minor, 1) catch return error.InvalidVersion }) catch error.OutOfMemory;
    }
    if (std.mem.eql(u8, part, "patch")) {
        return std.fmt.allocPrint(alloc, "{d}.{d}.{d}", .{ v.major, v.minor, std.math.add(u64, v.patch, 1) catch return error.InvalidVersion }) catch error.OutOfMemory;
    }
    return error.InvalidVersion;
}

const testing = std.testing;

test "semver core: parse 与 compare（预发布优先级）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v1 = try parse(a, "1.2.3-alpha.1+build.5");
    try testing.expectEqual(@as(u64, 1), v1.major);
    try testing.expectEqual(@as(u64, 2), v1.minor);
    try testing.expectEqual(@as(u64, 3), v1.patch);
    try testing.expectEqualStrings("alpha", v1.pre[0]);
    try testing.expectEqualStrings("build", v1.build[0]);
    const v2 = try parse(a, "1.2.3");
    try testing.expectEqual(@as(i32, -1), compare(v1, v2));
    try testing.expectEqual(@as(i32, 0), compare(v2, try parse(a, "1.2.3+other")));
    try testing.expectError(error.InvalidVersion, parse(a, "1.2"));
    try testing.expectError(error.InvalidVersion, parse(a, "01.2.3"));
    try testing.expectError(error.InvalidVersion, parse(a, "1.2.3-"));
}

test "semver core: satisfies 常见范围" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try parse(a, "1.2.3");
    try testing.expect(try satisfies(a, v, "^1.0.0"));
    try testing.expect(try satisfies(a, v, "~1.2.0"));
    try testing.expect(!try satisfies(a, v, "~1.3.0"));
    try testing.expect(try satisfies(a, v, ">=1.0.0 <2.0.0"));
    try testing.expect(try satisfies(a, v, "1.2.x"));
    try testing.expect(try satisfies(a, v, "1.0.0 - 1.5.0"));
    try testing.expect(try satisfies(a, v, "0.9.0 || ^1.2"));
    try testing.expect(!try satisfies(a, v, "^2.0.0"));
    try testing.expectError(error.InvalidRange, satisfies(a, v, ""));
    try testing.expectError(error.InvalidRange, satisfies(a, v, "=>1.0.0"));
}

test "semver core: bump 与预发布排除" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try parse(a, "1.2.3");
    const major = try bump(a, v, "major");
    try testing.expectEqualStrings("2.0.0", major);
    const minor = try bump(a, v, "minor");
    try testing.expectEqualStrings("1.3.0", minor);
    const patch = try bump(a, v, "patch");
    try testing.expectEqualStrings("1.2.4", patch);
    const pre = try parse(a, "1.5.0-beta.1");
    try testing.expect(!try satisfies(a, pre, "^1.0.0"));
    try testing.expect(try satisfies(a, pre, ">=1.5.0-beta.0 <2.0.0"));
}
