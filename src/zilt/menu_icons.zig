//! v0.13.4：Tauri 2.13 原生 / 模板图标集对齐（菜单与托盘项）。
//! `zilt:<name>` 经模板图标表解析为平台原生图标标识；仅 Windows 实装真实加载，
//! macOS / Linux 仅编译对齐与元数据保留（真机验证暂缓）。
const std = @import("std");

pub const TemplateIcon = enum {
    app,
    file,
    folder,
    info,
    warning,
    err,
    help,
    shield,

    pub fn name(self: TemplateIcon) []const u8 {
        return switch (self) {
            .app => "app",
            .file => "file",
            .folder => "folder",
            .info => "info",
            .warning => "warning",
            .err => "error",
            .help => "help",
            .shield => "shield",
        };
    }
};

pub const NativeIcon = struct {
    /// Windows 标准 IDI_* 资源号（LoadIconW(null, MAKEINTRESOURCE(id))）
    win_resource_id: u16,
    /// macOS NSImageName（模板图标，真机验证暂缓）
    macos_name: []const u8,
    /// Linux GTK 命名图标（真机验证暂缓）
    linux_name: []const u8,
};

pub const TEMPLATES = [_]struct { name: []const u8, icon: TemplateIcon, native: NativeIcon }{
    .{ .name = "app", .icon = .app, .native = .{ .win_resource_id = 32512, .macos_name = "NSApplicationIcon", .linux_name = "application-x-executable" } },
    .{ .name = "error", .icon = .err, .native = .{ .win_resource_id = 32513, .macos_name = "NSStopProgressTemplate", .linux_name = "dialog-error" } },
    .{ .name = "file", .icon = .file, .native = .{ .win_resource_id = 32512, .macos_name = "NSDocumentTemplate", .linux_name = "text-x-generic" } },
    .{ .name = "folder", .icon = .folder, .native = .{ .win_resource_id = 32512, .macos_name = "NSFolder", .linux_name = "folder" } },
    .{ .name = "help", .icon = .help, .native = .{ .win_resource_id = 32514, .macos_name = "NSHelpTemplate", .linux_name = "help-browser" } },
    .{ .name = "info", .icon = .info, .native = .{ .win_resource_id = 32516, .macos_name = "NSInfo", .linux_name = "dialog-information" } },
    .{ .name = "shield", .icon = .shield, .native = .{ .win_resource_id = 32518, .macos_name = "NSShieldTemplate", .linux_name = "security-high" } },
    .{ .name = "warning", .icon = .warning, .native = .{ .win_resource_id = 32515, .macos_name = "NSCaution", .linux_name = "dialog-warning" } },
};

pub fn fromPath(path: []const u8) ?TemplateIcon {
    if (!std.mem.startsWith(u8, path, "zilt:")) return null;
    const name = path["zilt:".len..];
    if (std.mem.indexOfScalar(u8, name, '/') != null or std.mem.indexOfScalar(u8, name, '\\') != null) return null;
    for (TEMPLATES) |entry| {
        if (std.mem.eql(u8, entry.name, name)) return entry.icon;
    }
    return null;
}

pub fn native(icon: TemplateIcon) NativeIcon {
    for (TEMPLATES) |entry| {
        if (entry.icon == icon) return entry.native;
    }
    unreachable;
}

pub fn validName(name: []const u8) bool {
    for (TEMPLATES) |entry| {
        if (std.mem.eql(u8, entry.name, name)) return true;
    }
    return false;
}

test "menu_icons: 模板图标名与跨平台映射完整且确定" {
    const alloc = std.testing.allocator;
    try std.testing.expectEqual(@as(usize, 8), TEMPLATES.len);
    for (TEMPLATES) |entry| {
        try std.testing.expectEqualStrings(entry.name, entry.icon.name());
        try std.testing.expect(validName(entry.name));
        const path = try std.fmt.allocPrint(alloc, "zilt:{s}", .{entry.name});
        defer alloc.free(path);
        try std.testing.expect(fromPath(path) == entry.icon);
        const n = native(entry.icon);
        try std.testing.expect(n.win_resource_id >= 32512);
        try std.testing.expect(n.macos_name.len > 0 and n.linux_name.len > 0);
    }
    try std.testing.expect(fromPath("zilt:../escape") == null);
    try std.testing.expect(fromPath("zilt:unknown") == null);
    try std.testing.expect(fromPath("icons/folder.ico") == null);
    try std.testing.expect(!validName("unknown"));
}
