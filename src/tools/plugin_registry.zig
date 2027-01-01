//! v0.7.7：静态插件 registry v1（docs/ZILT.md §4.8）。
//!
//! 零托管：registry 是一个静态 JSON（git 仓库 / GitHub Pages / raw URL / 本地文件）。
//! 本模块只做「取字节 → 解析 → 查询 → 可选的 ed25519 验签」，网络/落盘由调用方注入
//! （CLI 用 std.http.Client 或本地读），因此纯逻辑部分可在三平台单测。
//!
//! 信任模型（R-0.7.7b）：
//!   - 未配置公钥：只提示「未验证来源」，不阻塞；
//!   - 配置 `ZILT_PLUGIN_REGISTRY_PUBKEY`（hex 或 base64，32 字节）：**强制验签**，
//!     `registry.json.sig`（hex 或 base64，64 字节）不匹配 → 拒绝使用该 registry。

const std = @import("std");
const lock = @import("plugin_lock.zig");
const semver = @import("plugin_semver.zig");

/// 默认 registry 地址（官方 registry 仓库建立前的占位值）。
/// 实际使用请用 `ZILT_PLUGIN_REGISTRY` 指向自己的静态 JSON（URL 或本地路径）。
pub const default_url = "https://raw.githubusercontent.com/zilt-plugins/registry/main/registry.json";

pub const registry_env = "ZILT_PLUGIN_REGISTRY";
pub const registries_env = "ZILT_PLUGIN_REGISTRIES";
pub const pubkey_env = "ZILT_PLUGIN_REGISTRY_PUBKEY";
pub const sign_key_env = "ZILT_REGISTRY_SIGN_KEY";

pub const Error = error{
    InvalidJson,
    UnsupportedVersion,
    NotFound,
    VersionNotFound,
    SignatureMissing,
    SignatureInvalid,
    PubkeyInvalid,
    DuplicatePlugin,
    DuplicateVersion,
    InvalidCategories,
    InvalidPluginName,
    InvalidRepo,
    InvalidChecksum,
    InvalidMinZilt,
    InvalidSandbox,
    InvalidPermissions,
    InvalidConstraint,
    InvalidSequence,
    RollbackSequence,
    PluginRemoved,
    VersionRemoved,
    VersionTampered,
    InvalidTargets,
    OutOfMemory,
};

/// 预编译平台产物条目（可选；url 支持绝对 http(s) URL 或相对 registry 的路径）。
pub const TargetArtifact = struct {
    /// `<os>-<arch>`（如 `windows-x64`、`macos-arm64`）或 `macos-universal`。
    target: []const u8,
    url: []const u8,
    /// zip 压缩包字节 SHA-256（`"sha256:<64hex>"`）。
    sha256: []const u8,
    /// 可选解压后目录工作树 `treeHashPath` 交叉校验值。
    tree_sha256: ?[]const u8 = null,
};

pub const Version = struct {
    version: []const u8,
    rev: []const u8 = "",
    /// "sha256:<hex>"（树哈希，安装后校验）
    checksum: []const u8 = "",
    permissions: lock.Perms = .{},
    /// v0.8：最低框架版本 / 沙箱提示（v1 只透传打印）
    min_zilt: []const u8 = "",
    sandbox: []const u8 = "",
    description: []const u8 = "",
    /// 可选预编译平台包列表（空 = 仅源码/git 通道）。
    targets: []const TargetArtifact = &.{},
};

pub const Plugin = struct {
    name: []const u8,
    description: []const u8 = "",
    repo: []const u8,
    categories: []const []const u8 = &.{},
    versions: []const Version = &.{},

    /// 选中版本：显式版本（精确优先，精确未命中时支持 semver 范围）> 最高 semver。
    /// 向后兼容：原先精确未命中一律返回 null，现在范围写法（^/~ /比较子/部分版本）可命中。
    pub fn pick(self: Plugin, want: ?[]const u8) ?Version {
        if (want) |w| {
            for (self.versions) |v| {
                if (std.mem.eql(u8, v.version, w)) return v;
            }
            if (semver.isValidRange(w)) return self.pickConstraint(w, "") catch null;
            return null;
        }
        if (self.versions.len == 0) return null;
        var best = self.versions[0];
        for (self.versions[1..]) |v| {
            if (cmpSemver(v.version, best.version) == .gt) best = v;
        }
        return best;
    }

    /// v0.13.0：按 semver 范围 + `min_zilt` 硬门槛选最高版本。
    /// `range` 为 null/空视为 `*`；`current_zilt` 为空表示跳过 `min_zilt` 检查（纯版本查询）。
    pub fn pickConstraint(self: Plugin, range: ?[]const u8, current_zilt: []const u8) Error!?Version {
        const r: []const u8 = if (range) |raw| (if (raw.len == 0) "*" else raw) else "*";
        if (!semver.isValidRange(r)) return error.InvalidConstraint;
        var best: ?Version = null;
        for (self.versions) |v| {
            if (!semver.matchesRange(v.version, r)) continue;
            if (current_zilt.len > 0 and !supportsZilt(current_zilt, v.min_zilt)) continue;
            if (best) |b| {
                if (cmpSemver(v.version, b.version) == .gt) best = v;
            } else best = v;
        }
        return best;
    }
};

pub const Registry = struct {
    version: u32 = 1,
    updated_at: []const u8 = "",
    /// v0.13.0：可选单调递增序号（0 = 未启用，不参与渲染；启用后防旧索引重放）。
    sequence: u64 = 0,
    plugins: []const Plugin = &.{},
    /// 相对 `repo` 的解析基准（本地 registry 所在目录 / registry URL 路径）。
    /// 不参与序列化；由 CLI 按 registry 位置填入。
    base_dir: []const u8 = "",

    pub fn find(self: Registry, name: []const u8) ?Plugin {
        for (self.plugins) |p| {
            if (std.mem.eql(u8, p.name, name)) return p;
        }
        return null;
    }

    /// 关键词匹配 name / description / categories（大小写不敏感）；空串 = 全部。
    pub fn search(self: Registry, alloc: std.mem.Allocator, keyword: []const u8) ![]const Plugin {
        var out: std.ArrayListUnmanaged(Plugin) = .empty;
        for (self.plugins) |p| {
            if (keyword.len == 0 or matches(p, keyword)) try out.append(alloc, p);
        }
        return out.items;
    }
};

fn matches(p: Plugin, kw: []const u8) bool {
    if (containsIgnoreCase(p.name, kw)) return true;
    if (containsIgnoreCase(p.description, kw)) return true;
    for (p.categories) |c| {
        if (containsIgnoreCase(c, kw)) return true;
    }
    return false;
}

fn containsIgnoreCase(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > hay.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// semver 比较（只比 x.y.z，忽略 prerelease/build——registry 版本选择足够）。
pub fn cmpSemver(a: []const u8, b: []const u8) std.math.Order {
    const pa = parseSemver(a);
    const pb = parseSemver(b);
    inline for (0..3) |i| {
        if (pa[i] < pb[i]) return .lt;
        if (pa[i] > pb[i]) return .gt;
    }
    return .eq;
}

fn parseSemver(s: []const u8) [3]u32 {
    var out = [3]u32{ 0, 0, 0 };
    var idx: usize = 0;
    var cur: u32 = 0;
    var has_digit = false;
    for (s) |c| {
        if (std.ascii.isDigit(c)) {
            cur = cur *| 10 +| (c - '0');
            has_digit = true;
        } else if (c == '.') {
            if (idx < 3) out[idx] = if (has_digit) cur else 0;
            idx += 1;
            cur = 0;
            has_digit = false;
            if (idx >= 3) return out;
        } else break; // -prerelease / +build / 其它字符终止
    }
    if (idx < 3) out[idx] = if (has_digit) cur else 0;
    return out;
}

// ---------------------------------------------------------------------------
// 解析
// ---------------------------------------------------------------------------

pub fn parse(alloc: std.mem.Allocator, text: []const u8) Error!Registry {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, text, .{}) catch return error.InvalidJson;
    const root = parsed.value;
    if (root != .object) return error.InvalidJson;

    const version: u32 = blk: {
        const v = root.object.get("version") orelse break :blk 1;
        if (v != .integer) return error.InvalidJson;
        if (v.integer != 1 and v.integer != 2) return error.UnsupportedVersion;
        break :blk @intCast(v.integer);
    };
    const updated_at = if (root.object.get("updated_at")) |v|
        (if (v == .string) v.string else "")
    else
        "";
    const sequence: u64 = if (root.object.get("sequence")) |v| blk: {
        if (v != .integer or v.integer < 0) return error.InvalidSequence;
        break :blk @intCast(v.integer);
    } else 0;
    const is_v2 = version == 2;

    const list_v = root.object.get("plugins") orelse return .{ .version = version, .updated_at = updated_at, .sequence = sequence };
    if (list_v != .array) return error.InvalidJson;

    var seen_plugins = std.StringHashMapUnmanaged(void){};
    var list: std.ArrayListUnmanaged(Plugin) = .empty;
    for (list_v.array.items) |item| {
        if (item != .object) return error.InvalidJson;
        const o = item.object;
        const name = if (o.get("name")) |v| (if (v == .string) v.string else return error.InvalidJson) else return error.InvalidJson;
        const repo = if (o.get("repo")) |v| (if (v == .string) v.string else return error.InvalidJson) else return error.InvalidJson;
        if (!validPluginName(name)) return error.InvalidPluginName;
        if (is_v2) {
            if (!validRepo(repo)) return error.InvalidRepo;
            const entry = seen_plugins.getOrPut(alloc, name) catch return error.OutOfMemory;
            if (entry.found_existing) return error.DuplicatePlugin;
        }

        var categories: []const []const u8 = &.{};
        if (o.get("categories")) |c| {
            categories = strList(alloc, c) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return if (is_v2) error.InvalidCategories else error.InvalidJson,
            };
            if (is_v2) {
                var seen_categories = std.StringHashMapUnmanaged(void){};
                for (categories) |cat| {
                    if (cat.len == 0 or cat.len > 64) return error.InvalidCategories;
                    const entry = seen_categories.getOrPut(alloc, cat) catch return error.OutOfMemory;
                    if (entry.found_existing) return error.InvalidCategories;
                }
            }
        }

        var versions: std.ArrayListUnmanaged(Version) = .empty;
        var seen_versions = std.StringHashMapUnmanaged(void){};
        if (o.get("versions")) |vv| {
            if (vv != .array) return error.InvalidJson;
            for (vv.array.items) |vi| {
                if (vi != .object) return error.InvalidJson;
                const vo = vi.object;
                const ver = if (vo.get("version")) |v| (if (v == .string) v.string else return error.InvalidJson) else return error.InvalidJson;
                if (is_v2) {
                    const entry = seen_versions.getOrPut(alloc, ver) catch return error.OutOfMemory;
                    if (entry.found_existing) return error.DuplicateVersion;
                }
                var perms = lock.Perms{};
                if (vo.get("permissions")) |p| {
                    if (p != .object) return if (is_v2) error.InvalidPermissions else error.InvalidJson;
                    if (p.object.get("fs")) |f| {
                        perms.fs = strList(alloc, f) catch |err| switch (err) {
                            error.OutOfMemory => return error.OutOfMemory,
                            else => return if (is_v2) error.InvalidPermissions else error.InvalidJson,
                        };
                    }
                    if (p.object.get("http")) |h| {
                        perms.http = strList(alloc, h) catch |err| switch (err) {
                            error.OutOfMemory => return error.OutOfMemory,
                            else => return if (is_v2) error.InvalidPermissions else error.InvalidJson,
                        };
                    }
                }
                const checksum = try optStrDup(alloc, vo, "checksum");
                const min_zilt = try optStrDup(alloc, vo, "min_zilt");
                const sandbox = try optStrDup(alloc, vo, "sandbox");
                if (is_v2) {
                    if (!validChecksum(checksum)) return error.InvalidChecksum;
                    if (!validMinZilt(min_zilt)) return error.InvalidMinZilt;
                    if (!validSandbox(sandbox)) return error.InvalidSandbox;
                }
                const targets = try parseTargets(alloc, vo, is_v2);
                versions.append(alloc, .{
                    .version = try alloc.dupe(u8, ver),
                    .rev = try optStrDup(alloc, vo, "rev"),
                    .checksum = checksum,
                    .permissions = perms,
                    .min_zilt = min_zilt,
                    .sandbox = sandbox,
                    .description = try optStrDup(alloc, vo, "description"),
                    .targets = targets,
                }) catch return error.OutOfMemory;
            }
        }
        list.append(alloc, .{
            .name = try alloc.dupe(u8, name),
            .description = try optStrDup(alloc, o, "description"),
            .repo = try alloc.dupe(u8, repo),
            .categories = categories,
            .versions = versions.items,
        }) catch return error.OutOfMemory;
    }
    return .{ .version = version, .updated_at = updated_at, .sequence = sequence, .plugins = list.items };
}

/// v2 `min_zilt`：严格 major.minor.patch，允许 prerelease/build 后缀。
pub fn validMinZilt(s: []const u8) bool {
    if (s.len == 0) return false;
    _ = std.SemanticVersion.parse(s) catch return false;
    return true;
}

/// v2 `checksum`：`sha256:`（小写前缀）+ 恰好 64 位十六进制（大小写不限）。
pub fn validChecksum(s: []const u8) bool {
    const prefix = "sha256:";
    if (!std.mem.startsWith(u8, s, prefix)) return false;
    const hex = s[prefix.len..];
    if (hex.len != 64) return false;
    for (hex) |c| {
        if (!std.ascii.isHex(c)) return false;
    }
    return true;
}

/// target 平台名：`<os>-<arch>`（os ∈ windows|linux|macos，arch 为 `[a-z0-9]+`；总长 ≤32）。
pub fn validTargetName(name: []const u8) bool {
    if (name.len < 3 or name.len > 32) return false;
    const dash = std.mem.indexOfScalar(u8, name, '-') orelse return false;
    const os_part = name[0..dash];
    const arch_part = name[dash + 1 ..];
    const ok_os = std.mem.eql(u8, os_part, "windows") or std.mem.eql(u8, os_part, "linux") or std.mem.eql(u8, os_part, "macos");
    if (!ok_os or arch_part.len == 0) return false;
    for (arch_part) |c| {
        if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9'))) return false;
    }
    return true;
}

fn parseTargets(alloc: std.mem.Allocator, vo: std.json.ObjectMap, is_v2: bool) Error![]const TargetArtifact {
    const tv = vo.get("targets") orelse return &.{};
    if (tv == .null) return &.{};
    if (tv != .array) return error.InvalidTargets;
    if (tv.array.items.len == 0) return &.{};
    const out = alloc.alloc(TargetArtifact, tv.array.items.len) catch return error.OutOfMemory;
    for (tv.array.items, 0..) |item, i| {
        if (item != .object) return error.InvalidTargets;
        const o = item.object;
        const tv_s = optStrDup(alloc, o, "target") catch return error.OutOfMemory;
        if (!validTargetName(tv_s)) return error.InvalidTargets;
        const url_s = optStrDup(alloc, o, "url") catch return error.OutOfMemory;
        if (!validRepo(url_s)) return error.InvalidTargets;
        const sha_s = optStrDup(alloc, o, "sha256") catch return error.OutOfMemory;
        if (!validChecksum(sha_s)) return error.InvalidTargets;
        var tree_s: ?[]const u8 = null;
        if (o.get("tree_sha256")) |raw_tree| {
            if (raw_tree != .null) {
                if (raw_tree != .string) return error.InvalidTargets;
                if (raw_tree.string.len > 0) {
                    if (!validChecksum(raw_tree.string)) return error.InvalidTargets;
                    tree_s = alloc.dupe(u8, raw_tree.string) catch return error.OutOfMemory;
                }
            }
        }
        for (out[0..i]) |prev| {
            if (std.mem.eql(u8, prev.target, tv_s)) return error.InvalidTargets;
        }
        out[i] = .{ .target = tv_s, .url = url_s, .sha256 = sha_s, .tree_sha256 = tree_s };
    }
    _ = is_v2;
    return out;
}

/// 当前 CLI 进程的平台 target 标识（编译期常量字符串）。
pub fn currentTargetTriple() []const u8 {
    const builtin = @import("builtin");
    const os_s: []const u8 = switch (builtin.os.tag) {
        .windows => "windows",
        .macos => "macos",
        .linux => "linux",
        else => @tagName(builtin.os.tag),
    };
    const arch_s: []const u8 = switch (builtin.cpu.arch) {
        .x86_64 => "x64",
        .aarch64 => "arm64",
        else => @tagName(builtin.cpu.arch),
    };
    return std.fmt.comptimePrint("{s}-{s}", .{ os_s, arch_s });
}

/// 在预编译 targets 中挑选目标平台产物：精确 `<os>-<arch>` 优先，macOS 其次回退 `macos-universal`。
pub fn selectTarget(targets: []const TargetArtifact, triple: []const u8) ?TargetArtifact {
    for (targets) |t| {
        if (std.mem.eql(u8, t.target, triple)) return t;
    }
    if (std.mem.eql(u8, triple, "macos-arm64") or std.mem.eql(u8, triple, "macos-x64")) {
        for (targets) |t| {
            if (std.mem.eql(u8, t.target, "macos-universal")) return t;
        }
    }
    return null;
}

fn validSandbox(s: []const u8) bool {
    return s.len == 0 or std.mem.eql(u8, s, "optional") or std.mem.eql(u8, s, "required");
}

/// 插件名（v1 / v2 解析统一校验）：与 `plugin_manifest.validPluginName` 同规则
/// （`[a-z][a-z0-9-]{0,31}`），防止带路径分隔符/控制字符的索引条目进入查询或输出；
/// 两处实现的一致性由 `src/tools/tests.zig` 的对等测试锁定。
pub fn validPluginName(name: []const u8) bool {
    if (name.len == 0 or name.len > 32) return false;
    if (!std.ascii.isLower(name[0])) return false;
    for (name[1..]) |c| {
        if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-') return false;
    }
    return true;
}

/// v2 `repo`：非空、无空白/控制字符、长度上限（相对路径由 resolveRepo 处理）。
fn validRepo(s: []const u8) bool {
    if (s.len == 0 or s.len > 2048) return false;
    for (s) |c| {
        if (c < 0x20 or c == 0x7f or std.ascii.isWhitespace(c)) return false;
    }
    return true;
}

/// `min_zilt` 硬门槛：空 minimum 不设限；current/minimum 非法且 minimum 非空 → false。
pub fn supportsZilt(current: []const u8, minimum: []const u8) bool {
    if (minimum.len == 0) return true;
    const cur = std.SemanticVersion.parse(current) catch return false;
    const min = std.SemanticVersion.parse(minimum) catch return false;
    if (cur.major != min.major) return cur.major > min.major;
    if (cur.minor != min.minor) return cur.minor > min.minor;
    return cur.patch >= min.patch;
}

fn isAbsoluteOrUrl(repo: []const u8) bool {
    if (repo.len == 0) return false;
    if (repo[0] == '/' or repo[0] == '\\') return true;
    if (repo.len >= 2 and std.ascii.isAlphabetic(repo[0]) and repo[1] == ':') return true; // Windows 盘符
    if (std.mem.indexOf(u8, repo, "://") != null) return true;
    return false;
}

/// 相对 `repo` 按 registry 基准解析：绝对路径/盘符/URL 原样返回；
/// 本地 registry 相对 base_dir 目录；HTTP(S) registry 相对其 URL 路径。
pub fn resolveRepo(alloc: std.mem.Allocator, registry: Registry, repo: []const u8) Error![]const u8 {
    if (repo.len == 0 or isAbsoluteOrUrl(repo)) return alloc.dupe(u8, repo) catch error.OutOfMemory;
    const base = registry.base_dir;
    if (base.len == 0) return alloc.dupe(u8, repo) catch error.OutOfMemory;
    var rel = repo;
    while (std.mem.startsWith(u8, rel, "./")) rel = rel[2..];
    if (std.mem.startsWith(u8, base, "http://") or std.mem.startsWith(u8, base, "https://")) {
        const dir = if (std.mem.lastIndexOfScalar(u8, base, '/')) |idx| base[0..idx] else base;
        return std.fmt.allocPrint(alloc, "{s}/{s}", .{ dir, rel }) catch error.OutOfMemory;
    }
    const dir = std.fs.path.dirname(base) orelse ".";
    return std.fs.path.join(alloc, &.{ dir, rel }) catch error.OutOfMemory;
}

const RenderPerms = struct { fs: []const []const u8, http: []const []const u8 };
const RenderVersion = struct {
    version: []const u8,
    rev: []const u8,
    checksum: []const u8,
    permissions: RenderPerms,
    min_zilt: []const u8,
    sandbox: []const u8,
    description: []const u8,
    targets: ?[]const TargetArtifact = null,
};
const RenderPlugin = struct {
    name: []const u8,
    description: []const u8,
    repo: []const u8,
    categories: []const []const u8,
    versions: []const RenderVersion,
};
const RenderDoc = struct {
    version: u32,
    updated_at: []const u8,
    plugins: []const RenderPlugin,
    sequence: ?u64 = null,
};

fn sortedStrings(alloc: std.mem.Allocator, values: []const []const u8) Error![]const []const u8 {
    const copy = alloc.dupe([]const u8, values) catch return error.OutOfMemory;
    std.mem.sort([]const u8, copy, {}, struct {
        fn lessThan(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lessThan);
    return copy;
}

/// 确定性渲染（始终 v2）：插件按名字、版本按 semver 降序（同版号按字典序）、
/// categories/permissions 排序；2 空格缩进 + 结尾换行。
pub fn render(alloc: std.mem.Allocator, registry: Registry) Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();

    const plugins = a.dupe(Plugin, registry.plugins) catch return error.OutOfMemory;
    std.mem.sort(Plugin, plugins, {}, struct {
        fn lessThan(_: void, x: Plugin, y: Plugin) bool {
            return std.mem.order(u8, x.name, y.name) == .lt;
        }
    }.lessThan);

    const out_plugins = a.alloc(RenderPlugin, plugins.len) catch return error.OutOfMemory;
    for (plugins, 0..) |p, i| {
        const versions = a.dupe(Version, p.versions) catch return error.OutOfMemory;
        std.mem.sort(Version, versions, {}, struct {
            fn lessThan(_: void, x: Version, y: Version) bool {
                const ord = cmpSemver(x.version, y.version);
                if (ord == .eq) return std.mem.order(u8, x.version, y.version) == .lt;
                return ord == .gt;
            }
        }.lessThan);
        const out_versions = a.alloc(RenderVersion, versions.len) catch return error.OutOfMemory;
        for (versions, 0..) |v, j| {
            var sorted_targets: ?[]const TargetArtifact = null;
            if (v.targets.len > 0) {
                const ts = a.dupe(TargetArtifact, v.targets) catch return error.OutOfMemory;
                std.mem.sort(TargetArtifact, ts, {}, struct {
                    fn lessThan(_: void, x: TargetArtifact, y: TargetArtifact) bool {
                        return std.mem.order(u8, x.target, y.target) == .lt;
                    }
                }.lessThan);
                sorted_targets = ts;
            }
            out_versions[j] = .{
                .version = v.version,
                .rev = v.rev,
                .checksum = v.checksum,
                .permissions = .{
                    .fs = try sortedStrings(a, v.permissions.fs),
                    .http = try sortedStrings(a, v.permissions.http),
                },
                .min_zilt = v.min_zilt,
                .sandbox = v.sandbox,
                .description = v.description,
                .targets = sorted_targets,
            };
        }
        out_plugins[i] = .{
            .name = p.name,
            .description = p.description,
            .repo = p.repo,
            .categories = try sortedStrings(a, p.categories),
            .versions = out_versions,
        };
    }

    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    std.json.Stringify.value(RenderDoc{
        .version = 2,
        .updated_at = registry.updated_at,
        .plugins = out_plugins,
        .sequence = if (registry.sequence > 0) registry.sequence else null,
    }, .{ .whitespace = .indent_2, .emit_null_optional_fields = false }, &out.writer) catch return error.OutOfMemory;
    out.writer.writeByte('\n') catch return error.OutOfMemory;
    return out.toOwnedSlice() catch error.OutOfMemory;
}

fn optStrDup(alloc: std.mem.Allocator, o: std.json.ObjectMap, key: []const u8) Error![]const u8 {
    const v = o.get(key) orelse return "";
    if (v != .string) return "";
    return alloc.dupe(u8, v.string) catch error.OutOfMemory;
}

fn strList(alloc: std.mem.Allocator, v: std.json.Value) Error![]const []const u8 {
    if (v != .array) return error.InvalidJson;
    const out = alloc.alloc([]const u8, v.array.items.len) catch return error.OutOfMemory;
    for (v.array.items, 0..) |item, i| {
        if (item != .string) return error.InvalidJson;
        out[i] = alloc.dupe(u8, item.string) catch return error.OutOfMemory;
    }
    return out;
}

// ---------------------------------------------------------------------------
// 验签
// ---------------------------------------------------------------------------

pub const VerifyResult = enum { verified, unsigned, no_pubkey };

/// 验签结果：命中的公钥指纹（sha256(pubkey) 前 8 字节 hex，16 字符）用于审计与 lock 记录。
pub const VerifyOutcome = struct {
    result: VerifyResult,
    key_fingerprint: [16]u8 = @splat(0),
    has_fingerprint: bool = false,
    key_index: ?usize = null,
};

fn decodeKeyAlloc(alloc: std.mem.Allocator, text_in: []const u8) ?[]u8 {
    const text = std.mem.trim(u8, text_in, " \t\r\n");
    const is_hex = if (text.len % 2 == 0 and text.len > 0) blk: {
        for (text) |c| {
            if (!std.ascii.isHex(c)) break :blk false;
        }
        break :blk true;
    } else false;
    if (is_hex) {
        const out = alloc.alloc(u8, text.len / 2) catch return null;
        _ = std.fmt.hexToBytes(out, text) catch {
            alloc.free(out);
            return null;
        };
        return out;
    }
    const dec = std.base64.standard.Decoder;
    const size = dec.calcSizeForSlice(text) catch {
        const url = std.base64.url_safe_no_pad.Decoder;
        const s2 = url.calcSizeForSlice(text) catch return null;
        const o2 = alloc.alloc(u8, s2) catch return null;
        url.decode(o2, text) catch {
            alloc.free(o2);
            return null;
        };
        return o2;
    };
    const out = alloc.alloc(u8, size) catch return null;
    dec.decode(out, text) catch {
        alloc.free(out);
        return null;
    };
    return out;
}

/// 解析公钥环：支持 hex/base64 公钥列表（逗号 / 分号 / 空白分隔），全部须为 32 字节。
/// 空文本 → 返回空列表（调用方据此视为未配置公钥）。
pub fn parsePubkeys(alloc: std.mem.Allocator, pubkey_text: []const u8) Error![][]const u8 {
    var out: std.ArrayListUnmanaged([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, pubkey_text, " \t\r\n,;");
    while (it.next()) |tok| {
        const raw = decodeKeyAlloc(alloc, tok) orelse return error.PubkeyInvalid;
        if (raw.len != 32) return error.PubkeyInvalid;
        var pk_arr: [32]u8 = undefined;
        @memcpy(&pk_arr, raw);
        _ = std.crypto.sign.Ed25519.PublicKey.fromBytes(pk_arr) catch return error.PubkeyInvalid;
        out.append(alloc, raw) catch return error.OutOfMemory;
    }
    return out.toOwnedSlice(alloc) catch error.OutOfMemory;
}

/// 解析 `.sig`：兼容单签名 hex/base64 文本，也接受多签信封 JSON：
/// `{"version":1,"alg":"ed25519","signatures":["<hex/base64>", ...]}`。
pub fn parseSignatures(alloc: std.mem.Allocator, sig_text: []const u8) Error![][]const u8 {
    const trimmed = std.mem.trim(u8, sig_text, " \t\r\n");
    if (trimmed.len == 0) return error.SignatureInvalid;
    var out: std.ArrayListUnmanaged([]const u8) = .empty;
    if (trimmed[0] == '{') {
        const parsed = std.json.parseFromSlice(std.json.Value, alloc, trimmed, .{}) catch return error.SignatureInvalid;
        if (parsed.value != .object) return error.SignatureInvalid;
        const o = parsed.value.object;
        if (o.get("alg")) |alg| {
            if (alg != .string or !std.mem.eql(u8, alg.string, "ed25519")) return error.SignatureInvalid;
        }
        const list = o.get("signatures") orelse return error.SignatureInvalid;
        if (list != .array or list.array.items.len == 0) return error.SignatureInvalid;
        for (list.array.items) |item| {
            if (item != .string) return error.SignatureInvalid;
            const raw = decodeKeyAlloc(alloc, item.string) orelse return error.SignatureInvalid;
            if (raw.len != 64) return error.SignatureInvalid;
            out.append(alloc, raw) catch return error.OutOfMemory;
        }
    } else {
        const raw = decodeKeyAlloc(alloc, trimmed) orelse return error.SignatureInvalid;
        if (raw.len != 64) return error.SignatureInvalid;
        out.append(alloc, raw) catch return error.OutOfMemory;
    }
    return out.toOwnedSlice(alloc) catch error.OutOfMemory;
}

/// v0.13.0：keyring 公钥轮换验签。任一受信公钥 + 任一随附签名匹配即通过（重叠轮换窗口）。
/// 配置了公钥后：缺签名 `SignatureMissing`，全部不匹配 `SignatureInvalid`。
pub fn verifyKeyring(
    alloc: std.mem.Allocator,
    registry_bytes: []const u8,
    sig_text: ?[]const u8,
    pubkey_text: ?[]const u8,
) Error!VerifyOutcome {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();

    const pk_text = pubkey_text orelse return .{ .result = .no_pubkey };
    const pks = try parsePubkeys(a, pk_text);
    if (pks.len == 0) {
        if (std.mem.trim(u8, pk_text, " \t\r\n,;").len == 0) return .{ .result = .no_pubkey };
        return error.PubkeyInvalid;
    }
    const st = sig_text orelse return error.SignatureMissing;
    const sigs = try parseSignatures(a, st);

    for (pks, 0..) |pk_raw, ki| {
        var pk_arr: [32]u8 = undefined;
        @memcpy(&pk_arr, pk_raw);
        const pk = std.crypto.sign.Ed25519.PublicKey.fromBytes(pk_arr) catch continue;
        for (sigs) |sig_raw| {
            var sig_arr: [64]u8 = undefined;
            @memcpy(&sig_arr, sig_raw);
            const sig = std.crypto.sign.Ed25519.Signature.fromBytes(sig_arr);
            sig.verify(registry_bytes, pk) catch continue;
            var h: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(pk_raw, &h, .{});
            var fp: [16]u8 = undefined;
            _ = std.fmt.bufPrint(&fp, "{x}", .{h[0..8]}) catch unreachable;
            return .{ .result = .verified, .key_fingerprint = fp, .has_fingerprint = true, .key_index = ki };
        }
    }
    return error.SignatureInvalid;
}

/// 校验 registry 字节的 detached 签名（keyring 支持单/多公钥、单/多签名；保持原返回枚举）。
pub fn verifySignature(
    registry_bytes: []const u8,
    sig_text: ?[]const u8,
    pubkey_text: ?[]const u8,
) Error!VerifyResult {
    const outcome = try verifyKeyring(std.heap.page_allocator, registry_bytes, sig_text, pubkey_text);
    return outcome.result;
}

fn decodeSeedHex(alloc: std.mem.Allocator, seed_text: []const u8) Error![32]u8 {
    const raw = decodeKeyAlloc(alloc, seed_text) orelse return error.PubkeyInvalid;
    defer alloc.free(raw);
    if (raw.len != 32) return error.PubkeyInvalid;
    var seed: [32]u8 = undefined;
    @memcpy(&seed, raw);
    return seed;
}

/// 用 32 字节种子（hex/base64，与 `zilt-keygen` 的 SECRET_KEY_HEX 一致）对索引字节签名，
/// 返回 hex 签名（128 字符）。
pub fn signRegistryHex(alloc: std.mem.Allocator, registry_bytes: []const u8, seed_text: []const u8) Error![]u8 {
    const seed = try decodeSeedHex(alloc, seed_text);
    const kp = std.crypto.sign.Ed25519.KeyPair.generateDeterministic(seed) catch return error.PubkeyInvalid;
    const sig = kp.sign(registry_bytes, null) catch return error.SignatureInvalid;
    const out = alloc.alloc(u8, 128) catch return error.OutOfMemory;
    _ = std.fmt.bufPrint(out, "{x}", .{sig.toBytes()}) catch return error.OutOfMemory;
    return out;
}

/// 用多个种子签名并返回 `.sig` 内容：单种子返回裸 hex，多种子返回多签信封 JSON。
/// 支持轮换期「一份索引同时携带新旧两把签名」。
pub fn signRegistryMulti(alloc: std.mem.Allocator, registry_bytes: []const u8, seeds_csv: []const u8) Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    var sigs: std.ArrayListUnmanaged([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, seeds_csv, ",; \t\r\n");
    while (it.next()) |s| {
        const one = try signRegistryHex(a, registry_bytes, s);
        sigs.append(a, one) catch return error.OutOfMemory;
    }
    if (sigs.items.len == 0) return error.PubkeyInvalid;
    if (sigs.items.len == 1) return alloc.dupe(u8, sigs.items[0]) catch error.OutOfMemory;
    const doc = struct {
        version: u32 = 1,
        alg: []const u8 = "ed25519",
        signatures: []const []const u8,
    }{ .signatures = sigs.items };
    return std.json.Stringify.valueAlloc(alloc, doc, .{ .whitespace = .indent_2 }) catch error.OutOfMemory;
}

// ---------------------------------------------------------------------------
// v0.13.0：防回滚 / 历史不可篡改校验（纯逻辑）
// ---------------------------------------------------------------------------

/// 校验 `next` 相对 `prev` 不丢失/篡改已发布历史，且 `sequence` 不回退。
/// - `sequence` 变小 → `RollbackSequence`；
/// - 插件被删 → `PluginRemoved`；旧版本号消失 → `VersionRemoved`；
/// - 已发布版本的 `checksum` / `rev` 被改写 → `VersionTampered`。
pub fn verifyTransition(prev: Registry, next: Registry) Error!void {
    if (next.sequence < prev.sequence) return error.RollbackSequence;
    for (prev.plugins) |pp| {
        const np = next.find(pp.name) orelse return error.PluginRemoved;
        if (!std.mem.eql(u8, np.repo, pp.repo)) return error.VersionTampered;
        for (pp.versions) |pv| {
            var found: ?Version = null;
            for (np.versions) |nv| {
                if (std.mem.eql(u8, nv.version, pv.version)) {
                    found = nv;
                    break;
                }
            }
            const nv = found orelse return error.VersionRemoved;
            if (!std.mem.eql(u8, nv.checksum, pv.checksum) or !std.mem.eql(u8, nv.rev, pv.rev)) {
                return error.VersionTampered;
            }
            // 已发布的预编译 targets 不可删除或篡改 url/sha256（允许追加新的平台 target）
            for (pv.targets) |pt| {
                var found_t = false;
                for (nv.targets) |nt| {
                    if (std.mem.eql(u8, nt.target, pt.target)) {
                        found_t = true;
                        if (!std.mem.eql(u8, nt.url, pt.url) or !std.mem.eql(u8, nt.sha256, pt.sha256)) {
                            return error.VersionTampered;
                        }
                        break;
                    }
                }
                if (!found_t) return error.VersionTampered;
            }
        }
    }
}

// ---------------------------------------------------------------------------
// v0.13.0：多源列表解析与合并（优先级 / 去重）
// ---------------------------------------------------------------------------

pub const SourceSpec = struct {
    loc: []const u8,
    /// 可选按源固定公钥（`loc|pubkey` 语法）；null 时用全局公钥 env。
    pubkey: ?[]const u8 = null,
};

/// 解析源列表：`multi`（`ZILT_PLUGIN_REGISTRIES`）优先，以 `;` 或换行分隔（不拆 `,` 或 `:`，
/// 避免破坏 URL / Windows 盘符）；支持 `loc|pubkey` 内联钉住公钥，按 `loc` 去重保留首个（高优先级）。
/// `multi` 为空时回退 `single`（`ZILT_PLUGIN_REGISTRY`），再回退 `default_loc`。
pub fn parseSources(alloc: std.mem.Allocator, multi: ?[]const u8, single: ?[]const u8, default_loc: []const u8) Error![]SourceSpec {
    var out: std.ArrayListUnmanaged(SourceSpec) = .empty;
    if (multi) |m| {
        var it = std.mem.tokenizeAny(u8, m, ";\r\n");
        while (it.next()) |raw| {
            const item = std.mem.trim(u8, raw, " \t");
            if (item.len == 0) continue;
            var loc = item;
            var pk: ?[]const u8 = null;
            if (std.mem.indexOfScalar(u8, item, '|')) |bar| {
                loc = std.mem.trim(u8, item[0..bar], " \t");
                const p = std.mem.trim(u8, item[bar + 1 ..], " \t");
                if (p.len > 0) pk = p;
            }
            if (loc.len == 0) continue;
            var exists = false;
            for (out.items) |s| {
                if (std.mem.eql(u8, s.loc, loc)) exists = true;
            }
            if (exists) continue;
            out.append(alloc, .{
                .loc = alloc.dupe(u8, loc) catch return error.OutOfMemory,
                .pubkey = if (pk) |p| (alloc.dupe(u8, p) catch return error.OutOfMemory) else null,
            }) catch return error.OutOfMemory;
        }
    }
    if (out.items.len > 0) return out.toOwnedSlice(alloc) catch error.OutOfMemory;

    const fallback = if (single) |s| (if (std.mem.trim(u8, s, " \t\r\n").len > 0) std.mem.trim(u8, s, " \t\r\n") else default_loc) else default_loc;
    out.append(alloc, .{ .loc = alloc.dupe(u8, fallback) catch return error.OutOfMemory }) catch return error.OutOfMemory;
    return out.toOwnedSlice(alloc) catch error.OutOfMemory;
}

pub const LoadedSource = struct {
    loc: []const u8,
    reg: Registry,
    /// 原始索引字节 sha256（hex，64 字符）——lock 记录索引摘要。
    index_sha256: []const u8,
    verify_status: VerifyResult = .no_pubkey,
    key_fingerprint: []const u8 = "",
};

pub const SourceHit = struct {
    source_index: usize,
    plugin: Plugin,
};

/// 按源优先级查找插件名：第一个声明该名字的源胜出（同名去重）。
pub fn mergedFind(sources: []const LoadedSource, name: []const u8) ?SourceHit {
    for (sources, 0..) |s, i| {
        if (s.reg.find(name)) |p| return .{ .source_index = i, .plugin = p };
    }
    return null;
}

/// 跨源搜索：按源优先级顺序输出、按插件名去重（同名不重复出现）。
pub fn mergedSearch(alloc: std.mem.Allocator, sources: []const LoadedSource, keyword: []const u8) Error![]Plugin {
    var out: std.ArrayListUnmanaged(Plugin) = .empty;
    for (sources) |s| {
        for (s.reg.plugins) |p| {
            if (keyword.len != 0 and !matches(p, keyword)) continue;
            var dup = false;
            for (out.items) |seen| {
                if (std.mem.eql(u8, seen.name, p.name)) dup = true;
            }
            if (dup) continue;
            out.append(alloc, p) catch return error.OutOfMemory;
        }
    }
    return out.toOwnedSlice(alloc) catch error.OutOfMemory;
}

/// `name[@version]` → 拆分（无 '@' 时 version = null）。
pub const Query = struct { name: []const u8, version: ?[]const u8 };

pub fn parseQuery(s: []const u8) Query {
    if (std.mem.indexOfScalar(u8, s, '@')) |at| {
        if (at > 0 and at + 1 < s.len) return .{ .name = s[0..at], .version = s[at + 1 ..] };
    }
    return .{ .name = s, .version = null };
}

/// 是否像 registry 短名（不含路径分隔符 / 协议 / 盘符）——CLI 用它区分
/// 「registry 名字」与「git URL / 本地路径」。
pub fn looksLikeRegistryName(s: []const u8) bool {
    if (s.len == 0) return false;
    if (std.mem.indexOfAny(u8, s, "/\\") != null) return false;
    if (std.mem.indexOf(u8, s, "://") != null) return false;
    const q = parseQuery(s);
    if (q.name.len == 0) return false;
    if (std.mem.indexOfScalar(u8, q.name, '.') != null) return false; // 文件名/域名形态留给本地路径
    for (q.name) |c| {
        if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-') return false;
    }
    return std.ascii.isLower(q.name[0]);
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

const sample =
    \\{
    \\  "version": 1,
    \\  "updated_at": "2026-12-01T00:00:00Z",
    \\  "plugins": [
    \\    {"name": "github", "description": "GitHub REST 工具", "repo": "https://github.com/o/zilt-plugin-github",
    \\     "categories": ["network"],
    \\     "versions": [
    \\       {"version": "0.1.0", "rev": "v0.1.0", "checksum": "sha256:aa", "permissions": {"fs": [], "http": ["https://api.github.com/**"]}},
    \\       {"version": "0.2.0", "rev": "v0.2.0", "permissions": {"http": ["https://api.github.com/**", "https://gist.github.com/**"]}}
    \\     ]},
    \\    {"name": "rss", "description": "RSS 拉取", "repo": "https://github.com/o/zilt-plugin-rss", "categories": ["network", "data"],
    \\     "versions": [{"version": "1.0.0", "rev": "v1.0.0"}]}
    \\  ]
    \\}
;

test "v0.7.7: registry 解析 + find/pick 最高版本" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const r = try parse(a, sample);
    try testing.expectEqual(@as(u32, 1), r.version);
    try testing.expectEqual(@as(usize, 2), r.plugins.len);

    const gh = r.find("github").?;
    const latest = gh.pick(null).?;
    try testing.expectEqualStrings("0.2.0", latest.version);
    try testing.expectEqualStrings("v0.2.0", latest.rev);
    try testing.expectEqual(@as(usize, 2), latest.permissions.http.len);

    const pinned = gh.pick("0.1.0").?;
    try testing.expectEqualStrings("sha256:aa", pinned.checksum);
    try testing.expect(pinned.permissions.fs.len == 0);

    try testing.expect(gh.pick("9.9.9") == null);
    try testing.expect(r.find("nope") == null);
}

test "v0.7.7: search 按 name/description/categories（大小写不敏感）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try parse(a, sample);

    try testing.expectEqual(@as(usize, 1), (try r.search(a, "GITHUB")).len);
    try testing.expectEqual(@as(usize, 1), (try r.search(a, "rss")).len);
    try testing.expectEqual(@as(usize, 2), (try r.search(a, "network")).len);
    try testing.expectEqual(@as(usize, 2), (try r.search(a, "")).len);
    try testing.expectEqual(@as(usize, 0), (try r.search(a, "zzz")).len);
}

test "v0.7.7: semver 比较 + 非法版本不炸" {
    try testing.expectEqual(std.math.Order.lt, cmpSemver("0.1.0", "0.2.0"));
    try testing.expectEqual(std.math.Order.gt, cmpSemver("1.0.0", "0.9.9"));
    try testing.expectEqual(std.math.Order.eq, cmpSemver("1.2.3", "1.2.3"));
    try testing.expectEqual(std.math.Order.eq, cmpSemver("1.2.3-beta.1", "1.2.3"));

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try parse(a,
        \\{"version":1,"plugins":[{"name":"p","repo":"x","versions":[{"version":"weird"},{"version":"1.10.0"},{"version":"1.9.0"}]}]}
    );
    try testing.expectEqualStrings("1.10.0", r.find("p").?.pick(null).?.version);
}

test "v0.7.7: 版本号/字段校验" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.UnsupportedVersion, parse(a, "{\"version\":9,\"plugins\":[]}"));
    try testing.expectError(error.InvalidJson, parse(a, "[]"));
    try testing.expectError(error.InvalidJson, parse(a, "{\"plugins\":[{\"name\":\"p\"}]}"));
}

test "v0.7.7: ed25519 验签（配置公钥 → 强制）" {
    const kp = std.crypto.sign.Ed25519.KeyPair.generate(testing.io);
    const msg = "{\"version\":1,\"plugins\":[]}";
    const sig = kp.sign(msg, null) catch unreachable;

    const pk_hex = try std.fmt.allocPrint(testing.allocator, "{x}", .{kp.public_key.toBytes()});
    defer testing.allocator.free(pk_hex);
    const sig_hex = try std.fmt.allocPrint(testing.allocator, "{x}", .{sig.toBytes()});
    defer testing.allocator.free(sig_hex);

    try testing.expectEqual(VerifyResult.verified, try verifySignature(msg, sig_hex, pk_hex));
    // 未配置公钥 → 只标记 unsigned（不阻塞）
    try testing.expectEqual(VerifyResult.no_pubkey, try verifySignature(msg, sig_hex, null));
    // 配了公钥但 registry 无签名 → 拒绝
    try testing.expectError(error.SignatureMissing, verifySignature(msg, null, pk_hex));
    // 内容被改 → 拒绝
    try testing.expectError(error.SignatureInvalid, verifySignature("{\"version\":1}", sig_hex, pk_hex));
    // 公钥非法
    try testing.expectError(error.PubkeyInvalid, verifySignature(msg, sig_hex, "zz"));

    // base64 形态同样可用
    const enc = std.base64.standard.Encoder;
    const pk_b64 = try testing.allocator.alloc(u8, enc.calcSize(32));
    defer testing.allocator.free(pk_b64);
    _ = enc.encode(pk_b64, &kp.public_key.toBytes());
    const sig_b64 = try testing.allocator.alloc(u8, enc.calcSize(64));
    defer testing.allocator.free(sig_b64);
    _ = enc.encode(sig_b64, &sig.toBytes());
    try testing.expectEqual(VerifyResult.verified, try verifySignature(msg, sig_b64, pk_b64));
}

test "v0.7.7: parseQuery / looksLikeRegistryName 分流" {
    const q = parseQuery("github@0.1.0");
    try testing.expectEqualStrings("github", q.name);
    try testing.expectEqualStrings("0.1.0", q.version.?);
    try testing.expect(parseQuery("github").version == null);

    try testing.expect(looksLikeRegistryName("github"));
    try testing.expect(looksLikeRegistryName("github@0.1.0"));
    try testing.expect(!looksLikeRegistryName("owner/repo"));
    try testing.expect(!looksLikeRegistryName("../local"));
    try testing.expect(!looksLikeRegistryName("C:/x"));
    try testing.expect(!looksLikeRegistryName("https://x/y"));
    try testing.expect(!looksLikeRegistryName("plugin.json"));
}

// ---------------------------------------------------------------------------
// v2
// ---------------------------------------------------------------------------

const hex64 = "abababababababababababababababababababababababababababababababab";
const checksum_v2 = "sha256:" ++ hex64;

fn v2Doc(alloc: std.mem.Allocator, extra_plugin: []const u8) ![]u8 {
    return std.fmt.allocPrint(alloc,
        \\{{"version":2,"updated_at":"2026-12-01T00:00:00Z","plugins":[
        \\{{"name":"beta","description":"b","repo":"../beta","categories":["b","a"],"versions":[
        \\  {{"version":"1.0.0","rev":"v1","checksum":"{s}","permissions":{{"fs":["appData/**"],"http":[]}},"min_zilt":"0.8.0","sandbox":"optional"}},
        \\  {{"version":"1.2.0","checksum":"{s}","min_zilt":"0.8.0-rc.1","sandbox":"required"}}
        \\]}}
        \\{s}
        \\]}}
    , .{ checksum_v2, checksum_v2, extra_plugin });
}

test "v0.8: registry v2 解析 + 元数据保留" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try parse(a, try v2Doc(a, ""));
    try testing.expectEqual(@as(u32, 2), r.version);
    const p = r.find("beta").?;
    try testing.expectEqualStrings("../beta", p.repo);
    try testing.expectEqual(@as(usize, 2), p.versions.len);
    try testing.expectEqualStrings("0.8.0", p.versions[0].min_zilt);
    try testing.expectEqualStrings("required", p.versions[1].sandbox);
    try testing.expectEqualStrings("1.2.0", p.pick(null).?.version);
}

test "v0.8: registry v2 拒绝重复插件/版本" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dup_plugin = try v2Doc(a, ",{\"name\":\"beta\",\"repo\":\"../beta\",\"versions\":[]}");
    try testing.expectError(error.DuplicatePlugin, parse(a, dup_plugin));
    const dup_version =
        \\{"version":2,"plugins":[{"name":"p","repo":"r","versions":[
        \\ {"version":"1.0.0","checksum":"sha256:aaaa","min_zilt":"0.8.0"}
        \\]}]}
    ;
    try testing.expectError(error.InvalidChecksum, parse(a, dup_version));
    const dup_version2 = try std.fmt.allocPrint(a,
        \\{{"version":2,"plugins":[{{"name":"p","repo":"r","versions":[
        \\ {{"version":"1.0.0","checksum":"{s}","min_zilt":"0.8.0"}},
        \\ {{"version":"1.0.0","checksum":"{s}","min_zilt":"0.8.0"}}
        \\]}}]}}
    , .{ checksum_v2, checksum_v2 });
    try testing.expectError(error.DuplicateVersion, parse(a, dup_version2));
}

test "v0.8: registry v2 字段校验" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { json: []const u8, want: anyerror }{
        .{ .json = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"\",\"versions\":[]}]}", .want = error.InvalidRepo },
        .{ .json = "{\"version\":2,\"plugins\":[{\"name\":\"../evil\",\"repo\":\"r\",\"versions\":[]}]}", .want = error.InvalidPluginName },
        .{ .json = "{\"version\":2,\"plugins\":[{\"name\":\"Bad_Name\",\"repo\":\"r\",\"versions\":[]}]}", .want = error.InvalidPluginName },
        .{ .json = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"categories\":[\"\"],\"versions\":[]}]}", .want = error.InvalidCategories },
        .{ .json = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"categories\":[\"a\",\"a\"],\"versions\":[]}]}", .want = error.InvalidCategories },
        .{ .json = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"checksum\":\"sha256:zz\",\"min_zilt\":\"0.8.0\"}]}]}", .want = error.InvalidChecksum },
        .{ .json = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"checksum\":\"sha256:" ++ hex64 ++ "\",\"min_zilt\":\"0.8\"}]}]}", .want = error.InvalidMinZilt },
        .{ .json = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"checksum\":\"sha256:" ++ hex64 ++ "\",\"min_zilt\":\"0.8.0\",\"sandbox\":\"strict\"}]}]}", .want = error.InvalidSandbox },
        .{ .json = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"checksum\":\"sha256:" ++ hex64 ++ "\",\"min_zilt\":\"0.8.0\",\"permissions\":{\"fs\":\"appData/**\"}}]}]}", .want = error.InvalidPermissions },
    };
    for (cases) |case| try testing.expectError(case.want, parse(a, case.json));
    // v1 仍为宽松（缺 checksum/min_zilt/sandbox 合法），但插件名与 v2 同规则校验
    _ = try parse(a,
        \\{"version":1,"plugins":[{"name":"p","repo":"r","versions":[{"version":"1.0.0"}]}]}
    );
    try testing.expectError(error.InvalidPluginName, parse(a,
        \\{"version":1,"plugins":[{"name":"../evil","repo":"r","versions":[{"version":"1.0.0"}]}]}
    ));
    try testing.expectError(error.InvalidPluginName, parse(a,
        \\{"version":1,"plugins":[{"name":"Evil Name","repo":"r","versions":[{"version":"1.0.0"}]}]}
    ));
}

test "v0.8: supportsZilt 硬门槛" {
    try testing.expect(supportsZilt("0.8.4", ""));
    try testing.expect(supportsZilt("0.8.4", "0.8.0"));
    try testing.expect(supportsZilt("1.0.0", "0.9.9"));
    try testing.expect(!supportsZilt("0.8.4", "0.8.5"));
    try testing.expect(!supportsZilt("0.7.9", "0.8.0"));
    try testing.expect(!supportsZilt("0.8.4", "not-a-version"));
    try testing.expect(!supportsZilt("nope", "0.8.0"));
    try testing.expect(supportsZilt("0.8.4-beta.1", "0.8.4"));
}

test "v0.8: resolveRepo 相对/绝对/URL" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const local = Registry{ .base_dir = if (@import("builtin").os.tag == .windows) "D:/regs/registry.json" else "/regs/registry.json" };
    try testing.expectEqualStrings("https://x/y.git", try resolveRepo(a, local, "https://x/y.git"));
    const parent_rel = try resolveRepo(a, local, "../abs");
    try testing.expect(std.mem.endsWith(u8, parent_rel, "abs"));
    const rel = try resolveRepo(a, local, "./plug");
    try testing.expect(std.mem.endsWith(u8, rel, "plug"));
    const drive = try resolveRepo(a, local, "C:/x");
    try testing.expectEqualStrings("C:/x", drive);

    const url = Registry{ .base_dir = "https://host/regs/registry.json" };
    try testing.expectEqualStrings("https://host/regs/plug", try resolveRepo(a, url, "plug"));
    try testing.expectEqualStrings("https://host/regs/plug", try resolveRepo(a, url, "./plug"));
}

test "v0.8: render 确定性（排序 + 版本降序 + 结尾换行）" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try parse(a, try v2Doc(a, ",{\"name\":\"alpha\",\"description\":\"a\",\"repo\":\"r\",\"categories\":[\"z\",\"a\"],\"versions\":[]}"));
    const one = try render(a, r);
    const two = try render(a, r);
    try testing.expectEqualStrings(one, two);
    try testing.expect(std.mem.endsWith(u8, one, "}\n"));
    try testing.expect(std.mem.startsWith(u8, one, "{\n  \"version\": 2,"));
    const alpha = std.mem.indexOf(u8, one, "\"name\": \"alpha\"").?;
    const beta = std.mem.indexOf(u8, one, "\"name\": \"beta\"").?;
    try testing.expect(alpha < beta);
    const v12 = std.mem.indexOf(u8, one, "\"version\": \"1.2.0\"").?;
    const v10 = std.mem.indexOf(u8, one, "\"version\": \"1.0.0\"").?;
    try testing.expect(v12 < v10);
    try testing.expect(std.mem.indexOf(u8, one, "\"categories\": [") != null);
}

test "v0.13.0: pickConstraint 版本范围 + min_zilt 硬门槛" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try parse(a,
        \\{"version":2,"plugins":[{"name":"p","repo":"r","versions":[
        \\ {"version":"1.0.0","checksum":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","min_zilt":"0.8.0"},
        \\ {"version":"1.5.0","checksum":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","min_zilt":"0.12.5"},
        \\ {"version":"2.0.0","checksum":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","min_zilt":"0.8.0"}
        \\]}]}
    );
    const p = r.find("p").?;
    // 1.5.0 受 min_zilt=0.12.5 限制：当前 0.12.0 不可选；2.0.0 超出 ^1.0.0 范围
    const v1 = (try p.pickConstraint("^1.0.0", "0.12.0")).?;
    try testing.expectEqualStrings("1.0.0", v1.version);
    const v2 = (try p.pickConstraint("^1.0.0", "0.12.5")).?;
    try testing.expectEqualStrings("1.5.0", v2.version);
    try testing.expect((try p.pickConstraint("^3.0.0", "0.12.5")) == null);
    try testing.expect((try p.pickConstraint(null, "0.8.0")).?.version.len > 0);
    try testing.expectError(error.InvalidConstraint, p.pickConstraint("^^1.0.0", "0.12.5"));
    // 兼容旧 pick：精确优先，精确未命中可命中范围
    try testing.expectEqualStrings("2.0.0", p.pick("2.0.0").?.version);
    try testing.expectEqualStrings("1.5.0", p.pick("~1.5.0").?.version);
}

test "v0.13.0: keyring 公钥轮换与多签信封" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var seed1: [32]u8 = @splat(0x11);
    var seed2: [32]u8 = @splat(0x22);
    seed1[31] = 1;
    seed2[31] = 2;
    const s1_hex = try std.fmt.allocPrint(a, "{x}", .{seed1});
    const s2_hex = try std.fmt.allocPrint(a, "{x}", .{seed2});
    const kp1 = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(seed1);
    const kp2 = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(seed2);
    const pk1_hex = try std.fmt.allocPrint(a, "{x}", .{kp1.public_key.toBytes()});
    const pk2_hex = try std.fmt.allocPrint(a, "{x}", .{kp2.public_key.toBytes()});

    const msg = "{\"version\":2,\"plugins\":[]}";

    // 单签：用 key2 签，keyring = pk1,pk2（轮换重叠窗口）→ 命中第 2 把公钥
    const sig2 = try signRegistryHex(a, msg, s2_hex);
    const out_overlap = try verifyKeyring(testing.allocator, msg, sig2, try std.fmt.allocPrint(a, "{s},{s}", .{ pk1_hex, pk2_hex }));
    try testing.expectEqual(VerifyResult.verified, out_overlap.result);
    try testing.expectEqual(@as(?usize, 1), out_overlap.key_index);
    try testing.expect(out_overlap.has_fingerprint);

    // 多签信封：一份 .sig 同时带 key1 + key2 签名 → 只配 pk2 或只配 pk1 都通过
    const env = try signRegistryMulti(a, msg, try std.fmt.allocPrint(a, "{s},{s}", .{ s1_hex, s2_hex }));
    const only_new = try verifyKeyring(testing.allocator, msg, env, pk2_hex);
    try testing.expectEqual(VerifyResult.verified, only_new.result);
    const only_old = try verifyKeyring(testing.allocator, msg, env, pk1_hex);
    try testing.expectEqual(VerifyResult.verified, only_old.result);

    // 只含 key2 的签名，keyring 只有 pk1 → 拒绝
    try testing.expectError(error.SignatureInvalid, verifyKeyring(testing.allocator, msg, sig2, pk1_hex));
    // 内容篡改 → 拒绝
    try testing.expectError(error.SignatureInvalid, verifyKeyring(testing.allocator, "{\"version\":2}", env, pk1_hex));
    // 配置了 keyring 但缺 .sig → 拒绝；未配置 → no_pubkey
    try testing.expectError(error.SignatureMissing, verifyKeyring(testing.allocator, msg, null, pk1_hex));
    try testing.expectEqual(VerifyResult.no_pubkey, (try verifyKeyring(testing.allocator, msg, sig2, null)).result);
}

test "v0.13.0: sequence 渲染解析与 verifyTransition 防回滚" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base_json =
        \\{"version":2,"sequence":5,"plugins":[{"name":"a","repo":"r","versions":[
        \\ {"version":"1.0.0","rev":"sha1","checksum":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","min_zilt":"0.8.0"}
        \\]}]}
    ;
    const prev = try parse(a, base_json);
    try testing.expectEqual(@as(u64, 5), prev.sequence);
    const rendered = try render(a, prev);
    try testing.expect(std.mem.indexOf(u8, rendered, "\"sequence\": 5") != null);
    try testing.expectEqual(@as(u64, 5), (try parse(a, rendered)).sequence);
    const seq0 = try render(a, Registry{});
    try testing.expect(std.mem.indexOf(u8, seq0, "sequence") == null);

    // 合法推进：加新版本、sequence 递增
    const good_json = try std.fmt.allocPrint(a,
        \\{{"version":2,"sequence":6,"plugins":[{{"name":"a","repo":"r","versions":[
        \\ {{"version":"1.0.0","rev":"sha1","checksum":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","min_zilt":"0.8.0"}},
        \\ {{"version":"1.1.0","rev":"sha2","checksum":"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","min_zilt":"0.8.0"}}
        \\]}}]}}
    , .{});
    try verifyTransition(prev, try parse(a, good_json));

    // 回滚 sequence
    try testing.expectError(error.RollbackSequence, verifyTransition(prev, try parse(a, "{\"version\":2,\"sequence\":4,\"plugins\":[]}")));
    // 删除插件
    try testing.expectError(error.PluginRemoved, verifyTransition(prev, Registry{ .version = 2, .sequence = 5 }));
    // 删除已发布版本
    try testing.expectError(error.VersionRemoved, verifyTransition(prev, try parse(a, "{\"version\":2,\"sequence\":5,\"plugins\":[{\"name\":\"a\",\"repo\":\"r\",\"versions\":[]}]}")));
    // 篡改已发布版本 checksum（即使 sequence 变大也拒绝）
    const tampered = try std.fmt.allocPrint(a,
        \\{{"version":2,"sequence":9,"plugins":[{{"name":"a","repo":"r","versions":[
        \\ {{"version":"1.0.0","rev":"sha1","checksum":"sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","min_zilt":"0.8.0"}}
        \\]}}]}}
    , .{});
    try testing.expectError(error.VersionTampered, verifyTransition(prev, try parse(a, tampered)));
}

test "v0.13.0: 多源列表优先级去重回退与合并搜索" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const specs = try parseSources(a, "a.json; b.json ;a.json\r\nc.json|deadbeef", "single.json", "default.json");
    try testing.expectEqual(@as(usize, 3), specs.len);
    try testing.expectEqualStrings("a.json", specs[0].loc);
    try testing.expectEqualStrings("b.json", specs[1].loc);
    try testing.expectEqualStrings("c.json", specs[2].loc);
    try testing.expectEqualStrings("deadbeef", specs[2].pubkey.?);
    try testing.expect(specs[0].pubkey == null);

    const from_single = try parseSources(a, null, "single.json", "default.json");
    try testing.expectEqual(@as(usize, 1), from_single.len);
    try testing.expectEqualStrings("single.json", from_single[0].loc);
    const from_default = try parseSources(a, " ; ", "", "default.json");
    try testing.expectEqualStrings("default.json", from_default[0].loc);

    const r1 = try parse(a, "{\"version\":1,\"plugins\":[{\"name\":\"dup\",\"description\":\"from-one\",\"repo\":\"r1\"},{\"name\":\"only1\",\"repo\":\"r1\"}]}");
    const r2 = try parse(a, "{\"version\":1,\"plugins\":[{\"name\":\"dup\",\"description\":\"from-two\",\"repo\":\"r2\"},{\"name\":\"only2\",\"repo\":\"r2\"}]}");
    const sources = [_]LoadedSource{
        .{ .loc = "r1.json", .reg = r1, .index_sha256 = "" },
        .{ .loc = "r2.json", .reg = r2, .index_sha256 = "" },
    };
    const hit = mergedFind(&sources, "dup").?;
    try testing.expectEqual(@as(usize, 0), hit.source_index);
    try testing.expectEqualStrings("from-one", hit.plugin.description);
    try testing.expect(mergedFind(&sources, "nope") == null);

    const hits = try mergedSearch(a, &sources, "");
    try testing.expectEqual(@as(usize, 3), hits.len); // dup 去重为 1 条，总 3 个插件
}

test "registry v2 targets：解析、渲染排序与未声明时不输出" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const no_targets_json = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"min_zilt\":\"1.0.0\",\"checksum\":\"" ++ "sha256:" ++ "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" ++ "\"}]}]}";
    const r0 = try parse(a, no_targets_json);
    const rendered0 = try render(a, r0);
    try testing.expect(std.mem.indexOf(u8, rendered0, "targets") == null);

    const json_text = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"checksum\":\"" ++ "sha256:" ++ "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" ++ "\",\"min_zilt\":\"1.0.0\",\"targets\":[" ++
        "{\"target\":\"windows-x64\",\"url\":\"https://cdn.example.com/w.zip\",\"sha256\":\"" ++ "sha256:" ++ "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}," ++
        "{\"target\":\"macos-arm64\",\"url\":\"m.zip\",\"sha256\":\"" ++ "sha256:" ++ "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc\"}" ++
        "]}]}]}";
    const r1 = try parse(a, json_text);
    try testing.expectEqual(@as(usize, 2), r1.plugins[0].versions[0].targets.len);
    const rendered1 = try render(a, r1);
    // targets 按名字典序排序：macos-arm64 在 windows-x64 前
    const pos_m = std.mem.indexOf(u8, rendered1, "macos-arm64").?;
    const pos_w = std.mem.indexOf(u8, rendered1, "windows-x64").?;
    try testing.expect(pos_m < pos_w);
    try testing.expect(std.mem.indexOf(u8, rendered1, "tree_sha256") == null);

    // 再次解析渲染结果，语义等价
    const r2 = try parse(a, rendered1);
    try testing.expectEqual(@as(usize, 2), r2.plugins[0].versions[0].targets.len);

    // selectTarget 匹配与 macOS universal 回退
    const tsel = selectTarget(r2.plugins[0].versions[0].targets, "windows-x64");
    try testing.expect(tsel != null);
    try testing.expectEqualStrings("windows-x64", tsel.?.target);
    try testing.expect(selectTarget(r2.plugins[0].versions[0].targets, "linux-x64") == null);

    const uni_json = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"min_zilt\":\"1.0.0\",\"checksum\":\"" ++ "sha256:" ++ "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" ++ "\",\"targets\":[{\"target\":\"macos-universal\",\"url\":\"u.zip\",\"sha256\":\"" ++ "sha256:" ++ "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}]}]}]}";
    const ru = try parse(a, uni_json);
    try testing.expectEqualStrings("macos-universal", selectTarget(ru.plugins[0].versions[0].targets, "macos-arm64").?.target);
}

test "registry v2 targets：非法格式与 verifyTransition 防篡改" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base_pre = "{\"version\":2,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"checksum\":\"" ++ "sha256:" ++ "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" ++ "\",\"min_zilt\":\"1.0.0\",\"targets\":[";
    const base_post = "]}]}]}";
    const bad_cases = [_][]const u8{
        "{\"target\":\"bados-x64\",\"url\":\"u\",\"sha256\":\"" ++ "sha256:" ++ "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}",
        "{\"target\":\"windows-\",\"url\":\"u\",\"sha256\":\"" ++ "sha256:" ++ "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}",
        "{\"target\":\"windows-x64\",\"url\":\"\",\"sha256\":\"" ++ "sha256:" ++ "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}",
        "{\"target\":\"windows-x64\",\"url\":\"u\",\"sha256\":\"bad\"}",
        "{\"target\":\"windows-x64\",\"url\":\"u\"}",
        "{\"target\":\"windows-x64\",\"url\":\"u\",\"sha256\":\"" ++ "sha256:" ++ "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\",\"tree_sha256\":\"bad\"}",
        // 重复 target
        "{\"target\":\"windows-x64\",\"url\":\"u1\",\"sha256\":\"" ++ "sha256:" ++ "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"},{\"target\":\"windows-x64\",\"url\":\"u2\",\"sha256\":\"" ++ "sha256:" ++ "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}",
    };
    for (bad_cases) |bc| {
        const doc = try std.fmt.allocPrint(a, "{s}{s}{s}", .{ base_pre, bc, base_post });
        try testing.expectError(error.InvalidTargets, parse(a, doc));
    }

    const doc_a = "{\"version\":2,\"sequence\":1,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"checksum\":\"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"min_zilt\":\"1.0.0\",\"targets\":[{\"target\":\"windows-x64\",\"url\":\"w.zip\",\"sha256\":\"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}]}]}]}";
    const prev = try parse(a, doc_a);
    // 不变通过
    try verifyTransition(prev, prev);
    // 改 sha256 → VersionTampered
    const doc_bad_sha = "{\"version\":2,\"sequence\":1,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"checksum\":\"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"min_zilt\":\"1.0.0\",\"targets\":[{\"target\":\"windows-x64\",\"url\":\"w.zip\",\"sha256\":\"sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc\"}]}]}]}";
    const p_bad_sha = try parse(a, doc_bad_sha);
    try testing.expectError(error.VersionTampered, verifyTransition(prev, p_bad_sha));
    // 删除 target → VersionTampered
    const doc_del = "{\"version\":2,\"sequence\":1,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"checksum\":\"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"min_zilt\":\"1.0.0\"}]}]}";
    const p_del = try parse(a, doc_del);
    try testing.expectError(error.VersionTampered, verifyTransition(prev, p_del));
    // 追加新平台 target → 允许
    const doc_add = "{\"version\":2,\"sequence\":1,\"plugins\":[{\"name\":\"p\",\"repo\":\"r\",\"versions\":[{\"version\":\"1.0.0\",\"checksum\":\"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"min_zilt\":\"1.0.0\",\"targets\":[{\"target\":\"windows-x64\",\"url\":\"w.zip\",\"sha256\":\"sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"},{\"target\":\"linux-x64\",\"url\":\"l.zip\",\"sha256\":\"sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd\"}]}]}]}";
    const p_add = try parse(a, doc_add);
    try verifyTransition(prev, p_add);
}
