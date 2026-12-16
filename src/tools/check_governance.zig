//! v0.11.6：1.0 治理自动校验（`zig build check-governance`）。
//!
//! 单一来源：`src/zilt/governance.zig`（冻结面清单 + 弃用矩阵）与真实源码：
//!   - `interface.zig` 的 `Capability` 枚举 → `docs/API_FREEZE.md` 必须逐项登记；
//!   - `ipc.runtime_js` 提取 `window.zilt` 顶层键 → 必须与 `frozen_runtime_api` 双向一致，
//!     `docs/API_FREEZE.md` 逐项出现（新增 runtime API 未登记 → 红）；
//!   - `src/tools/cli.zig` 提取顶层 `eql(u8, cmd, ...)` → 必须与 `frozen_cli_commands` 双向一致；
//!   - WML 属性在 runtime 源码出现、插件 manifest 字段在 `plugin_manifest.zig` 出现、
//!     反向 RPC 名在 `plugin_host.zig` 出现；
//!   - 弃用矩阵：`governance.validateDeprecations`（≥2 minor / 唯一 / 非空）+
//!     `docs/DEPRECATIONS.md` 逐项包含；
//!   - 治理/安全文档存在且含关键声明（外部审计未执行、CVE 流程）。
//!
//! 校验逻辑为纯文本函数；单测对真实文档做「删 API 名 / 删弃用条目 → 报错」验证。

const std = @import("std");
const zilt = @import("zilt");
const gov = zilt.governance;
const iface = zilt.platform_interface;

const Allocator = std.mem.Allocator;
const Errors = std.ArrayListUnmanaged([]const u8);

fn addError(alloc: Allocator, errors: *Errors, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(alloc, fmt, args) catch return;
    errors.append(alloc, msg) catch alloc.free(msg);
}

fn containsBacktickToken(alloc: Allocator, text: []const u8, token: []const u8) bool {
    const pat = std.fmt.allocPrint(alloc, "`{s}`", .{token}) catch return false;
    defer alloc.free(pat);
    return std.mem.indexOf(u8, text, pat) != null;
}

fn containsString(list: []const []const u8, needle: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }
    return false;
}

fn appendUnique(list: *std.ArrayListUnmanaged([]const u8), alloc: Allocator, item: []const u8) void {
    if (item.len == 0 or containsString(list.items, item)) return;
    list.append(alloc, item) catch {};
}

/// 从真实 runtime JS 提取 `window.zilt = { ... }` 的顶层成员名（4 空格缩进键），
/// 并把动态挂载的 `inspector` 计入冻结面。
pub fn extractRuntimeKeys(alloc: Allocator, runtime_js: []const u8) std.ArrayListUnmanaged([]const u8) {
    var keys: std.ArrayListUnmanaged([]const u8) = .empty;
    const marker = "window.zilt = {";
    const at = std.mem.indexOf(u8, runtime_js, marker) orelse return keys;
    var lines = std.mem.splitScalar(u8, runtime_js[at + marker.len ..], '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "  };") or std.mem.startsWith(u8, line, "};")) break;
        if (line.len < 6 or !std.mem.startsWith(u8, line, "    ")) continue;
        if (line[4] == ' ' or line[4] == '\t') continue;
        var j: usize = 4;
        if (!(std.ascii.isAlphabetic(line[j]) or line[j] == '_' or line[j] == '$')) continue;
        j += 1;
        while (j < line.len and (std.ascii.isAlphanumeric(line[j]) or line[j] == '_' or line[j] == '$')) j += 1;
        var k = j;
        while (k < line.len and (line[k] == ' ' or line[k] == '\t')) k += 1;
        if (k >= line.len or line[k] != ':') continue;
        appendUnique(&keys, alloc, line[4..j]);
    }
    if (std.mem.indexOf(u8, runtime_js, "window.zilt.inspector = (") != null) {
        appendUnique(&keys, alloc, "inspector");
    }
    return keys;
}

/// 从 `cli.zig` 提取顶层子命令（`eql(u8, cmd, "name")`，过滤 `-` 开头别名）。
pub fn extractCliCommands(alloc: Allocator, source: []const u8) std.ArrayListUnmanaged([]const u8) {
    var cmds: std.ArrayListUnmanaged([]const u8) = .empty;
    const needle = "eql(u8, cmd, \"";
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, source, pos, needle)) |at| {
        const start = at + needle.len;
        const end = std.mem.indexOfScalarPos(u8, source, start, '"') orelse break;
        const name = source[start..end];
        if (name.len > 0 and name[0] != '-') appendUnique(&cmds, alloc, name);
        pos = end + 1;
    }
    return cmds;
}

fn checkFrozenSet(
    alloc: Allocator,
    errors: *Errors,
    label: []const u8,
    doc: []const u8,
    frozen: []const []const u8,
    actual: []const []const u8,
) void {
    for (frozen) |name| {
        if (!containsBacktickToken(alloc, doc, name)) {
            addError(alloc, errors, "API_FREEZE.md 缺少冻结面登记：{s} `{s}`", .{ label, name });
        }
        if (!containsString(actual, name)) {
            addError(alloc, errors, "{s}：冻结清单项在源码中不存在 `{s}`", .{ label, name });
        }
    }
    for (actual) |name| {
        if (!containsString(frozen, name)) {
            addError(alloc, errors, "{s}：源码公开面 `{s}` 未登记到 governance/API_FREEZE.md", .{ label, name });
        }
    }
}

/// 冻结清单文本校验（API_FREEZE.md + 源码提取结果）。
pub fn checkApiFreeze(
    alloc: Allocator,
    api_doc: []const u8,
    runtime_js: []const u8,
    cli_src: []const u8,
    plugin_manifest_src: []const u8,
    plugin_host_src: []const u8,
    errors: *Errors,
) void {
    if (std.mem.indexOf(u8, api_doc, gov.freeze_target) == null) {
        addError(alloc, errors, "API_FREEZE.md 缺少冻结目标版本 {s}", .{gov.freeze_target});
    }

    // 能力枚举（77 项，唯一来源 interface.zig）
    inline for (@typeInfo(iface.Capability).@"enum".field_names) |name| {
        if (!containsBacktickToken(alloc, api_doc, name)) {
            addError(alloc, errors, "API_FREEZE.md 缺少能力枚举 `{s}`", .{name});
        }
    }

    const runtime_keys = extractRuntimeKeys(alloc, runtime_js);
    checkFrozenSet(alloc, errors, "runtime", api_doc, &gov.frozen_runtime_api, runtime_keys.items);

    const cli_cmds = extractCliCommands(alloc, cli_src);
    checkFrozenSet(alloc, errors, "cli", api_doc, &gov.frozen_cli_commands, cli_cmds.items);

    // WML 属性必须在真实 runtime JS 中存在（冻结的不是空名单）
    for (gov.frozen_wml_attributes) |attr| {
        if (std.mem.indexOf(u8, runtime_js, attr) == null) {
            addError(alloc, errors, "wml：冻结属性在 runtime JS 中不存在 `{s}`", .{attr});
        }
        if (!containsBacktickToken(alloc, api_doc, attr)) {
            addError(alloc, errors, "API_FREEZE.md 缺少 WML 属性 `{s}`", .{attr});
        }
    }

    // 插件 manifest v2 字段（plugin_manifest.zig 的 known_fields 源码中必须存在）
    for (gov.frozen_plugin_manifest_fields) |field| {
        const pat = std.fmt.allocPrint(alloc, "\"{s}\"", .{field}) catch continue;
        defer alloc.free(pat);
        if (std.mem.indexOf(u8, plugin_manifest_src, pat) == null) {
            addError(alloc, errors, "plugin manifest：冻结字段在 plugin_manifest.zig 中不存在 `{s}`", .{field});
        }
        if (!containsBacktickToken(alloc, api_doc, field)) {
            addError(alloc, errors, "API_FREEZE.md 缺少插件 manifest 字段 `{s}`", .{field});
        }
    }

    // 插件反向 RPC 方法名
    for (gov.frozen_plugin_rpc) |rpc| {
        const pat = std.fmt.allocPrint(alloc, "\"{s}\"", .{rpc}) catch continue;
        defer alloc.free(pat);
        if (std.mem.indexOf(u8, plugin_host_src, pat) == null) {
            addError(alloc, errors, "plugin rpc：冻结方法在 plugin_host.zig 中不存在 `{s}`", .{rpc});
        }
        if (!containsBacktickToken(alloc, api_doc, rpc)) {
            addError(alloc, errors, "API_FREEZE.md 缺少插件 RPC `{s}`", .{rpc});
        }
    }
}

/// 弃用矩阵校验：规则（≥2 minor）+ 文档逐项一致。
pub fn checkDeprecations(alloc: Allocator, dep_doc: []const u8, errors: *Errors) void {
    gov.validateDeprecations(&gov.deprecations) catch |err| {
        addError(alloc, errors, "DEPRECATIONS 矩阵规则校验失败：{s}", .{@errorName(err)});
    };
    for (gov.deprecations) |d| {
        const fields = [_]struct { name: []const u8, value: []const u8 }{
            .{ .name = "编号", .value = d.id },
            .{ .name = "被弃用面", .value = d.surface },
            .{ .name = "宣告版本", .value = d.since },
            .{ .name = "最早移除版本", .value = d.removal_not_before },
            .{ .name = "替代面", .value = d.replacement },
        };
        for (fields) |f| {
            if (std.mem.indexOf(u8, dep_doc, f.value) == null) {
                addError(alloc, errors, "DEPRECATIONS.md 缺少 {s} 的{s} `{s}`", .{ d.id, f.name, f.value });
            }
        }
    }
}

/// 治理/安全文档归档检查（关键声明必须存在，防「只建空文件」）。
pub fn checkArchiveDocs(
    alloc: Allocator,
    gov_doc: []const u8,
    security_doc: []const u8,
    audit_doc: []const u8,
    errors: *Errors,
) void {
    const gov_checks = [_][]const u8{ "2 个 minor", "check-governance", "API_FREEZE.md", "DEPRECATIONS.md" };
    for (gov_checks) |k| {
        if (std.mem.indexOf(u8, gov_doc, k) == null) addError(alloc, errors, "GOVERNANCE.md 缺少关键声明：{s}", .{k});
    }
    const sec_checks = [_][]const u8{ "GitHub", "CVE", "advisories", "支持版本" };
    for (sec_checks) |k| {
        if (std.mem.indexOf(u8, security_doc, k) == null) addError(alloc, errors, "SECURITY.md 缺少关键声明：{s}", .{k});
    }
    const audit_checks = [_][]const u8{ "未执行", "R-7", "内部安全自查", "CVE" };
    for (audit_checks) |k| {
        if (std.mem.indexOf(u8, audit_doc, k) == null) addError(alloc, errors, "审计报告缺少关键声明：{s}", .{k});
    }
}

fn reportErrors(errors: []const []const u8) void {
    if (errors.len == 0) return;
    std.debug.print("check-governance: 发现 {d} 处治理/冻结清单漂移：\n", .{errors.len});
    for (errors) |e| std.debug.print("  - {s}\n", .{e});
}

const Runtime = struct {
    api_doc: []u8,
    dep_doc: []u8,
    gov_doc: []u8,
    security_doc: []u8,
    audit_doc: []u8,
    cli_src: []u8,
    plugin_manifest_src: []u8,
    plugin_host_src: []u8,
};

fn readAll(io: std.Io, alloc: Allocator, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(8 << 20));
}

fn loadFiles(io: std.Io, alloc: Allocator) !Runtime {
    return .{
        .api_doc = try readAll(io, alloc, "docs/API_FREEZE.md"),
        .dep_doc = try readAll(io, alloc, "docs/DEPRECATIONS.md"),
        .gov_doc = try readAll(io, alloc, "docs/GOVERNANCE.md"),
        .security_doc = try readAll(io, alloc, "SECURITY.md"),
        .audit_doc = try readAll(io, alloc, "docs/security/AUDIT-2026-12.md"),
        .cli_src = try readAll(io, alloc, "src/tools/cli.zig"),
        .plugin_manifest_src = try readAll(io, alloc, "src/zilt/plugin_manifest.zig"),
        .plugin_host_src = try readAll(io, alloc, "src/zilt/plugin_host.zig"),
    };
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var threaded: std.Io.Threaded = .init(alloc, .{});
    const io = threaded.io();

    const files = loadFiles(io, alloc) catch |err| {
        std.debug.print("check-governance: 读取治理文档/源码失败：{s}\n", .{@errorName(err)});
        std.process.exit(1);
    };

    var errors: Errors = .empty;
    checkApiFreeze(alloc, files.api_doc, zilt.ipc.runtime_js, files.cli_src, files.plugin_manifest_src, files.plugin_host_src, &errors);
    checkDeprecations(alloc, files.dep_doc, &errors);
    checkArchiveDocs(alloc, files.gov_doc, files.security_doc, files.audit_doc, &errors);

    if (errors.items.len != 0) {
        reportErrors(errors.items);
        std.process.exit(1);
    }
    std.debug.print(
        "check-governance: OK — 冻结目标 {s}；能力 {d} 项 / runtime 顶层 {d} / CLI {d} / WML {d} / 插件字段 {d} / RPC {d}；弃用矩阵 {d} 项（窗口 ≥{d} minor）；SECURITY.md + 审计报告已归档\n",
        .{
            gov.freeze_target,
            @typeInfo(iface.Capability).@"enum".field_names.len,
            gov.frozen_runtime_api.len,
            gov.frozen_cli_commands.len,
            gov.frozen_wml_attributes.len,
            gov.frozen_plugin_manifest_fields.len,
            gov.frozen_plugin_rpc.len,
            gov.deprecations.len,
            gov.min_deprecation_minors,
        },
    );
}

const testing = std.testing;

fn loadRuntime() !struct { files: Runtime, alloc: Allocator, arena: *std.heap.ArenaAllocator } {
    const arena = try testing.allocator.create(std.heap.ArenaAllocator);
    arena.* = std.heap.ArenaAllocator.init(testing.allocator);
    const alloc = arena.allocator();
    const files = try loadFiles(testing.io, alloc);
    return .{ .files = files, .alloc = alloc, .arena = arena };
}

test "v0.11.6: 治理文档 / 冻结清单 / 弃用矩阵一致" {
    var loaded = try loadRuntime();
    defer {
        loaded.arena.deinit();
        testing.allocator.destroy(loaded.arena);
    }
    const f = loaded.files;
    var errors: Errors = .empty;
    checkApiFreeze(loaded.alloc, f.api_doc, zilt.ipc.runtime_js, f.cli_src, f.plugin_manifest_src, f.plugin_host_src, &errors);
    checkDeprecations(loaded.alloc, f.dep_doc, &errors);
    checkArchiveDocs(loaded.alloc, f.gov_doc, f.security_doc, f.audit_doc, &errors);
    if (errors.items.len != 0) {
        for (errors.items) |e| std.debug.print("governance drift: {s}\n", .{e});
        return error.GovernanceDrift;
    }
}

test "v0.11.6: runtime 顶层提取（忽略嵌套键 + 计入 inspector）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const sample =
        "(() => {\n" ++
        "  window.zilt = {\n" ++
        "    version: '1.0.0',\n" ++
        "    invoke: (m) => m,\n" ++
        "    webview: {\n" ++
        "      eval: () => {},\n" ++
        "      nested: { deep: 1 },\n" ++
        "    },\n" ++
        "    sql: { query: () => {} },\n" ++
        "  };\n" ++
        "  window.zilt.inspector = (function ziltInspector() {})(window.zilt);\n" ++
        "})();\n";
    const keys = extractRuntimeKeys(alloc, sample);
    const expected = [_][]const u8{ "version", "invoke", "webview", "sql", "inspector" };
    try testing.expectEqual(expected.len, keys.items.len);
    for (expected) |e| try testing.expect(containsString(keys.items, e));
    try testing.expect(!containsString(keys.items, "eval"));
    try testing.expect(!containsString(keys.items, "nested"));
}

test "v0.11.6: CLI 顶层命令提取（过滤别名、去重）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const sample =
        "if (eql(u8, cmd, \"version\") or eql(u8, cmd, \"--version\") or eql(u8, cmd, \"-v\")) {}\n" ++
        "if (eql(u8, cmd, \"shot\")) {}\n" ++
        "if (eql(u8, cmd, \"help\") or eql(u8, cmd, \"--help\")) {}\n" ++
        "if (eql(u8, cmd, \"shot\")) {}\n";
    const cmds = extractCliCommands(alloc, sample);
    try testing.expectEqual(@as(usize, 3), cmds.items.len);
    try testing.expect(containsString(cmds.items, "version"));
    try testing.expect(containsString(cmds.items, "shot"));
    try testing.expect(containsString(cmds.items, "help"));
    try testing.expect(!containsString(cmds.items, "--version"));
}

test "v0.11.6: 故意删掉 API_FREEZE 的 runtime 名 → 校验报错" {
    var loaded = try loadRuntime();
    defer {
        loaded.arena.deinit();
        testing.allocator.destroy(loaded.arena);
    }
    const f = loaded.files;
    const mutated = try loaded.alloc.dupe(u8, f.api_doc);
    const at = std.mem.indexOf(u8, mutated, "`opener`") orelse return error.TestUnexpectedResult;
    mutated[at + 1] = 'x'; // `opener` → `xpener`

    var errors: Errors = .empty;
    checkApiFreeze(loaded.alloc, mutated, zilt.ipc.runtime_js, f.cli_src, f.plugin_manifest_src, f.plugin_host_src, &errors);
    try testing.expect(errors.items.len > 0);
    var hit = false;
    for (errors.items) |e| {
        if (std.mem.indexOf(u8, e, "opener") != null) hit = true;
    }
    try testing.expect(hit);
}

test "v0.11.6: 故意删掉弃用矩阵条目 → 校验报错" {
    var loaded = try loadRuntime();
    defer {
        loaded.arena.deinit();
        testing.allocator.destroy(loaded.arena);
    }
    const f = loaded.files;
    const mutated = try loaded.alloc.dupe(u8, f.dep_doc);
    // 把第一个 DEP-001 替换成 DEP-XXX（保留字段值但编号对不上）
    const at = std.mem.indexOf(u8, mutated, "DEP-001") orelse return error.TestUnexpectedResult;
    @memcpy(mutated[at .. at + "DEP-001".len], "DEP-XXX");

    var errors: Errors = .empty;
    checkDeprecations(loaded.alloc, mutated, &errors);
    try testing.expect(errors.items.len > 0);
    var hit = false;
    for (errors.items) |e| {
        if (std.mem.indexOf(u8, e, "DEP-001") != null) hit = true;
    }
    try testing.expect(hit);
}

test "v0.11.6: 审计报告缺外部审计声明/安全策略关键字 → 校验报错" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var errors: Errors = .empty;
    checkArchiveDocs(alloc, "无关键字", "无关键字", "无关键字", &errors);
    try testing.expect(errors.items.len >= 3);
    try testing.expectEqual(@as(usize, 4 + 4 + 4), errors.items.len);
}
