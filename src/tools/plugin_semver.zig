//! v0.13.0：插件版本约束（semver range）解析与匹配（纯逻辑、零分配）。
//!
//! 支持语法（`|`/`||` 做并集，空格或逗号做交集）：
//!   - 精确：`1.2.3` / `=1.2.3`
//!   - 部分版本：`1` / `1.x`（`>=1.0.0 <2.0.0`）、`1.2` / `1.2.x`（`>=1.2.0 <1.3.0`）
//!   - 通配：`*` / `x` / `X`
//!   - 波浪：`~1.2.3`、`~1.2`、`~1`
//!   - 插入：`^1.2.3`（`<2.0.0`）、`^0.2.3`（`<0.3.0`）、`^0.0.3`（`<0.0.4`）
//!   - 比较子：`>=` `<=` `>` `<`（部分版本按区间上界解释，如 `<=1.2` = `<1.3.0`）
//!   - 连字符区间：`1.2.0 - 2.0.0`（闭区间；部分上界取下一区间前界）
//!
//! 与既有 `plugin_registry.cmpSemver` 一致：比较只看 major/minor/patch 数值段，
//! 忽略 prerelease / build 后缀（精确字符串匹配由调用方先行处理）。

const std = @import("std");

pub const Error = error{ InvalidRange, TooComplex };

const max_or_branches = 16;
const max_comparators = 24;

const Op = enum { eq, lt, lte, gt, gte };

const Cmp = struct { op: Op, ver: [3]u32 };

const Branch = struct {
    items: [max_comparators]Cmp = undefined,
    len: usize = 0,

    fn add(self: *Branch, op: Op, ver: [3]u32) Error!void {
        if (self.len >= max_comparators) return error.TooComplex;
        self.items[self.len] = .{ .op = op, .ver = ver };
        self.len += 1;
    }

    fn match(self: Branch, ver: [3]u32) bool {
        for (self.items[0..self.len]) |c| {
            const ord = cmpTuple(ver, c.ver);
            const ok = switch (c.op) {
                .eq => ord == .eq,
                .lt => ord == .lt,
                .lte => ord != .gt,
                .gt => ord == .gt,
                .gte => ord != .lt,
            };
            if (!ok) return false;
        }
        return true;
    }
};

fn cmpTuple(a: [3]u32, b: [3]u32) std.math.Order {
    inline for (0..3) |i| {
        if (a[i] < b[i]) return .lt;
        if (a[i] > b[i]) return .gt;
    }
    return .eq;
}

const Core = struct {
    nums: [3]u32,
    prec: u2, // 1 = 仅 major；2 = major.minor；3 = x.y.z
};

/// 解析 `X[.Y[.Z]]`（可带 `-pre` / `+build` 后缀）；allow_wild=true 时 `x`/`X`/`*` 视作对应精度通配。
fn parseCore(s_in: []const u8, allow_wild: bool) ?Core {
    const s = std.mem.trim(u8, s_in, " \t");
    if (s.len == 0) return null;
    if (allow_wild and (std.mem.eql(u8, s, "*") or std.mem.eql(u8, s, "x") or std.mem.eql(u8, s, "X"))) {
        return .{ .nums = .{ 0, 0, 0 }, .prec = 1 };
    }
    // 去掉 build / prerelease 后缀（校验前缀数字段即可）
    var core_end: usize = s.len;
    for (s, 0..) |c, i| {
        if (c == '-' or c == '+') {
            if (c == '+' and !allow_wild) {
                // build 元数据：只校验后缀非空
                if (i + 1 >= s.len) return null;
            }
            core_end = i;
            break;
        }
    }
    const body = s[0..core_end];
    var out = Core{ .nums = .{ 0, 0, 0 }, .prec = 0 };
    var it = std.mem.splitScalar(u8, body, '.');
    var part: usize = 0;
    while (it.next()) |seg| {
        if (part >= 3) return null;
        if (seg.len == 0) return null;
        const is_wild = seg.len == 1 and (seg[0] == 'x' or seg[0] == 'X' or seg[0] == '*');
        if (is_wild) {
            if (!allow_wild) return null;
            // 通配之后的段必须也为通配
            while (it.next()) |rest| {
                if (rest.len != 1 or (rest[0] != 'x' and rest[0] != 'X' and rest[0] != '*')) return null;
                part += 1;
                if (part > 3) return null;
            }
            break;
        }
        for (seg) |ch| {
            if (!std.ascii.isDigit(ch)) return null;
        }
        out.nums[part] = std.fmt.parseInt(u32, seg, 10) catch return null;
        out.prec = @intCast(part + 1);
        part += 1;
    }
    if (out.prec == 0) return null;
    return out;
}

fn nextUpper(c: Core) [3]u32 {
    var up = c.nums;
    switch (c.prec) {
        1 => {
            up = .{ up[0] +| 1, 0, 0 };
        },
        2 => {
            up = .{ up[0], up[1] +| 1, 0 };
        },
        else => unreachable,
    }
    return up;
}

fn appendPlain(br: *Branch, c: Core) Error!void {
    switch (c.prec) {
        1 => {
            try br.add(.gte, .{ c.nums[0], 0, 0 });
            try br.add(.lt, nextUpper(c));
        },
        2 => {
            try br.add(.gte, .{ c.nums[0], c.nums[1], 0 });
            try br.add(.lt, nextUpper(c));
        },
        3 => try br.add(.eq, c.nums),
        else => unreachable,
    }
}

fn appendToken(br: *Branch, tok: []const u8) Error!void {
    if (tok.len == 0) return error.InvalidRange;
    if (std.mem.eql(u8, tok, "*") or std.mem.eql(u8, tok, "x") or std.mem.eql(u8, tok, "X")) return;

    var op: ?Op = null;
    var rest: []const u8 = tok;
    if (std.mem.startsWith(u8, tok, ">=")) {
        op = .gte;
        rest = tok[2..];
    } else if (std.mem.startsWith(u8, tok, "<=")) {
        op = .lte;
        rest = tok[2..];
    } else if (std.mem.startsWith(u8, tok, ">")) {
        op = .gt;
        rest = tok[1..];
    } else if (std.mem.startsWith(u8, tok, "<")) {
        op = .lt;
        rest = tok[1..];
    } else if (std.mem.startsWith(u8, tok, "=")) {
        op = .eq;
        rest = tok[1..];
    } else if (tok[0] == '^') {
        const c = parseCore(tok[1..], true) orelse return error.InvalidRange;
        const low = c.nums;
        try br.add(.gte, low);
        const up: [3]u32 = if (c.prec == 1) .{ low[0] +| 1, 0, 0 } else if (low[0] > 0) .{
            low[0] +| 1, 0, 0,
        } else if (c.prec == 2) .{
            0, low[1] +| 1, 0,
        } else if (low[1] > 0) .{
            0, low[1] +| 1, 0,
        } else .{ 0, 0, low[2] +| 1 };
        try br.add(.lt, up);
        return;
    } else if (tok[0] == '~') {
        const c = parseCore(tok[1..], true) orelse return error.InvalidRange;
        try br.add(.gte, c.nums);
        if (c.prec == 1) {
            try br.add(.lt, .{ c.nums[0] +| 1, 0, 0 });
        } else {
            try br.add(.lt, .{ c.nums[0], c.nums[1] +| 1, 0 });
        }
        return;
    }

    if (op) |real_op| {
        const c = parseCore(rest, false) orelse return error.InvalidRange;
        switch (real_op) {
            .eq => try appendPlain(br, c),
            .gte => try br.add(.gte, c.nums),
            .gt => {
                if (c.prec < 3) {
                    try br.add(.gte, nextUpper(c));
                } else try br.add(.gt, c.nums);
            },
            .lt => try br.add(.lt, c.nums),
            .lte => {
                if (c.prec < 3) {
                    try br.add(.lt, nextUpper(c));
                } else try br.add(.lte, c.nums);
            },
        }
        return;
    }

    const c = parseCore(tok, true) orelse return error.InvalidRange;
    try appendPlain(br, c);
}

fn appendBranch(br: *Branch, text: []const u8) Error!void {
    var toks: [64][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.tokenizeAny(u8, text, " \t,");
    while (it.next()) |tok| {
        if (n >= toks.len) return error.TooComplex;
        toks[n] = tok;
        n += 1;
    }
    if (n == 0) return error.InvalidRange;
    var i: usize = 0;
    while (i < n) {
        if (i + 1 < n and std.mem.eql(u8, toks[i + 1], "-")) {
            if (i + 2 >= n) return error.InvalidRange;
            const low = parseCore(toks[i], true) orelse return error.InvalidRange;
            const high = parseCore(toks[i + 2], true) orelse return error.InvalidRange;
            try br.add(.gte, low.nums);
            if (high.prec < 3) {
                try br.add(.lt, nextUpper(high));
            } else {
                try br.add(.lte, high.nums);
            }
            i += 3;
            continue;
        }
        try appendToken(br, toks[i]);
        i += 1;
    }
}

/// 编译 range 为分支数组；无效或超复杂度返回错误。
fn compile(range_in: []const u8, out: *[max_or_branches]Branch) Error!usize {
    const range = std.mem.trim(u8, range_in, " \t\r\n");
    if (range.len == 0) return error.InvalidRange;
    var count: usize = 0;
    var it = std.mem.splitSequence(u8, range, "||");
    while (it.next()) |part| {
        if (count >= max_or_branches) return error.TooComplex;
        out[count] = Branch{};
        try appendBranch(&out[count], part);
        count += 1;
    }
    // 也接受单竖线 `|`（非 `||`）
    if (count == 1 and std.mem.indexOfScalar(u8, range, '|') != null) {
        count = 0;
        var it2 = std.mem.splitScalar(u8, range, '|');
        while (it2.next()) |part| {
            if (count >= max_or_branches) return error.TooComplex;
            out[count] = Branch{};
            try appendBranch(&out[count], part);
            count += 1;
        }
    }
    return count;
}

/// range 字符串是否语法合法。
pub fn isValidRange(range: []const u8) bool {
    var branches: [max_or_branches]Branch = undefined;
    _ = compile(range, &branches) catch return false;
    return true;
}

/// version 是否满足 range（只看数值 x.y.z，非法版本号一律不匹配）。
pub fn matchesRange(version: []const u8, range: []const u8) bool {
    const v = parseCore(version, false) orelse return false;
    var branches: [max_or_branches]Branch = undefined;
    const n = compile(range, &branches) catch return false;
    for (branches[0..n]) |br| {
        if (br.match(v.nums)) return true;
    }
    return false;
}

test "v0.13.0: 精确 / 通配 / 部分版本约束" {
    const testing = std.testing;
    try testing.expect(matchesRange("1.2.3", "1.2.3"));
    try testing.expect(!matchesRange("1.2.4", "1.2.3"));
    try testing.expect(matchesRange("1.2.3", "=1.2.3"));
    try testing.expect(matchesRange("9.9.9", "*"));
    try testing.expect(matchesRange("1.9.9", "1"));
    try testing.expect(matchesRange("1.9.9", "1.x"));
    try testing.expect(!matchesRange("2.0.0", "1.x"));
    try testing.expect(matchesRange("1.2.9", "1.2"));
    try testing.expect(matchesRange("1.2.9", "1.2.x"));
    try testing.expect(!matchesRange("1.3.0", "1.2.x"));
    try testing.expect(!matchesRange("weird", "*"));
    try testing.expect(isValidRange("*") and isValidRange(">=1.0.0 <2.0.0"));
    try testing.expect(!isValidRange("^^1.0.0") and !isValidRange(""));
}

test "v0.13.0: caret 与 tilde 边界" {
    const testing = std.testing;
    try testing.expect(matchesRange("1.9.0", "^1.2.3"));
    try testing.expect(matchesRange("1.2.3", "^1.2.3"));
    try testing.expect(!matchesRange("2.0.0", "^1.2.3"));
    try testing.expect(!matchesRange("1.2.2", "^1.2.3"));
    try testing.expect(matchesRange("0.2.9", "^0.2.3"));
    try testing.expect(!matchesRange("0.3.0", "^0.2.3"));
    try testing.expect(matchesRange("0.0.3", "^0.0.3"));
    try testing.expect(!matchesRange("0.0.4", "^0.0.3"));
    try testing.expect(matchesRange("1.2.9", "~1.2.3"));
    try testing.expect(!matchesRange("1.3.0", "~1.2.3"));
    try testing.expect(matchesRange("1.9.0", "~1"));
}

test "v0.13.0: 比较子交集、并集与连字符区间" {
    const testing = std.testing;
    try testing.expect(matchesRange("1.5.0", ">=1.0.0 <2.0.0"));
    try testing.expect(!matchesRange("2.0.0", ">=1.0.0 <2.0.0"));
    try testing.expect(matchesRange("1.2.5", ">=1.2.0,<=1.2.5"));
    try testing.expect(matchesRange("1.5.0", "^1.0.0 || ^2.0.0"));
    try testing.expect(matchesRange("2.3.0", "^1.0.0 || ^2.0.0"));
    try testing.expect(!matchesRange("3.0.0", "^1.0.0 || ^2.0.0"));
    try testing.expect(matchesRange("1.2.0", "1.2.0 - 2.0.0"));
    try testing.expect(matchesRange("2.0.0", "1.2.0 - 2.0.0"));
    try testing.expect(!matchesRange("2.0.1", "1.2.0 - 2.0.0"));
    try testing.expect(matchesRange("2.0.5", "1.2.0 - 2.0"));
    try testing.expect(matchesRange("1.5.0", ">1.2"));
    try testing.expect(!matchesRange("1.2.9", ">1.2"));
    try testing.expect(matchesRange("1.2.9", "<=1.2"));
    try testing.expect(!matchesRange("1.3.0", "<=1.2"));
}
