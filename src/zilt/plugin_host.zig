//! v0.7.0 插件宿主（ADR_v0.7_plugin_loading.md：进程外插件，MCP stdio 子集）。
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
const plugin_manifest = @import("plugin_manifest.zig");
const fs_api = @import("fs_api.zig");
const net = @import("net.zig");
const log = @import("log.zig");

pub const Manifest = plugin_manifest.Manifest;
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

/// Config.plugins 的一个来源（DESIGN §1.4）。
pub const Source = struct {
    /// "git:owner/repo"（v0.7.1 zilt add 落地为磁盘路径）或本地路径
    path: []const u8,
};

// ---------------------------------------------------------------------------
// v0.7.6：宿主 fs 代理（DESIGN_v0.7.6 §1.1）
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

// ---------------------------------------------------------------------------
// v0.7.6：宿主 http 代理（DESIGN_v0.7.6 §1.2）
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
};

const PENDING_MAX = 8;

/// 一个已装载/已启动的插件实例。
const Instance = struct {
    host: *Host, // reader 线程回反向请求时用（Host 地址稳定：backend alloc.create）
    manifest: Manifest,
    root: []const u8,
    disabled_reason: ?[]const u8 = null, // 非 null = 装载被拒（deny/平台），永不 spawn
    child: ?std.process.Child = null,
    reader_thread: ?std.Thread = null,
    lines: std.ArrayListUnmanaged([]u8) = .empty,
    lines_lock: std.atomic.Value(bool) = .init(false),
    /// invoke 线程与 reader 线程（反向请求回包）可能并发写同一 stdin 管道
    write_lock: std.atomic.Value(bool) = .init(false),
    next_id: u32 = 1,
    last_used_ms: i64 = 0,
    running: bool = false,

    fn queueLine(self: *Instance, line: []u8) void {
        spinLock(&self.lines_lock);
        defer spinUnlock(&self.lines_lock);
        if (self.lines.items.len >= PENDING_MAX) {
            // 队列满：丢弃最旧（防失控插件撑爆内存）
            const oldest = self.lines.orderedRemove(0);
            std.heap.page_allocator.free(oldest);
        }
        self.lines.append(std.heap.page_allocator, line) catch {
            std.heap.page_allocator.free(line);
        };
    }
};

pub const Host = struct {
    alloc: std.mem.Allocator,
    opts: Options,
    instances: std.ArrayListUnmanaged(Instance) = .empty,
    loaded: bool = false,
    lock: std.atomic.Value(bool) = .init(false),

    /// 装载全部来源（只做 manifest 读取 + 校验 + deny，不 spawn）。
    /// 每来源独立 arena：拒绝装载即整段释放。
    pub fn loadAll(self: *Host) void {
        if (self.loaded) return;
        for (self.opts.sources) |src| {
            self.loadOne(src.path) catch |e| {
                log.print("[plugin] '{s}' load failed: {s}", .{ src.path, @errorName(e) });
            };
        }
        self.loaded = true;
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

        // 平台可用性：当前平台必须有 entry
        const cur: plugin_manifest.Platforms = switch (@import("builtin").os.tag) {
            .windows => .windows,
            .macos => .macos,
            else => .linux,
        };
        const entry_rel = m.entry.forPlatform(cur) orelse {
            log.print("[plugin] '{s}' no entry for {s} — disabled", .{ m.name, @tagName(cur) });
            const inst = try self.newInstance(m, try self.alloc.dupe(u8, root), true);
            inst.disabled_reason = "no entry for platform";
            return;
        };
        _ = entry_rel;

        // ACL 第一层：deny 冲突 → 拒绝装载
        if (!plugin_manifest.validateAgainstDeny(m, self.opts.deny_commands)) {
            log.print("[plugin] '{s}' provides conflict with deny_commands — rejected", .{m.name});
            const inst = try self.newInstance(m, try self.alloc.dupe(u8, root), true);
            inst.disabled_reason = "deny conflict";
            return;
        }

        // Manifest 内字段引用 arena 内存——装载成功则把 Manifest 迁移到宿主生命周期。
        // （字符串全部 dupe 到 self.alloc；列表重分配）
        const kept = try keepManifest(self.alloc, m, root);
        _ = try self.newInstance(kept.manifest, kept.root, false);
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
            },
            .root = try alloc.dupe(u8, root),
        };
    }

    fn newInstance(self: *Host, m: Manifest, root: []const u8, disabled: bool) !*Instance {
        try self.instances.append(self.alloc, .{
            .host = self,
            .manifest = m,
            .root = root,
            .disabled_reason = if (disabled) "" else null,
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
        const req = try encodeRequest(alloc, id, "tools/call",
            try std.fmt.allocPrint(alloc, "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ command, if (args_json.len == 0) "{}" else args_json }));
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
        for (self.instances.items) |*inst| {
            if (inst.reader_thread) |t| {
                t.join();
                inst.reader_thread = null;
            }
            // 行缓冲由 readerMain 的 page_allocator 分配（queueLine 同款）——
            // 必须用同一分配器释放（macOS c_allocator 释放 mmap 指针会 abort）
            for (inst.lines.items) |l| std.heap.page_allocator.free(l);
            inst.lines.deinit(std.heap.page_allocator);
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
        if (inst.running) {
            inst.last_used_ms = nowMs();
            return;
        }
        const cur: plugin_manifest.Platforms = switch (@import("builtin").os.tag) {
            .windows => .windows,
            .macos => .macos,
            else => .linux,
        };
        const entry_rel = inst.manifest.entry.forPlatform(cur) orelse return error.PluginDisabled;
        const entry_path = std.fmt.allocPrint(self.alloc, "{s}/{s}", .{ inst.root, entry_rel }) catch return error.OutOfMemory;
        defer self.alloc.free(entry_path);

        // Windows：.cmd/.bat 入口（npm shim 标准）经 cmd /c exec——CreateProcess
        // 不能直接执行批处理（实测 HandshakeFailed）
        // Node 脚本入口（.mjs/.js）→ {node, script} 直 spawn——**不要**经 cmd 批处理
        // 中继：cmd 会与 node 竞争消费 stdin（tools/list 帧被 cmd 吃掉实测）。
        // .cmd/.bat 批处理入口仍支持（cmd /c 包装），但 Node 插件约定直接给脚本。
        var spawn_argv: []const []const u8 = &.{entry_path};
        var cmd_wrap_buf: [512]u8 = undefined;
        if (@import("builtin").os.tag == .windows and
            (std.mem.endsWith(u8, entry_rel, ".cmd") or std.mem.endsWith(u8, entry_rel, ".bat")))
        {
            const wrapped = std.fmt.bufPrint(&cmd_wrap_buf, "{s}", .{entry_path}) catch return error.OutOfMemory;
            spawn_argv = &.{ "cmd", "/c", wrapped };
        } else if (std.mem.endsWith(u8, entry_rel, ".mjs") or std.mem.endsWith(u8, entry_rel, ".js")) {
            spawn_argv = &.{ "node", entry_path };
        }
        // 0.17：std.process.spawn(io, options)（Child.init/stdin_behavior 已移除）
        var child = std.process.spawn(hostIo(), .{
            .argv = spawn_argv,
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .ignore, // GUI 无控制台——inherit 的无效 stderr 句柄会毒死 console 子进程
        }) catch return error.SpawnFailed;

        inst.child = child;
        inst.running = true;
        inst.last_used_ms = nowMs();
        inst.reader_thread = std.Thread.spawn(.{}, readerMain, .{inst}) catch {
            inst.running = false;
            child.kill(hostIo());
            inst.child = null;
            return error.SpawnFailed;
        };

        // MCP initialize 握手（同步；失败即杀）
        self.handshake(inst) catch |e| {
            log.print("[plugin:{s}] handshake failed: {s}", .{ inst.manifest.name, @errorName(e) });
            self.killInstance(inst);
            return error.HandshakeFailed;
        };
        // tools/list 校验（工具 ⊆ manifest provides.commands）
        self.validateTools(inst) catch |e| {
            log.print("[plugin:{s}] tools/list mismatch: {s}", .{ inst.manifest.name, @errorName(e) });
            self.killInstance(inst);
            return e;
        };
        log.print("[plugin:{s}] started (v{s}, tools={d})", .{ inst.manifest.name, inst.manifest.version, inst.manifest.commands.len });
    }

    fn handshake(self: *Host, inst: *Instance) !void {
        const id = inst.next_id;
        inst.next_id += 1;
        var buf: [256]u8 = undefined;
        const params = std.fmt.bufPrint(&buf,
            "{{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{{}},\"clientInfo\":{{\"name\":\"zilt\",\"version\":\"1.0.0\"}}}}", .{}) catch unreachable;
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
        spinLock(&inst.write_lock);
        defer spinUnlock(&inst.write_lock);
        // 每次写入独立 Threaded：GUI UI 线程上创建的共享实例写管道实测不落地
        // （headless 正常）；writeLine 频率低（握手 2 次 + 每命令 1 次），开销可接受
        var threaded: Io.Threaded = .init(std.heap.page_allocator, .{});
        const io = threaded.io();
        var wbuf: [8192]u8 = undefined;
        var wr = inst.child.?.stdin.?.writer(io, &wbuf);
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
        if (!inst.running) return;
        inst.running = false;
        if (inst.child) |*c| {
            c.kill(hostIo());
        }
    }

    fn readerMain(inst: *Instance) void {
        log.print("[plugin:{s}] reader started", .{inst.manifest.name});
        const stdout = inst.child.?.stdout orelse return;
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
        log.print("[plugin:{s}] reader exited", .{inst.manifest.name});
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
    fn handleReverseLine(self: *Host, inst: *Instance, line: []const u8) void {
        const response = buildProxyResponse(
            std.heap.page_allocator,
            inst.manifest.fs_scopes,
            inst.manifest.http_scopes,
            self.opts,
            line,
        ) orelse {
            log.print("[plugin:{s}] reverse request ignored (bad frame)", .{inst.manifest.name});
            return;
        };
        defer std.heap.page_allocator.free(response);
        self.writeLine(inst, response) catch |e| {
            log.print("[plugin:{s}] reverse response write failed: {s}", .{ inst.manifest.name, @errorName(e) });
        };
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

/// 反向请求 → 响应行（分配自 alloc；非反向请求/无有效 id 返回 null）。
/// 纯逻辑 + 平台回调，单测可直接注入假 exec。
pub fn buildProxyResponse(
    alloc: std.mem.Allocator,
    fs_scopes: []const []const u8,
    http_scopes: []const []const u8,
    opts: Options,
    line: []const u8,
) ?[]u8 {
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

    const params_v = obj.get("params") orelse return errorLine(alloc, id, "BadRequest");
    if (params_v != .object) return errorLine(alloc, id, "BadRequest");
    // 只交付 fs / http；其它 zilt/* 明确回错，避免插件侧 await 悬挂。
    if (std.mem.eql(u8, method, "zilt/fs")) return buildFsResponse(alloc, a, id, params_v.object, fs_scopes, opts);
    if (std.mem.eql(u8, method, "zilt/http")) return buildHttpResponse(alloc, a, id, params_v.object, http_scopes, opts);
    return errorLine(alloc, id, "MethodNotFound");
}

/// zilt/fs：op/scope/path → 逃逸检查 → manifest ACL → 大小上限 → 平台回调。
fn buildFsResponse(
    alloc: std.mem.Allocator,
    a: std.mem.Allocator,
    id: u32,
    params: std.json.ObjectMap,
    fs_scopes: []const []const u8,
    opts: Options,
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
    for (fs_scopes) |pat| {
        if (fs_api.globMatch(pat, resource)) {
            allowed = true;
            break;
        }
    }
    if (!allowed) return errorLine(alloc, id, "ScopeDenied");

    var data: []const u8 = "";
    if (op == .write) {
        const dv = params.get("data_b64") orelse return errorLine(alloc, id, "BadRequest");
        if (dv != .string) return errorLine(alloc, id, "BadRequest");
        const size = std.base64.standard.Decoder.calcSizeForSlice(dv.string) catch
            return errorLine(alloc, id, "BadRequest");
        if (size > opts.fs_limits.max_write) return errorLine(alloc, id, "TooLarge");
        const buf = a.alloc(u8, size) catch return errorLine(alloc, id, "TooLarge");
        std.base64.standard.Decoder.decode(buf, dv.string) catch
            return errorLine(alloc, id, "BadRequest");
        data = buf;
    }

    const exec = opts.exec_fs_fn orelse return errorLine(alloc, id, "ScopeUnavailable");
    const req = FsRequest{ .op = op, .scope = scope, .path = path, .data = data };
    return switch (exec(opts.exec_fs_user, a, &req)) {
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
    http_scopes: []const []const u8,
    opts: Options,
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
    for (http_scopes) |pat| {
        if (fs_api.globMatch(pat, url)) {
            allowed = true;
            break;
        }
    }
    if (!allowed) return errorLine(alloc, id, "Blocked");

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
        if (size > opts.http_max_body) return errorLine(alloc, id, "TooLarge");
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

    const exec = opts.exec_http_fn orelse return errorLine(alloc, id, "Unavailable");
    const req = HttpRequest{
        .method = hm,
        .url = url,
        .headers = headers.items,
        .body = body,
        .timeout_ms = timeout_ms,
    };
    return switch (exec(opts.exec_http_user, a, &req)) {
        .ok => |r| blk: {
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

fn wrapResult(alloc: std.mem.Allocator, id: u32, body_json: []const u8) ?[]u8 {
    return std.fmt.allocPrint(
        alloc,
        "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{s}}}",
        .{ id, body_json },
    ) catch null;
}

fn errorLine(alloc: std.mem.Allocator, id: u32, name: []const u8) ?[]u8 {
    return std.fmt.allocPrint(
        alloc,
        "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"error\":{{\"code\":-32010,\"message\":\"{s}\"}}}}",
        .{ id, name },
    ) catch null;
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
    return std.fmt.allocPrint(alloc,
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

test "lineHasId / parseUint 扫描" {
    try testing.expect(lineHasId("{\"jsonrpc\":\"2.0\",\"id\":42,\"result\":{}}", 42));
    try testing.expect(lineHasId("{ \"id\": 42 }", 42)); // 带空格
    try testing.expect(!lineHasId("{\"jsonrpc\":\"2.0\",\"method\":\"x\"}", 1)); // 通知行
    try testing.expect(!lineHasId("{\"id\":43}", 42));
    try testing.expect(!lineHasId("{\"result\":{\"quote\":\"id\\\":5\"}}", 5)); // 字符串内的 "id": 不算（简化扫描：匹配后跟数字才算——引号内 5 不是数字开头）
}

test "extractToolResult 提取 content[0].text" {
    const out = try extractToolResult(testing.allocator,
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"{\\\"ok\\\":true}\"}]}}");
    defer testing.allocator.free(out);
    try testing.expectEqualStrings("{\"ok\":true}", out);
    try testing.expectError(error.CallFailed, extractToolResult(testing.allocator,
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32601,\"message\":\"nope\"}}"));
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
    const hit = parsePluginEvent(testing.allocator, events,
        "{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{\"event\":\"demoEvent\",\"payload\":{\"n\":1}}}").?;
    defer testing.allocator.free(hit.event);
    defer testing.allocator.free(hit.payload_json);
    try testing.expectEqualStrings("demoEvent", hit.event);
    try testing.expectEqualStrings("{\"n\":1}", hit.payload_json);

    const no_payload = parsePluginEvent(testing.allocator, events,
        "{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{\"event\":\"demoEvent\"}}").?;
    defer testing.allocator.free(no_payload.event);
    defer testing.allocator.free(no_payload.payload_json);
    try testing.expectEqualStrings("null", no_payload.payload_json);

    // 白名单外 / 带 id（请求而非通知）→ null
    try testing.expect(parsePluginEvent(testing.allocator, events,
        "{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{\"event\":\"other\"}}") == null);
    try testing.expect(parsePluginEvent(testing.allocator, events,
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"zilt/plugin-event\",\"params\":{\"event\":\"demoEvent\"}}") == null);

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

// ---------------------------------------------------------------------------
// v0.7.6-a：fs 代理纯逻辑（平台文件 IO 由 backend 冒烟覆盖）
// ---------------------------------------------------------------------------

const FakeFs = struct {
    var last_path: [256]u8 = undefined;
    var last_path_len: usize = 0;
    var last_data: [256]u8 = undefined;
    var last_data_len: usize = 0;
    var read_result: enum { ok, not_found, too_large } = .ok;

    fn reset() void {
        last_path_len = 0;
        last_data_len = 0;
        read_result = .ok;
    }

    fn exec(_: ?*anyopaque, _: std.mem.Allocator, req: *const FsRequest) FsOut {
        last_path_len = @min(req.path.len, last_path.len);
        @memcpy(last_path[0..last_path_len], req.path[0..last_path_len]);
        last_data_len = @min(req.data.len, last_data.len);
        @memcpy(last_data[0..last_data_len], req.data[0..last_data_len]);
        switch (req.op) {
            .write => return .{ .written = req.data.len },
            .read => return switch (read_result) {
                .ok => .{ .data = "hello" },
                .not_found => .{ .failure = .not_found },
                .too_large => .{ .failure = .too_large },
            },
            .list => return .{ .entries = &.{
                .{ .name = "a.txt", .dir = false, .size = 3 },
                .{ .name = "sub", .dir = true, .size = 0 },
            } },
            .stat => return .{ .stat = .{ .dir = false, .size = 5 } },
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
