//! `json-schema` 官方插件核心：JSON Schema 常用子集校验（纯 std）。
const std = @import("std");

pub const Error = error{ InvalidSchema, OutOfMemory };

pub const Issue = struct {
    path: []const u8,
    message: []const u8,
};

const max_depth: usize = 32;
const max_issues: usize = 100;

const Ctx = struct {
    alloc: std.mem.Allocator,
    issues: std.ArrayListUnmanaged(Issue) = .empty,
    truncated: bool = false,

    fn add(self: *Ctx, path: []const u8, comptime fmt: []const u8, args: anytype) !void {
        if (self.issues.items.len >= max_issues) {
            self.truncated = true;
            return;
        }
        const msg = try std.fmt.allocPrint(self.alloc, fmt, args);
        const p = try self.alloc.dupe(u8, path);
        try self.issues.append(self.alloc, .{ .path = p, .message = msg });
    }
};

fn countCodepoints(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        i += @min(@as(usize, len), s.len - i);
        n += 1;
    }
    return n;
}

fn matchesType(v: std.json.Value, name: []const u8) bool {
    if (std.mem.eql(u8, name, "object")) return v == .object;
    if (std.mem.eql(u8, name, "array")) return v == .array;
    if (std.mem.eql(u8, name, "string")) return v == .string;
    if (std.mem.eql(u8, name, "number")) return v == .integer or v == .float or v == .number_string;
    if (std.mem.eql(u8, name, "integer")) return v == .integer;
    if (std.mem.eql(u8, name, "boolean")) return v == .bool;
    if (std.mem.eql(u8, name, "null")) return v == .null;
    return false;
}

fn asF64(v: std.json.Value) ?f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

pub fn jsonEqual(a: std.json.Value, b: std.json.Value) bool {
    if (a == .integer and b == .integer) return a.integer == b.integer;
    if ((a == .integer or a == .float or a == .number_string) and (b == .integer or b == .float or b == .number_string)) {
        const fa = asF64(a) orelse return false;
        const fb = asF64(b) orelse return false;
        return fa == fb;
    }
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    return switch (a) {
        .null => true,
        .bool => |av| av == b.bool,
        .string => |av| std.mem.eql(u8, av, b.string),
        .array => |av| blk: {
            if (av.items.len != b.array.items.len) break :blk false;
            for (av.items, b.array.items) |x, y| {
                if (!jsonEqual(x, y)) break :blk false;
            }
            break :blk true;
        },
        .object => |av| blk: {
            if (av.count() != b.object.count()) break :blk false;
            var it = av.iterator();
            while (it.next()) |kv| {
                const bv = b.object.get(kv.key_ptr.*) orelse break :blk false;
                if (!jsonEqual(kv.value_ptr.*, bv)) break :blk false;
            }
            break :blk true;
        },
        else => false,
    };
}

fn intOf(v: std.json.Value) ?i64 {
    if (v == .integer) return v.integer;
    return null;
}

fn validateNode(ctx: *Ctx, value: std.json.Value, schema: std.json.Value, path: []const u8, depth: usize) Error!void {
    if (depth > max_depth) {
        try ctx.add(path, "schema depth limit exceeded", .{});
        return;
    }
    if (schema != .object) {
        try ctx.add(path, "schema must be an object", .{});
        return;
    }
    const s = schema.object;

    if (s.get("type")) |tv| {
        var ok = false;
        if (tv == .string) {
            ok = matchesType(value, tv.string);
            if (!ok) try ctx.add(path, "type: expected {s}", .{tv.string});
        } else if (tv == .array) {
            for (tv.array.items) |item| {
                if (item == .string and matchesType(value, item.string)) {
                    ok = true;
                    break;
                }
            }
            if (!ok) try ctx.add(path, "type: no matching type", .{});
        } else {
            return error.InvalidSchema;
        }
    }

    if (s.get("const")) |cv| {
        if (!jsonEqual(value, cv)) try ctx.add(path, "const: value does not match", .{});
    }
    if (s.get("enum")) |ev| {
        if (ev != .array) return error.InvalidSchema;
        var found = false;
        for (ev.array.items) |item| {
            if (jsonEqual(value, item)) {
                found = true;
                break;
            }
        }
        if (!found) try ctx.add(path, "enum: value not allowed", .{});
    }

    switch (value) {
        .string => |sv| {
            const n = countCodepoints(sv);
            if (s.get("minLength")) |mv| {
                if (mv != .integer) return error.InvalidSchema;
                if (n < @as(usize, @intCast(@max(mv.integer, 0)))) try ctx.add(path, "minLength: too short", .{});
            }
            if (s.get("maxLength")) |mv| {
                if (mv != .integer) return error.InvalidSchema;
                if (n > @as(usize, @intCast(@max(mv.integer, 0)))) try ctx.add(path, "maxLength: too long", .{});
            }
        },
        .integer, .float, .number_string => {
            const fv = asF64(value) orelse 0;
            if (s.get("minimum")) |mv| {
                const m = asF64(mv) orelse return error.InvalidSchema;
                if (fv < m) try ctx.add(path, "minimum: value too small", .{});
            }
            if (s.get("maximum")) |mv| {
                const m = asF64(mv) orelse return error.InvalidSchema;
                if (fv > m) try ctx.add(path, "maximum: value too large", .{});
            }
        },
        .array => |av| {
            if (s.get("minItems")) |mv| {
                if (mv != .integer) return error.InvalidSchema;
                if (av.items.len < @as(usize, @intCast(@max(mv.integer, 0)))) try ctx.add(path, "minItems: too few items", .{});
            }
            if (s.get("maxItems")) |mv| {
                if (mv != .integer) return error.InvalidSchema;
                if (av.items.len > @as(usize, @intCast(@max(mv.integer, 0)))) try ctx.add(path, "maxItems: too many items", .{});
            }
            if (s.get("items")) |items| {
                if (items != .object) return error.InvalidSchema;
                for (av.items, 0..) |item, i| {
                    const child_path = try std.fmt.allocPrint(ctx.alloc, "{s}[{d}]", .{ path, i });
                    try validateNode(ctx, item, items, child_path, depth + 1);
                }
            }
        },
        .object => |ov| {
            if (s.get("minProperties")) |mv| {
                if (mv != .integer) return error.InvalidSchema;
                if (ov.count() < @as(usize, @intCast(@max(mv.integer, 0)))) try ctx.add(path, "minProperties: too few properties", .{});
            }
            if (s.get("maxProperties")) |mv| {
                if (mv != .integer) return error.InvalidSchema;
                if (ov.count() > @as(usize, @intCast(@max(mv.integer, 0)))) try ctx.add(path, "maxProperties: too many properties", .{});
            }
            if (s.get("required")) |rv| {
                if (rv != .array) return error.InvalidSchema;
                for (rv.array.items) |item| {
                    if (item != .string) return error.InvalidSchema;
                    if (ov.get(item.string) == null) {
                        try ctx.add(path, "required: missing key '{s}'", .{item.string});
                    }
                }
            }
            var props: ?std.json.ObjectMap = null;
            if (s.get("properties")) |pv| {
                if (pv != .object) return error.InvalidSchema;
                props = pv.object;
            }
            if (props) |pm| {
                var it = pm.iterator();
                while (it.next()) |kv| {
                    if (ov.get(kv.key_ptr.*)) |child_val| {
                        const child_path = try std.fmt.allocPrint(ctx.alloc, "{s}.{s}", .{ path, kv.key_ptr.* });
                        try validateNode(ctx, child_val, kv.value_ptr.*, child_path, depth + 1);
                    }
                }
            }
            if (s.get("additionalProperties")) |ap| {
                if (ap == .bool) {
                    if (!ap.bool) {
                        var it = ov.iterator();
                        while (it.next()) |kv| {
                            const is_known = if (props) |pm| pm.get(kv.key_ptr.*) != null else false;
                            if (!is_known) {
                                const child_path = try std.fmt.allocPrint(ctx.alloc, "{s}.{s}", .{ path, kv.key_ptr.* });
                                try ctx.add(child_path, "additionalProperties: not allowed", .{});
                            }
                        }
                    }
                } else if (ap == .object) {
                    var it = ov.iterator();
                    while (it.next()) |kv| {
                        const is_known = if (props) |pm| pm.get(kv.key_ptr.*) != null else false;
                        if (!is_known) {
                            const child_path = try std.fmt.allocPrint(ctx.alloc, "{s}.{s}", .{ path, kv.key_ptr.* });
                            try validateNode(ctx, kv.value_ptr.*, ap, child_path, depth + 1);
                        }
                    }
                } else {
                    return error.InvalidSchema;
                }
            }
        },
        else => {},
    }
}

pub fn validate(alloc: std.mem.Allocator, value: std.json.Value, schema: std.json.Value) Error![]Issue {
    if (schema != .object) return error.InvalidSchema;
    var ctx = Ctx{ .alloc = alloc };
    try validateNode(&ctx, value, schema, "$", 0);
    _ = intOf;
    if (ctx.truncated) {
        const msg = try alloc.dupe(u8, "errors truncated");
        try ctx.issues.append(alloc, .{ .path = "$", .message = msg });
    }
    return ctx.issues.toOwnedSlice(alloc);
}

const testing = std.testing;

fn parseVal(a: std.mem.Allocator, text: []const u8) !std.json.Value {
    const p = try std.json.parseFromSlice(std.json.Value, a, text, .{});
    return p.value;
}

test "json-schema core: 嵌套对象与必填/类型校验" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const schema = try parseVal(a, "{\"type\":\"object\",\"required\":[\"name\",\"age\"],\"properties\":{\"name\":{\"type\":\"string\",\"minLength\":2},\"age\":{\"type\":\"integer\",\"minimum\":0},\"tags\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"extra\":false}}");
    const ok = try parseVal(a, "{\"name\":\"zilt\",\"age\":3,\"tags\":[\"a\"]}");
    const issues = try validate(a, ok, schema);
    try testing.expectEqual(@as(usize, 0), issues.len);

    const bad = try parseVal(a, "{\"name\":\"z\",\"age\":-1,\"tags\":[1]}");
    const errs = try validate(a, bad, schema);
    try testing.expectEqual(@as(usize, 3), errs.len);
    try testing.expectEqualStrings("$.name", errs[0].path);
    try testing.expectEqualStrings("$.age", errs[1].path);
    try testing.expectEqualStrings("$.tags[0]", errs[2].path);
}

test "json-schema core: enum/const/additionalProperties" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const schema = try parseVal(a, "{\"type\":\"object\",\"properties\":{\"mode\":{\"enum\":[\"a\",\"b\"]}},\"additionalProperties\":false}");
    const bad = try parseVal(a, "{\"mode\":\"c\",\"x\":1}");
    const errs = try validate(a, bad, schema);
    try testing.expectEqual(@as(usize, 2), errs.len);
    const schema2 = try parseVal(a, "{\"type\":\"object\",\"additionalProperties\":{\"type\":\"integer\"}}");
    const bad2 = try parseVal(a, "{\"x\":\"str\"}");
    const errs2 = try validate(a, bad2, schema2);
    try testing.expectEqual(@as(usize, 1), errs2.len);
    try testing.expectEqualStrings("$.x", errs2[0].path);
}

test "json-schema core: 非法 schema 报错" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try parseVal(a, "1");
    try testing.expectError(error.InvalidSchema, validate(a, v, try parseVal(a, "[]")));
    try testing.expectError(error.InvalidSchema, validate(a, v, try parseVal(a, "{\"type\":123}")));
}
