//! v0.12.1：移动端 WebSocket 共享纯逻辑（iOS / Android 后端共用 + 宿主单测）。
//!
//! 只包含跨平台状态与事件载荷构造：
//!   - `Links`：ws id → 发起窗口映射（固定容量 16；事件只回发起窗口，不广播串窗）；
//!   - `eventPayload`：`wsEvent` 事件载荷（与桌面 `id/kind/data/binary/code/err` 同形）。

const std = @import("std");

pub const max_links = 16;

pub const Link = struct {
    id: i64,
    win: u32,
};

pub const Links = struct {
    slots: [max_links]?Link = @splat(null),

    /// 登记连接（同 id 覆盖；表满则忽略——调用方在 connect 前可检查）。
    pub fn add(self: *Links, id: i64, win: u32) void {
        for (&self.slots) |*maybe| {
            if (maybe.*) |*row| {
                if (row.id == id) {
                    row.win = win;
                    return;
                }
            }
        }
        for (&self.slots) |*maybe| {
            if (maybe.* == null) {
                maybe.* = .{ .id = id, .win = win };
                return;
            }
        }
    }

    pub fn windowOf(self: *const Links, id: i64) ?u32 {
        for (self.slots) |maybe| {
            const row = maybe orelse continue;
            if (row.id == id) return row.win;
        }
        return null;
    }

    pub fn remove(self: *Links, id: i64) void {
        for (&self.slots) |*maybe| {
            if (maybe.*) |row| {
                if (row.id == id) {
                    maybe.* = null;
                    return;
                }
            }
        }
    }

    pub fn reset(self: *Links) void {
        self.slots = @splat(null);
    }
};

/// `wsEvent` 载荷；`err` 为空时输出 null（与 Linux/macOS 的 `err: null` 对齐）。
/// 调用方持有返回切片。
pub fn eventPayload(
    alloc: std.mem.Allocator,
    id: i64,
    kind: []const u8,
    data: []const u8,
    binary: bool,
    code: u16,
    err: []const u8,
) ![]u8 {
    const err_json = if (err.len == 0)
        "null"
    else
        try errJson(alloc, err);
    defer if (err.len != 0) alloc.free(err_json);
    const kind_json = try std.json.Stringify.valueAlloc(alloc, kind, .{});
    defer alloc.free(kind_json);
    const data_json = try std.json.Stringify.valueAlloc(alloc, data, .{});
    defer alloc.free(data_json);
    return std.fmt.allocPrint(
        alloc,
        "{{\"id\":{d},\"kind\":{s},\"data\":{s},\"binary\":{},\"code\":{d},\"err\":{s}}}",
        .{ id, kind_json, data_json, binary, code, err_json },
    );
}

fn errJson(alloc: std.mem.Allocator, err: []const u8) ![]u8 {
    return std.json.Stringify.valueAlloc(alloc, err, .{});
}

const testing = std.testing;

test "v0.12.1: Links add / windowOf / remove / overwrite / 满表" {
    var links: Links = .{};
    links.add(1, 1);
    links.add(2, 3);
    try testing.expectEqual(@as(?u32, 1), links.windowOf(1));
    try testing.expectEqual(@as(?u32, 3), links.windowOf(2));
    try testing.expectEqual(@as(?u32, null), links.windowOf(99));
    links.add(1, 4);
    try testing.expectEqual(@as(?u32, 4), links.windowOf(1));
    links.remove(1);
    try testing.expectEqual(@as(?u32, null), links.windowOf(1));
    try testing.expectEqual(@as(?u32, 3), links.windowOf(2));

    // 表满：多出的 id 不登记（调用方仍可继续工作，只是事件回落主窗口）
    var full: Links = .{};
    for (0..max_links) |i| full.add(@intCast(i + 1), @intCast((i % 4) + 1));
    full.add(1000, 1);
    try testing.expectEqual(@as(?u32, null), full.windowOf(1000));
    full.reset();
    try testing.expectEqual(@as(?u32, null), full.windowOf(1));
}

test "v0.12.1: eventPayload 消息 / 关闭 / 错误 / 二进制" {
    const a = testing.allocator;
    const open = try eventPayload(a, 7, "open", "", false, 0, "");
    defer a.free(open);
    try testing.expectEqualStrings(
        "{\"id\":7,\"kind\":\"open\",\"data\":\"\",\"binary\":false,\"code\":0,\"err\":null}",
        open,
    );

    const msg = try eventPayload(a, 7, "message", "hi\"x\n", false, 0, "");
    defer a.free(msg);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, msg, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqual(@as(i64, 7), obj.get("id").?.integer);
    try testing.expectEqualStrings("message", obj.get("kind").?.string);
    try testing.expectEqualStrings("hi\"x\n", obj.get("data").?.string);
    try testing.expect(!obj.get("binary").?.bool);
    try testing.expect(obj.get("err").? == .null);

    const bin = try eventPayload(a, 8, "message", "AQID", true, 0, "");
    defer a.free(bin);
    const pb = try std.json.parseFromSlice(std.json.Value, a, bin, .{});
    defer pb.deinit();
    try testing.expect(pb.value.object.get("binary").?.bool);
    try testing.expectEqualStrings("AQID", pb.value.object.get("data").?.string);

    const close = try eventPayload(a, 7, "close", "bye", false, 1000, "");
    defer a.free(close);
    const pc = try std.json.parseFromSlice(std.json.Value, a, close, .{});
    defer pc.deinit();
    try testing.expectEqual(@as(i64, 1000), pc.value.object.get("code").?.integer);
    try testing.expectEqualStrings("bye", pc.value.object.get("data").?.string);

    const err = try eventPayload(a, 7, "error", "", false, 0, "WebSocketFailed");
    defer a.free(err);
    const pe = try std.json.parseFromSlice(std.json.Value, a, err, .{});
    defer pe.deinit();
    try testing.expectEqualStrings("WebSocketFailed", pe.value.object.get("err").?.string);
}
