//! Framework built-in commands (v0.1.9–v0.1.12).
//!
//! `window.zilt.*` talks to these methods instead of application commands. All
//! work goes through `ipc.Context` function pointers, so this module has no
//! platform/backend dependency and can be unit tested with mock callbacks.
//! Returned JSON is owned by `ctx.allocator` (the per-message arena).
const std = @import("std");
const ipc = @import("ipc.zig");
const webview = @import("webview.zig");
const clipboard = @import("clipboard.zig");
const notification = @import("notification.zig");
const system_api = @import("system_api.zig");
const taskbar = @import("taskbar.zig");
const theme = @import("theme.zig");
const shared_sql = @import("sql.zig");
const log = @import("log.zig");

const Allocator = std.mem.Allocator;

pub const ActionArg = struct {
    title: []const u8,
    arguments: []const u8 = "",
    launch: ?[]const u8 = null,
    input_id: ?[]const u8 = null,
};

pub const InputArg = struct {
    id: []const u8,
    placeholder: []const u8 = "",
    title: []const u8 = "",
};

/// One flat argument shape shared by all built-in methods; unknown keys are
/// ignored so the JS runtime may add fields without breaking the backend.
pub const Args = struct {
    action: []const u8 = "",
    id: ?i64 = null,
    window_id: ?u32 = null,
    label: ?[]const u8 = null,
    title: ?[]const u8 = null,
    body: ?[]const u8 = null,
    url: ?[]const u8 = null,
    script: ?[]const u8 = null,
    format: ?[]const u8 = null,
    kind: ?[]const u8 = null,
    text: ?[]const u8 = null,
    /// v0.10.7：生物识别提示理由（mobile.biometric.authenticate(reason)）
    reason: ?[]const u8 = null,
    /// v0.10.7：原生插件（nativePlugins.invoke；plugin 复用上面的字段）
    command: ?[]const u8 = null,
    /// 插件参数的 JSON 文本（由 JS JSON.stringify 生成）
    payload: ?[]const u8 = null,
    html: ?[]const u8 = null,
    files: ?[]const []const u8 = null,
    enabled: ?bool = null,
    width: ?u32 = null,
    height: ?u32 = null,
    x: ?i32 = null,
    y: ?i32 = null,
    parent: ?u32 = null,
    modal: ?bool = null,
    child: ?bool = null,
    /// v0.2.1：窗口状态持久化键（window.create({stateKey}) → __zilt.window）
    state_key: ?[]const u8 = null,
    /// v0.2.6：per-window 关闭请求事件（window.create({closeRequested})）
    close_requested_event: ?bool = null,
    /// v0.3.0：窗口创建选项（对齐 ipc.WindowOptions；两平台同接）
    transparent: ?bool = null,
    background_color: ?u32 = null,
    titlebar_overlay: ?bool = null,
    decorations: ?bool = null,
    zoom: ?f64 = null,
    download_id: ?u64 = null,
    /// v0.1.24：窗口/WebView 的 User-Agent
    user_agent: ?[]const u8 = null,
    /// v0.3.2：无痕窗口（window.create({incognito}) / webviews.create({incognito})）
    incognito: ?bool = null,
    /// v0.3.12 A11：组合模式（CompositionController + DComp）
    composition: ?bool = null,
    /// v0.3.14：创建即最大化（window.create({maximized})）
    maximized: ?bool = null,
    /// v0.3.14：setScreen 目标显示器索引（window.setScreen(index)）
    screen: ?u32 = null,
    /// v0.3.16 G18：任务栏徽标配色（0xRRGGBB；bg=底色 fg=文字色）
    bg_color: ?u32 = null,
    fg_color: ?u32 = null,
    // ---- v0.4.0：H7 拖放开关 / H8 禁用 JS / H10 数值徽标 ----
    drag_drop: ?bool = null,
    javascript: ?bool = null,
    badge_count: ?i64 = null,
    // ---- v0.4.1：H4 channel 背压窗口 / H14 断点续传 ----
    max_in_flight: ?u32 = null,
    fail_after: ?u32 = null,
    // ---- v0.4.2：H15 计划通知 / H17 拖出 opt-in ----
    delay_ms: ?u32 = null,
    drag_source: ?bool = null,
    /// v0.3.4：updater.skipVersion 的版本串
    version_str: ?[]const u8 = null,
    /// v0.3.6：SharedBuffer 二进制 IPC（__zilt.binary.request 的载荷字节数）
    size: ?u32 = null,
    // ---- v0.3.3：窗口体验包 II ----
    mask: ?[]const u8 = null,
    hide_on_focus_lost: ?bool = null,
    hide_on_escape: ?bool = null,
    prevent_overflow: ?bool = null,
    titlebar_double_click: ?bool = null,
    move_debounce_ms: ?u32 = null,
    key_bindings: ?[]const @import("config.zig").Config.Hotkey = null,
    closable: ?bool = null,
    minimizable: ?bool = null,
    maximizable: ?bool = null,
    tag: ?[]const u8 = null,
    group: ?[]const u8 = null,
    progress: ?f64 = null,
    progress_status: ?[]const u8 = null,
    actions: ?[]const ActionArg = null,
    input: ?InputArg = null,

    // ---- v0.1.13 / v0.1.14（系统能力统一通道）----
    path: ?[]const u8 = null,
    accel: ?[]const u8 = null,
    checked: ?bool = null,
    menu_parent: ?[]const u8 = null,
    index: ?i32 = null,
    tooltip: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    /// v0.13.4：模板图标标记（Tauri 2.13 native/template icon 对齐）
    template_icon: ?bool = null,
    click_left: ?[]const u8 = null,
    click_middle: ?[]const u8 = null,
    click_double: ?[]const u8 = null,
    backdrop: ?[]const u8 = null,
    dark_titlebar: ?bool = null,
    /// v0.3.9 A12：效果参数（tint "AARRGGBB"/"RRGGBB"；cornerPreference 圆角偏好名）
    tint: ?[]const u8 = null,
    corner_preference: ?[]const u8 = null,
    exe_args: ?[]const u8 = null,
    count: ?u32 = null,
    // ---- v0.1.18：窗口精细控制 ----
    cursor: ?[]const u8 = null,
    visible: ?bool = null,
    grab: ?bool = null,
    ignore: ?bool = null,
    dark: ?bool = null,
    caption_color: ?u32 = null,
    text_color: ?u32 = null,
    border_color: ?u32 = null,
    min_width: ?u32 = null,
    min_height: ?u32 = null,
    max_width: ?u32 = null,
    max_height: ?u32 = null,
    monitor: ?u32 = null,
    role: ?[]const u8 = null,
    // ---- v0.1.21：ACL ----
    acl_kind: ?[]const u8 = null,
    recursive: ?bool = null,
    chunk_size: ?u32 = null,
    version: ?i32 = null,
    statements: ?[]const []const u8 = null,
    pattern: ?[]const u8 = null,
    // ---- v0.1.19：fs scope / 目标路径 ----
    scope: ?[]const u8 = null,
    to: ?[]const u8 = null,
    to_scope: ?[]const u8 = null,
    // ---- v0.1.20：网络 ----
    proxy: ?[]const u8 = null,
    insecure_tls: ?bool = null,
    follow_redirects: ?bool = null,
    stream: ?bool = null,
    parts: ?[]const system_api.MultiPart = null,
    key: ?[]const u8 = null,
    value: ?[]const u8 = null,
    data: ?[]const u8 = null,
    items: ?[]const []const u8 = null,
    level: ?[]const u8 = null,
    message: ?[]const u8 = null,
    /// 服务名（__zilt.services）/ 插件名（__zilt.plugins）
    name: ?[]const u8 = null,
    /// v0.8.1：运行时权限（__zilt.plugins permissions.*）；pattern 复用上方同名字段
    plugin: ?[]const u8 = null,
    allow: ?bool = null,
    remember: ?bool = null,
    /// HTTP 方法 / 头 / 超时（__zilt.http）；body 复用上面的同名字段
    method: ?[]const u8 = null,
    headers: ?[]const u8 = null,
    timeout_ms: ?u32 = null,
    /// WebSocket close code（__zilt.ws）；url 复用上面的同名字段
    code: ?u16 = null,
    /// 对话框（__zilt.dialog）；kind 复用上面的同名字段
    caption: ?[]const u8 = null,
    buttons: ?[]const u8 = null,
    default_name: ?[]const u8 = null,
    filters: ?[]const ipc.Filter = null,
    /// 子进程 argv（__zilt.process.spawn）
    argv: ?[]const []const u8 = null,
    /// SQL（__zilt.sql）
    db: ?[]const u8 = null,
    sql: ?[]const u8 = null,
    params: ?[]const shared_sql.SqlValue = null,
    /// v0.12.5：SQL 引擎（`sqlite` 默认 / `mysql` / `postgresql`（别名 `postgres`））
    engine: ?[]const u8 = null,
    /// 子 webview 数据分区名（__zilt.webviews.create）
    partition: ?[]const u8 = null,
    /// 子 webview eval 的请求 id（__zilt.webviews.eval，用于事件匹配）
    rid: ?i64 = null,
    /// v0.1.23：CDP 参数 JSON 文本（__zilt.webview action=cdp）
    params_json: ?[]const u8 = null,
    /// v0.10.3：移动端异步请求 id（`__zilt.mobile` action=pick；结果经
    /// `mobilePick` 事件以同一 id 回传，JS 侧 Promise 据此配对）。
    request_id: ?[]const u8 = null,
    /// v0.10.3：picker 是否多选
    multiple: ?bool = null,
    /// v0.10.3：picker 允许的 MIME/UTI 列表（空 = 平台默认）
    mime_types: ?[]const []const u8 = null,
    /// v0.10.9：picker 保存的建议文件名 / MIME（源文件复用既有 `path` 字段）
    suggested_name: ?[]const u8 = null,
    mime_type: ?[]const u8 = null,
    /// v0.10.9：生物识别是否允许回退到设备密码/图案
    allow_device_credential: ?bool = null,
    /// v0.11.1：推送前台展示策略（mobile.push.register({foreground})：banner | none）
    foreground: ?[]const u8 = null,
    /// v0.12.2：移动端异步消息对话框（__zilt.mobile action=dialog）
    ok_text: ?[]const u8 = null,
    cancel_text: ?[]const u8 = null,
    default_value: ?[]const u8 = null,
    placeholder: ?[]const u8 = null,
    required: ?bool = null,
    max_length: ?u32 = null,
    trim: ?bool = null,
    destructive: ?bool = null,
    /// v0.11.4：子 webview 浏览器加速键开关（webviews.create({browserAccelerators})）
    browser_accelerators: ?bool = null,
    /// v0.11.4：on_new_window hook 决策（newWindowDecision：deny/external/new_window|allow）
    decision: ?[]const u8 = null,
};

pub fn isBuiltin(method: []const u8) bool {
    return std.mem.startsWith(u8, method, "__zilt.");
}

/// null = not a built-in method (application command dispatch should run).
/// Otherwise owned JSON used as the invoke() resolve value.
pub fn dispatch(ctx: ipc.Context, method: []const u8, args_json: []const u8) !?[]u8 {
    if (!isBuiltin(method)) return null;
    const parsed = std.json.parseFromSlice(Args, ctx.allocator, args_json, .{ .ignore_unknown_fields = true }) catch return error.InvalidBuiltinArgs;
    defer parsed.deinit();
    const a = parsed.value;
    if (std.mem.eql(u8, method, "__zilt.window")) return try windowCmd(ctx, a);
    // v0.3.14 G5：应用级 quit/restart（Wails application.Quit / Tauri App::exit）
    if (std.mem.eql(u8, method, "__zilt.app")) return try appCmd(ctx, a);
    if (std.mem.eql(u8, method, "__zilt.eval")) return try evalCmd(ctx, a);
    if (std.mem.eql(u8, method, "__zilt.webview")) return try webviewCmd(ctx, a);
    if (std.mem.eql(u8, method, "__zilt.clipboard")) return try clipboardCmd(ctx, a);
    if (std.mem.eql(u8, method, "__zilt.notification")) return try notificationCmd(ctx, a);
    if (std.mem.eql(u8, method, "__zilt.drag")) return try dragCmd(ctx, a);
    // v0.9.3：移动端动作（share / haptic；桌面端 → MobileNotAvailable）
    if (std.mem.eql(u8, method, "__zilt.mobile")) return try mobileCmd(ctx, a);
    if (std.mem.eql(u8, method, "__zilt.nativePlugins")) return try nativePluginsCmd(ctx, a);
    if (std.mem.eql(u8, method, "__zilt.path")) return try pathCmd(ctx, a);
    // v0.3.6：SharedBuffer 二进制通道（Zig→JS；请求即分配发送，结果经
    // 'sharedbufferreceived' 事件回 JS）
    if (std.mem.eql(u8, method, "__zilt.binary")) return try binaryCmd(ctx, a);
    if (std.mem.eql(u8, method, "__zilt.log")) return try logCmd(ctx, a);
    if (std.mem.eql(u8, method, "__zilt.dialog")) return try dialogCmd(ctx, a);
    // v0.7.7：插件运行时（status/restart）——后端转发到 plugin_host
    if (std.mem.eql(u8, method, "__zilt.plugins")) return try pluginsCmd(ctx, a);
    // v0.11.5：运行时命令内省（window.zilt.commands.metadata()）
    if (std.mem.eql(u8, method, "__zilt.commands.metadata")) return try commandsMetadataCmd(ctx);
    if (isSystemMethod(method)) return try systemCmd(ctx, method, a);
    return error.UnknownBuiltin;
}

/// v0.7.7：`window.zilt.plugins.*`
///   status()        → [{name,state,pid,restarts,lastError,sandboxMode,inflight}]
///   restart(name)   → true/false（仅 disabled/stopped 状态可恢复）
fn pluginsCmd(ctx: ipc.Context, a: Args) ![]u8 {
    const f = ctx.plugins_key_fn orelse return error.PluginsNotAvailable;
    if (std.mem.eql(u8, a.action, "status")) return f(ctx.backend, ctx.allocator, "status", null);
    if (std.mem.eql(u8, a.action, "restart")) {
        const name = a.name orelse return error.MissingName;
        const args = try std.fmt.allocPrint(ctx.allocator, "{{\"name\":{f}}}", .{std.json.fmt(name, .{})});
        return f(ctx.backend, ctx.allocator, "restart", args);
    }
    if (std.mem.eql(u8, a.action, "settings")) {
        const name = a.name orelse return error.MissingName;
        const args = try std.fmt.allocPrint(ctx.allocator, "{{\"name\":{f}}}", .{std.json.fmt(name, .{})});
        defer ctx.allocator.free(args);
        return f(ctx.backend, ctx.allocator, "settings", args);
    }
    if (std.mem.eql(u8, a.action, "setSetting")) {
        const name = a.name orelse return error.MissingName;
        const key = a.key orelse return error.MissingKey;
        const value = a.value orelse return error.MissingValue;
        const args = try std.fmt.allocPrint(ctx.allocator, "{{\"name\":{f},\"key\":{f},\"value\":{f}}}", .{
            std.json.fmt(name, .{}), std.json.fmt(key, .{}), std.json.fmt(value, .{}),
        });
        defer ctx.allocator.free(args);
        return f(ctx.backend, ctx.allocator, "setSetting", args);
    }
    if (std.mem.eql(u8, a.action, "permissions.list")) {
        return f(ctx.backend, ctx.allocator, "permissions.list", null);
    }
    if (std.mem.eql(u8, a.action, "permissions.respond")) {
        const id = a.id orelse return error.MissingId;
        const args = try std.fmt.allocPrint(ctx.allocator, "{{\"id\":{d},\"allow\":{s},\"remember\":{s}}}", .{
            id, if (a.allow orelse false) "true" else "false", if (a.remember orelse false) "true" else "false",
        });
        return f(ctx.backend, ctx.allocator, "permissions.respond", args);
    }
    if (std.mem.eql(u8, a.action, "permissions.grant") or std.mem.eql(u8, a.action, "permissions.revoke")) {
        const plugin = a.plugin orelse return error.MissingName;
        const kind = a.kind orelse return error.MissingKind;
        const pattern = a.pattern orelse return error.MissingPattern;
        const args = try std.fmt.allocPrint(ctx.allocator, "{{\"plugin\":{f},\"kind\":{f},\"pattern\":{f}}}", .{
            std.json.fmt(plugin, .{}), std.json.fmt(kind, .{}), std.json.fmt(pattern, .{}),
        });
        return f(ctx.backend, ctx.allocator, a.action, args);
    }
    return error.UnknownPluginsAction;
}

/// v0.1.16：前端对话框（window.zilt.dialog）——复用 Context.dialog_fn，
/// 在 UI 线程模态执行（IPC 在消息循环里分发，与 Tauri 行为一致）。
/// ---------------------------------------------------------------------------
/// 扁平 JSON 参数 → 对话框请求。filters 用结构数组：[{name, pattern}]。
fn dialogCmd(ctx: ipc.Context, a: Args) ![]u8 {
    const eql = std.mem.eql;
    const dflt = ipc.Filter{ .name = "所有文件", .pattern = "*.*" };
    const file_opts = ipc.FileDialogOptions{
        .title = a.title orelse "",
        .filters = blk: {
            const raw = a.filters orelse break :blk &[_]ipc.Filter{dflt};
            if (raw.len == 0) break :blk &[_]ipc.Filter{dflt};
            break :blk raw;
        },
        .default_name = a.default_name orelse "",
    };
    const req: ipc.DialogRequest = blk: {
        if (eql(u8, a.action, "messageBox")) {
            const k = a.kind orelse "info";
            const kind: ipc.MsgKind = if (eql(u8, k, "warning")) .warning else if (eql(u8, k, "error")) .err else if (eql(u8, k, "question")) .err else .info;
            const buttons: ipc.MsgButtons = if (eql(u8, a.buttons orelse "ok", "ok_cancel")) .ok_cancel else if (eql(u8, a.buttons orelse "ok", "yes_no")) .yes_no else .ok;
            break :blk .{ .message_box = .{
                .text = a.text orelse a.message orelse "",
                .caption = a.caption orelse a.title orelse "提示",
                .kind = kind,
                .buttons = buttons,
            } };
        }
        if (eql(u8, a.action, "openFile")) break :blk .{ .open_file = file_opts };
        if (eql(u8, a.action, "saveFile")) break :blk .{ .save_file = file_opts };
        if (eql(u8, a.action, "pickFolder")) break :blk .{ .pick_folder = .{ .title = a.title orelse "选择文件夹" } };
        if (eql(u8, a.action, "pickFiles")) break :blk .{ .pick_files = file_opts };
        return error.UnknownDialogAction;
    };
    const resp = try (ctx.dialog_fn orelse return error.DialogNotAvailable)(ctx.backend, ctx.allocator, req);
    const alloc = ctx.allocator;
    return switch (resp) {
        .button => |b| switch (b) {
            .ok => alloc.dupe(u8, "\"ok\""),
            .cancel => alloc.dupe(u8, "\"cancel\""),
            .yes => alloc.dupe(u8, "\"yes\""),
            .no => alloc.dupe(u8, "\"no\""),
        },
        .path => |p| if (p) |path|
            std.json.Stringify.valueAlloc(alloc, path, .{})
        else
            alloc.dupe(u8, "null"),
        .paths => |ps| if (ps) |list|
            std.json.Stringify.valueAlloc(alloc, list, .{})
        else
            alloc.dupe(u8, "null"),
        else => error.DialogNotAvailable,
    };
}

/// v0.1.16：进程执行（window.zilt.process）。spawn 交给后端进程槽，
/// stdout/stderr/exit 走 processEvent 事件；kill/等待接口见 backend。
fn processCmd(ctx: ipc.Context, a: Args) ![]u8 {
    if (std.mem.eql(u8, a.action, "spawn")) {
        const argv = a.items orelse return error.MissingCommand;
        if (argv.len == 0) return error.MissingCommand;
        // 命令统一经 system_api 通道（backend 持有进程槽与事件线）
        const req = system_api.Request{ .process = .{ .spawn = .{
            .id = a.id orelse 0,
            .argv = argv,
            .cwd = a.path,
        } } };
        return try ctx.request_fn.?(ctx.backend, ctx.window_id, req);
    }
    if (std.mem.eql(u8, a.action, "kill")) {
        const req = system_api.Request{ .process = .{ .kill = .{
            .id = a.id orelse return error.MissingId,
            .exit_code = a.code orelse 1,
        } } };
        return try ctx.request_fn.?(ctx.backend, ctx.window_id, req);
    }
    if (std.mem.eql(u8, a.action, "list")) {
        const req = system_api.Request{ .process = .list };
        return try ctx.request_fn.?(ctx.backend, ctx.window_id, req);
    }
    return error.UnknownProcessAction;
}

fn ok(ctx: ipc.Context) ![]u8 {
    return ctx.allocator.dupe(u8, "null");
}

// ---------------------------------------------------------------------------
// v0.1.11: window.zilt.window
// ---------------------------------------------------------------------------

pub fn windowCmdFromArgs(a: Args, current_window: u32) !ipc.WindowCmd {
    const eql = std.mem.eql;
    if (eql(u8, a.action, "close")) return .close;
    if (eql(u8, a.action, "show")) return .show;
    if (eql(u8, a.action, "hide")) return .hide;
    if (eql(u8, a.action, "minimize")) return .minimize;
    if (eql(u8, a.action, "maximize")) return .maximize;
    if (eql(u8, a.action, "restore")) return .restore;
    if (eql(u8, a.action, "focus")) return .focus;
    if (eql(u8, a.action, "startDragging")) return .start_dragging;
    if (eql(u8, a.action, "fullscreen")) return .{ .fullscreen = a.enabled orelse true };
    if (eql(u8, a.action, "alwaysOnTop")) return .{ .always_on_top = a.enabled orelse true };
    if (eql(u8, a.action, "skipTaskbar")) return .{ .skip_taskbar = a.enabled orelse true };
    if (eql(u8, a.action, "setTitle")) return .{ .set_title = a.title orelse "" };
    if (eql(u8, a.action, "setSize")) return .{ .size = .{ .width = a.width orelse return error.MissingSize, .height = a.height orelse return error.MissingSize } };
    if (eql(u8, a.action, "setPosition")) return .{ .position = .{ .x = a.x orelse return error.MissingPosition, .y = a.y orelse return error.MissingPosition } };
    // v0.1.18
    if (eql(u8, a.action, "setCursor")) return .{ .cursor = ipc.CursorKind.fromName(a.cursor orelse "default") orelse return error.UnknownCursor };
    if (eql(u8, a.action, "setCursorVisible")) return .{ .cursor_visible = a.visible orelse true };
    if (eql(u8, a.action, "setCursorGrab")) return .{ .cursor_grab = a.grab orelse true };
    if (eql(u8, a.action, "setCursorPosition")) return .{ .cursor_position = .{ .x = a.x orelse return error.MissingPosition, .y = a.y orelse return error.MissingPosition } };
    if (eql(u8, a.action, "setIgnoreCursorEvents")) return .{ .ignore_cursor = a.ignore orelse true };
    if (eql(u8, a.action, "setContentProtected")) return .{ .content_protected = a.enabled orelse true };
    if (eql(u8, a.action, "setShadow")) return .{ .shadow = a.enabled orelse true };
    if (eql(u8, a.action, "setAlwaysOnBottom")) return .{ .always_on_bottom = a.enabled orelse true };
    if (eql(u8, a.action, "setFocusable")) return .{ .focusable = a.enabled orelse true };
    if (eql(u8, a.action, "setEnabled")) return .{ .enabled = a.enabled orelse true };
    if (eql(u8, a.action, "setTheme")) return .{ .theme = .{
        .dark = a.dark,
        .caption = a.caption_color,
        .text = a.text_color,
        .border = a.border_color,
    } };
    if (eql(u8, a.action, "setMinMax")) return .{ .limits = .{
        .min_width = a.min_width,
        .min_height = a.min_height,
        .max_width = a.max_width,
        .max_height = a.max_height,
    } };
    if (eql(u8, a.action, "fullscreenOnMonitor")) return .{ .fullscreen_monitor = a.monitor orelse 0 };
    if (eql(u8, a.action, "setIcon")) return .{ .icon = a.icon };
    if (eql(u8, a.action, "state")) return .state;
    // ---- v0.3.3：窗口体验包 II ----
    if (eql(u8, a.action, "startResizeDragging")) return .{ .resize_dragging = a.cursor orelse "se" };
    if (eql(u8, a.action, "setSimpleFullscreen")) return .{ .simple_fullscreen = a.enabled orelse true };
    if (eql(u8, a.action, "setButtonState")) return .{ .button_state = .{
        .closable = a.closable,
        .minimizable = a.minimizable,
        .maximizable = a.maximizable,
    } };
    if (eql(u8, a.action, "setMoveDebounce")) return .{ .move_debounce = a.move_debounce_ms orelse 0 };
    // ---- v0.3.14：窗口 API 收尾（对齐 Wails Center/ToggleMaximise/SetResizable/SetFrameless/...
    //      与 Tauri center/toggleMaximize/setResizable/setDecorations/destroy/setScreen）----
    if (eql(u8, a.action, "center")) return .center;
    if (eql(u8, a.action, "toggleMaximize")) return .toggle_maximize;
    if (eql(u8, a.action, "setResizable")) return .{ .resizable = a.enabled orelse true };
    if (eql(u8, a.action, "setDecorations")) return .{ .decorated = a.enabled orelse true };
    if (eql(u8, a.action, "destroy")) return .destroy_win;
    if (eql(u8, a.action, "setScreen")) return .{ .set_screen = a.screen orelse 0 };
    if (eql(u8, a.action, "list")) return .list;
    // v0.3.16 G21：全工作区可见（Tauri visibleOnAllWorkspaces；GTK sticky）
    if (eql(u8, a.action, "setAllWorkspaces")) return .{ .visible_on_all_workspaces = a.enabled orelse true };
    // v0.4.2 H16：reparent（Tauri unstable 对齐——WebView 挂到目标窗口）
    if (eql(u8, a.action, "reparent")) return .{ .reparent = a.parent orelse return error.MissingParent };
    _ = current_window;
    return error.UnknownWindowAction;
}

fn windowCmd(ctx: ipc.Context, a: Args) ![]u8 {
    if (std.mem.eql(u8, a.action, "create")) {
        const spawn = ctx.spawn_window_fn orelse return error.WindowNotAvailable;
        var opts = ipc.WindowOptions{
            .title = a.title orelse "Zilt Window",
            .width = a.width orelse 900,
            .height = a.height orelse 640,
            .url = a.url,
            .x = a.x,
            .y = a.y,
            // v0.3.14：创建即最大化 + 初始缩放（Wails StartState/Zoom 对齐）
            .maximized = a.maximized orelse false,
            .zoom = a.zoom,
            .label = a.label,
            .parent = a.parent,
            .modal = a.modal orelse false,
            .child = a.child orelse false,
            .state_key = a.state_key,
            .close_requested_event = a.close_requested_event,
            .proxy = a.proxy,
            // v1.0.1-e：窗口级数据分区（macOS/iOS WKWebsiteDataStore）
            .partition = a.partition,
            .user_agent = a.user_agent,
            // v0.3.0：桌面体验包（透明 / 背景色 / 覆盖式标题栏）
            .transparent = a.transparent orelse false,
            .background_color = a.background_color,
            .titlebar_overlay = a.titlebar_overlay orelse false,
            .decorations = a.decorations orelse true,
            // v0.3.2：无痕窗口
            .incognito = a.incognito orelse false,
            .composition = a.composition orelse false,
            // v0.3.3：窗口体验包 II
            .mask = a.mask,
            .hide_on_focus_lost = a.hide_on_focus_lost orelse false,
            .hide_on_escape = a.hide_on_escape orelse false,
            .prevent_overflow = a.prevent_overflow orelse false,
            .titlebar_double_click = a.titlebar_double_click,
            .move_debounce_ms = a.move_debounce_ms orelse 0,
            .key_bindings = a.key_bindings,
            .closable = a.closable,
            .minimizable = a.minimizable,
            .maximizable = a.maximizable,
            // v0.4.0：H7 拖放开关 / H8 禁用 JS（两平台同接）
            .drag_drop = a.drag_drop orelse true,
            .javascript = a.javascript orelse true,
        };
        if (a.window_id) |_| opts.parent = a.window_id;
        // v0.10.12：表满（或后端显式拒绝）必须原样上抛错误，不再静默变 `{id:null}`
        const id = try spawn(ctx.backend, opts);
        return if (id) |n|
            std.fmt.allocPrint(ctx.allocator, "{{\"id\":{d}}}", .{n})
        else
            ctx.allocator.dupe(u8, "{\"id\":null}");
    }
    const cmd = try windowCmdFromArgs(a, ctx.window_id);
    const target = a.window_id orelse ctx.window_id;
    switch (cmd) {
        .state => {
            const q = ctx.window_query_fn orelse return error.WindowNotAvailable;
            return q(ctx.backend, target, ctx.allocator) orelse error.WindowNotAvailable;
        },
        // v0.3.14 G7：全部存活窗口状态快照（query 通道的 LIST_ALL 哨兵）
        .list => {
            const q = ctx.window_query_fn orelse return error.WindowNotAvailable;
            return q(ctx.backend, ipc.WINDOW_LIST_ALL, ctx.allocator) orelse error.WindowNotAvailable;
        },
        else => {},
    }
    const f = ctx.window_fn orelse return error.WindowNotAvailable;
    const success = f(ctx.backend, target, cmd);
    return ctx.allocator.dupe(u8, if (success) "true" else "false");
}

// ---------------------------------------------------------------------------
// v0.3.14 G5：应用级 quit / restart（Wails application.Quit / Tauri App::exit/restart）
// ---------------------------------------------------------------------------

fn appCmd(ctx: ipc.Context, a: Args) ![]u8 {
    if (std.mem.eql(u8, a.action, "quit")) {
        // code 默认 0；与 ZILT_SMOKE_EXIT 的退出码契约一致（通过 = 0）
        ctx.quit(@intCast(a.code orelse 0));
        return ok(ctx);
    }
    if (std.mem.eql(u8, a.action, "restart")) {
        // 对齐更新器接力语义：spawn 自身 exe（分离进程）后正常 quit。
        // executablePathAlloc 是内核解析的当前可执行路径，无需依赖 argv[0]
        // （与 path.zig sidecar/resource 同一解析模式）。
        var io = std.Io.Threaded.init(ctx.allocator, .{});
        defer io.deinit();
        const exe = std.process.executablePathAlloc(io.io(), ctx.allocator) catch return error.RestartUnavailable;
        defer ctx.allocator.free(exe);
        // std.process.spawn（0.17 Io API，跨平台）：stdio 全 Ignore，新进程
        // 不继承本进程的控制台/管道。生产环境无 Job 对象、子进程独立存活；
        // dev 编排的 Job 整树清理属开发期语义（更新器接力 breakaway 同理）。
        var child = std.process.spawn(io.io(), .{
            .argv = &.{exe},
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
        }) catch return error.RestartUnavailable;
        _ = &child;
        ctx.quit(0);
        return ok(ctx);
    }
    return error.UnknownAppAction;
}

// ---------------------------------------------------------------------------
// v0.1.9: eval with Promise semantics
// ---------------------------------------------------------------------------

const EvalBox = struct {
    alloc: Allocator,
    backend: *anyopaque,
    window_id: u32,
    emit_fn: *const fn (*anyopaque, u32, []const u8) void,
    id: i64,
};

fn evalDone(context: *anyopaque, result: anyerror![]const u8) void {
    const box: *EvalBox = @ptrCast(@alignCast(context));
    defer box.alloc.destroy(box);
    const alloc = box.alloc;
    const payload = if (result) |json|
        std.fmt.allocPrint(alloc, "{{\"id\":{d},\"ok\":true,\"result\":{s}}}", .{ box.id, json }) catch return
    else |err| blk: {
        const name = std.json.Stringify.valueAlloc(alloc, @errorName(err), .{}) catch return;
        defer alloc.free(name);
        break :blk std.fmt.allocPrint(alloc, "{{\"id\":{d},\"ok\":false,\"error\":{s}}}", .{ box.id, name }) catch return;
    };
    defer alloc.free(payload);
    const msg = ipc.encodeEvent(alloc, "__zilt.evalResult", payload) catch return;
    box.emit_fn(box.backend, box.window_id, msg); // ownership transferred
}

fn evalCmd(ctx: ipc.Context, a: Args) ![]u8 {
    const script = a.script orelse return error.MissingScript;
    const box = try ctx.msg_allocator.create(EvalBox);
    box.* = .{
        .alloc = ctx.msg_allocator,
        .backend = ctx.backend,
        .window_id = ctx.window_id,
        .emit_fn = ctx.emit_fn,
        .id = a.id orelse 0,
    };
    ctx.evalAsync(script, box, evalDone) catch |err| {
        ctx.msg_allocator.destroy(box);
        return err;
    };
    return ok(ctx);
}

// ---------------------------------------------------------------------------
// v0.1.10: runtime WebView API
// ---------------------------------------------------------------------------

pub fn requestFromArgs(a: Args) !webview.Request {
    const eql = std.mem.eql;
    if (eql(u8, a.action, "reload")) return .reload;
    if (eql(u8, a.action, "stop")) return .stop;
    if (eql(u8, a.action, "getZoom")) return .get_zoom;
    if (eql(u8, a.action, "history")) return .history;
    if (eql(u8, a.action, "back")) return .back;
    if (eql(u8, a.action, "forward")) return .forward;
    if (eql(u8, a.action, "devtools")) return .{ .devtools = .open };
    // v0.3.14：devtools 关闭与状态（close 仅 Linux；Windows 文档化不支持）
    if (eql(u8, a.action, "closeDevtools")) return .{ .devtools = .close };
    if (eql(u8, a.action, "getDevtoolsState")) return .{ .devtools = .state };
    // v0.3.14：加载 HTML 字符串（Wails SetHTML 对齐）
    if (eql(u8, a.action, "loadHTML")) return .{ .load_html = a.html orelse return error.MissingHtml };
    // v0.3.15 G12：静默导出 PDF（Windows ICoreWebView2_7::PrintToPdf；Linux 文档化）
    if (eql(u8, a.action, "printToPdf")) return .{ .print_to_pdf = .{
        .path = a.path orelse return error.MissingPath,
        .rid = a.rid orelse 0,
    } };
    // v0.3.15：Settings3/6 开关 ABI 往返探针（冒烟 c-acc）
    if (eql(u8, a.action, "settingsProbe")) return .settings_probe;
    if (eql(u8, a.action, "print")) return .{ .print = if (a.kind != null and eql(u8, a.kind.?, "system")) .system else .browser };
    if (eql(u8, a.action, "cancelDownload")) return .{ .cancel_download = a.download_id orelse return error.MissingDownloadId };
    if (eql(u8, a.action, "zoom")) return .{ .zoom = a.zoom orelse return error.MissingZoom };
    if (eql(u8, a.action, "clearStorage")) return .{ .clear_storage = .{ .partition = a.partition } };
    if (eql(u8, a.action, "cookies.get")) return .{ .cookies = .{ .get = .{ .url = a.url } } };
    if (eql(u8, a.action, "cookies.clear")) return .{ .cookies = .{ .clear = .{ .origin = a.url } } };
    // v0.1.23：任意 CDP 调用（异步，结果走 webviewCdp 事件）
    if (eql(u8, a.action, "cdp")) return .{ .cdp = .{
        .method = a.method orelse return error.MissingCdpMethod,
        .params = a.params_json orelse "{}",
        .rid = a.rid orelse return error.MissingRid,
    } };
    // v0.1.24：运行时 UA（空串 = 恢复引擎默认）
    if (eql(u8, a.action, "setUserAgent")) return .{ .set_user_agent = a.user_agent orelse "" };
    // v0.11.4：on_new_window hook 决策回传（rid = webview.new_window 事件的 request_id）
    if (eql(u8, a.action, "newWindowDecision")) return .{ .new_window_decision = .{
        .request_id = a.rid orelse return error.MissingRid,
        .decision = webview.parseNewWindowDecision(a.decision orelse "deny") orelse return error.UnknownNewWindowDecision,
    } };
    return error.UnknownWebViewAction;
}

fn webviewCmd(ctx: ipc.Context, a: Args) ![]u8 {
    const request = try requestFromArgs(a);
    return ctx.webviewRequest(request);
}

// ---------------------------------------------------------------------------
// v0.1.12: clipboard / drag / notifications
// ---------------------------------------------------------------------------

pub fn formatFromName(name: []const u8) !clipboard.Format {
    const eql = std.mem.eql;
    if (eql(u8, name, "text")) return .text;
    if (eql(u8, name, "html")) return .html;
    if (eql(u8, name, "image")) return .image;
    if (eql(u8, name, "files")) return .files;
    return error.UnknownClipboardFormat;
}

pub fn clipboardJson(alloc: Allocator, data: clipboard.Data) ![]u8 {
    return switch (data) {
        .text => |t| std.json.Stringify.valueAlloc(alloc, t, .{}),
        .html => |h| std.json.Stringify.valueAlloc(alloc, h, .{}),
        .files => |fs| std.json.Stringify.valueAlloc(alloc, fs, .{}),
        .image => |img| std.fmt.allocPrint(alloc, "{{\"width\":{d},\"height\":{d},\"bytes\":{d}}}", .{ img.width, img.height, img.rgba.len }),
    };
}

/// Mirrors the platform clipboard's ownership contract: every slice (including
/// the file-list slice) belongs to the allocator that produced the Data.
pub fn freeClipboard(alloc: Allocator, data: clipboard.Data) void {
    switch (data) {
        .text => |t| alloc.free(t),
        .html => |h| alloc.free(h),
        .image => |img| alloc.free(img.rgba),
        .files => |fs| {
            for (fs) |f| alloc.free(f);
            alloc.free(fs);
        },
    }
}

fn clipboardCmd(ctx: ipc.Context, a: Args) ![]u8 {
    const format = try formatFromName(a.format orelse "text");
    if (std.mem.eql(u8, a.action, "read")) {
        const data = (try ctx.clipboardRead(format)) orelse return ok(ctx);
        defer freeClipboard(ctx.allocator, data);
        return clipboardJson(ctx.allocator, data);
    }
    if (std.mem.eql(u8, a.action, "write")) {
        const data: clipboard.Data = switch (format) {
            .text => .{ .text = a.text orelse return error.MissingClipboardValue },
            .html => .{ .html = a.html orelse return error.MissingClipboardValue },
            .files => .{ .files = a.files orelse return error.MissingClipboardValue },
            .image => return error.ImageWriteRequiresZigApi,
        };
        try ctx.clipboardWrite(data);
        return ok(ctx);
    }
    return error.UnknownClipboardAction;
}

/// v0.9.3：`window.zilt.mobile.*` —— 把 action 与已知字段重新序列化后交给后端，
/// 后端再按自己的平台语义解析（iOS 用 UIActivityViewController / UIImpactFeedbackGenerator）。
/// v0.10.7：原生插件（list / invoke）。invoke 立即返回 pending，结果经
/// `nativePluginResult` 事件回传。
fn nativePluginsCmd(ctx: ipc.Context, a: Args) ![]u8 {
    const args = try std.fmt.allocPrint(
        ctx.allocator,
        "{{\"action\":{f},\"plugin\":{f},\"command\":{f},\"request_id\":{f},\"payload\":{f}}}",
        .{
            std.json.fmt(a.action, .{}),
            std.json.fmt(a.plugin orelse "", .{}),
            std.json.fmt(a.command orelse "", .{}),
            std.json.fmt(a.request_id orelse "", .{}),
            std.json.fmt(a.payload orelse "null", .{}),
        },
    );
    defer ctx.allocator.free(args);
    return ctx.nativePluginAction(a.action, args);
}

fn mobileCmd(ctx: ipc.Context, a: Args) ![]u8 {
    // v0.10.3：picker 走异步事件回传（request_id 由 JS 生成）；其余字段原样透传，
    // 由平台后端按自己的语义解析（iOS UIDocumentPicker/Android SAF）。
    const mimes = try std.json.Stringify.valueAlloc(
        ctx.allocator,
        a.mime_types orelse &[_][]const u8{},
        .{},
    );
    defer ctx.allocator.free(mimes);
    const args = try std.fmt.allocPrint(
        ctx.allocator,
        "{{\"action\":{f},\"text\":{f},\"url\":{f},\"title\":{f},\"kind\":{f}," ++
            "\"reason\":{f},\"request_id\":{f},\"multiple\":{s},\"mime_types\":{s}," ++
            "\"path\":{f},\"suggested_name\":{f},\"mime_type\":{f},\"allow_device_credential\":{s},\"foreground\":{f}," ++
            "\"ok_text\":{f},\"cancel_text\":{f},\"default_value\":{f},\"placeholder\":{f}," ++
            "\"required\":{s},\"max_length\":{d},\"trim\":{s},\"destructive\":{s}}}",
        .{
            std.json.fmt(a.action, .{}),
            std.json.fmt(a.text orelse "", .{}),
            std.json.fmt(a.url orelse "", .{}),
            std.json.fmt(a.title orelse "", .{}),
            std.json.fmt(a.kind orelse "", .{}),
            std.json.fmt(a.reason orelse "", .{}),
            std.json.fmt(a.request_id orelse "", .{}),
            if (a.multiple orelse false) "true" else "false",
            mimes,
            std.json.fmt(a.path orelse "", .{}),
            std.json.fmt(a.suggested_name orelse "", .{}),
            std.json.fmt(a.mime_type orelse "", .{}),
            if (a.allow_device_credential orelse false) "true" else "false",
            std.json.fmt(a.foreground orelse "banner", .{}),
            std.json.fmt(a.ok_text orelse "", .{}),
            std.json.fmt(a.cancel_text orelse "", .{}),
            std.json.fmt(a.default_value orelse "", .{}),
            std.json.fmt(a.placeholder orelse "", .{}),
            if (a.required orelse false) "true" else "false",
            a.max_length orelse 0,
            if (a.trim orelse false) "true" else "false",
            if (a.destructive orelse false) "true" else "false",
        },
    );
    defer ctx.allocator.free(args);
    return ctx.mobileAction(a.action, args);
}

fn dragCmd(ctx: ipc.Context, a: Args) ![]u8 {
    if (!std.mem.eql(u8, a.action, "start")) return error.UnknownDragAction;
    try ctx.startDrag(a.files orelse return error.MissingFiles);
    return ok(ctx);
}

fn notificationCmd(ctx: ipc.Context, a: Args) ![]u8 {
    // v0.4.2 H15：计划通知（进程内 timer；到点 notify + notificationScheduled 事件）
    if (std.mem.eql(u8, a.action, "schedule")) {
        ctx.scheduleNotification(
            a.tag orelse "scheduled",
            a.title orelse "Zilt",
            a.body orelse "",
            a.delay_ms orelse 1000,
        );
        return ok(ctx);
    }
    if (std.mem.eql(u8, a.action, "status")) {
        const status = try ctx.notificationStatus();
        const name = std.json.Stringify.valueAlloc(ctx.allocator, @tagName(status), .{}) catch return error.OutOfMemory;
        return std.fmt.allocPrint(ctx.allocator, "{{\"status\":{s}}}", .{name});
    }
    if (std.mem.eql(u8, a.action, "update")) {
        const tag = a.tag orelse return error.MissingTag;
        try ctx.notificationUpdate(tag, a.group, .{
            .value = a.progress,
            .value_string = a.text orelse "",
            .status = a.progress_status orelse "",
        });
        return ok(ctx);
    }
    if (std.mem.eql(u8, a.action, "show")) {
        var options = notification.Options{
            .title = a.title orelse "",
            .body = a.body orelse "",
            .tag = a.tag,
            .group = a.group,
            .launch = a.url,
        };
        if (a.progress) |value| options.progress = .{
            .value = value,
            .value_string = a.text orelse "",
            .status = a.progress_status orelse "",
        };
        if (a.input) |input| {
            options.input = .{ .id = input.id, .placeholder = input.placeholder, .title = input.title };
        }
        if (a.actions) |list| {
            const actions = try ctx.allocator.alloc(notification.Action, list.len);
            for (list, actions) |src, *dst| {
                dst.* = .{ .title = src.title, .arguments = src.arguments, .launch = src.launch, .input_id = src.input_id };
            }
            options.actions = actions;
        }
        try ctx.notificationShow(options);
        return ok(ctx);
    }
    return error.UnknownNotificationAction;
}

// ---------------------------------------------------------------------------
// v0.1.13 / v0.1.14：系统能力统一通道
// ---------------------------------------------------------------------------

pub fn isSystemMethod(method: []const u8) bool {
    const prefix = "__zilt.";
    if (!std.mem.startsWith(u8, method, prefix)) return false;
    const name = method[prefix.len..];
    const eql = std.mem.eql;
    return eql(u8, name, "menu") or eql(u8, name, "tray") or eql(u8, name, "hotkey") or
        eql(u8, name, "taskbar") or eql(u8, name, "system") or eql(u8, name, "shell") or
        eql(u8, name, "autostart") or eql(u8, name, "appearance") or
        eql(u8, name, "store") or eql(u8, name, "fs") or eql(u8, name, "windowState") or
        eql(u8, name, "services") or eql(u8, name, "http") or eql(u8, name, "ws") or
        eql(u8, name, "binary") or
        eql(u8, name, "webviews") or eql(u8, name, "process") or eql(u8, name, "sql") or
        eql(u8, name, "updater") or eql(u8, name, "acl");
}

pub fn clickActionFromName(name: ?[]const u8) system_api.ClickAction {
    const n = name orelse return .none;
    const eql = std.mem.eql;
    if (eql(u8, n, "toggle") or eql(u8, n, "toggleWindow")) return .toggle_window;
    if (eql(u8, n, "menu") or eql(u8, n, "showMenu")) return .show_menu;
    if (eql(u8, n, "event") or eql(u8, n, "emitEvent")) return .emit_event;
    return .none;
}

/// 把 `window.zilt.*` 的扁平参数映射为类型化请求；未知动作返回明确错误。
pub fn systemRequestFromArgs(method: []const u8, a: Args) !system_api.Request {
    const eql = std.mem.eql;
    const name = method["__zilt.".len..];

    if (eql(u8, name, "menu")) {
        if (eql(u8, a.action, "list")) return .{ .menu = .list };
        if (eql(u8, a.action, "add")) return .{ .menu = .{ .add = .{
            .parent = a.menu_parent,
            .index = a.index orelse -1,
            .id = a.path,
            .label = a.title orelse a.text orelse "",
            .accel = a.accel,
            .checked = a.checked orelse false,
            .enabled = a.enabled orelse true,
            .icon = a.icon,
            .template_icon = a.template_icon orelse false,
        } } };
        if (eql(u8, a.action, "remove")) return .{ .menu = .{ .remove = a.path orelse return error.MissingPath } };
        if (eql(u8, a.action, "set")) return .{ .menu = .{ .set = .{
            .path = a.path orelse return error.MissingPath,
            .label = a.title,
            .checked = a.checked,
            .enabled = a.enabled,
            .accel = a.accel,
            .icon = a.icon,
            .template_icon = a.template_icon,
            .role = a.role,
        } } };
        if (eql(u8, a.action, "popup") or eql(u8, a.action, "show_menu")) {
            return .{ .menu = .{ .popup = .{ .x = a.x orelse 0, .y = a.y orelse 0 } } };
        }
        return error.UnknownMenuAction;
    }

    if (eql(u8, name, "tray")) {
        if (eql(u8, a.action, "setTooltip")) return .{ .tray = .{ .set_tooltip = a.tooltip orelse a.text orelse "" } };
        if (eql(u8, a.action, "setIcon")) return .{ .tray = .{ .set_icon = a.icon } };
        if (eql(u8, a.action, "setClick")) return .{ .tray = .{ .set_click = .{
            .left = clickActionFromName(a.click_left),
            .middle = clickActionFromName(a.click_middle),
            .double = clickActionFromName(a.click_double),
        } } };
        // v0.3.16 G17：暗色模式托盘图标（null = 恢复同亮色）
        if (eql(u8, a.action, "setDarkIcon")) return .{ .tray = .{ .set_dark_icon = a.icon } };
        return error.UnknownTrayAction;
    }

    if (eql(u8, name, "hotkey")) {
        if (eql(u8, a.action, "register")) return .{ .hotkey = .{ .register = .{
            .id = a.path orelse return error.MissingPath,
            .accel = a.accel orelse return error.MissingAccel,
        } } };
        if (eql(u8, a.action, "unregister")) return .{ .hotkey = .{ .unregister = a.path orelse return error.MissingPath } };
        if (eql(u8, a.action, "list")) return .{ .hotkey = .list };
        return error.UnknownHotkeyAction;
    }

    if (eql(u8, name, "taskbar")) {
        if (eql(u8, a.action, "progress")) {
            var p = taskbar.Progress{ .value = a.progress };
            if (a.kind) |k| p.state = try taskbar.ProgressState.fromName(k);
            return .{ .taskbar = .{ .progress = p } };
        }
        if (eql(u8, a.action, "overlay")) {
            return .{ .taskbar = .{ .overlay = if (a.icon) |i|
                taskbar.Request.Overlay{ .icon = i, .description = a.text orelse "" }
            else
                null } };
        }
        if (eql(u8, a.action, "tooltip")) return .{ .taskbar = .{ .tooltip = a.text orelse "" } };
        if (eql(u8, a.action, "flash")) return .{ .taskbar = .{ .flash = .{
            .count = a.count orelse 3,
            .timeout_ms = 0,
            .tray_only = a.enabled orelse true,
        } } };
        // v0.3.16 G18：任务栏文本徽标（空文本 = 清除；Wails SetBadge 对齐）
        if (eql(u8, a.action, "badge")) return .{ .taskbar = .{ .badge = if (a.text) |t|
            (if (t.len == 0) null else .{ .text = t, .bg_color = a.bg_color orelse 0xE81123, .text_color = a.fg_color orelse 0xFFFFFF })
        else
            null } };
        // v0.4.0 H10：数值徽标（Tauri set_badge_count 对齐；0 = 清除）
        if (eql(u8, a.action, "badgeCount")) return .{ .taskbar = .{ .badge_count = a.badge_count orelse 0 } };
        return error.UnknownTaskbarAction;
    }

    if (eql(u8, name, "system")) {
        if (eql(u8, a.action, "info")) {
            const kind = if (a.kind) |k| blk: {
                if (eql(u8, k, "os")) break :blk system_api.InfoKind.os;
                if (eql(u8, k, "monitors")) break :blk system_api.InfoKind.monitors;
                // v0.4.0 H11：GPU 信息（Win DXGI EnumAdapters / Linux /sys/class/drm）
                if (eql(u8, k, "gpu")) break :blk system_api.InfoKind.gpu;
                break :blk system_api.InfoKind.all;
            } else system_api.InfoKind.all;
            return .{ .info = kind };
        }
        if (eql(u8, a.action, "adminRestart")) return .{ .admin_restart = a.exe_args };
        // v0.3.16 G19：全局光标位置（Wails/Tauri cursor_position 对齐）
        if (eql(u8, a.action, "cursorPosition")) return .cursor_position;
        return error.UnknownSystemAction;
    }

    if (eql(u8, name, "shell")) {
        if (eql(u8, a.action, "openUrl")) return .{ .shell = .{ .url = a.url orelse a.text orelse return error.MissingUrl } };
        if (eql(u8, a.action, "openPath")) return .{ .shell = .{ .path = a.path orelse return error.MissingPath } };
        if (eql(u8, a.action, "reveal")) return .{ .shell = .{ .reveal = a.path orelse return error.MissingPath } };
        return error.UnknownShellAction;
    }

    if (eql(u8, name, "autostart")) {
        if (eql(u8, a.action, "query")) return .{ .autostart = .query };
        if (eql(u8, a.action, "enable")) return .{ .autostart = .{ .enable = a.exe_args } };
        if (eql(u8, a.action, "disable")) return .{ .autostart = .disable };
        if (eql(u8, a.action, "toggle")) return .{ .autostart = .toggle };
        return error.UnknownAutostartAction;
    }

    if (eql(u8, name, "store")) {
        if (eql(u8, a.action, "get")) return .{ .store = .{ .get = a.key orelse return error.MissingKey } };
        if (eql(u8, a.action, "set")) return .{ .store = .{ .set = .{
            .key = a.key orelse return error.MissingKey,
            .value = a.value orelse return error.MissingValue,
        } } };
        if (eql(u8, a.action, "remove")) return .{ .store = .{ .remove = a.key orelse return error.MissingKey } };
        if (eql(u8, a.action, "keys")) return .{ .store = .keys };
        if (eql(u8, a.action, "all")) return .{ .store = .all };
        return error.UnknownStoreAction;
    }

    if (eql(u8, name, "fs")) {
        if (eql(u8, a.action, "roots")) return .{ .fs = .roots };
        if (eql(u8, a.action, "watch")) return .{ .fs = .{ .watch = .{
            .path = a.path orelse "",
            .scope = a.scope,
            .recursive = a.recursive orelse true,
        } } };
        if (eql(u8, a.action, "unwatch")) return .{ .fs = .{ .unwatch = a.id orelse return error.MissingId } };
        if (eql(u8, a.action, "readStream") or eql(u8, a.action, "read_stream")) return .{ .fs = .{ .read_stream = .{
            .path = a.path orelse return error.MissingPath,
            .scope = a.scope,
            .chunk_size = a.chunk_size orelse 64 * 1024,
        } } };
        const target = system_api.FsTarget{ .path = a.path orelse return error.MissingPath, .scope = a.scope };
        if (eql(u8, a.action, "read")) return .{ .fs = .{ .read = target } };
        if (eql(u8, a.action, "write")) return .{ .fs = .{ .write = .{
            .path = target.path,
            .data = a.data orelse a.text orelse "",
            .scope = target.scope,
        } } };
        if (eql(u8, a.action, "append")) return .{ .fs = .{ .append = .{
            .path = target.path,
            .data = a.data orelse a.text orelse "",
            .scope = target.scope,
        } } };
        if (eql(u8, a.action, "exists")) return .{ .fs = .{ .exists = target } };
        if (eql(u8, a.action, "remove")) return .{ .fs = .{ .remove = target } };
        if (eql(u8, a.action, "mkdir")) return .{ .fs = .{ .mkdir = target } };
        if (eql(u8, a.action, "removeDir") or eql(u8, a.action, "remove_dir")) return .{ .fs = .{ .remove_dir = target } };
        if (eql(u8, a.action, "readDir") or eql(u8, a.action, "read_dir")) return .{ .fs = .{ .read_dir = target } };
        if (eql(u8, a.action, "stat")) return .{ .fs = .{ .stat = target } };
        if (eql(u8, a.action, "rename")) return .{ .fs = .{ .rename = .{
            .from = target.path,
            .to = a.to orelse return error.MissingPath,
            .scope = target.scope,
            .to_scope = a.to_scope,
        } } };
        if (eql(u8, a.action, "copy")) return .{ .fs = .{ .copy = .{
            .from = target.path,
            .to = a.to orelse return error.MissingPath,
            .scope = target.scope,
            .to_scope = a.to_scope,
        } } };
        if (eql(u8, a.action, "roots")) return .{ .fs = .roots };
        if (eql(u8, a.action, "watch")) return .{ .fs = .{ .watch = .{
            .path = a.path orelse "",
            .scope = a.scope,
            .recursive = a.recursive orelse true,
        } } };
        if (eql(u8, a.action, "unwatch")) return .{ .fs = .{ .unwatch = a.id orelse return error.MissingId } };
        if (eql(u8, a.action, "readStream") or eql(u8, a.action, "read_stream")) return .{ .fs = .{ .read_stream = .{
            .path = a.path orelse return error.MissingPath,
            .scope = a.scope,
            .chunk_size = a.chunk_size orelse 64 * 1024,
        } } };
        return error.UnknownFsAction;
    }

    if (eql(u8, name, "acl")) {
        if (eql(u8, a.action, "list")) return .{ .acl = .list };
        if (eql(u8, a.action, "grant")) return .{ .acl = .{ .grant = .{
            .kind = a.acl_kind orelse "fs",
            .pattern = a.pattern orelse return error.MissingPath,
        } } };
        if (eql(u8, a.action, "revoke")) return .{ .acl = .{ .revoke = .{
            .kind = a.acl_kind orelse "fs",
            .pattern = a.pattern orelse return error.MissingPath,
        } } };
        return error.UnknownAclAction;
    }

    if (eql(u8, name, "updater")) {
        if (eql(u8, a.action, "info")) return .{ .updater = .info };
        if (eql(u8, a.action, "check")) return .{ .updater = .check };
        // v0.3.4：跳过版本（skipped.json；version 字段复用现有 Args.version）
        if (eql(u8, a.action, "skip")) {
            const ver = a.version_str orelse return error.MissingVersion;
            return .{ .updater = .{ .skip = ver } };
        }
        return error.UnknownUpdaterAction;
    }

    if (eql(u8, name, "http")) {
        if (eql(u8, a.action, "request")) {
            return .{ .http = .{ .request = .{
                .id = a.id orelse 0,
                .url = a.url orelse return error.MissingUrl,
                .method = a.method orelse "GET",
                .headers = a.headers orelse "",
                .body = a.body orelse a.text orelse a.data orelse "",
                .timeout_ms = a.timeout_ms orelse 30_000,
                .proxy = a.proxy,
                .insecure_tls = a.insecure_tls orelse false,
                .follow_redirects = a.follow_redirects orelse true,
                .stream = a.stream orelse false,
                .multipart = a.parts,
            } } };
        }
        // v0.3.8 E6：multipart 上传（强制 POST + `httpUploadProgress` 进度事件）
        if (eql(u8, a.action, "upload")) {
            const parts = a.parts orelse return error.MissingParts;
            if (parts.len == 0) return error.MissingParts;
            return .{ .http = .{ .request = .{
                .id = a.id orelse 0,
                .url = a.url orelse return error.MissingUrl,
                .method = "POST",
                .headers = a.headers orelse "",
                .timeout_ms = a.timeout_ms orelse 60_000,
                .proxy = a.proxy,
                .insecure_tls = a.insecure_tls orelse false,
                .follow_redirects = a.follow_redirects orelse true,
                .multipart = parts,
                .upload_progress = true,
            } } };
        }
        // v0.4.1 H14：断点续传分块上传（PATCH + Upload-Offset；状态落盘可续传）
        if (eql(u8, a.action, "uploadResumable")) {
            const path = a.path orelse return error.MissingPath;
            if (path.len == 0 or std.fs.path.isAbsolute(path) == false) return error.AbsolutePathRequired;
            return .{ .http = .{ .upload_resumable = .{
                .id = a.id orelse 0,
                .url = a.url orelse return error.MissingUrl,
                .path = path,
                .chunk_size = a.chunk_size orelse 64 * 1024,
                .fail_after = a.fail_after orelse 0,
            } } };
        }
        return error.UnknownHttpAction;
    }

    if (eql(u8, name, "services")) {
        if (eql(u8, a.action, "list")) return .{ .services = .list };
        if (eql(u8, a.action, "status")) return .{ .services = .{ .status = a.name orelse return error.MissingName } };
        if (eql(u8, a.action, "start")) return .{ .services = .{ .start = a.name orelse return error.MissingName } };
        if (eql(u8, a.action, "stop")) return .{ .services = .{ .stop = a.name orelse return error.MissingName } };
        return error.UnknownServicesAction;
    }

    if (eql(u8, name, "windowState")) {
        if (eql(u8, a.action, "get")) return .{ .window_state = .get };
        if (eql(u8, a.action, "save")) return .{ .window_state = .save };
        return error.UnknownWindowStateAction;
    }

    if (eql(u8, name, "ws")) {
        if (eql(u8, a.action, "connect")) return .{ .ws = .{ .connect = .{
            .id = a.id orelse 0,
            .url = a.url orelse return error.MissingUrl,
            .proxy = a.proxy,
            .insecure_tls = a.insecure_tls orelse false,
            .headers = a.headers orelse "",
        } } };
        if (eql(u8, a.action, "send")) return .{ .ws = .{ .send = .{
            .id = a.id orelse return error.MissingId,
            .data = a.data orelse a.body orelse "",
        } } };
        if (eql(u8, a.action, "close")) return .{ .ws = .{ .close = .{
            .id = a.id orelse return error.MissingId,
            .code = a.code orelse 1000,
            .reason = a.message orelse "",
        } } };
        return error.UnknownWsAction;
    }

    if (eql(u8, name, "webviews")) {
        if (eql(u8, a.action, "create")) return .{ .webviews = .{ .create = .{
            .x = a.x orelse 0,
            .y = a.y orelse 0,
            .width = @intCast(a.width orelse 400),
            .height = @intCast(a.height orelse 300),
            .url = a.url orelse "",
            .partition = a.partition,
            .incognito = a.incognito orelse false,
            .user_agent = a.user_agent,
            .browser_accelerators = a.browser_accelerators orelse true,
        } } };
        if (eql(u8, a.action, "remove")) return .{ .webviews = .{ .remove = a.id orelse return error.MissingId } };
        if (eql(u8, a.action, "navigate")) return .{ .webviews = .{ .navigate = .{
            .id = a.id orelse return error.MissingId,
            .url = a.url orelse return error.MissingUrl,
        } } };
        if (eql(u8, a.action, "setBounds")) return .{ .webviews = .{ .set_bounds = .{
            .id = a.id orelse return error.MissingId,
            .x = a.x orelse 0,
            .y = a.y orelse 0,
            .width = @intCast(a.width orelse 400),
            .height = @intCast(a.height orelse 300),
        } } };
        if (eql(u8, a.action, "focus")) return .{ .webviews = .{ .focus = a.id orelse return error.MissingId } };
        if (eql(u8, a.action, "list")) return .{ .webviews = .list };
        if (eql(u8, a.action, "eval")) return .{ .webviews = .{ .eval = .{
            .id = a.id orelse return error.MissingId,
            .script = a.script orelse return error.MissingScript,
            .rid = a.rid orelse 0,
        } } };
        if (eql(u8, a.action, "reparent")) return .{ .webviews = .{ .reparent = .{
            .id = a.id orelse return error.MissingId,
            .window_id = a.window_id orelse 1,
        } } };
        if (eql(u8, a.action, "setUserAgent")) return .{ .webviews = .{ .set_user_agent = .{
            .id = a.id orelse return error.MissingId,
            .user_agent = a.user_agent orelse "",
        } } };
        if (eql(u8, a.action, "setBrowserAccelerators")) return .{ .webviews = .{ .set_browser_accelerators = .{
            .id = a.id orelse return error.MissingId,
            .enabled = a.enabled orelse true,
        } } };
        if (eql(u8, a.action, "cdp")) return .{ .webviews = .{ .cdp = .{
            .id = a.id orelse return error.MissingId,
            .method = a.method orelse return error.MissingCdpMethod,
            .params = a.params_json orelse "{}",
            .rid = a.rid orelse return error.MissingRid,
        } } };
        return error.UnknownWebviewsAction;
    }

    if (eql(u8, name, "sql")) {
        const eng: shared_sql.Engine = if (a.engine) |raw_eng| try shared_sql.Engine.parse(raw_eng) else .sqlite;
        if (eql(u8, a.action, "migrate")) return .{ .sql = .{ .migrate = .{
            .db = a.path orelse a.db orelse return error.MissingPath,
            .version = a.version orelse return error.MissingVersion,
            .statements = a.statements orelse &.{},
            .engine = eng,
        } } };
        const q = system_api.SqlQuery{
            .db = a.db orelse return error.MissingDb,
            .sql = a.sql orelse return error.MissingSql,
            .params = a.params orelse &.{},
            .engine = eng,
        };
        if (eql(u8, a.action, "query")) return .{ .sql = .{ .query = q } };
        if (eql(u8, a.action, "execute")) return .{ .sql = .{ .execute = q } };
        return error.UnknownSqlAction;
    }

    if (eql(u8, name, "process")) {
        if (eql(u8, a.action, "spawn")) return .{ .process = .{ .spawn = .{
            .id = a.id orelse 0,
            .argv = a.argv orelse a.items orelse return error.MissingCommand,
            .cwd = a.path,
        } } };
        if (eql(u8, a.action, "kill")) return .{ .process = .{ .kill = .{
            .id = a.id orelse return error.MissingId,
            .exit_code = a.code orelse 1,
        } } };
        if (eql(u8, a.action, "list")) return .{ .process = .list };
        return error.UnknownProcessAction;
    }

    if (eql(u8, name, "appearance")) {
        var ap = theme.Appearance{};
        if (a.dark_titlebar) |d| ap.dark_titlebar = d;
        if (a.backdrop) |b| ap.backdrop = try theme.Backdrop.fromName(b);
        // v0.3.9 A12：效果参数（tint / 圆角偏好；Linux 无对等 API → 文档化 NotSupported）
        if (a.tint) |t| {
            if (t.len > 0) ap.tint = try theme.parseTint(t);
        }
        if (a.corner_preference) |p| {
            if (p.len > 0) ap.corner_preference = try theme.CornerPreference.fromName(p);
        }
        return .{ .appearance = ap };
    }

    return error.UnknownBuiltin;
}

/// `window.zilt.path.*`（v0.1.16）：纯路径运算，不触碰文件系统。
/// v0.3.6：SharedBuffer 二进制通道。request {size, rid} → 分配确定性载荷
/// （pseudorandom 字节 + 头部 8 字节 size/seed）→ ctx.postBinary（SharedBuffer）
/// → JS 'sharedbufferreceived' 事件（additionalData.rid 匹配 Promise）。
/// v0.3.6：确定性载荷填充（JS 侧在 sharedbufferreceived 处理器内按同一公式重算
/// checksum 并与 Zig 返回值比对；字节本身零拷贝留在共享缓冲区）。返回字节和。
/// v0.3.19：抽为纯函数以便单测锁定这条跨语言契约。
pub fn fillBinaryPayload(buf: []u8, rid: u64) u32 {
    const seed: u8 = @truncate(rid +% 0x5A);
    var sum: u32 = 0;
    for (buf, 0..) |*b, i| {
        b.* = @truncate((i *% 31 +% seed) & 0xff);
        sum +%= b.*;
    }
    return sum;
}

fn binaryCmd(ctx: ipc.Context, a: Args) ![]u8 {
    const size = a.size orelse return error.MissingSize;
    if (size > 32 * 1024 * 1024) return error.BinaryTooLarge; // 上限 32MB
    const rid = a.rid orelse 0;

    const bytes = try ctx.allocator.alloc(u8, size);
    defer ctx.allocator.free(bytes);
    const sum = fillBinaryPayload(bytes, @bitCast(rid));

    const additional = try std.fmt.allocPrint(ctx.allocator, "{{\"rid\":{d},\"size\":{d}}}", .{ rid, size });
    defer ctx.allocator.free(additional);
    try ctx.postBinary(bytes, additional);
    return try std.fmt.allocPrint(ctx.allocator, "{{\"size\":{d},\"sum\":{d}}}", .{ size, sum });
}

fn pathCmd(ctx: ipc.Context, a: Args) ![]u8 {
    const eql = std.mem.eql;
    const alloc = ctx.allocator;

    if (eql(u8, a.action, "join")) {
        const items = a.items orelse return error.MissingItems;
        const joined = try std.fs.path.join(alloc, items);
        defer alloc.free(joined);
        return std.json.Stringify.valueAlloc(alloc, joined, .{});
    }

    // v0.3.11 E1b：external_bin sidecar 解析（<exe 目录>/<name>[.exe] + 存在性检查）。
    // build install / NSIS / deb / AppDir 都把 sidecar 落在 exe 旁（同布局）。
    if (eql(u8, a.action, "sidecar")) {
        const name = a.path orelse return error.MissingPath;
        if (std.fs.path.isAbsolute(name) or std.mem.indexOf(u8, name, "..") != null or
            std.mem.indexOfScalar(u8, name, '/') != null or std.mem.indexOfScalar(u8, name, '\\') != null)
        {
            return std.json.Stringify.valueAlloc(alloc, .{ .path = "", .exists = false }, .{});
        }
        var io = std.Io.Threaded.init(alloc, .{});
        defer io.deinit();
        const exe = std.process.executablePathAlloc(io.io(), alloc) catch {
            return std.json.Stringify.valueAlloc(alloc, .{ .path = "", .exists = false }, .{});
        };
        defer alloc.free(exe);
        const dir = std.fs.path.dirname(exe) orelse "";
        const ext: []const u8 = if (@import("builtin").os.tag == .windows) ".exe" else "";
        const full = try std.fmt.allocPrint(alloc, "{s}{s}{s}{s}", .{ dir, std.fs.path.sep_str, name, ext });
        var exists = false;
        var rdir = std.Io.Dir.cwd();
        if (rdir.statFile(io.io(), full, .{})) |_| {
            exists = true;
        } else |_| {}
        return std.json.Stringify.valueAlloc(alloc, .{ .path = full, .exists = exists }, .{});
    }

    // v0.3.4：侧车资源解析（<exe 目录>/resources/<rel> + 存在性检查）。
    // 安装器/便携包把 resources/ 放在 exe 旁边（build install 与 NSIS 同布局）。
    if (eql(u8, a.action, "resource")) {
        const rel = a.path orelse return error.MissingPath;
        if (std.fs.path.isAbsolute(rel) or std.mem.indexOf(u8, rel, "..") != null) {
            return std.json.Stringify.valueAlloc(alloc, .{ .path = "", .exists = false }, .{});
        }
        var io = std.Io.Threaded.init(alloc, .{});
        defer io.deinit();
        const exe = std.process.executablePathAlloc(io.io(), alloc) catch {
            return std.json.Stringify.valueAlloc(alloc, .{ .path = "", .exists = false }, .{});
        };
        defer alloc.free(exe);
        const dir = std.fs.path.dirname(exe) orelse "";
        const full = try std.fs.path.join(alloc, &.{ dir, "resources", rel });
        var exists = false;
        var rdir = std.Io.Dir.cwd();
        if (rdir.statFile(io.io(), full, .{})) |_| {
            exists = true;
        } else |_| {}
        return std.json.Stringify.valueAlloc(alloc, .{ .path = full, .exists = exists }, .{});
    }

    const p = a.path orelse return error.MissingPath;
    var value: []const u8 = "";
    if (eql(u8, a.action, "dirname")) {
        value = std.fs.path.dirname(p) orelse "";
    } else if (eql(u8, a.action, "basename")) {
        value = std.fs.path.basename(p);
    } else if (eql(u8, a.action, "extname")) {
        value = std.fs.path.extension(p);
    } else if (eql(u8, a.action, "normalize")) {
        const resolved = try std.fs.path.resolve(alloc, &.{p});
        defer alloc.free(resolved);
        return std.json.Stringify.valueAlloc(alloc, resolved, .{});
    } else {
        return error.UnknownPathAction;
    }
    return std.json.Stringify.valueAlloc(alloc, value, .{});
}

/// `window.zilt.log(level, message)`（v0.1.16）：前端日志汇入 Zig 日志。
fn logCmd(ctx: ipc.Context, a: Args) ![]u8 {
    const level = a.level orelse "info";
    const msg = a.message orelse a.text orelse "";
    if (std.mem.eql(u8, level, "debug")) {
        log.print("[fe:debug] {s}", .{msg});
    } else if (std.mem.eql(u8, level, "warn")) {
        log.print("[fe:warn] {s}", .{msg});
    } else if (std.mem.eql(u8, level, "error")) {
        log.print("[fe:error] {s}", .{msg});
    } else {
        log.print("[fe:info] {s}", .{msg});
    }
    return ok(ctx);
}

/// v0.11.5：运行时命令内省——返回后端装填的元数据 JSON（与 TS codegen 同源）。
fn commandsMetadataCmd(ctx: ipc.Context) ![]u8 {
    const meta = ctx.commands_metadata_json orelse return error.CommandsMetadataUnavailable;
    return ctx.allocator.dupe(u8, meta);
}

fn systemCmd(ctx: ipc.Context, method: []const u8, a: Args) ![]u8 {
    const req = try systemRequestFromArgs(method, a);
    const result = try ctx.systemRequest(req);
    return system_api.encodeResult(ctx.allocator, result);
}

// ---------------------------------------------------------------------------
// Tests (no platform calls; mock Context function pointers)
// ---------------------------------------------------------------------------

fn mockEmit(_: *anyopaque, _: u32, msg: []const u8) void {
    std.heap.page_allocator.free(msg);
}
fn mockQuit(_: *anyopaque, _: u8) void {}
var last_cmd: ?ipc.WindowCmd = null;
var last_window: u32 = 0;
fn mockWindow(_: *anyopaque, id: u32, cmd: ipc.WindowCmd) bool {
    last_cmd = cmd;
    last_window = id;
    return true;
}
fn mockSpawn(_: *anyopaque, _: ipc.WindowOptions) anyerror!?u32 {
    return 7;
}

fn mockSpawnFull(_: *anyopaque, _: ipc.WindowOptions) anyerror!?u32 {
    return error.WindowLimitReached;
}

fn mockSpawnBlocked(_: *anyopaque, _: ipc.WindowOptions) anyerror!?u32 {
    return null;
}

var last_system: ?system_api.Request = null;

fn mockSystem(_: *anyopaque, _: u32, alloc: std.mem.Allocator, req: system_api.Request) anyerror!system_api.Result {
    last_system = req;
    return switch (req) {
        .menu => |op| switch (op) {
            .list => .{ .json = try alloc.dupe(u8, "[]") },
            else => .{ .ok = true },
        },
        .info => .{ .json = try alloc.dupe(u8, "{}") },
        .autostart => .{ .state = .{ .enabled = false, .command = null } },
        else => .{ .ok = true },
    };
}

var last_plugins_action: [64]u8 = undefined;
var last_plugins_action_len: usize = 0;
var last_plugins_args: [512]u8 = undefined;
var last_plugins_args_len: usize = 0;

fn mockPlugins(_: *anyopaque, alloc: std.mem.Allocator, action: []const u8, args_json: ?[]const u8) anyerror![]u8 {
    last_plugins_action_len = @min(action.len, last_plugins_action.len);
    @memcpy(last_plugins_action[0..last_plugins_action_len], action[0..last_plugins_action_len]);
    last_plugins_args_len = 0;
    if (args_json) |args| {
        last_plugins_args_len = @min(args.len, last_plugins_args.len);
        @memcpy(last_plugins_args[0..last_plugins_args_len], args[0..last_plugins_args_len]);
    }
    return alloc.dupe(u8, "{}");
}

fn testContext(alloc: Allocator) ipc.Context {
    return .{
        .allocator = alloc,
        .msg_allocator = alloc,
        .backend = @ptrFromInt(0x1234),
        .window_id = 3,
        .emit_fn = mockEmit,
        .quit_fn = mockQuit,
        .window_fn = mockWindow,
        .spawn_window_fn = mockSpawn,
        .system_fn = mockSystem,
    };
}

test "v0.8.2: plugins builtin forwards settings and setSetting arguments" {
    const t = std.testing;
    var ctx = testContext(t.allocator);
    ctx.plugins_key_fn = mockPlugins;

    const settings = try dispatch(ctx, "__zilt.plugins", "{\"action\":\"settings\",\"name\":\"demo\"}");
    defer t.allocator.free(settings.?);
    try t.expectEqualStrings("{}", settings.?);
    try t.expectEqualStrings("settings", last_plugins_action[0..last_plugins_action_len]);
    try t.expectEqualStrings("{\"name\":\"demo\"}", last_plugins_args[0..last_plugins_args_len]);

    const set_setting = try dispatch(ctx, "__zilt.plugins",
        \\{"action":"setSetting","name":"demo","key":"theme","value":"\"dark\""}
    );
    defer t.allocator.free(set_setting.?);
    try t.expectEqualStrings("setSetting", last_plugins_action[0..last_plugins_action_len]);
    try t.expectEqualStrings("{\"name\":\"demo\",\"key\":\"theme\",\"value\":\"\\\"dark\\\"\"}", last_plugins_args[0..last_plugins_args_len]);

    try t.expectError(error.MissingName, dispatch(ctx, "__zilt.plugins", "{\"action\":\"settings\"}"));
    try t.expectError(error.MissingName, dispatch(ctx, "__zilt.plugins", "{\"action\":\"setSetting\",\"key\":\"theme\",\"value\":\"1\"}"));
    try t.expectError(error.MissingKey, dispatch(ctx, "__zilt.plugins", "{\"action\":\"setSetting\",\"name\":\"demo\",\"value\":\"1\"}"));
    try t.expectError(error.MissingValue, dispatch(ctx, "__zilt.plugins", "{\"action\":\"setSetting\",\"name\":\"demo\",\"key\":\"theme\"}"));
}

test "builtin method detection and unknown methods" {
    const t = std.testing;
    try t.expect(isBuiltin("__zilt.window"));
    try t.expect(!isBuiltin("greet"));
    try t.expectError(error.UnknownBuiltin, dispatch(testContext(t.allocator), "__zilt.nope", "{}"));
}

test "v0.11.5: commands.metadata returns backend metadata" {
    const t = std.testing;
    try t.expectError(error.CommandsMetadataUnavailable, dispatch(testContext(t.allocator), "__zilt.commands.metadata", "{}"));
    var ctx = testContext(t.allocator);
    ctx.commands_metadata_json = "{\"commands\":[],\"events\":[]}";
    const res = try dispatch(ctx, "__zilt.commands.metadata", "{}");
    defer t.allocator.free(res.?);
    try t.expectEqualStrings("{\"commands\":[],\"events\":[]}", res.?);
}

test "window action mapping covers the full JS surface" {
    const t = std.testing;
    const cases = [_]struct { action: []const u8, tag: []const u8 }{
        .{ .action = "close", .tag = "close" },
        .{ .action = "show", .tag = "show" },
        .{ .action = "hide", .tag = "hide" },
        .{ .action = "minimize", .tag = "minimize" },
        .{ .action = "maximize", .tag = "maximize" },
        .{ .action = "restore", .tag = "restore" },
        .{ .action = "focus", .tag = "focus" },
        .{ .action = "startDragging", .tag = "start_dragging" },
        .{ .action = "fullscreen", .tag = "fullscreen" },
        .{ .action = "alwaysOnTop", .tag = "always_on_top" },
        .{ .action = "skipTaskbar", .tag = "skip_taskbar" },
        .{ .action = "setTitle", .tag = "set_title" },
        .{ .action = "setSize", .tag = "size" },
        .{ .action = "setPosition", .tag = "position" },
    };
    for (cases) |c| {
        const a = Args{ .action = c.action, .title = "t", .width = 10, .height = 20, .x = 1, .y = 2 };
        const cmd = try windowCmdFromArgs(a, 3);
        try t.expectEqualStrings(c.tag, @tagName(std.meta.activeTag(cmd)));
    }
    try t.expectError(error.UnknownWindowAction, windowCmdFromArgs(.{ .action = "explode" }, 3));
    try t.expectError(error.MissingSize, windowCmdFromArgs(.{ .action = "setSize" }, 3));
}

test "window create and control dispatch through Context" {
    const t = std.testing;
    const created = try dispatch(testContext(t.allocator), "__zilt.window", "{\"action\":\"create\",\"title\":\"child\"}");
    defer t.allocator.free(created.?);
    try t.expectEqualStrings("{\"id\":7}", created.?);
    const applied = try dispatch(testContext(t.allocator), "__zilt.window", "{\"action\":\"minimize\",\"window_id\":9}");
    defer t.allocator.free(applied.?);
    try t.expectEqualStrings("true", applied.?);
    try t.expectEqual(@as(u32, 9), last_window);
    try t.expectEqualStrings("minimize", @tagName(std.meta.activeTag(last_cmd.?)));
}

test "v0.10.12: window.create 表满返回显式 WindowLimitReached，单 scene 拒绝仍为 id:null" {
    const t = std.testing;
    var full_ctx = testContext(t.allocator);
    full_ctx.spawn_window_fn = mockSpawnFull;
    try t.expectError(error.WindowLimitReached, dispatch(full_ctx, "__zilt.window", "{\"action\":\"create\"}"));

    var blocked_ctx = testContext(t.allocator);
    blocked_ctx.spawn_window_fn = mockSpawnBlocked;
    const blocked = try dispatch(blocked_ctx, "__zilt.window", "{\"action\":\"create\"}");
    defer t.allocator.free(blocked.?);
    try t.expectEqualStrings("{\"id\":null}", blocked.?);
}

test "webview request mapping and clipboard format mapping" {
    const t = std.testing;
    try t.expectEqualStrings("reload", @tagName(std.meta.activeTag(try requestFromArgs(.{ .action = "reload" }))));
    try t.expectEqualStrings("get_zoom", @tagName(std.meta.activeTag(try requestFromArgs(.{ .action = "getZoom" }))));
    try t.expectEqualStrings("zoom", @tagName(std.meta.activeTag(try requestFromArgs(.{ .action = "zoom", .zoom = 1.5 }))));
    try t.expectError(error.MissingZoom, requestFromArgs(.{ .action = "zoom" }));
    try t.expectError(error.UnknownWebViewAction, requestFromArgs(.{ .action = "bogus" }));
    try t.expectEqual(clipboard.Format.html, try formatFromName("html"));
    try t.expectError(error.UnknownClipboardFormat, formatFromName("bogus"));
}

test "v0.11.4: on_new_window hook 决策与子 webview 细粒度参数映射" {
    const t = std.testing;
    // webview.newWindowDecision（allow/block 别名；缺 rid / 未知决策显式报错）
    const deny = try requestFromArgs(.{ .action = "newWindowDecision", .rid = 7, .decision = "deny" });
    try t.expectEqual(@as(i64, 7), deny.new_window_decision.request_id);
    try t.expectEqual(webview.NewWindowDecision.deny, deny.new_window_decision.decision);
    const allow = try requestFromArgs(.{ .action = "newWindowDecision", .rid = 8, .decision = "allow" });
    try t.expectEqual(webview.NewWindowDecision.new_window, allow.new_window_decision.decision);
    const ext = try requestFromArgs(.{ .action = "newWindowDecision", .rid = 9, .decision = "EXTERNAL" });
    try t.expectEqual(webview.NewWindowDecision.external, ext.new_window_decision.decision);
    try t.expectError(error.MissingRid, requestFromArgs(.{ .action = "newWindowDecision", .decision = "deny" }));
    try t.expectError(error.UnknownNewWindowDecision, requestFromArgs(.{ .action = "newWindowDecision", .rid = 1, .decision = "bogus" }));

    // webviews.create：per-webview UA + 浏览器加速键（显式 false 必须原样保留）
    const created = try systemRequestFromArgs("__zilt.webviews", .{
        .action = "create",
        .url = "https://zilt.app/x.html",
        .user_agent = "ZiltChild/0.11.4",
        .browser_accelerators = false,
    });
    try t.expectEqualStrings("ZiltChild/0.11.4", created.webviews.create.user_agent.?);
    try t.expect(!created.webviews.create.browser_accelerators);
    const defaulted = try systemRequestFromArgs("__zilt.webviews", .{ .action = "create" });
    try t.expect(defaulted.webviews.create.browser_accelerators);

    // reparent / setUserAgent / setBrowserAccelerators / cdp
    const rep = try systemRequestFromArgs("__zilt.webviews", .{ .action = "reparent", .id = 3, .window_id = 2 });
    try t.expectEqual(@as(u32, 2), rep.webviews.reparent.window_id);
    const rep_dflt = try systemRequestFromArgs("__zilt.webviews", .{ .action = "reparent", .id = 3 });
    try t.expectEqual(@as(u32, 1), rep_dflt.webviews.reparent.window_id);
    const ua = try systemRequestFromArgs("__zilt.webviews", .{ .action = "setUserAgent", .id = 3, .user_agent = "ZiltChild2" });
    try t.expectEqualStrings("ZiltChild2", ua.webviews.set_user_agent.user_agent);
    const acc = try systemRequestFromArgs("__zilt.webviews", .{ .action = "setBrowserAccelerators", .id = 3, .enabled = false });
    try t.expect(!acc.webviews.set_browser_accelerators.enabled);
    const child_cdp = try systemRequestFromArgs("__zilt.webviews", .{
        .action = "cdp",
        .id = 3,
        .method = "Runtime.evaluate",
        .params_json = "{\"expression\":\"1+1\"}",
        .rid = 42,
    });
    try t.expectEqual(@as(i64, 42), child_cdp.webviews.cdp.rid);
    try t.expectEqualStrings("Runtime.evaluate", child_cdp.webviews.cdp.method);
    try t.expectError(error.MissingCdpMethod, systemRequestFromArgs("__zilt.webviews", .{ .action = "cdp", .id = 3, .rid = 1 }));
    try t.expectError(error.MissingRid, systemRequestFromArgs("__zilt.webviews", .{ .action = "cdp", .id = 3, .method = "x" }));
    try t.expectError(error.MissingId, systemRequestFromArgs("__zilt.webviews", .{ .action = "reparent" }));
}

test "clipboard JSON roundtrip for every format" {
    const t = std.testing;
    const cases = [_]clipboard.Data{
        .{ .text = "hello" },
        .{ .html = "<b>x</b>" },
        .{ .files = &.{"C:\\a.txt"} },
        .{ .image = .{ .width = 2, .height = 1, .rgba = &.{ 0, 0, 0, 0, 1, 2, 3, 4 } } },
    };
    for (cases) |data| {
        const json = try clipboardJson(t.allocator, data);
        defer t.allocator.free(json);
        const parsed = try std.json.parseFromSlice(std.json.Value, t.allocator, json, .{});
        defer parsed.deinit();
    }
    const owned = try t.allocator.dupe(u8, "text");
    freeClipboard(t.allocator, .{ .text = owned });
}

test "system method detection and request mapping" {
    const t = std.testing;
    try t.expect(isSystemMethod("__zilt.menu"));
    try t.expect(isSystemMethod("__zilt.taskbar"));
    try t.expect(!isSystemMethod("__zilt.window"));
    try t.expect(!isSystemMethod("greet"));

    const hk = try systemRequestFromArgs("__zilt.hotkey", .{ .action = "register", .path = "save", .accel = "Ctrl+S" });
    try t.expectEqualStrings("save", hk.hotkey.register.id);
    try t.expectEqualStrings("Ctrl+S", hk.hotkey.register.accel);

    const info = try systemRequestFromArgs("__zilt.system", .{ .action = "info", .kind = "monitors" });
    try t.expectEqual(system_api.InfoKind.monitors, info.info);

    const progress = try systemRequestFromArgs("__zilt.taskbar", .{ .action = "progress", .progress = 0.25, .kind = "paused" });
    try t.expectEqual(taskbar.ProgressState.paused, progress.taskbar.progress.state);
    try t.expect(progress.taskbar.progress.value.? == 0.25);

    const overlay_clear = try systemRequestFromArgs("__zilt.taskbar", .{ .action = "overlay" });
    try t.expect(overlay_clear.taskbar.overlay == null);

    const ap = try systemRequestFromArgs("__zilt.appearance", .{ .action = "apply", .dark_titlebar = true, .backdrop = "mica" });
    try t.expectEqual(true, ap.appearance.dark_titlebar.?);
    try t.expectEqual(theme.Backdrop.mica, ap.appearance.backdrop.?);

    const tray = try systemRequestFromArgs("__zilt.tray", .{ .action = "setClick", .click_left = "menu", .click_double = "toggle" });
    try t.expectEqual(system_api.ClickAction.show_menu, tray.tray.set_click.left);
    try t.expectEqual(system_api.ClickAction.toggle_window, tray.tray.set_click.double);

    const auto = try systemRequestFromArgs("__zilt.autostart", .{ .action = "toggle" });
    try t.expectEqual(system_api.AutostartOp.toggle, auto.autostart);

    try t.expectError(error.UnknownMenuAction, systemRequestFromArgs("__zilt.menu", .{ .action = "explode" }));
    const show = try systemRequestFromArgs("__zilt.menu", .{ .action = "show_menu", .x = 10, .y = 20 });
    try t.expectEqual(@as(i32, 10), show.menu.popup.x);
    try t.expectEqual(@as(i32, 20), show.menu.popup.y);
    const set_icon = try systemRequestFromArgs("__zilt.menu", .{ .action = "set", .path = "quit", .icon = "zilt:shield", .template_icon = true });
    try t.expectEqualStrings("zilt:shield", set_icon.menu.set.icon.?);
    try t.expectEqual(true, set_icon.menu.set.template_icon.?);
    try t.expectError(error.UnknownTaskbarAction, systemRequestFromArgs("__zilt.taskbar", .{ .action = "explode" }));
    try t.expectError(error.MissingAccel, systemRequestFromArgs("__zilt.hotkey", .{ .action = "register", .path = "x" }));
}

test "system dispatch goes through Context and encodes results" {
    const t = std.testing;
    const list = try dispatch(testContext(t.allocator), "__zilt.menu", "{\"action\":\"list\"}");
    defer t.allocator.free(list.?);
    try t.expectEqualStrings("[]", list.?);

    const state = try dispatch(testContext(t.allocator), "__zilt.autostart", "{\"action\":\"query\"}");
    defer t.allocator.free(state.?);
    try t.expect(std.mem.indexOf(u8, state.?, "\"enabled\":false") != null);

    const shell = try dispatch(testContext(t.allocator), "__zilt.shell", "{\"action\":\"openUrl\",\"url\":\"https://example.com\"}");
    defer t.allocator.free(shell.?);
    try t.expectEqualStrings("true", shell.?);
}

test "v0.3.3: 窗口体验包 II 动作映射（resize 拖拽/按钮状态/去抖/simple fullscreen）" {
    const testing = std.testing;
    // startResizeDragging
    const rd = try windowCmdFromArgs(.{ .action = "startResizeDragging", .cursor = "nw" }, 1);
    try testing.expectEqualStrings("nw", rd.resize_dragging);
    // 非法边名透传给后端（edgeHtFromName 拒绝 → applyWindowCmd false）；dispatch 层不报错
    const rd_bad = try windowCmdFromArgs(.{ .action = "startResizeDragging", .cursor = "xx" }, 1);
    try testing.expectEqualStrings("xx", rd_bad.resize_dragging);
    // setButtonState（null 全量 = 不修改也能构造）
    const bs = try windowCmdFromArgs(.{ .action = "setButtonState", .closable = false, .minimizable = true }, 1);
    try testing.expect(bs.button_state.closable == false);
    try testing.expect(bs.button_state.minimizable == true);
    try testing.expect(bs.button_state.maximizable == null);
    // setMoveDebounce
    const md = try windowCmdFromArgs(.{ .action = "setMoveDebounce", .move_debounce_ms = 120 }, 1);
    try testing.expectEqual(@as(u32, 120), md.move_debounce);
    // setSimpleFullscreen
    const sf = try windowCmdFromArgs(.{ .action = "setSimpleFullscreen", .enabled = false }, 1);
    try testing.expect(sf.simple_fullscreen == false);
}

test "v0.3.3: window.create 选项透传（体验包 II 字段进 WindowOptions）" {
    const testing = std.testing;
    // windowCmdFromArgs 之外的 create 分支需要 spawn 回调——这里验证 Args 字段存在与默认值
    const a = Args{ .action = "create" };
    try testing.expect(a.hide_on_focus_lost == null);
    try testing.expectEqual(@as(?u32, null), a.move_debounce_ms);
}

test "v0.3.14: 窗口收尾动作映射（center/toggle/resizable/decorated/destroy/screen/list）" {
    const testing = std.testing;
    const tag = std.meta.activeTag;
    try testing.expectEqual(ipc.WindowCmd.center, tag(try windowCmdFromArgs(.{ .action = "center" }, 1)));
    try testing.expectEqual(ipc.WindowCmd.toggle_maximize, tag(try windowCmdFromArgs(.{ .action = "toggleMaximize" }, 1)));
    const rs = try windowCmdFromArgs(.{ .action = "setResizable", .enabled = false }, 1);
    try testing.expect(rs.resizable == false);
    const rs_dflt = try windowCmdFromArgs(.{ .action = "setResizable" }, 1);
    try testing.expect(rs_dflt.resizable == true);
    const dc = try windowCmdFromArgs(.{ .action = "setDecorations", .enabled = false }, 1);
    try testing.expect(dc.decorated == false);
    try testing.expectEqual(ipc.WindowCmd.destroy_win, tag(try windowCmdFromArgs(.{ .action = "destroy" }, 1)));
    const sc = try windowCmdFromArgs(.{ .action = "setScreen", .screen = 2 }, 1);
    try testing.expectEqual(@as(u32, 2), sc.set_screen);
    const sc_dflt = try windowCmdFromArgs(.{ .action = "setScreen" }, 1);
    try testing.expectEqual(@as(u32, 0), sc_dflt.set_screen);
    try testing.expectEqual(ipc.WindowCmd.list, tag(try windowCmdFromArgs(.{ .action = "list" }, 1)));
    // 未知动作仍报错
    try testing.expectError(error.UnknownWindowAction, windowCmdFromArgs(.{ .action = "explode" }, 1));
}

test "v0.3.14: webview request 映射（devtools 枚举 + loadHTML）" {
    const testing = std.testing;
    try testing.expectEqual(webview.DevToolsOp.open, (try requestFromArgs(.{ .action = "devtools" })).devtools);
    try testing.expectEqual(webview.DevToolsOp.close, (try requestFromArgs(.{ .action = "closeDevtools" })).devtools);
    try testing.expectEqual(webview.DevToolsOp.state, (try requestFromArgs(.{ .action = "getDevtoolsState" })).devtools);
    const lh = try requestFromArgs(.{ .action = "loadHTML", .html = "<h1>hi</h1>" });
    try testing.expectEqualStrings("<h1>hi</h1>", lh.load_html);
    try testing.expectError(error.MissingHtml, requestFromArgs(.{ .action = "loadHTML" }));
}

test "v1.0.1-e: clearStorage partition 透传 + WindowOptions.partition 默认值" {
    const testing = std.testing;
    const cs = try requestFromArgs(.{ .action = "clearStorage", .partition = "login" });
    try testing.expect(cs.clear_storage.partition != null);
    try testing.expectEqualStrings("login", cs.clear_storage.partition.?);
    const cs_dflt = try requestFromArgs(.{ .action = "clearStorage" });
    try testing.expect(cs_dflt.clear_storage.partition == null);
    const wo = ipc.WindowOptions{};
    try testing.expect(wo.partition == null);
}

test "v0.3.15: webview request 映射（printToPdf/settingsProbe）" {
    const testing = std.testing;
    const pt = try requestFromArgs(.{ .action = "printToPdf", .path = "C:\\tmp\\a.pdf", .rid = 7 });
    try testing.expectEqualStrings("C:\\tmp\\a.pdf", pt.print_to_pdf.path);
    try testing.expectEqual(@as(i64, 7), pt.print_to_pdf.rid);
    try testing.expectError(error.MissingPath, requestFromArgs(.{ .action = "printToPdf" }));
    try testing.expectEqual(@as(std.meta.Tag(webview.Request), .settings_probe), std.meta.activeTag(try requestFromArgs(.{ .action = "settingsProbe" })));
}

test "v0.3.14: app builtin 动作名未知时明确报错" {
    const testing = std.testing;
    var dummy: u8 = 0;
    const ctx = ipc.Context{
        .allocator = testing.allocator,
        .msg_allocator = testing.allocator,
        .backend = @ptrCast(&dummy),
        .emit_fn = struct {
            fn f(_: *anyopaque, _: u32, _: []const u8) void {}
        }.f,
        .quit_fn = struct {
            fn f(_: *anyopaque, _: u8) void {}
        }.f,
    };
    try testing.expectError(error.UnknownAppAction, appCmd(ctx, .{ .action = "explode" }));
}

var captured_mobile_json: ?[]const u8 = null;

fn captureMobile(_: *anyopaque, _: u32, alloc: Allocator, _: []const u8, args_json: []const u8) anyerror![]u8 {
    captured_mobile_json = try alloc.dupe(u8, args_json);
    return alloc.dupe(u8, "{\"ok\":true}");
}

test "v0.10.9: mobile save/pickFolder/biometric 参数序列化" {
    const testing = std.testing;
    var dummy: u8 = 0;
    const ctx = ipc.Context{
        .allocator = testing.allocator,
        .msg_allocator = testing.allocator,
        .backend = @ptrCast(&dummy),
        .emit_fn = struct {
            fn f(_: *anyopaque, _: u32, _: []const u8) void {}
        }.f,
        .quit_fn = struct {
            fn f(_: *anyopaque, _: u8) void {}
        }.f,
        .mobile_fn = captureMobile,
    };
    if (captured_mobile_json) |old| {
        testing.allocator.free(old);
        captured_mobile_json = null;
    }
    const out = try mobileCmd(ctx, .{
        .action = "save",
        .path = "appData/a.txt",
        .suggested_name = "b.txt",
        .mime_type = "text/plain",
        .request_id = "r1",
    });
    defer testing.allocator.free(out);
    defer {
        if (captured_mobile_json) |captured| testing.allocator.free(captured);
        captured_mobile_json = null;
    }
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, captured_mobile_json.?, .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("save", parsed.value.object.get("action").?.string);
    try testing.expectEqualStrings("appData/a.txt", parsed.value.object.get("path").?.string);
    try testing.expectEqualStrings("b.txt", parsed.value.object.get("suggested_name").?.string);
    try testing.expectEqualStrings("text/plain", parsed.value.object.get("mime_type").?.string);
    try testing.expect(!parsed.value.object.get("allow_device_credential").?.bool);
}

test "v0.12.2: mobile dialog 参数序列化" {
    const testing = std.testing;
    var dummy: u8 = 0;
    const ctx = ipc.Context{
        .allocator = testing.allocator,
        .msg_allocator = testing.allocator,
        .backend = @ptrCast(&dummy),
        .emit_fn = struct {
            fn f(_: *anyopaque, _: u32, _: []const u8) void {}
        }.f,
        .quit_fn = struct {
            fn f(_: *anyopaque, _: u8) void {}
        }.f,
        .mobile_fn = captureMobile,
    };
    if (captured_mobile_json) |old| {
        testing.allocator.free(old);
        captured_mobile_json = null;
    }
    const out = try mobileCmd(ctx, .{
        .action = "dialog",
        .kind = "ask",
        .text = "Name?",
        .title = "Zilt",
        .request_id = "d1",
        .ok_text = "OK",
        .cancel_text = "Cancel",
        .default_value = "abc",
        .placeholder = "type",
        .required = true,
        .max_length = 32,
        .trim = true,
        .destructive = true,
    });
    defer testing.allocator.free(out);
    defer {
        if (captured_mobile_json) |captured| testing.allocator.free(captured);
        captured_mobile_json = null;
    }
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, captured_mobile_json.?, .{});
    defer parsed.deinit();
    const o = parsed.value.object;
    try testing.expectEqualStrings("dialog", o.get("action").?.string);
    try testing.expectEqualStrings("ask", o.get("kind").?.string);
    try testing.expectEqualStrings("Name?", o.get("text").?.string);
    try testing.expectEqualStrings("Zilt", o.get("title").?.string);
    try testing.expectEqualStrings("d1", o.get("request_id").?.string);
    try testing.expectEqualStrings("OK", o.get("ok_text").?.string);
    try testing.expectEqualStrings("Cancel", o.get("cancel_text").?.string);
    try testing.expectEqualStrings("abc", o.get("default_value").?.string);
    try testing.expectEqualStrings("type", o.get("placeholder").?.string);
    try testing.expect(o.get("required").?.bool);
    try testing.expectEqual(@as(i64, 32), o.get("max_length").?.integer);
    try testing.expect(o.get("trim").?.bool);
    try testing.expect(o.get("destructive").?.bool);
}

test "v0.3.6: SharedBuffer 确定性载荷与字节和（JS 侧同公式）" {
    const testing = std.testing;
    var buf: [8]u8 = undefined;
    const sum = fillBinaryPayload(&buf, 1);
    try testing.expectEqual(@as(u8, 0x5B), buf[0]); // seed = rid + 0x5A
    try testing.expectEqual(@as(u8, 0x7A), buf[1]); // +31
    var expect: u32 = 0;
    for (buf) |b| expect += b;
    try testing.expectEqual(expect, sum);

    // 相同入参 → 相同载荷（页面按 rid 重算 checksum 的前提）
    var buf2: [8]u8 = undefined;
    _ = fillBinaryPayload(&buf2, 1);
    try testing.expectEqualSlices(u8, &buf, &buf2);

    // 不同 rid → 不同载荷
    var buf3: [8]u8 = undefined;
    _ = fillBinaryPayload(&buf3, 2);
    try testing.expect(!std.mem.eql(u8, &buf, &buf3));
}
