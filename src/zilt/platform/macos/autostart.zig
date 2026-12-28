//! macOS 开机自启（LaunchAgent，v1.0.1-d）。
//!
//! 与 Linux 的 `~/.config/autostart/<app_id>.desktop` / Windows Run 键语义对齐：
//! 每个 app_id 一个 `~/Library/LaunchAgents/<app_id>.plist`，内容为 LaunchAgent
//! plist（RunAtLoad=true，ProgramArguments=[exe, args...]）。写入/删除由后端完成，
//! 本模块只承载纯逻辑（路径、plist 渲染、解析），便于交叉编译检查。
const std = @import("std");

pub const State = struct {
    enabled: bool = false,
    command: ?[]const u8 = null,
};

/// 清理 app_id 作文件名：仅保留 [A-Za-z0-9._-]，其余替换为 '_'。
pub fn sanitizeLabel(alloc: std.mem.Allocator, app_id: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    for (app_id) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '.' or c == '-' or c == '_') {
            try out.append(alloc, c);
        } else {
            try out.append(alloc, '_');
        }
    }
    if (out.items.len == 0) try out.appendSlice(alloc, "app");
    return out.toOwnedSlice(alloc);
}

pub fn label(alloc: std.mem.Allocator, app_id: []const u8) ![]u8 {
    return sanitizeLabel(alloc, app_id);
}

/// `~/Library/LaunchAgents/<app_id>.plist`（HOME 缺失返回 error.HomeUnavailable）。
pub fn plistPath(alloc: std.mem.Allocator, app_id: []const u8) ![]u8 {
    const home_z = std.c.getenv("HOME") orelse return error.HomeUnavailable;
    const home = std.mem.span(home_z);
    if (home.len == 0) return error.HomeUnavailable;
    const name = try sanitizeLabel(alloc, app_id);
    defer alloc.free(name);
    return std.fmt.allocPrint(alloc, "{s}/Library/LaunchAgents/{s}.plist", .{ home, name });
}

fn appendXmlEscaped(alloc: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), s: []const u8) !void {
    for (s) |c| {
        switch (c) {
            '&' => try out.appendSlice(alloc, "&amp;"),
            '<' => try out.appendSlice(alloc, "&lt;"),
            '>' => try out.appendSlice(alloc, "&gt;"),
            '"' => try out.appendSlice(alloc, "&quot;"),
            '\'' => try out.appendSlice(alloc, "&apos;"),
            else => try out.append(alloc, c),
        }
    }
}

/// 渲染 LaunchAgent plist；`args_raw` 按空白切分为独立 ProgramArguments 项。
pub fn renderPlist(alloc: std.mem.Allocator, app_id: []const u8, exe: []const u8, args_raw: ?[]const u8) ![]u8 {
    const lbl = try label(alloc, app_id);
    defer alloc.free(lbl);
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.appendSlice(alloc,
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        \\<plist version="1.0">
        \\<dict>
        \\  <key>Label</key>
        \\  <string>
    );
    try appendXmlEscaped(alloc, &out, lbl);
    try out.appendSlice(alloc, "</string>\n  <key>ProgramArguments</key>\n  <array>\n    <string>");
    try appendXmlEscaped(alloc, &out, exe);
    try out.appendSlice(alloc, "</string>\n");
    if (args_raw) |raw| {
        var it = std.mem.tokenizeAny(u8, raw, " \t\r\n");
        while (it.next()) |arg| {
            try out.appendSlice(alloc, "    <string>");
            try appendXmlEscaped(alloc, &out, arg);
            try out.appendSlice(alloc, "</string>\n");
        }
    }
    try out.appendSlice(alloc,
        \\  </array>
        \\  <key>RunAtLoad</key>
        \\  <true/>
        \\  <key>KeepAlive</key>
        \\  <false/>
        \\  <key>ProcessType</key>
        \\  <string>Interactive</string>
        \\</dict>
        \\</plist>
        \\
    );
    return out.toOwnedSlice(alloc);
}

fn findTagValue(text: []const u8, key: []const u8) ?[]const u8 {
    const needle = std.fmt.allocPrint(std.heap.page_allocator, "<key>{s}</key>", .{key}) catch return null;
    defer std.heap.page_allocator.free(needle);
    const at = std.mem.indexOf(u8, text, needle) orelse return null;
    const rest = text[at + needle.len ..];
    const lt = std.mem.indexOfScalar(u8, rest, '<') orelse return null;
    if (lt == 0xFFFFFFFF) return null;
    const tail = rest[lt..];
    if (std.mem.startsWith(u8, tail, "<true")) return "true";
    if (std.mem.startsWith(u8, tail, "<false")) return "false";
    if (std.mem.startsWith(u8, tail, "<string>")) {
        const start = lt + "<string>".len;
        const end = std.mem.indexOf(u8, rest[start..], "</string>") orelse return null;
        return rest[start .. start + end];
    }
    return null;
}

/// 从 plist 文本解析可执行文件（ProgramArguments 首项）。仅支持本模块渲染的格式。
pub fn parseExe(alloc: std.mem.Allocator, text: []const u8) !?[]u8 {
    const key = "<key>ProgramArguments</key>";
    const at = std.mem.indexOf(u8, text, key) orelse return null;
    const rest = text[at + key.len ..];
    const arr = std.mem.indexOf(u8, rest, "<array>") orelse return null;
    const body = rest[arr + "<array>".len ..];
    const s0 = std.mem.indexOf(u8, body, "<string>") orelse return null;
    const after = body[s0 + "<string>".len ..];
    const e0 = std.mem.indexOf(u8, after, "</string>") orelse return null;
    const raw = after[0..e0];
    return try unescapeXml(alloc, raw);
}

fn unescapeXml(alloc: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] != '&') {
            try out.append(alloc, raw[i]);
            i += 1;
            continue;
        }
        const rest = raw[i..];
        if (std.mem.startsWith(u8, rest, "&amp;")) {
            try out.append(alloc, '&');
            i += 5;
        } else if (std.mem.startsWith(u8, rest, "&lt;")) {
            try out.append(alloc, '<');
            i += 4;
        } else if (std.mem.startsWith(u8, rest, "&gt;")) {
            try out.append(alloc, '>');
            i += 4;
        } else if (std.mem.startsWith(u8, rest, "&quot;")) {
            try out.append(alloc, '"');
            i += 6;
        } else if (std.mem.startsWith(u8, rest, "&apos;")) {
            try out.append(alloc, '\'');
            i += 6;
        } else {
            try out.append(alloc, '&');
            i += 1;
        }
    }
    return out.toOwnedSlice(alloc);
}

/// 由 plist 文本 + 当前 exe 判定自启状态（RunAtLoad=true 且 ProgramArguments[0] 指向 exe）。
/// 返回的 command 借用 text（调用方按需复制）。
pub fn stateFromText(text: ?[]const u8, exe: []const u8) State {
    const body = text orelse return .{};
    const run_at_load = findTagValue(body, "RunAtLoad") orelse return .{};
    if (!std.mem.eql(u8, run_at_load, "true")) return .{};
    const key = "<key>ProgramArguments</key>";
    const at = std.mem.indexOf(u8, body, key) orelse return .{};
    const rest = body[at + key.len ..];
    const arr = std.mem.indexOf(u8, rest, "<array>") orelse return .{};
    const from = arr + "<array>".len;
    const s0 = std.mem.indexOf(u8, rest[from..], "<string>") orelse return .{};
    const start = from + s0 + "<string>".len;
    const e0 = std.mem.indexOf(u8, rest[start..], "</string>") orelse return .{};
    const exe_raw = rest[start .. start + e0];
    // 与当前 exe 比对（转义后文本：普通路径无 & < >，直接比较；含转义时宽松回退到文件名）
    const enabled = std.mem.eql(u8, exe_raw, exe) or blk: {
        const base_exe = std.fs.path.basename(exe);
        const base_reg = std.fs.path.basename(exe_raw);
        break :blk base_exe.len > 0 and std.ascii.eqlIgnoreCase(base_exe, base_reg);
    };
    return .{ .enabled = enabled, .command = exe_raw };
}

const testing = std.testing;

test "autostart(macos): renderPlist / parseExe / stateFromText 往返" {
    const a = testing.allocator;
    const exe = "/Applications/Zilt Demo.app/Contents/MacOS/zilt-app";
    const text = try renderPlist(a, "app.zilt.demo", exe, "--autostart --quiet");
    defer a.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "<key>RunAtLoad</key>\n  <true/>") != null);
    try testing.expect(std.mem.indexOf(u8, text, "<string>--autostart</string>") != null);
    try testing.expect(std.mem.indexOf(u8, text, "<string>--quiet</string>") != null);
    const parsed = (try parseExe(a, text)).?;
    defer a.free(parsed);
    try testing.expectEqualStrings(exe, parsed);

    const st = stateFromText(text, exe);
    try testing.expect(st.enabled);
    const st_other = stateFromText(text, "/Applications/Other.app/Contents/MacOS/other");
    try testing.expect(!st_other.enabled);
    try testing.expect(!stateFromText(null, exe).enabled);
    // RunAtLoad=false 的 plist 不算启用
    const off_text = try std.mem.replaceOwned(u8, a, text, "<key>RunAtLoad</key>\n  <true/>", "<key>RunAtLoad</key>\n  <false/>");
    defer a.free(off_text);
    try testing.expect(!stateFromText(off_text, exe).enabled);
}

test "autostart(macos): 非法 app_id 清理 + XML 转义" {
    const a = testing.allocator;
    const s = try sanitizeLabel(a, "app/zilt demo");
    defer a.free(s);
    try testing.expectEqualStrings("app_zilt_demo", s);
    const lbl = try label(a, "app.zilt");
    defer a.free(lbl);
    try testing.expectEqualStrings("app.zilt", lbl);
    const text = try renderPlist(a, "app.z", "/tmp/a&b<z>", null);
    defer a.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "/tmp/a&amp;b&lt;z&gt;") != null);
    const parsed = (try parseExe(a, text)).?;
    defer a.free(parsed);
    try testing.expectEqualStrings("/tmp/a&b<z>", parsed);
}
