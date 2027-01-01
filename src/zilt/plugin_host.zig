//! v0.7.0 插件宿主（docs/ZILT.md §4：进程外插件，MCP stdio 子集）。
//!
//! 职责：
//!   - 装载：Config.plugins 来源（path 本地 / git:* 由 v0.7.1 zilt add 落地为 path）
//!     → 读 `zilt-plugin.json` → manifest 校验（plugin_manifest）→ deny 装载校验
//!   - 懒启动：首个命令触达时 spawn entry（stdio 管道）→ MCP initialize → tools/list
//!     （宿主校验 tools ⊆ manifest provides，多出即杀进程拒绝）
//!   - 命令路由：`plugin.method` → tools/call → 结果 JSON 原样回 dispatch
//!   - 事件面：宿主事件按 manifest `subscribes` 经 notification 转发；插件 notification
//!     经 manifest `provides.events` 白名单转宿主 emit
//!   - v0.7.6：宿主代理——插件反向 JSON-RPC `zilt/fs`（scope/逃逸/大小/ACL 校验后
//!     经平台回调执行）；是**协作式边界**，恶意插件仍可直接 syscall（威胁模型写明）
//!   - 生命周期：空闲回收（last_used 超时）、应用退出 on_drop（SIGTERM → 宽限 → kill）
//!
//! 线程模型：每插件一个 reader 线程（stdout 行 → 队列 / 反向请求就地处理）；工具调用
//! 同步等待匹配 id（超时 10s）。dispatch 运行在 IPC 线程——阻塞上限即超时上限
//!（文档化；异步化列后续）。

const std = @import("std");
const plugin_kit = @import("plugin_kit");
const Io = std.Io;

/// 0.17 无 std.Thread.Mutex——自旋锁（server_session 同款：注册表跨线程拿不到 io 实例）。
fn spinLock(cell: *std.atomic.Value(bool)) void {
    while (cell.swap(true, .acq_rel)) {
        std.atomic.spinLoopHint();
    }
}
fn spinUnlock(cell: *std.atomic.Value(bool)) void {
    cell.store(false, .release);
}

/// 临界区里有文件/管道 I/O 时用的互斥：先短自旋，再 `sched_yield` 让出。
/// 纯自旋在少核机器上会把持锁线程饿死（持锁者没机会跑完 = 活锁）。
/// Zig 0.17 没有 std.Thread.Mutex（只剩需要 Io 的 std.Io.Mutex），故就地实现。
fn yieldLock(cell: *std.atomic.Value(bool)) void {
    var spins: u32 = 0;
    while (cell.swap(true, .acq_rel)) {
        spins += 1;
        if (spins < 64) {
            std.atomic.spinLoopHint();
        } else {
            std.Thread.yield() catch {};
        }
    }
}
fn yieldUnlock(cell: *std.atomic.Value(bool)) void {
    cell.store(false, .release);
}
const plugin_manifest = @import("plugin_manifest.zig");
const plugin_settings = @import("plugin_settings.zig");
const fs_api = @import("fs_api.zig");
const net = @import("net.zig");
const log = @import("log.zig");

pub const Manifest = plugin_manifest.Manifest;

/// v0.8.2：平台无关的插件菜单项；所有字符串由 menuEntries 的调用方分配器持有。
pub const MenuEntry = struct {
    plugin: []const u8,
    id: []const u8, // namespaced: plugin:<name>:<manifest-id>
    location: plugin_manifest.MenuLocation,
    label: []const u8,
    command: []const u8,
    accel: ?[]const u8,
};

fn freeMenuEntry(alloc: std.mem.Allocator, entry: MenuEntry) void {
    alloc.free(entry.plugin);
    alloc.free(entry.id);
    alloc.free(entry.label);
    alloc.free(entry.command);
    if (entry.accel) |accel| alloc.free(accel);
}

fn dupeMenuEntry(
    alloc: std.mem.Allocator,
    plugin: []const u8,
    menu: plugin_manifest.MenuContribution,
) !MenuEntry {
    const plugin_copy = try alloc.dupe(u8, plugin);
    errdefer alloc.free(plugin_copy);
    const id = try std.fmt.allocPrint(alloc, "plugin:{s}:{s}", .{ plugin, menu.id });
    errdefer alloc.free(id);
    const label = try alloc.dupe(u8, menu.label);
    errdefer alloc.free(label);
    const command = try alloc.dupe(u8, menu.command);
    errdefer alloc.free(command);
    const accel = if (menu.accel) |value| try alloc.dupe(u8, value) else null;
    errdefer if (accel) |value| alloc.free(value);
    return .{
        .plugin = plugin_copy,
        .id = id,
        .location = menu.location,
        .label = label,
        .command = command,
        .accel = accel,
    };
}

/// 已生成的 id 与 manifest 中的 plugin/menu id 是否指向同一个名字空间。
fn menuIdMatches(entry: MenuEntry, plugin: []const u8, id: []const u8) bool {
    const prefix = "plugin:";
    if (!std.mem.startsWith(u8, entry.id, prefix)) return false;
    const rest = entry.id[prefix.len..];
    const separator = std.mem.indexOfScalar(u8, rest, ':') orelse return false;
    return std.mem.eql(u8, rest[0..separator], plugin) and
        std.mem.eql(u8, rest[separator + 1 ..], id);
}

pub const Error = error{
    PluginNotFound,
    PluginDisabled, // 平台缺 entry / deny 冲突
    ManifestInvalid,
    SpawnFailed,
    HandshakeFailed,
    ToolsMismatch,
    MethodNotProvided,
    CallTimeout,
    CallFailed,
    OutOfMemory,
};

const EMPTY_SETTINGS_SCHEMA = "{\"type\":\"object\",\"properties\":{}}";

/// Config.plugins 的一个来源（DESIGN §1.4）。
pub const Source = struct {
    /// "git:owner/repo"（v0.7.1 zilt add 落地为磁盘路径）或本地路径
    path: []const u8,
};

// ---------------------------------------------------------------------------
// v0.7.6：宿主 fs 代理（docs/ZILT.md §4.4）
// ---------------------------------------------------------------------------

pub const FsOp = enum {
    read,
    write,
    list,
    stat,

    fn fromName(s: []const u8) ?FsOp {
        if (std.mem.eql(u8, s, "read")) return .read;
        if (std.mem.eql(u8, s, "write")) return .write;
        if (std.mem.eql(u8, s, "list")) return .list;
        if (std.mem.eql(u8, s, "stat")) return .stat;
        return null;
    }
};

/// 已通过宿主三层校验（scope 名 / 相对路径逃逸 / manifest ACL glob）的请求。
pub const FsRequest = struct {
    op: FsOp,
    scope: fs_api.Scope,
    /// 相对 scope 根的路径（isSafeRelative 已通过）
    path: []const u8,
    /// write 的载荷（base64 已解码；其它 op 为空）
    data: []const u8 = "",
    /// v0.7.8：read 起始偏移（字节）
    offset: u64 = 0,
    /// v0.7.8：read 长度上限（null = 读剩余全部）
    len: ?usize = null,
    /// v0.7.8：write 追加（而非整文件覆盖）
    append: bool = false,
};

pub const FsEntry = struct {
    name: []const u8,
    dir: bool,
    size: u64,
};

pub const FsStat = struct {
    dir: bool,
    size: u64,
};

pub const FsFailure = enum {
    scope_unavailable,
    not_found,
    io_failed,
    too_large,
};

pub const FsOut = union(enum) {
    data: []const u8,
    written: usize,
    entries: []const FsEntry,
    stat: FsStat,
    failure: FsFailure,
};

/// 平台注入：scope 根解析 + 文件 IO。结果分配在 host 传入的 arena，平台无需释放。
pub const ExecFsFn = *const fn (user: ?*anyopaque, alloc: std.mem.Allocator, req: *const FsRequest) FsOut;

/// v0.7.8：反向代理执行上下文（前向兼容：`buildProxyResponse` 保留旧形态的包装）。
pub const ProxyCtx = struct {
    fs_scopes: []const []const u8 = &.{},
    http_scopes: []const []const u8 = &.{},
    opts: Options = .{},
    /// 取消标志（worker 执行前后检查；置位 → `Cancelled`）
    cancel: ?*std.atomic.Value(bool) = null,
    /// 分块回调（`stream:true` 时按块回调；data_b64 为该块 base64）
    chunk_fn: ?*const fn (user: ?*anyopaque, id: u32, kind: []const u8, seq: u32, data_b64: []const u8) void = null,
    chunk_user: ?*anyopaque = null,
    /// v0.8.1：运行时授权钩子（null = 只按 manifest 放行，v0.7 行为）
    authorize: ?*const fn (user: ?*anyopaque, kind: plugin_acl.Kind, resource: []const u8) bool = null,
    auth_user: ?*anyopaque = null,
    /// v0.8.2：zilt/settings 的插件身份与声明 schema（null = 空 schema）
    plugin_name: []const u8 = "",
    settings_schema: ?[]const u8 = null,

    fn cancelled(self: ProxyCtx) bool {
        const c = self.cancel orelse return false;
        return c.load(.acquire);
    }
};

// ---------------------------------------------------------------------------
// v0.7.6：宿主 http 代理（docs/ZILT.md §4.4）
// ---------------------------------------------------------------------------

pub const HttpMethod = enum { GET, POST, PUT, PATCH, DELETE, HEAD };

pub fn httpMethodName(m: HttpMethod) []const u8 {
    return switch (m) {
        .GET => "GET",
        .POST => "POST",
        .PUT => "PUT",
        .PATCH => "PATCH",
        .DELETE => "DELETE",
        .HEAD => "HEAD",
    };
}

fn httpMethodFromName(s: []const u8) ?HttpMethod {
    const eql = std.ascii.eqlIgnoreCase;
    if (eql(s, "GET")) return .GET;
    if (eql(s, "POST")) return .POST;
    if (eql(s, "PUT")) return .PUT;
    if (eql(s, "PATCH")) return .PATCH;
    if (eql(s, "DELETE")) return .DELETE;
    if (eql(s, "HEAD")) return .HEAD;
    return null;
}

pub const HttpHeader = struct {
    name: []const u8,
    value: []const u8,
};

/// 已通过宿主校验（scheme / manifest URL glob / 头/体大小 / 超时上限）的请求。
pub const HttpRequest = struct {
    method: HttpMethod,
    url: []const u8,
    headers: []const HttpHeader,
    body: []const u8 = "",
    timeout_ms: u32 = HTTP_MAX_TIMEOUT_MS,
};

pub const HttpFailure = enum {
    unavailable,
    unsupported,
    blocked,
    too_large,
    timeout,
    io_failed,
};

pub const HttpResponse = union(enum) {
    ok: struct {
        status: u16,
        body: []const u8,
    },
    failure: HttpFailure,
};

/// 平台注入：同步 HTTP 请求（响应体分配在 host 传入的 arena）。
pub const ExecHttpFn = *const fn (user: ?*anyopaque, alloc: std.mem.Allocator, req: *const HttpRequest) HttpResponse;

/// v0.7.6 上限：响应/请求体 8 MiB；超时 15s（同步执行占用插件 reader 线程）。
pub const HTTP_MAX_BODY: usize = 8 * 1024 * 1024;
pub const HTTP_MAX_TIMEOUT_MS: u32 = 15_000;
const HTTP_MAX_HEADERS = 32;
const HTTP_MAX_HEADER_BYTES = 16 * 1024;
const HTTP_MAX_URL_BYTES = 8192;

pub const Options = struct {
    /// 插件目录（path 来源相对应用 cwd；demo 插件在 plugins/ 下）
    sources: []const Source = &.{},
    /// 应用 deny_commands（ACL 第一层：装载校验 + 第二层：调用拦截）
    deny_commands: []const []const u8 = &.{},
    /// 空闲回收秒数
    idle_secs: u32 = 120,
    /// 工具调用超时秒数
    call_timeout_secs: u32 = 10,
    /// 插件事件出站回调（宿主 emit → JS）。name = 事件名（白名单后），payload_json 原样
    emit_event: ?*const fn (user: ?*anyopaque, event_name: []const u8, payload_json: []const u8) void = null,
    emit_user: ?*anyopaque = null,
    /// v0.7.6：zilt/fs 代理执行回调（平台注入；null = 代理不可用 → ScopeUnavailable）
    exec_fs_fn: ?ExecFsFn = null,
    exec_fs_user: ?*anyopaque = null,
    /// v0.7.6：代理读写上限（测试可调小；默认 32 MiB）
    fs_limits: fs_api.Limits = .{},
    /// v0.7.6：zilt/http 代理执行回调（null = Unavailable）
    exec_http_fn: ?ExecHttpFn = null,
    exec_http_user: ?*anyopaque = null,
    /// v0.7.6：http 请求/响应体上限（测试可调小；默认 8 MiB）
    http_max_body: usize = HTTP_MAX_BODY,
    /// v0.7.7：应用数据根（`<appData>`）——插件日志与状态快照落 `<root>/plugins/`。
    /// null = 不落盘（单测/无 appData 环境）：日志只进 zilt.log，`plugin status` 无快照。
    app_data_root: ?[]const u8 = null,
    /// v0.7.7：退避重启窗口与上限（DESIGN §1.3：5 分钟窗口内最多 3 次）
    restart_window_ms: i64 = 5 * 60 * 1000,
    restart_max: u32 = 3,
    /// v0.7.7：单插件日志轮转阈值（4 MiB × 3 轮）
    log_max_bytes: usize = 4 * 1024 * 1024,
    /// v0.7.7：崩溃后退避基准（测试可调小；实际 1s/2s/4s）
    restart_base_ms: u64 = 1000,
    /// v0.7.7：Child.Id → PID（Windows 的 Id 是 HANDLE，需要平台转换；null = 报 0）
    child_pid_fn: ?*const fn (std.process.Child.Id) u32 = null,
    /// v0.7.8：反向代理并发（每插件 / 全局）——超限回 `Busy` 而不是阻塞 reader
    proxy_per_plugin: u32 = 4,
    proxy_global: u32 = 16,
    /// v0.7.8：流式分块大小（fs 读；http 响应切块）
    proxy_chunk_bytes: usize = 64 * 1024,
    /// v0.8.0：沙箱模式 + 本机可用隔离手段（后端 init 时 detect）
    sandbox_mode: plugin_sandbox.Mode = .auto,
    sandbox_available: plugin_sandbox.Kind = .cooperative,
    /// 显式 JS 插件运行时路径（来自环境变量 ZILT_PLUGIN_NODE 或后端注入）；null/空串 = 走默认解析顺序。
    js_runtime_path: ?[]const u8 = null,
    /// v0.8.0：Job Object 模式在 spawn 后把子进程加入 Job（Windows 注入；失败即杀）
    apply_job_fn: ?*const fn (user: ?*anyopaque, child_id: std.process.Child.Id) bool = null,
    apply_job_user: ?*anyopaque = null,
    /// v0.11.3：AppContainer 强制隔离启动钩子（Windows 注入；kind == .appcontainer 时替代
    /// std.process.spawn；失败返回错误 → 插件不启动，绝不静默降级）
    spawn_appcontainer_fn: ?*const fn (
        user: ?*anyopaque,
        alloc: std.mem.Allocator,
        argv: []const []const u8,
        plugin_root: []const u8,
        plugin_name: []const u8,
    ) anyerror!std.process.Child = null,
    spawn_appcontainer_user: ?*anyopaque = null,
    /// v0.8.1：运行时权限策略（allow/prompt/deny）+ 持久化 ACL 路径
    permission_policy: plugin_acl.Policy = .allow,
    acl_path: ?[]const u8 = null,
    /// prompt 等待前端的超时（超时按拒绝处理）
    prompt_timeout_ms: u32 = 30_000,
    /// v0.8.2：插件设置 schema/值/文件上限（测试可调小）
    settings_limits: plugin_settings.Limits = .{},
    /// v0.8.2：插件菜单注册表变化回调（loadAll 完成后调用；不得持 self.lock）
    menu_changed_fn: ?*const fn (user: ?*anyopaque) void = null,
    menu_user: ?*anyopaque = null,
};

const plugin_sandbox = @import("plugin_sandbox.zig");
const plugin_acl = @import("plugin_acl.zig");

/// 纯函数：JS 运行时路径优先级 = 显式配置 → 捆绑运行时 → 系统 PATH 的 "node"。
pub fn selectJsRuntime(explicit: ?[]const u8, bundled: ?[]const u8) []const u8 {
    if (explicit) |s| {
        if (s.len > 0) return s;
    }
    if (bundled) |s| {
        if (s.len > 0) return s;
    }
    return "node";
}

/// 纯函数：构造 JS 脚本入口 argv（AppContainer 需跳过 realpath 逐级 lstat）。
pub fn jsScriptArgv(alloc: std.mem.Allocator, runtime_bin: []const u8, entry_path: []const u8, is_appcontainer: bool) ![]const []const u8 {
    if (is_appcontainer) {
        const out = try alloc.alloc([]const u8, 4);
        out[0] = runtime_bin;
        out[1] = "--preserve-symlinks";
        out[2] = "--preserve-symlinks-main";
        out[3] = entry_path;
        return out;
    }
    const out = try alloc.alloc([]const u8, 2);
    out[0] = runtime_bin;
    out[1] = entry_path;
    return out;
}

pub const InterpreterBind = struct {
    /// 非 null 表示需要替换 argv[0]（裸命令名经 PATH 解析成绝对路径）；null = 保留调用方 argv[0]。
    path: ?[]const u8 = null,
    extra: [2][]const u8 = .{ "", "" },
    extra_len: usize = 0,
};

/// 纯函数：为 bwrap 计算解释器所在目录与上一级（bin + lib 布局）的只读绑定目录。
/// replace_argv0=false 用于调用方显式指定的绝对路径解释器（只加绑定，不改 argv[0]）。
pub fn interpreterBindPlan(exe_path: []const u8, replace_argv0: bool) InterpreterBind {
    var plan = InterpreterBind{ .path = if (replace_argv0) exe_path else null };
    if (std.fs.path.dirname(exe_path)) |dir| {
        plan.extra[plan.extra_len] = dir;
        plan.extra_len += 1;
        if (std.fs.path.dirname(dir)) |parent| {
            if (pathDepth(parent) >= 2) {
                plan.extra[plan.extra_len] = parent;
                plan.extra_len += 1;
            }
        }
    }
    return plan;
}

/// 读取进程环境变量 ZILT_PLUGIN_NODE（空值视为未设置；返回 alloc 持有的字符串）。
pub fn jsRuntimeEnvOverride(alloc: std.mem.Allocator) ?[]const u8 {
    const v = getEnvAlloc(alloc, "ZILT_PLUGIN_NODE") orelse return null;
    if (v.len == 0) {
        alloc.free(v);
        return null;
    }
    return v;
}

/// 查找宿主可执行文件旁的约定捆绑 Node 运行时（runtimes/node/node[.exe] 或 node[.exe]）。
/// 返回 alloc 持有的路径；不存在返回 null。
pub fn findBundledJsRuntime(alloc: std.mem.Allocator) ?[]const u8 {
    const exe_path = std.process.executablePathAlloc(hostIo(), alloc) catch return null;
    defer alloc.free(exe_path);
    const dir = std.fs.path.dirname(exe_path) orelse return null;
    const suffix: []const u8 = if (@import("builtin").os.tag == .windows) ".exe" else "";
    const rels = [_][]const u8{ "runtimes/node/node", "node" };
    for (rels) |rel| {
        const cand = std.fmt.allocPrint(alloc, "{s}/{s}{s}", .{ dir, rel, suffix }) catch return null;
        if (Io.Dir.cwd().access(hostIo(), cand, .{})) |_| {
            return cand;
        } else |_| {
            alloc.free(cand);
        }
    }
    return null;
}

/// 解析最终使用的 JS 运行时程序路径（explicit 非空直接用；否则查捆绑目录；再回退 PATH）。
pub fn resolveJsRuntimeBin(alloc: std.mem.Allocator, explicit: ?[]const u8) []const u8 {
    if (explicit) |s| {
        if (s.len > 0) return s;
    }
    const bundled = findBundledJsRuntime(alloc);
    return selectJsRuntime(explicit, bundled);
}

/// Host 层只对需要启动器包装的沙箱调用 wrapArgv；其它手段保持原 argv。
fn sandboxSpawnArgv(
    alloc: std.mem.Allocator,
    kind: plugin_sandbox.Kind,
    plugin_root_abs: []const u8,
    argv: []const []const u8,
    io: Io,
) ![]const []const u8 {
    if (kind != .bwrap and kind != .sandbox_exec) return argv;
    // v0.8.4：Node 可能不在 /usr 下（GitHub runner: /opt/hostedtoolcache/node/…），
    // bwrap 只绑了系统目录 + 插件目录，沙箱里 `execvp node` 会 ENOENT。
    // 解析解释器真实路径，把它所在目录与其上一级（bin + lib 布局）只读绑进去。
    var extra: [2][]const u8 = .{ "", "" };
    var extra_len: usize = 0;
    var exec_argv: []const []const u8 = argv;
    if (kind == .bwrap and argv.len > 0) {
        if (std.mem.indexOfScalar(u8, argv[0], '/') != null) {
            // 已是绝对路径（含 ZILT_PLUGIN_NODE / 捆绑运行时）：不替换调用方路径，但把所在目录绑入沙箱。
            const plan = interpreterBindPlan(argv[0], false);
            extra = plan.extra;
            extra_len = plan.extra_len;
        } else if (resolveOnPath(alloc, argv[0])) |exe| {
            log.print("[sandbox] bwrap: 解释器 {s} → {s}", .{ argv[0], exe });
            // 同时把 argv[0] 换成绝对路径：沙箱内 PATH 查找依赖环境，绝对路径更稳。
            const plan = interpreterBindPlan(exe, true);
            extra = plan.extra;
            extra_len = plan.extra_len;
            if (plan.path) |resolved| {
                if (alloc.alloc([]const u8, argv.len)) |copy| {
                    @memcpy(copy, argv);
                    copy[0] = resolved;
                    exec_argv = copy;
                } else |_| {}
            }
        } else {
            log.print("[sandbox] bwrap: PATH 里找不到解释器 '{s}'（沙箱内会 execvp 失败）", .{argv[0]});
        }
    }
    const wrapped = try plugin_sandbox.wrapArgvExtra(alloc, kind, plugin_root_abs, exec_argv, io, extra[0..extra_len]);
    if (kind == .bwrap) {
        if (std.mem.join(alloc, " ", wrapped)) |joined| {
            log.print("[sandbox] bwrap argv: {s}", .{joined});
        } else |_| {}
    }
    return wrapped;
}

/// 路径深度（"/a/b" = 2，"a" = 1）。
fn pathDepth(path: []const u8) usize {
    var n: usize = 0;
    var it = std.mem.tokenizeAny(u8, path, "/\\");
    while (it.next()) |_| n += 1;
    return n;
}

/// 在 PATH 里找可执行文件（返回 alloc 持有、非 dirname 的绝对路径）。
fn resolveOnPath(alloc: std.mem.Allocator, name: []const u8) ?[]const u8 {
    const path_env = getEnvAlloc(alloc, "PATH") orelse return null;
    defer alloc.free(path_env);
    var it = std.mem.splitScalar(u8, path_env, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const candidate = std.fmt.allocPrint(alloc, "{s}/{s}", .{ dir, name }) catch return null;
        if (Io.Dir.cwd().access(hostIo(), candidate, .{})) |_| return candidate else |_| alloc.free(candidate);
    }
    return null;
}

/// 子进程 PID（Windows 经 GetProcessId 转换；POSIX 的 Id 就是 pid）。
fn childPid(id: ?std.process.Child.Id, hook: ?*const fn (std.process.Child.Id) u32) u32 {
    const v = id orelse return 0;
    if (hook) |h| return h(v);
    return switch (@typeInfo(std.process.Child.Id)) {
        .int => @intCast(v),
        else => 0,
    };
}

/// 行队列上限（与 prompt 挂起表无关）
const LINE_QUEUE_MAX = 8;

/// v0.8.1：prompt 挂起项（0=等待 1=允许 2=允许并记住 -1=拒绝）。
const PENDING_MAX = 8;
const PendingGrant = struct {
    used: bool = false,
    id: u32 = 0,
    decision: std.atomic.Value(i8) = .init(0),
    plugin: []const u8 = "",
    kind: plugin_acl.Kind = .fs,
    resource: []const u8 = "",
};

/// v0.7.8：取消槽（固定数组，指针稳定——worker 持 `*atomic.Value(bool)`）。
const CancelSlot = struct {
    used: bool = false,
    id: u32 = 0,
    flag: std.atomic.Value(bool) = .init(false),
};

/// v0.7.7：插件运行状态（`plugins.status()` / state.json 的 state 字段）。
pub const RunState = enum {
    stopped,
    running,
    restarting,
    disabled,

    pub fn name(self: RunState) []const u8 {
        return @tagName(self);
    }
};

/// v0.7.7：单插件日志文件（`<appData>/plugins/<name>.log`，4 MiB × 3 轮转）。
/// 多线程写入（reader / stderr / 宿主）用自旋锁串行；路径为空 = 不落盘。
const PluginLog = struct {
    path: []const u8 = "",
    prefix: []const u8 = "",
    max_bytes: usize = 4 * 1024 * 1024,
    file: ?Io.File = null,
    size: usize = 0,
    lock: std.atomic.Value(bool) = .init(false),

    fn init(alloc: std.mem.Allocator, dir_path: []const u8, name: []const u8, max_bytes: usize) PluginLog {
        const path = std.fmt.allocPrint(alloc, "{s}/{s}.log", .{ dir_path, name }) catch return .{};
        const prefix = std.fmt.allocPrint(alloc, "[plugin:{s}] ", .{name}) catch "";
        return .{ .path = path, .prefix = prefix, .max_bytes = max_bytes };
    }

    fn ensureOpen(self: *PluginLog) void {
        if (self.file != null or self.path.len == 0) return;
        const io = hostIo();
        const dir = std.fs.path.dirname(self.path) orelse return;
        Io.Dir.cwd().createDirPath(io, dir) catch {};
        self.file = Io.Dir.cwd().createFile(io, self.path, .{ .truncate = false }) catch null;
        if (self.file) |f| {
            if (f.stat(io) catch null) |st| self.size = @intCast(st.size);
        }
    }

    /// 追加一行（不含换行的文本 → 自动补 `\n`）。
    fn write(self: *PluginLog, text: []const u8) void {
        if (self.path.len == 0) return;
        spinLock(&self.lock);
        defer spinUnlock(&self.lock);
        self.ensureOpen();
        const f = self.file orelse return;
        const io = hostIo();
        if (self.size + text.len + self.prefix.len + 2 > self.max_bytes) {
            self.rotate();
            self.file = Io.Dir.cwd().createFile(io, self.path, .{ .truncate = true }) catch null;
            self.size = 0;
            if (self.file == null) return;
            return self.writeUnlocked(text);
        }
        _ = f;
        self.writeUnlocked(text);
    }

    fn writeUnlocked(self: *PluginLog, text: []const u8) void {
        const f = self.file orelse return;
        const io = hostIo();
        // 关键：createFile 打开位置是 0——必须按已知末尾偏移做定位写，
        // 否则每行都从文件头覆盖（实测日志行互相截断）。
        const line = std.fmt.allocPrint(std.heap.page_allocator, "{s}{s}\n", .{ self.prefix, text }) catch return;
        defer std.heap.page_allocator.free(line);
        f.writePositionalAll(io, line, self.size) catch return;
        self.size += line.len;
    }

    /// `<name>.log` → `.log.1`，`.log.1` → `.log.2`，`.log.2` → `.log.3`（旧 `.log.3` 丢弃）。
    fn rotate(self: *PluginLog) void {
        const io = hostIo();
        if (self.file) |f| f.close(io);
        self.file = null;
        var buf: [512]u8 = undefined;
        // 从最旧开始挪，避免覆盖
        const lvl3 = std.fmt.bufPrint(&buf, "{s}.3", .{self.path}) catch return;
        Io.Dir.cwd().deleteFile(io, lvl3) catch {};
        var src_buf: [512]u8 = undefined;
        var dst_buf: [512]u8 = undefined;
        var lvl: usize = 2;
        while (lvl >= 1) : (lvl -= 1) {
            const src = std.fmt.bufPrint(&src_buf, "{s}.{d}", .{ self.path, lvl }) catch break;
            const dst = std.fmt.bufPrint(&dst_buf, "{s}.{d}", .{ self.path, lvl + 1 }) catch break;
            Io.Dir.cwd().rename(src, Io.Dir.cwd(), dst, io) catch {};
        }
        const first = std.fmt.bufPrint(&src_buf, "{s}", .{self.path}) catch return;
        const lvl1 = std.fmt.bufPrint(&dst_buf, "{s}.1", .{self.path}) catch return;
        Io.Dir.cwd().rename(first, Io.Dir.cwd(), lvl1, io) catch {};
    }

    fn close(self: *PluginLog) void {
        if (self.file) |f| f.close(hostIo());
        self.file = null;
    }
};

/// 一个已装载/已启动的插件实例。
const Instance = struct {
    host: *Host, // reader 线程回反向请求时用（Host 地址稳定：backend alloc.create）
    manifest: Manifest,
    root: []const u8,
    disabled_reason: ?[]const u8 = null, // 非 null = 装载被拒（deny/平台），永不 spawn
    child: ?std.process.Child = null,
    /// v0.7.7：每次 spawn 的读/stderr/重启线程都登记在此（deinit 统一 join；
    /// 崩溃重启会追加新条目，旧条目是已退出线程——join 立即返回）
    readers: std.ArrayListUnmanaged(std.Thread) = .empty,
    readers_lock: std.atomic.Value(bool) = .init(false),
    lines: std.ArrayListUnmanaged([]u8) = .empty,
    lines_lock: std.atomic.Value(bool) = .init(false),
    /// invoke 线程与 reader 线程（反向请求回包）可能并发写同一 stdin 管道
    write_lock: std.atomic.Value(bool) = .init(false),
    next_id: u32 = 1,
    last_used_ms: i64 = 0,
    running: bool = false,
    /// v0.7.7：监督状态（DESIGN §1.3）
    state: RunState = .stopped,
    pid: u32 = 0,
    restarts: u32 = 0,
    /// 最近重启时刻（环形，判定 5 分钟窗口内次数）
    restart_ms: [8]i64 = @splat(0),
    restart_slot: usize = 0,
    last_error: []const u8 = "",
    /// 主动停止（shutdown/kill/握手失败）——reader 退出不算崩溃
    intentional: std.atomic.Value(bool) = .init(false),
    inflight: std.atomic.Value(u32) = .init(0),
    /// v0.7.8：本插件在途反向代理请求数（上限 Options.proxy_per_plugin）
    proxy_active: std.atomic.Value(u32) = .init(0),
    log: PluginLog = .{},
    /// v0.7.7：沙箱模式（v0.8 填充；v0.7.7 恒 cooperative）
    sandbox_mode: []const u8 = "cooperative",

    fn queueLine(self: *Instance, line: []u8) void {
        spinLock(&self.lines_lock);
        defer spinUnlock(&self.lines_lock);
        if (self.lines.items.len >= LINE_QUEUE_MAX) {
            // 队列满：丢弃最旧（防失控插件撑爆内存）
            const oldest = self.lines.orderedRemove(0);
            std.heap.page_allocator.free(oldest);
        }
        self.lines.append(std.heap.page_allocator, line) catch {
            std.heap.page_allocator.free(line);
        };
    }

    fn addReader(self: *Instance, t: std.Thread) void {
        spinLock(&self.readers_lock);
        defer spinUnlock(&self.readers_lock);
        self.readers.append(std.heap.page_allocator, t) catch {};
    }

    fn logLine(self: *Instance, text: []const u8) void {
        self.log.write(text);
        log.print("[plugin:{s}] {s}", .{ self.manifest.name, text });
    }

    fn setError(self: *Instance, text: []const u8) void {
        self.last_error = std.fmt.allocPrint(std.heap.page_allocator, "{s}", .{text}) catch "";
    }
};

pub const Host = struct {
    alloc: std.mem.Allocator,
    opts: Options,
    instances: std.ArrayListUnmanaged(Instance) = .empty,
    loaded: bool = false,
    lock: std.atomic.Value(bool) = .init(false),
    /// v0.7.7：`<appData>/plugins`（日志 + state.json）；null = 不落盘
    log_dir: ?[]const u8 = null,
    state_path: ?[]const u8 = null,
    /// v0.7.8：反向代理全局并发计数 + 取消槽
    proxy_total: std.atomic.Value(u32) = .init(0),
    cancel_lock: std.atomic.Value(bool) = .init(false),
    cancel_slots: [CANCEL_SLOTS]CancelSlot = @splat(.{}),
    /// v0.8.1：运行时授权（持久化 ACL + prompt 挂起表）
    acl: plugin_acl.Acl = .{},
    acl_lock: std.atomic.Value(bool) = .init(false),
    pending_ids: std.atomic.Value(u32) = .init(1000),
    pending: [PENDING_MAX]PendingGrant = @splat(.{}),
    /// v0.8.2：所有设置读/写（含反向 RPC worker）共用，避免读写丢失。
    /// v0.8.5：必须是**会让出 CPU** 的锁——临界区里有 settings.json 的读写文件 I/O，
    /// 纯自旋在 1–2 vCPU 的 CI runner 上会把持锁线程饿死（GTK3 上
    /// `demo.settingsSet` 间歇性 CallTimeout，正好 10s）。
    settings_lock: std.atomic.Value(bool) = .init(false),

    /// 装载全部来源（只做 manifest 读取 + 校验 + deny，不 spawn）。
    /// 每来源独立 arena：拒绝装载即整段释放。
    pub fn loadAll(self: *Host) void {
        if (self.loaded) return;
        if (self.opts.app_data_root) |root| {
            self.log_dir = std.fmt.allocPrint(self.alloc, "{s}/plugins", .{root}) catch null;
            if (self.log_dir) |d| {
                Io.Dir.cwd().createDirPath(hostIo(), d) catch {};
                self.state_path = std.fmt.allocPrint(self.alloc, "{s}/state.json", .{d}) catch null;
            }
            // v0.8.1：持久化 ACL 默认与 appData 同级（`<appData>/plugin-acl.json`）
            if (self.opts.acl_path == null) {
                self.opts.acl_path = std.fmt.allocPrint(self.alloc, "{s}/plugin-acl.json", .{root}) catch null;
            }
        }
        for (self.opts.sources) |src| {
            self.loadOne(src.path) catch |e| {
                log.print("[plugin] '{s}' load failed: {s}", .{ src.path, @errorName(e) });
            };
        }
        self.loadAcl();
        self.loaded = true;
        self.writeState();
        self.notifyMenuChanged();
    }

    /// v0.8.2：菜单变化通知。调用方必须在释放 self.lock 后调用。
    fn notifyMenuChanged(self: *Host) void {
        if (self.opts.menu_changed_fn) |changed| changed(self.opts.menu_user);
    }

    /// v0.8.2：从已装载 manifest 派生菜单项；返回的切片与字符串均由 alloc 持有。
    /// 顺序为 manifest 内顺序、instance 装载顺序；重复名字空间 id 保留首项。
    pub fn menuEntries(self: *Host, alloc: std.mem.Allocator) ![]MenuEntry {
        var entries: std.ArrayListUnmanaged(MenuEntry) = .empty;
        defer {
            for (entries.items) |entry| freeMenuEntry(alloc, entry);
            entries.deinit(alloc);
        }

        spinLock(&self.lock);
        defer spinUnlock(&self.lock);

        for (self.instances.items) |*inst| {
            if (inst.disabled_reason != null) continue;
            for (inst.manifest.contributes.menus) |menu| {
                var duplicate = false;
                for (entries.items) |existing| {
                    if (menuIdMatches(existing, inst.manifest.name, menu.id)) {
                        duplicate = true;
                        break;
                    }
                }
                if (duplicate) continue;

                const entry = try dupeMenuEntry(alloc, inst.manifest.name, menu);
                errdefer freeMenuEntry(alloc, entry);
                try entries.append(alloc, entry);
            }
        }
        return entries.toOwnedSlice(alloc);
    }

    /// v0.8.2：把原生菜单动作 id 解析为 `plugin.command`；未知/禁用 id 返回 null。
    /// 返回值由调用方用同一 allocator 释放；本方法不触发菜单变化回调。
    pub fn resolveMenuCommand(self: *Host, alloc: std.mem.Allocator, id: []const u8) !?[]u8 {
        const prefix = "plugin:";
        if (!std.mem.startsWith(u8, id, prefix)) return null;
        const rest = id[prefix.len..];
        const separator = std.mem.indexOfScalar(u8, rest, ':') orelse return null;
        const plugin = rest[0..separator];
        const menu_id = rest[separator + 1 ..];
        if (plugin.len == 0 or menu_id.len == 0) return null;

        spinLock(&self.lock);
        defer spinUnlock(&self.lock);

        for (self.instances.items) |*inst| {
            if (inst.disabled_reason != null) continue;
            if (!std.mem.eql(u8, inst.manifest.name, plugin)) continue;
            for (inst.manifest.contributes.menus) |menu| {
                if (std.mem.eql(u8, menu.id, menu_id))
                    return @as(?[]u8, try inst.manifest.invokeName(alloc, menu.command));
            }
        }
        return null;
    }

    /// v0.8.1：加载 `<appData>/plugin-acl.json`；策略可被 `ZILT_PLUGIN_PERMISSIONS` 覆盖
    /// （allow/prompt/deny）——headless/CI 无 UI 时的兜底。
    fn loadAcl(self: *Host) void {
        if (getEnvAlloc(self.alloc, "ZILT_PLUGIN_PERMISSIONS")) |v| {
            if (plugin_acl.Policy.fromString(v)) |p| self.opts.permission_policy = p;
        }
        const path = self.opts.acl_path orelse return;
        const text = Io.Dir.cwd().readFileAlloc(hostIo(), path, self.alloc, .limited(1 << 20)) catch return;
        self.acl = plugin_acl.parse(self.alloc, text) catch .{};
    }

    fn persistAcl(self: *Host) void {
        const path = self.opts.acl_path orelse return;
        const text = plugin_acl.render(self.alloc, self.acl) catch return;
        const tmp = std.fmt.allocPrint(self.alloc, "{s}.tmp", .{path}) catch return;
        const io = hostIo();
        if (std.fs.path.dirname(path)) |d| Io.Dir.cwd().createDirPath(io, d) catch {};
        Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = text }) catch return;
        Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), path, io) catch {
            Io.Dir.cwd().deleteFile(io, tmp) catch {};
        };
    }

    // ---- v0.8.1：运行时授权 ----

    /// 代理执行前的授权判定（manifest scope 已通过后的第二层）。
    fn authorize(self: *Host, inst: *Instance, kind: plugin_acl.Kind, resource: []const u8) bool {
        const pol = self.opts.permission_policy;
        if (pol == .allow) return true;
        if (self.aclAllows(inst.manifest.name, kind, resource)) return true;
        if (pol == .deny) {
            inst.logLine(std.fmt.allocPrint(self.alloc, "permission denied (policy=deny): {s} {s}", .{ kind.name(), resource }) catch "permission denied");
            return false;
        }
        // prompt：挂起等前端；无 UI（无 emit 通道）时按策略兜底拒绝
        const slot = self.newPending(inst, kind, resource) orelse return false;
        self.emitHostEvent("pluginPermissionRequest", std.fmt.allocPrint(self.alloc, "{{\"id\":{d},\"plugin\":{f},\"kind\":{f},\"resource\":{f}}}", .{
            slot.id,
            std.json.fmt(inst.manifest.name, .{}),
            std.json.fmt(kind.name(), .{}),
            std.json.fmt(resource, .{}),
        }) catch "{}");
        inst.logLine(std.fmt.allocPrint(self.alloc, "permission prompt raised: {s} {s}", .{ kind.name(), resource }) catch "prompt");

        const deadline = nowMs() + @as(i64, self.opts.prompt_timeout_ms);
        while (nowMs() < deadline) {
            const d = slot.decision.load(.acquire);
            if (d != 0) {
                const allow = d > 0;
                if (d == 2) self.applyGrant(inst.manifest.name, kind, resource);
                slot.used = false;
                inst.logLine(if (allow) "permission granted by user" else "permission denied by user");
                return allow;
            }
            hostIo().sleep(.fromMilliseconds(25), .awake) catch {};
        }
        slot.used = false;
        inst.logLine("permission prompt timeout → ScopeDenied");
        return false;
    }

    fn newPending(self: *Host, inst: *Instance, kind: plugin_acl.Kind, resource: []const u8) ?*PendingGrant {
        spinLock(&self.acl_lock);
        defer spinUnlock(&self.acl_lock);
        for (&self.pending) |*p| {
            if (!p.used) {
                p.used = true;
                p.id = self.pending_ids.fetchAdd(1, .acq_rel);
                p.decision.store(0, .release);
                p.plugin = inst.manifest.name;
                p.kind = kind;
                p.resource = self.alloc.dupe(u8, resource) catch "";
                return p;
            }
        }
        return null;
    }

    /// 前端响应：`plugins.permissions.respond(id, allow, {remember})`
    pub fn respondPermission(self: *Host, id: u32, allow: bool, remember: bool) bool {
        spinLock(&self.acl_lock);
        defer spinUnlock(&self.acl_lock);
        for (&self.pending) |*p| {
            if (p.used and p.id == id) {
                p.decision.store(if (!allow) -1 else if (remember) 2 else 1, .release);
                return true;
            }
        }
        return false;
    }

    fn aclAllows(self: *Host, plugin: []const u8, kind: plugin_acl.Kind, resource: []const u8) bool {
        spinLock(&self.acl_lock);
        defer spinUnlock(&self.acl_lock);
        return plugin_acl.allows(self.acl, plugin, kind, resource);
    }

    /// 持久化授权（remember / 显式 grant）：按资源收敛到 glob 粒度。
    pub fn applyGrant(self: *Host, plugin: []const u8, kind: plugin_acl.Kind, resource: []const u8) void {
        const pattern = plugin_acl.suggestPattern(self.alloc, kind, resource) catch resource;
        spinLock(&self.acl_lock);
        self.acl = plugin_acl.grant(self.alloc, self.acl, .{ .plugin = plugin, .kind = kind, .pattern = pattern }) catch self.acl;
        spinUnlock(&self.acl_lock);
        self.persistAcl();
    }

    pub fn revokeGrant(self: *Host, plugin: []const u8, kind: plugin_acl.Kind, pattern: []const u8) void {
        spinLock(&self.acl_lock);
        self.acl = plugin_acl.revoke(self.alloc, self.acl, .{ .plugin = plugin, .kind = kind, .pattern = pattern }) catch self.acl;
        spinUnlock(&self.acl_lock);
        self.persistAcl();
    }

    pub fn aclJson(self: *Host, alloc: std.mem.Allocator) ![]u8 {
        spinLock(&self.acl_lock);
        defer spinUnlock(&self.acl_lock);
        return plugin_acl.render(alloc, self.acl);
    }

    pub fn policy(self: *Host) plugin_acl.Policy {
        return self.opts.permission_policy;
    }

    /// v0.8.2：查找设置操作目标。实例表锁只覆盖查找，随后按 brief 释放。
    fn settingsInstance(self: *Host, name: []const u8) !*Instance {
        spinLock(&self.lock);
        const inst = self.findInstance(name) orelse {
            spinUnlock(&self.lock);
            return error.PluginNotFound;
        };
        const disabled = inst.disabled_reason != null or inst.state == .disabled;
        spinUnlock(&self.lock);
        if (disabled) return error.PluginDisabled;
        return inst;
    }

    /// v0.8.2：`window.zilt.plugins.settings(name)` —— schema + 合并默认值/持久值。
    pub fn settingsJson(self: *Host, alloc: std.mem.Allocator, name: []const u8) ![]u8 {
        const inst = try self.settingsInstance(name);
        yieldLock(&self.settings_lock);
        defer yieldUnlock(&self.settings_lock);
        const schema = inst.manifest.contributes.settings_schema orelse EMPTY_SETTINGS_SCHEMA;
        return plugin_settings.readSettings(alloc, self.opts.app_data_root, inst.manifest.name, schema, self.opts.settings_limits);
    }

    /// v0.8.2：`window.zilt.plugins.setSetting(name, key, value)`。
    pub fn setSettingJson(self: *Host, alloc: std.mem.Allocator, name: []const u8, key: []const u8, value_json: []const u8) ![]u8 {
        const inst = try self.settingsInstance(name);
        yieldLock(&self.settings_lock);
        defer yieldUnlock(&self.settings_lock);
        const schema = inst.manifest.contributes.settings_schema orelse EMPTY_SETTINGS_SCHEMA;
        return plugin_settings.setValue(alloc, self.opts.app_data_root, inst.manifest.name, schema, key, value_json, self.opts.settings_limits);
    }

    fn loadOne(self: *Host, root: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();

        const manifest_path = try std.fmt.allocPrint(a, "{s}/zilt-plugin.json", .{root});
        const io = hostIo();
        const text = Io.Dir.cwd().readFileAlloc(io, manifest_path, a, .limited(1 << 20)) catch
            return error.ManifestInvalid;
        var m = plugin_manifest.parse(a, text) catch return error.ManifestInvalid;
        // v0.8.2：schema 在装载期验证；任何 schema/默认值错误都拒绝保留该插件。
        if (m.contributes.settings_schema) |schema| {
            plugin_settings.validateSchema(a, schema) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.InvalidSettingsSchema,
            };
        }

        // 平台可用性：当前平台必须有 entry
        const cur: plugin_manifest.Platforms = switch (@import("builtin").os.tag) {
            .windows => .windows,
            .macos => .macos,
            else => .linux,
        };
        const entry_rel = m.entry.forPlatform(cur) orelse {
            log.print("[plugin] '{s}' no entry for {s} — disabled", .{ m.name, @tagName(cur) });
            _ = try self.newDisabledInstance(m, root, "no entry for platform");
            return;
        };
        _ = entry_rel;

        // ACL 第一层：deny 冲突 → 拒绝装载
        if (!plugin_manifest.validateAgainstDeny(m, self.opts.deny_commands)) {
            log.print("[plugin] '{s}' provides conflict with deny_commands — rejected", .{m.name});
            _ = try self.newDisabledInstance(m, root, "deny conflict");
            return;
        }

        // Manifest 内字段引用 arena 内存——装载成功则把 Manifest 迁移到宿主生命周期。
        // （字符串全部 dupe 到 self.alloc；列表重分配）
        const kept = try keepManifest(self.alloc, m, root);
        _ = try self.newInstance(kept.manifest, kept.root, false);
    }

    /// v0.7.8：schema 文本也在 arena 里——装载后必须 dupe 到宿主生命周期。
    fn dupeCommands(alloc: std.mem.Allocator, specs: []const plugin_manifest.CommandSpec) ![]const plugin_manifest.CommandSpec {
        if (specs.len == 0) return &.{};
        const out = try alloc.alloc(plugin_manifest.CommandSpec, specs.len);
        for (specs, 0..) |sp, i| out[i] = .{
            .name = try alloc.dupe(u8, sp.name),
            .input = if (sp.input) |x| try alloc.dupe(u8, x) else null,
            .output = if (sp.output) |x| try alloc.dupe(u8, x) else null,
        };
        return out;
    }

    fn dupeEvents(alloc: std.mem.Allocator, specs: []const plugin_manifest.EventSpec) ![]const plugin_manifest.EventSpec {
        if (specs.len == 0) return &.{};
        const out = try alloc.alloc(plugin_manifest.EventSpec, specs.len);
        for (specs, 0..) |sp, i| out[i] = .{
            .name = try alloc.dupe(u8, sp.name),
            .payload = if (sp.payload) |x| try alloc.dupe(u8, x) else null,
        };
        return out;
    }

    fn dupeContributes(alloc: std.mem.Allocator, contributes: plugin_manifest.Contributes) !plugin_manifest.Contributes {
        var menus: []const plugin_manifest.MenuContribution = &.{};
        if (contributes.menus.len > 0) {
            const out = try alloc.alloc(plugin_manifest.MenuContribution, contributes.menus.len);
            for (contributes.menus, 0..) |menu, i| out[i] = .{
                .location = menu.location,
                .id = try alloc.dupe(u8, menu.id),
                .label = try alloc.dupe(u8, menu.label),
                .command = try alloc.dupe(u8, menu.command),
                .accel = if (menu.accel) |x| try alloc.dupe(u8, x) else null,
            };
            menus = out;
        }
        return .{
            .menus = menus,
            .settings_schema = if (contributes.settings_schema) |x| try alloc.dupe(u8, x) else null,
        };
    }

    const Kept = struct { manifest: Manifest, root: []const u8 };

    fn keepManifest(alloc: std.mem.Allocator, m: Manifest, root: []const u8) !Kept {
        const dupe = struct {
            fn list(a: std.mem.Allocator, items: []const []const u8) ![]const []const u8 {
                const out = try a.alloc([]const u8, items.len);
                for (items, 0..) |s, i| out[i] = try a.dupe(u8, s);
                return out;
            }
        };
        const platforms = try alloc.alloc(plugin_manifest.Platforms, m.platforms.len);
        @memcpy(platforms, m.platforms);
        const entry = plugin_manifest.Entry{
            .windows = if (m.entry.windows) |w| try alloc.dupe(u8, w) else null,
            .linux = if (m.entry.linux) |l| try alloc.dupe(u8, l) else null,
            .macos = if (m.entry.macos) |x| try alloc.dupe(u8, x) else null,
        };
        return .{
            .manifest = .{
                .name = try alloc.dupe(u8, m.name),
                .version = try alloc.dupe(u8, m.version),
                .description = try alloc.dupe(u8, m.description),
                .platforms = platforms,
                .entry = entry,
                .commands = try dupe.list(alloc, m.commands),
                .events = try dupe.list(alloc, m.events),
                .subscribes = try dupe.list(alloc, m.subscribes),
                .fs_scopes = try dupe.list(alloc, m.fs_scopes),
                .http_scopes = try dupe.list(alloc, m.http_scopes),
                .command_specs = try dupeCommands(alloc, m.command_specs),
                .event_specs = try dupeEvents(alloc, m.event_specs),
                .sandbox = m.sandbox,
                .contributes = try dupeContributes(alloc, m.contributes),
            },
            .root = try alloc.dupe(u8, root),
        };
    }

    fn newDisabledInstance(self: *Host, m: Manifest, root: []const u8, reason: []const u8) !*Instance {
        const kept = try keepManifest(self.alloc, m, root);
        const inst = try self.newInstance(kept.manifest, kept.root, true);
        inst.disabled_reason = reason;
        return inst;
    }

    fn newInstance(self: *Host, m: Manifest, root: []const u8, disabled: bool) !*Instance {
        // v0.8.0：装载期就确定沙箱模式（未启动的插件在 status 里也如实上报）
        const planned = plugin_sandbox.plan(self.opts.sandbox_mode, self.opts.sandbox_available, m.sandbox);
        const mode_name: []const u8 = switch (planned) {
            .run => |k| k.name(),
            .refuse => "cooperative",
        };
        try self.instances.append(self.alloc, .{
            .host = self,
            .manifest = m,
            .root = root,
            .disabled_reason = if (disabled) "" else null,
            .state = if (disabled) .disabled else .stopped,
            .sandbox_mode = mode_name,
            .log = if (self.log_dir) |d| PluginLog.init(self.alloc, d, m.name, self.opts.log_max_bytes) else .{},
        });
        return &self.instances.items[self.instances.items.len - 1];
    }

    /// dispatch 钩子（Context.plugin_fn 签名）。method = "name.command"。
    /// 返回 null = 不是插件方法（交给后续 UnknownCommand）；错误穿透为 invoke 失败。
    pub fn invoke(self: *Host, alloc: std.mem.Allocator, method: []const u8, args_json: []const u8) anyerror!?[]u8 {
        const dot = std.mem.indexOfScalar(u8, method, '.') orelse return null;
        const p_name = method[0..dot];
        const command = method[dot + 1 ..];
        if (p_name.len == 0 or command.len == 0) return null;

        spinLock(&self.lock);
        const inst = self.findInstance(p_name) orelse {
            spinUnlock(&self.lock);
            return null; // 非插件方法（可能撞上未知命令路径）
        };
        spinUnlock(&self.lock);

        if (inst.disabled_reason != null) return error.PluginDisabled;
        // manifest provides 白名单（第三层——路由目标必须显式声明）
        var provided = false;
        for (inst.manifest.commands) |c| {
            if (std.mem.eql(u8, c, command)) provided = true;
        }
        if (!provided) return error.MethodNotProvided;
        // ACL 第二层：deny 动态拦截（deny_commands 可能含 `plugin.command`）
        if (!plugin_manifest.validateAgainstDeny(inst.manifest, self.opts.deny_commands)) return error.PluginDisabled;

        try self.ensureRunning(inst);

        const id = inst.next_id;
        inst.next_id += 1;
        _ = inst.inflight.fetchAdd(1, .acq_rel);
        defer _ = inst.inflight.fetchSub(1, .acq_rel);
        const req = try encodeRequest(alloc, id, "tools/call", try std.fmt.allocPrint(alloc, "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ command, if (args_json.len == 0) "{}" else args_json }));
        try self.writeLine(inst, req);

        const deadline_ms = nowMs() + @as(i64, self.opts.call_timeout_secs) * 1000;
        const resp = self.waitResponse(inst, id, deadline_ms) catch return error.CallTimeout;
        defer std.heap.page_allocator.free(resp);
        return extractToolResult(alloc, resp) catch return error.CallFailed;
    }

    /// 宿主事件 → 订阅插件（notification；忽略失败——事件面 fire-and-forget）。
    /// v0.7.6：params = {"event":<name>,"payload":<payload_json>}（插件需要事件名）。
    pub fn onHostEvent(self: *Host, event_name: []const u8, payload_json: []const u8) void {
        spinLock(&self.lock);
        var targets: std.ArrayListUnmanaged(*Instance) = .empty;
        defer targets.deinit(self.alloc);
        for (self.instances.items) |*inst| {
            if (inst.disabled_reason != null or !inst.running) continue;
            for (inst.manifest.subscribes) |s| {
                if (std.mem.eql(u8, s, event_name)) {
                    targets.append(self.alloc, inst) catch {};
                    break;
                }
            }
        }
        spinUnlock(&self.lock);
        for (targets.items) |inst| {
            const event_json = std.json.Stringify.valueAlloc(self.alloc, event_name, .{}) catch continue;
            defer self.alloc.free(event_json);
            const params = std.fmt.allocPrint(
                self.alloc,
                "{{\"event\":{s},\"payload\":{s}}}",
                .{ event_json, payload_json },
            ) catch continue;
            defer self.alloc.free(params);
            const note = std.fmt.allocPrint(
                self.alloc,
                "{{\"jsonrpc\":\"2.0\",\"method\":\"zilt/host-event\",\"params\":{s}}}",
                .{params},
            ) catch continue;
            defer self.alloc.free(note);
            self.writeLine(inst, note) catch {};
        }
    }

    /// 应用退出：SIGTERM → 宽限 → kill（on_drop）。
    pub fn shutdown(self: *Host) void {
        spinLock(&self.lock);
        defer spinUnlock(&self.lock);
        for (self.instances.items) |*inst| self.killInstance(inst);
    }

    pub fn deinit(self: *Host) void {
        self.shutdown();
        self.writeState();
        for (self.instances.items) |*inst| {
            // v0.7.7：所有 reader/stderr/restart 线程都登记在 readers（崩溃重启会追加）
            spinLock(&inst.readers_lock);
            const threads = inst.readers.toOwnedSlice(std.heap.page_allocator) catch &.{};
            spinUnlock(&inst.readers_lock);
            for (threads) |t| t.join();
            std.heap.page_allocator.free(threads);
            // 行缓冲由 readerMain 的 page_allocator 分配（queueLine 同款）——
            // 必须用同一分配器释放（macOS c_allocator 释放 mmap 指针会 abort）
            for (inst.lines.items) |l| std.heap.page_allocator.free(l);
            inst.lines.deinit(std.heap.page_allocator);
            inst.log.close();
        }
        self.instances.deinit(self.alloc);
    }

    fn findInstance(self: *Host, name: []const u8) ?*Instance {
        for (self.instances.items) |*inst| {
            if (std.mem.eql(u8, inst.manifest.name, name)) return inst;
        }
        return null;
    }

    fn ensureRunning(self: *Host, inst: *Instance) !void {
        spinLock(&self.lock);
        defer spinUnlock(&self.lock);
        if (inst.disabled_reason != null) return error.PluginDisabled;
        // v0.7.7：崩溃超限后被禁用 → 后续调用明确失败（`plugins.restart(name)` 才能恢复）
        if (inst.state == .disabled) return error.PluginDisabled;
        if (inst.state == .running) {
            inst.last_used_ms = nowMs();
            return;
        }
        try self.start(inst);
    }

    /// spawn + 握手 + tools 校验（调用方持 self.lock）。失败即杀并回到 stopped。
    fn start(self: *Host, inst: *Instance) !void {
        const cur: plugin_manifest.Platforms = switch (@import("builtin").os.tag) {
            .windows => .windows,
            .macos => .macos,
            else => .linux,
        };
        const entry_rel = inst.manifest.entry.forPlatform(cur) orelse return error.PluginDisabled;

        // Windows：.cmd/.bat 入口（npm shim 标准）经 cmd /c exec——CreateProcess
        // 不能直接执行批处理（实测 HandshakeFailed）
        // Node 脚本入口（.mjs/.js）→ {node, script} 直 spawn——**不要**经 cmd 批处理
        // 中继：cmd 会与 node 竞争消费 stdin（tools/list 帧被 cmd 吃掉实测）。
        // .cmd/.bat 批处理入口仍支持（cmd /c 包装），但 Node 插件约定直接给脚本。
        // v0.8.0：沙箱决策（off/auto/strict × 平台能力 × manifest required）
        const plan = plugin_sandbox.plan(self.opts.sandbox_mode, self.opts.sandbox_available, inst.manifest.sandbox);
        const kind = switch (plan) {
            .run => |k| k,
            .refuse => |r| {
                inst.sandbox_mode = "cooperative";
                inst.disabled_reason = r.name();
                inst.setError(r.detail());
                inst.state = .disabled;
                inst.logLine(std.fmt.allocPrint(self.alloc, "sandbox refused: {s} ({s})", .{ r.name(), r.detail() }) catch "sandbox refused");
                self.emitHostEvent("pluginDisabled", std.fmt.allocPrint(self.alloc, "{{\"name\":{f},\"reason\":{f}}}", .{
                    std.json.fmt(inst.manifest.name, .{}), std.json.fmt(r.name(), .{}),
                }) catch "{}");
                self.writeState();
                return error.SandboxUnavailable;
            },
        };
        inst.sandbox_mode = kind.name();
        if (self.opts.sandbox_mode == .auto and kind == .cooperative) {
            inst.logLine("sandbox: auto → cooperative（平台无可用隔离手段，仅 ACL）");
        }

        // wrapArgv 的绑定路径与 SBPL subpath 需要绝对路径；局部 arena 同时持有
        // 路径、wrapped argv 和 sandbox-exec profile，直到 spawn 完成后再释放。
        var spawn_arena = std.heap.ArenaAllocator.init(self.alloc);
        defer spawn_arena.deinit();
        const spawn_alloc = spawn_arena.allocator();
        const plugin_root_abs = if (kind == .bwrap or kind == .sandbox_exec or kind == .appcontainer) blk: {
            const cwd = try std.process.currentPathAlloc(hostIo(), spawn_alloc);
            break :blk std.fs.path.resolveAlloc(spawn_alloc, &.{ cwd, inst.root }) catch return error.OutOfMemory;
        } else inst.root;
        const entry_path = std.fmt.allocPrint(self.alloc, "{s}/{s}", .{ plugin_root_abs, entry_rel }) catch return error.OutOfMemory;
        defer self.alloc.free(entry_path);

        if (Io.Dir.cwd().access(hostIo(), entry_path, .{})) |_| {} else |_| {
            inst.state = .stopped;
            const detail = std.fmt.allocPrint(self.alloc, "entry not found: {s}", .{entry_path}) catch "entry not found";
            inst.setError(detail);
            inst.logLine(detail);
            return error.PluginEntryMissing;
        }

        var spawn_argv: []const []const u8 = &.{entry_path};
        var js_runtime_bin: []const u8 = "";
        var cmd_wrap_buf: [512]u8 = undefined;
        const is_js = std.mem.endsWith(u8, entry_rel, ".mjs") or std.mem.endsWith(u8, entry_rel, ".js");
        if (@import("builtin").os.tag == .windows and
            (std.mem.endsWith(u8, entry_rel, ".cmd") or std.mem.endsWith(u8, entry_rel, ".bat")))
        {
            const wrapped = std.fmt.bufPrint(&cmd_wrap_buf, "{s}", .{entry_path}) catch return error.OutOfMemory;
            spawn_argv = &.{ "cmd", "/c", wrapped };
        } else if (is_js) {
            // 解释器解析顺序：ZILT_PLUGIN_NODE（经 opts.js_runtime_path）→ 宿主旁捆绑运行时 → PATH 的 node。
            // AppContainer 下加 --preserve-symlinks 跳过 realpath（AppContainer SID 无卷根读属性 → EPERM）。
            js_runtime_bin = resolveJsRuntimeBin(spawn_alloc, self.opts.js_runtime_path);
            spawn_argv = try jsScriptArgv(spawn_alloc, js_runtime_bin, entry_path, kind == .appcontainer);
        }
        spawn_argv = try sandboxSpawnArgv(spawn_alloc, kind, plugin_root_abs, spawn_argv, hostIo());

        inst.intentional.store(false, .release);
        var child: std.process.Child = if (kind == .appcontainer) blk: {
            const spawn_fn = self.opts.spawn_appcontainer_fn orelse {
                inst.setError("appcontainer spawn unavailable");
                inst.logLine("appcontainer spawn unavailable");
                inst.state = .stopped;
                return error.SandboxUnavailable;
            };
            break :blk spawn_fn(self.opts.spawn_appcontainer_user, self.alloc, spawn_argv, plugin_root_abs, inst.manifest.name) catch |e| {
                inst.setError("spawn failed");
                inst.state = .stopped;
                if (is_js) {
                    inst.logLine(std.fmt.allocPrint(self.alloc, "spawn failed: entry={s} runtime={s} err={s}（请确认 Node 已安装、设置 ZILT_PLUGIN_NODE 或在宿主旁放置 runtimes/node/）", .{ entry_path, js_runtime_bin, @errorName(e) }) catch "spawn failed");
                } else {
                    inst.logLine("spawn failed");
                }
                return e;
            };
        } else std.process.spawn(hostIo(), .{
            .argv = spawn_argv,
            .stdin = .pipe,
            .stdout = .pipe,
            // v0.7.7：stderr 改为管道——插件诊断进 `<appData>/plugins/<name>.log`
            .stderr = .pipe,
        }) catch |e| {
            inst.setError("spawn failed");
            inst.state = .stopped;
            if (is_js) {
                inst.logLine(std.fmt.allocPrint(self.alloc, "spawn failed: entry={s} runtime={s} err={s}（请确认 Node 已安装、设置 ZILT_PLUGIN_NODE 或在宿主旁放置 runtimes/node/）", .{ entry_path, js_runtime_bin, @errorName(e) }) catch "spawn failed");
            } else {
                inst.logLine("spawn failed");
            }
            return e;
        };

        inst.child = child;
        // v0.8.0/0.11.3：Job Object 资源限制（Windows job / appcontainer 均施加）
        if (kind == .job or kind == .appcontainer) {
            const ok = if (self.opts.apply_job_fn) |f| f(self.opts.apply_job_user, child.id orelse {
                child.kill(hostIo());
                inst.state = .stopped;
                return error.SpawnFailed;
            }) else true;
            if (!ok) {
                inst.setError("job object assignment failed");
                inst.logLine("job object assignment failed");
                self.killInstance(inst);
                return error.SpawnFailed;
            }
        }
        inst.running = true;
        inst.state = .running;
        inst.pid = childPid(child.id, self.opts.child_pid_fn);
        inst.last_used_ms = nowMs();
        if (child.stderr != null) {
            const t = std.Thread.spawn(.{}, stderrMain, .{inst}) catch null;
            if (t) |th| inst.addReader(th);
        }
        const rt = std.Thread.spawn(.{}, readerMain, .{inst}) catch {
            inst.running = false;
            inst.state = .stopped;
            child.kill(hostIo());
            inst.child = null;
            return error.SpawnFailed;
        };
        inst.addReader(rt);

        // MCP initialize 握手（同步；失败即杀）
        self.handshake(inst) catch {
            inst.setError("handshake failed");
            inst.logLine("handshake failed");
            self.killInstance(inst);
            return error.HandshakeFailed;
        };
        // tools/list 校验（工具 ⊆ manifest provides.commands）
        self.validateTools(inst) catch |e| {
            inst.setError("tools/list mismatch");
            inst.logLine("tools/list mismatch");
            self.killInstance(inst);
            return e;
        };
        inst.logLine(std.fmt.allocPrint(self.alloc, "started (v{s}, tools={d}, pid={d})", .{
            inst.manifest.version, inst.manifest.commands.len, inst.pid,
        }) catch "started");
        self.writeState();
    }

    fn handshake(self: *Host, inst: *Instance) !void {
        const id = inst.next_id;
        inst.next_id += 1;
        var buf: [256]u8 = undefined;
        const params = std.fmt.bufPrint(&buf, "{{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{{}},\"clientInfo\":{{\"name\":\"zilt\",\"version\":\"1.0.0\"}}}}", .{}) catch unreachable;
        const req = try encodeRequest(self.alloc, id, "initialize", params);
        defer self.alloc.free(req);
        try self.writeLine(inst, req);
        const deadline = nowMs() + 20000; // 握手 20s——新构建 exe 的 Defender 首扫描实测 2-10s（冒烟 flaky 取证）
        const resp = try self.waitResponse(inst, id, deadline);
        // 行内存来自 readerMain 的 page_allocator.dupe——必须用 page_allocator 释放
        //（Linux self.alloc=c_allocator 跨分配器 free 实测 abort）
        std.heap.page_allocator.free(resp);
        // initialized 通知（MCP 语义）
        const note = encodeNotification(&buf, "notifications/initialized", null) catch unreachable;
        try self.writeLine(inst, note);
    }

    fn validateTools(self: *Host, inst: *Instance) !void {
        const id = inst.next_id;
        inst.next_id += 1;
        const req = try encodeRequest(self.alloc, id, "tools/list", "{}");
        defer self.alloc.free(req);
        try self.writeLine(inst, req);
        const deadline = nowMs() + 20000; // 握手 20s——新构建 exe 的 Defender 首扫描可达 2-10s（46263... 冒烟 flaky 取证）
        const resp = try self.waitResponse(inst, id, deadline);
        defer std.heap.page_allocator.free(resp);
        // 解析 tools[].name，全部必须在 manifest.commands 内
        const parsed = std.json.parseFromSlice(std.json.Value, self.alloc, resp, .{}) catch return error.ToolsMismatch;
        defer parsed.deinit();
        const tools = parsed.value.object.get("result") orelse return error.ToolsMismatch;
        const arr = tools.object.get("tools") orelse return error.ToolsMismatch;
        for (arr.array.items) |t| {
            const name_v = t.object.get("name") orelse return error.ToolsMismatch;
            if (name_v != .string) return error.ToolsMismatch;
            var ok = false;
            for (inst.manifest.commands) |c| {
                if (std.mem.eql(u8, c, name_v.string)) ok = true;
            }
            if (!ok) {
                log.print("[plugin:{s}] tool '{s}' not in manifest provides — rejected", .{ inst.manifest.name, name_v.string });
                return error.ToolsMismatch;
            }
        }
    }

    fn writeLine(self: *Host, inst: *Instance, line: []const u8) !void {
        _ = self;
        // 串行化：invoke 线程（tools/call）与 reader 线程（zilt/fs 回包）可能并发。
        // 写管道是 I/O，临界区可能被调度出去——用会让出的锁，别把同插件其它线程拖成自旋
        yieldLock(&inst.write_lock);
        defer yieldUnlock(&inst.write_lock);
        // 每次写入独立 Threaded：GUI UI 线程上创建的共享实例写管道实测不落地
        // （headless 正常）；writeLine 频率低（握手 2 次 + 每命令 1 次），开销可接受
        var threaded: Io.Threaded = .init(std.heap.page_allocator, .{});
        const io = threaded.io();
        var wbuf: [8192]u8 = undefined;
        // v0.8.5：插件可能在别的线程被 killInstance（崩溃/禁用）——child 或 stdin 已被
        // 置空时直接报错，不能 `.?` 解包（会让整个应用 abort：菜单点一下插件刚好挂了就崩）。
        const child = inst.child orelse return error.PluginNotRunning;
        const stdin = child.stdin orelse return error.PluginNotRunning;
        var wr = stdin.writer(io, &wbuf);
        wr.interface.writeAll(line) catch return error.CallFailed;
        wr.interface.writeAll("\n") catch return error.CallFailed;
        wr.interface.flush() catch return error.CallFailed;
    }

    fn waitResponse(self: *Host, inst: *Instance, id: u32, deadline_ms: i64) ![]u8 {
        _ = self;
        while (nowMs() < deadline_ms) {
            spinLock(&inst.lines_lock);
            const found = takeLineById(inst, id);
            spinUnlock(&inst.lines_lock);
            if (found) |line| return line;
            for (0..200) |_| {
                std.atomic.spinLoopHint();
            }
        }
        spinLock(&inst.lines_lock);
        log.print("[plugin:{s}] call timeout id={d} pending={d} first={s}", .{ inst.manifest.name, id, inst.lines.items.len, if (inst.lines.items.len > 0) inst.lines.items[0][0..@min(inst.lines.items[0].len, 60)] else "-" });
        spinUnlock(&inst.lines_lock);
        return error.CallTimeout;
    }

    fn killInstance(self: *Host, inst: *Instance) void {
        _ = self;
        inst.intentional.store(true, .release);
        if (!inst.running) {
            inst.state = .stopped;
            return;
        }
        inst.running = false;
        inst.state = .stopped;
        if (inst.child) |*c| {
            c.kill(hostIo());
        }
    }

    fn readerMain(inst: *Instance) void {
        log.print("[plugin:{s}] reader started", .{inst.manifest.name});
        const child = inst.child orelse return; // 已被 killInstance 清空（极短窗口）
        const stdout = child.stdout orelse return;
        // 独立 Threaded 实例：共享 hostIo() 的 Threaded 在 GUI UI 线程上初始化后，
        // reader 线程经它读管道实测收不到数据（headless 正常——共享实例首用于
        // 非 UI 线程）；reader 自己的调度器就地初始化规避。
        var threaded: Io.Threaded = .init(std.heap.page_allocator, .{});
        const io = threaded.io();
        var rbuf: [64 * 1024]u8 = undefined;
        var rd = stdout.reader(io, &rbuf);
        // EOF = 进程退出（kill 关闭管道）→ 线程自然结束
        while (true) {
            // v0.7.6：累积读行（上限 48 MiB）——fs write 的 base64 行远超 64 KiB
            // 缓冲；旧的 takeDelimiter 会 StreamTooLong 且流状态不变（reader 卡死）。
            const line = readLineAlloc(&rd.interface, std.heap.page_allocator, MAX_LINE_BYTES) catch |e| {
                log.print("[plugin:{s}] reader err: {s}", .{ inst.manifest.name, @errorName(e) });
                break;
            };
            const raw = line orelse {
                log.print("[plugin:{s}] reader EOF", .{inst.manifest.name});
                break;
            };
            log.print("[plugin:{s}] rx {d}B", .{ inst.manifest.name, raw.len });
            const trimmed = std.mem.trim(u8, raw, " \t\r");
            if (trimmed.len == 0) {
                std.heap.page_allocator.free(raw);
                continue;
            }
            // v0.7.6：插件 stdout 上的反向请求 / 事件通知 → 按 method 分派；
            // 响应行（无 method）入队给 waitResponse。
            if (looksLikeMethodLine(trimmed)) {
                inst.host.handleMethodLine(inst, trimmed);
                std.heap.page_allocator.free(raw);
                continue;
            }
            const copy = std.heap.page_allocator.dupe(u8, trimmed) catch {
                std.heap.page_allocator.free(raw);
                continue;
            };
            std.heap.page_allocator.free(raw);
            inst.queueLine(copy);
        }
        // v0.7.7：stdout EOF = 子进程退出 → 取退出码/信号 → 崩溃检测/退避重启/禁用。
        // 主动停止（shutdown/kill）路径不能再 wait：`Child.kill` 已 cleanup 并置 id=null，
        // 而 `Child.wait` 对 id==null 是 assert → Debug 构建直接 panic（v0.7.7 首跑 CI
        // 的 GTK3 冒烟即此：98 项全过、退出时 abort）。
        var term: ?std.process.Child.Term = null;
        if (!inst.intentional.load(.acquire)) {
            if (inst.child) |*c| {
                if (c.id != null) term = c.wait(hostIo()) catch null;
            }
        }
        inst.host.onReaderExit(inst, term);
    }

    /// v0.7.7：stderr 行 → `<appData>/plugins/<name>.log`（`[plugin:<name>]` 前缀）。
    fn stderrMain(inst: *Instance) void {
        const child = inst.child orelse return;
        const stderr = child.stderr orelse return;
        // 与 reader 同理：独立调度器（GUI UI 线程初始化过共享实例时管道读不到）
        var threaded: Io.Threaded = .init(std.heap.page_allocator, .{});
        const io = threaded.io();
        var rbuf: [8192]u8 = undefined;
        var rd = stderr.reader(io, &rbuf);
        while (true) {
            const line = readLineAlloc(&rd.interface, std.heap.page_allocator, 256 * 1024) catch break;
            const raw = line orelse break;
            defer std.heap.page_allocator.free(raw);
            const trimmed = std.mem.trim(u8, raw, " \t\r\n");
            if (trimmed.len == 0) continue;
            inst.log.write(trimmed);
        }
    }

    /// v0.7.7 监督：区分正常退出/信号/崩溃，按 1s/2s/4s 退避重启，
    /// 5 分钟窗口内超 `restart_max` → disabled（后续调用 Unavailable，重启应用可恢复）。
    fn onReaderExit(self: *Host, inst: *Instance, term: ?std.process.Child.Term) void {
        const intentional = inst.intentional.load(.acquire);
        inst.running = false;
        if (intentional) {
            inst.state = .stopped;
            self.writeState();
            return;
        }

        var code: ?u8 = null;
        var signal: ?u32 = null;
        if (term) |t| switch (t) {
            .exited => |c| code = c,
            .signal => |s| signal = @intCast(@backingInt(s)),
            else => {},
        };
        // 崩潰：状态/日志/事件三处留痕
        const desc = if (code) |c|
            (std.fmt.allocPrint(self.alloc, "exited code={d}", .{c}) catch "exited")
        else if (signal) |s|
            (std.fmt.allocPrint(self.alloc, "killed signal={d}", .{s}) catch "killed")
        else
            "exited (unknown term)";
        inst.setError(desc);
        inst.logLine(std.fmt.allocPrint(self.alloc, "crashed: {s}", .{desc}) catch "crashed");
        self.emitHostEvent("pluginCrashed", std.fmt.allocPrint(self.alloc, "{{\"name\":{f},\"code\":{?d},\"signal\":{?d}}}", .{
            std.json.fmt(inst.manifest.name, .{}), code, signal,
        }) catch "{}");

        if (!self.shouldRestart(inst)) {
            inst.state = .disabled;
            inst.setError("crash loop: restarts exceeded");
            inst.logLine("disabled (restart budget exhausted)");
            self.emitHostEvent("pluginDisabled", std.fmt.allocPrint(self.alloc, "{{\"name\":{f},\"reason\":\"crash loop\"}}", .{std.json.fmt(inst.manifest.name, .{})}) catch "{}");
            self.writeState();
            return;
        }

        inst.restarts += 1;
        inst.restart_ms[inst.restart_slot % inst.restart_ms.len] = nowMs();
        inst.restart_slot += 1;
        inst.state = .restarting;
        self.writeState();

        const t = std.Thread.spawn(.{}, restartWorker, .{ inst, self }) catch {
            inst.state = .disabled;
            inst.setError("restart thread spawn failed");
            self.writeState();
            return;
        };
        inst.addReader(t);
    }

    /// 窗口内重启次数判定（环形缓冲，只统计窗口内的记录）。
    fn shouldRestart(self: *Host, inst: *Instance) bool {
        if (self.opts.restart_max == 0) return false;
        if (inst.restarts < self.opts.restart_max) return true;
        const now = nowMs();
        const window = self.opts.restart_window_ms;
        var recent: u32 = 0;
        for (inst.restart_ms) |t| {
            if (t != 0 and now - t < window) recent += 1;
        }
        return recent < self.opts.restart_max;
    }

    /// 退避（1s → 2s → 4s，封顶 4s）后重新 spawn + 握手；失败即禁用。
    fn restartWorker(inst: *Instance, self: *Host) void {
        const attempt = inst.restarts;
        const shift: u6 = @intCast(@min(if (attempt == 0) 0 else attempt - 1, 2));
        const delay_ms = self.opts.restart_base_ms << shift;
        hostIo().sleep(.fromMilliseconds(@intCast(delay_ms)), .awake) catch {};
        if (inst.intentional.load(.acquire)) return;

        spinLock(&self.lock);
        defer spinUnlock(&self.lock);
        if (inst.state != .restarting) return;
        self.start(inst) catch |e| {
            inst.state = .disabled;
            inst.setError(@errorName(e));
            inst.logLine(std.fmt.allocPrint(self.alloc, "restart failed: {s}", .{@errorName(e)}) catch "restart failed");
            self.emitHostEvent("pluginDisabled", std.fmt.allocPrint(self.alloc, "{{\"name\":{f},\"reason\":{f}}}", .{
                std.json.fmt(inst.manifest.name, .{}), std.json.fmt(@errorName(e), .{}),
            }) catch "{}");
            self.writeState();
            return;
        };
        inst.logLine(std.fmt.allocPrint(self.alloc, "restarted (attempt {d})", .{attempt}) catch "restarted");
        self.emitHostEvent("pluginRestarted", std.fmt.allocPrint(self.alloc, "{{\"name\":{f},\"attempt\":{d}}}", .{ std.json.fmt(inst.manifest.name, .{}), attempt }) catch "{}");
        self.writeState();
    }

    /// 宿主事件出站（事件名直接进 JS `pluginEvent` 之外的同名事件——
    /// 与 `pluginEvent` 分离，便于前端只订阅监督事件）。
    fn emitHostEvent(self: *Host, event_name: []const u8, payload_json: []const u8) void {
        const emit = self.opts.emit_event orelse return;
        emit(self.opts.emit_user, event_name, payload_json);
    }

    /// v0.7.7：状态快照 JSON（数组）——`window.zilt.plugins.status()` 的返回值。
    /// 注意：start()/restartWorker 持 self.lock 时**不能**走这里（自旋锁不可重入），
    /// 内部路径用 statusJsonLocked。
    pub fn statusJson(self: *Host, alloc: std.mem.Allocator) ![]u8 {
        spinLock(&self.lock);
        defer spinUnlock(&self.lock);
        return self.statusJsonLocked(alloc);
    }

    fn statusJsonLocked(self: *Host, alloc: std.mem.Allocator) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(alloc);
        errdefer out.deinit();
        const w = &out.writer;
        try w.writeAll("[");
        for (self.instances.items, 0..) |*inst, i| {
            if (i != 0) try w.writeAll(",");
            const st: []const u8 = if (inst.disabled_reason != null) "disabled" else inst.state.name();
            try w.print(
                "{{\"name\":{f},\"state\":{f},\"pid\":{d},\"restarts\":{d},\"lastError\":{f},\"sandboxMode\":{f},\"inflight\":{d}}}",
                .{
                    std.json.fmt(inst.manifest.name, .{}),
                    std.json.fmt(st, .{}),
                    inst.pid,
                    inst.restarts,
                    std.json.fmt(inst.last_error, .{}),
                    std.json.fmt(inst.sandbox_mode, .{}),
                    inst.inflight.load(.acquire),
                },
            );
        }
        try w.writeAll("]");
        return out.toOwnedSlice();
    }

    /// v0.7.7：`<appData>/plugins/state.json`（CLI `plugin status --json` 消费）。
    /// 先写 `.tmp` 再 rename——崩溃不会留半截 JSON。
    pub fn writeState(self: *Host) void {
        const path = self.state_path orelse return;
        // 每次状态变化都会写——局部 arena 兜住临时串（避免累计泄漏）
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        // 不取 self.lock：writeState 的调用点可能已持锁（start/restartWorker）
        const body = self.statusJsonLocked(a) catch return;
        const stamp = std.fmt.allocPrint(a, "{{\"updated_at\":\"{s}\",\"plugins\":{s}}}\n", .{ isoNow(a), body }) catch return;
        const tmp = std.fmt.allocPrint(a, "{s}.tmp", .{path}) catch return;
        const io = hostIo();
        Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = stamp }) catch return;
        Io.Dir.cwd().rename(tmp, Io.Dir.cwd(), path, io) catch {
            Io.Dir.cwd().deleteFile(io, tmp) catch {};
        };
    }

    /// v0.7.7：`plugins.restart(name)` —— 仅对 disabled 状态有效（崩溃超限后的恢复入口）。
    pub fn restart(self: *Host, name: []const u8) bool {
        spinLock(&self.lock);
        defer spinUnlock(&self.lock);
        const inst = self.findInstance(name) orelse return false;
        if (inst.disabled_reason != null) return false;
        if (inst.state == .running) return true;
        inst.restarts = 0;
        inst.restart_ms = @splat(0);
        inst.restart_slot = 0;
        self.start(inst) catch return false;
        return true;
    }

    /// v0.7.6：带 method 的行（反向请求 / 事件通知）——解析 method 后分派。
    /// 不能靠子串猜 id：事件 payload 里可能含 `"id":N`（windowMoved 的窗口 id）。
    fn handleMethodLine(self: *Host, inst: *Instance, line: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const parsed = std.json.parseFromSlice(std.json.Value, a, line, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;
        const obj = parsed.value.object;
        const method_v = obj.get("method") orelse return;
        if (method_v != .string) return;
        const method = method_v.string;
        const has_id = obj.get("id") != null;
        if (std.mem.eql(u8, method, "zilt/plugin-event")) {
            if (!has_id) self.handlePluginEventLine(inst, line);
            return;
        }
        if (std.mem.startsWith(u8, method, "zilt/") and has_id) self.handleReverseLine(inst, line);
    }

    /// v0.7.6：反向请求处理（reader 线程）——构建响应行并回写。
    /// v0.7.8-a：反向请求投递到有界 worker 池（每插件 4 / 全局 16）。
    /// reader 线程只解析帧 + 占坑——慢 HTTP 不再顺延同插件的后续 MCP 响应；
    /// 超限立即回 `Busy`（插件侧不需要区分，按错误处理即可）。
    fn handleReverseLine(self: *Host, inst: *Instance, line: []const u8) void {
        const frame = parseProxyFrame(line) orelse {
            inst.logLine("reverse request ignored (bad frame)");
            return;
        };
        // 取消：reader 线程就地处理（不进池——被取消的请求可能正占着 worker）
        if (frame.kind == .cancel) {
            _ = self.requestCancel(inst, frame.id);
            return;
        }
        if (frame.kind == .fs or frame.kind == .http or frame.kind == .settings) {
            if (inst.proxy_active.load(.acquire) >= self.opts.proxy_per_plugin or
                self.proxy_total.load(.acquire) >= self.opts.proxy_global)
            {
                const busy = std.fmt.allocPrint(std.heap.page_allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"error\":{{\"code\":-32010,\"message\":\"Busy\"}}}}", .{frame.id}) catch return;
                defer std.heap.page_allocator.free(busy);
                self.writeLine(inst, busy) catch {};
                inst.logLine("proxy Busy (concurrency limit)");
                return;
            }
            _ = inst.proxy_active.fetchAdd(1, .acq_rel);
            _ = self.proxy_total.fetchAdd(1, .acq_rel);
            const copy = std.heap.page_allocator.dupe(u8, line) catch {
                _ = inst.proxy_active.fetchSub(1, .acq_rel);
                _ = self.proxy_total.fetchSub(1, .acq_rel);
                return;
            };
            const flag = self.registerCancel(frame.id);
            const t = std.Thread.spawn(.{}, proxyWorker, .{ inst, copy, flag, frame.id, frame.kind }) catch {
                std.heap.page_allocator.free(copy);
                _ = inst.proxy_active.fetchSub(1, .acq_rel);
                _ = self.proxy_total.fetchSub(1, .acq_rel);
                self.releaseCancel(frame.id);
                const busy = std.fmt.allocPrint(std.heap.page_allocator, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"error\":{{\"code\":-32010,\"message\":\"Busy\"}}}}", .{frame.id}) catch return;
                defer std.heap.page_allocator.free(busy);
                self.writeLine(inst, busy) catch {};
                return;
            };
            inst.addReader(t);
            return;
        }
        // 其它 zilt/*：MethodNotFound（就地回，避免插件侧 await 悬挂）
        // v1.0.1-g：未声明/未知反向 RPC 的拒绝写入插件日志（审计）
        const resp = buildProxyResponse(std.heap.page_allocator, inst.manifest.fs_scopes, inst.manifest.http_scopes, self.opts, line);
        if (resp) |r| {
            defer std.heap.page_allocator.free(r);
            if (proxyErrorMessage(r)) |msg| {
                inst.logLine(std.fmt.allocPrint(std.heap.page_allocator, "reverse RPC denied: {s}", .{msg}) catch "reverse RPC denied");
            }
            self.writeLine(inst, r) catch {};
        }
    }

    fn proxyWorker(inst: *Instance, line: []u8, cancel: *std.atomic.Value(bool), id: u32, kind: ProxyFrame.Kind) void {
        const host = inst.host;
        defer {
            std.heap.page_allocator.free(line);
            _ = inst.proxy_active.fetchSub(1, .acq_rel);
            _ = host.proxy_total.fetchSub(1, .acq_rel);
            host.releaseCancel(id);
        }
        // v0.8.2：设置操作必须从读/校验/持久化到回包 stdin 写入全程串行。
        // 其它反向代理不获取该锁，避免无关 fs/http 请求互相阻塞。
        if (kind == .settings) yieldLock(&host.settings_lock);
        defer if (kind == .settings) yieldUnlock(&host.settings_lock);
        const resp = buildProxyResponseCtx(std.heap.page_allocator, .{
            .fs_scopes = inst.manifest.fs_scopes,
            .http_scopes = inst.manifest.http_scopes,
            .opts = host.opts,
            .cancel = cancel,
            .chunk_fn = emitProxyChunk,
            .chunk_user = inst,
            .authorize = hostAuthorizeHook,
            .auth_user = inst,
            .plugin_name = inst.manifest.name,
            .settings_schema = inst.manifest.contributes.settings_schema,
        }, line) orelse return;
        defer std.heap.page_allocator.free(resp);
        // v1.0.1-g：代理拒绝审计（ScopeDenied / Blocked / Cancelled / MethodNotFound…）
        // 写入 `<appData>/plugins/<name>.log`（PluginLog 自带自旋锁，多线程安全）
        if (proxyErrorMessage(resp)) |msg| {
            inst.logLine(std.fmt.allocPrint(std.heap.page_allocator, "proxy {s} denied: {s}", .{ @tagName(kind), msg }) catch "proxy denied");
        }
        host.writeLine(inst, resp) catch |e| {
            inst.logLine(std.fmt.allocPrint(std.heap.page_allocator, "proxy response write failed: {s}", .{@errorName(e)}) catch "proxy write failed");
        };
    }

    /// v0.8.1：ProxyCtx 的授权回调（policy=allow 时零成本直通）。
    fn hostAuthorizeHook(user: ?*anyopaque, kind: plugin_acl.Kind, resource: []const u8) bool {
        const inst: *Instance = @ptrCast(@alignCast(user orelse return false));
        if (inst.host.opts.permission_policy == .allow) return true;
        return inst.host.authorize(inst, kind, resource);
    }

    /// `zilt/proxy-chunk` 通知（流式）——worker 线程直接写插件 stdin（写锁串行）。
    fn emitProxyChunk(user: ?*anyopaque, id: u32, kind: []const u8, seq: u32, data_b64: []const u8) void {
        const inst: *Instance = @ptrCast(@alignCast(user orelse return));
        const note = std.fmt.allocPrint(std.heap.page_allocator, "{{\"jsonrpc\":\"2.0\",\"method\":\"zilt/proxy-chunk\",\"params\":{{\"id\":{d},\"kind\":\"{s}\",\"seq\":{d},\"data_b64\":\"{s}\"}}}}", .{ id, kind, seq, data_b64 }) catch return;
        defer std.heap.page_allocator.free(note);
        inst.host.writeLine(inst, note) catch {};
    }

    // ---- v0.7.8：取消登记（固定槽位——指针稳定，worker 持引用） ----
    const CANCEL_SLOTS = 64;

    fn registerCancel(self: *Host, id: u32) *std.atomic.Value(bool) {
        spinLock(&self.cancel_lock);
        defer spinUnlock(&self.cancel_lock);
        for (&self.cancel_slots) |*slot| {
            if (!slot.used) {
                slot.used = true;
                slot.id = id;
                slot.flag.store(false, .release);
                return &slot.flag;
            }
        }
        // 槽满（>64 并发取消登记）：复用 0 号槽（极端场景，取消退化为 no-op）
        self.cancel_slots[0].flag.store(false, .release);
        return &self.cancel_slots[0].flag;
    }

    fn requestCancel(self: *Host, inst: *Instance, id: u32) bool {
        spinLock(&self.cancel_lock);
        defer spinUnlock(&self.cancel_lock);
        for (&self.cancel_slots) |*slot| {
            if (slot.used and slot.id == id) {
                slot.flag.store(true, .release);
                inst.logLine(std.fmt.allocPrint(self.alloc, "cancel requested id={d}", .{id}) catch "cancel requested");
                return true;
            }
        }
        return false;
    }

    fn releaseCancel(self: *Host, id: u32) void {
        spinLock(&self.cancel_lock);
        defer spinUnlock(&self.cancel_lock);
        for (&self.cancel_slots) |*slot| {
            if (slot.used and slot.id == id) {
                slot.used = false;
                return;
            }
        }
    }

    /// v0.7.6：插件事件通知（reader 线程）→ 白名单 → 宿主 emit → JS pluginEvent。
    fn handlePluginEventLine(self: *Host, inst: *Instance, line: []const u8) void {
        const ev = parsePluginEvent(self.alloc, inst.manifest.events, line) orelse {
            log.print("[plugin:{s}] plugin-event dropped (method/params/whitelist)", .{inst.manifest.name});
            return;
        };
        defer {
            self.alloc.free(ev.event);
            self.alloc.free(ev.payload_json);
        }
        const emit = self.opts.emit_event orelse return;
        emit(self.opts.emit_user, ev.event, ev.payload_json);
        log.print("[plugin:{s}] event '{s}' -> host", .{ inst.manifest.name, ev.event });
    }
};

// ---------------------------------------------------------------------------
// v0.7.6：行读取 + 反向请求（zilt/fs）解析/校验/回包
// ---------------------------------------------------------------------------

/// 单行上限：fs write 32 MiB → base64 ≈ 42.7 MiB；预留 JSON/头部余量。
const MAX_LINE_BYTES = 48 * 1024 * 1024;

/// 读一行（不含 `\n`），超过 `max` 返回 StreamTooLong。
/// 0.17 的 `takeDelimiter` 受 reader 缓冲（64 KiB）限制且超长时流状态不变——
/// 这里在 StreamTooLong 时把已缓冲内容累积进动态数组再继续，直到找到换行。
fn readLineAlloc(
    rd: *Io.Reader,
    alloc: std.mem.Allocator,
    max: usize,
) error{ ReadFailed, StreamTooLong, OutOfMemory }!?[]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    while (true) {
        const part = rd.takeDelimiter('\n') catch |e| switch (e) {
            error.StreamTooLong => {
                const buffered = rd.buffered();
                if (buffered.len == 0) return error.StreamTooLong;
                out.appendSlice(alloc, buffered) catch return error.OutOfMemory;
                if (out.items.len > max) return error.StreamTooLong;
                rd.tossBuffered();
                continue;
            },
            error.ReadFailed => return error.ReadFailed,
        };
        if (part) |p| {
            out.appendSlice(alloc, p) catch return error.OutOfMemory;
            if (out.items.len > max) return error.StreamTooLong;
            const owned = try out.toOwnedSlice(alloc);
            return owned;
        }
        if (out.items.len == 0) return null;
        const owned = try out.toOwnedSlice(alloc);
        return owned;
    }
}

/// v0.7.6：插件 stdout 行是否为「带 method 的行」（反向请求/通知）；响应行无 method。
/// JSON 字符串里的转义文本（`\"method\"`）不会命中。
fn looksLikeMethodLine(line: []const u8) bool {
    return std.mem.indexOf(u8, line, "\"method\"") != null;
}

pub const PluginEvent = struct {
    event: []const u8,
    payload_json: []const u8,
};

/// 解析插件事件通知（params.event/payload）；event 不在 provides.events → null。
/// 返回的两个切片由调用方按同一 allocator 释放。
pub fn parsePluginEvent(alloc: std.mem.Allocator, events: []const []const u8, line: []const u8) ?PluginEvent {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = std.json.parseFromSlice(std.json.Value, a, line, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const obj = parsed.value.object;
    const method_v = obj.get("method") orelse return null;
    if (method_v != .string or !std.mem.eql(u8, method_v.string, "zilt/plugin-event")) return null;
    // 通知语义：带 id 的是请求（不当作事件）
    if (obj.get("id") != null) return null;
    const params_v = obj.get("params") orelse return null;
    if (params_v != .object) return null;
    const event_v = params_v.object.get("event") orelse return null;
    if (event_v != .string) return null;

    var allowed = false;
    for (events) |e| {
        if (std.mem.eql(u8, e, event_v.string)) {
            allowed = true;
            break;
        }
    }
    if (!allowed) return null;

    const payload_json = if (params_v.object.get("payload")) |pv|
        std.fmt.allocPrint(a, "{f}", .{std.json.fmt(pv, .{})}) catch return null
    else
        "null";

    const event_copy = alloc.dupe(u8, event_v.string) catch return null;
    const payload_copy = alloc.dupe(u8, payload_json) catch {
        alloc.free(event_copy);
        return null;
    };
    return .{ .event = event_copy, .payload_json = payload_copy };
}

/// 反向请求帧的最小信息（reader 线程用于并发/取消判定，不解析 params）。
/// method 归类成枚举——**不要**返回指向解析 arena 的字符串切片（arena 已释放，
/// v0.7.8 首跑 CI 因此 use-after-free 卡死在 demo.hostFs）。
pub const ProxyFrame = struct {
    id: u32,
    kind: Kind,

    pub const Kind = enum { fs, http, settings, cancel, other };
};

pub fn parseProxyFrame(line: []const u8) ?ProxyFrame {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = std.json.parseFromSlice(std.json.Value, a, line, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const obj = parsed.value.object;
    const id: u32 = switch (obj.get("id") orelse return null) {
        .integer => |n| if (n >= 0 and n <= std.math.maxInt(u32)) @intCast(n) else return null,
        else => return null,
    };
    const mv = obj.get("method") orelse return null;
    if (mv != .string) return null;
    const kind: ProxyFrame.Kind = if (std.mem.eql(u8, mv.string, "zilt/fs"))
        .fs
    else if (std.mem.eql(u8, mv.string, "zilt/http"))
        .http
    else if (std.mem.eql(u8, mv.string, "zilt/settings"))
        .settings
    else if (std.mem.eql(u8, mv.string, "zilt/cancel"))
        .cancel
    else
        .other;
    return .{ .id = id, .kind = kind };
}

/// 兼容包装（v0.7.6 形态；单测与旧调用点用）。
pub fn buildProxyResponse(
    alloc: std.mem.Allocator,
    fs_scopes: []const []const u8,
    http_scopes: []const []const u8,
    opts: Options,
    line: []const u8,
) ?[]u8 {
    return buildProxyResponseCtx(alloc, .{ .fs_scopes = fs_scopes, .http_scopes = http_scopes, .opts = opts }, line);
}

/// 反向请求 → 响应行（分配自 alloc；非反向请求/无有效 id 返回 null）。
/// 纯逻辑 + 平台回调，单测可直接注入假 exec。
pub fn buildProxyResponseCtx(alloc: std.mem.Allocator, ctx: ProxyCtx, line: []const u8) ?[]u8 {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = std.json.parseFromSlice(std.json.Value, a, line, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const obj = parsed.value.object;

    const id_v = obj.get("id") orelse return null;
    const id: u32 = switch (id_v) {
        .integer => |n| if (n >= 0 and n <= std.math.maxInt(u32)) @intCast(n) else return null,
        else => return null,
    };
    const method_v = obj.get("method") orelse return null;
    if (method_v != .string) return null;
    const method = method_v.string;

    if (ctx.cancelled()) return errorLine(alloc, id, "Cancelled");
    const params_v = obj.get("params") orelse return errorLine(alloc, id, "BadRequest");
    if (params_v != .object) return errorLine(alloc, id, "BadRequest");
    // 只交付 fs / http / settings；其它 zilt/* 明确回错，避免插件侧 await 悬挂。
    if (std.mem.eql(u8, method, "zilt/fs")) return buildFsResponse(alloc, a, id, params_v.object, ctx);
    if (std.mem.eql(u8, method, "zilt/http")) return buildHttpResponse(alloc, a, id, params_v.object, ctx);
    if (std.mem.eql(u8, method, "zilt/settings")) return buildSettingsResponse(alloc, a, id, params_v.object, ctx);
    return errorLine(alloc, id, "MethodNotFound");
}

/// v0.8.2：插件设置反向 RPC。所有 schema/文件/值边界由 plugin_settings 统一校验。
fn buildSettingsResponse(
    alloc: std.mem.Allocator,
    a: std.mem.Allocator,
    id: u32,
    params: std.json.ObjectMap,
    ctx: ProxyCtx,
) ?[]u8 {
    if (ctx.plugin_name.len == 0) return errorLine(alloc, id, "BadRequest");
    const action_v = params.get("action") orelse return errorLine(alloc, id, "BadRequest");
    if (action_v != .string) return errorLine(alloc, id, "BadRequest");
    const schema = ctx.settings_schema orelse EMPTY_SETTINGS_SCHEMA;

    if (std.mem.eql(u8, action_v.string, "get")) {
        const key_v = params.get("key") orelse return errorLine(alloc, id, "BadRequest");
        if (key_v != .string) return errorLine(alloc, id, "BadRequest");
        if (ctx.settings_schema == null) return errorLine(alloc, id, "UnknownSettingKey");
        const value = plugin_settings.getValue(a, ctx.opts.app_data_root, ctx.plugin_name, schema, key_v.string, ctx.opts.settings_limits) catch |err|
            return errorLine(alloc, id, settingsErrorName(err));
        return wrapResult(alloc, id, std.fmt.allocPrint(a, "{{\"value\":{s}}}", .{value}) catch return errorLine(alloc, id, "OutOfMemory"));
    }

    if (std.mem.eql(u8, action_v.string, "set")) {
        const key_v = params.get("key") orelse return errorLine(alloc, id, "BadRequest");
        if (key_v != .string) return errorLine(alloc, id, "BadRequest");
        const value_v = params.get("value") orelse return errorLine(alloc, id, "BadRequest");
        if (ctx.settings_schema == null) return errorLine(alloc, id, "UnknownSettingKey");
        const value_json = std.fmt.allocPrint(a, "{f}", .{std.json.fmt(value_v, .{})}) catch
            return errorLine(alloc, id, "OutOfMemory");
        const value = plugin_settings.setValue(a, ctx.opts.app_data_root, ctx.plugin_name, schema, key_v.string, value_json, ctx.opts.settings_limits) catch |err|
            return errorLine(alloc, id, settingsErrorName(err));
        return wrapResult(alloc, id, std.fmt.allocPrint(a, "{{\"value\":{s}}}", .{value}) catch return errorLine(alloc, id, "OutOfMemory"));
    }

    if (std.mem.eql(u8, action_v.string, "all")) {
        if (ctx.settings_schema == null) return wrapResult(alloc, id, "{\"values\":{}}");
        const values_json = plugin_settings.getAllValues(a, ctx.opts.app_data_root, ctx.plugin_name, schema, ctx.opts.settings_limits) catch |err|
            return errorLine(alloc, id, settingsErrorName(err));
        const values = std.mem.trim(u8, values_json, " \t\r\n");
        const body = std.fmt.allocPrint(a, "{{\"values\":{s}}}", .{values}) catch
            return errorLine(alloc, id, "OutOfMemory");
        return wrapResult(alloc, id, body);
    }

    return errorLine(alloc, id, "BadRequest");
}

/// 反向 RPC 的稳定错误名（不泄漏平台/文件系统细节）。
fn settingsErrorName(err: plugin_settings.Error) []const u8 {
    return switch (err) {
        error.UnknownSettingKey => "UnknownSettingKey",
        error.MissingRequiredSetting => "MissingRequiredSetting",
        error.SettingNotFound => "SettingNotFound",
        error.InvalidSettingValue => "InvalidSettingValue",
        error.SettingsTooLarge => "SettingsTooLarge",
        error.InvalidSettingsFile => "InvalidSettingsFile",
        error.SettingsIo => "SettingsIo",
        error.InvalidSettingsSchema => "InvalidSettingsSchema",
        error.UnknownSettingType => "InvalidSettingsSchema",
        error.InvalidSettingDefault => "InvalidSettingsSchema",
        error.InvalidPluginName => "BadRequest",
        error.OutOfMemory => "OutOfMemory",
    };
}

/// zilt/fs：op/scope/path → 逃逸检查 → manifest ACL → 大小上限 → 平台回调。
/// v0.7.8：`offset`/`len`/`append`（范围读写）+ `stream:true`（分块回调，读侧内存可控）。
fn buildFsResponse(
    alloc: std.mem.Allocator,
    a: std.mem.Allocator,
    id: u32,
    params: std.json.ObjectMap,
    ctx: ProxyCtx,
) ?[]u8 {
    const op_v = params.get("op") orelse return errorLine(alloc, id, "BadRequest");
    if (op_v != .string) return errorLine(alloc, id, "BadRequest");
    const op = FsOp.fromName(op_v.string) orelse return errorLine(alloc, id, "UnknownOp");

    const scope_v = params.get("scope") orelse return errorLine(alloc, id, "BadRequest");
    if (scope_v != .string) return errorLine(alloc, id, "BadRequest");
    const scope = fs_api.Scope.fromName(scope_v.string) catch return errorLine(alloc, id, "UnknownScope");

    const path_v = params.get("path") orelse return errorLine(alloc, id, "BadRequest");
    if (path_v != .string) return errorLine(alloc, id, "BadRequest");
    const path = path_v.string;
    if (!fs_api.isSafeRelative(path)) return errorLine(alloc, id, "PathEscape");

    // ACL：资源串必须命中 manifest permissions.fs 任一 glob（无隐式 appData 授权）
    const resource = fs_api.resourceString(a, scope, path) catch return errorLine(alloc, id, "BadRequest");
    var allowed = false;
    for (ctx.fs_scopes) |pat| {
        if (fs_api.globMatch(pat, resource)) {
            allowed = true;
            break;
        }
    }
    if (!allowed) return errorLine(alloc, id, "ScopeDenied");
    // v0.8.1：运行时授权（policy=allow 时直通；prompt/deny 见 Host.authorize）
    if (ctx.authorize) |f| {
        if (!f(ctx.auth_user, .fs, resource)) return errorLine(alloc, id, "ScopeDenied");
    }

    var data: []const u8 = "";
    if (op == .write) {
        const dv = params.get("data_b64") orelse return errorLine(alloc, id, "BadRequest");
        if (dv != .string) return errorLine(alloc, id, "BadRequest");
        const size = std.base64.standard.Decoder.calcSizeForSlice(dv.string) catch
            return errorLine(alloc, id, "BadRequest");
        if (size > ctx.opts.fs_limits.max_write) return errorLine(alloc, id, "TooLarge");
        const buf = a.alloc(u8, size) catch return errorLine(alloc, id, "TooLarge");
        std.base64.standard.Decoder.decode(buf, dv.string) catch
            return errorLine(alloc, id, "BadRequest");
        data = buf;
    }

    // v0.7.8：范围/追加参数
    var offset: u64 = 0;
    if (params.get("offset")) |ov| {
        if (ov != .integer or ov.integer < 0) return errorLine(alloc, id, "BadRequest");
        offset = @intCast(ov.integer);
    }
    var want_len: ?usize = null;
    if (params.get("len")) |lv| {
        if (lv != .integer or lv.integer <= 0) return errorLine(alloc, id, "BadRequest");
        want_len = @intCast(@min(@as(u64, @intCast(lv.integer)), @as(u64, ctx.opts.fs_limits.max_read)));
    }
    var append = false;
    if (params.get("append")) |av| {
        if (av != .bool) return errorLine(alloc, id, "BadRequest");
        append = av.bool;
    }
    var stream = false;
    if (params.get("stream")) |sv| {
        if (sv != .bool) return errorLine(alloc, id, "BadRequest");
        stream = sv.bool;
    }

    const exec = ctx.opts.exec_fs_fn orelse return errorLine(alloc, id, "ScopeUnavailable");

    // 流式读：按 chunk 逐段执行平台回调（内存上限 = chunk 大小）
    if (stream and op == .read and ctx.chunk_fn != null) {
        const st = switch (exec(ctx.opts.exec_fs_user, a, &FsRequest{ .op = .stat, .scope = scope, .path = path })) {
            .stat => |s| s,
            .failure => |f| return errorLine(alloc, id, switch (f) {
                .scope_unavailable => "ScopeUnavailable",
                .not_found => "NotFound",
                .too_large => "TooLarge",
                .io_failed => "IoFailed",
            }),
            else => return errorLine(alloc, id, "IoFailed"),
        };
        if (st.dir) return errorLine(alloc, id, "BadRequest");
        var cur = offset;
        var seq: u32 = 0;
        var total: u64 = 0;
        const chunk_max = if (ctx.opts.proxy_chunk_bytes == 0) 64 * 1024 else ctx.opts.proxy_chunk_bytes;
        while (cur < st.size) {
            if (ctx.cancelled()) return errorLine(alloc, id, "Cancelled");
            const remaining = st.size - cur;
            const want: usize = @intCast(@min(remaining, @as(u64, chunk_max)));
            const out = exec(ctx.opts.exec_fs_user, a, &FsRequest{
                .op = .read,
                .scope = scope,
                .path = path,
                .offset = cur,
                .len = want,
            });
            switch (out) {
                .data => |bytes| {
                    if (bytes.len == 0) break;
                    const b64 = a.alloc(u8, std.base64.standard.Encoder.calcSize(bytes.len)) catch
                        return errorLine(alloc, id, "TooLarge");
                    _ = std.base64.standard.Encoder.encode(b64, bytes);
                    ctx.chunk_fn.?(ctx.chunk_user, id, "fs", seq, b64);
                    seq += 1;
                    total += bytes.len;
                    cur += bytes.len;
                    if (want_len) |wl| if (total >= wl) break;
                },
                .failure => |f| return errorLine(alloc, id, switch (f) {
                    .scope_unavailable => "ScopeUnavailable",
                    .not_found => "NotFound",
                    .too_large => "TooLarge",
                    .io_failed => "IoFailed",
                }),
                else => return errorLine(alloc, id, "IoFailed"),
            }
        }
        const body = std.fmt.allocPrint(a, "{{\"len\":{d},\"chunks\":{d}}}", .{ total, seq }) catch
            return errorLine(alloc, id, "IoFailed");
        return wrapResult(alloc, id, body);
    }

    const req = FsRequest{
        .op = op,
        .scope = scope,
        .path = path,
        .data = data,
        .offset = offset,
        .len = want_len,
        .append = append,
    };
    if (ctx.cancelled()) return errorLine(alloc, id, "Cancelled");
    const fs_out = exec(ctx.opts.exec_fs_user, a, &req);
    if (ctx.cancelled()) return errorLine(alloc, id, "Cancelled");
    return switch (fs_out) {
        .data => |bytes| blk: {
            const encoded = a.alloc(u8, std.base64.standard.Encoder.calcSize(bytes.len)) catch
                return errorLine(alloc, id, "TooLarge");
            _ = std.base64.standard.Encoder.encode(encoded, bytes);
            const body = std.fmt.allocPrint(a, "{{\"data_b64\":\"{s}\",\"len\":{d}}}", .{ encoded, bytes.len }) catch
                return errorLine(alloc, id, "IoFailed");
            break :blk wrapResult(alloc, id, body);
        },
        .written => |n| blk: {
            const body = std.fmt.allocPrint(a, "{{\"written\":{d}}}", .{n}) catch
                return errorLine(alloc, id, "IoFailed");
            break :blk wrapResult(alloc, id, body);
        },
        .entries => |entries| blk: {
            var body: std.ArrayListUnmanaged(u8) = .empty;
            body.appendSlice(a, "{\"entries\":[") catch return errorLine(alloc, id, "IoFailed");
            for (entries, 0..) |e, i| {
                if (i != 0) body.append(a, ',') catch return errorLine(alloc, id, "IoFailed");
                const name_json = std.json.Stringify.valueAlloc(a, e.name, .{}) catch
                    return errorLine(alloc, id, "IoFailed");
                body.print(a, "{{\"name\":{s},\"kind\":\"{s}\",\"size\":{d}}}", .{
                    name_json, if (e.dir) "dir" else "file", e.size,
                }) catch return errorLine(alloc, id, "IoFailed");
            }
            body.appendSlice(a, "]}") catch return errorLine(alloc, id, "IoFailed");
            break :blk wrapResult(alloc, id, body.items);
        },
        .stat => |st| blk: {
            const body = std.fmt.allocPrint(a, "{{\"kind\":\"{s}\",\"size\":{d}}}", .{
                if (st.dir) "dir" else "file", st.size,
            }) catch return errorLine(alloc, id, "IoFailed");
            break :blk wrapResult(alloc, id, body);
        },
        .failure => |f| errorLine(alloc, id, switch (f) {
            .scope_unavailable => "ScopeUnavailable",
            .not_found => "NotFound",
            .io_failed => "IoFailed",
            .too_large => "TooLarge",
        }),
    };
}

/// zilt/http：scheme → manifest URL glob → 头/体大小 → 超时上限 → 平台回调。
fn buildHttpResponse(
    alloc: std.mem.Allocator,
    a: std.mem.Allocator,
    id: u32,
    params: std.json.ObjectMap,
    ctx: ProxyCtx,
) ?[]u8 {
    const m_v = params.get("method") orelse return errorLine(alloc, id, "BadRequest");
    if (m_v != .string) return errorLine(alloc, id, "BadRequest");
    const hm = httpMethodFromName(m_v.string) orelse return errorLine(alloc, id, "BadRequest");

    const url_v = params.get("url") orelse return errorLine(alloc, id, "BadRequest");
    if (url_v != .string) return errorLine(alloc, id, "BadRequest");
    const url = url_v.string;
    if (url.len == 0 or url.len > HTTP_MAX_URL_BYTES) return errorLine(alloc, id, "BadRequest");
    const parsed = net.parseUrl(url) catch return errorLine(alloc, id, "BadUrl");
    if (!std.ascii.eqlIgnoreCase(parsed.scheme, "http") and !std.ascii.eqlIgnoreCase(parsed.scheme, "https"))
        return errorLine(alloc, id, "Unsupported");

    // ACL：完整 URL 必须命中 manifest permissions.http 任一 glob
    var allowed = false;
    for (ctx.http_scopes) |pat| {
        if (fs_api.globMatch(pat, url)) {
            allowed = true;
            break;
        }
    }
    if (!allowed) return errorLine(alloc, id, "Blocked");
    if (ctx.authorize) |f| {
        if (!f(ctx.auth_user, .http, url)) return errorLine(alloc, id, "ScopeDenied");
    }

    var headers: std.ArrayListUnmanaged(HttpHeader) = .empty;
    var header_bytes: usize = 0;
    if (params.get("headers")) |hv| {
        if (hv != .object) return errorLine(alloc, id, "BadRequest");
        var it = hv.object.iterator();
        while (it.next()) |kv| {
            if (headers.items.len >= HTTP_MAX_HEADERS) return errorLine(alloc, id, "TooLarge");
            if (kv.value_ptr.* != .string) return errorLine(alloc, id, "BadRequest");
            const name = kv.key_ptr.*;
            const value = kv.value_ptr.string;
            if (!validHeaderName(name) or std.mem.indexOfAny(u8, value, "\r\n") != null)
                return errorLine(alloc, id, "BadRequest");
            header_bytes += name.len + value.len;
            if (header_bytes > HTTP_MAX_HEADER_BYTES) return errorLine(alloc, id, "TooLarge");
            headers.append(a, .{ .name = name, .value = value }) catch
                return errorLine(alloc, id, "TooLarge");
        }
    }

    var body: []const u8 = "";
    if (params.get("body_b64")) |bv| {
        if (bv != .string) return errorLine(alloc, id, "BadRequest");
        const size = std.base64.standard.Decoder.calcSizeForSlice(bv.string) catch
            return errorLine(alloc, id, "BadRequest");
        if (size > ctx.opts.http_max_body) return errorLine(alloc, id, "TooLarge");
        const buf = a.alloc(u8, size) catch return errorLine(alloc, id, "TooLarge");
        std.base64.standard.Decoder.decode(buf, bv.string) catch
            return errorLine(alloc, id, "BadRequest");
        body = buf;
    }

    var timeout_ms: u32 = HTTP_MAX_TIMEOUT_MS;
    if (params.get("timeout_ms")) |tv| {
        if (tv != .integer) return errorLine(alloc, id, "BadRequest");
        if (tv.integer <= 0) return errorLine(alloc, id, "BadRequest");
        const n: u64 = @intCast(tv.integer);
        timeout_ms = @intCast(@min(n, HTTP_MAX_TIMEOUT_MS));
    }

    var stream = false;
    if (params.get("stream")) |sv| {
        if (sv != .bool) return errorLine(alloc, id, "BadRequest");
        stream = sv.bool;
    }

    const exec = ctx.opts.exec_http_fn orelse return errorLine(alloc, id, "Unavailable");
    const req = HttpRequest{
        .method = hm,
        .url = url,
        .headers = headers.items,
        .body = body,
        .timeout_ms = timeout_ms,
    };
    if (ctx.cancelled()) return errorLine(alloc, id, "Cancelled");
    const http_out = exec(ctx.opts.exec_http_user, a, &req);
    if (ctx.cancelled()) return errorLine(alloc, id, "Cancelled");
    return switch (http_out) {
        .ok => |r| blk: {
            // v0.7.8 流式（opt-in）：按 chunk 切块发给 `zilt/proxy-chunk`，
            // 最终结果只回 status/len（插件侧按块拼接）。
            if (stream and ctx.chunk_fn != null) {
                const chunk_max = if (ctx.opts.proxy_chunk_bytes == 0) 64 * 1024 else ctx.opts.proxy_chunk_bytes;
                var seq: u32 = 0;
                var i: usize = 0;
                while (i < r.body.len) {
                    const n = @min(chunk_max, r.body.len - i);
                    const b64 = a.alloc(u8, std.base64.standard.Encoder.calcSize(n)) catch
                        return errorLine(alloc, id, "TooLarge");
                    _ = std.base64.standard.Encoder.encode(b64, r.body[i .. i + n]);
                    ctx.chunk_fn.?(ctx.chunk_user, id, "http", seq, b64);
                    seq += 1;
                    i += n;
                }
                const stream_body = std.fmt.allocPrint(a, "{{\"status\":{d},\"len\":{d},\"chunks\":{d}}}", .{
                    r.status, r.body.len, seq,
                }) catch return errorLine(alloc, id, "IoFailed");
                break :blk wrapResult(alloc, id, stream_body);
            }
            const encoded = a.alloc(u8, std.base64.standard.Encoder.calcSize(r.body.len)) catch
                return errorLine(alloc, id, "TooLarge");
            _ = std.base64.standard.Encoder.encode(encoded, r.body);
            const response_body = std.fmt.allocPrint(
                a,
                "{{\"status\":{d},\"body_b64\":\"{s}\",\"len\":{d}}}",
                .{ r.status, encoded, r.body.len },
            ) catch return errorLine(alloc, id, "IoFailed");
            break :blk wrapResult(alloc, id, response_body);
        },
        .failure => |f| errorLine(alloc, id, switch (f) {
            .unavailable => "Unavailable",
            .unsupported => "Unsupported",
            .blocked => "Blocked",
            .too_large => "TooLarge",
            .timeout => "Timeout",
            .io_failed => "IoFailed",
        }),
    };
}

/// RFC 7230 token（请求头名）；拒绝控制字符与注入。
fn validHeaderName(name: []const u8) bool {
    if (name.len == 0 or name.len > 128) return false;
    for (name) |ch| {
        if (std.ascii.isAlphanumeric(ch)) continue;
        if (std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", ch) != null) continue;
        return false;
    }
    return true;
}

/// v0.12.4：复用 `packages/plugin-kit` 的 JSON-RPC 帧编码。
fn wrapResult(alloc: std.mem.Allocator, id: u32, body_json: []const u8) ?[]u8 {
    return plugin_kit.protocol.encodeResultInt(alloc, id, body_json) catch null;
}

fn errorLine(alloc: std.mem.Allocator, id: u32, name: []const u8) ?[]u8 {
    return plugin_kit.protocol.encodeErrorInt(alloc, id, -32010, name) catch null;
}

/// v1.0.1-g：从反向 RPC 响应行提取错误消息（`{"error":{...,"message":"<name>"}}`）；
/// 成功响应（含 `"result"`）返回 null。用于拒绝审计日志（纯字符串扫描，零分配）。
pub fn proxyErrorMessage(response: []const u8) ?[]const u8 {
    const e = std.mem.indexOf(u8, response, "\"error\":") orelse return null;
    const rest = response[e..];
    const m = std.mem.indexOf(u8, rest, "\"message\":\"") orelse return null;
    const start = m + "\"message\":\"".len;
    const end = std.mem.indexOfScalarPos(u8, rest, start, '"') orelse return null;
    if (end <= start) return null;
    return rest[start..end];
}

/// 取走匹配 id 的响应行（在 lines_mutex 保护下调用）。
fn takeLineById(inst: *Instance, id: u32) ?[]u8 {
    for (inst.lines.items, 0..) |line, i| {
        if (lineHasId(line, id)) {
            return inst.lines.orderedRemove(i);
        }
    }
    return null;
}

/// 行内 JSON 是否含 `"id":<n>`（手写扫描——不整树解析，通知行无 id 天然跳过）。
fn lineHasId(line: []const u8, id: u32) bool {
    var i: usize = 0;
    const needle = "\"id\":";
    while (std.mem.indexOfPos(u8, line, i, needle)) |pos| {
        var j = pos + needle.len;
        while (j < line.len and (line[j] == ' ')) j += 1;
        const v = parseUint(line[j..]) orelse {
            i = pos + needle.len;
            continue;
        };
        if (v == id) return true;
        i = pos + needle.len;
    }
    return false;
}

fn parseUint(s: []const u8) ?u32 {
    var v: u32 = 0;
    var n: usize = 0;
    while (n < s.len and std.ascii.isDigit(s[n])) : (n += 1) {
        v = v * 10 + (s[n] - '0');
        if (v > 0xFFFF_FFFF / 10) return null;
    }
    if (n == 0) return null;
    return v;
}

/// MCP stdio 请求行（line-delimited JSON-RPC）。
pub fn encodeRequest(alloc: std.mem.Allocator, id: u32, method: []const u8, params_json: []const u8) ![]u8 {
    return std.fmt.allocPrint(
        alloc,
        "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}",
        .{ id, method, params_json },
    );
}

/// notification 行（params 为 null 时省略）。
pub fn encodeNotification(buf: []u8, method: []const u8, params_json: ?[]const u8) ![]const u8 {
    if (params_json) |p| {
        return std.fmt.bufPrint(buf, "{{\"jsonrpc\":\"2.0\",\"method\":\"{s}\",\"params\":{s}}}", .{ method, p });
    }
    return std.fmt.bufPrint(buf, "{{\"jsonrpc\":\"2.0\",\"method\":\"{s}\"}}", .{method});
}

/// tools/call 响应 → 工具结果文本（result.content[0].text 是 JSON 文本 → 原样提取）。
/// 插件约定：命令结果 JSON 放在 content[0].text（MCP 工具结果的标准形态）。
pub fn extractToolResult(alloc: std.mem.Allocator, resp_json: []const u8) ![]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, resp_json, .{});
    defer parsed.deinit();
    const root = parsed.value;
    if (root != .object) return error.CallFailed;
    if (root.object.get("error") != null) return error.CallFailed;
    const result = root.object.get("result") orelse return error.CallFailed;
    if (result != .object) return error.CallFailed;
    const content = result.object.get("content") orelse return error.CallFailed;
    if (content != .array or content.array.items.len == 0) return error.CallFailed;
    const first = content.array.items[0];
    if (first != .object) return error.CallFailed;
    const text = first.object.get("text") orelse return error.CallFailed;
    if (text != .string) return error.CallFailed;
    return alloc.dupe(u8, text.string);
}

/// v0.7.7：UTC ISO8601（state.json 的 updated_at；秒精度）。
fn isoNow(alloc: std.mem.Allocator) []const u8 {
    const secs = Io.Timestamp.now(hostIo(), .real).toSeconds();
    const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@max(secs, 0)) };
    const yd = es.getEpochDay().calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    return std.fmt.allocPrint(alloc, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        yd.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
    }) catch "";
}

/// v0.8.1：读环境变量（Windows 经 win32；POSIX 走 std.c）——headless/CI 的策略覆盖。
fn getEnvAlloc(alloc: std.mem.Allocator, name: []const u8) ?[]const u8 {
    if (comptime @import("builtin").os.tag == .windows) {
        const w = @import("platform/windows/win32.zig");
        return w.getEnvUtf8(alloc, name);
    }
    const name_z = alloc.allocSentinel(u8, name.len, 0) catch return null;
    defer alloc.free(name_z);
    @memcpy(name_z[0..name.len], name);
    const v = std.c.getenv(name_z.ptr) orelse return null;
    return alloc.dupe(u8, std.mem.span(v)) catch null;
}

fn nowMs() i64 {
    // 0.17：wall clock 经 Io.Clock.real（std.time.milliTimestamp 已移除）
    return @intCast(@divFloor(Io.Timestamp.now(hostIo(), .real).nanoseconds, std.time.ns_per_ms));
}

fn hostIo() Io {
    // 惰性 Threaded（装载期文件读取用；与 cli/tool 侧同款模式）
    const S = struct {
        var threaded: Io.Threaded = undefined;
        var ready = false;
    };
    if (!S.ready) {
        S.threaded = .init(std.heap.page_allocator, .{});
        S.ready = true;
    }
    return S.threaded.io();
}

// ---------------------------------------------------------------------------
// 纯逻辑单测（spawn 路径由 demo 插件冒烟覆盖）
// ---------------------------------------------------------------------------

const testing = std.testing;

test "encodeRequest / encodeNotification 形状" {
    const req = try encodeRequest(testing.allocator, 7, "tools/call", "{\"name\":\"q\"}");
    defer testing.allocator.free(req);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/call\",\"params\":{\"name\":\"q\"}}", req);

    var nbuf: [256]u8 = undefined;
    const note = try encodeNotification(&nbuf, "notifications/initialized", null);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", note);
    const note2 = try encodeNotification(&nbuf, "zilt/host-event", "{\"a\":1}");
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"method\":\"zilt/host-event\",\"params\":{\"a\":1}}", note2);
}

test "v0.8.2: Host sandbox argv selection wraps only bwrap and sandbox-exec" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv: []const []const u8 = &.{ "node", "plugin.mjs" };

    const cooperative = try sandboxSpawnArgv(a, .cooperative, "/tmp/p", argv, testing.io);
    try testing.expect(cooperative.ptr == argv.ptr);
    try testing.expectEqualStrings("node", cooperative[0]);
    try testing.expectEqualStrings("plugin.mjs", cooperative[1]);

    const job = try sandboxSpawnArgv(a, .job, "/tmp/p", argv, testing.io);
    try testing.expect(job.ptr == argv.ptr);

    const bwrap = try sandboxSpawnArgv(a, .bwrap, "/tmp/p", argv, testing.io);
    try testing.expectEqualStrings("bwrap", bwrap[0]);
    // 解释器会被解析成绝对路径（PATH 里找不到时保持 "node" 原样）
    try testing.expect(std.mem.endsWith(u8, bwrap[bwrap.len - 2], "node"));
    try testing.expectEqualStrings("plugin.mjs", bwrap[bwrap.len - 1]);

    const sandbox_exec = try sandboxSpawnArgv(a, .sandbox_exec, "/tmp/p", argv, testing.io);
    try testing.expectEqualStrings("sandbox-exec", sandbox_exec[0]);
    try testing.expect(std.mem.indexOf(u8, sandbox_exec[2], "(deny default)") != null);
    try testing.expectEqualStrings("node", sandbox_exec[sandbox_exec.len - 2]);
    try testing.expectEqualStrings("plugin.mjs", sandbox_exec[sandbox_exec.len - 1]);
}

test "lineHasId / parseUint 扫描" {
    try testing.expect(lineHasId("{\"jsonrpc\":\"2.0\",\"id\":42,\"result\":{}}", 42));
    try testing.expect(lineHasId("{ \"id\": 42 }", 42)); // 带空格
    try testing.expect(!lineHasId("{\"jsonrpc\":\"2.0\",\"method\":\"x\"}", 1)); // 通知行
    try testing.expect(!lineHasId("{\"id\":43}", 42));
    try testing.expect(!lineHasId("{\"result\":{\"quote\":\"id\\\":5\"}}", 5)); // 字符串内的 "id": 不算（简化扫描：匹配后跟数字才算——引号内 5 不是数字开头）
}

test "extractToolResult 提取 content[0].text" {
    const out = try extractToolResult(testing.allocator, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"{\\\"ok\\\":true}\"}]}}");
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("{\"ok\":true}", out);
    try testing.expectError(error.CallFailed, extractToolResult(testing.allocator, "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32601,\"message\":\"nope\"}}"));
}

test "validateAgainstDeny 经 manifest 模块复用（ACL 第一/二层一致性）" {
    try withArenaManifest(struct {
        fn run(a: std.mem.Allocator) !void {
            const m = try plugin_manifest.parse(a,
                \\{"name": "p", "version": "1.0.0", "platforms": ["linux", "windows"],
                \\ "entry": {"linux": "b", "windows": "b.exe"}, "provides": {"commands": ["go"]}}
            );
            try testing.expect(plugin_manifest.validateAgainstDeny(m, &.{}));
            try testing.expect(!plugin_manifest.validateAgainstDeny(m, &.{"p.go"}));
        }
    }.run);
}

test "v0.7.6-c: parsePluginEvent 白名单 + payload 原样" {
    const events = &.{"demoEvent"};
    const hit = parsePluginEvent(testing.allocator, events, "{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{\"event\":\"demoEvent\",\"payload\":{\"n\":1}}}").?;
    defer testing.allocator.free(hit.event);
    defer testing.allocator.free(hit.payload_json);
    try testing.expectEqualStrings("demoEvent", hit.event);
    try testing.expectEqualStrings("{\"n\":1}", hit.payload_json);

    const no_payload = parsePluginEvent(testing.allocator, events, "{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{\"event\":\"demoEvent\"}}").?;
    defer testing.allocator.free(no_payload.event);
    defer testing.allocator.free(no_payload.payload_json);
    try testing.expectEqualStrings("null", no_payload.payload_json);

    // 白名单外 / 带 id（请求而非通知）→ null
    try testing.expect(parsePluginEvent(testing.allocator, events, "{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{\"event\":\"other\"}}") == null);
    try testing.expect(parsePluginEvent(testing.allocator, events, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"zilt/plugin-event\",\"params\":{\"event\":\"demoEvent\"}}") == null);

    try testing.expect(looksLikeMethodLine(
        "{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{\"event\":\"demoEvent\"}}",
    ));
    try testing.expect(looksLikeMethodLine(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"zilt/plugin-event\",\"params\":{}}",
    ));
    try testing.expect(!looksLikeMethodLine("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}"));
}

fn withArenaManifest(comptime body: fn (std.mem.Allocator) anyerror!void) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try body(arena.allocator());
}

test "v0.8.2: keepManifest deep-copies sandbox and contributes" {
    var retained_arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer retained_arena.deinit();
    var kept: Host.Kept = undefined;
    {
        var source_arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer source_arena.deinit();
        const m = try plugin_manifest.parse(source_arena.allocator(),
            \\{"name":"p","version":"1.0.0","platforms":["linux"],"entry":{"linux":"b"},
            \\ "provides":{"commands":["open","toggle"]},"sandbox":"required",
            \\ "contributes":{
            \\   "menus":[
            \\     {"location":"app","id":"open-main","label":"Open","command":"open","accel":"Ctrl+O"},
            \\     {"location":"tray","id":"toggle","label":"Toggle","command":"toggle"}
            \\   ],
            \\   "settings":{"type":"object","title":"Preferences"}
            \\ }}
        );
        kept = try Host.keepManifest(retained_arena.allocator(), m, "plugins/p");
        try testing.expectEqual(@as(usize, 2), m.contributes.menus.len);
        try testing.expectEqual(@as(usize, 2), kept.manifest.contributes.menus.len);
        try testing.expect(kept.manifest.contributes.menus.ptr != m.contributes.menus.ptr);
        try testing.expect(kept.manifest.contributes.menus[0].id.ptr != m.contributes.menus[0].id.ptr);
        try testing.expect(kept.manifest.contributes.menus[0].label.ptr != m.contributes.menus[0].label.ptr);
        try testing.expect(kept.manifest.contributes.menus[0].command.ptr != m.contributes.menus[0].command.ptr);
        try testing.expect(kept.manifest.contributes.menus[0].accel.?.ptr != m.contributes.menus[0].accel.?.ptr);
        try testing.expect(kept.manifest.contributes.settings_schema.?.ptr != m.contributes.settings_schema.?.ptr);
    }

    try testing.expectEqual(plugin_sandbox.Requirement.required, kept.manifest.sandbox);
    try testing.expectEqualStrings("plugins/p", kept.root);
    try testing.expectEqual(@as(usize, 2), kept.manifest.contributes.menus.len);
    try testing.expectEqual(plugin_manifest.MenuLocation.app, kept.manifest.contributes.menus[0].location);
    try testing.expectEqualStrings("open-main", kept.manifest.contributes.menus[0].id);
    try testing.expectEqualStrings("Open", kept.manifest.contributes.menus[0].label);
    try testing.expectEqualStrings("open", kept.manifest.contributes.menus[0].command);
    try testing.expectEqualStrings("Ctrl+O", kept.manifest.contributes.menus[0].accel.?);
    try testing.expectEqual(plugin_manifest.MenuLocation.tray, kept.manifest.contributes.menus[1].location);
    try testing.expectEqualStrings("toggle", kept.manifest.contributes.menus[1].id);
    try testing.expectEqualStrings("Toggle", kept.manifest.contributes.menus[1].label);
    try testing.expectEqualStrings("toggle", kept.manifest.contributes.menus[1].command);
    try testing.expect(kept.manifest.contributes.menus[1].accel == null);
    const settings = try std.json.parseFromSlice(std.json.Value, retained_arena.allocator(), kept.manifest.contributes.settings_schema.?, .{});
    defer settings.deinit();
    try testing.expectEqualStrings("object", settings.value.object.get("type").?.string);
    try testing.expectEqualStrings("Preferences", settings.value.object.get("title").?.string);
}

test "v0.8.2: disabled instances retain manifests after source arena is poisoned" {
    var retained_arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer retained_arena.deinit();
    var host = Host{ .alloc = retained_arena.allocator(), .opts = .{} };
    defer host.deinit();

    var source_buffer: [64 * 1024]u8 = undefined;
    const inst = blk: {
        var source_fba = std.heap.FixedBufferAllocator.init(&source_buffer);
        var source_arena = std.heap.ArenaAllocator.init(source_fba.allocator());
        defer source_arena.deinit();
        const m = try plugin_manifest.parse(source_arena.allocator(),
            \\{"name":"p","version":"1.0.0","platforms":["linux"],"entry":{"linux":"b"},
            \\ "provides":{"commands":["open","toggle"]},"sandbox":"required",
            \\ "contributes":{
            \\   "menus":[
            \\     {"location":"app","id":"open-main","label":"Open","command":"open","accel":"Ctrl+O"},
            \\     {"location":"tray","id":"toggle","label":"Toggle","command":"toggle"}
            \\   ],
            \\   "settings":{"type":"object","title":"Preferences"}
            \\ }}
        );
        break :blk try host.newDisabledInstance(m, "plugins/p", "no entry for platform");
    };
    @memset(&source_buffer, 0xaa);

    try testing.expectEqualStrings("p", inst.manifest.name);
    try testing.expectEqual(plugin_sandbox.Requirement.required, inst.manifest.sandbox);
    try testing.expectEqual(@as(usize, 2), inst.manifest.contributes.menus.len);
    try testing.expectEqual(plugin_manifest.MenuLocation.app, inst.manifest.contributes.menus[0].location);
    try testing.expectEqualStrings("open-main", inst.manifest.contributes.menus[0].id);
    try testing.expectEqualStrings("Open", inst.manifest.contributes.menus[0].label);
    try testing.expectEqualStrings("open", inst.manifest.contributes.menus[0].command);
    try testing.expectEqualStrings("Ctrl+O", inst.manifest.contributes.menus[0].accel.?);
    try testing.expectEqual(plugin_manifest.MenuLocation.tray, inst.manifest.contributes.menus[1].location);
    try testing.expectEqualStrings("toggle", inst.manifest.contributes.menus[1].id);
    try testing.expectEqualStrings("Toggle", inst.manifest.contributes.menus[1].label);
    try testing.expectEqualStrings("toggle", inst.manifest.contributes.menus[1].command);
    try testing.expect(inst.manifest.contributes.menus[1].accel == null);
    const settings = try std.json.parseFromSlice(std.json.Value, testing.allocator, inst.manifest.contributes.settings_schema.?, .{});
    defer settings.deinit();
    try testing.expectEqualStrings("object", settings.value.object.get("type").?.string);
    try testing.expectEqualStrings("Preferences", settings.value.object.get("title").?.string);
    try testing.expectEqualStrings("no entry for platform", inst.disabled_reason.?);
    try testing.expectEqual(RunState.disabled, inst.state);
}

// ---------------------------------------------------------------------------
// v0.8.2：插件设置（Host API + zilt/settings 反向 RPC）
// ---------------------------------------------------------------------------

const settings_test_schema =
    \\{"type":"object","properties":{
    \\  "theme":{"type":"string","default":"light"},
    \\  "count":{"type":"integer","default":2},
    \\  "enabled":{"type":"boolean","default":true},
    \\  "tags":{"type":"array","items":{"type":"string"}}
    \\}}
;

fn addSettingsTestInstance(host: *Host, name: []const u8, schema: ?[]const u8, disabled: bool) !*Instance {
    return try host.newInstance(.{
        .name = name,
        .version = "1.0.0",
        .platforms = &.{ .windows, .linux, .macos },
        .entry = .{ .windows = "plugin.mjs", .linux = "plugin.mjs", .macos = "plugin.mjs" },
        .commands = &.{},
        .events = &.{},
        .subscribes = &.{},
        .fs_scopes = &.{},
        .http_scopes = &.{},
        .contributes = .{ .settings_schema = schema },
    }, ".", disabled);
}

fn settingsTestRoot(tmp: *std.testing.TmpDir, buf: []u8) ![]const u8 {
    return std.fmt.bufPrint(buf, ".zig-cache/tmp/{s}", .{tmp.sub_path});
}

fn settingsProxyLine(buf: []u8, id: u32, params_json: []const u8) ![]u8 {
    return std.fmt.bufPrint(
        buf,
        "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"zilt/settings\",\"params\":{s}}}",
        .{ id, params_json },
    );
}

test "v0.8.2: Host settingsJson returns schema defaults and empty fallback without writes" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [256]u8 = undefined;
    const root = try settingsTestRoot(&tmp, &root_buf);

    var host = Host{ .alloc = testing.allocator, .opts = .{ .app_data_root = root } };
    defer host.deinit();
    _ = try addSettingsTestInstance(&host, "demo", settings_test_schema, false);

    const json = try host.settingsJson(testing.allocator, "demo");
    defer testing.allocator.free(json);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const body = parsed.value.object;
    try testing.expect(body.get("schema").? == .object);
    const values = body.get("values").?.object;
    try testing.expectEqualStrings("light", values.get("theme").?.string);
    try testing.expectEqual(@as(i64, 2), values.get("count").?.integer);
    try testing.expect(values.get("enabled").?.bool);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "plugins/demo/settings.json", .{}));

    _ = try addSettingsTestInstance(&host, "empty", null, false);
    const empty_json = try host.settingsJson(testing.allocator, "empty");
    defer testing.allocator.free(empty_json);
    var empty_parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, empty_json, .{});
    defer empty_parsed.deinit();
    const empty_body = empty_parsed.value.object;
    try testing.expectEqualStrings("object", empty_body.get("schema").?.object.get("type").?.string);
    try testing.expectEqual(@as(usize, 0), empty_body.get("schema").?.object.get("properties").?.object.count());
    try testing.expectEqual(@as(usize, 0), empty_body.get("values").?.object.count());
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "plugins", .{}));
}

test "v0.8.2: Host setSettingJson persists and a fresh Host reads typed values" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var root_buf: [256]u8 = undefined;
    const root = try settingsTestRoot(&tmp, &root_buf);

    var writer = Host{ .alloc = testing.allocator, .opts = .{ .app_data_root = root } };
    defer writer.deinit();
    _ = try addSettingsTestInstance(&writer, "demo", settings_test_schema, false);
    const changed = try writer.setSettingJson(testing.allocator, "demo", "theme", "\"dark\"");
    defer testing.allocator.free(changed);
    try testing.expectEqualStrings("\"dark\"", changed);
    try tmp.dir.access(testing.io, "plugins/demo/settings.json", .{});

    var fresh = Host{ .alloc = testing.allocator, .opts = .{ .app_data_root = root } };
    defer fresh.deinit();
    _ = try addSettingsTestInstance(&fresh, "demo", settings_test_schema, false);
    const json = try fresh.settingsJson(testing.allocator, "demo");
    defer testing.allocator.free(json);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    const values = parsed.value.object.get("values").?.object;
    try testing.expectEqualStrings("dark", values.get("theme").?.string);
    try testing.expectEqual(@as(i64, 2), values.get("count").?.integer);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "plugins/demo/settings.json.tmp", .{}));
}

test "v0.8.2: Host settings APIs reject missing and disabled plugins" {
    const a = testing.allocator;
    var host = Host{ .alloc = a, .opts = .{} };
    defer host.deinit();
    try testing.expectError(error.PluginNotFound, host.settingsJson(a, "missing"));
    try testing.expectError(error.PluginNotFound, host.setSettingJson(a, "missing", "x", "1"));

    _ = try addSettingsTestInstance(&host, "disabled", settings_test_schema, true);
    try testing.expectError(error.PluginDisabled, host.settingsJson(a, "disabled"));
    try testing.expectError(error.PluginDisabled, host.setSettingJson(a, "disabled", "count", "1"));

    const runtime_disabled = try addSettingsTestInstance(&host, "runtime-disabled", settings_test_schema, false);
    runtime_disabled.state = .disabled;
    try testing.expect(runtime_disabled.disabled_reason == null);
    try testing.expectError(error.PluginDisabled, host.settingsJson(a, "runtime-disabled"));
    try testing.expectError(error.PluginDisabled, host.setSettingJson(a, "runtime-disabled", "count", "1"));
}

test "v0.8.2: loadOne rejects invalid settings schema before retaining the plugin" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [256]u8 = undefined;
    const root = try settingsTestRoot(&tmp, &root_buf);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "zilt-plugin.json", .data =
        \\{"name":"bad-settings","version":"1.0.0","platforms":["windows","linux","macos"],
        \\ "entry":{"windows":"plugin.mjs","linux":"plugin.mjs","macos":"plugin.mjs"},
        \\ "contributes":{"settings":{"type":"object","properties":{"x":{"type":"integer","default":"bad"}}}}}
    });
    var host = Host{ .alloc = testing.allocator, .opts = .{} };
    defer host.deinit();
    try testing.expectError(error.InvalidSettingsSchema, host.loadOne(root));
    try testing.expectEqual(@as(usize, 0), host.instances.items.len);
}

test "v0.8.2: settings errors map to stable reverse RPC messages" {
    const cases = [_]struct { err: plugin_settings.Error, want: []const u8 }{
        .{ .err = error.UnknownSettingKey, .want = "UnknownSettingKey" },
        .{ .err = error.MissingRequiredSetting, .want = "MissingRequiredSetting" },
        .{ .err = error.SettingNotFound, .want = "SettingNotFound" },
        .{ .err = error.InvalidSettingValue, .want = "InvalidSettingValue" },
        .{ .err = error.SettingsTooLarge, .want = "SettingsTooLarge" },
        .{ .err = error.InvalidSettingsFile, .want = "InvalidSettingsFile" },
        .{ .err = error.SettingsIo, .want = "SettingsIo" },
        .{ .err = error.InvalidSettingsSchema, .want = "InvalidSettingsSchema" },
        .{ .err = error.UnknownSettingType, .want = "InvalidSettingsSchema" },
        .{ .err = error.InvalidSettingDefault, .want = "InvalidSettingsSchema" },
        .{ .err = error.InvalidPluginName, .want = "BadRequest" },
        .{ .err = error.OutOfMemory, .want = "OutOfMemory" },
    };
    for (cases) |case| try testing.expectEqualStrings(case.want, settingsErrorName(case.err));
}

test "v0.8.2: parseProxyFrame recognizes zilt/settings" {
    const frame = parseProxyFrame("{\"jsonrpc\":\"2.0\",\"id\":101,\"method\":\"zilt/settings\",\"params\":{}}").?;
    try testing.expectEqual(@as(u32, 101), frame.id);
    try testing.expectEqual(ProxyFrame.Kind.settings, frame.kind);
}

test "v0.8.2: zilt/settings get set all preserve typed JSON values" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [256]u8 = undefined;
    const root = try settingsTestRoot(&tmp, &root_buf);
    var buf: [512]u8 = undefined;

    const get_line = try settingsProxyLine(&buf, 1, "{\"action\":\"get\",\"key\":\"theme\"}");
    const get_resp = buildProxyResponseCtx(testing.allocator, .{
        .plugin_name = "demo",
        .settings_schema = settings_test_schema,
        .opts = .{ .app_data_root = root },
    }, get_line).?;
    defer testing.allocator.free(get_resp);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"value\":\"light\"}}", get_resp);

    const set_line = try settingsProxyLine(&buf, 2, "{\"action\":\"set\",\"key\":\"count\",\"value\":7}");
    const set_resp = buildProxyResponseCtx(testing.allocator, .{
        .plugin_name = "demo",
        .settings_schema = settings_test_schema,
        .opts = .{ .app_data_root = root },
    }, set_line).?;
    defer testing.allocator.free(set_resp);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"value\":7}}", set_resp);

    const array_line = try settingsProxyLine(&buf, 3, "{\"action\":\"set\",\"key\":\"tags\",\"value\":[\"a\",\"b\"]}");
    const array_resp = buildProxyResponseCtx(testing.allocator, .{
        .plugin_name = "demo",
        .settings_schema = settings_test_schema,
        .opts = .{ .app_data_root = root },
    }, array_line).?;
    defer testing.allocator.free(array_resp);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"value\":[\"a\",\"b\"]}}", array_resp);

    const all_line = try settingsProxyLine(&buf, 4, "{\"action\":\"all\"}");
    const all_resp = buildProxyResponseCtx(testing.allocator, .{
        .plugin_name = "demo",
        .settings_schema = settings_test_schema,
        .opts = .{ .app_data_root = root },
    }, all_line).?;
    defer testing.allocator.free(all_resp);
    // 反向 RPC 是单行分帧：all 结果不得包含换行（曾因 pretty 输出导致插件侧悬挂）
    try testing.expect(std.mem.indexOfScalar(u8, all_resp, '\n') == null);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, all_resp, .{});
    defer parsed.deinit();
    const values = parsed.value.object.get("result").?.object.get("values").?.object;
    try testing.expectEqualStrings("light", values.get("theme").?.string);
    try testing.expectEqual(@as(i64, 7), values.get("count").?.integer);
    try testing.expect(values.get("enabled").?.bool);
    try testing.expectEqual(@as(usize, 2), values.get("tags").?.array.items.len);
}

test "v0.8.2: zilt/settings maps malformed requests and settings failures" {
    const a = testing.allocator;
    var buf: [512]u8 = undefined;
    const cases = [_]struct { params: []const u8, schema: []const u8, want: []const u8 }{
        .{ .params = "{\"action\":\"nope\"}", .schema = settings_test_schema, .want = "BadRequest" },
        .{ .params = "{\"action\":\"get\",\"key\":\"unknown\"}", .schema = settings_test_schema, .want = "UnknownSettingKey" },
        .{ .params = "{\"action\":\"set\",\"key\":\"count\",\"value\":\"bad\"}", .schema = settings_test_schema, .want = "InvalidSettingValue" },
        .{ .params = "{\"action\":\"get\",\"key\":\"token\"}", .schema = "{\"type\":\"object\",\"properties\":{\"token\":{\"type\":\"string\"}},\"required\":[\"token\"]}", .want = "MissingRequiredSetting" },
        .{ .params = "{\"action\":\"get\",\"key\":\"x\"}", .schema = "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"date\"}}}", .want = "InvalidSettingsSchema" },
    };
    for (cases) |case| {
        const line = try settingsProxyLine(&buf, 11, case.params);
        const resp = buildProxyResponseCtx(a, .{
            .plugin_name = "demo",
            .settings_schema = case.schema,
        }, line).?;
        defer a.free(resp);
        try testing.expect(std.mem.indexOf(u8, resp, case.want) != null);
    }

    const large_line = try settingsProxyLine(&buf, 12, "{\"action\":\"set\",\"key\":\"tags\",\"value\":[\"12345\"]}");
    const large_resp = buildProxyResponseCtx(a, .{
        .plugin_name = "demo",
        .settings_schema = "{\"type\":\"object\",\"properties\":{\"tags\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}}}}",
        .opts = .{ .settings_limits = .{ .max_value_bytes = 4 } },
    }, large_line).?;
    defer a.free(large_resp);
    try testing.expect(std.mem.indexOf(u8, large_resp, "SettingsTooLarge") != null);
}

test "v0.8.2: zilt/settings without schema ignores stale files and returns empty all and unknown get/set" {
    const a = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [256]u8 = undefined;
    const root = try settingsTestRoot(&tmp, &root_buf);
    try tmp.dir.createDirPath(testing.io, "plugins/demo");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "plugins/demo/settings.json", .data = "not-json" });
    var buf: [256]u8 = undefined;
    const all_line = try settingsProxyLine(&buf, 21, "{\"action\":\"all\"}");
    const all_resp = buildProxyResponseCtx(a, .{
        .plugin_name = "demo",
        .opts = .{ .app_data_root = root },
    }, all_line).?;
    defer a.free(all_resp);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":21,\"result\":{\"values\":{}}}", all_resp);

    const get_line = try settingsProxyLine(&buf, 22, "{\"action\":\"get\",\"key\":\"x\"}");
    const get_resp = buildProxyResponseCtx(a, .{
        .plugin_name = "demo",
        .opts = .{ .app_data_root = root },
    }, get_line).?;
    defer a.free(get_resp);
    try testing.expect(std.mem.indexOf(u8, get_resp, "UnknownSettingKey") != null);

    const set_line = try settingsProxyLine(&buf, 23, "{\"action\":\"set\",\"key\":\"x\",\"value\":1}");
    const set_resp = buildProxyResponseCtx(a, .{
        .plugin_name = "demo",
        .opts = .{ .app_data_root = root },
    }, set_line).?;
    defer a.free(set_resp);
    try testing.expect(std.mem.indexOf(u8, set_resp, "UnknownSettingKey") != null);
}

// ---------------------------------------------------------------------------
// v0.7.6-a：fs 代理纯逻辑（平台文件 IO 由 backend 冒烟覆盖）
// ---------------------------------------------------------------------------

const FakeFs = struct {
    var last_path: [256]u8 = undefined;
    var last_path_len: usize = 0;
    var last_data: [256]u8 = undefined;
    var last_data_len: usize = 0;
    var read_result: enum { ok, not_found, too_large } = .ok;
    /// v0.7.8：范围/追加参数记录（流式读按 chunk 反复调用）
    var last_offset: u64 = 0;
    var last_len: ?usize = null;
    var last_append: bool = false;
    var file_size: u64 = 5;

    fn reset() void {
        last_path_len = 0;
        last_data_len = 0;
        read_result = .ok;
        last_offset = 0;
        last_len = null;
        last_append = false;
        file_size = 5;
    }

    fn exec(_: ?*anyopaque, _: std.mem.Allocator, req: *const FsRequest) FsOut {
        last_offset = req.offset;
        last_len = req.len;
        last_append = req.append;
        last_path_len = @min(req.path.len, last_path.len);
        @memcpy(last_path[0..last_path_len], req.path[0..last_path_len]);
        last_data_len = @min(req.data.len, last_data.len);
        @memcpy(last_data[0..last_data_len], req.data[0..last_data_len]);
        switch (req.op) {
            .write => return .{ .written = req.data.len },
            .read => return switch (read_result) {
                // v0.7.8：范围读按请求长度返回（模拟真实文件不同偏移的内容）；
                // 未指定 len（整读）维持旧的 "hello" 固定返回
                .ok => blk: {
                    if (req.len == null) break :blk .{ .data = "hello" };
                    const n: usize = req.len.?;
                    const buf = std.heap.page_allocator.alloc(u8, @min(n, 4)) catch
                        break :blk .{ .failure = .io_failed };
                    @memset(buf, 'a');
                    break :blk .{ .data = buf };
                },
                .not_found => .{ .failure = .not_found },
                .too_large => .{ .failure = .too_large },
            },
            .list => return .{ .entries = &.{
                .{ .name = "a.txt", .dir = false, .size = 3 },
                .{ .name = "sub", .dir = true, .size = 0 },
            } },
            .stat => return .{ .stat = .{ .dir = false, .size = file_size } },
        }
    }
};

const FakeHttp = struct {
    var last_url: [256]u8 = undefined;
    var last_url_len: usize = 0;
    var last_method: HttpMethod = .GET;
    var last_timeout: u32 = 0;
    var fail_with: enum { none, blocked, timeout } = .none;

    fn reset() void {
        last_url_len = 0;
        last_method = .GET;
        last_timeout = 0;
        fail_with = .none;
    }

    fn exec(_: ?*anyopaque, _: std.mem.Allocator, req: *const HttpRequest) HttpResponse {
        last_url_len = @min(req.url.len, last_url.len);
        @memcpy(last_url[0..last_url_len], req.url[0..last_url_len]);
        last_method = req.method;
        last_timeout = req.timeout_ms;
        return switch (fail_with) {
            .none => .{ .ok = .{ .status = 200, .body = "hello" } },
            .blocked => .{ .failure = .blocked },
            .timeout => .{ .failure = .timeout },
        };
    }
};

fn proxyLine(buf: []u8, id: u32, params_json: []const u8) ![]u8 {
    return std.fmt.bufPrint(
        buf,
        "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"zilt/fs\",\"params\":{s}}}",
        .{ id, params_json },
    );
}

test "v0.7.6-a: zilt/fs read 授权通过 + 响应形状" {
    FakeFs.reset();
    var buf: [512]u8 = undefined;
    const line = try proxyLine(&buf, 7, "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"logs/x.txt\"}");
    const resp = buildProxyResponse(testing.allocator, &.{"appData/**"}, &.{}, .{ .exec_fs_fn = FakeFs.exec }, line);
    defer testing.allocator.free(resp.?);
    try testing.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"data_b64\":\"aGVsbG8=\",\"len\":5}}",
        resp.?,
    );
    try testing.expectEqualStrings("logs/x.txt", FakeFs.last_path[0..FakeFs.last_path_len]);
}

test "v0.7.6-a: zilt/fs 拒绝集（scope/逃逸/ACL/op/未配置）" {
    FakeFs.reset();
    const scopes = &.{"appData/**"};
    const cases = [_]struct { params: []const u8, want: []const u8 }{
        .{ .params = "{\"op\":\"read\",\"scope\":\"documents\",\"path\":\"x.txt\"}", .want = "ScopeDenied" },
        .{ .params = "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"../x.txt\"}", .want = "PathEscape" },
        .{ .params = "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"/etc/passwd\"}", .want = "PathEscape" },
        .{ .params = "{\"op\":\"nuke\",\"scope\":\"appData\",\"path\":\"x.txt\"}", .want = "UnknownOp" },
        .{ .params = "{\"op\":\"read\",\"scope\":\"nope\",\"path\":\"x.txt\"}", .want = "UnknownScope" },
        .{ .params = "{\"op\":\"read\",\"scope\":\"appData\"}", .want = "BadRequest" },
    };
    for (cases) |c| {
        var buf: [512]u8 = undefined;
        const line = try proxyLine(&buf, 9, c.params);
        const resp = buildProxyResponse(testing.allocator, scopes, &.{}, .{ .exec_fs_fn = FakeFs.exec }, line).?;
        defer testing.allocator.free(resp);
        try testing.expect(std.mem.indexOf(u8, resp, c.want) != null);
    }
    // 未注入平台回调 → ScopeUnavailable
    var buf: [512]u8 = undefined;
    const line = try proxyLine(&buf, 9, "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"x.txt\"}");
    const resp = buildProxyResponse(testing.allocator, scopes, &.{}, .{}, line).?;
    defer testing.allocator.free(resp);
    try testing.expect(std.mem.indexOf(u8, resp, "ScopeUnavailable") != null);
}

test "v0.7.6-a: zilt/fs write base64 解码 + 上限" {
    FakeFs.reset();
    const scopes = &.{"appData/**"};
    var buf: [512]u8 = undefined;

    const line = try proxyLine(&buf, 11, "{\"op\":\"write\",\"scope\":\"appData\",\"path\":\"a/b.txt\",\"data_b64\":\"YWJj\"}");
    const resp = buildProxyResponse(testing.allocator, scopes, &.{}, .{ .exec_fs_fn = FakeFs.exec }, line).?;
    defer testing.allocator.free(resp);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":11,\"result\":{\"written\":3}}", resp);
    try testing.expectEqualStrings("abc", FakeFs.last_data[0..FakeFs.last_data_len]);
    try testing.expectEqualStrings("a/b.txt", FakeFs.last_path[0..FakeFs.last_path_len]);

    // 上限可调：3 字节限制 + 「abcd」（4 字节）→ TooLarge
    const line2 = try proxyLine(&buf, 12, "{\"op\":\"write\",\"scope\":\"appData\",\"path\":\"a/b.txt\",\"data_b64\":\"YWJjZA==\"}");
    const resp2 = buildProxyResponse(testing.allocator, scopes, &.{}, .{
        .exec_fs_fn = FakeFs.exec,
        .fs_limits = .{ .max_write = 3 },
    }, line2).?;
    defer testing.allocator.free(resp2);
    try testing.expect(std.mem.indexOf(u8, resp2, "TooLarge") != null);

    // 坏 base64 → BadRequest
    const line3 = try proxyLine(&buf, 13, "{\"op\":\"write\",\"scope\":\"appData\",\"path\":\"a/b.txt\",\"data_b64\":\"!!!\"}");
    const resp3 = buildProxyResponse(testing.allocator, scopes, &.{}, .{ .exec_fs_fn = FakeFs.exec }, line3).?;
    defer testing.allocator.free(resp3);
    try testing.expect(std.mem.indexOf(u8, resp3, "BadRequest") != null);
}

test "v0.7.6-a: zilt/fs list/stat 形状与平台失败映射" {
    FakeFs.reset();
    const scopes = &.{"appData/**"};
    var buf: [512]u8 = undefined;

    const list_line = try proxyLine(&buf, 21, "{\"op\":\"list\",\"scope\":\"appData\",\"path\":\"dir\"}");
    const list_resp = buildProxyResponse(testing.allocator, scopes, &.{}, .{ .exec_fs_fn = FakeFs.exec }, list_line).?;
    defer testing.allocator.free(list_resp);
    try testing.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":21,\"result\":{\"entries\":[{\"name\":\"a.txt\",\"kind\":\"file\",\"size\":3},{\"name\":\"sub\",\"kind\":\"dir\",\"size\":0}]}}",
        list_resp,
    );

    const stat_line = try proxyLine(&buf, 22, "{\"op\":\"stat\",\"scope\":\"appData\",\"path\":\"a.txt\"}");
    const stat_resp = buildProxyResponse(testing.allocator, scopes, &.{}, .{ .exec_fs_fn = FakeFs.exec }, stat_line).?;
    defer testing.allocator.free(stat_resp);
    try testing.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":22,\"result\":{\"kind\":\"file\",\"size\":5}}",
        stat_resp,
    );

    FakeFs.read_result = .not_found;
    const nf_line = try proxyLine(&buf, 23, "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"gone.txt\"}");
    const nf_resp = buildProxyResponse(testing.allocator, scopes, &.{}, .{ .exec_fs_fn = FakeFs.exec }, nf_line).?;
    defer testing.allocator.free(nf_resp);
    try testing.expect(std.mem.indexOf(u8, nf_resp, "NotFound") != null);

    FakeFs.read_result = .too_large;
    const big_line = try proxyLine(&buf, 24, "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"big.bin\"}");
    const big_resp = buildProxyResponse(testing.allocator, scopes, &.{}, .{ .exec_fs_fn = FakeFs.exec }, big_line).?;
    defer testing.allocator.free(big_resp);
    try testing.expect(std.mem.indexOf(u8, big_resp, "TooLarge") != null);

    // 非 zilt/fs|http 的 zilt/* → MethodNotFound（插件侧不悬挂）
    const other = "{\"jsonrpc\":\"2.0\",\"id\":25,\"method\":\"zilt/nope\",\"params\":{}}";
    const other_resp = buildProxyResponse(testing.allocator, scopes, &.{}, .{ .exec_fs_fn = FakeFs.exec }, other).?;
    defer testing.allocator.free(other_resp);
    try testing.expect(std.mem.indexOf(u8, other_resp, "MethodNotFound") != null);

    // 通知（无 id）/ 响应行 → 不当作请求
    try testing.expect(buildProxyResponse(
        testing.allocator,
        scopes,
        &.{},
        .{ .exec_fs_fn = FakeFs.exec },
        "{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{}}",
    ) == null);
}

test "v0.7.6-b: zilt/http 授权 + 响应形状 + 超时/体上限" {
    FakeHttp.reset();
    const scopes = &.{"http://127.0.0.1:8788/**"};
    const line = "{\"jsonrpc\":\"2.0\",\"id\":31,\"method\":\"zilt/http\",\"params\":{\"method\":\"GET\",\"url\":\"http://127.0.0.1:8788/hello\",\"timeout_ms\":999999}}";
    const resp = buildProxyResponse(testing.allocator, &.{}, scopes, .{ .exec_http_fn = FakeHttp.exec }, line).?;
    defer testing.allocator.free(resp);
    try testing.expectEqualStrings(
        "{\"jsonrpc\":\"2.0\",\"id\":31,\"result\":{\"status\":200,\"body_b64\":\"aGVsbG8=\",\"len\":5}}",
        resp,
    );
    // 超时超过 15s → 钳到上限；URL/方法回传给平台回调
    try testing.expectEqual(HTTP_MAX_TIMEOUT_MS, FakeHttp.last_timeout);
    try testing.expectEqual(HttpMethod.GET, FakeHttp.last_method);
    try testing.expectEqualStrings("http://127.0.0.1:8788/hello", FakeHttp.last_url[0..FakeHttp.last_url_len]);

    const cases = [_]struct { params: []const u8, want: []const u8, max_body: usize = HTTP_MAX_BODY }{
        .{ .params = "{\"method\":\"GET\",\"url\":\"http://127.0.0.1:8787/hello\"}", .want = "Blocked" },
        .{ .params = "{\"method\":\"GET\",\"url\":\"https://example.com/x\"}", .want = "Blocked" },
        .{ .params = "{\"method\":\"GET\",\"url\":\"ws://127.0.0.1:8788/hello\"}", .want = "Unsupported" },
        .{ .params = "{\"method\":\"BREW\",\"url\":\"http://127.0.0.1:8788/hello\"}", .want = "BadRequest" },
        .{ .params = "{\"method\":\"GET\",\"url\":\"http://127.0.0.1:8788/hello\",\"headers\":{\"X-Bad\":\"a\\r\\nInjected: 1\"}}", .want = "BadRequest" },
        .{ .params = "{\"method\":\"POST\",\"url\":\"http://127.0.0.1:8788/echo\",\"body_b64\":\"YWJjZA==\"}", .want = "TooLarge", .max_body = 3 },
        .{ .params = "{\"method\":\"GET\",\"url\":\"http://127.0.0.1:8788/hello\",\"timeout_ms\":0}", .want = "BadRequest" },
    };
    for (cases) |c| {
        var buf: [512]u8 = undefined;
        const l = try std.fmt.bufPrint(
            &buf,
            "{{\"jsonrpc\":\"2.0\",\"id\":32,\"method\":\"zilt/http\",\"params\":{s}}}",
            .{c.params},
        );
        const r = buildProxyResponse(testing.allocator, &.{}, scopes, .{
            .exec_http_fn = FakeHttp.exec,
            .http_max_body = c.max_body,
        }, l).?;
        defer testing.allocator.free(r);
        try testing.expect(std.mem.indexOf(u8, r, c.want) != null);
    }

    // 未注入平台回调 → Unavailable
    const ok_line = "{\"jsonrpc\":\"2.0\",\"id\":33,\"method\":\"zilt/http\",\"params\":{\"method\":\"GET\",\"url\":\"http://127.0.0.1:8788/hello\"}}";
    const none = buildProxyResponse(testing.allocator, &.{}, scopes, .{}, ok_line).?;
    defer testing.allocator.free(none);
    try testing.expect(std.mem.indexOf(u8, none, "Unavailable") != null);

    // 平台失败映射
    FakeHttp.fail_with = .timeout;
    const timeout_line = "{\"jsonrpc\":\"2.0\",\"id\":34,\"method\":\"zilt/http\",\"params\":{\"method\":\"GET\",\"url\":\"http://127.0.0.1:8788/slow\"}}";
    const timed = buildProxyResponse(testing.allocator, &.{}, scopes, .{ .exec_http_fn = FakeHttp.exec }, timeout_line).?;
    defer testing.allocator.free(timed);
    try testing.expect(std.mem.indexOf(u8, timed, "Timeout") != null);
}

test "v0.7.6-a: readLineAlloc 跨缓冲累积 + 方法行识别" {
    var src: std.Io.Reader = .fixed("0123456789abcdefghij\nsecond line\n");
    var lbuf: [8]u8 = undefined;
    var limited: std.Io.Reader.Limited = .init(&src, .unlimited, &lbuf);

    const first = (try readLineAlloc(&limited.interface, testing.allocator, 64)).?;
    defer testing.allocator.free(first);
    try testing.expectEqualStrings("0123456789abcdefghij", first);

    const second = (try readLineAlloc(&limited.interface, testing.allocator, 64)).?;
    defer testing.allocator.free(second);
    try testing.expectEqualStrings("second line", second);

    try testing.expect((try readLineAlloc(&limited.interface, testing.allocator, 64)) == null);

    // 超上限 → StreamTooLong（不会死循环）
    var src2: std.Io.Reader = .fixed("012345678901234567890123456789\n");
    var lbuf2: [8]u8 = undefined;
    var limited2: std.Io.Reader.Limited = .init(&src2, .unlimited, &lbuf2);
    try testing.expectError(error.StreamTooLong, readLineAlloc(&limited2.interface, testing.allocator, 10));

    try testing.expect(looksLikeMethodLine("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"zilt/fs\",\"params\":{}}"));
    try testing.expect(looksLikeMethodLine("{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{}}"));
    try testing.expect(!looksLikeMethodLine("{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":{}}"));
    try testing.expect(!looksLikeMethodLine("{\"result\":{\"text\":\"has \\\"method\\\" quoted\"}}"));
}

// ---------------------------------------------------------------------------
// v0.7.7：监督/状态（纯逻辑——spawn 路径由 CLI E2E + 冒烟覆盖）
// ---------------------------------------------------------------------------

test "v0.7.7: shouldRestart 窗口内预算" {
    const a = testing.allocator;
    var host = Host{ .alloc = a, .opts = .{ .restart_max = 3, .restart_window_ms = 5 * 60 * 1000 } };
    var inst = Instance{
        .host = &host,
        .manifest = .{ .name = "p", .version = "1.0.0", .platforms = &.{.linux}, .entry = .{ .linux = "b" }, .commands = &.{}, .events = &.{}, .subscribes = &.{}, .fs_scopes = &.{}, .http_scopes = &.{} },
        .root = ".",
    };

    // 无历史 → 允许
    try testing.expect(host.shouldRestart(&inst));

    // 达上限 + 窗口内 3 次 → 拒绝
    inst.restarts = 3;
    const now = nowMs();
    inst.restart_ms = .{ now, now, now, 0, 0, 0, 0, 0 };
    try testing.expect(!host.shouldRestart(&inst));

    // 达上限但全在窗口外 → 允许（历史不阻塞）
    inst.restart_ms = .{ now - 10 * 60 * 1000, now - 20 * 60 * 1000, now - 30 * 60 * 1000, 0, 0, 0, 0, 0 };
    try testing.expect(host.shouldRestart(&inst));

    // restart_max = 0 → 永不重启
    host.opts.restart_max = 0;
    inst.restarts = 0;
    try testing.expect(!host.shouldRestart(&inst));
}

test "v0.7.7: statusJson 字段稳定（name/state/pid/restarts/lastError/sandboxMode/inflight）" {
    const a = testing.allocator;
    var host = Host{ .alloc = a, .opts = .{} };
    const empty = try host.statusJson(a);
    defer a.free(empty);
    try testing.expectEqualStrings("[]", empty);

    try host.instances.append(a, .{
        .host = &host,
        .manifest = .{ .name = "demo", .version = "1.0.0", .platforms = &.{.linux}, .entry = .{ .linux = "b" }, .commands = &.{}, .events = &.{}, .subscribes = &.{}, .fs_scopes = &.{}, .http_scopes = &.{} },
        .root = ".",
        .state = .running,
        .pid = 4242,
        .restarts = 2,
        .last_error = "exited code=1",
    });
    defer host.instances.deinit(a);

    const json = try host.statusJson(a);
    defer a.free(json);
    const check = [_][]const u8{
        "\"name\":\"demo\"", "\"state\":\"running\"",           "\"pid\":4242",
        "\"restarts\":2",    "\"lastError\":\"exited code=1\"", "\"sandboxMode\":\"cooperative\"",
        "\"inflight\":0",
    };
    for (check) |needle| try testing.expect(std.mem.indexOf(u8, json, needle) != null);
}

test "v0.7.7: writeState 落盘原子替换 + ISO 时间戳" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const a = testing.allocator;
    // 路径需要绝对/相对 cwd 形态——用 .zig-cache/tmp 下的固定相对路径
    var path_buf: [512]u8 = undefined;
    const rel = try std.fmt.bufPrint(&path_buf, ".zig-cache/tmp/{s}/state.json", .{tmp.sub_path});

    var host = Host{ .alloc = a, .opts = .{}, .state_path = rel };
    try host.instances.append(a, .{
        .host = &host,
        .manifest = .{ .name = "p", .version = "1.0.0", .platforms = &.{.linux}, .entry = .{ .linux = "b" }, .commands = &.{}, .events = &.{}, .subscribes = &.{}, .fs_scopes = &.{}, .http_scopes = &.{} },
        .root = ".",
        .state = .disabled,
    });
    defer host.instances.deinit(a);
    host.writeState();

    var dir = try Io.Dir.cwd().openDir(testing.io, std.fs.path.dirname(rel).?, .{});
    defer dir.close(testing.io);
    const text = try dir.readFileAlloc(testing.io, "state.json", a, .limited(1 << 20));
    defer a.free(text);
    try testing.expect(std.mem.indexOf(u8, text, "\"updated_at\":\"20") != null);
    try testing.expect(std.mem.indexOf(u8, text, "\"state\":\"disabled\"") != null);
    // 无 .tmp 残留
    try testing.expectError(error.FileNotFound, dir.access(testing.io, "state.json.tmp", .{}));
}

// ---------------------------------------------------------------------------
// v0.7.8-a：范围读写 / 流式分块 / 取消（纯逻辑）
// ---------------------------------------------------------------------------

const ChunkSink = struct {
    var count: u32 = 0;
    var bytes: usize = 0;
    var last_kind: [8]u8 = undefined;
    var last_kind_len: usize = 0;

    fn reset() void {
        count = 0;
        bytes = 0;
        last_kind_len = 0;
    }

    fn onChunk(_: ?*anyopaque, _: u32, kind: []const u8, _: u32, data_b64: []const u8) void {
        count += 1;
        bytes += data_b64.len;
        last_kind_len = @min(kind.len, last_kind.len);
        @memcpy(last_kind[0..last_kind_len], kind[0..last_kind_len]);
    }
};

test "v0.7.8-a: zilt/fs offset/len/append 透传到平台执行" {
    FakeFs.reset();
    var buf: [512]u8 = undefined;
    const line = try proxyLine(&buf, 41, "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"big.bin\",\"offset\":1024,\"len\":256}");
    const resp = buildProxyResponseCtx(testing.allocator, .{
        .fs_scopes = &.{"appData/**"},
        .opts = .{ .exec_fs_fn = FakeFs.exec },
    }, line).?;
    defer testing.allocator.free(resp);
    try testing.expectEqual(@as(u64, 1024), FakeFs.last_offset);
    try testing.expectEqual(@as(?usize, 256), FakeFs.last_len);
    try testing.expect(!FakeFs.last_append);

    const wline = try proxyLine(&buf, 42, "{\"op\":\"write\",\"scope\":\"appData\",\"path\":\"log.txt\",\"data_b64\":\"YWI=\",\"append\":true}");
    const wresp = buildProxyResponseCtx(testing.allocator, .{
        .fs_scopes = &.{"appData/**"},
        .opts = .{ .exec_fs_fn = FakeFs.exec },
    }, wline).?;
    defer testing.allocator.free(wresp);
    try testing.expect(FakeFs.last_append);
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":42,\"result\":{\"written\":2}}", wresp);
}

test "v0.7.8-a: 流式读分块 + 最终结果只回 len/chunks" {
    FakeFs.reset();
    ChunkSink.reset();
    // 文件 10 KiB，chunk 上限 4 KiB → 平台每次最多返回 4 字节（FakeFs 上限），
    // 因此循环次数 = 平台返回非空为止；断言要点是「回调被调用 + 无 body 大字段」
    FakeFs.file_size = 10;
    var buf: [512]u8 = undefined;
    const line = try proxyLine(&buf, 51, "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"big.bin\",\"stream\":true}");
    const resp = buildProxyResponseCtx(testing.allocator, .{
        .fs_scopes = &.{"appData/**"},
        .opts = .{ .exec_fs_fn = FakeFs.exec, .proxy_chunk_bytes = 4096 },
        .chunk_fn = ChunkSink.onChunk,
    }, line).?;
    defer testing.allocator.free(resp);
    try testing.expect(ChunkSink.count > 0);
    try testing.expectEqualStrings("fs", ChunkSink.last_kind[0..ChunkSink.last_kind_len]);
    try testing.expect(std.mem.indexOf(u8, resp, "\"len\":") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "body_b64") == null);
}

test "v0.7.8-a: http stream 分块（chunk 数 = ceil(len/chunk)）" {
    FakeHttp.reset();
    ChunkSink.reset();
    const line = "{\"jsonrpc\":\"2.0\",\"id\":61,\"method\":\"zilt/http\",\"params\":{\"method\":\"GET\",\"url\":\"http://127.0.0.1:8788/hello\",\"stream\":true}}";
    const resp = buildProxyResponseCtx(testing.allocator, .{
        .http_scopes = &.{"http://127.0.0.1:8788/**"},
        .opts = .{ .exec_http_fn = FakeHttp.exec, .proxy_chunk_bytes = 2 },
        .chunk_fn = ChunkSink.onChunk,
    }, line).?;
    defer testing.allocator.free(resp);
    // "hello" 5 字节 / 2 = 3 块
    try testing.expectEqual(@as(u32, 3), ChunkSink.count);
    try testing.expect(std.mem.indexOf(u8, resp, "\"chunks\":3") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "\"len\":5") != null);
    try testing.expect(std.mem.indexOf(u8, resp, "body_b64") == null);
}

test "v0.7.8-a: 取消标志 → Cancelled（执行前后各判一次）" {
    FakeHttp.reset();
    var flag: std.atomic.Value(bool) = .init(true);
    const line = "{\"jsonrpc\":\"2.0\",\"id\":71,\"method\":\"zilt/http\",\"params\":{\"method\":\"GET\",\"url\":\"http://127.0.0.1:8788/hello\"}}";
    const resp = buildProxyResponseCtx(testing.allocator, .{
        .http_scopes = &.{"http://127.0.0.1:8788/**"},
        .opts = .{ .exec_http_fn = FakeHttp.exec },
        .cancel = &flag,
    }, line).?;
    defer testing.allocator.free(resp);
    try testing.expect(std.mem.indexOf(u8, resp, "Cancelled") != null);
}

test "v0.7.8-a: parseProxyFrame 取 id + method 归类（无 params 也可判定并发/取消）" {
    const f = parseProxyFrame("{\"jsonrpc\":\"2.0\",\"id\":91,\"method\":\"zilt/fs\"}").?;
    try testing.expectEqual(@as(u32, 91), f.id);
    try testing.expectEqual(ProxyFrame.Kind.fs, f.kind);
    try testing.expectEqual(ProxyFrame.Kind.http, parseProxyFrame("{\"id\":1,\"method\":\"zilt/http\"}").?.kind);
    try testing.expectEqual(ProxyFrame.Kind.cancel, parseProxyFrame("{\"id\":1,\"method\":\"zilt/cancel\"}").?.kind);
    try testing.expectEqual(ProxyFrame.Kind.other, parseProxyFrame("{\"id\":1,\"method\":\"zilt/nope\"}").?.kind);
    try testing.expect(parseProxyFrame("{\"jsonrpc\":\"2.0\",\"method\":\"x\"}") == null);
    try testing.expect(parseProxyFrame("not json") == null);
}

// ---------------------------------------------------------------------------
// v0.8.2：Host 菜单注册表与点击解析
// ---------------------------------------------------------------------------

fn addMenuTestInstance(
    host: *Host,
    name: []const u8,
    menus: []const plugin_manifest.MenuContribution,
    disabled: bool,
) !*Instance {
    return host.newInstance(.{
        .name = name,
        .version = "1.0.0",
        .platforms = &.{ .windows, .linux, .macos },
        .entry = .{ .windows = "plugin.mjs", .linux = "plugin.mjs", .macos = "plugin.mjs" },
        .commands = &.{ "open", "toggle", "go" },
        .events = &.{},
        .subscribes = &.{},
        .fs_scopes = &.{},
        .http_scopes = &.{},
        .contributes = .{ .menus = menus },
    }, ".", disabled);
}

fn freeMenuEntries(alloc: std.mem.Allocator, entries: []MenuEntry) void {
    for (entries) |entry| {
        alloc.free(entry.plugin);
        alloc.free(entry.id);
        alloc.free(entry.label);
        alloc.free(entry.command);
        if (entry.accel) |accel| alloc.free(accel);
    }
    alloc.free(entries);
}

test "v0.8.2: menuEntries preserves manifest and instance order with exact fields" {
    const a = testing.allocator;
    var host = Host{ .alloc = a, .opts = .{} };
    defer host.deinit();

    const alpha_menus = [_]plugin_manifest.MenuContribution{
        .{ .location = .app, .id = "open", .label = "Open Alpha", .command = "open", .accel = "Ctrl+O" },
        .{ .location = .tray, .id = "toggle", .label = "Toggle Alpha", .command = "toggle" },
    };
    const beta_menus = [_]plugin_manifest.MenuContribution{
        .{ .location = .app, .id = "open", .label = "Open Beta", .command = "open", .accel = "Cmd+O" },
    };
    _ = try addMenuTestInstance(&host, "alpha", &alpha_menus, false);
    _ = try addMenuTestInstance(&host, "beta", &beta_menus, false);

    const entries = try host.menuEntries(a);
    defer freeMenuEntries(a, entries);
    try testing.expectEqual(@as(usize, 3), entries.len);

    try testing.expectEqualStrings("alpha", entries[0].plugin);
    try testing.expectEqualStrings("plugin:alpha:open", entries[0].id);
    try testing.expectEqual(plugin_manifest.MenuLocation.app, entries[0].location);
    try testing.expectEqualStrings("Open Alpha", entries[0].label);
    try testing.expectEqualStrings("open", entries[0].command);
    try testing.expectEqualStrings("Ctrl+O", entries[0].accel.?);

    try testing.expectEqualStrings("alpha", entries[1].plugin);
    try testing.expectEqualStrings("plugin:alpha:toggle", entries[1].id);
    try testing.expectEqual(plugin_manifest.MenuLocation.tray, entries[1].location);
    try testing.expectEqualStrings("Toggle Alpha", entries[1].label);
    try testing.expectEqualStrings("toggle", entries[1].command);
    try testing.expect(entries[1].accel == null);

    try testing.expectEqualStrings("beta", entries[2].plugin);
    try testing.expectEqualStrings("plugin:beta:open", entries[2].id);
    try testing.expectEqual(plugin_manifest.MenuLocation.app, entries[2].location);
    try testing.expectEqualStrings("Open Beta", entries[2].label);
    try testing.expectEqualStrings("open", entries[2].command);
    try testing.expectEqualStrings("Cmd+O", entries[2].accel.?);
}

test "v0.8.2: menuEntries excludes disabled instances" {
    const a = testing.allocator;
    var host = Host{ .alloc = a, .opts = .{} };
    defer host.deinit();

    const enabled_menus = [_]plugin_manifest.MenuContribution{
        .{ .location = .app, .id = "open", .label = "Open", .command = "open" },
    };
    const disabled_menus = [_]plugin_manifest.MenuContribution{
        .{ .location = .tray, .id = "toggle", .label = "Disabled Toggle", .command = "toggle" },
    };
    _ = try addMenuTestInstance(&host, "enabled", &enabled_menus, false);
    _ = try addMenuTestInstance(&host, "disabled", &disabled_menus, true);

    const entries = try host.menuEntries(a);
    defer freeMenuEntries(a, entries);
    try testing.expectEqual(@as(usize, 1), entries.len);
    try testing.expectEqualStrings("plugin:enabled:open", entries[0].id);
    try testing.expect((try host.resolveMenuCommand(a, "plugin:disabled:toggle")) == null);
}

test "v0.8.2: duplicate namespaced menu ids keep the first entry" {
    const a = testing.allocator;
    var host = Host{ .alloc = a, .opts = .{} };
    defer host.deinit();

    const first_menus = [_]plugin_manifest.MenuContribution{
        .{ .location = .app, .id = "shared", .label = "First", .command = "open" },
    };
    const second_menus = [_]plugin_manifest.MenuContribution{
        .{ .location = .tray, .id = "shared", .label = "Second", .command = "toggle" },
    };
    _ = try addMenuTestInstance(&host, "duplicate", &first_menus, false);
    _ = try addMenuTestInstance(&host, "duplicate", &second_menus, false);

    const entries = try host.menuEntries(a);
    defer freeMenuEntries(a, entries);
    try testing.expectEqual(@as(usize, 1), entries.len);
    try testing.expectEqualStrings("plugin:duplicate:shared", entries[0].id);
    try testing.expectEqualStrings("First", entries[0].label);
    try testing.expectEqualStrings("open", entries[0].command);

    const command = (try host.resolveMenuCommand(a, "plugin:duplicate:shared")).?;
    defer a.free(command);
    try testing.expectEqualStrings("duplicate.open", command);
}

test "v0.8.2: menuEntries deep-copies manifest strings and frees cleanly" {
    const a = testing.allocator;
    var host = Host{ .alloc = a, .opts = .{} };
    defer host.deinit();

    var source_buffer: [4096]u8 = undefined;
    const entries = blk: {
        var source_fba = std.heap.FixedBufferAllocator.init(&source_buffer);
        var source_arena = std.heap.ArenaAllocator.init(source_fba.allocator());
        defer source_arena.deinit();
        const source = source_arena.allocator();

        const name = try source.dupe(u8, "copied");
        const id = try source.dupe(u8, "open");
        const label = try source.dupe(u8, "Open Copied");
        const command = try source.dupe(u8, "open");
        const accel = try source.dupe(u8, "Ctrl+O");
        const menus = try source.alloc(plugin_manifest.MenuContribution, 1);
        menus[0] = .{ .location = .app, .id = id, .label = label, .command = command, .accel = accel };
        _ = try host.newInstance(.{
            .name = name,
            .version = "1.0.0",
            .platforms = &.{ .windows, .linux, .macos },
            .entry = .{ .windows = "plugin.mjs", .linux = "plugin.mjs", .macos = "plugin.mjs" },
            .commands = &.{"open"},
            .events = &.{},
            .subscribes = &.{},
            .fs_scopes = &.{},
            .http_scopes = &.{},
            .contributes = .{ .menus = menus },
        }, ".", false);

        const copied = try host.menuEntries(a);
        try testing.expect(copied[0].plugin.ptr != name.ptr);
        try testing.expect(copied[0].id.ptr != id.ptr);
        try testing.expect(copied[0].label.ptr != label.ptr);
        try testing.expect(copied[0].command.ptr != command.ptr);
        try testing.expect(copied[0].accel.?.ptr != accel.ptr);
        break :blk copied;
    };
    @memset(&source_buffer, 0xaa);
    defer freeMenuEntries(a, entries);

    try testing.expectEqualStrings("copied", entries[0].plugin);
    try testing.expectEqualStrings("plugin:copied:open", entries[0].id);
    try testing.expectEqualStrings("Open Copied", entries[0].label);
    try testing.expectEqualStrings("open", entries[0].command);
    try testing.expectEqualStrings("Ctrl+O", entries[0].accel.?);
}

test "v0.8.2: resolveMenuCommand returns plugin.command and ignores unknown or disabled ids" {
    const a = testing.allocator;
    var host = Host{ .alloc = a, .opts = .{} };
    defer host.deinit();

    const enabled_menus = [_]plugin_manifest.MenuContribution{
        .{ .location = .app, .id = "open", .label = "Open", .command = "open", .accel = "Ctrl+O" },
    };
    const disabled_menus = [_]plugin_manifest.MenuContribution{
        .{ .location = .tray, .id = "toggle", .label = "Toggle", .command = "toggle" },
    };
    _ = try addMenuTestInstance(&host, "demo", &enabled_menus, false);
    _ = try addMenuTestInstance(&host, "disabled", &disabled_menus, true);

    const command = (try host.resolveMenuCommand(a, "plugin:demo:open")).?;
    defer a.free(command);
    try testing.expectEqualStrings("demo.open", command);
    try testing.expect((try host.resolveMenuCommand(a, "plugin:demo:missing")) == null);
    try testing.expect((try host.resolveMenuCommand(a, "plugin:disabled:toggle")) == null);
    try testing.expect((try host.resolveMenuCommand(a, "open")) == null);
}

const MenuChangedState = struct {
    host: *Host,
    calls: usize = 0,
    lock_held: bool = false,

    fn changed(user: ?*anyopaque) void {
        const state: *MenuChangedState = @ptrCast(@alignCast(user.?));
        state.calls += 1;
        state.lock_held = state.host.lock.load(.acquire);
    }
};

test "v0.8.2: loadAll notifies menu changes once without holding the host lock" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [256]u8 = undefined;
    const root = try settingsTestRoot(&tmp, &root_buf);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "zilt-plugin.json", .data =
        \\{"name":"menu-plugin","version":"1.0.0","platforms":["windows","linux","macos"],
        \\ "entry":{"windows":"plugin.mjs","linux":"plugin.mjs","macos":"plugin.mjs"},
        \\ "provides":{"commands":["open"]},
        \\ "contributes":{"menus":[{"location":"app","id":"open","label":"Open","command":"open","accel":"Ctrl+O"}]}}
    });

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var state = MenuChangedState{ .host = undefined };
    var host = Host{ .alloc = arena.allocator(), .opts = .{
        .sources = &.{.{ .path = root }},
        .menu_changed_fn = MenuChangedState.changed,
        .menu_user = &state,
    } };
    defer host.deinit();
    state.host = &host;

    host.loadAll();
    try testing.expectEqual(@as(usize, 1), state.calls);
    try testing.expect(!state.lock_held);

    const entries = try host.menuEntries(testing.allocator);
    defer freeMenuEntries(testing.allocator, entries);
    try testing.expectEqual(@as(usize, 1), entries.len);
    const command = (try host.resolveMenuCommand(testing.allocator, "plugin:menu-plugin:open")).?;
    defer testing.allocator.free(command);
    try testing.expectEqualStrings("menu-plugin.open", command);
    try testing.expectEqual(@as(usize, 1), state.calls);

    host.loadAll();
    try testing.expectEqual(@as(usize, 1), state.calls);
}

test "v0.8.2: loadAll notifies menu changes once in the zero-menu case" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [256]u8 = undefined;
    const root = try settingsTestRoot(&tmp, &root_buf);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "zilt-plugin.json", .data =
        \\{"name":"no-menus","version":"1.0.0","platforms":["windows","linux","macos"],
        \\ "entry":{"windows":"plugin.mjs","linux":"plugin.mjs","macos":"plugin.mjs"},
        \\ "provides":{"commands":["open"]}}
    });

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var state = MenuChangedState{ .host = undefined };
    var host = Host{ .alloc = arena.allocator(), .opts = .{
        .sources = &.{.{ .path = root }},
        .menu_changed_fn = MenuChangedState.changed,
        .menu_user = &state,
    } };
    defer host.deinit();
    state.host = &host;

    host.loadAll();
    try testing.expectEqual(@as(usize, 1), state.calls);
    try testing.expect(!state.lock_held);
    const entries = try host.menuEntries(testing.allocator);
    defer freeMenuEntries(testing.allocator, entries);
    try testing.expectEqual(@as(usize, 0), entries.len);
    try testing.expectEqual(@as(usize, 1), state.calls);
}

test "v1.0.1-g: 反向 RPC 拒绝审计消息提取（ScopeDenied/Blocked/MethodNotFound）" {
    const a = testing.allocator;
    const ctx: ProxyCtx = .{ .fs_scopes = &.{}, .http_scopes = &.{} };
    var buf: [512]u8 = undefined;
    const line = try proxyLine(&buf, 71, "{\"op\":\"read\",\"scope\":\"appData\",\"path\":\"x.txt\"}");
    const fs_resp = buildProxyResponseCtx(a, ctx, line).?;
    defer a.free(fs_resp);
    try testing.expectEqualStrings("ScopeDenied", proxyErrorMessage(fs_resp).?);

    const http_line = "{\"jsonrpc\":\"2.0\",\"id\":72,\"method\":\"zilt/http\",\"params\":{\"method\":\"GET\",\"url\":\"https://evil.example/x\"}}";
    const http_resp = buildProxyResponseCtx(a, ctx, http_line).?;
    defer a.free(http_resp);
    try testing.expectEqualStrings("Blocked", proxyErrorMessage(http_resp).?);

    const bad = buildProxyResponseCtx(a, ctx, "{\"jsonrpc\":\"2.0\",\"id\":73,\"method\":\"zilt/shell\",\"params\":{}}").?;
    defer a.free(bad);
    try testing.expectEqualStrings("MethodNotFound", proxyErrorMessage(bad).?);

    // 成功响应不触发拒绝审计
    const ok = "{\"jsonrpc\":\"2.0\",\"id\":74,\"result\":{\"ok\":true}}";
    try testing.expect(proxyErrorMessage(ok) == null);
    // 畸形错误行返回 null（不误判）
    try testing.expect(proxyErrorMessage("{\"error\":\"oops\"}") == null);
}

test "JS runtime 选择优先级与脚本 argv 构造" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expectEqualStrings("/custom/node", selectJsRuntime("/custom/node", "/bundled/node"));
    try testing.expectEqualStrings("/bundled/node", selectJsRuntime(null, "/bundled/node"));
    try testing.expectEqualStrings("/bundled/node", selectJsRuntime("", "/bundled/node"));
    try testing.expectEqualStrings("node", selectJsRuntime(null, null));
    try testing.expectEqualStrings("node", selectJsRuntime("", ""));

    const argv1 = try jsScriptArgv(a, "/custom/node", "/p/index.mjs", false);
    try testing.expectEqual(@as(usize, 2), argv1.len);
    try testing.expectEqualStrings("/custom/node", argv1[0]);
    try testing.expectEqualStrings("/p/index.mjs", argv1[1]);

    const argv2 = try jsScriptArgv(a, "C://rt//node.exe", "D://p//index.mjs", true);
    try testing.expectEqual(@as(usize, 4), argv2.len);
    try testing.expectEqualStrings("C://rt//node.exe", argv2[0]);
    try testing.expectEqualStrings("--preserve-symlinks", argv2[1]);
    try testing.expectEqualStrings("--preserve-symlinks-main", argv2[2]);
    try testing.expectEqualStrings("D://p//index.mjs", argv2[3]);
}

test "bwrap 解释器绑定计划：显式绝对路径保留 argv[0] 且只加绑定目录" {
    const custom = interpreterBindPlan("/opt/node-runtimes/bin/node", false);
    try testing.expect(custom.path == null);
    try testing.expectEqual(@as(usize, 2), custom.extra_len);
    try testing.expectEqualStrings("/opt/node-runtimes/bin", custom.extra[0]);
    try testing.expectEqualStrings("/opt/node-runtimes", custom.extra[1]);

    const sys = interpreterBindPlan("/usr/bin/node", true);
    try testing.expectEqualStrings("/usr/bin/node", sys.path.?);
    try testing.expectEqual(@as(usize, 1), sys.extra_len);
    try testing.expectEqualStrings("/usr/bin", sys.extra[0]);

    const bare = interpreterBindPlan("node", false);
    try testing.expectEqual(@as(usize, 0), bare.extra_len);
}

test "js_runtime_path 端到端：宿主严格按指定解释器路径 spawn 子进程（不回退系统 node）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [256]u8 = undefined;
    const root = try settingsTestRoot(&tmp, &root_buf);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "zilt-plugin.json", .data =
        \\{"name":"execpath","version":"1.0.0","platforms":["windows","linux","macos"],
        \\ "entry":{"windows":"plugin.mjs","linux":"plugin.mjs","macos":"plugin.mjs"},
        \\ "provides":{"commands":["execpath"]}}
    });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "plugin.mjs", .data = "// dummy entry\n" });

    const appdata_root = try std.fmt.allocPrint(a, "{s}/appdata", .{root});
    var host = Host{ .alloc = a, .opts = .{
        .sources = &.{.{ .path = root }},
        .sandbox_mode = .off, // cooperative：绕开平台 AppContainer 限制，专注验证解释器路径传递
        .sandbox_available = .cooperative,
        .app_data_root = appdata_root,
        .call_timeout_secs = 2,
    } };
    defer host.deinit();
    host.loadAll();

    // 1. 指定不存在的解释器路径：必须 spawn 失败返回 FileNotFound（证明没有回退使用 PATH 的 node）
    const missing_runtime: []const u8 = if (@import("builtin").os.tag == .windows)
        "Z:/zilt-missing-runtime-dir/node-custom-missing.exe"
    else
        "/zilt-missing-runtime-dir/node-custom-missing";
    host.opts.js_runtime_path = missing_runtime;
    try testing.expectError(error.FileNotFound, host.invoke(a, "execpath.execpath", "{}"));

    // 2. 指定一个确定存在、可独立启动的可执行文件（测试进程自身）作为解释器：
    //    必须真实 spawn 成功并进入握手等待（2 秒后因对方非 MCP 服务而报 HandshakeFailed，而非 FileNotFound）。
    const self_exe = try std.process.executablePathAlloc(hostIo(), a);
    host.opts.js_runtime_path = self_exe;
    try testing.expectError(error.HandshakeFailed, host.invoke(a, "execpath.execpath", "{}"));
}
