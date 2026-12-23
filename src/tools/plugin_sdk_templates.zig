//! `zilt plugin new --ts|--zig` 模板源码（v0.12.4）。
//! 默认无参模板保持不变；`--ts` 使用官方 `@zilt/plugin-sdk`（TS/Node），
//! `--zig` 使用独立包 `packages/plugin-kit`（Zig MCP stdio + 宿主事件 + 反向 RPC 代理）。
//! 模板内占位符用 `__PLUGIN_NAME__` / `__PKG_IDENT__` / `__KIT_PATH__` / `__FINGERPRINT__`
//! 标记，避免 Zig 格式化字符串的花括号转义问题。

const std = @import("std");

pub const FileSpec = struct { path: []const u8, data: []const u8 };

pub const Kind = enum { default, ts, zig };

/// Zig 包标识（`-` 替换为 `_`，供 `build.zig.zon` `.name` 使用）。
pub fn packageIdent(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    const out = try alloc.dupe(u8, name);
    for (out) |*ch| if (ch.* == '-') {
        ch.* = '_';
    };
    return out;
}

/// 与 Zig 0.17 包指纹规则一致：高 32 位 = 包名 CRC32，低 32 位非零即可。
pub fn packageFingerprint(pkg_ident: []const u8) u64 {
    return (@as(u64, std.hash.Crc32.hash(pkg_ident)) << 32) | 0x0000_0001;
}

fn substitute(alloc: std.mem.Allocator, src: []const u8, pairs: []const [2][]const u8) ![]u8 {
    var cur = try alloc.dupe(u8, src);
    for (pairs) |kv| {
        const next = try replaceAllAlloc(alloc, cur, kv[0], kv[1]);
        alloc.free(cur);
        cur = next;
    }
    return cur;
}

fn replaceAllAlloc(alloc: std.mem.Allocator, src: []const u8, needle: []const u8, rep: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < src.len) {
        if (std.mem.startsWith(u8, src[i..], needle)) {
            try out.appendSlice(alloc, rep);
            i += needle.len;
        } else {
            try out.append(alloc, src[i]);
            i += 1;
        }
    }
    return out.toOwnedSlice(alloc);
}

pub fn buildTsFiles(alloc: std.mem.Allocator, name: []const u8) ![]FileSpec {
    const tokens = [_][2][]const u8{.{ "__PLUGIN_NAME__", name }};
    const bin_path = try std.fmt.allocPrint(alloc, "bin/{s}.mjs", .{name});
    const manifest = try substitute(alloc, ts_manifest, &tokens);
    const entry = try substitute(alloc, ts_entry, &tokens);
    const pkg_json = try substitute(alloc, ts_package_json, &tokens);
    const readme = try substitute(alloc, ts_readme, &tokens);
    return try alloc.dupe(FileSpec, &.{
        .{ .path = "zilt-plugin.json", .data = manifest },
        .{ .path = bin_path, .data = entry },
        .{ .path = "package.json", .data = pkg_json },
        .{ .path = "tsconfig.json", .data = ts_tsconfig },
        .{ .path = "zilt-plugin.test.json", .data = ts_test_json },
        .{ .path = "zilt-plugin.mock.mjs", .data = ts_mock_mjs },
        .{ .path = "README.md", .data = readme },
    });
}

pub fn buildZigFiles(alloc: std.mem.Allocator, name: []const u8, kit_path: []const u8) ![]FileSpec {
    const ident = try packageIdent(alloc, name);
    defer alloc.free(ident);
    const fp = try std.fmt.allocPrint(alloc, "0x{x}", .{packageFingerprint(ident)});
    defer alloc.free(fp);
    const tokens = [_][2][]const u8{
        .{ "__PLUGIN_NAME__", name },
        .{ "__PKG_IDENT__", ident },
        .{ "__KIT_PATH__", kit_path },
        .{ "__FINGERPRINT__", fp },
    };
    const manifest = try substitute(alloc, zig_manifest, &tokens);
    const build_zig = try substitute(alloc, zig_build_zig, &tokens);
    const zon = try substitute(alloc, zig_build_zon, &tokens);
    const main_zig = try substitute(alloc, zig_main_zig, &tokens);
    const readme = try substitute(alloc, zig_readme, &tokens);
    return try alloc.dupe(FileSpec, &.{
        .{ .path = "zilt-plugin.json", .data = manifest },
        .{ .path = "build.zig", .data = build_zig },
        .{ .path = "build.zig.zon", .data = zon },
        .{ .path = "src/main.zig", .data = main_zig },
        .{ .path = "zilt-plugin.test.json", .data = zig_test_json },
        .{ .path = "README.md", .data = readme },
    });
}

const ts_manifest =
    \\{
    \\  "name": "__PLUGIN_NAME__",
    \\  "version": "0.1.0",
    \\  "description": "__PLUGIN_NAME__ — Zilt 插件（@zilt/plugin-sdk）",
    \\  "platforms": ["windows", "linux", "macos"],
    \\  "entry": {"windows": "bin/__PLUGIN_NAME__.mjs", "linux": "bin/__PLUGIN_NAME__.mjs", "macos": "bin/__PLUGIN_NAME__.mjs"},
    \\  "provides": {"commands": ["hello", "settings"], "events": ["echoEvent"]},
    \\  "subscribes": ["windowMoved"],
    \\  "sandbox": "optional",
    \\  "permissions": {},
    \\  "contributes": {
    \\    "settings": {
    \\      "type": "object",
    \\      "properties": { "greeting": { "type": "string", "default": "hello" } },
    \\      "required": ["greeting"]
    \\    }
    \\  }
    \\}
    \\
;

const ts_entry =
    \\#!/usr/bin/env node
    \\// __PLUGIN_NAME__ — 使用官方 @zilt/plugin-sdk 的 MCP stdio 插件。
    \\// 规则：每个响应必须单行（SDK 已保证）；tools/list 工具名须在 manifest provides.commands 内。
    \\import { servePlugin } from '@zilt/plugin-sdk';
    \\
    \\/** @type {import('@zilt/plugin-sdk').ToolDefinition[]} */
    \\const tools = [
    \\  {
    \\    name: 'hello',
    \\    description: '回显 name（演示）',
    \\    inputSchema: { type: 'object', properties: { name: { type: 'string' } } },
    \\    handler(args) {
    \\      return { hello: args.name ?? 'world' };
    \\    },
    \\  },
    \\  {
    \\    name: 'settings',
    \\    description: '读写插件设置（反向 zilt/settings：get/set/all）',
    \\    inputSchema: {
    \\      type: 'object',
    \\      properties: {
    \\        action: { type: 'string', enum: ['get', 'set', 'all'] },
    \\        key: { type: 'string' },
    \\        value: {},
    \\      },
    \\    },
    \\    async handler(args, ctx) {
    \\      const action = args.action ?? 'get';
    \\      // 本地参数校验（先于反向 RPC——纯本地错误可直接用 zilt plugin test 验证）
    \\      if (!['get', 'set', 'all'].includes(action)) throw new Error('InvalidSettingsAction');
    \\      if (action === 'get') {
    \\        if (!args.key) throw new Error('MissingKey');
    \\        return { value: await ctx.host.settings.get(args.key) };
    \\      }
    \\      if (action === 'set') {
    \\        if (!args.key) throw new Error('MissingKey');
    \\        if (args.value === undefined) throw new Error('MissingValue');
    \\        return { value: await ctx.host.settings.set(args.key, args.value) };
    \\      }
    \\      return { values: await ctx.host.settings.all() };
    \\    },
    \\  },
    \\];
    \\
    \\servePlugin({
    \\  name: '__PLUGIN_NAME__',
    \\  version: '0.1.0',
    \\  tools,
    \\  onEvent(event, payload, ctx) {
    \\    if (event === 'windowMoved') ctx.emit('echoEvent', payload ?? {});
    \\  },
    \\});
    \\
;

const ts_package_json =
    \\{
    \\  "name": "__PLUGIN_NAME__",
    \\  "version": "0.1.0",
    \\  "private": true,
    \\  "type": "module",
    \\  "scripts": {
    \\    "start": "node bin/__PLUGIN_NAME__.mjs",
    \\    "test": "zilt-plugin-test .",
    \\    "typecheck": "tsc --noEmit"
    \\  },
    \\  "dependencies": {
    \\    "@zilt/plugin-sdk": "^0.1.0"
    \\  },
    \\  "devDependencies": {
    \\    "typescript": "^5.5.0"
    \\  }
    \\}
    \\
;

const ts_tsconfig =
    \\{
    \\  "compilerOptions": {
    \\    "target": "ES2022",
    \\    "module": "NodeNext",
    \\    "moduleResolution": "NodeNext",
    \\    "allowJs": true,
    \\    "checkJs": true,
    \\    "noEmit": true,
    \\    "strict": true,
    \\    "skipLibCheck": true
    \\  },
    \\  "include": ["bin/**/*.mjs"]
    \\}
    \\
;

const ts_test_json =
    \\{
    \\  "calls": [
    \\    { "name": "hello", "arguments": { "name": "Zilt" }, "expect": { "text": "{\"hello\":\"Zilt\"}" } },
    \\    { "name": "settings", "arguments": { "action": "bogus" }, "expectError": "InvalidSettingsAction" }
    \\  ]
    \\}
    \\
;

const ts_mock_mjs =
    \\// `zilt-plugin-test` 自动加载本文件作为内存 mock 宿主（zilt/fs / zilt/http / zilt/settings）。
    \\// settings 初始值对应 zilt-plugin.json contributes.settings 的默认值。
    \\export default {
    \\  settings: { greeting: 'hello' },
    \\  files: { 'appData:example.txt': 'hello from mock fs' },
    \\  httpRoutes: { 'https://example.com/ok': { status: 200, body: 'ok' } },
    \\};
    \\
;

const ts_readme =
    \\# __PLUGIN_NAME__（Zilt TypeScript 插件）

    \\基于官方 `@zilt/plugin-sdk`（MCP stdio，反向 RPC 客户端 + manifest + 测试运行器）。

    \\## 开发
    \\```bash
    \\npm install
    \\npm run typecheck    # tsc --checkJs 类型检查（@zilt/plugin-sdk 类型声明）
    \\npm test             # zilt-plugin-test .（读取 zilt-plugin.test.json + zilt-plugin.mock.mjs）
    \\```

    \\也可使用框架内置测试器（仅执行不依赖 mock 反向 RPC 的用例）：
    \\```bash
    \\zilt plugin check .
    \\zilt plugin test .
    \\```

    \\## 工具与反向 RPC
    \\- `hello`：回显参数（纯本地）
    \\- `settings`：经 `ctx.host.settings.get/set/all` 反向 `zilt/settings`（权限与 schema 由宿主校验）
    \\- 事件：宿主 `windowMoved` → 插件 `echoEvent`（`onEvent` + `ctx.emit`）
    \\
;

const zig_manifest =
    \\{
    \\  "name": "__PLUGIN_NAME__",
    \\  "version": "0.1.0",
    \\  "description": "__PLUGIN_NAME__ — Zilt Zig 插件（plugin-kit SDK）",
    \\  "platforms": ["windows", "linux", "macos"],
    \\  "entry": {
    \\    "windows": "zig-out/bin/__PLUGIN_NAME__.exe",
    \\    "linux": "zig-out/bin/__PLUGIN_NAME__",
    \\    "macos": "zig-out/bin/__PLUGIN_NAME__"
    \\  },
    \\  "provides": { "commands": ["hello", "settings"], "events": ["echoEvent"] },
    \\  "subscribes": ["windowMoved"],
    \\  "sandbox": "optional",
    \\  "permissions": {},
    \\  "contributes": {
    \\    "settings": {
    \\      "type": "object",
    \\      "properties": { "greeting": { "type": "string", "default": "hello" } },
    \\      "required": ["greeting"]
    \\    }
    \\  }
    \\}
    \\
;

const zig_build_zig =
    \\const std = @import("std");
    \\
    \\pub fn build(b: *std.Build) void {
    \\    const target = b.standardTargetOptions(.{});
    \\    const optimize = b.standardOptimizeOption(.{});
    \\    const kit_dep = b.dependency("zilt_plugin_kit", .{ .target = target, .optimize = optimize });
    \\    const kit_mod = kit_dep.module("plugin_kit");
    \\
    \\    const mod = b.createModule(.{
    \\        .root_source_file = b.path("src/main.zig"),
    \\        .target = target,
    \\        .optimize = optimize,
    \\        .imports = &.{.{ .name = "plugin_kit", .module = kit_mod }},
    \\    });
    \\    const exe = b.addExecutable(.{ .name = "__PLUGIN_NAME__", .root_module = mod });
    \\    b.installArtifact(exe);
    \\
    \\    const tests = b.addTest(.{ .root_module = mod });
    \\    const test_step = b.step("test", "Run plugin unit tests");
    \\    test_step.dependOn(&b.addRunArtifact(tests).step);
    \\}
    \\
;

const zig_build_zon =
    \\.{
    \\    .name = .__PKG_IDENT__,
    \\    .version = "0.1.0",
    \\    .fingerprint = __FINGERPRINT__,
    \\    .minimum_zig_version = "0.17.1",
    \\    .dependencies = .{
    \\        .zilt_plugin_kit = .{ .path = "__KIT_PATH__" },
    \\    },
    \\    .paths = .{ "build.zig", "build.zig.zon", "src" },
    \\}
    \\
;

const zig_main_zig =
    \\//! __PLUGIN_NAME__ — 基于 `plugin-kit` 的 Zig MCP stdio 插件。
    \\//! 工具：hello（纯本地回显）/ settings（反向 zilt/settings）；
    \\//! 宿主事件：`zilt/host-event`（windowMoved）→ 插件事件 `echoEvent`。
    \\const std = @import("std");
    \\const pk = @import("plugin_kit");
    \\
    \\const HelloArgs = struct { name: ?[]const u8 = null };
    \\const SettingsArgs = struct {
    \\    action: []const u8 = "get",
    \\    key: ?[]const u8 = null,
    \\    value: ?std.json.Value = null,
    \\};
    \\
    \\fn helloText(alloc: std.mem.Allocator, name: ?[]const u8) ![]u8 {
    \\    const n_q = try std.json.Stringify.valueAlloc(alloc, name orelse "world", .{});
    \\    defer alloc.free(n_q);
    \\    return std.fmt.allocPrint(alloc, "{{\"hello\":{s}}}", .{n_q});
    \\}
    \\
    \\fn helloHandler(_: ?*anyopaque, args_json: []const u8, host: *pk.server.HostChannel) anyerror![]u8 {
    \\    const parsed = std.json.parseFromSlice(HelloArgs, host.alloc, args_json, .{ .ignore_unknown_fields = true }) catch
    \\        return error.InvalidArgs;
    \\    defer parsed.deinit();
    \\    return helloText(host.alloc, parsed.value.name);
    \\}
    \\
    \\fn settingsHandler(_: ?*anyopaque, args_json: []const u8, host: *pk.server.HostChannel) anyerror![]u8 {
    \\    const parsed = std.json.parseFromSlice(SettingsArgs, host.alloc, args_json, .{ .ignore_unknown_fields = true }) catch
    \\        return error.InvalidArgs;
    \\    defer parsed.deinit();
    \\    const a = parsed.value;
    \\    if (!std.mem.eql(u8, a.action, "get") and !std.mem.eql(u8, a.action, "set") and !std.mem.eql(u8, a.action, "all")) {
    \\        host.error_message = "InvalidSettingsAction";
    \\        return error.InvalidSettingsAction;
    \\    }
    \\    var params: []u8 = undefined;
    \\    if (std.mem.eql(u8, a.action, "all")) {
    \\        params = try host.alloc.dupe(u8, pk.proxy.settingsAllParams());
    \\    } else if (std.mem.eql(u8, a.action, "get")) {
    \\        const key = a.key orelse {
    \\            host.error_message = "MissingKey";
    \\            return error.MissingKey;
    \\        };
    \\        params = try pk.proxy.settingsGetParams(host.alloc, key);
    \\    } else {
    \\        const key = a.key orelse {
    \\            host.error_message = "MissingKey";
    \\            return error.MissingKey;
    \\        };
    \\        const value = a.value orelse {
    \\            host.error_message = "MissingValue";
    \\            return error.MissingValue;
    \\        };
    \\        const v_json = try std.json.Stringify.valueAlloc(host.alloc, value, .{});
    \\        defer host.alloc.free(v_json);
    \\        params = try pk.proxy.settingsSetParams(host.alloc, key, v_json);
    \\    }
    \\    defer host.alloc.free(params);
    \\
    \\    const reply = try host.request("zilt/settings", params);
    \\    switch (reply) {
    \\        .ok => |text| return try host.alloc.dupe(u8, text),
    \\        .err => |msg| {
    \\            // msg 由 host.alloc（main 的 arena）分配，转交 error_message 后随 arena 统一释放
    \\            host.error_message = msg;
    \\            return error.HostRejected;
    \\        },
    \\    }
    \\}
    \\
    \\fn onHostEvent(_: ?*anyopaque, params_json: []const u8, host: *pk.server.HostChannel) void {
    \\    _ = params_json;
    \\    // 宿主 params 形如 {"event":"windowMoved","payload":{...}}；演示回发固定事件
    \\    host.emitEvent("echoEvent", "{\"from\":\"host-event\"}") catch {};
    \\}
    \\
    \\pub fn main() !void {
    \\    // arena 统一托管会话期请求/错误消息内存，进程退出一次性回收
    \\    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    \\    defer arena.deinit();
    \\    var server = pk.server.Server.init(.{
    \\        .name = "__PLUGIN_NAME__",
    \\        .version = "0.1.0",
    \\        .tools = &.{
    \\            .{ .name = "hello", .description = "回显 name", .handler = helloHandler },
    \\            .{ .name = "settings", .description = "读写设置（反向 zilt/settings）", .handler = settingsHandler },
    \\        },
    \\        .on_host_event = onHostEvent,
    \\    });
    \\    try server.serveStdio(arena.allocator());
    \\}
    \\
    \\test "helloText 默认与指定名称" {
    \\    const a = std.testing.allocator;
    \\    const t1 = try helloText(a, null);
    \\    defer a.free(t1);
    \\    try std.testing.expectEqualStrings("{\"hello\":\"world\"}", t1);
    \\    const t2 = try helloText(a, "Zig");
    \\    defer a.free(t2);
    \\    try std.testing.expectEqualStrings("{\"hello\":\"Zig\"}", t2);
    \\}
    \\
;

const zig_test_json =
    \\{
    \\  "calls": [
    \\    { "name": "hello", "arguments": { "name": "Zilt" }, "expect": { "text": "{\"hello\":\"Zilt\"}" } },
    \\    { "name": "settings", "arguments": { "action": "bogus" }, "expectError": "InvalidSettingsAction" }
    \\  ]
    \\}
    \\
;

const zig_readme =
    \\# __PLUGIN_NAME__（Zilt Zig 插件）

    \\基于独立 Zig 包 `plugin-kit`（MCP stdio 行协议 + 宿主事件框架 + 反向 RPC 宿主代理）。

    \\## 构建与测试
    \\1. 确认 `build.zig.zon` 里 `.zilt_plugin_kit.path` 指向有效的 `packages/plugin-kit`
    \\   （生成时可用 `--plugin-kit-path <目录>` 指定；正式发布可换成 git url + hash）。
    \\2. 构建并测试：
    \\   ```bash
    \\   zig build
    \\   zig build test
    \\   zilt plugin check .
    \\   zilt plugin test .
    \\   ```

    \\## 接入应用
    \\应用 `Config.plugins` 添加本插件目录路径（见宿主文档 Config.plugins 字段）。
    \\入口为编译产物 `zig-out/bin/__PLUGIN_NAME__`（Windows 为 `.exe`），修改代码后先 `zig build` 再调用。
    \\
;

test "ts 模板：manifest 过宿主解析、工具与测试文件齐全" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pm = @import("zilt").plugin_manifest;
    const files = try buildTsFiles(a, "my-ts-plugin");
    try std.testing.expectEqual(@as(usize, 7), files.len);
    var found_bin = false;
    for (files) |f| {
        if (std.mem.eql(u8, f.path, "bin/my-ts-plugin.mjs")) {
            found_bin = true;
            try std.testing.expect(std.mem.indexOf(u8, f.data, "'__PLUGIN_NAME__'") == null);
            try std.testing.expect(std.mem.indexOf(u8, f.data, "@zilt/plugin-sdk") != null);
        }
        if (std.mem.eql(u8, f.path, "zilt-plugin.json")) {
            const m = try pm.parse(a, f.data);
            try std.testing.expectEqualStrings("my-ts-plugin", m.name);
            try std.testing.expectEqual(@as(usize, 2), m.commands.len);
        }
        if (std.mem.eql(u8, f.path, "zilt-plugin.test.json")) {
            var p = try std.json.parseFromSlice(std.json.Value, a, f.data, .{});
            defer p.deinit();
            try std.testing.expectEqual(@as(usize, 2), p.value.object.get("calls").?.array.items.len);
        }
    }
    try std.testing.expect(found_bin);
}

test "zig 模板：包标识 / 指纹公式 / manifest 与路径替换" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pm = @import("zilt").plugin_manifest;
    const ident = try packageIdent(a, "my-zig-plugin");
    defer a.free(ident);
    try std.testing.expectEqualStrings("my_zig_plugin", ident);
    const fp = packageFingerprint("zilt_http_shared");
    try std.testing.expectEqual(@as(u64, 0x2d14017), fp >> 32);

    const files = try buildZigFiles(a, "my-zig-plugin", "/tmp/kit path/plugin-kit");
    try std.testing.expectEqual(@as(usize, 6), files.len);
    for (files) |f| {
        if (std.mem.eql(u8, f.path, "build.zig.zon")) {
            try std.testing.expect(std.mem.indexOf(u8, f.data, "__PLUGIN_NAME__") == null);
            try std.testing.expect(std.mem.indexOf(u8, f.data, ".name = .my_zig_plugin") != null);
            try std.testing.expect(std.mem.indexOf(u8, f.data, "/tmp/kit path/plugin-kit") != null);
        }
        if (std.mem.eql(u8, f.path, "zilt-plugin.json")) {
            const m = try pm.parse(a, f.data);
            try std.testing.expectEqualStrings("zig-out/bin/my-zig-plugin.exe", m.entry.windows.?);
            try std.testing.expectEqualStrings("zig-out/bin/my-zig-plugin", m.entry.linux.?);
        }
    }
}
