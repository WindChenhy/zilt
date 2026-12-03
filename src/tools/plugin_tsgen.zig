//! v0.7.8-b：插件 TS 绑定生成（DESIGN_v0.7.7-v0.8 §2.2）。
//!
//! 输入：插件目录的 `zilt-plugin.json`（`provides.commands/events` 的 schema 元素）。
//! 输出：`frontend/bindings/plugins/<name>.ts` + `index.ts`。
//!
//! 支持的 JSON Schema 子集（只做类型映射，不做校验）：
//!   `object/properties/required`、`string`、`number`/`integer`、`boolean`、
//!   `array/items`、`enum`、`nullable`（→ `| null`）。
//! 未识别的关键字忽略；无法映射的 schema → `unknown`（不阻塞生成）。
//!
//! 确定性：插件名/命令名/属性名排序；同一 manifest 生成字节一致（单测锁定）。

const std = @import("std");
const plugin_manifest = @import("zilt").plugin_manifest;

pub const File = struct {
    /// 相对 `frontend/bindings/plugins/` 的文件名
    name: []const u8,
    content: []const u8,
};

pub const Output = struct {
    files: []const File,
    index: []const u8,
};

pub const Error = error{
    InvalidJson,
    OutOfMemory,
};

/// 生成全部插件绑定 + index.ts（递归扫描 plugins 根；跳过 .git / node_modules）。
pub fn generate(alloc: std.mem.Allocator, io: std.Io, plugins_root: []const u8) Error!Output {
    var files: std.ArrayListUnmanaged(File) = .empty;

    var paths: std.ArrayListUnmanaged([]const u8) = .empty;
    try collectManifestPaths(alloc, io, plugins_root, &paths, 0);
    // 目录遍历顺序不保证确定：按路径排序后再按 manifest 名去重（先到先得）。
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);

    var seen = std.StringHashMapUnmanaged(void){};
    for (paths.items) |path| {
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(1 << 20)) catch continue;
        const m = plugin_manifest.parse(alloc, text) catch continue;
        const entry = seen.getOrPut(alloc, m.name) catch return error.OutOfMemory;
        if (entry.found_existing) continue;
        const body = try renderPlugin(alloc, m);
        const fname = std.fmt.allocPrint(alloc, "{s}.ts", .{m.name}) catch return error.OutOfMemory;
        files.append(alloc, .{ .name = fname, .content = body }) catch return error.OutOfMemory;
    }

    // 按插件名排序（与目录遍历顺序无关）
    std.mem.sort(File, files.items, {}, struct {
        fn lt(_: void, a: File, b: File) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lt);

    var mods: std.ArrayListUnmanaged(ModEntry) = .empty;
    for (files.items) |f| {
        const base = f.name[0 .. f.name.len - 3];
        mods.append(alloc, .{ .file = base, .ident = try camelAlloc(alloc, base) }) catch return error.OutOfMemory;
    }
    return .{ .files = files.items, .index = try renderIndex(alloc, mods.items) };
}

fn collectManifestPaths(
    alloc: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    out: *std.ArrayListUnmanaged([]const u8),
    depth: u8,
) Error!void {
    if (depth > 8) return;
    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        switch (entry.kind) {
            .directory => {
                if (std.mem.eql(u8, entry.name, ".git") or std.mem.eql(u8, entry.name, "node_modules")) continue;
                const sub = std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, entry.name }) catch return error.OutOfMemory;
                try collectManifestPaths(alloc, io, sub, out, depth + 1);
            },
            .file => {
                if (!std.mem.eql(u8, entry.name, "zilt-plugin.json")) continue;
                const path = std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, entry.name }) catch return error.OutOfMemory;
                out.append(alloc, path) catch return error.OutOfMemory;
            },
            else => {},
        }
    }
}

const ModEntry = struct { file: []const u8, ident: []const u8 };

fn renderIndex(alloc: std.mem.Allocator, mods: []const ModEntry) Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    const w = &out.writer;
    w.writeAll(
        \\// 由 `zig build gen` 生成——不要手改。
        \\// 插件绑定：每个插件一个模块，`index.ts` 汇总。
        \\
    ) catch return error.OutOfMemory;
    for (mods) |m| {
        w.print("export * as {s} from \"./{s}.js\";\n", .{ m.ident, m.file }) catch return error.OutOfMemory;
    }
    if (mods.len > 0) {
        w.writeAll("\n// 每个插件的事件名联合（类型级）\n") catch return error.OutOfMemory;
        for (mods) |m| {
            const up = try upperFirst(alloc, m.ident);
            w.print("export type {s}Events = import(\"./{s}.js\").EventName;\n", .{ up, m.file }) catch return error.OutOfMemory;
        }
    }
    return out.toOwnedSlice() catch error.OutOfMemory;
}

/// 单插件 TS 模块：命令函数 + 事件名联合。
fn renderPlugin(alloc: std.mem.Allocator, m: plugin_manifest.Manifest) Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    const w = &out.writer;

    w.print(
        \\// 由 `zig build gen` 生成——不要手改。
        \\// 插件 {s} v{s}（命令经 `window.zilt.invoke('<名字>.<命令>')` 路由）
        \\type ZiltInvoke = (method: string, args?: unknown) => Promise<unknown>;
        \\function ziltInvoke(method: string, args?: unknown): Promise<unknown> {{
        \\  return (globalThis as unknown as {{ zilt: {{ invoke: ZiltInvoke }} }}).zilt.invoke(method, args);
        \\}}
        \\
        \\
    , .{ m.name, m.version }) catch return error.OutOfMemory;

    // 命令：按名排序（manifest 顺序无关）
    const specs = alloc.dupe(plugin_manifest.CommandSpec, m.command_specs) catch return error.OutOfMemory;
    std.mem.sort(plugin_manifest.CommandSpec, specs, {}, struct {
        fn lt(_: void, a: plugin_manifest.CommandSpec, b: plugin_manifest.CommandSpec) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lt);

    for (specs) |sp| {
        const in_ty = if (sp.input) |s| try schemaToTs(alloc, s) else "void";
        const out_ty = if (sp.output) |s| try schemaToTs(alloc, s) else "unknown";
        const fn_name = try safeIdent(alloc, try camelAlloc(alloc, sp.name));
        w.print("export function {s}(args: {s}): Promise<{s}> {{\n", .{ fn_name, in_ty, out_ty }) catch return error.OutOfMemory;
        if (std.mem.eql(u8, in_ty, "void")) {
            w.print("  return ziltInvoke(\"{s}.{s}\") as Promise<{s}>;\n", .{ m.name, sp.name, out_ty }) catch return error.OutOfMemory;
        } else {
            w.print("  return ziltInvoke(\"{s}.{s}\", args) as Promise<{s}>;\n", .{ m.name, sp.name, out_ty }) catch return error.OutOfMemory;
        }
        w.writeAll("}\n\n") catch return error.OutOfMemory;
    }

    // 事件
    const evs = alloc.dupe(plugin_manifest.EventSpec, m.event_specs) catch return error.OutOfMemory;
    std.mem.sort(plugin_manifest.EventSpec, evs, {}, struct {
        fn lt(_: void, a: plugin_manifest.EventSpec, b: plugin_manifest.EventSpec) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lt);
    if (evs.len == 0) {
        w.writeAll("export type EventName = never;\n") catch return error.OutOfMemory;
    } else {
        w.writeAll("export type EventName =\n") catch return error.OutOfMemory;
        for (evs, 0..) |ev, i| {
            w.print("  | \"{s}\"{s}\n", .{ ev.name, if (i + 1 == evs.len) ";" else "" }) catch return error.OutOfMemory;
        }
        w.writeAll("\nexport interface EventPayloads {\n") catch return error.OutOfMemory;
        for (evs) |ev| {
            const ty = if (ev.payload) |s| try schemaToTs(alloc, s) else "unknown";
            w.print("  \"{s}\": {s};\n", .{ ev.name, ty }) catch return error.OutOfMemory;
        }
        w.writeAll("}\n") catch return error.OutOfMemory;
    }
    return out.toOwnedSlice() catch error.OutOfMemory;
}

/// `pilot-store` → `pilotStore`（TS 标识符/命名空间友好）。
fn camelAlloc(alloc: std.mem.Allocator, name: []const u8) Error![]const u8 {
    if (std.mem.indexOfAny(u8, name, "-_") == null) return name;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    var upper_next = false;
    for (name) |c| {
        if (c == '-' or c == '_') {
            upper_next = true;
            continue;
        }
        if (upper_next) {
            out.append(alloc, std.ascii.toUpper(c)) catch return error.OutOfMemory;
            upper_next = false;
        } else {
            out.append(alloc, c) catch return error.OutOfMemory;
        }
    }
    return out.items;
}

/// JSON Schema 子集 → TS 类型文本。
pub fn schemaToTs(alloc: std.mem.Allocator, schema_json: []const u8) Error![]const u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, schema_json, .{}) catch return error.InvalidJson;
    defer parsed.deinit();
    return tsOf(alloc, parsed.value, 0);
}

fn tsOf(alloc: std.mem.Allocator, v: std.json.Value, depth: usize) Error![]const u8 {
    if (depth > 12) return "unknown"; // 防病态嵌套
    if (v != .object) return "unknown";
    const o = v.object;

    // nullable → 联合
    var nullable = false;
    if (o.get("nullable")) |nv| {
        if (nv == .bool) nullable = nv.bool;
    }
    const base = try tsOfNonNullable(alloc, o, depth);
    if (!nullable) return base;
    return std.fmt.allocPrint(alloc, "{s} | null", .{base}) catch error.OutOfMemory;
}

fn tsOfNonNullable(alloc: std.mem.Allocator, o: std.json.ObjectMap, depth: usize) Error![]const u8 {
    // enum（字符串字面量联合）
    if (o.get("enum")) |ev| {
        if (ev == .array and ev.array.items.len > 0) {
            var out: std.Io.Writer.Allocating = .init(alloc);
            errdefer out.deinit();
            const w = &out.writer;
            for (ev.array.items, 0..) |item, i| {
                if (i != 0) w.writeAll(" | ") catch return error.OutOfMemory;
                switch (item) {
                    .string => |s| w.print("\"{s}\"", .{s}) catch return error.OutOfMemory,
                    .integer => |n| w.print("{d}", .{n}) catch return error.OutOfMemory,
                    .bool => |b| w.print("{s}", .{if (b) "true" else "false"}) catch return error.OutOfMemory,
                    else => w.writeAll("unknown") catch return error.OutOfMemory,
                }
            }
            return out.toOwnedSlice() catch error.OutOfMemory;
        }
    }

    const t = if (o.get("type")) |tv| (if (tv == .string) tv.string else "") else "";
    if (std.mem.eql(u8, t, "string")) return "string";
    if (std.mem.eql(u8, t, "number") or std.mem.eql(u8, t, "integer")) return "number";
    if (std.mem.eql(u8, t, "boolean")) return "boolean";
    if (std.mem.eql(u8, t, "null")) return "null";
    if (std.mem.eql(u8, t, "array")) {
        if (o.get("items")) |iv| {
            const inner = try tsOf(alloc, iv, depth + 1);
            return std.fmt.allocPrint(alloc, "{s}[]", .{inner}) catch error.OutOfMemory;
        }
        return "unknown[]";
    }
    if (std.mem.eql(u8, t, "object") or o.get("properties") != null) {
        var out: std.Io.Writer.Allocating = .init(alloc);
        errdefer out.deinit();
        const w = &out.writer;
        w.writeAll("{ ") catch return error.OutOfMemory;
        if (o.get("properties")) |pv| {
            if (pv == .object) {
                // 属性名排序（确定性）
                var keys: std.ArrayListUnmanaged([]const u8) = .empty;
                defer keys.deinit(alloc);
                var it = pv.object.iterator();
                while (it.next()) |kv| keys.append(alloc, kv.key_ptr.*) catch return error.OutOfMemory;
                std.mem.sort([]const u8, keys.items, {}, struct {
                    fn lt(_: void, a: []const u8, b: []const u8) bool {
                        return std.mem.order(u8, a, b) == .lt;
                    }
                }.lt);
                for (keys.items) |k| {
                    const sub = pv.object.get(k).?;
                    const ty = try tsOf(alloc, sub, depth + 1);
                    const optional = !inRequired(o, k);
                    w.print("{s}{s}: {s}; ", .{ k, if (optional) "?" else "", ty }) catch return error.OutOfMemory;
                }
            }
        }
        w.writeAll("}") catch return error.OutOfMemory;
        return out.toOwnedSlice() catch error.OutOfMemory;
    }
    // 无 type 的 object（`{}`）→ 宽对象
    if (o.get("properties") == null and t.len == 0) return "Record<string, unknown>";
    return "unknown";
}

/// TS/JS 保留字与非法起始字符 → `cmd` 前缀（如 `delete` → `cmdDelete`）。
fn safeIdent(alloc: std.mem.Allocator, name: []const u8) Error![]const u8 {
    const reserved = [_][]const u8{
        "break",   "case",   "catch",  "class",   "const",   "continue", "debugger", "default",
        "delete",  "do",     "else",   "enum",    "export",  "extends",  "false",    "finally",
        "for",     "function", "if",   "import",  "in",      "instanceof", "new",    "null",
        "return",  "super",  "switch", "this",    "throw",   "true",     "try",      "typeof",
        "var",     "void",   "while",  "with",    "yield",   "let",      "static",   "await",
        "implements", "interface", "package", "private", "protected", "public", "as", "any", "boolean",
        "constructor", "declare", "get", "module", "require", "number", "set", "string", "symbol", "type", "from", "of",
    };
    var bad = name.len == 0 or std.ascii.isDigit(name[0]);
    for (reserved) |r| {
        if (std.mem.eql(u8, r, name)) bad = true;
    }
    if (!bad) return name;
    return std.fmt.allocPrint(alloc, "cmd{s}{s}", .{ if (name.len > 0) "" else "Cmd", try upperFirst(alloc, name) }) catch error.OutOfMemory;
}

fn upperFirst(alloc: std.mem.Allocator, s: []const u8) Error![]const u8 {
    if (s.len == 0) return s;
    const out = alloc.dupe(u8, s) catch return error.OutOfMemory;
    out[0] = std.ascii.toUpper(out[0]);
    return out;
}

fn inRequired(o: std.json.ObjectMap, key: []const u8) bool {
    const rv = o.get("required") orelse return false;
    if (rv != .array) return false;
    for (rv.array.items) |item| {
        if (item == .string and std.mem.eql(u8, item.string, key)) return true;
    }
    return false;
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

fn ts(alloc: std.mem.Allocator, json: []const u8) ![]const u8 {
    return schemaToTs(alloc, json);
}

test "v0.7.8-b: schema → TS 基础类型" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("string", try ts(a, "{\"type\":\"string\"}"));
    try testing.expectEqualStrings("number", try ts(a, "{\"type\":\"integer\"}"));
    try testing.expectEqualStrings("boolean", try ts(a, "{\"type\":\"boolean\"}"));
    try testing.expectEqualStrings("string[]", try ts(a, "{\"type\":\"array\",\"items\":{\"type\":\"string\"}}"));
    try testing.expectEqualStrings("string | null", try ts(a, "{\"type\":\"string\",\"nullable\":true}"));
}

test "v0.7.8-b: object/required/可选属性 + 属性名排序" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const out = try ts(a,
        \\{"type":"object","properties":{"msg":{"type":"string"},"count":{"type":"integer"}},"required":["msg"]}
    );
    try testing.expectEqualStrings("{ count?: number; msg: string; }", out);
}

test "v0.7.8-b: enum 字面量联合 + 未识别关键字忽略" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("\"a\" | \"b\"", try ts(a, "{\"enum\":[\"a\",\"b\"]}"));
    try testing.expectEqualStrings("unknown", try ts(a, "{\"type\":\"weird\",\"x\":1}"));
    try testing.expectEqualStrings("Record<string, unknown>", try ts(a, "{}"));
}

test "v0.8.3: 递归发现跳过 .git/node_modules 并按 manifest 名去重" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const io = testing.io;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const manifest = "{\"name\":\"github\",\"version\":\"1.0.0\",\"platforms\":[\"linux\"],\"entry\":{\"linux\":\"b.mjs\"}}";
    const manifest_llm = "{\"name\":\"llm\",\"version\":\"1.0.0\",\"platforms\":[\"linux\"],\"entry\":{\"linux\":\"b.mjs\"}}";
    try tmp.dir.createDirPath(io, "plugins/official/github");
    try tmp.dir.writeFile(io, .{ .sub_path = "plugins/official/github/zilt-plugin.json", .data = manifest });
    try tmp.dir.createDirPath(io, "plugins/official/llm");
    try tmp.dir.writeFile(io, .{ .sub_path = "plugins/official/llm/zilt-plugin.json", .data = manifest_llm });
    try tmp.dir.createDirPath(io, "plugins/copies/github");
    try tmp.dir.writeFile(io, .{ .sub_path = "plugins/copies/github/zilt-plugin.json", .data = manifest });
    try tmp.dir.createDirPath(io, "plugins/official/.git/hidden");
    try tmp.dir.writeFile(io, .{ .sub_path = "plugins/official/.git/hidden/zilt-plugin.json", .data = manifest_llm });
    try tmp.dir.createDirPath(io, "plugins/node_modules/dep");
    try tmp.dir.writeFile(io, .{ .sub_path = "plugins/node_modules/dep/zilt-plugin.json", .data = manifest_llm });

    var buf: [256]u8 = undefined;
    const root = try std.fmt.bufPrint(&buf, ".zig-cache/tmp/{s}/plugins", .{tmp.sub_path});
    const out = try generate(a, io, root);
    try testing.expectEqual(@as(usize, 2), out.files.len);
    try testing.expectEqualStrings("github.ts", out.files[0].name);
    try testing.expectEqualStrings("llm.ts", out.files[1].name);
    try testing.expect(std.mem.indexOf(u8, out.index, "export * as github") != null);
    try testing.expect(std.mem.indexOf(u8, out.index, "export * as llm") != null);
}

test "v0.7.8-b: 生成确定性（同一 manifest 两次字节一致）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try plugin_manifest.parse(a,
        \\{"name":"demo","version":"1.0.0","platforms":["linux"],"entry":{"linux":"b"},
        \\ "provides":{"commands":["ping",{"name":"echo","input":{"type":"object","properties":{"msg":{"type":"string"}},"required":["msg"]},"output":{"type":"object","properties":{"ok":{"type":"boolean"}}}}],
        \\             "events":["demoEvent",{"name":"progress","payload":{"type":"object","properties":{"pct":{"type":"number"}}}}]}}
    );
    const t1 = try renderPlugin(a, m);
    const t2 = try renderPlugin(a, m);
    try testing.expectEqualStrings(t1, t2);
    // 命令按名排序：echo 在 ping 之前
    const ie = std.mem.indexOf(u8, t1, "function echo").?;
    const ip = std.mem.indexOf(u8, t1, "function ping").?;
    try testing.expect(ie < ip);
    // 无 schema 的命令退化为 void/unknown
    try testing.expect(std.mem.indexOf(u8, t1, "export function ping(args: void): Promise<unknown>") != null);
    // 事件联合与 payload 映射
    try testing.expect(std.mem.indexOf(u8, t1, "\"demoEvent\"") != null);
    try testing.expect(std.mem.indexOf(u8, t1, "\"progress\": { pct?: number; };") != null);
}
