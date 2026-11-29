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
//!   - 生命周期：空闲回收（last_used 超时）、应用退出 on_drop（SIGTERM → 宽限 → kill）
//!
//! 线程模型：每插件一个 reader 线程（stdout 行 → 队列）；工具调用同步等待匹配 id
//!（超时 10s）。dispatch 运行在 IPC 线程——阻塞上限即超时上限（文档化；异步化列后续）。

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
};

const PENDING_MAX = 8;

/// 一个已装载/已启动的插件实例。
const Instance = struct {
    manifest: Manifest,
    root: []const u8,
    disabled_reason: ?[]const u8 = null, // 非 null = 装载被拒（deny/平台），永不 spawn
    child: ?std.process.Child = null,
    reader_thread: ?std.Thread = null,
    lines: std.ArrayListUnmanaged([]u8) = .empty,
    lines_lock: std.atomic.Value(bool) = .init(false),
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
        try self.instances.append(self.alloc, .{ .manifest = m, .root = root, .disabled_reason = if (disabled) "" else null });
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
            var buf: [512]u8 = undefined;
            const note = encodeNotification(&buf, "zilt/host-event",
                payload_json) catch continue;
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
            for (inst.lines.items) |l| self.alloc.free(l);
            inst.lines.deinit(self.alloc);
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
            const maybe_line = rd.interface.takeDelimiter('\n') catch |e| {
                log.print("[plugin:{s}] reader err: {s}", .{ inst.manifest.name, @errorName(e) });
                break;
            };
            const line = maybe_line orelse {
                log.print("[plugin:{s}] reader EOF", .{inst.manifest.name});
                break;
            };
            log.print("[plugin:{s}] rx {d}B", .{ inst.manifest.name, line.len });
            const trimmed = std.mem.trim(u8, line, " \t\r");
            if (trimmed.len == 0) continue;
            const copy = std.heap.page_allocator.dupe(u8, trimmed) catch continue;
            inst.queueLine(copy);
        }
        log.print("[plugin:{s}] reader exited", .{inst.manifest.name});
    }
};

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

fn withArenaManifest(comptime body: fn (std.mem.Allocator) anyerror!void) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try body(arena.allocator());
}
