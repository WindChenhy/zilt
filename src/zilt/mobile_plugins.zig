//! 移动端 JS 插件宿主——清单解析与校验（v0.10.6，选型 C，见 docs/ZILT.md §6.9）。
//!
//! 为什么**不复用**桌面 `plugin_manifest.zig`：桌面 manifest 的 `platforms` + `entry`
//! 是「每平台一个可执行文件」的进程模型，移动端 JS 插件没有、也不该有这些字段。
//! 为了让移动端通过桌面校验而放宽 `platforms` 校验，等于污染桌面契约——正是
//! `interface.zig` 双向防漂移契约一直在防的那类漂移。因此这里定义独立窄清单
//! （`zilt-mobile-plugin.json`），但**字段命名与 ACL scope 语法**与桌面保持一致，
//! 便于将来合并。
//!
//! 本模块是**纯逻辑**（除 `Catalog.load` 外无 IO）：JSON 文本 → Manifest + 校验。
//! 未知字段拒绝（防漂移）。装载校验一次做完，调用方拿到的 Manifest 恒为已校验态。
//!
//! 信任模型（如实）：JS 插件与页面**同一 JS 上下文**，没有进程隔离。这里能做的是
//! 「能力面收窄」——插件的 fs/http 权限在清单里声明，由宿主并入运行时 ACL
//! （`acl_store`）后强制执行；不宣称沙箱。

const std = @import("std");
const fs_api = @import("fs_api.zig");
const plugin_manifest = @import("plugin_manifest.zig");
const flavor_merge = @import("flavor_merge.zig");

pub const Error = error{
    InvalidJson,
    MissingField,
    UnknownField,
    InvalidName,
    InvalidVersion,
    InvalidEntry,
    EmptyCommands,
    InvalidCommand,
    DuplicateCommand,
    InvalidEvent,
    InvalidScope,
    TooManyCommands,
} || std.mem.Allocator.Error;

/// 单个插件最多声明的命令数（防止清单膨胀成巨型路由表）。
pub const max_commands: usize = 64;
/// 单个插件最多声明的 scope 数。
pub const max_scopes: usize = 32;

pub const Manifest = struct {
    name: []const u8,
    version: []const u8,
    description: []const u8 = "",
    /// 相对插件目录的 JS 模块（浏览器动态 import 的 URL 由宿主拼接）
    entry: []const u8,
    commands: []const []const u8,
    events: []const []const u8,
    /// ACL scope（与桌面同语法：glob / `**`）
    fs_scopes: []const []const u8,
    http_scopes: []const []const u8,

    /// 前端调用名：`<name>.<command>`
    pub fn invokeName(self: Manifest, alloc: std.mem.Allocator, command: []const u8) ![]u8 {
        return std.fmt.allocPrint(alloc, "{s}.{s}", .{ self.name, command });
    }

    pub fn hasCommand(self: Manifest, command: []const u8) bool {
        for (self.commands) |c| {
            if (std.mem.eql(u8, c, command)) return true;
        }
        return false;
    }
};

/// 清单文件的固定文件名（与桌面 `zilt-plugin.json` 区分，避免误装载）。
pub const manifest_file = "zilt-mobile-plugin.json";

const known_fields = [_][]const u8{
    "name",    "version",  "description", "entry",
    "provides", "permissions",
};

/// 解析并校验。**alloc 必须是 arena**（parse 有意不回收 JSON 树：
/// Manifest 内的字符串/列表与其同生命周期，由调用方整段释放）。
pub fn parse(alloc: std.mem.Allocator, text: []const u8) Error!Manifest {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, text, .{}) catch return error.InvalidJson;
    const root = parsed.value;
    if (root != .object) return error.InvalidJson;
    const obj = root.object;

    var it = obj.iterator();
    while (it.next()) |kv| {
        var known = false;
        for (known_fields) |f| {
            if (std.mem.eql(u8, kv.key_ptr.*, f)) known = true;
        }
        if (!known) return error.UnknownField;
    }

    const name = strField(obj, "name") orelse return error.MissingField;
    if (!plugin_manifest.validPluginName(name)) return error.InvalidName;

    const version = strField(obj, "version") orelse return error.MissingField;
    if (!flavor_merge.validateSemver(version)) return error.InvalidVersion;

    const entry = strField(obj, "entry") orelse return error.MissingField;
    // entry 必须是插件目录内的相对路径：`..`/绝对路径/盘符/UNC 全部拒绝，
    // 否则清单能把导入 URL 指到插件目录之外。
    if (!fs_api.isSafeRelative(entry)) return error.InvalidEntry;
    if (!std.mem.endsWith(u8, entry, ".js") and !std.mem.endsWith(u8, entry, ".mjs"))
        return error.InvalidEntry;

    var commands: []const []const u8 = &.{};
    var events: []const []const u8 = &.{};
    if (obj.get("provides")) |pv| {
        if (pv != .object) return error.InvalidJson;
        const p = pv.object;
        // provides 内的未知键同样拒绝：新能力面必须显式进解析器
        var pit = p.iterator();
        while (pit.next()) |kv| {
            if (!std.mem.eql(u8, kv.key_ptr.*, "commands") and !std.mem.eql(u8, kv.key_ptr.*, "events"))
                return error.UnknownField;
        }
        if (p.get("commands")) |cv| {
            commands = try strList(alloc, cv, error.InvalidCommand) orelse return error.EmptyCommands;
            if (commands.len == 0) return error.EmptyCommands;
            if (commands.len > max_commands) return error.TooManyCommands;
            for (commands, 0..) |c, i| {
                if (!plugin_manifest.validIdent(c)) return error.InvalidCommand;
                for (commands[0..i]) |prev| {
                    if (std.mem.eql(u8, prev, c)) return error.DuplicateCommand;
                }
            }
        } else return error.EmptyCommands;

        if (p.get("events")) |ev| {
            events = try strList(alloc, ev, error.InvalidEvent) orelse &.{};
            for (events) |e| {
                if (!plugin_manifest.validIdent(e)) return error.InvalidEvent;
            }
        }
    } else return error.EmptyCommands;

    var fs_scopes: []const []const u8 = &.{};
    var http_scopes: []const []const u8 = &.{};
    if (obj.get("permissions")) |perm| {
        if (perm != .object) return error.InvalidJson;
        const p = perm.object;
        var it2 = p.iterator();
        while (it2.next()) |kv| {
            if (!std.mem.eql(u8, kv.key_ptr.*, "fs") and !std.mem.eql(u8, kv.key_ptr.*, "http"))
                return error.UnknownField;
        }
        if (p.get("fs")) |fv| {
            fs_scopes = try strList(alloc, fv, error.InvalidScope) orelse &.{};
            for (fs_scopes) |s| {
                if (!validScope(s)) return error.InvalidScope;
            }
            if (fs_scopes.len > max_scopes) return error.InvalidScope;
        }
        if (p.get("http")) |hv| {
            http_scopes = try strList(alloc, hv, error.InvalidScope) orelse &.{};
            for (http_scopes) |s| {
                if (!validScope(s)) return error.InvalidScope;
                // http scope 必须是 http(s) 前缀，否则宿主代理层无从匹配
                if (!std.mem.startsWith(u8, s, "http://") and !std.mem.startsWith(u8, s, "https://"))
                    return error.InvalidScope;
            }
            if (http_scopes.len > max_scopes) return error.InvalidScope;
        }
    }

    return .{
        .name = name,
        .version = version,
        .description = strField(obj, "description") orelse "",
        .entry = entry,
        .commands = commands,
        .events = events,
        .fs_scopes = fs_scopes,
        .http_scopes = http_scopes,
    };
}

/// ACL pattern 列表（`fs:<scope>` / `http:<scope>`），交给 `acl_store` 并入运行时授权。
/// 与桌面 capability DSL 同款：kind 前缀 + glob。
pub fn aclPatterns(alloc: std.mem.Allocator, m: Manifest) ![]const []const u8 {
    const total = m.fs_scopes.len + m.http_scopes.len;
    if (total == 0) return &.{};
    const out = try alloc.alloc([]const u8, total);
    var i: usize = 0;
    errdefer {
        for (out[0..i]) |s| alloc.free(s);
        alloc.free(out);
    }
    for (m.fs_scopes) |s| {
        out[i] = try std.fmt.allocPrint(alloc, "fs:{s}", .{s});
        i += 1;
    }
    for (m.http_scopes) |s| {
        out[i] = try std.fmt.allocPrint(alloc, "http:{s}", .{s});
        i += 1;
    }
    return out;
}

/// 给前端的清单 JSON：`[{name,version,description,entry,commands,events,fs,http}]`。
/// `base_url` 是插件目录在 WebView 里的可访问前缀（如 `zilt://app/plugins`），
/// 前端用 `<base_url>/<name>/<entry>` 动态 import。
pub fn descriptorJson(alloc: std.mem.Allocator, manifests: []const Manifest, base_url: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.append(alloc, '[');
    for (manifests, 0..) |m, idx| {
        if (idx > 0) try out.append(alloc, ',');
        try out.appendSlice(alloc, "{\"name\":");
        try appendJsonString(alloc, &out, m.name);
        try out.appendSlice(alloc, ",\"version\":");
        try appendJsonString(alloc, &out, m.version);
        try out.appendSlice(alloc, ",\"description\":");
        try appendJsonString(alloc, &out, m.description);
        try out.appendSlice(alloc, ",\"module\":");
        const url = try std.fmt.allocPrint(alloc, "{s}/{s}/{s}", .{ base_url, m.name, m.entry });
        defer alloc.free(url);
        try appendJsonString(alloc, &out, url);
        try out.appendSlice(alloc, ",\"commands\":");
        try appendJsonStringArray(alloc, &out, m.commands);
        try out.appendSlice(alloc, ",\"events\":");
        try appendJsonStringArray(alloc, &out, m.events);
        try out.appendSlice(alloc, "}");
    }
    try out.append(alloc, ']');
    return out.toOwnedSlice(alloc);
}

/// 解析前端调用名 `<plugin>.<command>`；校验插件名与命令标识符形态。
/// 返回切片指向入参（不分配）。
pub fn splitInvokeName(full: []const u8) ?struct { plugin: []const u8, command: []const u8 } {
    const dot = std.mem.indexOfScalar(u8, full, '.') orelse return null;
    const plugin = full[0..dot];
    const command = full[dot + 1 ..];
    if (!plugin_manifest.validPluginName(plugin)) return null;
    if (!plugin_manifest.validIdent(command)) return null;
    return .{ .plugin = plugin, .command = command };
}

// ---------------------------------------------------------------------------
// 目录装载
// ---------------------------------------------------------------------------

pub const Catalog = struct {
    /// arena：Manifest 内的字符串全部指向它
    arena: std.heap.ArenaAllocator,
    manifests: []Manifest = &.{},
    /// 被拒绝的插件：`(目录名, 错误名)`，供宿主写日志（不静默丢弃）
    rejected: []Rejected = &.{},
    /// 清单读不出来的目录：`(目录名, 错误名)`。原先这里静默 continue，
    /// 会让「插件明明在却没装载」无从定位（v0.10.6 实跑即因此卡过一次）。
    skipped: []Rejected = &.{},

    pub const Rejected = struct {
        dir: []const u8,
        reason: []const u8,
    };

    pub fn deinit(self: *Catalog) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn find(self: *const Catalog, name: []const u8) ?Manifest {
        for (self.manifests) |m| {
            if (std.mem.eql(u8, m.name, name)) return m;
        }
        return null;
    }
};

/// 扫描 `<dir>/*/zilt-mobile-plugin.json` 并装载。
///
/// 目录不存在 → 空 Catalog（不是错误：没装插件是正常状态）。
/// 单个插件解析失败 → 进 `rejected`，不影响其他插件（一个坏清单不该拖垮整组）。
pub fn load(io: std.Io, alloc: std.mem.Allocator, dir_path: []const u8) !Catalog {
    var arena = std.heap.ArenaAllocator.init(alloc);
    errdefer arena.deinit();
    const a = arena.allocator();

    var manifests: std.ArrayListUnmanaged(Manifest) = .empty;
    var rejected: std.ArrayListUnmanaged(Catalog.Rejected) = .empty;
    var skipped: std.ArrayListUnmanaged(Catalog.Rejected) = .empty;

    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch {
        return .{ .arena = arena, .manifests = &.{}, .rejected = &.{} };
    };
    defer dir.close(io);

    var it = dir.iterate();
    // 不能用 `it.next(io) catch null`：迭代中途报错会被当成「遍历结束」，
    // 导致后面的插件目录被静默漏掉（v0.10.6 实跑：只有第一个目录被处理）。
    var iter_err: ?anyerror = null;
    while (true) {
        const maybe = it.next(io) catch |e| {
            iter_err = e;
            break;
        };
        const entry = maybe orelse break;
        if (entry.kind != .directory) {
            const d = a.dupe(u8, entry.name) catch "?";
            const reason = std.fmt.allocPrint(a, "not-a-dir:{s}", .{@tagName(entry.kind)}) catch "OutOfMemory";
            skipped.append(a, .{ .dir = d, .reason = reason }) catch {};
            continue;
        }
        const name_z = entry.name;

        const manifest_path = std.fmt.allocPrint(a, "{s}/{s}/{s}", .{ dir_path, name_z, manifest_file }) catch {
            const d = a.dupe(u8, name_z) catch "?";
            skipped.append(a, .{ .dir = d, .reason = "manifest-path-oom" }) catch {};
            continue;
        };
        const text = std.Io.Dir.cwd().readFileAlloc(io, manifest_path, a, .limited(256 * 1024)) catch |e| {
            const reason = std.fmt.allocPrint(a, "manifest:{s}", .{@errorName(e)}) catch "OutOfMemory";
            const d = a.dupe(u8, name_z) catch "?";
            skipped.append(a, .{ .dir = d, .reason = reason }) catch {};
            continue;
        };
        const m = parse(a, text) catch |e| {
            const reason = std.fmt.allocPrint(a, "{s}", .{@errorName(e)}) catch "OutOfMemory";
            const d = a.dupe(u8, name_z) catch "?";
            rejected.append(a, .{ .dir = d, .reason = reason }) catch {};
            continue;
        };
        // 目录名必须与清单 name 一致：否则前端按 name 拼的模块 URL 会指到别的目录
        if (!std.mem.eql(u8, name_z, m.name)) {
            const reason = "NameMismatch";
            const d = a.dupe(u8, name_z) catch "?";
            rejected.append(a, .{ .dir = d, .reason = reason }) catch {};
            continue;
        }
        manifests.append(a, m) catch {
            const d = a.dupe(u8, name_z) catch "?";
            skipped.append(a, .{ .dir = d, .reason = "append-failed" }) catch {};
            continue;
        };
    }

    if (iter_err) |e| {
        const reason = std.fmt.allocPrint(a, "iterate:{s}", .{@errorName(e)}) catch "OutOfMemory";
        skipped.append(a, .{ .dir = "<dir>", .reason = reason }) catch {};
    }

    return .{
        .arena = arena,
        .manifests = manifests.items,
        .rejected = rejected.items,
        .skipped = skipped.items,
    };
}

// ---------------------------------------------------------------------------
// JS 宿主（注入到移动端页面，与桌面 runtime_js 同一时机：document start）
// ---------------------------------------------------------------------------

/// 宿主 runtime：把「清单声明的插件命令」接到既有 `window.zilt.invoke` 路由上。
///
/// 关键设计（以及它的代价）：
///   - 模块以 **Blob URL 动态 import** 载入，源码由宿主在启动时读好并注入
///     （`bootScript`）。这样两端都不必改资产路由/WebView 拦截器去服务 appData 里的文件，
///     代价是**插件必须在启动时全部载入内存**，且 entry 必须是**自包含单文件**
///     （Blob URL 下相对 import 无法解析）。
///   - 只接受清单里声明的命令与事件名；未声明的一律拒绝（能力面收窄）。
///   - 与页面**同一 JS 上下文**：这里不做隔离，也不宣称隔离（见模块头注释）。
pub const runtime_js =
    \\(function () {
    \\  'use strict';
    \\  if (!window.zilt) return;
    \\  if (window.zilt.mobilePlugins) return; // 幂等
    \\
    \\  var catalog = [];
    \\  var catalogError = null;
    \\  var catalogRawLen = -1;
    \\  var mods = Object.create(null);
    \\  var states = Object.create(null);
    \\  var errors = Object.create(null);
    \\
    \\  function find(name) {
    \\    for (var i = 0; i < catalog.length; i++) if (catalog[i].name === name) return catalog[i];
    \\    return null;
    \\  }
    \\
    \\  function importSource(src) {
    \\    var url;
    \\    try {
    \\      url = URL.createObjectURL(new Blob([src], { type: 'text/javascript' }));
    \\    } catch (e) {
    \\      return Promise.reject(e);
    \\    }
    \\    return import(url).then(
    \\      function (m) { try { URL.revokeObjectURL(url); } catch (e) {} return m; },
    \\      function (e) { try { URL.revokeObjectURL(url); } catch (x) {} throw e; }
    \\    );
    \\  }
    \\
    \\  function ensure(name) {
    \\    if (states[name] === 'ready') return Promise.resolve(mods[name]);
    \\    if (states[name] === 'loading') return Promise.reject(new Error('PluginBusy:' + name));
    \\    var d = find(name);
    \\    if (!d) return Promise.reject(new Error('PluginNotFound:' + name));
    \\    states[name] = 'loading';
    \\    return importSource(d.source).then(function (m) {
    \\      var ns = m && m.default ? m.default : m;
    \\      var cmds = ns && ns.commands;
    \\      if (!cmds || typeof cmds !== 'object') throw new Error('PluginNoCommands:' + name);
    \\      var keys = Object.keys(cmds);
    \\      for (var i = 0; i < keys.length; i++) {
    \\        if (d.commands.indexOf(keys[i]) < 0) throw new Error('UndeclaredCommand:' + name + '.' + keys[i]);
    \\      }
    \\      mods[name] = { cmds: cmds, events: (ns && ns.events) || {} };
    \\      states[name] = 'ready';
    \\      return mods[name];
    \\    }).catch(function (e) {
    \\      states[name] = 'failed';
    \\      errors[name] = String((e && e.message) || e);
    \\      throw e;
    \\    });
    \\  }
    \\
    \\  function invoke(full, args) {
    \\    var s = String(full == null ? '' : full);
    \\    var i = s.indexOf('.');
    \\    if (i <= 0) return Promise.reject(new Error('BadInvokeName'));
    \\    var name = s.slice(0, i), cmd = s.slice(i + 1);
    \\    var d = find(name);
    \\    if (!d) return Promise.reject(new Error('PluginNotFound:' + name));
    \\    if (d.commands.indexOf(cmd) < 0) return Promise.reject(new Error('CommandNotDeclared:' + name + '.' + cmd));
    \\    return ensure(name).then(function (mod) {
    \\      var fn = mod.cmds[cmd];
    \\      if (typeof fn !== 'function') return Promise.reject(new Error('CommandNotFound:' + name + '.' + cmd));
    \\      return Promise.resolve(fn(args === undefined ? {} : args));
    \\    });
    \\  }
    \\
    \\  // 插件事件面：只允许清单声明过的事件名，转成与桌面同名的 pluginEvent
    \\  function emit(name, event, payload) {
    \\    var d = find(name);
    \\    if (!d) throw new Error('PluginNotFound:' + name);
    \\    if ((d.events || []).indexOf(event) < 0) throw new Error('EventNotDeclared:' + name + '.' + event);
    \\    if (typeof window.zilt.emit === 'function') {
    \\      window.zilt.emit('pluginEvent', {
    \\        event: event, plugin: name, payload: payload === undefined ? null : payload
    \\      });
    \\    }
    \\  }
    \\
    \\  function list() {
    \\    return catalog.map(function (d) {
    \\      return {
    \\        name: d.name, version: d.version, description: d.description || '',
    \\        commands: d.commands.slice(), events: (d.events || []).slice(),
    \\        state: states[d.name] || 'idle'
    \\      };
    \\    });
    \\  }
    \\
    \\  window.zilt.mobilePlugins = {
    \\    // 诊断面：注入内容解析失败时不要静默变成空清单
    \\    catalogError: function () { return catalogError; },
    \\    catalogRawLen: function () { return catalogRawLen; },
    \\    list: list,
    \\    preload: function (name) { return ensure(name).then(function () { return true; }); },
    \\    invoke: invoke,
    \\    emit: emit,
    \\    status: function () {
    \\      return catalog.map(function (d) {
    \\        return { name: d.name, state: states[d.name] || 'idle', error: errors[d.name] || null };
    \\      });
    \\    }
    \\  };
    \\
    \\  // 挂到既有 invoke 路由：插件命令优先，其余原样转发（与桌面 `plugin.method` 同名）
    \\  var orig = typeof window.zilt.invoke === 'function' ? window.zilt.invoke : null;
    \\  window.zilt.invoke = function (full, args) {
    \\    var s = String(full == null ? '' : full);
    \\    var i = s.indexOf('.');
    \\    if (i > 0 && find(s.slice(0, i))) return invoke(full, args);
    \\    if (!orig) return Promise.reject(new Error('InvokeUnavailable'));
    \\    return orig.apply(window.zilt, arguments);
    \\  };
    \\
    \\  if (window.__ziltMobilePluginCatalog) {
    \\    // 宿主注入的是**数组字面量**；同时兼容字符串形态（便于将来从别处注入 JSON 文本）。
    \\    // 首版按字符串 JSON.parse，数组被 String() 成 "[object Object]" 直接失败，
    \\    // 于是清单明明在宿主侧装载成功，前端却拿到空 catalog（实跑定位）。
    \\    var raw = window.__ziltMobilePluginCatalog;
    \\    if (Array.isArray(raw)) {
    \\      catalog = raw;
    \\      catalogRawLen = raw.length;
    \\    } else if (typeof raw === 'string') {
    \\      catalogRawLen = raw.length;
    \\      try { catalog = JSON.parse(raw) || []; }
    \\      catch (e) { catalog = []; catalogError = String((e && e.message) || e); }
    \\    } else {
    \\      catalogError = 'unexpected catalog type: ' + typeof raw;
    \\    }
    \\    window.__ziltMobilePluginCatalog = null;
    \\  }
    \\})();
;

/// 单个插件 entry 的源码上限（移动端启动时全量载入，需有硬上限）。
pub const max_source_bytes: usize = 512 * 1024;

/// 生成注入脚本：`catalog 赋值 + runtime_js`。
///
/// `plugin_root` 是 `<appData>/plugins`；目录不存在 → 空清单（不是错误）。
/// 单个插件校验失败或 entry 读不出 → 该插件被跳过并写日志（不静默：不影响其他插件）。
pub fn bootScript(
    io: std.Io,
    alloc: std.mem.Allocator,
    plugin_root: []const u8,
    log: *const fn ([]const u8) void,
) ![]u8 {
    var cat = try load(io, alloc, plugin_root);
    defer cat.deinit();
    for (cat.rejected) |r| {
        logf(alloc, log, "[mobile-plugins] rejected {s}: {s}", .{ r.dir, r.reason });
    }
    for (cat.skipped) |r| {
        logf(alloc, log, "[mobile-plugins] skipped {s}: {s}", .{ r.dir, r.reason });
    }

    // 读各插件 entry 源码；读失败/超限 → 跳过并记日志
    var json_out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer json_out.deinit(alloc);
    try json_out.append(alloc, '[');

    var first = true;
    for (cat.manifests) |m| {
        // path/src 都是本轮的临时缓冲：source 内容已在下面拷进 json_out，可随迭代释放
        const path = try std.fmt.allocPrint(alloc, "{s}/{s}/{s}", .{ plugin_root, m.name, m.entry });
        defer alloc.free(path);
        const src = std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(max_source_bytes)) catch |e| {
            logf(alloc, log, "[mobile-plugins] entry unreadable {s}: {s}", .{ m.name, @errorName(e) });
            continue;
        };
        defer alloc.free(src);
        if (!first) try json_out.append(alloc, ',');
        first = false;

        try json_out.appendSlice(alloc, "{\"name\":");
        try appendJsonString(alloc, &json_out, m.name);
        try json_out.appendSlice(alloc, ",\"version\":");
        try appendJsonString(alloc, &json_out, m.version);
        try json_out.appendSlice(alloc, ",\"description\":");
        try appendJsonString(alloc, &json_out, m.description);
        try json_out.appendSlice(alloc, ",\"commands\":");
        try appendJsonStringArray(alloc, &json_out, m.commands);
        try json_out.appendSlice(alloc, ",\"events\":");
        try appendJsonStringArray(alloc, &json_out, m.events);
        try json_out.appendSlice(alloc, ",\"source\":");
        try appendJsonString(alloc, &json_out, src);
        try json_out.append(alloc, '}');
    }
    try json_out.append(alloc, ']');
    const json = try json_out.toOwnedSlice(alloc);
    defer alloc.free(json);

    return std.fmt.allocPrint(alloc, "window.__ziltMobilePluginCatalog = {s};\n{s}", .{ json, runtime_js });
}

// ---------------------------------------------------------------------------
// helpers
// ---------------------------------------------------------------------------

/// 格式化一条日志并立即释放（log 回调不接管所有权）。
fn logf(alloc: std.mem.Allocator, log: *const fn ([]const u8) void, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(alloc, fmt, args) catch {
        log("[mobile-plugins] log oom");
        return;
    };
    log(msg);
    alloc.free(msg);
}

fn strField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    if (v != .string) return null;
    return v.string;
}

fn strList(alloc: std.mem.Allocator, v: std.json.Value, comptime err: Error) Error!?[]const []const u8 {
    if (v != .array) return null;
    const items = v.array.items;
    const out = try alloc.alloc([]const u8, items.len);
    for (items, 0..) |it, i| {
        if (it != .string) return err;
        out[i] = it.string;
    }
    return out;
}

/// ACL scope 形态：非空、≤200、无控制字符、相对（不以 `/` `\` 开头）、不含 `..` 段。
fn validScope(s: []const u8) bool {
    if (s.len == 0 or s.len > 200) return false;
    if (s[0] == '/' or s[0] == '\\') return false;
    for (s) |c| {
        if (c < 0x20 or c == 0x7f) return false;
    }
    var it = std.mem.splitScalar(u8, s, '/');
    while (it.next()) |seg| {
        if (std.mem.eql(u8, seg, "..")) return false;
    }
    return true;
}

fn appendJsonString(alloc: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), s: []const u8) !void {
    const enc = try std.json.Stringify.valueAlloc(alloc, s, .{});
    defer alloc.free(enc);
    try out.appendSlice(alloc, enc);
}

fn appendJsonStringArray(alloc: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), items: []const []const u8) !void {
    try out.append(alloc, '[');
    for (items, 0..) |it, i| {
        if (i > 0) try out.append(alloc, ',');
        try appendJsonString(alloc, out, it);
    }
    try out.append(alloc, ']');
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

const valid_manifest =
    \\{
    \\  "name": "notes",
    \\  "version": "0.1.0",
    \\  "description": "local notes",
    \\  "entry": "index.js",
    \\  "provides": { "commands": ["list", "add"], "events": ["changed"] },
    \\  "permissions": { "fs": ["appData/notes/**"], "http": ["https://api.example.com/**"] }
    \\}
;

test "mobile_plugins: 合法清单解析" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const m = try parse(a, valid_manifest);
    try testing.expectEqualStrings("notes", m.name);
    try testing.expectEqualStrings("0.1.0", m.version);
    try testing.expectEqualStrings("index.js", m.entry);
    try testing.expectEqual(@as(usize, 2), m.commands.len);
    try testing.expect(m.hasCommand("add"));
    try testing.expect(!m.hasCommand("remove"));
    try testing.expectEqual(@as(usize, 1), m.fs_scopes.len);
    try testing.expectEqual(@as(usize, 1), m.http_scopes.len);
}

test "mobile_plugins: 未知字段拒绝（防漂移）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expectError(error.UnknownField, parse(a,
        \\{"name":"x","version":"1.0.0","entry":"i.js","provides":{"commands":["c"]},"extra":1}
    ));
    // provides 里的未知键同样拒绝
    try testing.expectError(error.UnknownField, parse(a,
        \\{"name":"x","version":"1.0.0","entry":"i.js","provides":{"commands":["c"],"tools":[]}}
    ));
}

test "mobile_plugins: name/version/entry 校验" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expectError(error.InvalidName, parse(a,
        \\{"name":"Bad_Name","version":"1.0.0","entry":"i.js","provides":{"commands":["c"]}}
    ));
    try testing.expectError(error.InvalidVersion, parse(a,
        \\{"name":"ok","version":"1.0","entry":"i.js","provides":{"commands":["c"]}}
    ));
    // entry 逃逸：绝对路径 / 上跳 / 盘符 / 非 JS
    try testing.expectError(error.InvalidEntry, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"../evil.js","provides":{"commands":["c"]}}
    ));
    try testing.expectError(error.InvalidEntry, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"/etc/x.js","provides":{"commands":["c"]}}
    ));
    try testing.expectError(error.InvalidEntry, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"C:/x.js","provides":{"commands":["c"]}}
    ));
    try testing.expectError(error.InvalidEntry, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"index.ts","provides":{"commands":["c"]}}
    ));
}

test "mobile_plugins: 命令必填且不得重复/非法" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expectError(error.EmptyCommands, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"i.js"}
    ));
    try testing.expectError(error.EmptyCommands, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"i.js","provides":{"commands":[]}}
    ));
    try testing.expectError(error.DuplicateCommand, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"i.js","provides":{"commands":["a","a"]}}
    ));
    try testing.expectError(error.InvalidCommand, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"i.js","provides":{"commands":["a b"]}}
    ));
}

test "mobile_plugins: scope 语法与 http 前缀" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // fs scope 不得绝对、不得上跳
    try testing.expectError(error.InvalidScope, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"i.js","provides":{"commands":["c"]},"permissions":{"fs":["/etc/**"]}}
    ));
    try testing.expectError(error.InvalidScope, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"i.js","provides":{"commands":["c"]},"permissions":{"fs":["appData/../../x"]}}
    ));
    // http scope 必须 http(s) 前缀
    try testing.expectError(error.InvalidScope, parse(a,
        \\{"name":"ok","version":"1.0.0","entry":"i.js","provides":{"commands":["c"]},"permissions":{"http":["ftp://x/**"]}}
    ));
}

test "mobile_plugins: aclPatterns 生成 kind 前缀" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const m = try parse(a, valid_manifest);
    const pats = try aclPatterns(a, m);
    try testing.expectEqual(@as(usize, 2), pats.len);
    try testing.expectEqualStrings("fs:appData/notes/**", pats[0]);
    try testing.expectEqualStrings("http:https://api.example.com/**", pats[1]);
}

test "mobile_plugins: descriptorJson 形状与 module URL" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const m = try parse(a, valid_manifest);
    const json = try descriptorJson(a, &.{m}, "zilt://app/plugins");
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json, .{});
    const arr = parsed.value.array;
    try testing.expectEqual(@as(usize, 1), arr.items.len);
    const o = arr.items[0].object;
    try testing.expectEqualStrings("notes", o.get("name").?.string);
    try testing.expectEqualStrings("zilt://app/plugins/notes/index.js", o.get("module").?.string);
    try testing.expectEqual(@as(usize, 2), o.get("commands").?.array.items.len);
}

test "mobile_plugins: splitInvokeName 校验两侧形态" {
    const ok = splitInvokeName("notes.add").?;
    try testing.expectEqualStrings("notes", ok.plugin);
    try testing.expectEqualStrings("add", ok.command);

    try testing.expect(splitInvokeName("notes") == null);
    try testing.expect(splitInvokeName("Notes.add") == null); // 大写插件名
    try testing.expect(splitInvokeName("notes.") == null);
    try testing.expect(splitInvokeName(".add") == null);
    try testing.expect(splitInvokeName("notes.a b") == null);
}

// ---------------------------------------------------------------------------
// bootScript 集成：真实目录 + 好/坏清单混合
// ---------------------------------------------------------------------------

var test_log_buf: [8][160]u8 = undefined;
var test_log_len: [8]usize = undefined;
var test_log_n: usize = 0;

fn testLog(msg: []const u8) void {
    if (test_log_n >= test_log_buf.len) return;
    const n = @min(msg.len, test_log_buf[test_log_n].len);
    @memcpy(test_log_buf[test_log_n][0..n], msg[0..n]);
    test_log_len[test_log_n] = n;
    test_log_n += 1;
}

test "mobile_plugins: bootScript 生成 catalog + runtime，坏清单被跳过并记日志" {
    const a = testing.allocator;
    var threaded: std.Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();

    const root = ".zig-cache/mobile-plugins-test";
    std.Io.Dir.cwd().deleteTree(io, root) catch {};
    try std.Io.Dir.cwd().createDirPath(io, root);

    const write = struct {
        fn f(i: std.Io, path: []const u8, data: []const u8) !void {
            if (std.fs.path.dirname(path)) |d| std.Io.Dir.cwd().createDirPath(i, d) catch {};
            try std.Io.Dir.cwd().writeFile(i, .{ .sub_path = path, .data = data });
        }
    }.f;

    try write(io, root ++ "/notes/zilt-mobile-plugin.json",
        \\{"name":"notes","version":"0.1.0","entry":"index.js",
        \\ "provides":{"commands":["list"]},"permissions":{"fs":["appData/notes/**"]}}
    );
    try write(io, root ++ "/notes/index.js", "export const commands = { list: function () { return []; } };");

    // 坏清单：未知字段 → 整个插件被拒绝，但不得影响 notes
    try write(io, root ++ "/broken/zilt-mobile-plugin.json",
        \\{"name":"broken","version":"0.1.0","entry":"i.js","provides":{"commands":["x"]},"nope":1}
    );
    // 目录名与清单 name 不一致 → 拒绝（前端按 name 拼路径会指错目录）
    try write(io, root ++ "/mismatch/zilt-mobile-plugin.json",
        \\{"name":"other","version":"0.1.0","entry":"i.js","provides":{"commands":["x"]}}
    );
    // entry 缺失 → 跳过（entry 读不出）
    try write(io, root ++ "/noentry/zilt-mobile-plugin.json",
        \\{"name":"noentry","version":"0.1.0","entry":"missing.js","provides":{"commands":["x"]}}
    );

    test_log_n = 0;
    const script = try bootScript(io, a, root, testLog);
    defer a.free(script);

    // 1. 注入内容：catalog 赋值 + runtime
    try testing.expect(std.mem.indexOf(u8, script, "window.__ziltMobilePluginCatalog = [") != null);
    try testing.expect(std.mem.indexOf(u8, script, "window.zilt.mobilePlugins") != null);
    try testing.expect(std.mem.indexOf(u8, script, "window.zilt.invoke") != null);

    // 2. notes 进去了，且带源码与声明的命令
    try testing.expect(std.mem.indexOf(u8, script, "\"name\":\"notes\"") != null);
    try testing.expect(std.mem.indexOf(u8, script, "export const commands") != null);
    try testing.expect(std.mem.indexOf(u8, script, "\"commands\":[\"list\"]") != null);

    // 3. 三个坏插件都不在 catalog 里
    try testing.expect(std.mem.indexOf(u8, script, "\"name\":\"broken\"") == null);
    try testing.expect(std.mem.indexOf(u8, script, "\"name\":\"other\"") == null);
    try testing.expect(std.mem.indexOf(u8, script, "\"name\":\"noentry\"") == null);

    // 4. 每个被拒/被跳过的插件都留下了日志（不静默丢弃）
    try testing.expect(test_log_n >= 3);

    std.Io.Dir.cwd().deleteTree(io, root) catch {};
}

test "mobile_plugins: 插件目录不存在 → 空 catalog（不是错误）" {
    const a = testing.allocator;
    var threaded: std.Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();

    test_log_n = 0;
    const script = try bootScript(io, a, ".zig-cache/no-such-mobile-plugins", testLog);
    defer a.free(script);
    try testing.expect(std.mem.indexOf(u8, script, "window.__ziltMobilePluginCatalog = [];") != null);
    try testing.expectEqual(@as(usize, 0), test_log_n);
}
