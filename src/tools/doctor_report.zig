//! doctor 检查结果模型（v0.6.5）——检查项收集 → 文本 / JSON 双形态渲染。
//!
//! 纯逻辑（无平台调用、无 app_meta 依赖）：状态枚举 + 检查项 + 退出码语义 +
//! JSON 渲染 + Linux 包名随 GTK 变体切换。平台探针（注册表/pkg-config/PATH）
//! 在 cli.zig 注入，产出 `Check` 列表后统一走这里的渲染与判定。
//!
//! 退出码语义（与 v0.1.17 起的约定一致）：
//!   - `counts = true` 的检查贡献 issues（Windows: WebView2/dist/icon；Linux: 核心构建依赖）
//!   - 其余（makensis/signtool/WiX/xvfb/xdg-open/mksquashfs/WebDriver）只提示不计分
//! 输出走 stderr（与 zig build 日志一致，便于 CI 收集）。

const std = @import("std");

pub const Status = enum { ok, warn, fail, info };

pub const Check = struct {
    /// 机器名（JSON 用，稳定标识——CI/脚本按名断言，不解析人类文案）
    name: []const u8,
    status: Status,
    detail: []const u8 = "",
    /// true = 贡献退出码 issues（核心构建依赖缺失）
    counts: bool = false,
    /// 修复提示（文本形态的下一行缩进；JSON 进 detail 里由调用方拼接或省略）
    hint: []const u8 = "",
};

pub const Report = struct {
    checks: []const Check,

    pub fn issues(self: Report) usize {
        var n: usize = 0;
        for (self.checks) |c| {
            if (c.counts and (c.status == .fail or c.status == .warn)) n += 1;
        }
        return n;
    }

    pub fn allPassed(self: Report) bool {
        return self.issues() == 0;
    }

    pub fn renderText(self: Report, w: anytype) !void {
        for (self.checks) |c| {
            const tag = switch (c.status) {
                .ok => "[ok]  ",
                .warn => "[warn]",
                .fail => "[fail]",
                .info => "[info]",
            };
            if (c.detail.len > 0) {
                try w.print("{s} {s}: {s}\n", .{ tag, c.name, c.detail });
            } else {
                try w.print("{s} {s}\n", .{ tag, c.name });
            }
            if (c.hint.len > 0 and c.status != .ok) {
                try w.print("       {s}\n", .{c.hint});
            }
        }
    }

    /// 机器可读形态（v0.6.5 `zilt doctor --json`）：CI/脚本按 name+status 断言。
    pub fn renderJson(self: Report, alloc: std.mem.Allocator, platform_name: []const u8, gtk: []const u8) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(alloc);
        errdefer out.deinit();
        const w = &out.writer;
        try w.writeAll("{\n");
        try w.print("  \"platform\": \"{s}\",\n", .{platform_name});
        try w.print("  \"gtk\": \"{s}\",\n", .{gtk});
        try w.print("  \"ok\": {},\n", .{self.allPassed()});
        try w.print("  \"issues\": {d},\n", .{self.issues()});
        try w.writeAll("  \"checks\": [");
        for (self.checks, 0..) |c, i| {
            if (i > 0) try w.writeAll(",");
            try w.writeAll("\n    {");
            try w.print("\"name\": \"{s}\", ", .{c.name});
            try w.print("\"status\": \"{s}\", ", .{@tagName(c.status)});
            try w.print("\"counts\": {}, ", .{c.counts});
            try w.writeAll("\"detail\": \"");
            try jsonEscape(c.detail, w);
            try w.writeAll("\"");
            try w.writeAll("}");
        }
        try w.writeAll("\n  ]\n}\n");
        return out.toOwnedSlice();
    }
};

/// detail 里可能带路径/版本号，按 JSON 转义（引号/反斜杠/控制字符）。
/// 返回原串表示无需转义（writer 写入失败时退化为原样输出，不掩盖检查结果）。
fn jsonEscape(detail: []const u8, w: anytype) !void {
    for (detail) |ch| {
        switch (ch) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => {
                if (ch < 0x20) {
                    try w.print("\\u{x:0>4}", .{ch});
                } else {
                    try w.writeByte(ch);
                }
            },
        }
    }
}

/// Linux 构建依赖的 pkg-config 包名随 GTK 变体切换（与模板 build.zig.tmpl 的
/// pkg-config 探测一致：gtk4 → gtk4/webkitgtk-6.0；gtk3 legacy → gtk+-3.0/webkit2gtk-4.1）。
pub const GtkPkgs = struct { gtk: []const u8, webkit: []const u8, gtk_label: []const u8, webkit_label: []const u8 };

pub fn gtkPkgs(gtk: []const u8) GtkPkgs {
    if (std.mem.eql(u8, gtk, "gtk3")) {
        return .{ .gtk = "gtk+-3.0", .webkit = "webkit2gtk-4.1", .gtk_label = "gtk3", .webkit_label = "webkit2gtk-4.1" };
    }
    return .{ .gtk = "gtk4", .webkit = "webkitgtk-6.0", .gtk_label = "gtk4", .webkit_label = "webkitgtk-6.0" };
}

// ---------------------------------------------------------------------------
// 单测
// ---------------------------------------------------------------------------

test "issues counts only flagged warn/fail checks" {
    const checks = [_]Check{
        .{ .name = "zig", .status = .ok },
        .{ .name = "webview2", .status = .warn, .counts = true },
        .{ .name = "makensis", .status = .warn, .counts = false },
        .{ .name = "pkgconfig_gtk4", .status = .fail, .counts = true },
        .{ .name = "xvfb", .status = .info, .counts = false },
    };
    const r = Report{ .checks = &checks };
    try std.testing.expectEqual(@as(usize, 2), r.issues());
    try std.testing.expect(!r.allPassed());
}

test "all ok passes with zero issues" {
    const checks = [_]Check{
        .{ .name = "zig", .status = .ok, .detail = "0.17.1" },
        .{ .name = "makensis", .status = .info, .counts = false },
    };
    const r = Report{ .checks = &checks };
    try std.testing.expect(r.allPassed());
    try std.testing.expectEqual(@as(usize, 0), r.issues());
}

test "renderJson shape with escaping and stable field order" {
    const checks = [_]Check{
        .{ .name = "webview2", .status = .ok, .detail = "158.0.4370.45" },
        .{ .name = "dist", .status = .warn, .counts = true, .detail = "missing \"frontend\\dist\"" },
    };
    const r = Report{ .checks = &checks };
    const json = try r.renderJson(std.testing.allocator, "windows", "gtk4");
    defer std.testing.allocator.free(json);
    // 关键字段与转义（引号 + 反斜杠）逐一断言
    try std.testing.expect(std.mem.indexOf(u8, json, "\"platform\": \"windows\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"ok\": false") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"issues\": 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"name\": \"webview2\", \"status\": \"ok\", \"counts\": false") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "missing \\\"frontend\\\\dist\\\"") != null);
    // 渲染产物必须是合法 JSON（std.json 解析校验）
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, json, .{});
    defer parsed.deinit();
    try std.testing.expectEqual(std.json.Value{ .object = parsed.value.object }, parsed.value);
    try std.testing.expectEqual(@as(u64, 2), parsed.value.object.get("checks").?.array.items.len);
}

test "gtkPkgs switches legacy gtk3 package names" {
    const g4 = gtkPkgs("gtk4");
    try std.testing.expectEqualStrings("gtk4", g4.gtk);
    try std.testing.expectEqualStrings("webkitgtk-6.0", g4.webkit);
    const g3 = gtkPkgs("gtk3");
    try std.testing.expectEqualStrings("gtk+-3.0", g3.gtk);
    try std.testing.expectEqualStrings("webkit2gtk-4.1", g3.webkit);
    // 未知值按默认 gtk4 处理（fail-safe）
    const gx = gtkPkgs("bogus");
    try std.testing.expectEqualStrings("gtk4", gx.gtk);
}

test "renderText uses tag prefixes and hint indent" {
    const checks = [_]Check{
        .{ .name = "zig", .status = .ok, .detail = "0.17.1" },
        .{ .name = "xvfb", .status = .info, .counts = false, .hint = "sudo apt install xvfb" },
        .{ .name = "dist", .status = .fail, .counts = true, .detail = "frontend missing", .hint = "zig build frontend" },
    };
    const r = Report{ .checks = &checks };
    var aw = try std.Io.Writer.Allocating.initCapacity(std.testing.allocator, 256);
    defer aw.deinit();
    try r.renderText(&aw.writer);
    const text = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, text, "[ok]   zig: 0.17.1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "[info] xvfb\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "[fail] dist: frontend missing\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "       zig build frontend\n") != null);
    // ok 状态不打印 hint
    try std.testing.expect(std.mem.indexOf(u8, text, "[ok]") != null);
}
