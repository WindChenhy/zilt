//! IPC 协议层（平台无关）：JSON 消息协议、comptime 命令/事件分发、Context。
//!
//! 协议（v1）：
//!   JS→Zig  {"zilt":1,"kind":"invoke","id":N,"method":"greet","args":{...}}
//!           {"zilt":1,"kind":"event","name":"frontendLog","payload":{...}}
//!   Zig→JS  {"zilt":1,"kind":"resolve","id":N,"result":<json>}
//!           {"zilt":1,"kind":"reject","id":N,"error":"ErrorName"}
//!           {"zilt":1,"kind":"event","name":"tick","payload":{...}}
//!
//! 约定：用户在 Config.commands 定义 `pub fn 名字(ctx: Context, args: struct{...}) !结果`，
//! comptime 反射自动生成分发表与 TS 绑定（见 bindings.zig）。`zilt` 标记字段用于
//! 忽略页面上其他 postMessage 流量。

const std = @import("std");
const isolation = @import("isolation.zig");
const updater = @import("updater.zig");
const clipboard = @import("clipboard.zig");
const notification = @import("notification.zig");
const webview = @import("webview.zig");
pub const system_api = @import("system_api.zig");

pub const EvalCallback = @FieldType(webview.Completion, "callback");

// ---------------------------------------------------------------------------
// 原生对话框（平台后端实现；Context 暴露类型安全接口）
// ---------------------------------------------------------------------------

pub const MsgKind = enum { info, warning, err };
pub const MsgButtons = enum { ok, ok_cancel, yes_no };
pub const Button = enum { ok, cancel, yes, no };

pub const MessageBoxOptions = struct {
    text: []const u8,
    caption: []const u8 = "提示",
    kind: MsgKind = .info,
    buttons: MsgButtons = .ok,
};

pub const Filter = struct {
    /// 显示名（如 "文本文件"）
    name: []const u8,
    /// 模式（如 "*.txt"）
    pattern: []const u8,
};

pub const FileDialogOptions = struct {
    title: []const u8 = "",
    filters: []const Filter = &.{},
    default_name: []const u8 = "",
};

pub const FolderDialogOptions = struct {
    title: []const u8 = "选择文件夹",
};

pub const ColorDialogOptions = struct {
    title: []const u8 = "选择颜色",
    /// 初始颜色（0xRRGGBB）
    default_rgb: u32 = 0x3B82F6,
    /// 展开自定义颜色区
    full_open: bool = true,
};

pub const FontDialogOptions = struct {
    title: []const u8 = "选择字体",
    /// 初始颜色（0xRRGGBB；需 effects = true 才可见颜色下拉）
    color_rgb: u32 = 0x000000,
    effects: bool = true,
};

/// 字体选择结果。
pub const FontChoice = struct {
    name: []const u8,
    /// 点大小（1/10 磅为单位的 iPointSize / 10）
    size_points: i32,
    bold: bool,
    italic: bool,
    underline: bool,
    strikeout: bool,
    color_rgb: u32,
};

pub const DialogRequest = union(enum) {
    message_box: MessageBoxOptions,
    open_file: FileDialogOptions,
    save_file: FileDialogOptions,
    /// 文件夹选择（IFileDialog FOS_PICKFOLDERS；v0.1.5）
    pick_folder: FolderDialogOptions,
    /// 多选文件（FOS_ALLOWMULTISELECT；v0.1.5）
    pick_files: FileDialogOptions,
    /// 颜色选择（ChooseColorW；v0.1.5）
    pick_color: ColorDialogOptions,
    /// 字体选择（ChooseFontW；v0.1.5）
    pick_font: FontDialogOptions,
};

pub const DialogResponse = union(enum) {
    button: Button,
    path: ?[]u8,
    /// 多选文件（每个路径与外层切片均用请求的 allocator 分配）
    paths: ?[][]u8,
    /// RGB（0xRRGGBB）
    color: ?u32,
    font: ?FontChoice,
};

// ---------------------------------------------------------------------------
// 多窗口 / 窗口控制 / 剪贴板（平台后端实现；Context 暴露类型安全接口）
// ---------------------------------------------------------------------------

pub const WindowOptions = struct {
    label: ?[]const u8 = null,
    parent: ?u32 = null,
    modal: bool = false,
    child: bool = false,
    menu: ?[]const @import("config.zig").Config.MenuItem = null,
    state_key: ?[]const u8 = null,
    title: []const u8 = "Zilt Window",
    width: u32 = 900,
    height: u32 = 640,
    /// 完整 URL（如 "https://zilt.app/second.html"）；null = 应用主 URL
    url: ?[]const u8 = null,
    /// 初始位置（null = 系统默认）
    x: ?i32 = null,
    y: ?i32 = null,
    /// v0.3.14：创建即最大化（Wails StartState.Maximised / Tauri maximized）
    maximized: bool = false,
    /// v0.3.14：初始缩放（1.0 = 100%；Wails Zoom 选项；创建完成后应用）
    zoom: ?f64 = null,
    /// 创建时是否可见（false = 隐藏创建，后续 show）
    visible: bool = true,
    /// 是否可调整大小
    resizable: bool = true,
    /// 是否带原生标题栏/边框
    decorations: bool = true,
    /// WebView 背景透明（桌面透出）
    transparent: bool = false,
    /// 置顶
    always_on_top: bool = false,
    /// 从任务栏/Alt-Tab 隐藏
    skip_taskbar: bool = false,
    /// 最小/最大窗口尺寸（外层像素，null = 不限）
    min_width: ?u32 = null,
    min_height: ?u32 = null,
    max_width: ?u32 = null,
    max_height: ?u32 = null,
    /// WebView 默认背景色（0xRRGGBB；null = 白色）
    background_color: ?u32 = null,
    /// 关闭前发 windowCloseRequested，由前端调用 windowClose 才真正关闭
    /// v0.2.6：per-window 关闭请求事件（window.create({closeRequested: true})；
    /// null = 跟随 config.close_requested_event）
    close_requested_event: ?bool = null,
    /// 每窗口图标（资产路径；null = 应用默认图标）
    icon: ?[]const u8 = null,
    /// v0.1.23：本窗口专用代理（`127.0.0.1:7890` / `http://host:port`）。
    /// WebView2 的代理是 **Environment 级**选项，因此指定后该窗口会使用独立环境 +
    /// 独立 profile 目录（cookie/缓存不与其他窗口共享）。
    proxy: ?[]const u8 = null,
    /// v1.0.1-e：本窗口 WebView 数据分区名（`window.create({partition})`）。
    /// macOS / iOS：`WKWebsiteDataStore dataStoreForIdentifier:` 独立持久化存储
    /// （与无痕互斥，无痕优先）；`clearStorage({partition})` 删除该分区数据。
    /// Windows / Linux：窗口级分区 v1.0.1 未实装（子 webview `partition` 已支持）。
    partition: ?[]const u8 = null,
    /// v0.1.23：覆盖式标题栏（无原生标题栏，WebView 铺满窗口；前端用
    /// `data-zilt-drag-region` 拖动，窗口按钮用 window.minimize/maximize/close）。
    /// 四边仍可缩放（8px 命中区）。
    titlebar_overlay: bool = false,
    /// v0.1.24：本窗口 User-Agent（null = 用 config.webview.settings.user_agent）
    user_agent: ?[]const u8 = null,
    /// v0.3.2：无痕窗口（Win：InPrivate controller；Linux：ephemeral data manager）。
    /// Cookie/localStorage/缓存不落盘，窗口关闭即消失。
    incognito: bool = false,
    /// v0.3.12 A11：组合模式（CompositionController + DComp 视觉树；老运行时/
    /// DComp 失败自动回退 HWND 模式）。与无痕互斥时无痕优先（同 incognito 分派序）。
    composition: bool = false,
    // ---- v0.3.3：窗口体验包 II ----
    /// 窗口形状 mask（PNG 资产路径，alpha>阈值 → 区域外不响应/不渲染）。
    /// Win：SetWindowRgn；Linux：input+shape region。
    mask: ?[]const u8 = null,
    /// 失焦自动隐藏（托盘弹窗类窗口）
    hide_on_focus_lost: bool = false,
    /// Escape 键隐藏窗口
    hide_on_escape: bool = false,
    /// 窗口位置始终夹取在最近显示器工作区内
    prevent_overflow: bool = false,
    /// 标题栏双击行为（overlay 拖动区双击）：maximize（默认）/ none
    titlebar_double_click: ?bool = null,
    /// windowMoved 事件去抖毫秒（0 = 不去抖；拖动中合并、结束补发一次终值）
    move_debounce_ms: u32 = 0,
    /// 窗口级按键绑定（accel → 事件 id）；accel 语法同 config.hotkeys
    key_bindings: ?[]const @import("config.zig").Config.Hotkey = null,
    /// 每按钮状态（Win 实装：系统菜单项；GTK3 无 API 文档化 NotSupported）
    closable: ?bool = null,
    minimizable: ?bool = null,
    maximizable: ?bool = null,
    // ---- v0.4.0 H7/H8：每窗口拖放与 JS 开关 ----
    /// 每窗口拖放开关（Tauri dragDropEnabled 对齐；false = 不注册 OLE IDropTarget /
    /// 不挂 drag-dest——页面原生 drag 事件可用，dropFiles 事件不再产生）
    drag_drop: bool = true,
    /// 禁用 JS（Tauri with_javascript_disabled 对齐；kiosk/锁定用途）。
    /// 禁用后本窗口的 window.zilt 运行时不可用（与 Tauri 语义一致——文档化）
    javascript: bool = true,
    /// v0.4.2 H17：拖出常驻 drag source（opt-in；默认关——v0.1.12 决策的
    /// 可选反转）。启用后 runtime 注入 dragstart 桥（仅 uri-list 类拖拽），
    /// 页面发起的拖拽经 `dragStartUp {files}` 事件交给应用（ctx.startDrag
    /// 完成 OS 拖出）
    drag_source: bool = false,
};

/// v0.2.6：per-window `close_requested_event` 的两平台合并语义——
/// 显式 true/false 覆盖、null 跟随应用级 `config.close_requested_event`。
/// Windows（WM_CLOSE 分支）与 Linux（delete-event 分支）共用，单测锁定。
pub fn resolveCloseRequested(opt: ?bool, config_default: bool) bool {
    return opt orelse config_default;
}

/// v0.1.18：窗口光标形状（对齐 Tauri `CursorIcon` 的 Windows 子集）。
pub const CursorKind = enum {
    default,
    arrow,
    ibeam,
    crosshair,
    hand,
    wait,
    help,
    not_allowed,
    size_ns,
    size_ew,
    size_nwse,
    size_nesw,
    move,
    up_arrow,

    pub fn fromName(name: []const u8) ?CursorKind {
        const eql = std.ascii.eqlIgnoreCase;
        if (eql(name, "default") or eql(name, "arrow")) return .arrow;
        if (eql(name, "ibeam") or eql(name, "text")) return .ibeam;
        if (eql(name, "crosshair")) return .crosshair;
        if (eql(name, "hand") or eql(name, "pointer")) return .hand;
        if (eql(name, "wait") or eql(name, "progress")) return .wait;
        if (eql(name, "help")) return .help;
        if (eql(name, "not-allowed") or eql(name, "notallowed") or eql(name, "no")) return .not_allowed;
        if (eql(name, "size-ns") or eql(name, "ns-resize") or eql(name, "ns")) return .size_ns;
        if (eql(name, "size-ew") or eql(name, "ew-resize") or eql(name, "ew")) return .size_ew;
        if (eql(name, "size-nwse") or eql(name, "nwse-resize")) return .size_nwse;
        if (eql(name, "size-nesw") or eql(name, "nesw-resize")) return .size_nesw;
        if (eql(name, "move") or eql(name, "grabbing")) return .move;
        if (eql(name, "up-arrow") or eql(name, "uparrow")) return .up_arrow;
        return null;
    }
};

/// v0.1.18：每窗口外观覆盖（Win11 标题栏配色，颜色为 0xRRGGBB）。
pub const WindowTheme = struct {
    dark: ?bool = null,
    caption: ?u32 = null,
    text: ?u32 = null,
    border: ?u32 = null,
};

/// v0.1.18：运行时改尺寸约束（null = 不改；0 = 清除该约束）。
pub const WindowLimits = struct {
    min_width: ?u32 = null,
    min_height: ?u32 = null,
    max_width: ?u32 = null,
    max_height: ?u32 = null,
};

pub const WindowCmd = union(enum) {
    set_title: []const u8,
    minimize,
    maximize,
    restore,
    fullscreen: bool,
    size: struct { width: u32, height: u32 },
    position: struct { x: i32, y: i32 },
    show,
    hide,
    focus,
    close,
    start_dragging,
    always_on_top: bool,
    skip_taskbar: bool,
    // ---- v0.1.18：对齐 Tauri/Wails 的窗口精细控制 ----
    cursor: CursorKind,
    cursor_visible: bool,
    cursor_grab: bool,
    cursor_position: struct { x: i32, y: i32 },
    /// 鼠标事件穿透到下层窗口（WS_EX_LAYERED | WS_EX_TRANSPARENT）
    ignore_cursor: bool,
    /// 禁止截图/录屏捕获（SetWindowDisplayAffinity WDA_EXCLUDEFROMCAPTURE）
    content_protected: bool,
    /// DWM 边框阴影（对无边框窗口有效）
    shadow: bool,
    always_on_bottom: bool,
    /// 不参与激活（WS_EX_NOACTIVATE）
    focusable: bool,
    enabled: bool,
    theme: WindowTheme,
    limits: WindowLimits,
    /// 全屏到指定显示器（0 基索引，按 EnumDisplayMonitors 顺序）
    fullscreen_monitor: u32,
    /// 运行时替换窗口图标；null = 恢复应用默认图标
    icon: ?[]const u8,
    /// 查询窗口当前状态（JSON），用于调试与自动化断言
    state,
    // ---- v0.3.3：窗口体验包 II ----
    /// 从内容区拖拽调整窗口大小（edge: n/s/e/w/ne/nw/se/sw）
    resize_dragging: []const u8,
    /// simple fullscreen（borderless 全屏别名；语义同 fullscreen，命名对齐 Tauri）
    simple_fullscreen: bool,
    /// 运行时每按钮状态（null = 不修改）
    button_state: struct { closable: ?bool, minimizable: ?bool, maximizable: ?bool },
    /// windowMoved 去抖毫秒（运行时修改；0 = 关闭去抖）
    move_debounce: u32,
    // ---- v0.3.14：窗口 API 收尾（对齐 Wails/Tauri）----
    /// 居中到最近显示器工作区（Wails Center / Tauri center）
    center,
    /// 最大化切换（Wails ToggleMaximise / Tauri toggleMaximize）
    toggle_maximize,
    /// 运行时可缩放开关（Wails SetResizable / Tauri setResizable）
    resizable: bool,
    /// 运行时标题栏/边框开关（Wails SetFrameless / Tauri setDecorations）
    decorated: bool,
    /// 强制销毁（绕过 closeRequested 请求链；对齐 Tauri destroy）
    destroy_win,
    /// 移动窗口到指定显示器（保持尺寸；Wails SetScreen）
    set_screen: u32,
    /// 全部存活窗口的状态快照数组（Wails GetAll / Tauri getAll）
    list,
    /// v0.3.16 G21：全工作区可见（Tauri visibleOnAllWorkspaces；GTK sticky）。
    /// Windows 无原生对等（虚拟桌面 API 语义不同）→ no-op true 文档化。
    visible_on_all_workspaces: bool,
    /// v0.4.2 H16：reparent（Tauri unstable 语义对齐）——把本窗口的 WebView
    /// 挂到目标窗口（Win SetParent；GTK 容器重挂），目标 id 为新父
    reparent: u32,
};

/// window_query_fn 的哨兵：请求全部存活窗口的状态数组（list 语义；state 用具体 id）。
pub const WINDOW_LIST_ALL: u32 = 0xFFFF_FFFF;

// ---------------------------------------------------------------------------
// Context
// ---------------------------------------------------------------------------

/// 命令/事件处理器拿到的执行环境。
///
/// 两个分配器的契约：
///  - `allocator`：当前调用域（分发时是 per-message arena，响应发出后销毁）。
///  - `msg_allocator`：长生命周期分配器——emit 消息用它分配（可能比本次调用活得久，
///    需要跨线程 marshal），后端收到后用同一分配器释放。
///
/// emit 线程安全：平台后端负责把事件编排（marshal）到 UI 线程后再投递。
/// emit 默认发往 `window_id` 对应窗口（0 = 主窗口）；`emitTo` 可指定目标窗口。
pub const Context = struct {
    allocator: std.mem.Allocator,
    msg_allocator: std.mem.Allocator,
    backend: *anyopaque,
    /// 当前上下文所属窗口 id（0 = 主窗口/应用级）
    window_id: u32 = 0,
    /// v0.11.5：命令/事件内省元数据 JSON（`bindings.commandMetadataJson` 编译期生成，
    /// 后端装填；builtin `__zilt.commands.metadata` 原样返回）。null = 不可用。
    commands_metadata_json: ?[]const u8 = null,
    emit_fn: *const fn (backend: *anyopaque, window_id: u32, message_json: []const u8) void,
    quit_fn: *const fn (backend: *anyopaque, code: u8) void,
    /// 系统通知（由平台后端 marshal 到 UI 线程）。null = 未启用。
    notify_fn: ?*const fn (backend: *anyopaque, title: []const u8, body: []const u8) void = null,
    /// 原生对话框（UI 线程调用；模态会阻塞至用户关闭）。null = 不可用。
    dialog_fn: ?*const fn (backend: *anyopaque, alloc: std.mem.Allocator, req: DialogRequest) anyerror!DialogResponse = null,
    /// 自动更新器环境（config.update 存在时由后端组装）。null = 未配置。
    updater_env: ?updater.Env = null,
    /// 重启以应用已暂存的更新（v0.1.5：分离接力进程拉起新 exe 后退出）。null = 不可用。
    restart_fn: ?*const fn (backend: *anyopaque) void = null,
    /// 窗口控制（v0.1.6：跨线程安全 marshal 到 UI 线程）。null = 平台不支持。
    window_fn: ?*const fn (backend: *anyopaque, window_id: u32, cmd: WindowCmd) bool = null,
    /// v0.1.18：窗口状态查询（返回 allocator 分配的 JSON，所有权归调用方）。
    window_query_fn: ?*const fn (backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator) ?[]u8 = null,
    /// 新建窗口（返回新窗口 id；null = 平台不支持/已明确拒绝，如 iPhone 单 scene；
    /// 错误（如 `WindowLimitReached`）显式上抛给调用方——v0.10.12 不再静默丢表）。
    spawn_window_fn: ?*const fn (backend: *anyopaque, opts: WindowOptions) anyerror!?u32 = null,
    /// v0.7.0：进程外插件路由钩子（plugin_host.Host.invoke）。dispatch 未命中
    /// 应用命令时调用；返回 null = 非插件方法（继续 UnknownCommand 路径）。
    plugin_fn: ?*const fn (backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator, method: []const u8, args_json: []const u8) anyerror!?[]u8 = null,
    /// v0.9.3：移动端专属动作（`__zilt.mobile`：share / haptic）。
    /// action + args_json 原样透传给后端；null = 平台不支持（桌面端不实现）。
    mobile_fn: ?*const fn (backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator, action: []const u8, args_json: []const u8) anyerror![]u8 = null,
    /// v0.10.7：原生插件（iOS C 注册表 / Android Kotlin 注册表）
    native_plugin_fn: ?*const fn (backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator, action: []const u8, args_json: []const u8) anyerror![]u8 = null,
    /// v0.7.7/v0.8.1：插件运行时 API（`__zilt.plugins`：status/restart/permissions.*）。
    /// args_json 为动作参数对象（可能为 null）。返回 allocator 分配的 JSON。
    plugins_key_fn: ?*const fn (backend: *anyopaque, alloc: std.mem.Allocator, action: []const u8, args_json: ?[]const u8) anyerror![]u8 = null,
    /// v0.3.6：SharedBuffer 二进制通道（Zig→JS；ICoreWebView2_17::
    /// PostSharedBufferToScript）。additional_json 为 JS 侧
    /// `sharedbufferreceived` 事件 additionalData 的 JSON（如 {"rid":N}）。
    post_binary_fn: ?*const fn (backend: *anyopaque, window_id: u32, bytes: []const u8, additional_json: []const u8) anyerror!void = null,
    /// 剪贴板写文本（成功 true）。
    clipboard_write_fn: ?*const fn (backend: *anyopaque, text: []const u8) bool = null,
    /// 剪贴板读文本（调用方 allocator 分配；无文本 null）。
    clipboard_read_fn: ?*const fn (backend: *anyopaque, alloc: std.mem.Allocator) ?[]u8 = null,

    /// Returned clipboard data and JSON belong to the supplied allocator.
    clipboard_read_data_fn: ?*const fn (backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator, format: clipboard.Format) anyerror!?clipboard.Data = null,
    clipboard_write_data_fn: ?*const fn (backend: *anyopaque, window_id: u32, data: clipboard.Data) anyerror!void = null,
    start_drag_fn: ?*const fn (backend: *anyopaque, window_id: u32, files: []const []const u8) anyerror!void = null,
    notification_show_fn: ?*const fn (backend: *anyopaque, window_id: u32, options: notification.Options) anyerror!void = null,
    notification_update_fn: ?*const fn (backend: *anyopaque, window_id: u32, tag: []const u8, group: ?[]const u8, progress: notification.Progress) anyerror!void = null,
    notification_status_fn: ?*const fn (backend: *anyopaque, window_id: u32) anyerror!notification.Status = null,
    webview_request_fn: ?*const fn (backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator, request: webview.Request) anyerror![]u8 = null,
    /// Backend copies script before returning; completion JSON is borrowed.
    eval_async_fn: ?*const fn (backend: *anyopaque, window_id: u32, script: []const u8, completion: webview.Completion) anyerror!void = null,
    /// 系统能力统一通道（v0.1.13/v0.1.14）：菜单 / 托盘 / 快捷键 / 任务栏 /
    /// 系统信息 / Shell / 开机自启 / 窗口效果。null = 平台不支持。
    system_fn: ?*const fn (backend: *anyopaque, window_id: u32, alloc: std.mem.Allocator, req: system_api.Request) anyerror!system_api.Result = null,

    pub fn systemRequest(self: Context, req: system_api.Request) !system_api.Result {
        return (self.system_fn orelse return error.SystemNotAvailable)(self.backend, self.window_id, self.allocator, req);
    }

    pub fn clipboardRead(self: Context, format: clipboard.Format) !?clipboard.Data {
        return (self.clipboard_read_data_fn orelse return error.ClipboardNotAvailable)(self.backend, self.window_id, self.allocator, format);
    }

    pub fn clipboardWrite(self: Context, data: clipboard.Data) !void {
        return (self.clipboard_write_data_fn orelse return error.ClipboardNotAvailable)(self.backend, self.window_id, data);
    }

    pub fn startDrag(self: Context, files: []const []const u8) !void {
        return (self.start_drag_fn orelse return error.DragNotAvailable)(self.backend, self.window_id, files);
    }

    /// v0.9.3：移动端动作（返回 allocator 拥有的 JSON）。
    pub fn mobileAction(self: Context, action: []const u8, args_json: []const u8) ![]u8 {
        return (self.mobile_fn orelse return error.MobileNotAvailable)(self.backend, self.window_id, self.allocator, action, args_json);
    }

    pub fn nativePluginAction(self: Context, action: []const u8, args_json: []const u8) ![]u8 {
        return (self.native_plugin_fn orelse return error.NativePluginsNotAvailable)(self.backend, self.window_id, self.allocator, action, args_json);
    }

    pub fn notificationShow(self: Context, options: notification.Options) !void {
        return (self.notification_show_fn orelse return error.NotificationNotAvailable)(self.backend, self.window_id, options);
    }

    pub fn notificationUpdate(self: Context, tag: []const u8, group: ?[]const u8, progress: notification.Progress) !void {
        return (self.notification_update_fn orelse return error.NotificationNotAvailable)(self.backend, self.window_id, tag, group, progress);
    }

    pub fn notificationStatus(self: Context) !notification.Status {
        return (self.notification_status_fn orelse return error.NotificationNotAvailable)(self.backend, self.window_id);
    }

    /// Returns owned JSON. The backend may return WouldBlock on the UI thread.
    pub fn webviewRequest(self: Context, request: webview.Request) ![]u8 {
        return (self.webview_request_fn orelse return error.WebViewNotAvailable)(self.backend, self.window_id, self.allocator, request);
    }

    pub fn eval(self: Context, script: []const u8) ![]u8 {
        return self.webviewRequest(.{ .eval = .{ .script = script } });
    }

    /// If submission returns an error, no callback is owed. Otherwise completion
    /// runs exactly once (possibly inline), including action errors. Keep context
    /// alive until completion; its JSON is borrowed only for the callback.
    pub fn evalAsync(self: Context, script: []const u8, context: *anyopaque, completion: EvalCallback) !void {
        return (self.eval_async_fn orelse return error.WebViewNotAvailable)(self.backend, self.window_id, script, .{ .context = context, .callback = completion });
    }

    /// 发送系统通知（Windows: 托盘气球 → Toast）。
    pub fn notify(self: Context, title: []const u8, body: []const u8) void {
        if (self.notify_fn) |f| {
            f(self.backend, title, body);
        } else {
            std.log.warn("[zilt] notify ignored (tray not enabled in config)", .{});
        }
    }

    /// 消息框（模态）。返回用户点击的按钮。
    pub fn messageBox(self: Context, opts: MessageBoxOptions) anyerror!Button {
        const r = try (self.dialog_fn orelse return error.DialogNotAvailable)(self.backend, self.allocator, .{ .message_box = opts });
        return switch (r) {
            .button => |b| b,
            else => error.DialogNotAvailable,
        };
    }

    /// 打开文件对话框。取消返回 null（路径用传入的 allocator 分配）。
    pub fn openFile(self: Context, alloc: std.mem.Allocator, opts: FileDialogOptions) anyerror!?[]u8 {
        const r = try (self.dialog_fn orelse return error.DialogNotAvailable)(self.backend, alloc, .{ .open_file = opts });
        return switch (r) {
            .path => |p| p,
            else => error.DialogNotAvailable,
        };
    }

    /// 保存文件对话框（覆盖提示）。取消返回 null。
    pub fn saveFile(self: Context, alloc: std.mem.Allocator, opts: FileDialogOptions) anyerror!?[]u8 {
        const r = try (self.dialog_fn orelse return error.DialogNotAvailable)(self.backend, alloc, .{ .save_file = opts });
        return switch (r) {
            .path => |p| p,
            else => error.DialogNotAvailable,
        };
    }

    /// 选择文件夹（IFileDialog FOS_PICKFOLDERS；模态）。取消返回 null。
    pub fn pickFolder(self: Context, alloc: std.mem.Allocator, opts: FolderDialogOptions) anyerror!?[]u8 {
        const r = try (self.dialog_fn orelse return error.DialogNotAvailable)(self.backend, alloc, .{ .pick_folder = opts });
        return switch (r) {
            .path => |p| p,
            else => error.DialogNotAvailable,
        };
    }

    /// 多选文件（模态）。取消返回 null；路径按选择顺序排列。
    pub fn pickFiles(self: Context, alloc: std.mem.Allocator, opts: FileDialogOptions) anyerror!?[][]u8 {
        const r = try (self.dialog_fn orelse return error.DialogNotAvailable)(self.backend, alloc, .{ .pick_files = opts });
        return switch (r) {
            .paths => |ps| ps,
            else => error.DialogNotAvailable,
        };
    }

    /// 颜色选择（模态）。返回 0xRRGGBB；取消返回 null。
    pub fn pickColor(self: Context, opts: ColorDialogOptions) anyerror!?u32 {
        const r = try (self.dialog_fn orelse return error.DialogNotAvailable)(self.backend, self.allocator, .{ .pick_color = opts });
        return switch (r) {
            .color => |c| c,
            else => error.DialogNotAvailable,
        };
    }

    /// 字体选择（模态）。取消返回 null（字符串用传入的 allocator 分配）。
    pub fn pickFont(self: Context, alloc: std.mem.Allocator, opts: FontDialogOptions) anyerror!?FontChoice {
        const r = try (self.dialog_fn orelse return error.DialogNotAvailable)(self.backend, alloc, .{ .pick_font = opts });
        return switch (r) {
            .font => |f| f,
            else => error.DialogNotAvailable,
        };
    }

    /// 重启以应用已暂存的更新（stageUpdate 后调用；接力进程负责拉起新版本）。
    pub fn restartToApply(self: Context) void {
        if (self.restart_fn) |f| {
            f(self.backend);
        } else {
            std.log.warn("[zilt] restartToApply ignored (restart_fn not wired)", .{});
        }
    }

    // ---- 窗口控制（v0.1.6）----

    fn winCmd(self: Context, cmd: WindowCmd) bool {
        const f = self.window_fn orelse return false;
        return f(self.backend, self.window_id, cmd);
    }

    pub fn windowSetTitle(self: Context, title: []const u8) void {
        _ = self.winCmd(.{ .set_title = title });
    }
    pub fn windowMinimize(self: Context) void {
        _ = self.winCmd(.minimize);
    }
    pub fn windowMaximize(self: Context) void {
        _ = self.winCmd(.maximize);
    }
    pub fn windowRestore(self: Context) void {
        _ = self.winCmd(.restore);
    }
    pub fn windowSetFullscreen(self: Context, on: bool) void {
        _ = self.winCmd(.{ .fullscreen = on });
    }
    pub fn windowSetSize(self: Context, width: u32, height: u32) void {
        _ = self.winCmd(.{ .size = .{ .width = width, .height = height } });
    }
    pub fn windowSetPosition(self: Context, x: i32, y: i32) void {
        _ = self.winCmd(.{ .position = .{ .x = x, .y = y } });
    }
    pub fn windowShow(self: Context) void {
        _ = self.winCmd(.show);
    }
    pub fn windowHide(self: Context) void {
        _ = self.winCmd(.hide);
    }
    pub fn windowFocus(self: Context) void {
        _ = self.winCmd(.focus);
    }
    pub fn windowClose(self: Context) void {
        _ = self.winCmd(.close);
    }
    /// 拖动当前窗口（自定义标题栏用；阻塞到拖动结束）。
    pub fn windowStartDragging(self: Context) void {
        _ = self.winCmd(.start_dragging);
    }
    pub fn windowSetAlwaysOnTop(self: Context, on: bool) void {
        _ = self.winCmd(.{ .always_on_top = on });
    }
    pub fn windowSetSkipTaskbar(self: Context, skip: bool) void {
        _ = self.winCmd(.{ .skip_taskbar = skip });
    }

    /// 新建窗口（title/width/height/url）。失败返回 error.WindowCreateFailed。
    /// v0.3.6：SharedBuffer 二进制通道（Zig→JS）。未接线（headless/Linux）→ error。
    pub fn postBinary(self: Context, bytes: []const u8, additional_json: []const u8) !void {
        const f = self.post_binary_fn orelse return error.BinaryNotAvailable;
        try f(self.backend, self.window_id, bytes, additional_json);
    }

    pub fn newWindow(self: Context, opts: WindowOptions) !u32 {
        const f = self.spawn_window_fn orelse return error.WindowCreateFailed;
        const id = f(self.backend, opts) catch |err| switch (err) {
            // 表满显式错误原样上抛；其余后端失败归并 WindowCreateFailed（保持命令错误集稳定）
            error.WindowLimitReached => return error.WindowLimitReached,
            else => return error.WindowCreateFailed,
        };
        return id orelse error.WindowCreateFailed;
    }

    // ---- 剪贴板（v0.1.6；文本）----

    pub fn clipboardWriteText(self: Context, text: []const u8) !void {
        const f = self.clipboard_write_fn orelse return error.ClipboardNotAvailable;
        if (!f(self.backend, text)) return error.ClipboardWriteFailed;
    }

    /// 读剪贴板文本（调用方 allocator 分配）。无文本/不支持返回 null。
    pub fn clipboardReadText(self: Context, alloc: std.mem.Allocator) !?[]u8 {
        const f = self.clipboard_read_fn orelse return error.ClipboardNotAvailable;
        return f(self.backend, alloc);
    }

    /// 向前端发事件（payload 序列化为 JSON）。发往当前窗口。
    /// 注意：全程使用 msg_allocator——emit 可能发生在本次调用的 arena 销毁之后
    /// （如后台线程继续 emit）。
    pub fn emit(self: Context, name: []const u8, payload: anytype) void {
        self.emitTo(self.window_id, name, payload);
    }

    /// 向前端发事件（无 payload，当前窗口）。
    pub fn emitNull(self: Context, name: []const u8) void {
        self.emitToNull(self.window_id, name);
    }

    /// 向指定窗口发事件（window_id 0 = 主窗口）。
    pub fn emitTo(self: Context, window_id: u32, name: []const u8, payload: anytype) void {
        const payload_json = std.json.Stringify.valueAlloc(self.msg_allocator, payload, .{}) catch return;
        defer self.msg_allocator.free(payload_json);
        self.emitJsonTo(window_id, name, payload_json);
    }

    pub fn emitToNull(self: Context, window_id: u32, name: []const u8) void {
        self.emitJsonTo(window_id, name, "null");
    }

    pub fn emitJsonTo(self: Context, window_id: u32, name: []const u8, payload_json: []const u8) void {
        const msg = encodeEvent(self.msg_allocator, name, payload_json) catch return;
        self.emit_fn(self.backend, window_id, msg); // 所有权转移给后端（UI 线程用完用 msg_allocator 释放）
    }

    /// v0.1.19：流式通道——推送一段数据（data_json 必须是已序列化的 JSON 值）。
    /// 语义对齐 Tauri `Channel`：同一 id 内按 seq 有序，结束时 close（可带 error）。
    /// 传输仍走事件管道（窗口投递），**没有背压**——调用方需自行控制速率。
    pub fn channelSendJson(self: Context, id: u32, seq: u32, data_json: []const u8) void {
        const payload = std.fmt.allocPrint(self.msg_allocator, "{{\"id\":{d},\"seq\":{d},\"done\":false,\"data\":{s}}}", .{ id, seq, data_json }) catch return;
        defer self.msg_allocator.free(payload);
        self.emitJsonTo(self.window_id, "__zilt.channel", payload);
    }

    pub fn channelSend(self: Context, id: u32, seq: u32, data: anytype) void {
        const json = std.json.Stringify.valueAlloc(self.msg_allocator, data, .{}) catch return;
        defer self.msg_allocator.free(json);
        self.channelSendJson(id, seq, json);
    }

    pub fn channelSendText(self: Context, id: u32, seq: u32, text: []const u8) void {
        const json = std.json.Stringify.valueAlloc(self.msg_allocator, text, .{}) catch return;
        defer self.msg_allocator.free(json);
        self.channelSendJson(id, seq, json);
    }

    /// v0.3.16 G25：二进制帧推送（bytes → base64 + FNV-1a32 校验和；JS 侧
    /// binary 模式解回 Uint8Array 并验和）。单帧 ≤64KB（调用方分块）。
    pub fn channelSendBinary(self: Context, id: u32, seq: u32, bytes: []const u8) void {
        const enc = std.base64.standard.Encoder;
        const b64_len = enc.calcSize(bytes.len);
        const b64 = self.msg_allocator.alloc(u8, b64_len) catch return;
        defer self.msg_allocator.free(b64);
        _ = enc.encode(b64, bytes);
        const payload = std.fmt.allocPrint(self.msg_allocator, "{{\"id\":{d},\"seq\":{d},\"bin\":\"{s}\",\"sum\":{d}}}", .{
            id, seq, b64, channelChecksum(bytes),
        }) catch return;
        defer self.msg_allocator.free(payload);
        self.emitJsonTo(self.window_id, "__zilt.channel", payload);
    }

    pub fn channelClose(self: Context, id: u32, err: ?[]const u8) void {
        const err_json = if (err) |e|
            (std.json.Stringify.valueAlloc(self.msg_allocator, e, .{}) catch return)
        else
            (self.msg_allocator.dupe(u8, "null") catch return);
        defer self.msg_allocator.free(err_json);
        const payload = std.fmt.allocPrint(self.msg_allocator, "{{\"id\":{d},\"done\":true,\"err\":{s}}}", .{ id, err_json }) catch return;
        defer self.msg_allocator.free(payload);
        self.emitJsonTo(self.window_id, "__zilt.channel", payload);
    }

    /// v0.4.1 H4：通道背压 credit 补充（Wails Streams 语义对齐）。JS 侧
    /// `channel.create({maxInFlight: N})` 启用窗口：send() 返回 Promise，credit
    /// 耗尽时挂起；应用消费完 channelUp 帧后调用本方法（通常 n=1）补充——
    /// 窗口流动 = 端到端背压（消费方决定节奏）。未启用窗口的通道忽略 credit。
    pub fn channelCredit(self: Context, id: u32, n: u32) void {
        const payload = std.fmt.allocPrint(self.msg_allocator, "{{\"id\":{d},\"credit\":{d}}}", .{ id, n }) catch return;
        defer self.msg_allocator.free(payload);
        self.emitJsonTo(self.window_id, "__zilt.channel", payload);
    }

    /// v0.4.2 H15：计划通知（进程内 timer 调度器；OS 级 ScheduledToast 列
    /// stretch——R3 实验顺延）。到点触发 notify + `notificationScheduled`
    /// 事件（tag 匹配）。字符串跨线程复制，调度线程由首次 schedule 懒启动。
    pub fn scheduleNotification(self: Context, tag: []const u8, title: []const u8, body: []const u8, delay_ms: u32) void {
        const sched = @import("notify_sched.zig");
        sched.schedule(self, tag, title, body, delay_ms);
    }

    /// 请求退出应用（在 UI 线程的命令/事件回调内调用）。
    pub fn quit(self: Context, code: u8) void {
        self.quit_fn(self.backend, code);
    }
};

// ---------------------------------------------------------------------------
// 编码（Zig → JS）
// ---------------------------------------------------------------------------

/// v0.3.16 G25：通道二进制帧校验和（FNV-1a 32 位——JS 侧同构实现，纯函数）。
pub fn channelChecksum(bytes: []const u8) u32 {
    var h: u32 = 0x811C9DC5;
    for (bytes) |b| {
        h ^= b;
        h = h *% 0x01000193;
    }
    return h;
}

/// v0.3.16 G25：base64 → 字节（channelUp 帧解码；非法输入返回 null）。
pub fn channelDecodeBase64(alloc: std.mem.Allocator, b64: []const u8) ?[]u8 {
    const dec = std.base64.standard.Decoder;
    const n = dec.calcSizeForSlice(b64) catch return null;
    const out = alloc.alloc(u8, n) catch return null;
    dec.decode(out, b64) catch {
        alloc.free(out);
        return null;
    };
    return out;
}

test "channel checksum: FNV-1a32 已知值 + JS 同构语义" {
    try std.testing.expectEqual(@as(u32, 0x811C9DC5), channelChecksum(""));
    // FNV-1a("a") = 0xE40C292C（公开测试向量）
    try std.testing.expectEqual(@as(u32, 0xE40C292C), channelChecksum("a"));
    // FNV-1a("foobar") = 0xBF9CF968（公开测试向量）
    try std.testing.expectEqual(@as(u32, 0xBF9CF968), channelChecksum("foobar"));
}

test "channel binary decode: 往返 + 校验和 + 非法输入" {
    const alloc = std.testing.allocator;
    const payload = "binary payload with non-ascii bytes 255 0 7";
    const enc = std.base64.standard.Encoder;
    const b64 = try alloc.alloc(u8, enc.calcSize(payload.len));
    defer alloc.free(b64);
    _ = enc.encode(b64, payload);
    const decoded = channelDecodeBase64(alloc, b64) orelse return error.TestExpectedEqual;
    defer alloc.free(decoded);
    try std.testing.expectEqualSlices(u8, payload, decoded);
    try std.testing.expectEqual(channelChecksum(payload), channelChecksum(decoded));
    try std.testing.expect(channelDecodeBase64(alloc, "!!not-base64!!") == null);
}

/// JSON 字符串字面量转义（覆盖 " \ 与控制字符；输入按 UTF-8 原样透传）。
fn jsonEscape(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(alloc);
    try buf.append(alloc, '"');
    for (s) |c| {
        switch (c) {
            '"' => try buf.appendSlice(alloc, "\\\""),
            '\\' => try buf.appendSlice(alloc, "\\\\"),
            '\n' => try buf.appendSlice(alloc, "\\n"),
            '\r' => try buf.appendSlice(alloc, "\\r"),
            '\t' => try buf.appendSlice(alloc, "\\t"),
            else => {
                if (c < 0x20) {
                    try buf.print(alloc, "\\u{x:0>4}", .{c});
                } else {
                    try buf.append(alloc, c);
                }
            },
        }
    }
    try buf.append(alloc, '"');
    return buf.toOwnedSlice(alloc);
}

pub fn encodeResolve(alloc: std.mem.Allocator, id: u64, result_json: []const u8) ![]u8 {
    return std.fmt.allocPrint(alloc, "{{\"zilt\":1,\"kind\":\"resolve\",\"id\":{d},\"result\":{s}}}", .{ id, result_json });
}

pub fn encodeReject(alloc: std.mem.Allocator, id: u64, error_name: []const u8) ![]u8 {
    const name_json = try jsonEscape(alloc, error_name);
    defer alloc.free(name_json);
    return std.fmt.allocPrint(alloc, "{{\"zilt\":1,\"kind\":\"reject\",\"id\":{d},\"error\":{s}}}", .{ id, name_json });
}

pub fn encodeEvent(alloc: std.mem.Allocator, name: []const u8, payload_json: []const u8) ![]u8 {
    const name_json = try jsonEscape(alloc, name);
    defer alloc.free(name_json);
    return std.fmt.allocPrint(alloc, "{{\"zilt\":1,\"kind\":\"event\",\"name\":{s},\"payload\":{s}}}", .{ name_json, payload_json });
}

// ---------------------------------------------------------------------------
// 解码（JS → Zig）
// ---------------------------------------------------------------------------

/// v0.3.10 C2：密封字段（nonce/签名的 hex；method/args 保留明文——签名覆盖校验）
pub const Seal = struct { nonce_hex: []const u8, sig_hex: []const u8 };

pub const Message = union(enum) {
    /// seal != null = 到达时为密封形态（isolation 签名校验后放行）
    invoke: struct { id: u64, method: []const u8, args_json: []const u8, seal: ?Seal = null },
    event: struct { name: []const u8, payload_json: []const u8 },
    ignore,
};

/// 解码结果。字段字符串指向内部 arena，须在 deinit 前用完。
pub const Decoded = struct {
    arena: std.heap.ArenaAllocator,
    msg: Message,

    pub fn deinit(self: *Decoded) void {
        self.arena.deinit();
    }
};

pub fn decode(gpa: std.mem.Allocator, raw: []const u8) !Decoded {
    return decodeIsolated(gpa, raw, null);
}

/// v0.3.10 C2：isolation 解码（iso != null 时解封 sealed invoke）。
/// 启用 isolation 的 GUI 后端用它替代 decode；headless 保持明文 decode。
pub fn decodeIsolated(gpa: std.mem.Allocator, raw: []const u8, iso: ?isolation.Key) !Decoded {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();

    const v = std.json.parseFromSliceLeaky(std.json.Value, a, raw, .{}) catch return .{ .arena = arena, .msg = .ignore };
    if (v != .object) return .{ .arena = arena, .msg = .ignore };
    const obj = v.object;

    const tag = obj.get("zilt") orelse return .{ .arena = arena, .msg = .ignore };
    if (tag != .integer or tag.integer != 1) return .{ .arena = arena, .msg = .ignore };

    const kind = obj.get("kind") orelse return .{ .arena = arena, .msg = .ignore };
    if (kind != .string) return .{ .arena = arena, .msg = .ignore };

    if (std.mem.eql(u8, kind.string, "invoke")) {
        // v0.3.10 C2：密封形态（{id, method, args, sealed:{n,s}}——签名覆盖校验，
        // 验证与防重放在分发层（需要 ReplayCache））
        if (obj.get("sealed")) |sv| {
            if (iso == null) return .{ .arena = arena, .msg = .ignore };
            if (sv != .object) return .{ .arena = arena, .msg = .ignore };
            const n_v = sv.object.get("n") orelse return .{ .arena = arena, .msg = .ignore };
            const s_v = sv.object.get("s") orelse return .{ .arena = arena, .msg = .ignore };
            if (n_v != .string or s_v != .string) return .{ .arena = arena, .msg = .ignore };
            const id_v = obj.get("id") orelse return .{ .arena = arena, .msg = .ignore };
            if (id_v != .integer or id_v.integer < 0) return .{ .arena = arena, .msg = .ignore };
            const method_v = obj.get("method") orelse return .{ .arena = arena, .msg = .ignore };
            if (method_v != .string) return .{ .arena = arena, .msg = .ignore };
            const args_v = obj.get("args") orelse std.json.Value{ .null = {} };
            // v0.3.10 C2：args 规范化（键排序）——签名与分发共用同一形态
            //（jsc_value_to_json 不保留键序，规范化是跨引擎签名的唯一可靠基础）
            var args_buf: std.ArrayListUnmanaged(u8) = .empty;
            isolation.canonicalize(a, args_v, &args_buf) catch return .{ .arena = arena, .msg = .ignore };
            const args_json = args_buf.items;
            return .{ .arena = arena, .msg = .{ .invoke = .{
                .id = @intCast(id_v.integer),
                .method = method_v.string,
                .args_json = args_json,
                .seal = .{
                    .nonce_hex = a.dupe(u8, n_v.string) catch return .{ .arena = arena, .msg = .ignore },
                    .sig_hex = a.dupe(u8, s_v.string) catch return .{ .arena = arena, .msg = .ignore },
                },
            } } };
        }
        const id_v = obj.get("id") orelse return .{ .arena = arena, .msg = .ignore };
        if (id_v != .integer or id_v.integer < 0) return .{ .arena = arena, .msg = .ignore };
        const method_v = obj.get("method") orelse return .{ .arena = arena, .msg = .ignore };
        if (method_v != .string) return .{ .arena = arena, .msg = .ignore };
        const args_v = obj.get("args") orelse std.json.Value{ .null = {} };
        const args_json = std.json.Stringify.valueAlloc(a, args_v, .{}) catch return .{ .arena = arena, .msg = .ignore };
        return .{ .arena = arena, .msg = .{ .invoke = .{
            .id = @intCast(id_v.integer),
            .method = method_v.string,
            .args_json = args_json,
        } } };
    }

    if (std.mem.eql(u8, kind.string, "event")) {
        const name_v = obj.get("name") orelse return .{ .arena = arena, .msg = .ignore };
        if (name_v != .string) return .{ .arena = arena, .msg = .ignore };
        const payload_v = obj.get("payload") orelse std.json.Value{ .null = {} };
        const payload_json = std.json.Stringify.valueAlloc(a, payload_v, .{}) catch return .{ .arena = arena, .msg = .ignore };
        return .{ .arena = arena, .msg = .{ .event = .{ .name = name_v.string, .payload_json = payload_json } } };
    }

    return .{ .arena = arena, .msg = .ignore };
}

// ---------------------------------------------------------------------------
// comptime 命令表
// ---------------------------------------------------------------------------

pub const ContextType = Context;

/// 命令元数据（codegen 与运行时分发共用）。
pub const Meta = struct {
    name: []const u8,
    args: ?type, // null = 无参数
    result: type, // void 表示无返回（已剥掉 error union）
    /// v0.6.0：原始返回的错误集（null = 非 error union；anyerror 保持 anyerror）
    error_type: ?type = null,
};

fn fnMeta(comptime f: anytype) Meta {
    const info = @typeInfo(@TypeOf(f)).@"fn";
    const has_args = info.param_types.len == 2;
    return .{
        .name = "", // 由调用方填
        .args = if (has_args) info.param_types[1].? else null,
        .result = info.return_type.?,
    };
}

/// 命令命名空间里是否为可分发命令：普通 fn（带 ctx 参数）而非泛型函数。
/// 泛型 fn（含 comptime 参数）视为应用侧辅助类型函数（如信封构造器），
/// 不暴露为命令——避免 dispatch/绑定代码生成把它们当命令展开。
fn isCommandFn(comptime f: anytype) bool {
    const info = @typeInfo(@TypeOf(f));
    if (info != .@"fn") return false;
    // Zig 0.17：泛型函数（含 anytype/comptime 参数）由 is_generic 标记
    if (info.@"fn".is_generic) return false;
    return true;
}

/// 提取命令命名空间的全部元数据（跳过非函数 decl 与泛型函数）。
pub fn commandMetas(comptime Commands: type) []const Meta {
    const decl_names = @typeInfo(Commands).@"struct".decl_names;
    var count: usize = 0;
    for (decl_names) |name| {
        if (comptime isCommandFn(@field(Commands, name))) count += 1;
    }
    var metas: [count]Meta = undefined;
    var i: usize = 0;
    for (decl_names) |name| {
        const f = @field(Commands, name);
        if (comptime !isCommandFn(f)) continue;
        var m = fnMeta(f);
        m.name = name;
        // 剥掉 error union：result 存 payload 类型；error_type 保留错误集供绑定生成
        const r = m.result;
        m.error_type = switch (@typeInfo(r)) {
            .error_union => |eu| eu.error_set,
            else => null,
        };
        m.result = switch (@typeInfo(r)) {
            .error_union => |eu| eu.payload,
            else => r,
        };
        metas[i] = m;
        i += 1;
    }
    const frozen = metas;
    return &frozen;
}

fn makeHandler(comptime f: anytype) *const fn (Context, []const u8) anyerror![]u8 {
    const Impl = struct {
        fn run(ctx: Context, args_json: []const u8) anyerror![]u8 {
            const info = @typeInfo(@TypeOf(f)).@"fn";
            const has_args = info.param_types.len == 2;
            const R = info.return_type.?;
            const result_t = switch (@typeInfo(R)) {
                .error_union => |eu| eu.payload,
                else => R,
            };
            const is_err_union = @typeInfo(R) == .error_union;

            if (comptime !has_args) {
                if (comptime is_err_union) {
                    const r = try f(ctx);
                    return serializeResult(ctx, result_t, r);
                } else {
                    const r = f(ctx);
                    return serializeResult(ctx, result_t, r);
                }
            }
            const ArgsT = info.param_types[1].?;
            if (comptime ArgsT == void) {
                if (comptime is_err_union) {
                    const r = try f(ctx, {});
                    return serializeResult(ctx, result_t, r);
                } else {
                    const r = f(ctx, {});
                    return serializeResult(ctx, result_t, r);
                }
            }
            var parsed = try std.json.parseFromSlice(ArgsT, ctx.allocator, args_json, .{ .ignore_unknown_fields = true });
            defer parsed.deinit();
            if (comptime is_err_union) {
                const r = try f(ctx, parsed.value);
                return serializeResult(ctx, result_t, r);
            } else {
                const r = f(ctx, parsed.value);
                return serializeResult(ctx, result_t, r);
            }
        }

        fn serializeResult(ctx: Context, comptime RT: type, result: RT) ![]u8 {
            if (RT == void) return ctx.allocator.dupe(u8, "null");
            return std.json.Stringify.valueAlloc(ctx.allocator, result, .{});
        }
    };
    return &Impl.run;
}

/// 按方法名分发命令。未知命令返回 error.UnknownCommand。
pub fn dispatch(comptime Commands: type, ctx: Context, method: []const u8, args_json: []const u8) anyerror![]u8 {
    inline for (@typeInfo(Commands).@"struct".decl_names) |name| {
        const f = @field(Commands, name);
        if (comptime isCommandFn(f)) {
            if (std.mem.eql(u8, name, method)) return makeHandler(f)(ctx, args_json);
        }
    }
    // v0.7.0：进程外插件路由（`plugin.method`；未命中应用命令后尝试——
    // deny/白名单校验在 plugin_host 内三层收口）
    if (ctx.plugin_fn) |pf| {
        if (try pf(ctx.backend, ctx.window_id, ctx.allocator, method, args_json)) |result| return result;
    }
    return error.UnknownCommand;
}

fn makeEventHandler(comptime f: anytype) *const fn (Context, []const u8) anyerror!void {
    const Impl = struct {
        fn run(ctx: Context, payload_json: []const u8) anyerror!void {
            const info = @typeInfo(@TypeOf(f)).@"fn";
            const has_payload = info.param_types.len == 2;
            const R = info.return_type.?;
            const is_err_union = @typeInfo(R) == .error_union;

            if (comptime !has_payload) {
                if (comptime is_err_union) try f(ctx) else f(ctx);
                return;
            }
            const PT = info.param_types[1].?;
            if (comptime PT == void) {
                if (comptime is_err_union) try f(ctx, {}) else f(ctx, {});
                return;
            }
            var parsed = try std.json.parseFromSlice(PT, ctx.allocator, payload_json, .{ .ignore_unknown_fields = true });
            defer parsed.deinit();
            if (comptime is_err_union) try f(ctx, parsed.value) else f(ctx, parsed.value);
        }
    };
    return &Impl.run;
}

/// 按事件名分发 JS→Zig 事件；返回是否命中了处理器。
pub fn dispatchEvent(comptime Events: type, ctx: Context, name: []const u8, payload_json: []const u8) bool {
    inline for (@typeInfo(Events).@"struct".decl_names) |ename| {
        const f = @field(Events, ename);
        if (@typeInfo(@TypeOf(f)) == .@"fn" and std.mem.eql(u8, ename, name)) {
            makeEventHandler(f)(ctx, payload_json) catch |err| {
                std.log.warn("[zilt] event '{s}' handler failed: {s}", .{ name, @errorName(err) });
            };
            return true;
        }
    }
    return false;
}

/// v0.3.14 G6：windowCloseRequested 的 **Zig 侧取消钩子**（对齐 Wails `e.Cancel()` /
/// Tauri `prevent_close()`）。事件命名空间把 `windowCloseRequested` 声明为返回
/// `bool` 即启用：**true = 取消关闭（窗口保留）**，false = 走默认链路
/// （`close_requested_event` 配置时仍会询问前端）。返回 void 的声明维持原语义
/// （仅通知，不拦截）。comptime 门控：未启用时后端零开销。
pub fn closeRequestHooked(comptime Events: type) bool {
    inline for (@typeInfo(Events).@"struct".decl_names) |ename| {
        if (std.mem.eql(u8, ename, "windowCloseRequested")) {
            const info = @typeInfo(@TypeOf(@field(Events, ename)));
            if (info == .@"fn") {
                const ret = info.@"fn".return_type orelse void;
                return ret == bool;
            }
        }
    }
    return false;
}

/// 调用 bool 钩子并返回其结果；未启用时触发 void 事件（默认链路）并返回 null。
/// 启用时调用即代表「Zig 侧已处理」——后端不应再对该事件做 dispatchEvent
/// （避免同一次请求触发两次处理器）。
pub fn closeRequestCancelled(comptime Events: type, ctx: Context, payload_json: []const u8) ?bool {
    if (comptime !closeRequestHooked(Events)) {
        _ = dispatchEvent(Events, ctx, "windowCloseRequested", payload_json);
        return null;
    }
    inline for (@typeInfo(Events).@"struct".decl_names) |ename| {
        if (std.mem.eql(u8, ename, "windowCloseRequested")) {
            const f = @field(Events, ename);
            const info = @typeInfo(@TypeOf(f)).@"fn";
            const PT = if (info.param_types.len == 2) info.param_types[1].? else void;
            if (PT == void) {
                if (info.param_types.len == 2) {
                    if (@typeInfo(info.return_type.?) == .error_union) return f(ctx, {}) catch false;
                    return f(ctx, {});
                }
                if (@typeInfo(info.return_type.?) == .error_union) return f(ctx) catch false;
                return f(ctx);
            } else {
                var parsed = std.json.parseFromSlice(PT, ctx.allocator, payload_json, .{ .ignore_unknown_fields = true }) catch return null;
                defer parsed.deinit();
                if (@typeInfo(info.return_type.?) == .error_union) return f(ctx, parsed.value) catch false;
                return f(ctx, parsed.value);
            }
        }
    }
    return null;
}

test "closeRequestHooked: bool 声明启用、void 声明不启用" {
    const BoolEvents = struct {
        pub fn windowCloseRequested(ctx: Context, payload: struct { id: u32 }) bool {
            _ = ctx;
            return payload.id == 7;
        }
    };
    const VoidEvents = struct {
        pub fn windowCloseRequested(ctx: Context, payload: struct { id: u32 }) void {
            _ = ctx;
            _ = payload;
        }
    };
    const Empty = struct {};
    try testing.expect(closeRequestHooked(BoolEvents));
    try testing.expect(!closeRequestHooked(VoidEvents));
    try testing.expect(!closeRequestHooked(Empty));
}

test "closeRequestCancelled: bool 钩子返回其结果" {
    var dummy: u8 = 0;
    const BoolEvents = struct {
        pub fn windowCloseRequested(ctx: Context, payload: struct { id: u32 }) bool {
            _ = ctx;
            return payload.id == 7;
        }
    };
    const ctx = Context{
        .allocator = testing.allocator,
        .msg_allocator = testing.allocator,
        .backend = @ptrCast(&dummy),
        .emit_fn = testEmit,
        .quit_fn = testQuit,
    };
    try testing.expectEqual(true, closeRequestCancelled(BoolEvents, ctx, "{\"id\":7}").?);
    try testing.expectEqual(false, closeRequestCancelled(BoolEvents, ctx, "{\"id\":1}").?);
}

// ---------------------------------------------------------------------------
// 注入到页面的运行时（window.zilt）——命令无关，纯静态
// ---------------------------------------------------------------------------

const runtime_version = @import("version.zig").version;

/// 头/尾拆开只为把版本号拼进来——版本号只在 `version.zig` 维护，避免升版本漏改。
const runtime_js_head =
    \\(() => {
    \\  const resolvers = new Map();
    \\  const listeners = new Map();
    \\  let nextId = 1;
    \\  let httpSeq = 0;
    \\  let wsSeq = 0;
    \\  let webviewEvalSeq = 0;
    \\  let channelSeq = 0;
    \\  let cdpSeq = 0;
    \\  let childCdpSeq = 0;
    \\  let binarySeq = 0;
    \\  let pdfSeq = 0;
    \\  const webviewEvalWaiters = new Map();
    \\  const cdpWaiters = new Map();
    \\  const childCdpWaiters = new Map();
    \\  const pdfWaiters = new Map();
    \\  // v0.11.4：on_new_window 策略钩子（webview.new_window 事件 → 前端决策）
    \\  let newWindowHandler = null;
    \\  // SQL 参数编码：原生值 → Zig 侧 {kind:'text'|'int'|'real'|'nul', ...}
    \\  const ziltSqlParam = (v) => {
    \\    if (v === null || v === undefined) return { kind: 'nul' };
    \\    if (typeof v === 'number') return Number.isInteger(v) ? { kind: 'int', int: v } : { kind: 'real', real: v };
    \\    if (typeof v === 'string') return { kind: 'text', text: v };
    \\    if (typeof v === 'boolean') return { kind: 'int', int: v ? 1 : 0 };
    \\    if (v instanceof Date) return { kind: 'text', text: v.toISOString() };
    \\    return v;
    \\  };
    \\  // 传输层抽象（v0.2.0）：Windows/WebView2 与 Linux/WebKitGTK 两套，运行时择一。
    \\  //   Windows: window.chrome.webview.postMessage + 'message' 事件
    \\  //   Linux:   window.webkit.messageHandlers.zilt.postMessage；回程由后端
    \\  //            evaluate_javascript 调 window.__ziltDeliver(json)
    \\  // v0.3.13 F1b：server 模式浏览器端 shim——无 chrome/webkit transport 时
    \\  // （页面经 headless HTTP 服务 + 真浏览器加载）走 WebSocket transport：
    \\  // post → WS text 帧（就绪前排队）；入站帧 → deliver。isolation 密封为
    \\  // GUI 专属（浏览器端 ziltiso:// 不可导航——server 模式明文 invoke，
    \\  // 与 POST /zilt/ipc 同语义，文档化）。
    \\  const srvMode = !((window.chrome && window.chrome.webview) || (window.webkit && window.webkit.messageHandlers));
    \\  let wsSock = null;
    \\  const wsQueue = [];
    \\  if (srvMode && location.protocol.indexOf('http') === 0) {
    \\    const wsProto = location.protocol === 'https:' ? 'wss://' : 'ws://';
    \\    wsSock = new WebSocket(wsProto + location.host + '/zilt/ws');
    \\    wsSock.onmessage = (e) => { try { deliver(JSON.parse(e.data)); } catch (_) {} };
    \\    wsSock.onopen = () => {
    \\      while (wsQueue.length > 0 && wsSock.readyState === 1) wsSock.send(wsQueue.shift());
    \\    };
    \\  }
    \\  const post = (m) => {
    \\    if (window.chrome && window.chrome.webview) return window.chrome.webview.postMessage(m);
    \\    const h = window.webkit && window.webkit.messageHandlers;
    \\    if (h && h.zilt) return h.zilt.postMessage(m);
    \\    if (srvMode && wsSock) {
    \\      const s = JSON.stringify(m);
    \\      if (wsSock.readyState === 1) wsSock.send(s); else wsQueue.push(s);
    \\      return;
    \\    }
    \\    throw new Error('zilt: no IPC transport available');
    \\  };
    \\  const deliver = (m) => {
    \\    if (!m || m.zilt !== 1) return;
    \\    if (m.kind === 'resolve') {
    \\      const r = resolvers.get(m.id);
    \\      if (r) { resolvers.delete(m.id); r.resolve(m.result); }
    \\    } else if (m.kind === 'reject') {
    \\      const r = resolvers.get(m.id);
    \\      if (r) { resolvers.delete(m.id); r.reject(new Error(m.error)); }
    \\    } else if (m.kind === 'event') {
    \\      const ls = listeners.get(m.name);
    \\      if (ls) for (const cb of ls) { try { cb(m.payload); } catch (err) { console.error('[zilt] listener error', err); } }
    \\    }
    \\  };
    \\  if (window.chrome && window.chrome.webview) {
    \\    window.chrome.webview.addEventListener('message', (e) => deliver(e.data));
    \\  }
    \\  window.__ziltDeliver = deliver;
    \\  // v0.3.10 C2：isolation（`window.__ZILT_ISO__` = 随机 origin 隔离 iframe 的
    \\  // URL，由后端在启用 Config.isolation 时先于 runtime 注入）。invoke 先经
    \\  // postMessage 让持钥 iframe 做 WebCrypto AES-256-GCM 封装，再以 sealed
    \\  // 形态发给后端；跨源 iframe 的 key 页面脚本读不到（伪造调用无法产出合法
    \\  // 密文，Zig 侧明文 invoke 直接拒绝）。
    \\  const isoSrc = window.__ZILT_ISO__ || '';
    \\  const isoWaiters = new Map();
    \\  let isoSeq = 0;
    \\  if (isoSrc) {
    \\    window.addEventListener('message', (e) => {
    \\      const d = e.data || {};
    \\      if (d.ziltIso !== 1) return;
    \\      if (d.kind === 'ready') { isoReady = true; post({ zilt: 1, kind: 'event', name: 'frontendLog', payload: { msg: '[iso] iframe ready' } }); return; }
    \\      if (d.kind !== 'sealed') return;
    \\      if (d.dbg) post({ zilt: 1, kind: 'event', name: 'frontendLog', payload: { msg: '[iso] page msg: ' + d.dbg } });
    \\      const w = isoWaiters.get(d.reqId);
    \\      if (w) { isoWaiters.delete(d.reqId); w(d.sealed, d.error); }
    \\    });
    \\    const mountIso = () => {
    \\      if (document.querySelector('iframe[data-zilt-iso]')) return;
    \\      const f = document.createElement('iframe');
    \\      f.src = isoSrc;
    \\      f.style.display = 'none';
    \\      f.setAttribute('data-zilt-iso', '1');
    \\      document.body.appendChild(f);
    \\    };
    \\    if (document.readyState === 'loading') {
    \\      document.addEventListener('DOMContentLoaded', mountIso);
    \\    } else { mountIso(); }
    \\  }
    \\  let isoReady = false; // iframe 页脚本就绪（ready ping）
    \\  const isoSeal = (method, args) => new Promise((resolve) => {
    \\    if (!isoSrc) return resolve(null);
    \\    const reqId = ++isoSeq;
    \\    let done = false;
    \\    const finish = (v) => { if (!done) { done = true; clearTimeout(timer); isoWaiters.delete(reqId); resolve(v); } };
    \\    const timer = setTimeout(() => finish(null), 5000);
    \\    isoWaiters.set(reqId, (sealed, error) => {
    \\      if (!sealed && error) { setTimeout(send, 25); return; } // iframe 密钥未就绪 → 重试（总时限内）
    \\      finish(sealed || null);
    \\    });
    \\    // 重发直到回复（iframe 页加载期间 postMessage 会丢——ready 前/首次送达前
    \\    // 必须重试；done 后 no-op）
    \\    const send = () => {
    \\      if (done) return;
    \\      const f = document.querySelector('iframe[data-zilt-iso]');
    \\      if (f && f.contentWindow && isoReady) f.contentWindow.postMessage({ ziltIso: 1, kind: 'seal', reqId, method, args }, '*');
    \\      setTimeout(send, 30);
    \\    };
    \\    send();
    \\  });
    \\  const evalWaiters = new Map();
    \\  let evalId = 1;
    \\  const builtin = (method, args) => window.zilt.invoke(method, args ?? {});
    \\  // v1.x 插件平台统一调用路由：仅当后端未命中（UnknownCommand）且方法名严格为
    \\  // <plugin>.<command> 时，才在原生插件表中查找同名插件并透明转发；其余一律原样 reject。
    \\  // 首段正则不含下划线，因此 `__zilt.*` 内置调用永不进入 fallback（杜绝递归）。
    \\  const matchPluginInvoke = (method, err) => {
    \\    if (!err || err.message !== 'UnknownCommand') return null;
    \\    if (typeof method !== 'string') return null;
    \\    const m = /^([a-z][a-z0-9-]{0,31})\.([A-Za-z0-9_-]{1,64})$/.exec(method);
    \\    return m ? { plugin: m[1], command: m[2] } : null;
    \\  };
    \\  const runNativeFallback = (target, args, resolve, reject, origErr) => {
    \\    let listP;
    \\    try {
    \\      listP = builtin('__zilt.nativePlugins', { action: 'list' });
    \\    } catch (_) {
    \\      reject(origErr);
    \\      return;
    \\    }
    \\    Promise.resolve(listP).then((raw) => {
    \\      let list = raw;
    \\      if (typeof raw === 'string') {
    \\        try { list = JSON.parse(raw); } catch (_) { list = []; }
    \\      }
    \\      if (!Array.isArray(list)) { reject(origErr); return; }
    \\      const item = list.find((it) => it && it.name === target.plugin);
    \\      if (!item) { reject(origErr); return; }
    \\      let cmds = item.commands;
    \\      if (typeof cmds === 'string') {
    \\        try { cmds = JSON.parse(cmds); } catch (_) { cmds = []; }
    \\      }
    \\      const hasCmd = Array.isArray(cmds) && cmds.some((c) => (typeof c === 'string' ? c : (c && c.name)) === target.command);
    \\      if (!hasCmd || !window.zilt.nativePlugins || typeof window.zilt.nativePlugins.invoke !== 'function') {
    \\        reject(origErr);
    \\        return;
    \\      }
    \\      Promise.resolve(window.zilt.nativePlugins.invoke(target.plugin, target.command, args)).then(resolve, reject);
    \\    }, () => reject(origErr));
    \\  };
    \\  const winApi = (action, extra) => builtin('__zilt.window', Object.assign({ action }, extra ?? {}));
    \\  // v0.12.2：移动端异步消息对话框公共请求（结果经 mobileDialog 事件配对；
    \\  // 参数非法 / 无宿主在 catch 中显式返回 {ok:false,error}，不让 Promise 悬空）。
    \\  const mobileDialogErrorName = (e) => {
    \\    const s = String(e);
    \\    return s.indexOf('Error: ') === 0 ? s.slice(7) : s;
    \\  };
    \\  const mobileDialogRequest = (kind, fields) => new Promise((resolve) => {
    \\    const requestId = 'dlg-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\    let done = false;
    \\    const finish = (v) => {
    \\      if (done) return;
    \\      done = true;
    \\      off();
    \\      resolve(v);
    \\    };
    \\    const off = window.zilt.on('mobileDialog', (p) => {
    \\      if (!p || p.requestId !== requestId) return;
    \\      finish(p);
    \\    });
    \\    builtin('__zilt.mobile', Object.assign({ action: 'dialog', kind, request_id: requestId }, fields)).catch((e) => {
    \\      finish({
    \\        requestId, ok: false, action: kind, confirmed: false, cancelled: false, value: '',
    \\        error: mobileDialogErrorName(e),
    \\      });
    \\    });
    \\  });
    \\  // ---- v0.6.2 WML：声明式 HTML 绑定（opt-in；规格见 docs/WML.md）----
    \\  // 语义对齐 Wails WML（wml-event / wml-window / wml-target-window / wml-openurl /
    \\  // wml-confirm），属性名统一走框架既有的 data-zilt-* 前缀。与 Wails 的差别是
    \\  // **委托分发**：enable() 只挂一个 document 级 click，动态插入的元素无需 reload
    \\  //（reload 保留为 API 对齐，通常不必调用）。不做 if/for/双向绑定——那是前端框架
    \\  // 的职责，WML 只把「点击 → 原生动作」这条样板消掉。
    \\  const WML_SEL = '[data-zilt-event],[data-zilt-window],[data-zilt-openurl]';
    \\  const WML_ACTIONS = {
    \\    close: (id) => winApi('close', { window_id: id }),
    \\    minimize: (id) => winApi('minimize', { window_id: id }),
    \\    maximize: (id) => winApi('maximize', { window_id: id }),
    \\    unmaximize: (id) => winApi('restore', { window_id: id }),
    \\    restore: (id) => winApi('restore', { window_id: id }),
    \\    toggleMaximize: (id) => winApi('toggleMaximize', { window_id: id }),
    \\    fullscreen: (id) => winApi('fullscreen', { enabled: true, window_id: id }),
    \\    unfullscreen: (id) => winApi('fullscreen', { enabled: false, window_id: id }),
    \\    center: (id) => winApi('center', { window_id: id }),
    \\    hide: (id) => winApi('hide', { window_id: id }),
    \\    show: (id) => winApi('show', { window_id: id }),
    \\    focus: (id) => winApi('focus', { window_id: id }),
    \\  };
    \\  let wmlEnabled = false;
    \\  let wmlHandler = null;
    \\  const wmlTarget = (el) => {
    \\    const raw = el.getAttribute('data-zilt-target-window');
    \\    if (raw === null || raw === '') return undefined;
    \\    const n = Number(raw);
    \\    return Number.isFinite(n) ? n : undefined;
    \\  };
    \\  const wmlDetail = (el) => ({
    \\    id: el.id || null,
    \\    value: typeof el.value === 'string' ? el.value : null,
    \\    checked: typeof el.checked === 'boolean' ? el.checked : undefined,
    \\  });
    \\  const wmlRun = async (el) => {
    \\    const ask = el.getAttribute('data-zilt-confirm');
    \\    if (ask !== null) {
    \\      const r = await window.zilt.dialog.messageBox({
    \\        action: 'messageBox', kind: 'question', buttons: 'ok_cancel', text: ask, caption: '确认',
    \\      }).catch(() => 'cancel');
    \\      if (r !== 'ok' && r !== 'yes') return false;
    \\    }
    \\    const ev = el.getAttribute('data-zilt-event');
    \\    if (ev) window.zilt.emit(ev, wmlDetail(el));
    \\    const url = el.getAttribute('data-zilt-openurl');
    \\    if (url) await window.zilt.shell.openUrl(url);
    \\    const act = el.getAttribute('data-zilt-window');
    \\    if (act) {
    \\      const fn = WML_ACTIONS[act];
    \\      if (!fn) throw new Error('unknown data-zilt-window action: ' + act);
    \\      await fn(wmlTarget(el));
    \\    }
    \\    return true;
    \\  };
    \\  const wmlClick = (e) => {
    \\    if (e.button !== 0 || e.defaultPrevented) return;
    \\    const t = e.target;
    \\    const el = t && t.closest ? t.closest(WML_SEL) : null;
    \\    if (!el) return;
    \\    // 链接/按钮默认行为让位给绑定；busy 标记防重复点击（confirm 是模态异步）
    \\    e.preventDefault();
    \\    if (el.getAttribute('data-zilt-busy') === '1') return;
    \\    el.setAttribute('data-zilt-busy', '1');
    \\    Promise.resolve()
    \\      .then(() => wmlRun(el))
    \\      .catch((err) => {
    \\        try { console.warn('[zilt:wml]', err && err.message ? err.message : err); } catch (_) {}
    \\      })
    \\      .then(() => { try { el.removeAttribute('data-zilt-busy'); } catch (_) {} });
    \\  };
    \\  const wmlApi = {
    \\    get enabled() { return wmlEnabled; },
    \\    // 返回当前命中的元素数（信息性；委托分发不依赖它）
    \\    enable: () => {
    \\      if (wmlEnabled) return 0;
    \\      wmlEnabled = true;
    \\      wmlHandler = wmlClick;
    \\      document.addEventListener('click', wmlHandler);
    \\      try { return document.querySelectorAll(WML_SEL).length; } catch (_) { return 0; }
    \\    },
    \\    reload: () => {
    \\      wmlApi.disable();
    \\      return wmlApi.enable();
    \\    },
    \\    disable: () => {
    \\      if (!wmlEnabled) return;
    \\      wmlEnabled = false;
    \\      try { document.removeEventListener('click', wmlHandler); } catch (_) {}
    \\      wmlHandler = null;
    \\    },
    \\  };
    \\  // opt-in 二式：<html data-zilt-wml> 在 DOM 就绪后自动启用；否则显式
    \\  // window.zilt.wml.enable()。默认关闭——不改变既有页面的点击语义。
    \\  try {
    \\    const html = document.documentElement;
    \\    if (html && html.hasAttribute('data-zilt-wml')) {
    \\      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', () => wmlApi.enable(), { once: true });
    \\      else wmlApi.enable();
    \\    }
    \\  } catch (_) {}
    \\  window.zilt = {
    \\    invoke: (method, args) => new Promise((resolve, reject) => {
    \\      const id = nextId++;
    \\      const onReject = (err) => {
    \\        const target = matchPluginInvoke(method, err);
    \\        if (!target) { reject(err); return; }
    \\        runNativeFallback(target, args, resolve, reject, err);
    \\      };
    \\      resolvers.set(id, { resolve, reject: onReject });
    \\      if (isoSrc) {
    \\        // isolation：等签名（iframe 未挂载就绪时 isoSeal 自旋重试），{n,s} 随 invoke 发出
    \\        isoSeal(method, args ?? {}).then((sealed) => {
    \\          if (sealed) post({ zilt: 1, kind: 'invoke', id, method, args: args ?? {}, sealed });
    \\          else { post({ zilt: 1, kind: 'event', name: 'frontendLog', payload: { msg: '[iso] seal failed -> plaintext (will be rejected)' } }); post({ zilt: 1, kind: 'invoke', id, method, args: args ?? {} }); }
    \\        });
    \\      } else {
    \\        post({ zilt: 1, kind: 'invoke', id, method, args: args ?? {} });
    \\      }
    \\    }),
    \\    emit: (name, payload) => post({ zilt: 1, kind: 'event', name, payload: payload ?? null }),
    \\    on: (name, cb) => {
    \\      const ls = listeners.get(name) ?? [];
    \\      ls.push(cb);
    \\      listeners.set(name, ls);
    \\      // 返回取消函数：一次性请求（如 http）必须能摘掉自己的监听，否则会累积
    \\      return () => {
    \\        const cur = listeners.get(name);
    \\        if (!cur) return;
    \\        const i = cur.indexOf(cb);
    \\        if (i >= 0) cur.splice(i, 1);
    \\      };
    \\    },
    \\    startDragging: () => builtin('__zilt.startDragging', {}),
    \\    // v0.6.2 WML：声明式 HTML 绑定（opt-in）
    \\    wml: wmlApi,
    \\    // v0.11.5：运行时命令内省（与 TS codegen 同源）
    \\    commands: {
    \\      metadata: () => builtin('__zilt.commands.metadata', {}),
    \\    },
    \\    // v0.1.11: window.zilt.window
    \\    window: {
    \\      create: (opts) => {
    \\        const o = Object.assign({}, opts ?? {});
    \\        // v0.1.24: userAgent → user_agent（Zig 侧 snake_case）
    \\        if (o.userAgent !== undefined) o.user_agent = o.userAgent;
    \\        // v0.2.1: stateKey → state_key（窗口状态持久化键）
    \\        if (o.stateKey !== undefined) o.state_key = o.stateKey;
    \\        if (o.closeRequested !== undefined) o.close_requested_event = o.closeRequested;
    \\        // v0.3.0: titlebarOverlay → titlebar_overlay / backgroundColor → background_color
    \\        if (o.titlebarOverlay !== undefined) o.titlebar_overlay = o.titlebarOverlay;
    \\        if (o.backgroundColor !== undefined) o.background_color = o.backgroundColor;
    \\        // v0.3.3: 窗口体验包 II 的 camelCase → snake_case 映射
    \\        if (o.hideOnFocusLost !== undefined) o.hide_on_focus_lost = o.hideOnFocusLost;
    \\        if (o.hideOnEscape !== undefined) o.hide_on_escape = o.hideOnEscape;
    \\        if (o.preventOverflow !== undefined) o.prevent_overflow = o.preventOverflow;
    \\        if (o.titlebarDoubleClick !== undefined) o.titlebar_double_click = o.titlebarDoubleClick;
    \\        if (o.moveDebounceMs !== undefined) o.move_debounce_ms = o.moveDebounceMs;
    \\        if (o.keyBindings !== undefined) o.key_bindings = o.keyBindings;
    \\        // v0.4.0: dragDrop → drag_drop（javascript 两端同名无需映射）
    \\        if (o.dragDrop !== undefined) o.drag_drop = o.dragDrop;
    \\        // v0.4.2: dragSource → drag_source
    \\        if (o.dragSource !== undefined) o.drag_source = o.dragSource;
    \\        return winApi('create', o);
    \\      },
    \\      close: (id) => winApi('close', { window_id: id }),
    \\      show: (id) => winApi('show', { window_id: id }),
    \\      hide: (id) => winApi('hide', { window_id: id }),
    \\      minimize: (id) => winApi('minimize', { window_id: id }),
    \\      maximize: (id) => winApi('maximize', { window_id: id }),
    \\      restore: (id) => winApi('restore', { window_id: id }),
    \\      fullscreen: (enabled, id) => winApi('fullscreen', { enabled, window_id: id }),
    \\      setSize: (width, height, id) => winApi('setSize', { width, height, window_id: id }),
    \\      setPosition: (x, y, id) => winApi('setPosition', { x, y, window_id: id }),
    \\      setTitle: (title, id) => winApi('setTitle', { title, window_id: id }),
    \\      alwaysOnTop: (enabled, id) => winApi('alwaysOnTop', { enabled, window_id: id }),
    \\      skipTaskbar: (enabled, id) => winApi('skipTaskbar', { enabled, window_id: id }),
    \\      focus: (id) => winApi('focus', { window_id: id }),
    \\      startDragging: (id) => winApi('startDragging', { window_id: id }),
    \\      // v0.1.18：精细控制（对齐 Tauri set_cursor_* / set_content_protected 等）
    \\      setCursor: (kind, id) => winApi('setCursor', { cursor: kind ?? 'default', window_id: id }),
    \\      setCursorVisible: (visible, id) => winApi('setCursorVisible', { visible: visible !== false, window_id: id }),
    \\      setCursorGrab: (grab, id) => winApi('setCursorGrab', { grab: grab !== false, window_id: id }),
    \\      setCursorPosition: (x, y, id) => winApi('setCursorPosition', { x, y, window_id: id }),
    \\      setIgnoreCursorEvents: (ignore, id) => winApi('setIgnoreCursorEvents', { ignore: ignore !== false, window_id: id }),
    \\      setContentProtected: (on, id) => winApi('setContentProtected', { enabled: on !== false, window_id: id }),
    \\      setShadow: (on, id) => winApi('setShadow', { enabled: on !== false, window_id: id }),
    \\      setAlwaysOnBottom: (on, id) => winApi('setAlwaysOnBottom', { enabled: on !== false, window_id: id }),
    \\      setFocusable: (on, id) => winApi('setFocusable', { enabled: on !== false, window_id: id }),
    \\      setEnabled: (on, id) => winApi('setEnabled', { enabled: on !== false, window_id: id }),
    \\      setTheme: (opts, id) => winApi('setTheme', {
    \\        dark: opts?.dark, caption_color: opts?.captionColor,
    \\        text_color: opts?.textColor, border_color: opts?.borderColor, window_id: id,
    \\      }),
    \\      setMinMax: (opts, id) => winApi('setMinMax', {
    \\        min_width: opts?.minWidth, min_height: opts?.minHeight,
    \\        max_width: opts?.maxWidth, max_height: opts?.maxHeight, window_id: id,
    \\      }),
    \\      fullscreenOnMonitor: (index, id) => winApi('fullscreenOnMonitor', { monitor: index ?? 0, window_id: id }),
    \\      setIcon: (path, id) => winApi('setIcon', { icon: path ?? null, window_id: id }),
    \\      state: (id) => winApi('state', { window_id: id }),
    \\      // v0.3.3：窗口体验包 II
    \\      startResizeDragging: (edge, id) => winApi('startResizeDragging', { cursor: edge ?? 'se', window_id: id }),
    \\      setSimpleFullscreen: (enabled, id) => winApi('setSimpleFullscreen', { enabled: enabled !== false, window_id: id }),
    \\      setButtonState: (opts, id) => winApi('setButtonState', {
    \\        closable: opts?.closable, minimizable: opts?.minimizable, maximizable: opts?.maximizable, window_id: id,
    \\      }),
    \\      setMoveDebounce: (ms, id) => winApi('setMoveDebounce', { move_debounce_ms: ms ?? 0, window_id: id }),
    \\      // v0.3.14：窗口 API 收尾（对齐 Wails Center/ToggleMaximise/SetResizable/SetFrameless
    \\      // 与 Tauri center/toggleMaximize/setResizable/setDecorations/destroy/setScreen/getAll）
    \\      center: (id) => winApi('center', { window_id: id }),
    \\      toggleMaximize: (id) => winApi('toggleMaximize', { window_id: id }),
    \\      setResizable: (on, id) => winApi('setResizable', { enabled: on !== false, window_id: id }),
    \\      setDecorations: (on, id) => winApi('setDecorations', { enabled: on !== false, window_id: id }),
    \\      destroy: (id) => winApi('destroy', { window_id: id }),
    \\      setScreen: (index, id) => winApi('setScreen', { screen: index ?? 0, window_id: id }),
    \\      list: () => winApi('list', {}),
    \\      // v0.3.16 G21：全工作区可见（Linux gtk_window_stick；Windows no-op 文档化）
    \\      setAllWorkspaces: (on, id) => winApi('setAllWorkspaces', { enabled: on !== false, window_id: id }),
    \\      // v0.4.2 H16：reparent（Tauri unstable 语义对齐——WebView 挂到目标窗口）
    \\      reparent: (newParentId, id) => winApi('reparent', { parent: newParentId ?? 0, window_id: id }),
    \\    },
    \\    // v0.3.14 G5：应用级退出与重启（Wails application.Quit / Tauri App::exit）
    \\    app: {
    \\      quit: (code) => builtin('__zilt.app', { action: 'quit', code: code ?? 0 }),
    \\      restart: () => builtin('__zilt.app', { action: 'restart' }),
    \\    },
    \\    // v0.1.9: eval returns a Promise resolved by __zilt.evalResult
    \\    eval: (script) => new Promise((resolve, reject) => {
    \\      const id = evalId++;
    \\      evalWaiters.set(id, { resolve, reject });
    \\      builtin('__zilt.eval', { script, id }).catch((err) => {
    \\        evalWaiters.delete(id);
    \\        reject(err);
    \\      });
    \\    }),
    \\    // v0.1.10: runtime WebView API
    \\    webview: {
    \\      reload: () => builtin('__zilt.webview', { action: 'reload' }),
    \\      stop: () => builtin('__zilt.webview', { action: 'stop' }),
    \\      zoom: (factor) => builtin('__zilt.webview', { action: 'zoom', zoom: factor }),
    \\      getZoom: () => builtin('__zilt.webview', { action: 'getZoom' }),
    \\      history: () => builtin('__zilt.webview', { action: 'history' }),
    \\      back: () => builtin('__zilt.webview', { action: 'back' }),
    \\      forward: () => builtin('__zilt.webview', { action: 'forward' }),
    \\      devtools: () => builtin('__zilt.webview', { action: 'devtools' }),
    \\      // v0.3.14：devtools 关闭/状态（close 仅 Linux；Windows 返回不支持错误）
    \\      // 与 loadHTML（加载 HTML 字符串，Wails SetHTML 对齐）
    \\      closeDevtools: () => builtin('__zilt.webview', { action: 'closeDevtools' }),
    \\      getDevtoolsState: () => builtin('__zilt.webview', { action: 'getDevtoolsState' }),
    \\      loadHTML: (html) => builtin('__zilt.webview', { action: 'loadHTML', html }),
    \\      // v0.3.15 G12：静默导出 PDF（Windows 实装；Linux PdfNotSupported）。
    \\      // 异步——结果经 webviewPdf 事件带回（rid 匹配）
    \\      printToPdf: (path) => new Promise((resolve, reject) => {
    \\        const rid = ++pdfSeq;
    \\        pdfWaiters.set(rid, { resolve, reject });
    \\        builtin('__zilt.webview', { action: 'printToPdf', path, rid }).catch((e) => { pdfWaiters.delete(rid); reject(e); });
    \\      }),
    \\      // v0.3.15：Settings3/6 开关 ABI 往返探针（Windows 实测往返；Linux null）
    \\      settingsProbe: () => builtin('__zilt.webview', { action: 'settingsProbe' }),
    \\      // v0.11.4：on_new_window 策略钩子（Config.webview.new_window = .hook）。
    \\      // handler({url,isUserInitiated}) 返回 'deny'|'external'|'new_window'|'allow'
    \\      // 或其 Promise；缺省/抛错/未知值 fail-closed 为 deny。
    \\      onNewWindow: (handler) => {
    \\        newWindowHandler = typeof handler === 'function' ? handler : null;
    \\        return () => { if (newWindowHandler === handler) newWindowHandler = null; };
    \\      },
    \\      print: (kind) => builtin('__zilt.webview', { action: 'print', kind: kind ?? 'browser' }),
    \\      cancelDownload: (id) => builtin('__zilt.webview', { action: 'cancelDownload', download_id: id }),
    \\      clearStorage: () => builtin('__zilt.webview', { action: 'clearStorage' }),
    \\      getCookies: (url) => builtin('__zilt.webview', { action: 'cookies.get', url }),
    \\      clearCookies: (origin) => builtin('__zilt.webview', { action: 'cookies.clear', url: origin }),
    \\      // v0.1.23: 任意 CDP 调用（Promise）。逃生口：截图/请求头之外的协议能力
    \\      // 都不必再等框架加 API。
    \\      cdp: (method, params) => new Promise((resolve, reject) => {
    \\        const rid = ++cdpSeq;
    \\        cdpWaiters.set(rid, { resolve, reject });
    \\        builtin('__zilt.webview', { action: 'cdp', method, rid, params_json: JSON.stringify(params ?? {}) })
    \\          .catch((e) => { cdpWaiters.delete(rid); reject(e); });
    \\      }),
    \\      // 截屏：返回 data URL（可直接给 <img src>），format 支持 png/jpeg/webp
    \\      captureScreenshot: async (opts) => {
    \\        const o = opts ?? {};
    \\        const params = { format: o.format ?? 'png' };
    \\        if (o.quality != null) params.quality = o.quality;
    \\        if (o.fromSurface != null) params.fromSurface = !!o.fromSurface;
    \\        const r = await window.zilt.webview.cdp('Page.captureScreenshot', params);
    \\        return r && r.data ? 'data:image/' + (o.format ?? 'png') + ';base64,' + r.data : '';
    \\      },
    \\      // 给页面的所有 HTTP 请求附加请求头（CDP Network.setExtraHTTPHeaders）
    \\      setExtraHeaders: async (headers) => {
    \\        await window.zilt.webview.cdp('Network.enable', {});
    \\        await window.zilt.webview.cdp('Network.setExtraHTTPHeaders', { headers: headers ?? {} });
    \\        return true;
    \\      },
    \\      // 页内查找。Chromium 没有公开的「匹配计数」API，这里用 window.find 做定位
    \\      // （与 Ctrl+F 的导航语义一致，但不产生高亮，需要高亮请自行高亮选区）。
    \\      find: (text, opts) => {
    \\        const o = opts ?? {};
    \\        const s = String(text ?? '');
    \\        if (!s) return false;
    \\        try {
    \\          return window.find(s, !!o.matchCase, !!o.backwards, o.wrap !== false, false, false, false);
    \\        } catch (e) { return false; }
    \\      },
    \\      // v0.1.24: 运行时改本窗口 UA（下次导航生效；不传 = 恢复引擎默认）
    \\      setUserAgent: (ua) => builtin('__zilt.webview', { action: 'setUserAgent', user_agent: ua == null ? '' : String(ua) }),
    \\    },
    \\    // v0.1.12: clipboard / drag / notifications
    \\    clipboard: {
    \\      read: (format) => builtin('__zilt.clipboard', { action: 'read', format: format ?? 'text' }),
    \\      writeText: (text) => builtin('__zilt.clipboard', { action: 'write', format: 'text', text }),
    \\      writeHtml: (html) => builtin('__zilt.clipboard', { action: 'write', format: 'html', html }),
    \\      writeFiles: (files) => builtin('__zilt.clipboard', { action: 'write', format: 'files', files }),
    \\    },
    \\    drag: { start: (files) => builtin('__zilt.drag', { action: 'start', files }) },
    \\    // v0.9.3：移动端动作（桌面端返回 MobileNotAvailable）
    \\    mobile: {
    \\      share: (opts) => builtin('__zilt.mobile', Object.assign({ action: 'share' }, opts ?? {})),
    \\      haptic: (style) => builtin('__zilt.mobile', { action: 'haptic', kind: style ?? 'medium' }),
    \\      // v0.10.3：文档/照片选择。两端统一语义：异步 delegate（didPick/cancel）→
    \\      // `mobilePick` 事件；返回 `{ok,cancelled,files:[{name,mime,size,path}]}`。
    \\      //   kind: 'document' | 'image'；multiple 仅 document 保证多选。
    \\      pick: (opts) => new Promise((resolve) => {
    \\        const o = Object.assign({ kind: 'document', multiple: false }, opts ?? {});
    \\        const requestId = 'pick-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\        let done = false;
    \\        const finish = (v) => {
    \\          if (done) return;
    \\          done = true;
    \\          off();
    \\          resolve(v);
    \\        };
    \\        const off = window.zilt.on('mobilePick', (p) => {
    \\          if (!p || p.requestId !== requestId) return;
    \\          finish(p);
    \\        });
    \\        builtin('__zilt.mobile', {
    \\          action: 'pick', request_id: requestId, kind: o.kind, multiple: !!o.multiple,
    \\          mime_types: Array.isArray(o.mimeTypes) ? o.mimeTypes : [],
    \\        }).catch((e) => finish({ ok: false, cancelled: false, files: [], error: String(e) }));
    \\      }),
    \\      // v0.10.9：保存文件（系统「另存为」）。path 必须是应用沙盒内已存在的文件；
    \\      // 返回 {ok,cancelled,path}，path 为用户选择的落盘位置。
    \\      save: (opts) => new Promise((resolve) => {
    \\        const o = Object.assign({
    \\          path: '', suggestedName: 'file', mimeType: 'application/octet-stream',
    \\        }, opts ?? {});
    \\        const requestId = 'save-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\        let done = false;
    \\        const finish = (v) => {
    \\          if (done) return;
    \\          done = true;
    \\          off();
    \\          resolve(v);
    \\        };
    \\        const off = window.zilt.on('mobilePick', (p) => {
    \\          if (!p || p.requestId !== requestId) return;
    \\          finish(p);
    \\        });
    \\        builtin('__zilt.mobile', {
    \\          action: 'save', request_id: requestId, path: o.path,
    \\          suggested_name: o.suggestedName, mime_type: o.mimeType,
    \\        }).catch((e) => finish({ ok: false, cancelled: false, path: '', error: String(e) }));
    \\      }),
    \\      // v0.10.9：文件夹选择，返回 {ok,cancelled,path,uri}
    \\      pickFolder: () => new Promise((resolve) => {
    \\        const requestId = 'folder-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\        let done = false;
    \\        const finish = (v) => {
    \\          if (done) return;
    \\          done = true;
    \\          off();
    \\          resolve(v);
    \\        };
    \\        const off = window.zilt.on('mobilePick', (p) => {
    \\          if (!p || p.requestId !== requestId) return;
    \\          finish(p);
    \\        });
    \\        builtin('__zilt.mobile', { action: 'pickFolder', request_id: requestId })
    \\          .catch((e) => finish({ ok: false, cancelled: false, path: '', uri: '', error: String(e) }));
    \\      }),
    \\      // v0.10.7：定位（异步 delegate/回调 → `mobileLocation` 事件）。
    \\      // 返回 {ok, requestId, latitude, longitude, accuracy, altitude?, heading?, speed?, timestamp?}
    \\      // 或 {ok:false, requestId, error}。
    \\      location: (opts) => new Promise((resolve) => {
    \\        const requestId = 'loc-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\        let done = false;
    \\        const finish = (v) => {
    \\          if (done) return;
    \\          done = true;
    \\          off();
    \\          resolve(v);
    \\        };
    \\        const off = window.zilt.on('mobileLocation', (p) => {
    \\          if (!p || p.requestId !== requestId) return;
    \\          finish(p);
    \\        });
    \\        builtin('__zilt.mobile', { action: 'location', request_id: requestId })
    \\          .catch((e) => finish({ ok: false, requestId: requestId, error: String(e) }));
    \\      }),
    \\      // v0.10.7：生物识别。available() 同步返回 {available,type,deviceCredential}；
    \\      // authenticate(reason, {allowDeviceCredential}) → Promise，结果走
    \\      // `mobileBiometric` 事件：{ok:true,requestId} / {ok:false,requestId,error,code}
    \\      // v0.10.9：allowDeviceCredential=true 时允许回退到设备密码/图案。
    \\      biometric: {
    \\        available: () => builtin('__zilt.mobile', { action: 'biometricStatus' }),
    \\        authenticate: (reason, opts) => new Promise((resolve) => {
    \\          const o = opts ?? {};
    \\          const requestId = 'bio-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\          let done = false;
    \\          const finish = (v) => {
    \\            if (done) return;
    \\            done = true;
    \\            off();
    \\            resolve(v);
    \\          };
    \\          const off = window.zilt.on('mobileBiometric', (p) => {
    \\            if (!p || p.requestId !== requestId) return;
    \\            finish(p);
    \\          });
    \\          builtin('__zilt.mobile', {
    \\            action: 'biometric', request_id: requestId, reason: String(reason ?? ''),
    \\            allow_device_credential: !!o.allowDeviceCredential,
    \\          }).catch((e) => finish({ ok: false, requestId: requestId, error: String(e) }));
    \\        }),
    \\      },
    \\      // v0.12.2：异步消息对话框（原生 UIAlertController / AlertDialog；不桥接同步 dialog_fn）。
    \\      //   message(text, {title?, okText?})
    \\      //   confirm(text, {title?, okText?, cancelText?, destructive?})
    \\      //   ask(text, {title?, okText?, cancelText?, defaultValue?, placeholder?, required?, maxLength?, trim?, destructive?})
    \\      // 结果：{requestId, ok, action, confirmed, cancelled, value, error}
    \\      dialog: {
    \\        message: (text, opts) => {
    \\          const o = opts ?? {};
    \\          return mobileDialogRequest('message', {
    \\            text: String(text ?? ''),
    \\            title: o.title == null ? '' : String(o.title),
    \\            ok_text: o.okText == null ? '' : String(o.okText),
    \\          });
    \\        },
    \\        confirm: (text, opts) => {
    \\          const o = opts ?? {};
    \\          return mobileDialogRequest('confirm', {
    \\            text: String(text ?? ''),
    \\            title: o.title == null ? '' : String(o.title),
    \\            ok_text: o.okText == null ? '' : String(o.okText),
    \\            cancel_text: o.cancelText == null ? '' : String(o.cancelText),
    \\            destructive: !!o.destructive,
    \\          });
    \\        },
    \\        ask: (text, opts) => {
    \\          const o = opts ?? {};
    \\          const maxLen = o.maxLength == null ? 0 : Math.max(0, Math.trunc(Number(o.maxLength) || 0));
    \\          return mobileDialogRequest('ask', {
    \\            text: String(text ?? ''),
    \\            title: o.title == null ? '' : String(o.title),
    \\            ok_text: o.okText == null ? '' : String(o.okText),
    \\            cancel_text: o.cancelText == null ? '' : String(o.cancelText),
    \\            default_value: o.defaultValue == null ? '' : String(o.defaultValue),
    \\            placeholder: o.placeholder == null ? '' : String(o.placeholder),
    \\            required: !!o.required,
    \\            max_length: maxLen,
    \\            trim: !!o.trim,
    \\            destructive: !!o.destructive,
    \\          });
    \\        },
    \\      },
    \\    // v0.11.0：条码/二维码扫描（相机；两端统一 modal 扫码页 → `mobileBarcode` 事件）
    \\    //   scan({formats}) → {ok,requestId,value,format} / {ok:false,cancelled:true} / {ok:false,error}
    \\    barcode: {
    \\      scan: (opts) => new Promise((resolve) => {
    \\        const o = opts ?? {};
    \\        const requestId = 'bc-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\        let done = false;
    \\        const finish = (v) => {
    \\          if (done) return;
    \\          done = true;
    \\          off();
    \\          resolve(v);
    \\        };
    \\        const off = window.zilt.on('mobileBarcode', (p) => {
    \\          if (!p || p.requestId !== requestId) return;
    \\          finish(p);
    \\        });
    \\        builtin('__zilt.mobile', {
    \\          action: 'barcode', request_id: requestId,
    \\          formats_json: JSON.stringify(Array.isArray(o.formats) ? o.formats : []),
    \\        }).catch((e) => finish({ ok: false, requestId: requestId, error: String(e) }));
    \\      }),
    \\    },
    \\    // v0.11.0：NFC NDEF 读写（需硬件；模拟器/无 NFC 设备返回 NfcUnavailable）
    \\    //   read() → {ok,requestId,records:[{tnf,type,id,payload}]}
    \\    //   write({records}) → {ok,requestId}
    \\    nfc: {
    \\      read: () => new Promise((resolve) => {
    \\        const requestId = 'nfc-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\        let done = false;
    \\        const finish = (v) => {
    \\          if (done) return;
    \\          done = true;
    \\          off();
    \\          resolve(v);
    \\        };
    \\        const off = window.zilt.on('mobileNfc', (p) => {
    \\          if (!p || p.requestId !== requestId) return;
    \\          finish(p);
    \\        });
    \\        builtin('__zilt.mobile', { action: 'nfcRead', request_id: requestId })
    \\          .catch((e) => finish({ ok: false, requestId: requestId, error: String(e) }));
    \\      }),
    \\      write: (opts) => new Promise((resolve) => {
    \\        const o = opts ?? {};
    \\        const requestId = 'nfc-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\        let done = false;
    \\        const finish = (v) => {
    \\          if (done) return;
    \\          done = true;
    \\          off();
    \\          resolve(v);
    \\        };
    \\        const off = window.zilt.on('mobileNfc', (p) => {
    \\          if (!p || p.requestId !== requestId) return;
    \\          finish(p);
    \\        });
    \\        builtin('__zilt.mobile', {
    \\          action: 'nfcWrite', request_id: requestId,
    \\          records_json: JSON.stringify(Array.isArray(o.records) ? o.records : []),
    \\        }).catch((e) => finish({ ok: false, requestId: requestId, error: String(e) }));
    \\      }),
    \\    },
    \\    // v0.11.1：远程推送（APNs / FCM）。register() → Promise，结果走 `pushNotification`
    \\    // 事件（kind:'registration'）；收到推送 / token 刷新也走同一事件
    \\    // （kind:'message' / 'token'）。opts.foreground: 'banner'（默认）| 'none'。
    \\    push: {
    \\      register: (opts) => new Promise((resolve) => {
    \\        const o = opts ?? {};
    \\        const requestId = 'push-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\        let done = false;
    \\        const finish = (v) => {
    \\          if (done) return;
    \\          done = true;
    \\          off();
    \\          resolve(v);
    \\        };
    \\        const off = window.zilt.on('pushNotification', (p) => {
    \\          if (!p || p.kind !== 'registration' || p.requestId !== requestId) return;
    \\          finish(p);
    \\        });
    \\        builtin('__zilt.mobile', {
    \\          action: 'pushRegister', request_id: requestId,
    \\          foreground: String(o.foreground ?? 'banner'),
    \\        }).catch((e) => finish({ kind: 'registration', ok: false, requestId: requestId, error: String(e) }));
    \\      }),
    \\    },
    \\    },
    \\    // v0.10.7：原生插件（iOS/Android；注册表在原生侧）
    \\    nativePlugins: {
    \\      list: () => builtin('__zilt.nativePlugins', { action: 'list' }),
    \\      invoke: (plugin, command, args) => new Promise((resolve) => {
    \\        const requestId = 'np-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
    \\        let done = false;
    \\        const finish = (v) => {
    \\          if (done) return;
    \\          done = true;
    \\          off();
    \\          resolve(v);
    \\        };
    \\        const off = window.zilt.on('nativePluginResult', (p) => {
    \\          if (!p || p.requestId !== requestId) return;
    \\          finish(p.ok ? p.result : p);
    \\        });
    \\        builtin('__zilt.nativePlugins', {
    \\          action: 'invoke', plugin: String(plugin), command: String(command),
    \\          request_id: requestId, payload: JSON.stringify(args === undefined ? null : args),
    \\        }).catch((e) => finish({ ok: false, requestId: requestId, error: String(e) }));
    \\      }),
    \\    },
    \\    notification: {
    \\      show: (opts) => builtin('__zilt.notification', Object.assign({ action: 'show' }, opts ?? {})),
    \\      update: (opts) => builtin('__zilt.notification', Object.assign({ action: 'update' }, opts ?? {})),
    \\      status: () => builtin('__zilt.notification', { action: 'status' }),
    \\      // v0.4.2 H15：计划通知（进程内 timer；到点 notify + notificationScheduled 事件）
    \\      schedule: (opts) => builtin('__zilt.notification', Object.assign({ action: 'schedule' }, opts ?? {})),
    \\    },
    \\    // v0.1.13: tray / menu / hotkey / taskbar
    \\    menu: {
    \\      list: () => builtin('__zilt.menu', { action: 'list' }),
    \\      add: (opts) => builtin('__zilt.menu', Object.assign({ action: 'add' }, opts ?? {})),
    \\      remove: (path) => builtin('__zilt.menu', { action: 'remove', path }),
    \\      set: (path, opts) => builtin('__zilt.menu', Object.assign({ action: 'set', path }, opts ?? {})),
    \\      popup: (x, y) => builtin('__zilt.menu', { action: 'popup', x: x ?? 0, y: y ?? 0 }),
    \\      // v0.13.4：Tauri 2.13 show_menu 别名（与 popup 等价）
    \\      show_menu: (x, y) => builtin('__zilt.menu', { action: 'show_menu', x: x ?? 0, y: y ?? 0 }),
    \\    },
    \\    tray: {
    \\      setTooltip: (tooltip) => builtin('__zilt.tray', { action: 'setTooltip', tooltip }),
    \\      setIcon: (icon) => builtin('__zilt.tray', { action: 'setIcon', icon }),
    \\      // v0.3.16 G17：暗色模式托盘图标（null = 恢复亮色图标；主题切换自动换发）
    \\      setDarkIcon: (icon) => builtin('__zilt.tray', { action: 'setDarkIcon', icon: icon ?? null }),
    \\      setClick: (opts) => builtin('__zilt.tray', Object.assign({ action: 'setClick' }, opts ?? {})),
    \\    },
    \\    hotkey: {
    \\      register: (id, accel) => builtin('__zilt.hotkey', { action: 'register', path: id, accel }),
    \\      unregister: (id) => builtin('__zilt.hotkey', { action: 'unregister', path: id }),
    \\      list: () => builtin('__zilt.hotkey', { action: 'list' }),
    \\    },
    \\    taskbar: {
    \\      progress: (value, state) => builtin('__zilt.taskbar', { action: 'progress', progress: value, kind: state ?? 'normal' }),
    \\      clearProgress: () => builtin('__zilt.taskbar', { action: 'progress', kind: 'none' }),
    \\      overlay: (icon, description) => builtin('__zilt.taskbar', { action: 'overlay', icon, text: description }),
    \\      clearOverlay: () => builtin('__zilt.taskbar', { action: 'overlay' }),
    \\      tooltip: (text) => builtin('__zilt.taskbar', { action: 'tooltip', text }),
    \\      flash: (count) => builtin('__zilt.taskbar', { action: 'flash', count: count ?? 3 }),
    \\      // v0.3.16 G18：任务栏文本徽标（1–4 字符；空串清除；Windows 实装，
    \\      // Linux Unity-only 文档化）
    \\      badge: (text, opts) => builtin('__zilt.taskbar', {
    \\        action: 'badge', text: text ?? '', bg_color: opts?.bg, fg_color: opts?.fg,
    \\      }),
    \\      // v0.4.0 H10：数值徽标（Tauri set_badge_count 对齐；0 = 清除）。
    \\      // Windows 渲染数字文本（makeBadgeIcon），Linux 走 Unity LauncherEntry D-Bus
    \\      badgeCount: (n) => builtin('__zilt.taskbar', { action: 'badgeCount', count: n ?? 0 }),
    \\    },
    \\    // v0.1.14: system info / shell / autostart / appearance
    \\    system: {
    \\      info: (kind) => builtin('__zilt.system', { action: 'info', kind: kind ?? 'all' }),
    \\      os: () => builtin('__zilt.system', { action: 'info', kind: 'os' }),
    \\      monitors: () => builtin('__zilt.system', { action: 'info', kind: 'monitors' }),
    \\      // v0.3.16 G19：全局光标位置（屏幕坐标）
    \\      cursorPosition: () => builtin('__zilt.system', { action: 'cursorPosition' }),
    \\      adminRestart: (args) => builtin('__zilt.system', { action: 'adminRestart', exe_args: args }),
    \\    },
    \\    shell: {
    \\      openUrl: (url) => builtin('__zilt.shell', { action: 'openUrl', url }),
    \\      openPath: (path) => builtin('__zilt.shell', { action: 'openPath', path }),
    \\      reveal: (path) => builtin('__zilt.shell', { action: 'reveal', path }),
    \\    },
    \\    autostart: {
    \\      query: () => builtin('__zilt.autostart', { action: 'query' }),
    \\      enable: (args) => builtin('__zilt.autostart', { action: 'enable', exe_args: args }),
    \\      disable: () => builtin('__zilt.autostart', { action: 'disable' }),
    \\      toggle: () => builtin('__zilt.autostart', { action: 'toggle' }),
    \\    },
    \\    appearance: {
    \\      // v0.3.9 A12：cornerPreference（camelCase）→ corner_preference（snakeCase）
    \\      apply: (opts) => {
    \\        const o = Object.assign({ action: 'apply' }, opts ?? {});
    \\        if (o.cornerPreference !== undefined) o.corner_preference = o.cornerPreference;
    \\        return builtin('__zilt.appearance', o);
    \\      },
    \\    },
    \\    // v0.1.16: KV store / scoped fs
    \\    store: {
    \\      get: (key) => builtin('__zilt.store', { action: 'get', key }),
    \\      set: (key, value) => builtin('__zilt.store', { action: 'set', key, value: String(value) }),
    \\      remove: (key) => builtin('__zilt.store', { action: 'remove', key }),
    \\      keys: () => builtin('__zilt.store', { action: 'keys' }),
    \\      all: () => builtin('__zilt.store', { action: 'all' }),
    \\    },
    \\    // v0.1.21：运行时授权（持久化到 <appData>\acl.json，重启后仍生效）。
    \\    // kind = fs / shell / http；pattern 形如 "documents/**"、"git"、"https://api.x/*"。
    \\    acl: {
    \\      list: () => builtin('__zilt.acl', { action: 'list' }),
    \\      grant: (kind, pattern) => builtin('__zilt.acl', { action: 'grant', acl_kind: kind, pattern }),
    \\      revoke: (kind, pattern) => builtin('__zilt.acl', { action: 'revoke', acl_kind: kind, pattern }),
    \\    },
    \\    // v0.1.19：更新器（info = 当前配置/是否需要重启；check = 立即检查）
    \\    updater: {
    \\      info: () => builtin('__zilt.updater', { action: 'info' }),
    \\      check: () => builtin('__zilt.updater', { action: 'check' }),
    \\    },
    \\    // v0.1.19：流式通道（对齐 Tauri Channel 的最小语义）。Zig 侧用
    \\    // ctx.channelSend(id, seq, data) / ctx.channelClose(id, err) 推送。
    \\    // v0.3.16 G25：binary 模式——帧带 FNV-1a32 校验和；Zig→JS 解回
    \\    // Uint8Array（验和不符 onclose('checksum')）；JS→Zig 经事件 channelUp
    \\    // （应用 events 命名空间声明 channelUp 处理器接收 base64 帧）。
    \\    channel: {
    \\      fnv1a32: (bytes) => {
    \\        let h = 0x811C9DC5;
    \\        for (let i = 0; i < bytes.length; i++) {
    \\          h ^= bytes[i];
    \\          h = Math.imul(h, 0x01000193) >>> 0;
    \\        }
    \\        return h >>> 0;
    \\      },
    \\      create: (opts) => {
    \\        const o = opts ?? {};
    \\        const id = ++channelSeq;
    \\        // v0.4.1 H4：credit 窗口背压（maxInFlight>0 启用；send() 返回 Promise，
    \\        // credit 耗尽挂起，Zig ctx.channelCredit(id,n) 补充——Wails Streams
    \\        // write-await 语义）。0 = 传统无界模式（旧行为，send 同步立即发）。
    \\        const window0 = Math.max(0, Math.floor(Number(o.maxInFlight) || 0));
    \\        let credit = window0;
    \\        const pending = [];
    \\        const pump = () => {
    \\          while (window0 === 0 || credit > 0) {
    \\            if (pending.length === 0) return;
    \\            const head = pending[0];
    \\            if (head.sent >= head.total) { pending.shift(); head.resolve(true); continue; }
    \\            if (window0 > 0) credit -= 1;
    \\            const i = head.sent * 0x8000;
    \\            const slice = head.bytes.subarray(i, Math.min(i + 0x8000, head.bytes.length));
    \\            let bin = '';
    \\            for (let j = 0; j < slice.length; j++) bin += String.fromCharCode(slice[j]);
    \\            window.zilt.emit('channelUp', {
    \\              id: id, seq: head.sent, data_b64: btoa(bin),
    \\              sum: window.zilt.channel.fnv1a32(slice),
    \\            });
    \\            head.sent += 1;
    \\          }
    \\        };
    \\        const off = window.zilt.on('__zilt.channel', (p) => {
    \\          if (!p || p.id !== id) return;
    \\          // v0.6.4：credit 是内部控制帧——无界通道（window0=0）也不得漏进
    \\          // onmessage（此前 fall through 到文本分支回调 undefined，基准探针
    \\          // 128 帧连发实测把回调计成 233 次；有界/无界一并 return）。
    \\          if (p.credit !== undefined) { if (window0 > 0) { credit += p.credit; pump(); } return; }
    \\          if (p.done) {
    \\            off();
    \\            while (pending.length > 0) pending.shift().resolve(false);
    \\            if (typeof o.onclose === 'function') o.onclose(p.err == null ? null : p.err);
    \\          } else if (o.binary === true && p.bin !== undefined) {
    \\            if (typeof o.onmessage !== 'function') return;
    \\            try {
    \\              const raw = atob(p.bin);
    \\              const bytes = new Uint8Array(raw.length);
    \\              for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
    \\              if (window.zilt.channel.fnv1a32(bytes) !== p.sum) {
    \\                if (typeof o.onclose === 'function') o.onclose('checksum');
    \\                return;
    \\              }
    \\              o.onmessage(bytes, p.seq);
    \\            } catch (_) {
    \\              if (typeof o.onclose === 'function') o.onclose('decode');
    \\            }
    \\          } else if (typeof o.onmessage === 'function') {
    \\            o.onmessage(p.data, p.seq);
    \\          }
    \\        });
    \\        const send = (data) => new Promise((resolve) => {
    \\          const bytes = data instanceof Uint8Array ? data : new TextEncoder().encode(String(data));
    \\          const total = Math.max(1, Math.ceil(bytes.length / 0x8000));
    \\          pending.push({ bytes: bytes, sent: 0, total: total, resolve: resolve });
    \\          pump();
    \\        });
    \\        return { id: id, send: send, close: () => { off(); while (pending.length > 0) pending.shift().resolve(false); } };
    \\      },
    \\    },
    \\    // v0.1.19：fs 全量。scope = appData（默认）/appConfig/appCache/home/desktop/
    \\    // documents/downloads/pictures/videos/temp/exe；非私有目录需 capability 的
    \\    // `scopes` 声明（如 "fs:documents/**"）。
    \\    fs: {
    \\      read: (path, scope) => builtin('__zilt.fs', { action: 'read', path, scope }),
    \\      write: (path, data, scope) => builtin('__zilt.fs', { action: 'write', path, data, scope }),
    \\      append: (path, data, scope) => builtin('__zilt.fs', { action: 'append', path, data, scope }),
    \\      exists: (path, scope) => builtin('__zilt.fs', { action: 'exists', path, scope }),
    \\      remove: (path, scope) => builtin('__zilt.fs', { action: 'remove', path, scope }),
    \\      mkdir: (path, scope) => builtin('__zilt.fs', { action: 'mkdir', path, scope }),
    \\      removeDir: (path, scope) => builtin('__zilt.fs', { action: 'removeDir', path, scope }),
    \\      readDir: (path, scope) => builtin('__zilt.fs', { action: 'readDir', path, scope }),
    \\      stat: (path, scope) => builtin('__zilt.fs', { action: 'stat', path, scope }),
    \\      rename: (from, to, scope) => builtin('__zilt.fs', { action: 'rename', path: from, to, scope }),
    \\      copy: (from, to, scope) => builtin('__zilt.fs', { action: 'copy', path: from, to, scope }),
    \\      roots: () => builtin('__zilt.fs', { action: 'roots' }),
    \\      // v0.1.22：目录监视（fsEvent）与大文件流式读（fsChunk，base64）
    \\      watch: (path, opts) => builtin('__zilt.fs', {
    \\        action: 'watch', path: path ?? '',
    \\        scope: opts?.scope, recursive: opts?.recursive !== false,
    \\      }),
    \\      unwatch: (id) => builtin('__zilt.fs', { action: 'unwatch', id }),
    \\      readStream: (path, opts) => builtin('__zilt.fs', {
    \\        action: 'readStream', path, scope: opts?.scope, chunk_size: opts?.chunkSize,
    \\      }),
    \\    },
    \\    // v0.1.16: path / log / opener / windowState
    \\    path: {
    \\      join: function () { return builtin('__zilt.path', { action: 'join', items: Array.prototype.slice.call(arguments) }); },
    \\      dirname: (path) => builtin('__zilt.path', { action: 'dirname', path }),
    \\      basename: (path) => builtin('__zilt.path', { action: 'basename', path }),
    \\      extname: (path) => builtin('__zilt.path', { action: 'extname', path }),
    \\      normalize: (path) => builtin('__zilt.path', { action: 'normalize', path }),
    \\    },
    \\    log: (level, message) => builtin('__zilt.log', { level: level ?? 'info', message }),
    \\    opener: {
    \\      openUrl: (url) => builtin('__zilt.shell', { action: 'openUrl', url }),
    \\      openPath: (path) => builtin('__zilt.shell', { action: 'openPath', path }),
    \\      reveal: (path) => builtin('__zilt.shell', { action: 'reveal', path }),
    \\    },
    \\    windowState: {
    \\      get: () => builtin('__zilt.windowState', { action: 'get' }),
    \\      save: () => builtin('__zilt.windowState', { action: 'save' }),
    \\    },
    \\    // v0.7.7: 插件运行时（进程外插件监督状态；命令调用仍走 zilt.invoke('<name>.<cmd>')）
    \\    plugins: {
    \\      status: () => builtin('__zilt.plugins', { action: 'status' }),
    \\      restart: (name) => builtin('__zilt.plugins', { action: 'restart', name }),
    \\      // v0.8.2：插件设置（schema + values；值按 JSON 类型传递）
    \\      settings: (name) => builtin('__zilt.plugins', { action: 'settings', name }),
    \\      setSetting: (name, key, value) => builtin('__zilt.plugins', {
    \\        action: 'setSetting', name, key, value: JSON.stringify(value),
    \\      }),
    \\      // v0.8.1：运行时权限（prompt 响应 / 查看 / 授权 / 撤销；持久化在 <appData>/plugin-acl.json）
    \\      permissions: {
    \\        list: () => builtin('__zilt.plugins', { action: 'permissions.list' }),
    \\        respond: (id, allow, opts) => builtin('__zilt.plugins', {
    \\          action: 'permissions.respond', id, allow: !!allow, remember: !!(opts && opts.remember),
    \\        }),
    \\        grant: (plugin, kind, pattern) => builtin('__zilt.plugins', {
    \\          action: 'permissions.grant', plugin, kind, pattern,
    \\        }),
    \\        revoke: (plugin, kind, pattern) => builtin('__zilt.plugins', {
    \\          action: 'permissions.revoke', plugin, kind, pattern,
    \\        }),
    \\      },
    \\    },
    \\    // v0.1.16: 应用服务（只查询状态 + 触发 start/stop；方法调用请用 commands）
    \\    services: {
    \\      list: () => builtin('__zilt.services', { action: 'list' }),
    \\      status: (name) => builtin('__zilt.services', { action: 'status', name }),
    \\      start: (name) => builtin('__zilt.services', { action: 'start', name }),
    \\      stop: (name) => builtin('__zilt.services', { action: 'stop', name }),
    \\    },
    \\    // v0.1.16: HTTP。异步实现 —— 立即返回、后台线程执行、完成走 httpResponse 事件，
    \\    // 所以这里用 Promise 包一层，调用方直接 await，UI 线程不会被阻塞。
    \\    http: {
    \\      request: (opts) => {
    \\        const o = opts ?? {};
    \\        const id = ++httpSeq;
    \\        return new Promise((resolve, reject) => {
    \\          const off = window.zilt.on('httpResponse', (p) => {
    \\            if (!p || p.id !== id) return;
    \\            off();
    \\            if (p.err) reject(new Error(p.err));
    \\            else resolve({ status: p.status, body: p.body });
    \\          });
    \\          builtin('__zilt.http', {
    \\            action: 'request', id,
    \\            url: o.url,
    \\            method: o.method ?? 'GET',
    \\            headers: typeof o.headers === 'string' ? o.headers : Object.entries(o.headers ?? {}).map(([k, v]) => k + ': ' + v).join('\\n'),
    \\            body: o.body ?? '',
    \\            timeout_ms: o.timeout_ms ?? 30000,
    \\            proxy: o.proxy,
    \\            insecure_tls: o.insecureTls === true,
    \\            follow_redirects: o.followRedirects !== false,
    \\            parts: (o.multipart ?? []).length > 0 ? (o.multipart ?? []).map((p) => ({ name: p.name, data: p.data ?? '', filename: p.filename, content_type: p.contentType ?? p.content_type })) : null,
    \\          }).catch((e) => { off(); reject(e); });
    \\        });
    \\      },
    \\      // v0.1.20：流式下载（onChunk(bytes, seq) 边到边回调，结束时给完整 Uint8Array）
    \\      stream: (opts, onChunk) => {
    \\        const o = opts ?? {};
    \\        const id = ++httpSeq;
    \\        const chunks = [];
    \\        return new Promise((resolve, reject) => {
    \\          const offChunk = window.zilt.on('httpChunk', (p) => {
    \\            if (!p || p.id !== id) return;
    \\            const bin = atob(p.data);
    \\            const bytes = new Uint8Array(bin.length);
    \\            for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    \\            chunks.push(bytes);
    \\            if (typeof onChunk === 'function') onChunk(bytes, p.seq);
    \\          });
    \\          const off = window.zilt.on('httpResponse', (p) => {
    \\            if (!p || p.id !== id) return;
    \\            off(); offChunk();
    \\            if (p.err) { reject(new Error(p.err)); return; }
    \\            const total = chunks.reduce((n, c) => n + c.length, 0);
    \\            const all = new Uint8Array(total);
    \\            let at = 0;
    \\            for (const c of chunks) { all.set(c, at); at += c.length; }
    \\            resolve({ status: p.status, bytes: all, chunks: chunks.length });
    \\          });
    \\          builtin('__zilt.http', {
    \\            action: 'request', id, stream: true,
    \\            url: o.url,
    \\            method: o.method ?? 'GET',
    \\            headers: typeof o.headers === 'string' ? o.headers : Object.entries(o.headers ?? {}).map(([k, v]) => k + ': ' + v).join('\\n'),
    \\            timeout_ms: o.timeout_ms ?? 60000,
    \\            proxy: o.proxy,
    \\            insecure_tls: o.insecureTls === true,
    \\            follow_redirects: o.followRedirects !== false,
    \\          }).catch((e) => { off(); offChunk(); reject(e); });
    \\        });
    \\      },
    \\      // v0.3.8 E6：multipart 上传（强制 POST）+ 上传进度（onProgress(written, total)）。
    \\      // parts.data 为字符串（encoding: 'base64' 标记二进制）；平台差异：Windows
    \\      // ~10Hz 真进度，Linux 粗粒度两帧（libsoup3 无字节级上传进度 API）。
    \\      upload: (opts) => {
    \\        const o = opts ?? {};
    \\        const id = ++httpSeq;
    \\        return new Promise((resolve, reject) => {
    \\          const offProg = window.zilt.on('httpUploadProgress', (p) => {
    \\            if (!p || p.id !== id) return;
    \\            if (typeof o.onProgress === 'function') o.onProgress(p.written, p.total);
    \\          });
    \\          const off = window.zilt.on('httpResponse', (p) => {
    \\            if (!p || p.id !== id) return;
    \\            off(); offProg();
    \\            if (p.err) reject(new Error(p.err));
    \\            else resolve({ status: p.status, body: p.body });
    \\          });
    \\          builtin('__zilt.http', {
    \\            action: 'upload', id,
    \\            url: o.url,
    \\            headers: typeof o.headers === 'string' ? o.headers : Object.entries(o.headers ?? {}).map(([k, v]) => k + ': ' + v).join('\\n'),
    \\            timeout_ms: o.timeout_ms ?? 60000,
    \\            proxy: o.proxy,
    \\            insecure_tls: o.insecureTls === true,
    \\            follow_redirects: o.followRedirects !== false,
    \\            parts: (o.parts ?? []).map((p) => ({
    \\              name: p.name, data: p.data ?? '', filename: p.filename,
    \\              content_type: p.contentType ?? p.content_type,
    \\              encoding: p.encoding ?? 'text',
    \\            })),
    \\          }).catch((e) => { off(); offProg(); reject(e); });
    \\        });
    \\      },
    \\      // v0.4.1 H14：断点续传分块上传（PATCH + Upload-Offset；状态落盘
    \\      // appData/upload-state，重启续传；failAfter 供演练中断——错误对象
    \\      // 带已持久化 offset）。resolve {offset, total}；onProgress(written,total)
    \\      uploadResumable: (opts) => {
    \\        const o = opts ?? {};
    \\        const id = ++httpSeq;
    \\        let lastOffset = 0;
    \\        return new Promise((resolve, reject) => {
    \\          const offProg = window.zilt.on('httpUploadProgress', (p) => {
    \\            if (!p || p.id !== id) return;
    \\            lastOffset = p.written;
    \\            if (typeof o.onProgress === 'function') o.onProgress(p.written, p.total);
    \\          });
    \\          const off = window.zilt.on('httpResponse', (p) => {
    \\            if (!p || p.id !== id) return;
    \\            off(); offProg();
    \\            let payload = { offset: lastOffset, total: 0 };
    \\            try { payload = JSON.parse(p.body); } catch (_) {}
    \\            if (p.err) reject(Object.assign(new Error(p.err), { offset: payload.offset, total: payload.total }));
    \\            else resolve(payload);
    \\          });
    \\          builtin('__zilt.http', {
    \\            action: 'uploadResumable', id,
    \\            url: o.url, path: o.path,
    \\            chunk_size: o.chunkSize ?? 65536,
    \\            fail_after: o.failAfter ?? 0,
    \\          }).catch((e) => { off(); offProg(); reject(e); });
    \\        });
    \\      },
    \\    },
    \\    // v0.1.16: WebSocket。connect 异步 —— 握手在后台线程执行，立即返回连接 id；
    \\    // open/message/close/error 全走 wsEvent 事件（kind 字段区分）。
    \\    ws: {
    \\      // v0.1.20：wss:// 走 WinHTTP（TLS/代理）；ws:// 仍走自研帧层
    \\      connect: (url, opts) => {
    \\        const id = ++wsSeq;
    \\        const o = opts ?? {};
    \\        return builtin('__zilt.ws', {
    \\          action: 'connect', id, url,
    \\          proxy: o.proxy,
    \\          insecure_tls: o.insecureTls === true,
    \\          headers: typeof o.headers === 'string' ? o.headers : Object.entries(o.headers ?? {}).map(([k, v]) => k + ': ' + v).join('\\n'),
    \\        }).then(() => id);
    \\      },
    \\      send: (id, data) => builtin('__zilt.ws', { action: 'send', id, data: String(data) }),
    \\      close: (id, code, reason) => builtin('__zilt.ws', { action: 'close', id, code: code ?? 1000, reason: reason ?? '' }),
    \\      on: (id, cb) => window.zilt.on('wsEvent', (p) => { if (p && p.id === id) cb(p); }),
    \\    },
    \\    // v0.1.16: 单窗口多 WebView。create 返回 {id}；controller 异步就绪，
    \\    // 早于就绪的 navigate 会排队。子 webview 的 invoke 可用，事件只广播主页面。
    \\    // v0.1.17: create({partition:'login'}) → 独立 Environment + 独立 user data
    \\    // folder（Cookie/localStorage/IndexedDB 与主页面隔离；同名分区复用同一 env）。
    \\    // eval(id, script) 在子 webview 内执行脚本，返回结果（Promise）。
    \\    // v0.11.4: create 支持 userAgent / browserAccelerators（per-webview UA / 快捷键）；
    \\    // reparent / setUserAgent / setBrowserAccelerators / cdp（独立会话 webviewsCdp）。
    \\    webviews: {
    \\      create: (opts) => {
    \\        const o = Object.assign({}, opts ?? {});
    \\        if (o.userAgent !== undefined) o.user_agent = o.userAgent;
    \\        if (o.browserAccelerators !== undefined) o.browser_accelerators = o.browserAccelerators;
    \\        return builtin('__zilt.webviews', Object.assign({ action: 'create' }, o));
    \\      },
    \\      remove: (id) => builtin('__zilt.webviews', { action: 'remove', id }),
    \\      navigate: (id, url) => builtin('__zilt.webviews', { action: 'navigate', id, url }),
    \\      setBounds: (id, x, y, width, height) => builtin('__zilt.webviews', { action: 'setBounds', id, x, y, width, height }),
    \\      focus: (id) => builtin('__zilt.webviews', { action: 'focus', id }),
    \\      list: () => builtin('__zilt.webviews', { action: 'list' }),
    \\      // v0.11.4：把子 webview 迁移到另一个窗口（windowId 缺省 1 = 主窗口）
    \\      reparent: (id, windowId) => builtin('__zilt.webviews', { action: 'reparent', id, window_id: windowId ?? 1 }),
    \\      setUserAgent: (id, ua) => builtin('__zilt.webviews', { action: 'setUserAgent', id, user_agent: String(ua ?? '') }),
    \\      setBrowserAccelerators: (id, on) => builtin('__zilt.webviews', { action: 'setBrowserAccelerators', id, enabled: on !== false }),
    \\      // v0.11.4：子 webview CDP（独立 target/事件名 webviewsCdp，与主 webviewCdp 隔离）
    \\      cdp: (id, method, params) => new Promise((resolve, reject) => {
    \\        const rid = ++childCdpSeq;
    \\        childCdpWaiters.set(rid, { resolve, reject, id });
    \\        builtin('__zilt.webviews', { action: 'cdp', id, method, rid, params_json: JSON.stringify(params ?? {}) })
    \\          .catch((e) => { childCdpWaiters.delete(rid); reject(e); });
    \\      }),
    \\      // eval 异步：Zig 侧 ExecuteScript 完成后发 webviewEval 事件，这里包成 Promise
    \\      eval: (id, script) => {
    \\        const rid = ++webviewEvalSeq;
    \\        return new Promise((resolve, reject) => {
    \\          webviewEvalWaiters.set(rid, { resolve, reject });
    \\          builtin('__zilt.webviews', { action: 'eval', id, rid, script: String(script) }).catch((e) => {
    \\            webviewEvalWaiters.delete(rid);
    \\            reject(e);
    \\          });
    \\        });
    \\      },
    \\    },
    \\    // v0.1.16: 原生对话框。模态（UI 线程阻塞），行为与 Tauri 一致。
    \\    dialog: {
    \\      messageBox: (opts) => builtin('__zilt.dialog', Object.assign({ action: 'messageBox' }, opts ?? {})),
    \\      openFile: (opts) => builtin('__zilt.dialog', Object.assign({ action: 'openFile' }, opts ?? {})),
    \\      saveFile: (opts) => builtin('__zilt.dialog', Object.assign({ action: 'saveFile' }, opts ?? {})),
    \\      pickFolder: (opts) => builtin('__zilt.dialog', Object.assign({ action: 'pickFolder' }, opts ?? {})),
    \\      pickFiles: (opts) => builtin('__zilt.dialog', Object.assign({ action: 'pickFiles' }, opts ?? {})),
    \\    },
    \\    // v0.1.16: 子进程。spawn({id, argv, cwd}) → stdout/stderr/exit 走 processEvent 事件。
    \\    process: {
    \\      spawn: (opts) => builtin('__zilt.process', Object.assign({ action: 'spawn' }, opts ?? {})),
    \\      kill: (id, exitCode) => builtin('__zilt.process', { action: 'kill', id, code: exitCode ?? 1 }),
    \\      list: () => builtin('__zilt.process', { action: 'list' }),
    \\      on: (id, cb) => window.zilt.on('processEvent', (p) => { if (p && p.id === id) cb(p); }),
    \\    },
    \\    // v0.1.17: SQL（默认 SQLite）。params 直接传原生值：number→int/real、string→text、
    \\    // null→nul；也可显式传 {text}/{int}/{real}/'nul' 标记形态。
    \\    // v0.12.5: 可选第 4 参 engine（'sqlite'|'mysql'|'postgresql'|'postgres' 或 {engine:'...'}）；
    \\    // 非 sqlite 时 db 参数填连接 DSN（如 'mysql://user:pass@host:3306/db'）。engine 缺省为 undefined，
    \\    // JSON.stringify 自动省略该键，旧调用完全兼容。
    \\    sql: {
    \\      query: (db, sql, params, engine) => builtin('__zilt.sql', { action: 'query', db, sql: String(sql), params: (params ?? []).map(ziltSqlParam), engine: (engine && typeof engine === 'object') ? engine.engine : engine }),
    \\      execute: (db, sql, params, engine) => builtin('__zilt.sql', { action: 'execute', db, sql: String(sql), params: (params ?? []).map(ziltSqlParam), engine: (engine && typeof engine === 'object') ? engine.engine : engine }),
    \\      // v0.1.22：事务化迁移（sqlite 成功后 PRAGMA user_version = version；mysql/pg 记录 zilt_schema_migrations）
    \\      migrate: (db, version, statements, engine) => builtin('__zilt.sql', {
    \\        action: 'migrate', path: db, version, statements: statements ?? [], engine: (engine && typeof engine === 'object') ? engine.engine : engine,
    \\      }),
    \\    },
    \\    // v0.3.6：SharedBuffer 二进制通道（Zig→JS）。request(size) → Promise<Uint8Array>
    \\    //（载荷确定性可重算校验；rid 匹配 additionalData）。
    \\    binary: {
    \\      request: (size) => new Promise((resolve, reject) => {
    \\        const rid = ++binarySeq;
    \\        let done = false;
    \\        const finish = (fn, v) => { if (!done) { done = true; clearTimeout(timer); off(); fn(v); } };
    \\        const timer = setTimeout(() => finish(reject, new Error('binipc timeout (5s)')), 5000);
    \\        const off = window.zilt.on('__zilt.sharedBuffer', (p) => {
    \\          if (!p || p.rid !== rid) return;
    \\          if (p.error) { finish(reject, new Error(p.error)); return; }
    \\          finish(resolve, p);
    \\        });
    \\        builtin('__zilt.binary', { action: 'request', size: size ?? 0, rid }).then((r) => {
    \\          // 期望 checksum 随 invoke 返回；sharedbufferreceived 到达后比对
    \\          window['__zilt.expected_' + rid] = r;
    \\        }).catch((e) => finish(reject, e));
    \\      }),
    \\    },
;
const runtime_js_tail =
    \\  // v0.1.21：原型冻结（security.freezePrototype）——必须在对象建好之后
    \\  if (window.__ZILT_FREEZE__) {
    \\    try {
    \\      Object.freeze(window.zilt);
    \\      [Object.prototype, Array.prototype, Function.prototype, String.prototype, Number.prototype].forEach(function (p) { Object.freeze(p); });
    \\    } catch (e) {}
    \\  }
    \\  window.zilt.on('webviewEval', (p) => {
    \\    const wait = webviewEvalWaiters.get(p && p.rid);
    \\    if (!wait) return;
    \\    webviewEvalWaiters.delete(p.rid);
    \\    if (p.ok) wait.resolve(p.value); else wait.reject(new Error(p.error || 'eval failed'));
    \\  });
    \\  window.zilt.on('webviewCdp', (p) => {
    \\    const wait = cdpWaiters.get(p && p.rid);
    \\    if (!wait) return;
    \\    cdpWaiters.delete(p.rid);
    \\    if (p.ok) wait.resolve(p.result); else wait.reject(new Error(p.error || 'cdp failed'));
    \\  });
    \\  // v0.11.4：子 webview CDP 结果（载荷带 id，与主 webviewCdp 会话/事件隔离）
    \\  window.zilt.on('webviewsCdp', (p) => {
    \\    const wait = childCdpWaiters.get(p && p.rid);
    \\    if (!wait) return;
    \\    if (p.id != null && p.id !== wait.id) return;
    \\    childCdpWaiters.delete(p.rid);
    \\    if (p.ok) wait.resolve(p.result); else wait.reject(new Error(p.error || 'cdp failed'));
    \\  });
    \\  // v0.11.4：on_new_window hook —— 事件 → 前端 handler → 决策回传
    \\  // 缺省 / 抛错 / 超时（5s）一律 fail-closed 为 deny；同一 request_id 只回一次。
    \\  window.zilt.on('webview.new_window', (p) => {
    \\    if (!p || p.policy !== 'hook' || p.request_id == null) return;
    \\    let done = false;
    \\    const finish = (val) => {
    \\      if (done) return;
    \\      done = true;
    \\      clearTimeout(timer);
    \\      let d = 'deny';
    \\      if (typeof val === 'string') d = val.toLowerCase();
    \\      else if (val === true) d = 'new_window';
    \\      else if (val && typeof val === 'object' && typeof val.action === 'string') d = val.action.toLowerCase();
    \\      if (d === 'allow') d = 'new_window';
    \\      if (d !== 'new_window' && d !== 'external') d = 'deny';
    \\      builtin('__zilt.webview', { action: 'newWindowDecision', rid: p.request_id, decision: d }).catch(() => {});
    \\    };
    \\    const timer = setTimeout(() => finish('deny'), 5000);
    \\    if (!newWindowHandler) { finish('deny'); return; }
    \\    try {
    \\      const r = newWindowHandler({ url: p.url || '', isUserInitiated: !!p.is_user_initiated, policy: p.policy });
    \\      if (r && typeof r.then === 'function') r.then(finish, () => finish('deny'));
    \\      else finish(r);
    \\    } catch (_) { finish('deny'); }
    \\  });
    \\  // v0.3.15 G12：printToPdf 完成回传（rid 匹配）
    \\  window.zilt.on('webviewPdf', (p) => {
    \\    const wait = pdfWaiters.get(p && p.rid);
    \\    if (!wait) return;
    \\    pdfWaiters.delete(p.rid);
    \\    if (p.ok) wait.resolve(p); else wait.reject(new Error('pdf export failed'));
    \\  });
    \\  window.zilt.on('__zilt.evalResult', (p) => {
    \\    const w = evalWaiters.get(p.id);
    \\    if (!w) return;
    \\    evalWaiters.delete(p.id);
    \\    if (p.ok) w.resolve(p.result); else w.reject(new Error(p.error));
    \\  });
    \\  // 自定义标题栏：标记 data-zilt-drag-region 的元素可拖动窗口（按钮/输入除外）
    \\  document.addEventListener('mousedown', (e) => {
    \\    if (e.button !== 0) return;
    \\    if (e.target.closest && e.target.closest('button,input,textarea,select,a')) return;
    \\    const region = e.target.closest ? e.target.closest('[data-zilt-drag-region]') : null;
    \\    if (region) { e.preventDefault(); window.zilt.startDragging(); }
    \\  });
    \\  // v0.3.8 C1L：二进制 IPC 的 evaluate 通道（Linux/WebKitGTK 无 SharedBuffer
    \\  // API → 后端把载荷 base64 编码后 evaluate 调本函数；契约与 Windows
    \\  // sharedbufferreceived 桥一致：同步解码 + 重算 checksum + 期望值比对）。
    \\  window.__ziltSharedBufferArrived = (adJson, b64) => {
    \\    try {
    \\      const bin = atob(b64);
    \\      const bytes = new Uint8Array(bin.length);
    \\      for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    \\      let sum = 0;
    \\      for (let i = 0; i < bytes.length; i++) sum = (sum + bytes[i]) >>> 0;
    \\      // adJson 可为对象字面量（Zig 嵌入 JSON → JS 对象实参）或字符串
    \\      const ad = (typeof adJson === 'string') ? JSON.parse(adJson || '{}') : (adJson || {});
    \\      const expected = window['__zilt.expected_' + ad.rid];
    \\      window['__zilt.expected_' + ad.rid] = undefined;
    \\      window.__ziltDeliver({ zilt: 1, kind: 'event', name: '__zilt.sharedBuffer', payload: {
    \\        rid: ad.rid, size: ad.size, sum: sum,
    \\        match: !!expected && expected.sum === sum && expected.size === bytes.length,
    \\      } });
    \\    } catch (err) {
    \\      // 错误必须可见：rid=0 的 payload 会被等待方忽略（表现为超时），
    \\      // 经 zilt.log 进 Zig 日志才能定位
    \\      try { window.zilt.log('warn', 'sharedBufferArrived error: ' + String(err)); } catch (_) {}
    \\      window.__ziltDeliver({ zilt: 1, kind: 'event', name: '__zilt.sharedBuffer', payload: { rid: 0, error: String(err) } });
    \\    }
    \\  };
    \\  // v1.0.1-i：帧化二进制通道（macOS/Linux WebKit evaluate 通道）。帧格式 ZBF1：
    \\  // magic(4)+flags(1)+seq(4 LE)+total(4 LE)+chunk_len(4 LE)+chunk+fnv1a32(4 LE，
    \\  // 覆盖 header+chunk)。逐帧校验 → 按 rid 累积 → final 帧发射既有
    \\  // __zilt.sharedBuffer 事件（rid/size/sum/match，契约与 Windows SharedBuffer 一致）。
    \\  window.__ziltBinRx = window.__ziltBinRx || {};
    \\  window.__ziltBinaryFrame = (adJson, b64) => {
    \\    let rid = 0;
    \\    try {
    \\      const ad = (typeof adJson === 'string') ? JSON.parse(adJson || '{}') : (adJson || {});
    \\      rid = ad.rid;
    \\      const bin = atob(b64);
    \\      const frame = new Uint8Array(bin.length);
    \\      for (let i = 0; i < bin.length; i++) frame[i] = bin.charCodeAt(i);
    \\      if (frame.length < 21) throw new Error('short frame');
    \\      if (frame[0] !== 0x5a || frame[1] !== 0x42 || frame[2] !== 0x46 || frame[3] !== 0x31) throw new Error('bad magic');
    \\      const dv = new DataView(frame.buffer);
    \\      const flags = frame[4];
    \\      const seq = dv.getUint32(5, true);
    \\      const total = dv.getUint32(9, true);
    \\      const clen = dv.getUint32(13, true);
    \\      if (frame.length !== 17 + clen + 4) throw new Error('length mismatch');
    \\      const chunk = frame.subarray(17, 17 + clen);
    \\      let h = 0x811C9DC5;
    \\      for (let i = 0; i < 17; i++) { h ^= frame[i]; h = Math.imul(h, 0x01000193) >>> 0; }
    \\      for (let i = 0; i < chunk.length; i++) { h ^= chunk[i]; h = Math.imul(h, 0x01000193) >>> 0; }
    \\      if ((h >>> 0) !== dv.getUint32(17 + clen, true)) throw new Error('frame checksum');
    \\      const st = window.__ziltBinRx[rid] || (window.__ziltBinRx[rid] = { seq: 0, total: total, got: 0, sum: 0 });
    \\      if (seq !== st.seq || total !== st.total) throw new Error('frame order');
    \\      st.seq += 1;
    \\      st.got += clen;
    \\      for (let i = 0; i < chunk.length; i++) st.sum = (st.sum + chunk[i]) >>> 0;
    \\      if ((flags & 1) === 0) return;
    \\      delete window.__ziltBinRx[rid];
    \\      if (st.got !== total) throw new Error('total mismatch');
    \\      const expected = window['__zilt.expected_' + rid];
    \\      window['__zilt.expected_' + rid] = undefined;
    \\      window.__ziltDeliver({ zilt: 1, kind: 'event', name: '__zilt.sharedBuffer', payload: {
    \\        rid: rid, size: total, sum: st.sum >>> 0,
    \\        match: !!expected && expected.sum === (st.sum >>> 0) && expected.size === total,
    \\      } });
    \\    } catch (err) {
    \\      try { delete window.__ziltBinRx[rid]; } catch (_) {}
    \\      try { window.zilt.log('warn', 'binaryFrame error: ' + String(err)); } catch (_) {}
    \\      window.__ziltDeliver({ zilt: 1, kind: 'event', name: '__zilt.sharedBuffer', payload: { rid: 0, error: String(err) } });
    \\    }
    \\  };
    \\  // v0.3.6：SharedBuffer → 统一事件桥。getBuffer() 必须在处理器内同步调用
    \\  //（WebView2 语义：事件返回后缓冲失效），checksum 由 JS 侧重算后回传。
    \\  if (window.chrome && window.chrome.webview) {
    \\    window.chrome.webview.addEventListener('sharedbufferreceived', (e) => {
    \\      try {
    \\        const ab = e.getBuffer(); // ArrayBuffer 本体（非视图）
    \\        const bytes = new Uint8Array(ab);
    \\        let sum = 0;
    \\        for (let i = 0; i < bytes.length; i++) sum = (sum + bytes[i]) >>> 0;
    \\        const ad = e.additionalData || {};
    \\        const expected = window['__zilt.expected_' + ad.rid];
    \\        window['__zilt.expected_' + ad.rid] = undefined;
    \\        window.__ziltDeliver({ zilt: 1, kind: 'event', name: '__zilt.sharedBuffer', payload: {
    \\          rid: ad.rid, size: ad.size, sum: sum,
    \\          match: !!expected && expected.sum === sum && expected.size === bytes.length,
    \\        } });
    \\      } catch (err) {
    \\        window.__ziltDeliver({ zilt: 1, kind: 'event', name: '__zilt.sharedBuffer', payload: { rid: 0, error: String(err) } });
    \\      }
    \\    });
    \\  }
    \\  window.zilt.on('__reload', () => window.location.reload());
    \\})();
    \\  // v0.4.2 H17：拖出常驻 drag source（opt-in——window.__ZILT_DRAG_SOURCE__
    \\  // 由创建期注入；仅 uri-list 类拖拽桥接为 dragStartUp 事件，文本选择不受影响）。
    \\  // 该段位于 IIFE 之外（桥接需 document 存在；标记注入先于 runtime）。
    \\  if (window.__ZILT_DRAG_SOURCE__ && !window.__ZILT_DRAG_SOURCE_WIRED__) {
    \\    window.__ZILT_DRAG_SOURCE_WIRED__ = true;
    \\    document.addEventListener('dragstart', (e) => {
    \\      try {
    \\        const dt = e.dataTransfer;
    \\        if (!dt || !dt.types || !Array.prototype.includes.call(dt.types, 'text/uri-list')) return;
    \\        const list = dt.getData('text/uri-list');
    \\        const files = (list || '').split(/[\r\n]+/).map((s) => s.trim()).filter((s) => s && !s.startsWith('#'));
    \\        if (files.length === 0) return;
    \\        e.preventDefault();
    \\        window.zilt.emit('dragStartUp', { files: files });
    \\      } catch (_) {}
    \\    }, true);
    \\  }
    \\
;

/// v0.11.5：页内 DevTools 元素检查器（点选高亮 / 布局 / 源码位置 / 无障碍告警）。
/// 独立 JS 文件避免继续膨胀 ipc.zig；运行时拼在 `window.zilt` 建好后、原型冻结前。
const runtime_inspector_js = @embedFile("runtime_inspector.js");

pub const runtime_js = runtime_js_head ++ "\n" ++
    "    version: '" ++ runtime_version ++ "',\n" ++
    "  };\n" ++
    "  window.zilt.inspector = (" ++ runtime_inspector_js ++ ")(window.zilt);\n" ++
    runtime_js_tail;

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "v0.3.10 C2: decodeIsolated 密封往返 + 明文伪造区分" {
    const key_hex = "1122334455667788" ++ "1122334455667788" ++ "1122334455667788" ++ "1122334455667788";
    const key = try isolation.keyFromHex(key_hex);

    // 密封 invoke（签名覆盖明文 method/args）
    var nonce: [16]u8 = undefined;
    for (&nonce, 0..) |*b, i| b.* = @truncate(i *% 7 +% 3);
    const nonce_hex = isolation.nonceHex(nonce);
    const sig = isolation.signJson(key, "greet", "{\"name\":\"iso\"}", &nonce_hex);
    var sig_hex: [64]u8 = undefined;
    for (sig, 0..) |b, i| {
        sig_hex[i * 2] = "0123456789abcdef"[(b >> 4) & 0xF];
        sig_hex[i * 2 + 1] = "0123456789abcdef"[b & 0xF];
    }
    const raw = try std.fmt.allocPrint(testing.allocator, "{{\"zilt\":1,\"kind\":\"invoke\",\"id\":7,\"method\":\"greet\",\"args\":{{\"name\":\"iso\"}},\"sealed\":{{\"n\":\"{s}\",\"s\":\"{s}\"}}}}", .{ nonce_hex, sig_hex });
    defer testing.allocator.free(raw);
    var d = try decodeIsolated(testing.allocator, raw, key);
    defer d.deinit();
    try testing.expect(d.msg == .invoke);
    try testing.expect(d.msg.invoke.seal != null);
    try testing.expectEqual(@as(u64, 7), d.msg.invoke.id);
    try testing.expectEqualStrings("greet", d.msg.invoke.method);
    try testing.expectEqualStrings("{\"name\":\"iso\"}", d.msg.invoke.args_json);

    // 校验签名通过（模拟分发层）
    var cache = isolation.ReplayCache{};
    try testing.expect(isolation.verifyJson(&cache, key, d.msg.invoke.seal.?.nonce_hex, d.msg.invoke.method, d.msg.invoke.args_json, d.msg.invoke.seal.?.sig_hex));

    // 篡改 args → 签名不符
    const tampered_raw = try std.fmt.allocPrint(testing.allocator, "{{\"zilt\":1,\"kind\":\"invoke\",\"id\":8,\"method\":\"greet\",\"args\":{{\"name\":\"hacked\"}},\"sealed\":{{\"n\":\"{s}\",\"s\":\"{s}\"}}}}", .{ nonce_hex, sig_hex });
    defer testing.allocator.free(tampered_raw);
    var d2 = try decodeIsolated(testing.allocator, tampered_raw, key);
    defer d2.deinit();
    try testing.expect(d2.msg == .invoke);
    try testing.expect(!isolation.verifyJson(&cache, key, d2.msg.invoke.seal.?.nonce_hex, d2.msg.invoke.method, d2.msg.invoke.args_json, d2.msg.invoke.seal.?.sig_hex));

    // 无密钥（iso=null）时密封消息 → ignore
    var d3 = try decodeIsolated(testing.allocator, raw, null);
    defer d3.deinit();
    try testing.expect(d3.msg == .ignore);
}

test "v0.11.5: runtime_js exposes commands.metadata" {
    try testing.expect(std.mem.indexOf(u8, runtime_js, "__zilt.commands.metadata") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "commands: {") != null);
    // v0.11.5：DevTools 元素检查器（挂到 window.zilt 且位于原型冻结之前）
    const insp_at = std.mem.indexOf(u8, runtime_js, "window.zilt.inspector = (function ziltInspector") orelse
        return error.TestUnexpectedResult;
    const freeze_at = std.mem.indexOf(u8, runtime_js, "Object.freeze(window.zilt)") orelse
        return error.TestUnexpectedResult;
    try testing.expect(insp_at < freeze_at);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "aria-hidden-focus") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "img-alt") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "input-label") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "report: function (target)") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "pick: function ()") != null);
}

test "v0.11.1: runtime_js exposes mobile.push.register" {
    try testing.expect(std.mem.indexOf(u8, runtime_js, "pushNotification") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "action: 'pushRegister'") != null);
}

test "v0.11.4: runtime_js exposes on_new_window hook and child webview ops" {
    try testing.expect(std.mem.indexOf(u8, runtime_js, "onNewWindow: (handler)") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "newWindowDecision") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "webviewsCdp") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "reparent: (id, windowId)") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "setBrowserAccelerators") != null);
    try testing.expect(std.mem.indexOf(u8, runtime_js, "o.browser_accelerators") != null);
    // 缺省 / 超时 fail-closed（定时器回 deny）
    try testing.expect(std.mem.indexOf(u8, runtime_js, "setTimeout(() => finish('deny'), 5000)") != null);
}

test "v0.1.23: runtime_js 的版本号来自 version.zig（拼接无语法破坏）" {
    const expected = "    version: '" ++ runtime_version ++ "',\n";
    const at = std.mem.indexOf(u8, runtime_js, expected) orelse {
        std.debug.print("runtime_js 未找到版本行，前 200 字节：{s}\n", .{runtime_js[0..@min(200, runtime_js.len)]});
        return error.VersionLineMissing;
    };
    // 版本行必须自成一行（前后都是换行），否则拼进 JS 会破坏语法
    try testing.expect(at == 0 or runtime_js[at - 1] == '\n');
}

test "v0.8.2: runtime_js exposes plugin settings and setSetting" {
    try testing.expect(std.mem.indexOf(
        u8,
        runtime_js,
        "settings: (name) => builtin('__zilt.plugins', { action: 'settings', name }),",
    ) != null);
    try testing.expect(std.mem.indexOf(
        u8,
        runtime_js,
        "setSetting: (name, key, value) => builtin('__zilt.plugins', {",
    ) != null);
    try testing.expect(std.mem.indexOf(
        u8,
        runtime_js,
        "action: 'setSetting', name, key, value: JSON.stringify(value),",
    ) != null);
}

const TestCommands = struct {
    pub fn add(_: Context, args: struct { a: f64, b: f64 }) !f64 {
        return args.a + args.b;
    }
    pub fn greet(ctx: Context, args: struct { name: []const u8 }) !struct { message: []const u8, length: usize } {
        const msg = try std.fmt.allocPrint(ctx.allocator, "Hello, {s}!", .{args.name});
        return .{ .message = msg, .length = msg.len };
    }
    pub fn failNow(_: Context, args: struct {}) !void {
        _ = args;
        return error.DemoFailure;
    }
    pub fn noArgs(ctx: Context) !struct { ok: bool } {
        _ = ctx;
        ctx_ok = true;
        return .{ .ok = true };
    }
    var ctx_ok: bool = false;
};

const TestEvents = struct {
    pub var last_name: []const u8 = "";
    pub var last_msg: []const u8 = "";
    pub fn frontendLog(_: Context, payload: struct { msg: []const u8 }) void {
        last_name = "frontendLog";
        last_msg = payload.msg;
    }
};

fn testEmit(backend: *anyopaque, window_id: u32, message_json: []const u8) void {
    _ = window_id;
    const list: *std.ArrayList(u8) = @ptrCast(@alignCast(backend));
    list.appendSlice(testing.allocator, message_json) catch {};
    testing.allocator.free(message_json); // 模拟后端用 msg_allocator 释放的契约
}
fn testQuit(backend: *anyopaque, code: u8) void {
    _ = backend;
    _ = code;
}

fn testContext(allocator: std.mem.Allocator, backend: *anyopaque) Context {
    return .{
        .allocator = allocator,
        .msg_allocator = testing.allocator,
        .backend = backend,
        .emit_fn = testEmit,
        .quit_fn = testQuit,
    };
}

test "decode: invoke / event / ignore" {
    var d = try decode(testing.allocator, "{\"zilt\":1,\"kind\":\"invoke\",\"id\":7,\"method\":\"add\",\"args\":{\"a\":2,\"b\":3}}");
    defer d.deinit();
    try testing.expect(d.msg == .invoke);
    try testing.expectEqual(@as(u64, 7), d.msg.invoke.id);
    try testing.expectEqualStrings("add", d.msg.invoke.method);
    try testing.expectEqualStrings("{\"a\":2,\"b\":3}", d.msg.invoke.args_json);

    var d2 = try decode(testing.allocator, "{\"zilt\":1,\"kind\":\"event\",\"name\":\"x\",\"payload\":[1,2]}");
    defer d2.deinit();
    try testing.expect(d2.msg == .event);
    try testing.expectEqualStrings("[1,2]", d2.msg.event.payload_json);

    var d3 = try decode(testing.allocator, "not json at all");
    defer d3.deinit();
    try testing.expect(d3.msg == .ignore);

    var d4 = try decode(testing.allocator, "{\"hello\":\"world\"}");
    defer d4.deinit();
    try testing.expect(d4.msg == .ignore);
}

test "dispatch: invoke with args, error, no-args" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ctx = testContext(arena.allocator(), undefined);

    const r1 = try dispatch(TestCommands, ctx, "add", "{\"a\":2,\"b\":3}");
    try testing.expectEqualStrings("5", r1);

    const r2 = try dispatch(TestCommands, ctx, "greet", "{\"name\":\"Zilt\"}");
    try testing.expectEqualStrings("{\"message\":\"Hello, Zilt!\",\"length\":12}", r2);

    try testing.expectError(error.DemoFailure, dispatch(TestCommands, ctx, "failNow", "{}"));
    try testing.expectError(error.UnknownCommand, dispatch(TestCommands, ctx, "nope", "{}"));

    const r3 = try dispatch(TestCommands, ctx, "noArgs", "null");
    try testing.expectEqualStrings("{\"ok\":true}", r3);
}

test "events: dispatch handled / unhandled" {
    const ctx = testContext(testing.allocator, undefined);
    try testing.expect(dispatchEvent(TestEvents, ctx, "frontendLog", "{\"msg\":\"hi\"}"));
    try testing.expectEqualStrings("hi", TestEvents.last_msg);
    try testing.expect(!dispatchEvent(TestEvents, ctx, "unknownEvent", "null"));
}

test "encode: resolve / reject / event" {
    const r = try encodeResolve(testing.allocator, 3, "{\"x\":1}");
    defer testing.allocator.free(r);
    try testing.expectEqualStrings("{\"zilt\":1,\"kind\":\"resolve\",\"id\":3,\"result\":{\"x\":1}}", r);

    const j = try encodeReject(testing.allocator, 4, "Oops");
    defer testing.allocator.free(j);
    try testing.expectEqualStrings("{\"zilt\":1,\"kind\":\"reject\",\"id\":4,\"error\":\"Oops\"}", j);

    const e = try encodeEvent(testing.allocator, "tick", "{\"n\":1}");
    defer testing.allocator.free(e);
    try testing.expectEqualStrings("{\"zilt\":1,\"kind\":\"event\",\"name\":\"tick\",\"payload\":{\"n\":1}}", e);
}

test "context.emit marshals encoded event" {
    var captured: std.ArrayList(u8) = .empty;
    defer captured.deinit(testing.allocator);
    const ctx = testContext(testing.allocator, @ptrCast(&captured));
    ctx.emit("tick", .{ .n = 5 });
    try testing.expectEqualStrings("{\"zilt\":1,\"kind\":\"event\",\"name\":\"tick\",\"payload\":{\"n\":5}}", captured.items);
}

const WindowCap = struct {
    cmd: ?WindowCmd = null,
    window_id: u32 = 0,
    spawned: ?WindowOptions = null,
    clip: ?[]const u8 = null,
};

fn capWindow(backend: *anyopaque, window_id: u32, cmd: WindowCmd) bool {
    const cap: *WindowCap = @ptrCast(@alignCast(backend));
    cap.cmd = cmd;
    cap.window_id = window_id;
    return true;
}
fn capSpawn(backend: *anyopaque, opts: WindowOptions) anyerror!?u32 {
    const cap: *WindowCap = @ptrCast(@alignCast(backend));
    cap.spawned = opts;
    return 9;
}
fn capClipWrite(backend: *anyopaque, text: []const u8) bool {
    const cap: *WindowCap = @ptrCast(@alignCast(backend));
    cap.clip = text;
    return true;
}

test "context.window/newWindow/clipboard 走回调" {
    var cap: WindowCap = .{};
    const ctx = Context{
        .allocator = testing.allocator,
        .msg_allocator = testing.allocator,
        .backend = @ptrCast(&cap),
        .window_id = 3,
        .emit_fn = testEmit,
        .quit_fn = testQuit,
        .window_fn = capWindow,
        .spawn_window_fn = capSpawn,
        .clipboard_write_fn = capClipWrite,
    };

    ctx.windowSetTitle("新标题");
    try testing.expect(std.meta.activeTag(cap.cmd.?) == .set_title);
    try testing.expectEqualStrings("新标题", cap.cmd.?.set_title);
    try testing.expectEqual(@as(u32, 3), cap.window_id);

    ctx.windowSetFullscreen(true);
    try testing.expect(std.meta.activeTag(cap.cmd.?) == .fullscreen);
    try testing.expect(cap.cmd.?.fullscreen);

    ctx.windowMinimize();
    try testing.expect(std.meta.activeTag(cap.cmd.?) == .minimize);

    const id = try ctx.newWindow(.{ .title = "子窗口", .width = 400, .height = 300 });
    try testing.expectEqual(@as(u32, 9), id);
    try testing.expectEqualStrings("子窗口", cap.spawned.?.title);

    try ctx.clipboardWriteText("hello");
    try testing.expectEqualStrings("hello", cap.clip.?);
}

test "v0.11.4: Context.newWindow 透传 WindowLimitReached，其它后端错误归并" {
    var dummy: u8 = 0;
    const full = struct {
        fn spawn(_: *anyopaque, _: WindowOptions) anyerror!?u32 {
            return error.WindowLimitReached;
        }
    }.spawn;
    const broken = struct {
        fn spawn(_: *anyopaque, _: WindowOptions) anyerror!?u32 {
            return error.WebViewCallFailed;
        }
    }.spawn;
    const ctx = Context{
        .allocator = testing.allocator,
        .msg_allocator = testing.allocator,
        .backend = @ptrCast(&dummy),
        .emit_fn = testEmit,
        .quit_fn = testQuit,
    };
    var ctx_full = ctx;
    ctx_full.spawn_window_fn = full;
    try testing.expectError(error.WindowLimitReached, ctx_full.newWindow(.{}));
    var ctx_broken = ctx;
    ctx_broken.spawn_window_fn = broken;
    try testing.expectError(error.WindowCreateFailed, ctx_broken.newWindow(.{}));
}

test "metas reflect command signatures" {
    const metas = comptime commandMetas(TestCommands);
    try testing.expectEqual(@as(usize, 4), metas.len);
    try testing.expectEqualStrings("add", metas[0].name);
    try testing.expect(metas[0].result == f64);
    try testing.expect(metas[2].result == void); // failNow
    try testing.expect(metas[3].args == null); // noArgs
}

test "v0.1.18: cursor kind names" {
    try testing.expectEqual(CursorKind.arrow, CursorKind.fromName("default").?);
    try testing.expectEqual(CursorKind.arrow, CursorKind.fromName("ARROW").?);
    try testing.expectEqual(CursorKind.ibeam, CursorKind.fromName("text").?);
    try testing.expectEqual(CursorKind.hand, CursorKind.fromName("pointer").?);
    try testing.expectEqual(CursorKind.not_allowed, CursorKind.fromName("not-allowed").?);
    try testing.expectEqual(CursorKind.size_ns, CursorKind.fromName("ns-resize").?);
    try testing.expectEqual(CursorKind.size_ew, CursorKind.fromName("ew-resize").?);
    try testing.expectEqual(CursorKind.move, CursorKind.fromName("grabbing").?);
    try testing.expect(CursorKind.fromName("nope") == null);
}

test "v0.2.6: resolveCloseRequested — null 跟随 config，显式值覆盖" {
    // null = 跟随应用级配置
    try testing.expectEqual(false, resolveCloseRequested(null, false));
    try testing.expectEqual(true, resolveCloseRequested(null, true));
    // 显式值覆盖配置
    try testing.expectEqual(true, resolveCloseRequested(true, false));
    try testing.expectEqual(false, resolveCloseRequested(false, true));
}
