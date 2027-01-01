//! v0.11.6：1.0 治理（API 冻结清单 + 弃用策略/矩阵 + 安全检查入口）。
//!
//! 本模块是**治理事实的来源**（纯逻辑、无 IO，host 工具 `check-governance` 与单测共用）：
//!   - `frozen_runtime_api`：`window.zilt.*` 顶层公开面（1.0 冻结）；
//!   - `frozen_cli_commands`：`zilt` 顶层子命令（1.0 冻结）；
//!   - `frozen_wml_attributes` / `frozen_plugin_manifest_fields` / `frozen_plugin_rpc`：
//!     WML 与插件 v2 契约面；
//!   - `deprecations`：弃用矩阵数据源（宣告版本 / 最早移除版本 / 替代面）；
//!   - `deprecationWindowOk`：强制「≥2 个 minor 窗口」策略（同 major 差 ≥2 minor；
//!     跨 major 最早为下一 major 的第二个 minor，即 `X.2.0`）。
//!
//! 文档（`docs/API_FREEZE.md` / `docs/DEPRECATIONS.md`）由 `zig build check-governance`
//! 与此模块及真实 runtime / CLI 源码逐项比对，改错或漏登记都会让校验失败。

const std = @import("std");

/// 冻结目标版本：v0.11.6 完成后进入 1.0。
pub const freeze_target = "1.0.0";

/// 弃用策略的最短通知窗口（minor 版本数）。
pub const min_deprecation_minors: u32 = 2;

/// 1.0 冻结的 `window.zilt` 顶层成员（运行时对象字面量的全部键 + 动态挂载的 inspector）。
pub const frozen_runtime_api = [_][]const u8{
    "version",      "invoke",     "emit",      "on",
    "startDragging",
    "wml",          "commands",   "window",    "app",
    "eval",         "webview",    "clipboard", "drag",
    "mobile",       "barcode",    "nfc",       "push",
    "nativePlugins", "notification", "menu",   "tray",
    "hotkey",       "taskbar",    "system",    "shell",
    "autostart",    "appearance", "store",     "acl",
    "updater",      "channel",    "fs",        "path",
    "log",          "opener",     "windowState", "plugins",
    "services",     "http",       "ws",        "webviews",
    "dialog",       "process",    "sql",       "binary",
    "inspector",
};

/// 1.0 冻结的 `zilt` 顶层子命令（别名 `--version` / `-v` / `--help` / `-h` 不单独计数）。
pub const frozen_cli_commands = [_][]const u8{
    "version", "doctor",      "info",     "shot",
    "build",   "mcp",         "icon",     "npm-pack",
    "new",     "upgrade",     "plugin",   "mobile",
    "self-update", "help",
};

/// 1.0 冻结的 WML 属性契约（opt-in 根属性 + 五个动作属性）。
pub const frozen_wml_attributes = [_][]const u8{
    "data-zilt-wml",
    "data-zilt-event",
    "data-zilt-window",
    "data-zilt-target-window",
    "data-zilt-openurl",
    "data-zilt-confirm",
};

/// 1.0 冻结的插件 manifest v2 顶层字段（与 `plugin_manifest.known_fields` 一致）。
pub const frozen_plugin_manifest_fields = [_][]const u8{
    "name",     "version",   "description", "platforms", "entry",
    "provides", "subscribes", "permissions", "sandbox",  "contributes",
};

/// 1.0 冻结之后按 minor 纯追加的可选 manifest 字段（不篡改 1.0 冻结 10 项；可选且非破坏）。
pub const appended_optional_plugin_manifest_fields = [_][]const u8{
    "platformSupport",
};

/// 1.0 冻结的插件反向 RPC 方法名（`zilt/fs` / `zilt/http` / `zilt/settings`）。
pub const frozen_plugin_rpc = [_][]const u8{ "zilt/fs", "zilt/http", "zilt/settings" };

pub const DeprecationKind = enum { runtime, cli, manifest, build, format };

/// 弃用矩阵条目。
pub const Deprecation = struct {
    /// 稳定编号（文档/变更日志/校验器按此对齐）。
    id: []const u8,
    /// 被弃用的公开面（API / 字段 / 构建变体 / 格式）。
    surface: []const u8,
    kind: DeprecationKind,
    /// 宣告弃用的版本（semver 三段）。
    since: []const u8,
    /// 最早允许移除的版本（必须满足 `deprecationWindowOk`）。
    removal_not_before: []const u8,
    /// 替代面（迁移目标）。
    replacement: []const u8,
    /// 迁移提示 / 边界说明。
    note: []const u8,
};

/// 当前生效的弃用矩阵（v0.11.6 宣告；均满足 ≥2 minor 窗口）。
/// 移除项不删除历史条目（文档保留，状态改记为 removed）。
pub const deprecations = [_]Deprecation{
    .{
        .id = "DEP-001",
        .surface = "插件 manifest `provides.commands/events` 纯字符串形态",
        .kind = .manifest,
        .since = "0.11.6",
        .removal_not_before = "1.2.0",
        .replacement = "对象形态 `{name,input,output}` / `{name,payload}`（可带 JSON Schema 子集）",
        .note = "字符串形态仍被解析与校验（读取兼容）；新插件应直接写对象形态以声明 schema。",
    },
    .{
        .id = "DEP-002",
        .surface = "插件 registry v1 写入（publish / 输出产物）",
        .kind = .format,
        .since = "0.11.6",
        .removal_not_before = "1.2.0",
        .replacement = "registry v2（`checksum` / `min_zilt` / `sandbox` / 分类元数据；v1 读取仍兼容）",
        .note = "`plugin publish` 已只输出 v2；读取路径保留 v1 兼容到最早移除版本。",
    },
    .{
        .id = "DEP-003",
        .surface = "Linux GTK3 legacy 构建变体（`-Dgtk=gtk3` + WebKit2GTK 4.1）",
        .kind = .build,
        .since = "0.11.6",
        .removal_not_before = "1.2.0",
        .replacement = "GTK4 + WebKitGTK 6.0 默认栈（`-Dgtk=gtk4`）",
        .note = "按 D7 保留至少一个发行版周期；本窗口内仍保持 CI GTK3 legacy 任务构建/冒烟。",
    },
};

pub const Semver = struct {
    major: u32,
    minor: u32,
    patch: u32,
};

/// 解析严格三段 semver（`X.Y.Z`，纯数字；治理版本不使用预发布/构建后缀）。
pub fn parseSemver(text: []const u8) ?Semver {
    var fields: [3][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, text, '.');
    while (it.next()) |part| {
        if (n >= 3) return null;
        if (part.len == 0) return null;
        for (part) |c| {
            if (!std.ascii.isDigit(c)) return null;
        }
        fields[n] = part;
        n += 1;
    }
    if (n != 3) return null;
    return .{
        .major = std.fmt.parseInt(u32, fields[0], 10) catch return null,
        .minor = std.fmt.parseInt(u32, fields[1], 10) catch return null,
        .patch = std.fmt.parseInt(u32, fields[2], 10) catch return null,
    };
}

fn versionLess(a: Semver, b: Semver) bool {
    if (a.major != b.major) return a.major < b.major;
    if (a.minor != b.minor) return a.minor < b.minor;
    return a.patch < b.patch;
}

/// 弃用通知窗口策略（≥2 minor）：
///   - 同 major：`removal.minor >= since.minor + 2`（patch 不限，必须严格更新）；
///   - 跨 major：最早为下一 major 的第二个 minor（`X.2.0`），保证重大版本切换不吞掉
///     两个 minor 的通知窗口；
///   - removal 必须严格晚于 since。
pub fn deprecationWindowOk(since_text: []const u8, removal_text: []const u8) bool {
    const since = parseSemver(since_text) orelse return false;
    const removal = parseSemver(removal_text) orelse return false;
    if (!versionLess(since, removal)) return false;
    if (removal.major == since.major) {
        return removal.minor >= since.minor + min_deprecation_minors;
    }
    // 跨 major（只接受相邻或更高 major；更高 major 同样按目标 major 的 minor >= 2 要求）
    if (removal.major < since.major) return false;
    return removal.minor >= min_deprecation_minors;
}

pub const ValidationError = error{
    DuplicateId,
    EmptyField,
    InvalidSince,
    InvalidRemoval,
    RemovalWindowTooShort,
};

/// 校验弃用矩阵（供 `check-governance` 与单测调用）。
pub fn validateDeprecations(entries: []const Deprecation) ValidationError!void {
    for (entries, 0..) |e, i| {
        if (e.id.len == 0 or e.surface.len == 0 or e.replacement.len == 0) return error.EmptyField;
        for (entries[0..i]) |prev| {
            if (std.mem.eql(u8, prev.id, e.id)) return error.DuplicateId;
        }
        if (parseSemver(e.since) == null) return error.InvalidSince;
        if (parseSemver(e.removal_not_before) == null) return error.InvalidRemoval;
        if (!deprecationWindowOk(e.since, e.removal_not_before)) return error.RemovalWindowTooShort;
    }
}

const testing = std.testing;

test "v0.11.6: 弃用窗口 ≥2 minor 规则（同 major / 跨 major / 过短）" {
    try testing.expect(deprecationWindowOk("1.0.0", "1.2.0"));
    try testing.expect(deprecationWindowOk("1.0.0", "1.3.0"));
    try testing.expect(!deprecationWindowOk("1.0.0", "1.1.0"));
    try testing.expect(!deprecationWindowOk("1.0.0", "1.0.9"));
    try testing.expect(!deprecationWindowOk("1.0.0", "1.0.0"));
    // 跨 major 最早下一 major 的第 2 个 minor
    try testing.expect(deprecationWindowOk("0.11.6", "1.2.0"));
    try testing.expect(!deprecationWindowOk("0.11.6", "1.0.0"));
    try testing.expect(!deprecationWindowOk("1.0.0", "2.0.0"));
    try testing.expect(deprecationWindowOk("1.0.0", "2.2.0"));
    // 0.x 同 major
    try testing.expect(deprecationWindowOk("0.11.6", "0.13.0"));
    try testing.expect(!deprecationWindowOk("0.11.6", "0.12.0"));
    // 非法版本
    try testing.expect(!deprecationWindowOk("1.0", "1.2.0"));
    try testing.expect(!deprecationWindowOk("1.0.0", "1.2"));
    try testing.expect(!deprecationWindowOk("1.0.x", "1.2.0"));
    try testing.expect(!deprecationWindowOk("1.0.0.1", "1.2.0"));
    try testing.expect(!deprecationWindowOk("1.0.0", "1.2.0-pre"));
}

test "v0.11.6: 弃用矩阵校验（当前表合法 + 过短/重复/空字段拒绝）" {
    try validateDeprecations(&deprecations);

    const short = [_]Deprecation{.{
        .id = "DEP-X",
        .surface = "x",
        .kind = .runtime,
        .since = "1.0.0",
        .removal_not_before = "1.1.0",
        .replacement = "y",
        .note = "",
    }};
    try testing.expectError(error.RemovalWindowTooShort, validateDeprecations(&short));

    const dup = [_]Deprecation{
        deprecations[0],
        deprecations[0],
    };
    try testing.expectError(error.DuplicateId, validateDeprecations(&dup));

    const empty = [_]Deprecation{.{
        .id = "DEP-Y",
        .surface = "",
        .kind = .cli,
        .since = "1.0.0",
        .removal_not_before = "1.2.0",
        .replacement = "z",
        .note = "",
    }};
    try testing.expectError(error.EmptyField, validateDeprecations(&empty));

    const bad_since = [_]Deprecation{.{
        .id = "DEP-Z",
        .surface = "x",
        .kind = .runtime,
        .since = "1.0",
        .removal_not_before = "1.2.0",
        .replacement = "y",
        .note = "",
    }};
    try testing.expectError(error.InvalidSince, validateDeprecations(&bad_since));
}

fn expectNoDuplicates(list: []const []const u8) !void {
    for (list, 0..) |a, i| {
        for (list[0..i]) |b| {
            try testing.expect(!std.mem.eql(u8, a, b));
        }
    }
}

test "v0.11.6: 冻结面清单无重复项" {
    try expectNoDuplicates(&frozen_runtime_api);
    try expectNoDuplicates(&frozen_cli_commands);
    try expectNoDuplicates(&frozen_wml_attributes);
    try expectNoDuplicates(&frozen_plugin_manifest_fields);
    try expectNoDuplicates(&frozen_plugin_rpc);
}

test "追加可选 manifest 字段无重复且不与 1.0 冻结字段冲突" {
    try expectNoDuplicates(&appended_optional_plugin_manifest_fields);
    for (appended_optional_plugin_manifest_fields) |a| {
        for (frozen_plugin_manifest_fields) |b| {
            try std.testing.expect(!std.mem.eql(u8, a, b));
        }
    }
}
