//! v1.0.1-d：窗口几何纯逻辑（prevent_overflow 夹取 + 边拖拽缩放）。
//! 坐标统一为 **AppKit 屏幕坐标**（原点左下、+y 向上）；调用方负责与自身坐标系换算。
const std = @import("std");

pub const Rect = struct {
    x: f64,
    y: f64,
    w: f64,
    h: f64,
};

/// 将窗口矩形夹取到可见工作区（`prevent_overflow`）：
/// 尺寸超过工作区时收缩到工作区大小；平移使矩形完全落在工作区内。
pub fn clampToVisible(rect: Rect, visible: Rect) Rect {
    var r = rect;
    if (r.w > visible.w) r.w = visible.w;
    if (r.h > visible.h) r.h = visible.h;
    if (r.x < visible.x) r.x = visible.x;
    if (r.y < visible.y) r.y = visible.y;
    if (r.x + r.w > visible.x + visible.w) r.x = visible.x + visible.w - r.w;
    if (r.y + r.h > visible.y + visible.h) r.y = visible.y + visible.h - r.h;
    return r;
}

/// 从 `edge`（`n`/`s`/`e`/`w` 组合，如 `se`）拖拽缩放：`dx`/`dy` 为相对起点的
/// 屏幕坐标位移（+x 向右、+y 向上）。最小尺寸 `min_w`/`min_h` 保护。
/// 无有效边标识时返回原矩形。
pub fn resizeByEdge(rect: Rect, edge: []const u8, dx: f64, dy: f64, min_w: f64, min_h: f64) Rect {
    var r = rect;
    const east = std.mem.indexOfScalar(u8, edge, 'e') != null;
    const west = std.mem.indexOfScalar(u8, edge, 'w') != null;
    const north = std.mem.indexOfScalar(u8, edge, 'n') != null;
    const south = std.mem.indexOfScalar(u8, edge, 's') != null;
    if (!east and !west and !north and !south) return rect;
    if (east) {
        r.w = @max(min_w, rect.w + dx);
    } else if (west) {
        const new_w = @max(min_w, rect.w - dx);
        r.x = rect.x + (rect.w - new_w);
        r.w = new_w;
    }
    if (north) {
        r.h = @max(min_h, rect.h + dy);
    } else if (south) {
        const new_h = @max(min_h, rect.h - dy);
        r.y = rect.y + (rect.h - new_h);
        r.h = new_h;
    }
    return r;
}

const testing = std.testing;

test "window_geometry: clampToVisible 基本夹取与超大窗口收缩" {
    const visible = Rect{ .x = 0, .y = 25, .w = 1440, .h = 875 };
    // 完全在可见区 → 不变
    const inside = Rect{ .x = 100, .y = 100, .w = 800, .h = 600 };
    const c1 = clampToVisible(inside, visible);
    try testing.expectEqual(inside, c1);
    // 右下溢出 → 拉回
    const bottom = Rect{ .x = 1000, .y = 400, .w = 800, .h = 600 };
    const c2 = clampToVisible(bottom, visible);
    try testing.expect(c2.x + c2.w <= visible.x + visible.w + 0.001);
    try testing.expect(c2.y + c2.h <= visible.y + visible.h + 0.001);
    try testing.expect(c2.x >= visible.x and c2.y >= visible.y);
    // 左上溢出 → 拉回
    const top = Rect{ .x = -200, .y = -300, .w = 500, .h = 300 };
    const c3 = clampToVisible(top, visible);
    try testing.expect(c3.x == 0 and c3.y == 25);
    // 超出工作区尺寸 → 收缩到工作区大小
    const huge = Rect{ .x = 50, .y = 50, .w = 3000, .h = 2000 };
    const c4 = clampToVisible(huge, visible);
    try testing.expect(c4.w == 1440 and c4.h == 875);
    try testing.expect(c4.x == 0 and c4.y == 25);
}

test "window_geometry: resizeByEdge 四边/角与最小尺寸" {
    const r = Rect{ .x = 100, .y = 200, .w = 800, .h = 600 };
    // e: 右缘 +dx
    const e = resizeByEdge(r, "e", 50, 0, 100, 100);
    try testing.expectEqual(@as(f64, 850), e.w);
    try testing.expectEqual(@as(f64, 100), e.x);
    // w: 左缘 -dx，x 同步右移保持右边界
    const w = resizeByEdge(r, "w", -40, 0, 100, 100);
    try testing.expectEqual(@as(f64, 840), w.w);
    try testing.expectEqual(@as(f64, 60), w.x);
    try testing.expectEqual(@as(f64, 900), w.x + w.w);
    // n: 上缘 +dy（y 不动，高度增加）
    const n = resizeByEdge(r, "n", 0, 30, 100, 100);
    try testing.expectEqual(@as(f64, 630), n.h);
    try testing.expectEqual(@as(f64, 200), n.y);
    // s: 下缘 -dy，y 下移、高度增加
    const s = resizeByEdge(r, "s", 0, -20, 100, 100);
    try testing.expectEqual(@as(f64, 620), s.h);
    try testing.expectEqual(@as(f64, 180), s.y);
    try testing.expectEqual(@as(f64, 800), s.y + s.h);
    // se: 同时右+下
    const se = resizeByEdge(r, "se", 20, -10, 100, 100);
    try testing.expectEqual(@as(f64, 820), se.w);
    try testing.expectEqual(@as(f64, 610), se.h);
    try testing.expectEqual(@as(f64, 190), se.y);
    // 最小尺寸保护
    const tiny = resizeByEdge(r, "se", -5000, 5000, 120, 80);
    try testing.expectEqual(@as(f64, 120), tiny.w);
    try testing.expectEqual(@as(f64, 80), tiny.h);
    // 无效边 → 原样
    const noop = resizeByEdge(r, "x", 10, 10, 100, 100);
    try testing.expectEqual(r, noop);
}
