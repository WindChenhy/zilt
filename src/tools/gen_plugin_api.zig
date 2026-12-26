//! v0.8.4：`docs/PLUGIN_API.md` 生成器。
//!
//! `zig build gen-plugin-api` 写入；`zig build check-plugin-api` 只在内存生成并
//! 与已检入文件比对（不修改磁盘）。输出必须跨平台字节一致：LF、无时间戳、
//! 官方插件表按名字排序。

const std = @import("std");
const zilt = @import("zilt");
const plugin_manifest = zilt.plugin_manifest;

pub const OUTPUT_PATH = "docs/PLUGIN_API.md";
pub const OFFICIAL_ROOT = "plugins/official";

const OfficialRow = struct {
    name: []const u8,
    version: []const u8,
    description: []const u8,
    commands: []const []const u8,
    fs: []const []const u8,
    http: []const []const u8,
};

fn cleanCell(alloc: std.mem.Allocator, text: []const u8) ![]u8 {
    const out = try alloc.alloc(u8, text.len);
    for (text, 0..) |ch, i| {
        out[i] = switch (ch) {
            '|' => '/',
            '\n', '\r', '\t' => ' ',
            else => ch,
        };
    }
    return out;
}

fn collectOfficial(alloc: std.mem.Allocator, io: std.Io, root: []const u8) ![]OfficialRow {
    var rows: std.ArrayListUnmanaged(OfficialRow) = .empty;
    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return rows.items;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .directory) continue;
        const path = try std.fmt.allocPrint(alloc, "{s}/{s}/zilt-plugin.json", .{ root, entry.name });
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(1 << 20)) catch continue;
        const m = plugin_manifest.parse(alloc, text) catch return error.InvalidOfficialManifest;
        try rows.append(alloc, .{
            .name = m.name,
            .version = m.version,
            .description = try cleanCell(alloc, m.description),
            .commands = m.commands,
            .fs = m.fs_scopes,
            .http = m.http_scopes,
        });
    }
    std.mem.sort(OfficialRow, rows.items, {}, struct {
        fn lt(_: void, a: OfficialRow, b: OfficialRow) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lt);
    return rows.items;
}

fn writeList(w: anytype, items: []const []const u8) !void {
    if (items.len == 0) {
        try w.writeAll("-");
        return;
    }
    for (items, 0..) |item, i| {
        if (i != 0) try w.writeAll(", ");
        try w.writeAll(item);
    }
}

pub fn render(alloc: std.mem.Allocator, io: std.Io) ![]u8 {
    const rows = try collectOfficial(alloc, io, OFFICIAL_ROOT);
    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    const w = &out.writer;

    try w.writeAll("# Zilt Plugin API\n\n");
    try w.print(
        "> 由 `zig build gen-plugin-api` 生成（框架版本 **{s}**）——不要手改。\n" ++
            "> 漂移检查：`zig build check-plugin-api`。\n\n",
        .{zilt.version},
    );
    try w.writeAll(
        \\## 1. 生命周期与 MCP stdio 分帧
        \\
        \\插件是独立子进程，宿主通过 stdio 行协议通信：**一行一条 JSON-RPC 2.0**。
        \\
        \\1. 宿主在首个命令触达时 spawn entry（`.mjs` / `.js` 自动经 `node <path>`）。
        \\2. 握手：`initialize` → `tools/list`；`tools/list` 返回的工具名必须全部在
        \\   manifest `provides.commands` 白名单内，否则装载失败。
        \\3. 调用：`tools/call`，结果为 `{"content":[{"type":"text","text":"<JSON 文本>"}]}`。
        \\4. 多行响应会破坏分帧；所有响应（含反向代理回包）必须单行。
        \\5. stdin EOF → 插件退出；宿主崩溃/退出时按沙箱策略回收子进程。
        \\
        \\
        \\## 2. manifest v2 字段
        \\
        \\| 字段 | 必填 | 说明 |
        \\|---|---|---|
        \\| `name` | 是 | `[a-z][a-z0-9-]*`，≤32 |
        \\| `version` | 是 | 严格 semver |
        \\| `description` | 否 | 展示用 |
        \\| `platforms` | 是 | `windows` / `linux` / `macos`，每个平台必须有 entry |
        \\| `entry` | 是 | 平台 → 相对入口路径 |
        \\| `provides.commands` | 否 | 字符串或 `{name,input,output}`（JSON Schema 子集） |
        \\| `provides.events` | 否 | 字符串或 `{name,payload}` |
        \\| `subscribes` | 否 | 订阅的宿主事件名 |
        \\| `permissions.fs` | 否 | scope glob 数组，仅 `zilt/fs` 使用 |
        \\| `permissions.http` | 否 | URL glob 数组，仅 `zilt/http` 使用 |
        \\| `sandbox` | 否 | `optional`（默认）/ `required` |
        \\| `contributes.menus` | 否 | `location`(`app`/`tray`) + `id` + `label` + `command` + 可选 `accel` |
        \\| `contributes.settings` | 否 | 设置 JSON Schema 子集（对象根） |
        \\
        \\完整示例：
        \\
        \\```json
        \\{
        \\  "name": "demo",
        \\  "version": "1.0.0",
        \\  "description": "manifest v2 示例",
        \\  "platforms": ["windows", "linux", "macos"],
        \\  "entry": {
        \\    "windows": "bin/demo.mjs",
        \\    "linux": "bin/demo.mjs",
        \\    "macos": "bin/demo.mjs"
        \\  },
        \\  "provides": {
        \\    "commands": [
        \\      {"name": "hello", "input": {"type": "object"}, "output": {"type": "object"}}
        \\    ],
        \\    "events": [{"name": "changed", "payload": {"type": "object"}}]
        \\  },
        \\  "subscribes": ["windowMoved"],
        \\  "permissions": {
        \\    "fs": ["appData/**"],
        \\    "http": ["https://api.example.com/**"]
        \\  },
        \\  "sandbox": "optional",
        \\  "contributes": {
        \\    "menus": [
        \\      {"location": "app", "id": "hello-app", "label": "Hello", "command": "hello", "accel": "Ctrl+Alt+H"},
        \\      {"location": "tray", "id": "hello-tray", "label": "Hello (tray)", "command": "hello"}
        \\    ],
        \\    "settings": {
        \\      "type": "object",
        \\      "properties": {
        \\        "greeting": {"type": "string", "default": "hello"},
        \\        "count": {"type": "integer", "default": 1}
        \\      },
        \\      "required": ["greeting"]
        \\    }
        \\  }
        \\}
        \\```
        \\
        \\
        \\## 3. 前端运行时 API
        \\
        \\- `window.zilt.invoke("<plugin>.<command>", args)` —— 调用插件命令。
        \\- `window.zilt.plugins.status()` —— 状态数组（state/pid/restarts/sandboxMode/inflight）。
        \\- `window.zilt.plugins.restart(name)` —— 恢复 disabled/stopped 插件。
        \\- `window.zilt.plugins.settings(name)` —— `{schema, values}`（读取不写盘）。
        \\- `window.zilt.plugins.setSetting(name, key, value)` —— 返回写入值；`value` 在前端
        \\  运行时内部被 JSON 序列化后交给宿主。
        \\- `window.zilt.plugins.permissions.list()` / `respond(id, allow, remember)` /
        \\  `grant(plugin, kind, pattern)` / `revoke(plugin, kind, pattern)`。
        \\
        \\
        \\## 4. 反向 RPC
        \\
        \\插件向宿主发请求：`{"jsonrpc":"2.0","id":<n>,"method":"zilt/...","params":{...}}`，
        \\宿主按 id 回 `result` 或稳定错误名。并发上限：每插件 4 / 全局 16（超限 `Busy`）。
        \\
        \\### `zilt/fs`
        \\
        \\参数：`op`（`read`/`write`/`list`/`stat`）、`scope`（`appData`/`appConfig`/`appCache`/
        \\`documents`/`downloads`/`home`/`desktop`/`resource`）、`path`（scope 内相对路径）。
        \\可选：`data_b64`（write）、`offset`/`len`/`append`、`stream`（读侧分块）。
        \\
        \\结果：`{data_b64,len}` / `{written}` / `{entries:[{name,kind,size}]}` / `{kind,size}`。
        \\错误：`PathEscape`、`ScopeDenied`、`UnknownScope`、`NotFound`、`TooLarge`、
        \\`ScopeUnavailable`、`IoFailed`、`BadRequest`、`Cancelled`。
        \\
        \\### `zilt/http`
        \\
        \\参数：`method`、`url`、可选 `headers`、`body_b64`、`timeout_ms`、`stream`。
        \\完整 URL 必须命中 manifest `permissions.http` 的 glob，否则 `Blocked`/`ScopeDenied`。
        \\
        \\结果：`{status,body_b64,len}`（`stream:true` 时为 `{status,len,chunks}` + 分块通知）。
        \\错误：`BadUrl`、`Unsupported`、`Blocked`、`TooLarge`、`Timeout`、`IoFailed`、
        \\`Unavailable`、`Cancelled`。
        \\
        \\### `zilt/settings`
        \\
        \\参数（单行 JSON）：
        \\- `{"action":"get","key":"..."}` → `{"value":...}`
        \\- `{"action":"set","key":"...","value":<json>}` → `{"value":...}`
        \\- `{"action":"all"}` → `{"values":{...}}`（紧凑单行输出）
        \\
        \\错误：`UnknownSettingKey`、`MissingRequiredSetting`、`InvalidSettingValue`、
        \\`SettingsTooLarge`、`InvalidSettingsFile`、`SettingsIo`、`BadRequest`。
        \\
        \\`zilt/cancel` 可取消同 id 的进行中请求（结果 `Cancelled`）。
        \\
        \\
        \\## 5. 菜单点击契约
        \\
        \\Host 菜单项内部 id 为 `plugin:<name>:<manifest-id>`；点击后解析为
        \\`<name>.<command>`，交给 detached worker 调用 `Host.invoke`，**不在 UI 线程
        \\直接调用**。`location=app` 进入窗口菜单栏，`location=tray` 进入托盘菜单；
        \\Windows / Linux（GTK3+GTK4）/ macOS 均支持。未知 id 忽略；禁用插件不出现。
        \\
        \\
        \\## 6. 设置 schema 子集
        \\
        \\根必须是 `{"type":"object","properties":{...}}`。属性支持类型 `string`、`integer`、
        \\`number`、`boolean`、`array`（需 `items`）；可选 `nullable`、`enum`、`default`、
        \\`description`；根可选 `required`。默认值在读取时合并、不强制写盘；写入采用临时
        \\文件 + 原子替换。限制：单文件 64 KiB、单值 16 KiB、128 键、数组 256 项、深度 8。
        \\
        \\持久化位置：`<appData>/plugins/<name>/settings.json`。
        \\**设置不是 secret store**：密钥/令牌必须使用环境变量（例如 `ZILT_LLM_API_KEY`）。
        \\
        \\
        \\## 7. 权限 v2 与沙箱矩阵
        \\
        \\权限只允许 `fs` / `http` 两类 scope；运行时策略 `allow` / `prompt` / `deny`
        \\（`ZILT_PLUGIN_PERMISSIONS` 可覆盖）。沙箱模式：
        \\
        \\| 平台 | auto | strict |
        \\|---|---|---|
        \\| Windows | Job Object（资源限制，非安全边界） | 拒绝（AppContainer 未实装） |
        \\| Linux | bubblewrap（可用时；否则 cooperative） | 无 bwrap 时拒载 |
        \\| macOS | sandbox-exec（best-effort） | 无 sandbox-exec 时拒载 |
        \\
        \\`sandboxMode` 在 `plugins.status()` / `state.json` 中如实上报
        \\（`cooperative` / `job` / `bwrap` / `sandbox-exec`）。
        \\
        \\
        \\## 8. registry v2 与 publish
        \\
        \\registry 仍兼容 v1 读取；渲染始终输出 v2：插件按名字、版本按 semver 降序。
        \\v2 校验：插件名（`[a-z][a-z0-9-]{0,31}`，防路径分隔符/控制字符）、重复插件/版本、
        \\categories 空项或重复、repo、`sha256:`+64 hex checksum、严格 `min_zilt`、
        \\`sandbox=optional|required`、权限数组类型（v0.13.6 审计加固插件名）。
        \\
        \\`min_zilt` 是硬门槛：`supportsZilt(current, minimum)` 不满足时 `plugin add/update`
        \\直接拒绝。相对 `repo` 以 registry 位置为基准解析（本地目录 / URL 路径）。
        \\
        \\离线发布（v0.13.0 扩展）：
        \\
        \\```text
        \\zilt plugin publish <dir> [--out <file>] [--registry <path>] [--sign-key <seed|file>] [--sequence <n>]
        \\zilt plugin registry verify <loc> [--pubkey <keys>] [--sig <file>] [--prev <old-loc>] [--require-signature] [--json]
        \\zilt plugin registry sign <file> [--key <seed[,seed2]>] [--out <sig-file>]
        \\```
        \\
        \\checksum = `lock_mod.treeHashPath`；`repo` 依次取既有 registry 条目、`git origin`；
        \\`rev` 取 `git rev-parse HEAD`；`--registry` 要求版本严格递增（高于既有最高版本），
        \\并保证已发布版本不删除、`checksum`/`rev` 不改写（`verifyTransition`）。clone/checkout 统一
        \\`-c core.autocrlf=false`（v0.13.0 修复二次 checkout 漏带导致非 HEAD 版本 CRLF 哈希漂移）。
        \\`--sign-key`（或 `ZILT_REGISTRY_SIGN_KEY` / `ZILT_SIGN_KEY`）自动写 `<registry>.sig`；未签名但
        \\存在旧 `.sig` 时输出过期警告。可选 `sequence` 单调递增（非零时 publish 自动 +1）。不联网、不推送、
        \\不修改插件目录。审计加固（v0.13.6）：签名在写 registry 之前预计算，种子非法 fail-fast，
        \\不留下「新索引 + 旧签名」的半写状态。
        \\
        \\多源与验签（v0.13.0 纯追加，向后兼容 v0.7.7 单源）：
        \\- `ZILT_PLUGIN_REGISTRIES`：`;` 或换行分隔多源（`loc|pubkey` 可钉源公钥），按顺序定优先级；
        \\  同名插件首个声明源胜出、search 按名去重；拉取失败回退下一源，验签/解析失败硬拒绝不回退；
        \\  未设置时回退 `ZILT_PLUGIN_REGISTRY`。
        \\- `ZILT_PLUGIN_REGISTRY_PUBKEY`：支持逗号/分号/空白分隔多把公钥（轮换重叠窗口）；
        \\  `.sig` 兼容裸 hex/base64 签名与多签信封 `{"version":1,"alg":"ed25519","signatures":[...]}`。
        \\- 版本约束：`name@^1.2.0` / `~` / `>=`/`<` 交集 / `||` 并集 / 通配 / 连字符区间（`plugin_semver`），
        \\  并与 `min_zilt` 硬门槛叠加选最高兼容版本；`plugin update` 默认遵循 lock 的 `constraint` 且禁止非显式降级。
        \\- `plugins.lock.json` 可选字段（非空才写）：`version`、`registry`、`registry_sha256`、
        \\  `registry_key`（命中公钥 sha256 前 8 字节 hex 指纹）、`constraint`；原字段与树哈希语义不变。
        \\
        \\
        \\## 9. 官方插件索引
        \\
        \\| 插件 | 版本 | 说明 | 命令 | 权限 |
        \\|---|---|---|---|---|
        \\
    );
    for (rows) |row| {
        try w.print("| `{s}` | {s} | {s} | ", .{ row.name, row.version, row.description });
        try writeList(w, row.commands);
        try w.writeAll(" | fs: ");
        try writeList(w, row.fs);
        try w.writeAll("; http: ");
        try writeList(w, row.http);
        try w.writeAll(" |\n");
    }
    try w.writeAll(
        \\
        \\
        \\## 10. v1.0 API 冻结（已批准，v0.11.6）
        \\
        \\稳定面：manifest v2 字段（10 项：`name`/`version`/`description`/`platforms`/`entry`/
        \\`provides`/`subscribes`/`permissions`/`sandbox`/`contributes`）、`window.zilt.plugins.*`、
        \\`zilt/fs|http|settings` 的参数/结果/错误名、`plugin:<name>:<id>` 菜单路由、
        \\registry v2 校验语义与 `plugins.lock.json` 树哈希校验语义。
        \\
        \\已宣告弃用（最早 1.2.0 移除，≥2 minor 窗口；详见 `docs/DEPRECATIONS.md`）：
        \\
        \\- `DEP-001`：manifest 中纯字符串形式的 `provides.commands/events` → 迁移对象 + JSON Schema 子集；
        \\- `DEP-002`：registry v1 写入（publish 已只输出 v2；v1 读取兼容保留）。
        \\
        \\迁移提示：新增必填字段一律走 major；错误名只增不改；schema 子集扩展需同步
        \\生成器与 `check-plugin-api` / `check-governance` 漂移检查。
        \\
        \\治理来源：`src/zilt/governance.zig`、`docs/API_FREEZE.md`、`docs/GOVERNANCE.md`、
        \\`SECURITY.md`（CVE 流程）与 `docs/security/AUDIT-2026-12.md`（内部自查，外审未执行）。
        \\
    );

    return out.toOwnedSlice();
}

/// 跨平台 env（本工具在三种宿主的 `zig build` 中都会执行）。
fn getEnv(alloc: std.mem.Allocator, name: []const u8) ?[]const u8 {
    if (comptime @import("builtin").os.tag == .windows) {
        const w = zilt.platform_windows.win32;
        const v = w.getEnvUtf8(alloc, name) orelse return null;
        if (v.len == 0) {
            alloc.free(v);
            return null;
        }
        return v;
    }
    const name_z = alloc.allocSentinel(u8, name.len, 0) catch return null;
    defer alloc.free(name_z);
    @memcpy(name_z[0..name.len], name);
    const v = std.c.getenv(name_z.ptr) orelse return null;
    return alloc.dupe(u8, std.mem.span(v)) catch null;
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    var threaded: std.Io.Threaded = .init(alloc, .{});
    const io = threaded.io();
    const check = getEnv(alloc, "ZILT_CHECK_PLUGIN_API") != null;

    const rendered = render(alloc, io) catch |err| {
        std.debug.print("gen-plugin-api: 生成失败：{s}\n", .{@errorName(err)});
        return err;
    };
    defer alloc.free(rendered);

    if (check) {
        const existing = std.Io.Dir.cwd().readFileAlloc(io, OUTPUT_PATH, alloc, .limited(4 << 20)) catch {
            std.debug.print("check-plugin-api: 缺少 {s}（运行 zig build gen-plugin-api）\n", .{OUTPUT_PATH});
            std.process.exit(1);
        };
        defer alloc.free(existing);
        if (!std.mem.eql(u8, existing, rendered)) {
            std.debug.print("check-plugin-api: {s} 与生成器输出不一致（运行 zig build gen-plugin-api）\n", .{OUTPUT_PATH});
            std.process.exit(1);
        }
        std.debug.print("check-plugin-api: {s} 与生成器一致\n", .{OUTPUT_PATH});
        return;
    }

    if (std.mem.lastIndexOfScalar(u8, OUTPUT_PATH, '/')) |slash| {
        _ = std.Io.Dir.cwd().createDirPathStatus(io, OUTPUT_PATH[0..slash], .default_dir) catch {};
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = OUTPUT_PATH, .data = rendered });
    std.debug.print("generated {s} ({d} bytes)\n", .{ OUTPUT_PATH, rendered.len });
}

const testing = std.testing;

test "v0.8.4: PLUGIN_API 输出确定且官方插件按名字排序" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try render(a, testing.io);
    const two = try render(a, testing.io);
    try testing.expectEqualStrings(one, two);
    try testing.expect(std.mem.indexOf(u8, one, "# Zilt Plugin API") != null);
    try testing.expect(std.mem.indexOf(u8, one, "| `backup` |") != null);
    const backup = std.mem.indexOf(u8, one, "| `backup` |").?;
    const github = std.mem.indexOf(u8, one, "| `github` |").?;
    const llm = std.mem.indexOf(u8, one, "| `llm` |").?;
    const rss = std.mem.indexOf(u8, one, "| `rss` |").?;
    try testing.expect(backup < github and github < llm and llm < rss);
    try testing.expect(std.mem.indexOf(u8, one, "zilt/settings") != null);
    try testing.expect(std.mem.indexOf(u8, one, "check-plugin-api") != null);
}
