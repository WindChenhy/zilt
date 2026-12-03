//! v0.7.0 插件 manifest（`zilt-plugin.json`）解析与校验（ADR_v0.7_plugin_loading.md）。
//!
//! 纯逻辑（无 IO）：JSON 文本 → Manifest 结构 + 校验错误集。未知字段报错（防漂移）；
//! 语义校验（name 正则 / semver / platforms / entry 覆盖声明平台 / permissions scope
//! 语法）在 parse 内一次完成——装载方（plugin_host）拿到的 Manifest 恒为已校验态。
//!
//! ACL 三层（DESIGN_v0.7_plugins.md §1.3）的第一层在这里落地：
//!   - `validateAgainstDeny`：provides 与应用 deny 名单冲突 → 拒绝装载。

const std = @import("std");
const flavor_merge = @import("flavor_merge.zig");
const fs_api = @import("fs_api.zig");

pub const Error = error{
    InvalidJson,
    UnknownField,
    MissingField,
    InvalidName,
    InvalidVersion,
    InvalidPlatforms,
    EntryMissingForPlatform,
    InvalidCommandName,
    InvalidEventName,
    InvalidScopePattern,
    InvalidContributes,
    InvalidMenuLocation,
    InvalidMenuId,
    InvalidMenuLabel,
    DuplicateMenuId,
    MenuCommandNotProvided,
    InvalidAccel,
    InvalidSettingsSchema,
    OutOfMemory,
};

pub const Platforms = enum {
    windows,
    linux,
    macos,

    pub fn fromString(s: []const u8) ?Platforms {
        // 0.17：@typeInfo(.enum).field_names（fields 已移除）
        inline for (@typeInfo(Platforms).@"enum".field_names) |f| {
            if (std.mem.eql(u8, f, s)) return @enumFromInt(@intFromEnum(@field(Platforms, f)));
        }
        return null;
    }
};

pub const Entry = struct {
    windows: ?[]const u8 = null,
    linux: ?[]const u8 = null,
    macos: ?[]const u8 = null,

    pub fn forPlatform(self: Entry, p: Platforms) ?[]const u8 {
        return switch (p) {
            .windows => self.windows,
            .linux => self.linux,
            .macos => self.macos,
        };
    }
};

/// v0.7.8：命令的 schema（JSON Schema 子集，原样保存为 JSON 文本；null = 未声明）。
/// `provides.commands` 的元素可以是字符串（无 schema）或对象。
pub const CommandSpec = struct {
    name: []const u8,
    input: ?[]const u8 = null,
    output: ?[]const u8 = null,
};

/// v0.7.8：事件 payload schema。
pub const EventSpec = struct {
    name: []const u8,
    payload: ?[]const u8 = null,
};

pub const MenuLocation = enum {
    app,
    tray,

    pub fn fromString(s: []const u8) ?MenuLocation {
        if (std.mem.eql(u8, s, "app")) return .app;
        if (std.mem.eql(u8, s, "tray")) return .tray;
        return null;
    }
};

pub const MenuContribution = struct {
    location: MenuLocation,
    id: []const u8,
    label: []const u8,
    command: []const u8,
    accel: ?[]const u8 = null,
};

pub const Contributes = struct {
    menus: []const MenuContribution = &.{},
    settings_schema: ?[]const u8 = null,
};

pub const Manifest = struct {
    name: []const u8,
    version: []const u8,
    description: []const u8 = "",
    platforms: []const Platforms,
    entry: Entry,
    /// 对前端暴露的命令名（前端调用名 = "<name>.<command>"）
    commands: []const []const u8,
    /// 插件可发出的事件（宿主白名单）
    events: []const []const u8,
    /// 插件订阅的宿主事件（notification 转发；超集丢弃）
    subscribes: []const []const u8,
    /// 插件自身需要的能力（经宿主代理执行，scope 语法与 capability DSL 同款）
    fs_scopes: []const []const u8,
    http_scopes: []const []const u8,
    /// v0.7.8：命令/事件的 schema 形态（与 commands/events 名字列表一一对应；
    /// 旧 manifest 的字符串条目 → input/output/payload 均为 null）
    command_specs: []const CommandSpec = &.{},
    event_specs: []const EventSpec = &.{},
    /// v0.8.0：沙箱要求（optional 默认；required 在 auto 模式下按 strict 处理）
    sandbox: @import("plugin_sandbox.zig").Requirement = .optional,
    /// v0.8.2：菜单与设置面声明（缺省为空）。
    contributes: Contributes = .{},

    /// 前端调用名（DESIGN §1.1：`plugin.method`）
    pub fn invokeName(self: Manifest, alloc: std.mem.Allocator, command: []const u8) ![]u8 {
        return std.fmt.allocPrint(alloc, "{s}.{s}", .{ self.name, command });
    }
};

/// 未知字段集合（防漂移：新字段必须显式进解析器，否则 manifest 拒绝）。
const known_fields = [_][]const u8{
    "name",          "version",   "description", "platforms", "entry",
    "provides",      "subscribes", "permissions", "sandbox",
    "contributes",
};

/// 解析并校验。**alloc 必须是 arena**：parse 有意不回收 JSON 树（Manifest 中的
/// 字符串/列表与其同生命周期，调用方管理 arena）。装载方（plugin_host）在装载期
/// arena 中解析——拒绝装载时整段释放。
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
    if (!validPluginName(name)) return error.InvalidName;
    const version = strField(obj, "version") orelse return error.MissingField;
    if (!flavor_merge.validateSemver(version)) return error.InvalidVersion;

    // platforms + entry 覆盖校验：声明的每个平台必须有 entry
    const platforms_v = obj.get("platforms") orelse return error.MissingField;
    if (platforms_v != .array or platforms_v.array.items.len == 0) return error.InvalidPlatforms;
    var platforms = try alloc.alloc(Platforms, platforms_v.array.items.len);    var has_windows = false;
    var has_linux = false;
    var has_macos = false;
    for (platforms_v.array.items, 0..) |pv, i| {
        if (pv != .string) return error.InvalidPlatforms;
        const p = Platforms.fromString(pv.string) orelse return error.InvalidPlatforms;
        switch (p) {
            .windows => {
                if (has_windows) return error.InvalidPlatforms;
                has_windows = true;
            },
            .linux => {
                if (has_linux) return error.InvalidPlatforms;
                has_linux = true;
            },
            .macos => {
                if (has_macos) return error.InvalidPlatforms;
                has_macos = true;
            },
        }
        platforms[i] = p;
    }
    const entry_v = obj.get("entry") orelse return error.MissingField;
    if (entry_v != .object) return error.InvalidJson;
    var entry = Entry{};
    if (entry_v.object.get("windows")) |v| {
        if (v != .string) return error.InvalidJson;
        entry.windows = v.string;
    }
    if (entry_v.object.get("linux")) |v| {
        if (v != .string) return error.InvalidJson;
        entry.linux = v.string;
    }
    if (entry_v.object.get("macos")) |v| {
        if (v != .string) return error.InvalidJson;
        entry.macos = v.string;
    }
    for (platforms) |p| {
        if (entry.forPlatform(p) == null) return error.EntryMissingForPlatform;
    }

    // provides：commands/events 白名单（宿主据此路由 + 装载校验；缺省 = 无面）
    // v0.7.8：元素可以是字符串或对象（{name,input?,output?} / {name,payload?}），
    // 字符串形态完全向后兼容；schema 只影响类型生成，不影响运行。
    var commands: []const []const u8 = &.{};
    var events: []const []const u8 = &.{};
    var command_specs: []const CommandSpec = &.{};
    var event_specs: []const EventSpec = &.{};
    if (obj.get("provides")) |pv| {
        if (pv != .object) return error.InvalidJson;
        if (pv.object.get("commands")) |cv| {
            command_specs = try specList(alloc, cv, .command) orelse return error.InvalidCommandName;
            commands = try namesOfCommands(alloc, command_specs);
            for (commands) |c| if (!validIdent(c)) return error.InvalidCommandName;
        }
        if (pv.object.get("events")) |ev| {
            const raw = try specList(alloc, ev, .event) orelse return error.InvalidEventName;
            const es = alloc.alloc(EventSpec, raw.len) catch return error.OutOfMemory;
            for (raw, 0..) |sp, i| es[i] = .{ .name = sp.name, .payload = sp.output };
            event_specs = es;
            events = try namesOfEvents(alloc, event_specs);
            for (events) |e| if (!validIdent(e)) return error.InvalidEventName;
        }
    }

    // subscribes：宿主事件订阅白名单（同名规则）
    var subscribes: []const []const u8 = &.{};
    if (obj.get("subscribes")) |sv| {
        if (sv != .array) return error.InvalidJson;
        subscribes = try strList(alloc, sv) orelse return error.InvalidEventName;
        for (subscribes) |e| if (!validIdent(e)) return error.InvalidEventName;
    }

    // permissions：fs/http scope 模式（语法与 capability DSL 同款）
    var fs_scopes: []const []const u8 = &.{};
    var http_scopes: []const []const u8 = &.{};
    if (obj.get("permissions")) |pv| {
        if (pv != .object) return error.InvalidJson;
        if (pv.object.get("fs")) |fv| fs_scopes = try strList(alloc, fv) orelse return error.InvalidScopePattern;
        if (pv.object.get("http")) |hv| http_scopes = try strList(alloc, hv) orelse return error.InvalidScopePattern;
        for (fs_scopes) |pat| {
            // fs 桶内不允许 kind 前缀（`fs:`/`home:` 等——kind 由桶决定，
            // `home:secrets/**` 类跨桶声明在此拒绝）
            if (std.mem.indexOfScalar(u8, pat, ':') != null) return error.InvalidScopePattern;
            if (pat.len == 0) return error.InvalidScopePattern;
        }
        for (http_scopes) |pat| {
            // http 桶只要求 http(s):// 前缀（URL 内冒号合法）
            if (!std.mem.startsWith(u8, pat, "http://") and !std.mem.startsWith(u8, pat, "https://")) return error.InvalidScopePattern;
        }
    }

    const description = if (obj.get("description")) |dv| (if (dv == .string) dv.string else "") else "";

    // v0.8.0：sandbox: "optional" | "required"（缺省 optional）
    var sandbox: @import("plugin_sandbox.zig").Requirement = .optional;
    if (obj.get("sandbox")) |sv| {
        if (sv != .string) return error.InvalidJson;
        sandbox = @import("plugin_sandbox.zig").Requirement.fromString(sv.string) orelse return error.InvalidJson;
    }

    const contributes = if (obj.get("contributes")) |cv|
        try parseContributes(alloc, cv, commands)
    else
        Contributes{};

    return .{
        .name = name,
        .version = version,
        .description = description,
        .platforms = platforms,
        .entry = entry,
        .commands = commands,
        .events = events,
        .subscribes = subscribes,
        .fs_scopes = fs_scopes,
        .http_scopes = http_scopes,
        .command_specs = command_specs,
        .event_specs = event_specs,
        .sandbox = sandbox,
        .contributes = contributes,
    };
}

fn parseContributes(alloc: std.mem.Allocator, v: std.json.Value, commands: []const []const u8) Error!Contributes {
    if (v != .object) return error.InvalidContributes;
    var contributes_it = v.object.iterator();
    while (contributes_it.next()) |kv| {
        const key = kv.key_ptr.*;
        if (!std.mem.eql(u8, key, "menus") and !std.mem.eql(u8, key, "settings"))
            return error.UnknownField;
    }

    var menus: []const MenuContribution = &.{};
    if (v.object.get("menus")) |mv| {
        if (mv != .array) return error.InvalidContributes;
        const items = try alloc.alloc(MenuContribution, mv.array.items.len);
        for (mv.array.items, 0..) |item, i| {
            if (item != .object) return error.InvalidContributes;
            var menu_it = item.object.iterator();
            while (menu_it.next()) |kv| {
                const key = kv.key_ptr.*;
                const known = std.mem.eql(u8, key, "location") or
                    std.mem.eql(u8, key, "id") or
                    std.mem.eql(u8, key, "label") or
                    std.mem.eql(u8, key, "command") or
                    std.mem.eql(u8, key, "accel");
                if (!known) return error.UnknownField;
            }

            const location_v = item.object.get("location") orelse return error.InvalidMenuLocation;
            if (location_v != .string) return error.InvalidMenuLocation;
            const location = MenuLocation.fromString(location_v.string) orelse return error.InvalidMenuLocation;

            const id_v = item.object.get("id") orelse return error.InvalidMenuId;
            if (id_v != .string or !validMenuId(id_v.string)) return error.InvalidMenuId;
            for (items[0..i]) |prev| {
                if (std.mem.eql(u8, prev.id, id_v.string)) return error.DuplicateMenuId;
            }

            const label_v = item.object.get("label") orelse return error.InvalidMenuLabel;
            if (label_v != .string or label_v.string.len == 0 or label_v.string.len > 128)
                return error.InvalidMenuLabel;

            const command_v = item.object.get("command") orelse return error.InvalidCommandName;
            if (command_v != .string or !validIdent(command_v.string)) return error.InvalidCommandName;
            var provided = false;
            for (commands) |candidate| {
                if (std.mem.eql(u8, candidate, command_v.string)) {
                    provided = true;
                    break;
                }
            }
            if (!provided) return error.MenuCommandNotProvided;

            var accel: ?[]const u8 = null;
            if (item.object.get("accel")) |av| {
                if (av != .string or !validAccel(av.string)) return error.InvalidAccel;
                accel = av.string;
            }
            items[i] = .{
                .location = location,
                .id = id_v.string,
                .label = label_v.string,
                .command = command_v.string,
                .accel = accel,
            };
        }
        menus = items;
    }

    var settings_schema: ?[]const u8 = null;
    if (v.object.get("settings")) |sv| {
        if (sv != .object) return error.InvalidSettingsSchema;
        settings_schema = try schemaText(alloc, sv);
    }
    return .{ .menus = menus, .settings_schema = settings_schema };
}

const SpecKind = enum { command, event };

/// 解析 provides.commands / provides.events：字符串或对象元素。
fn specList(alloc: std.mem.Allocator, v: std.json.Value, kind: SpecKind) Error!?[]const CommandSpec {
    if (v == .null) return null;
    if (v != .array) return error.InvalidJson;
    const items = alloc.alloc(CommandSpec, v.array.items.len) catch return error.OutOfMemory;
    for (v.array.items, 0..) |item, i| {
        switch (item) {
            .string => |sname| items[i] = .{ .name = sname },
            .object => |o| {
                // 未知键拒绝（防漂移）；name 必填
                var it = o.iterator();
                while (it.next()) |kv| {
                    const k = kv.key_ptr.*;
                    const ok = std.mem.eql(u8, k, "name") or
                        (kind == .command and (std.mem.eql(u8, k, "input") or std.mem.eql(u8, k, "output"))) or
                        (kind == .event and std.mem.eql(u8, k, "payload"));
                    if (!ok) return error.UnknownField;
                }
                const nv = o.get("name") orelse return error.MissingField;
                if (nv != .string) return error.InvalidJson;
                var spec = CommandSpec{ .name = nv.string };
                const schema_key: []const u8 = if (kind == .command) "output" else "payload";
                if (o.get(schema_key)) |sv| spec.output = try schemaText(alloc, sv);
                if (kind == .command) {
                    if (o.get("input")) |sv| spec.input = try schemaText(alloc, sv);
                }
                items[i] = spec;
            },
            else => return error.InvalidJson,
        }
    }
    return items;
}

/// schema 必须是 JSON 对象；原样序列化保存（codegen 再解析）。
fn schemaText(alloc: std.mem.Allocator, v: std.json.Value) Error![]const u8 {
    if (v != .object) return error.InvalidJson;
    return std.fmt.allocPrint(alloc, "{f}", .{std.json.fmt(v, .{})}) catch error.OutOfMemory;
}

fn namesOfCommands(alloc: std.mem.Allocator, specs: []const CommandSpec) Error![]const []const u8 {
    const out = alloc.alloc([]const u8, specs.len) catch return error.OutOfMemory;
    for (specs, 0..) |sp, i| out[i] = sp.name;
    return out;
}

fn namesOfEvents(alloc: std.mem.Allocator, specs: []const EventSpec) Error![]const []const u8 {
    const out = alloc.alloc([]const u8, specs.len) catch return error.OutOfMemory;
    for (specs, 0..) |sp, i| out[i] = sp.name;
    return out;
}

/// ACL 第一层（装载校验）：manifest provides 与应用 deny 名单冲突 → 拒绝装载。
/// deny 精确名按 `name.command` 展开；`*` 或 `name.*` 通配整插件拒绝。
pub fn validateAgainstDeny(m: Manifest, deny_commands: []const []const u8) bool {
    for (deny_commands) |d| {
        if (std.mem.eql(u8, d, "*")) return false;
        if (std.mem.eql(u8, d, m.name)) return false;
        const dot = std.mem.indexOfScalar(u8, d, '.') orelse continue;
        if (!std.mem.eql(u8, d[0..dot], m.name)) continue;
        const rest = d[dot + 1 ..];
        if (std.mem.eql(u8, rest, "*")) return false;
        for (m.commands) |c| {
            if (std.mem.eql(u8, rest, c)) return false;
        }
    }
    return true;
}

fn strField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    if (v != .string) return null;
    return v.string;
}

fn strList(alloc: std.mem.Allocator, v: std.json.Value) Error!?[]const []const u8 {
    if (v == .null) return null;
    if (v != .array) return error.InvalidJson;
    const items = alloc.alloc([]const u8, v.array.items.len) catch return error.OutOfMemory;
    var n: usize = 0;
    for (v.array.items) |item| {
        if (item != .string) return error.InvalidJson;
        items[n] = item.string;
        n += 1;
    }
    return items[0..n];
}

/// 插件名：`[a-z][a-z0-9-]*`，长度 1..=32（前端调用名 = name.command 的前缀）。
pub fn validPluginName(name: []const u8) bool {
    if (name.len == 0 or name.len > 32) return false;
    if (!std.ascii.isLower(name[0])) return false;
    for (name[1..]) |c| {
        if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-') return false;
    }
    return true;
}

/// 命令/事件名：字母/数字/`-`/`_`（非空，≤64）。
pub fn validIdent(s: []const u8) bool {
    if (s.len == 0 or s.len > 64) return false;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    }
    return true;
}

/// 菜单 id：ASCII 字母/数字或 `-`、`_`、`.`，长度 1..=80。
fn validMenuId(s: []const u8) bool {
    if (s.len == 0 or s.len > 80) return false;
    for (s) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_' and c != '.') return false;
    }
    return true;
}

/// 快捷键：非空 ≤64 字节、无空白、`+` 分隔且至少一个非修饰键。
fn validAccel(s: []const u8) bool {
    if (s.len == 0 or s.len > 64) return false;
    var has_key = false;
    var it = std.mem.splitScalar(u8, s, '+');
    while (it.next()) |token| {
        if (token.len == 0) return false;
        for (token) |c| if (std.ascii.isWhitespace(c)) return false;
        const modifier = std.mem.eql(u8, token, "Ctrl") or
            std.mem.eql(u8, token, "Cmd") or
            std.mem.eql(u8, token, "Alt") or
            std.mem.eql(u8, token, "Shift");
        if (!modifier) has_key = true;
    }
    return has_key;
}

// ---------------------------------------------------------------------------
// 测试（parse 有意泄漏进调用方 arena —— 每个用例自带 arena，deinit 整体回收）
// ---------------------------------------------------------------------------

const testing = std.testing;

fn withArena(comptime body: fn (std.mem.Allocator) anyerror!void) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try body(arena.allocator());
}

test "parse: 完整 manifest 全字段" {
    try withArena(struct {
        fn run(a: std.mem.Allocator) anyerror!void {
            const m = try parse(a,
                \\{
                \\  "name": "sqlite",
                \\  "version": "1.2.3",
                \\  "description": "SQLite bridge",
                \\  "platforms": ["windows", "linux", "macos"],
                \\  "entry": {"windows": "bin/p.exe", "linux": "bin/p", "macos": "bin/p"},
                \\  "provides": {"commands": ["query", "execute"], "events": ["changed"]},
                \\  "subscribes": ["windowMoved"],
                \\  "permissions": {"fs": ["appData/**"], "http": ["https://localhost/*"]}
                \\}
            );
            try testing.expectEqualStrings("sqlite", m.name);
            try testing.expectEqualStrings("1.2.3", m.version);
            try testing.expectEqual(@as(usize, 3), m.platforms.len);
            try testing.expectEqualStrings("bin/p.exe", m.entry.forPlatform(.windows).?);
            try testing.expectEqualStrings("bin/p", m.entry.forPlatform(.linux).?);
            try testing.expectEqual(@as(usize, 2), m.commands.len);
            try testing.expectEqual(@as(usize, 1), m.subscribes.len);
            try testing.expectEqual(@as(usize, 1), m.fs_scopes.len);
            const inv = try m.invokeName(a, "query");
            try testing.expectEqualStrings("sqlite.query", inv);
        }
    }.run);
}

test "parse: 最小 manifest（provides/permissions 缺省）" {
    try withArena(struct {
        fn run(a: std.mem.Allocator) anyerror!void {
            const m = try parse(a,
                \\{"name": "echo", "version": "0.1.0", "platforms": ["linux"], "entry": {"linux": "bin/e"}}
            );
            try testing.expectEqual(@as(usize, 0), m.commands.len);
            try testing.expectEqual(@as(usize, 0), m.events.len);
            try testing.expectEqual(@as(usize, 0), m.fs_scopes.len);
        }
    }.run);
}

test "parse: contributes menus and settings" {
    try withArena(struct {
        fn run(a: std.mem.Allocator) anyerror!void {
            const m = try parse(a,
                \\{"name":"p","version":"1.0.0","platforms":["linux"],"entry":{"linux":"b"},
                \\ "provides":{"commands":["open","toggle"]},
                \\ "contributes":{
                \\   "menus":[
                \\     {"location":"app","id":"open-main","label":"Open","command":"open","accel":"Ctrl+Shift+O"},
                \\     {"location":"tray","id":"toggle","label":"Toggle","command":"toggle"}
                \\   ],
                \\   "settings":{"type":"object","properties":{"enabled":{"type":"boolean"}}}
                \\ }}
            );
            try testing.expectEqual(@as(usize, 2), m.contributes.menus.len);
            try testing.expectEqual(MenuLocation.app, m.contributes.menus[0].location);
            try testing.expectEqualStrings("open-main", m.contributes.menus[0].id);
            try testing.expectEqualStrings("Open", m.contributes.menus[0].label);
            try testing.expectEqualStrings("open", m.contributes.menus[0].command);
            try testing.expectEqualStrings("Ctrl+Shift+O", m.contributes.menus[0].accel.?);
            try testing.expectEqual(MenuLocation.tray, m.contributes.menus[1].location);
            try testing.expect(m.contributes.menus[1].accel == null);
            const settings = try std.json.parseFromSlice(std.json.Value, a, m.contributes.settings_schema.?, .{});
            defer settings.deinit();
            try testing.expect(settings.value == .object);
            try testing.expectEqualStrings("object", settings.value.object.get("type").?.string);
            const enabled = settings.value.object.get("properties").?.object.get("enabled").?;
            try testing.expectEqualStrings("boolean", enabled.object.get("type").?.string);
        }
    }.run);
}

test "parse: contributes rejects malformed menus and settings" {
    try withArena(struct {
        fn run(a: std.mem.Allocator) anyerror!void {
            const cases = [_]struct { contributes: []const u8, want: Error }{
                .{ .contributes = "null", .want = error.InvalidContributes },
                .{ .contributes = "[]", .want = error.InvalidContributes },
                .{ .contributes = "{\"unknown\":true}", .want = error.UnknownField },
                .{ .contributes = "{\"menus\":{}}", .want = error.InvalidContributes },
                .{ .contributes = "{\"menus\":[true]}", .want = error.InvalidContributes },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\",\"unknown\":true}]}", .want = error.UnknownField },
                .{ .contributes = "{\"menus\":[{\"id\":\"m\",\"label\":\"M\",\"command\":\"go\"}]}", .want = error.InvalidMenuLocation },
                .{ .contributes = "{\"menus\":[{\"location\":1,\"id\":\"m\",\"label\":\"M\",\"command\":\"go\"}]}", .want = error.InvalidMenuLocation },
                .{ .contributes = "{\"menus\":[{\"location\":\"main\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\"}]}", .want = error.InvalidMenuLocation },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"label\":\"M\",\"command\":\"go\"}]}", .want = error.InvalidMenuId },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":1,\"label\":\"M\",\"command\":\"go\"}]}", .want = error.InvalidMenuId },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"\",\"label\":\"M\",\"command\":\"go\"}]}", .want = error.InvalidMenuId },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"bad id\",\"label\":\"M\",\"command\":\"go\"}]}", .want = error.InvalidMenuId },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\"}]}", .want = error.InvalidMenuLabel },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":false,\"command\":\"go\"}]}", .want = error.InvalidMenuLabel },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"\",\"command\":\"go\"}]}", .want = error.InvalidMenuLabel },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\"}]}", .want = error.InvalidCommandName },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":1}]}", .want = error.InvalidCommandName },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"bad.name\"}]}", .want = error.InvalidCommandName },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"missing\"}]}", .want = error.MenuCommandNotProvided },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\"},{\"location\":\"tray\",\"id\":\"m\",\"label\":\"M2\",\"command\":\"go\"}]}", .want = error.DuplicateMenuId },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\",\"accel\":1}]}", .want = error.InvalidAccel },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\",\"accel\":\"\"}]}", .want = error.InvalidAccel },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\",\"accel\":\"Ctrl+Shift\"}]}", .want = error.InvalidAccel },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\",\"accel\":\"Ctrl+O \"}]}", .want = error.InvalidAccel },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\",\"accel\":\"Ctrl+\\tO\"}]}", .want = error.InvalidAccel },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\",\"accel\":\"Ctrl++O\"}]}", .want = error.InvalidAccel },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\",\"accel\":\"+O\"}]}", .want = error.InvalidAccel },
                .{ .contributes = "{\"menus\":[{\"location\":\"app\",\"id\":\"m\",\"label\":\"M\",\"command\":\"go\",\"accel\":\"O+\"}]}", .want = error.InvalidAccel },
                .{ .contributes = "{\"settings\":null}", .want = error.InvalidSettingsSchema },
                .{ .contributes = "{\"settings\":[]}", .want = error.InvalidSettingsSchema },
                .{ .contributes = "{\"settings\":\"x\"}", .want = error.InvalidSettingsSchema },
            };
            for (cases) |c| {
                const text = try std.fmt.allocPrint(
                    a,
                    "{{\"name\":\"p\",\"version\":\"1.0.0\",\"platforms\":[\"linux\"],\"entry\":{{\"linux\":\"b\"}},\"provides\":{{\"commands\":[\"go\"]}},\"contributes\":{s}}}",
                    .{c.contributes},
                );
                try testing.expectError(c.want, parse(a, text));
            }
            try testing.expectError(error.InvalidJson, parse(a, "{\"name\":\"p\",\"version\":\"1.0.0\",\"platforms\":[\"linux\"],\"entry\":{\"linux\":\"b\"},\"contributes\":{\"menus\":["));
        }
    }.run);
}

test "parse: contributes byte limits are inclusive" {
    try withArena(struct {
        fn run(a: std.mem.Allocator) anyerror!void {
            const id = try a.alloc(u8, 80);
            @memset(id, 'a');
            const label = try a.alloc(u8, 128);
            @memset(label, 'L');
            const accel = try a.alloc(u8, 64);
            @memcpy(accel[0..5], "Ctrl+");
            @memset(accel[5..], 'k');
            const valid = try std.fmt.allocPrint(
                a,
                "{{\"name\":\"p\",\"version\":\"1.0.0\",\"platforms\":[\"linux\"],\"entry\":{{\"linux\":\"b\"}},\"provides\":{{\"commands\":[\"go\"]}},\"contributes\":{{\"menus\":[{{\"location\":\"app\",\"id\":\"{s}\",\"label\":\"{s}\",\"command\":\"go\",\"accel\":\"{s}\"}}]}}}}",
                .{ id, label, accel },
            );
            const m = try parse(a, valid);
            try testing.expectEqual(@as(usize, 80), m.contributes.menus[0].id.len);
            try testing.expectEqual(@as(usize, 128), m.contributes.menus[0].label.len);
            try testing.expectEqual(@as(usize, 64), m.contributes.menus[0].accel.?.len);

            const bad_cases = [_]struct { id_len: usize, label_len: usize, accel_len: usize, want: Error }{
                .{ .id_len = 81, .label_len = 1, .accel_len = 1, .want = error.InvalidMenuId },
                .{ .id_len = 1, .label_len = 129, .accel_len = 1, .want = error.InvalidMenuLabel },
                .{ .id_len = 1, .label_len = 1, .accel_len = 65, .want = error.InvalidAccel },
            };
            for (bad_cases) |c| {
                const bad_id = try a.alloc(u8, c.id_len);
                @memset(bad_id, 'a');
                const bad_label = try a.alloc(u8, c.label_len);
                @memset(bad_label, 'L');
                const bad_accel = try a.alloc(u8, c.accel_len);
                @memset(bad_accel, 'K');
                const invalid = try std.fmt.allocPrint(
                    a,
                    "{{\"name\":\"p\",\"version\":\"1.0.0\",\"platforms\":[\"linux\"],\"entry\":{{\"linux\":\"b\"}},\"provides\":{{\"commands\":[\"go\"]}},\"contributes\":{{\"menus\":[{{\"location\":\"app\",\"id\":\"{s}\",\"label\":\"{s}\",\"command\":\"go\",\"accel\":\"{s}\"}}]}}}}",
                    .{ bad_id, bad_label, bad_accel },
                );
                try testing.expectError(c.want, parse(a, invalid));
            }
        }
    }.run);
}

test "parse: 未知字段拒绝（防漂移）" {
    try withArena(struct {
        fn run(a: std.mem.Allocator) anyerror!void {
            try testing.expectError(error.UnknownField, parse(a,
                \\{"name": "x", "version": "1.0.0", "platforms": ["linux"], "entry": {"linux": "b"}, "hack": true}
            ));
        }
    }.run);
}

test "parse: 非法 name / version / platforms / entry 覆盖" {
    try withArena(struct {
        fn run(a: std.mem.Allocator) anyerror!void {
            const cases = [_]struct { text: []const u8, want: Error }{
                .{ .text = "{\"name\": \"X\", \"version\": \"1.0.0\", \"platforms\": [\"linux\"], \"entry\": {\"linux\": \"b\"}}", .want = error.InvalidName },
                .{ .text = "{\"name\": \"ok-name\", \"version\": \"1.0\", \"platforms\": [\"linux\"], \"entry\": {\"linux\": \"b\"}}", .want = error.InvalidVersion },
                .{ .text = "{\"name\": \"ok-name\", \"version\": \"1.0.0\", \"platforms\": [], \"entry\": {}}", .want = error.InvalidPlatforms },
                .{ .text = "{\"name\": \"ok-name\", \"version\": \"1.0.0\", \"platforms\": [\"win\"], \"entry\": {}}", .want = error.InvalidPlatforms },
                .{ .text = "{\"name\": \"ok-name\", \"version\": \"1.0.0\", \"platforms\": [\"linux\", \"linux\"], \"entry\": {\"linux\": \"b\"}}", .want = error.InvalidPlatforms },
                .{ .text = "{\"name\": \"ok-name\", \"version\": \"1.0.0\", \"platforms\": [\"linux\"], \"entry\": {\"windows\": \"b\"}}", .want = error.EntryMissingForPlatform },
            };
            for (cases) |c| {
                try testing.expectError(c.want, parse(a, c.text));
            }
        }
    }.run);
}

test "parse: provides 名字非法 / permissions scope 越桶拒绝" {
    try withArena(struct {
        fn run(a: std.mem.Allocator) anyerror!void {
            try testing.expectError(error.InvalidCommandName, parse(a,
                \\{"name": "p", "version": "1.0.0", "platforms": ["linux"], "entry": {"linux": "b"},
                \\ "provides": {"commands": ["bad name!"]}}
            ));
            try testing.expectError(error.InvalidScopePattern, parse(a,
                \\{"name": "p", "version": "1.0.0", "platforms": ["linux"], "entry": {"linux": "b"},
                \\ "permissions": {"fs": ["home:secrets/**"]}}
            ));
            try testing.expectError(error.InvalidScopePattern, parse(a,
                \\{"name": "p", "version": "1.0.0", "platforms": ["linux"], "entry": {"linux": "b"},
                \\ "permissions": {"http": ["ftp://evil/*"]}}
            ));
        }
    }.run);
}

test "validateAgainstDeny: 三种命中形态 + 通配" {
    try withArena(struct {
        fn run(a: std.mem.Allocator) anyerror!void {
            const m = try parse(a,
                \\{"name": "sql", "version": "1.0.0", "platforms": ["linux"], "entry": {"linux": "b"},
                \\ "provides": {"commands": ["query", "drop"]}}
            );
            // 无 deny → 允许
            try testing.expect(validateAgainstDeny(m, &.{}));
            // 精确命中 plugin.command
            try testing.expect(!validateAgainstDeny(m, &.{"sql.drop"}));
            // 通配插件整拒绝
            try testing.expect(!validateAgainstDeny(m, &.{"sql.*"}));
            // 全局通配
            try testing.expect(!validateAgainstDeny(m, &.{"*"}));
            // 名单里有别的插件 → 不影响
            try testing.expect(validateAgainstDeny(m, &.{"other.cmd", "sqlx.drop"}));
            // 前缀相似（sqlx != sql）不命中
            try testing.expect(validateAgainstDeny(m, &.{"sqlx.*"}));
        }
    }.run);
}

test "validPluginName / validIdent 边界" {
    try testing.expect(validPluginName("a"));
    try testing.expect(validPluginName("my-plugin2"));
    try testing.expect(!validPluginName(""));
    try testing.expect(!validPluginName("A"));
    try testing.expect(!validPluginName("1abc"));
    try testing.expect(!validPluginName("a_b")); // 下划线不允许（name 与 command 语义分开）
    try testing.expect(validIdent("query_2"));
    try testing.expect(!validIdent(""));
    try testing.expect(!validIdent("a b"));
}
