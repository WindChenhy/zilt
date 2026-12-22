//! v0.12.3：移动端原生插件共享纯逻辑（宿主路由表 + 参数校验）。
//!
//! 原生插件回调携带调用方窗口上下文（iOS `UIViewController` / Android `Activity`），
//! 结果事件 `nativePluginResult` 必须只回到发起调用的那个 webview（多窗口时不串窗）。
//! 两端共用本模块的 `RequestWindows`：按 `requestId` 记录发起窗口，结果回传后释放。

const std = @import("std");

pub const max_pending = 32;
pub const max_id_len = 64;

const Entry = struct {
    id: [max_id_len]u8,
    id_len: u8,
    win: u32,
};

pub const RequestWindows = struct {
    slots: [max_pending]?Entry = @splat(null),

    /// 登记请求 → 发起窗口。同 id 覆盖；id 空/超长或表满返回 false（调用方仍可工作，事件回落当前窗口）。
    pub fn add(self: *RequestWindows, request_id: []const u8, win: u32) bool {
        if (request_id.len == 0 or request_id.len > max_id_len) return false;
        for (&self.slots) |*maybe| {
            if (maybe.*) |*row| {
                if (row.id_len == request_id.len and std.mem.eql(u8, row.id[0..row.id_len], request_id)) {
                    row.win = win;
                    return true;
                }
            }
        }
        for (&self.slots) |*maybe| {
            if (maybe.* == null) {
                var row = Entry{ .id = undefined, .id_len = @intCast(request_id.len), .win = win };
                @memcpy(row.id[0..request_id.len], request_id);
                maybe.* = row;
                return true;
            }
        }
        return false;
    }

    pub fn windowOf(self: *const RequestWindows, request_id: []const u8) ?u32 {
        if (request_id.len == 0 or request_id.len > max_id_len) return null;
        for (self.slots) |maybe| {
            const row = maybe orelse continue;
            if (row.id_len == request_id.len and std.mem.eql(u8, row.id[0..row.id_len], request_id)) return row.win;
        }
        return null;
    }

    /// 结果已回传：移除登记（不存在时无操作）。
    pub fn remove(self: *RequestWindows, request_id: []const u8) void {
        if (request_id.len == 0 or request_id.len > max_id_len) return;
        for (&self.slots) |*maybe| {
            if (maybe.*) |row| {
                if (row.id_len == request_id.len and std.mem.eql(u8, row.id[0..row.id_len], request_id)) {
                    maybe.* = null;
                    return;
                }
            }
        }
    }

    pub fn reset(self: *RequestWindows) void {
        self.slots = @splat(null);
    }
};

const testing = std.testing;

test "v0.12.3: RequestWindows add / windowOf / overwrite / remove / reset" {
    var map: RequestWindows = .{};
    try testing.expect(map.add("req-1", 1));
    try testing.expect(map.add("req-2", 3));
    try testing.expectEqual(@as(?u32, 1), map.windowOf("req-1"));
    try testing.expectEqual(@as(?u32, 3), map.windowOf("req-2"));
    try testing.expectEqual(@as(?u32, null), map.windowOf("missing"));
    // 同 id 覆盖窗口
    try testing.expect(map.add("req-1", 4));
    try testing.expectEqual(@as(?u32, 4), map.windowOf("req-1"));
    map.remove("req-1");
    try testing.expectEqual(@as(?u32, null), map.windowOf("req-1"));
    try testing.expectEqual(@as(?u32, 3), map.windowOf("req-2"));
    // 移除后可复用槽位
    try testing.expect(map.add("req-3", 2));
    try testing.expectEqual(@as(?u32, 2), map.windowOf("req-3"));
    map.reset();
    try testing.expectEqual(@as(?u32, null), map.windowOf("req-2"));
}

test "v0.12.3: RequestWindows 边界（空 id / 超长 id / 满表）" {
    var map: RequestWindows = .{};
    try testing.expect(!map.add("", 1));
    var long_id: [max_id_len + 1]u8 = @splat('x');
    try testing.expect(!map.add(&long_id, 1));
    try testing.expectEqual(@as(?u32, null), map.windowOf(""));

    // 恰好 max_id_len 可登记
    const edge_id = long_id[0..max_id_len];
    try testing.expect(map.add(edge_id, 5));
    try testing.expectEqual(@as(?u32, 5), map.windowOf(edge_id));
    try testing.expect(!map.add(&long_id, 6));

    // 表满：多出的 id 不登记，已有项不受影响
    var full: RequestWindows = .{};
    var buf: [16]u8 = undefined;
    for (0..max_pending) |i| {
        const id = std.fmt.bufPrint(&buf, "r{d}", .{i}) catch unreachable;
        try testing.expect(full.add(id, @intCast((i % 4) + 1)));
    }
    try testing.expect(!full.add("overflow", 1));
    try testing.expectEqual(@as(?u32, null), full.windowOf("overflow"));
    try testing.expectEqual(@as(?u32, 1), full.windowOf("r0"));
}
