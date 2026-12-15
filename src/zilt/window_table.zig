//! v0.10.12：移动端窗口注册表（固定 8 槽，ID 复用策略）。
//!
//! iOS 的 `wins` / `scenes` 与 Android 的 `wins` / `handles` 都是固定容量 8。
//! 此前的行为是：表满时 `registerWindow` 静默丢弃，`window.create` 仍返回新 id
//! （iOS 还继续发起 scene 激活）——UI 上"窗口开了"但实际无人跟踪。
//! 本模块把「容量 / 分配 / 释放 / 复用」抽成平台无关逻辑，后端只保存原生句柄：
//!
//! - 容量 `max_windows = 8`（槽位下标 = id - 1，id 范围 1..=8）；
//! - `allocate` 从 1 起取**最小空闲 id**；表满返回 `error.WindowLimitReached`
//!   （由 `window.create` 显式 reject 给前端，而不是 `{id:null}` / 静默）；
//! - `release` 释放窗口（关闭 / scene 断开 / Activity 销毁）后，id 立即可被
//!   下一次 `allocate` 复用（最先释放的最先复用到——确定性、可断言）；
//! - `register` 对已有槽位更新尺寸（旋转 / bounds 回调），不重置可见性状态。
const std = @import("std");

pub const max_windows: usize = 8;

pub const Error = error{
    /// 8 个窗口槽位已占满：`window.create` 返回显式错误（不是 `{id:null}`）。
    WindowLimitReached,
    /// 窗口 id 超出合法范围（1..=8）。
    InvalidWindowId,
};

pub const WindowInfo = struct {
    id: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    visible: bool = true,
    focused: bool = true,
};

pub const Registry = struct {
    /// 下标 = id - 1；null = 槽位空闲（id 可复用）。
    slots: [max_windows]?WindowInfo = @splat(null),

    /// 分配最小空闲 id 并占槽（默认尺寸 0，随后 `register` 填入真实尺寸）。
    pub fn allocate(self: *Registry) Error!u32 {
        for (&self.slots, 0..) |*slot, i| {
            if (slot.* == null) {
                const id: u32 = @intCast(i + 1);
                slot.* = .{ .id = id };
                return id;
            }
        }
        return error.WindowLimitReached;
    }

    /// 登记/更新窗口尺寸。已有 id 只更新宽高（保留 visible/focused）；
    /// 新 id 必须落在 1..=8（其槽位若为空即占用该槽）。
    pub fn register(self: *Registry, id: u32, width: u32, height: u32) Error!void {
        if (id == 0 or id > max_windows) return error.InvalidWindowId;
        if (self.slots[id - 1]) |*row| {
            row.width = width;
            row.height = height;
            return;
        }
        self.slots[id - 1] = .{ .id = id, .width = width, .height = height };
    }

    /// 释放窗口槽位；之后该 id 可被 `allocate` 复用。
    pub fn release(self: *Registry, id: u32) void {
        if (id == 0 or id > max_windows) return;
        self.slots[id - 1] = null;
    }

    pub fn get(self: *Registry, id: u32) ?*WindowInfo {
        if (id == 0 or id > max_windows) return null;
        if (self.slots[id - 1]) |*row| return row;
        return null;
    }

    pub fn getConst(self: *const Registry, id: u32) ?*const WindowInfo {
        if (id == 0 or id > max_windows) return null;
        if (self.slots[id - 1]) |*row| return row;
        return null;
    }

    pub fn isAllocated(self: *const Registry, id: u32) bool {
        return self.getConst(id) != null;
    }

    pub fn setState(self: *Registry, id: u32, visible: bool, focused: bool) bool {
        const row = self.get(id) orelse return false;
        row.visible = visible;
        row.focused = focused;
        return true;
    }

    pub fn count(self: *const Registry) usize {
        var n: usize = 0;
        for (self.slots) |maybe| {
            if (maybe != null) n += 1;
        }
        return n;
    }
};

const testing = std.testing;

test "v0.10.12: 窗口表容量 8，表满 create 返回显式 WindowLimitReached" {
    var reg: Registry = .{};
    for (1..max_windows + 1) |expected| {
        const id = try reg.allocate();
        try testing.expectEqual(@as(u32, @intCast(expected)), id);
        try reg.register(id, 100, 80);
    }
    try testing.expectEqual(@as(usize, 8), reg.count());
    try testing.expectError(error.WindowLimitReached, reg.allocate());
    // 表满后原窗口仍可查询/更新
    try testing.expect(reg.isAllocated(8));
    try testing.expectEqual(@as(u32, 8), reg.getConst(8).?.id);
}

test "v0.10.12: 关闭释放后 id 按最小空闲复用（含表满时）" {
    var reg: Registry = .{};
    var ids: [max_windows]u32 = undefined;
    for (&ids) |*slot| slot.* = try reg.allocate();
    try testing.expectError(error.WindowLimitReached, reg.allocate());

    // 释放中间两个槽：复用顺序是最小空闲（3 → 5）
    reg.release(3);
    reg.release(5);
    try testing.expectEqual(@as(usize, 6), reg.count());
    try testing.expectEqual(@as(u32, 3), try reg.allocate());
    try testing.expectEqual(@as(u32, 5), try reg.allocate());
    try testing.expectError(error.WindowLimitReached, reg.allocate());

    // 再次释放并复用最先释放的 id；释放不存在的 id 是 no-op
    reg.release(4);
    reg.release(4);
    try testing.expectEqual(@as(u32, 4), try reg.allocate());
    try testing.expectEqual(@as(usize, 8), reg.count());
}

test "v0.10.12: register 更新尺寸保留状态，非法 id 显式报错" {
    var reg: Registry = .{};
    const id = try reg.allocate();
    try testing.expectEqual(@as(u32, 1), id);
    try testing.expectError(error.InvalidWindowId, reg.register(0, 10, 10));
    try testing.expectError(error.InvalidWindowId, reg.register(max_windows + 1, 10, 10));
    try testing.expectError(error.InvalidWindowId, reg.register(9, 10, 10));

    try reg.register(id, 320, 240);
    try testing.expectEqual(@as(u32, 320), reg.getConst(id).?.width);
    try testing.expectEqual(@as(u32, 240), reg.getConst(id).?.height);
    try testing.expect(reg.setState(id, false, false));
    try reg.register(id, 640, 480);
    try testing.expectEqual(@as(u32, 640), reg.getConst(id).?.width);
    // 更新尺寸不得把已隐藏/失焦的窗口重置回可见
    try testing.expect(!reg.getConst(id).?.visible);
    try testing.expect(!reg.getConst(id).?.focused);
    // 不存在的 id 的 setState 返回 false 而不是静默新建行
    try testing.expect(!reg.setState(7, true, true));
    try testing.expect(!reg.isAllocated(7));
}

test "v0.10.12: 释放后重新登记同一 id 恢复为默认可见" {
    var reg: Registry = .{};
    const id = try reg.allocate();
    try reg.register(id, 100, 100);
    _ = reg.setState(id, false, false);
    reg.release(id);
    try reg.register(id, 500, 400);
    const row = reg.getConst(id).?;
    try testing.expectEqual(@as(u32, 500), row.width);
    try testing.expectEqual(@as(u32, 400), row.height);
    try testing.expect(row.visible);
    try testing.expect(row.focused);
}
