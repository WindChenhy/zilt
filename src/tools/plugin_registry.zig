//! v0.7.7：静态插件 registry v1（DESIGN_v0.7.7-v0.8 §1.2）。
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

/// 默认 registry 地址（官方 registry 仓库建立前的占位值）。
/// 实际使用请用 `ZILT_PLUGIN_REGISTRY` 指向自己的静态 JSON（URL 或本地路径）。
pub const default_url = "https://raw.githubusercontent.com/zilt-plugins/registry/main/registry.json";

pub const registry_env = "ZILT_PLUGIN_REGISTRY";
pub const pubkey_env = "ZILT_PLUGIN_REGISTRY_PUBKEY";

pub const Error = error{
    InvalidJson,
    UnsupportedVersion,
    NotFound,
    VersionNotFound,
    SignatureMissing,
    SignatureInvalid,
    PubkeyInvalid,
    OutOfMemory,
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
};

pub const Plugin = struct {
    name: []const u8,
    description: []const u8 = "",
    repo: []const u8,
    categories: []const []const u8 = &.{},
    versions: []const Version = &.{},

    /// 选中版本：显式版本 > 最高 semver（非法版本号排后）。
    pub fn pick(self: Plugin, want: ?[]const u8) ?Version {
        if (want) |w| {
            for (self.versions) |v| {
                if (std.mem.eql(u8, v.version, w)) return v;
            }
            return null;
        }
        if (self.versions.len == 0) return null;
        var best = self.versions[0];
        for (self.versions[1..]) |v| {
            if (cmpSemver(v.version, best.version) == .gt) best = v;
        }
        return best;
    }
};

pub const Registry = struct {
    version: u32 = 1,
    updated_at: []const u8 = "",
    plugins: []const Plugin = &.{},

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

    const list_v = root.object.get("plugins") orelse return .{ .version = version, .updated_at = updated_at };
    if (list_v != .array) return error.InvalidJson;

    var list: std.ArrayListUnmanaged(Plugin) = .empty;
    for (list_v.array.items) |item| {
        if (item != .object) return error.InvalidJson;
        const o = item.object;
        const name = if (o.get("name")) |v| (if (v == .string) v.string else return error.InvalidJson) else return error.InvalidJson;
        const repo = if (o.get("repo")) |v| (if (v == .string) v.string else return error.InvalidJson) else return error.InvalidJson;
        var versions: std.ArrayListUnmanaged(Version) = .empty;
        if (o.get("versions")) |vv| {
            if (vv != .array) return error.InvalidJson;
            for (vv.array.items) |vi| {
                if (vi != .object) return error.InvalidJson;
                const vo = vi.object;
                const ver = if (vo.get("version")) |v| (if (v == .string) v.string else return error.InvalidJson) else return error.InvalidJson;
                var perms = lock.Perms{};
                if (vo.get("permissions")) |p| {
                    if (p != .object) return error.InvalidJson;
                    if (p.object.get("fs")) |f| perms.fs = try strList(alloc, f);
                    if (p.object.get("http")) |h| perms.http = try strList(alloc, h);
                }
                versions.append(alloc, .{
                    .version = try alloc.dupe(u8, ver),
                    .rev = try optStrDup(alloc, vo, "rev"),
                    .checksum = try optStrDup(alloc, vo, "checksum"),
                    .permissions = perms,
                    .min_zilt = try optStrDup(alloc, vo, "min_zilt"),
                    .sandbox = try optStrDup(alloc, vo, "sandbox"),
                    .description = try optStrDup(alloc, vo, "description"),
                }) catch return error.OutOfMemory;
            }
        }
        list.append(alloc, .{
            .name = try alloc.dupe(u8, name),
            .description = try optStrDup(alloc, o, "description"),
            .repo = try alloc.dupe(u8, repo),
            .categories = if (o.get("categories")) |c| try strList(alloc, c) else &.{},
            .versions = versions.items,
        }) catch return error.OutOfMemory;
    }
    return .{ .version = version, .updated_at = updated_at, .plugins = list.items };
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

/// 校验 registry 字节的 detached 签名。
/// `sig_text` 为 null = registry 未带签名（配置了公钥则拒绝）。
pub fn verifySignature(
    registry_bytes: []const u8,
    sig_text: ?[]const u8,
    pubkey_text: ?[]const u8,
) Error!VerifyResult {
    const pk_text = pubkey_text orelse return .no_pubkey;
    if (pk_text.len == 0) return .no_pubkey;

    const pk_bytes = decodeKey(pk_text) orelse return error.PubkeyInvalid;
    if (pk_bytes.len != 32) return error.PubkeyInvalid;
    var pk_arr: [32]u8 = undefined;
    @memcpy(&pk_arr, pk_bytes);
    const pk = std.crypto.sign.Ed25519.PublicKey.fromBytes(pk_arr) catch return error.PubkeyInvalid;

    const st = sig_text orelse return error.SignatureMissing;
    const sig_bytes = decodeKey(st) orelse return error.SignatureInvalid;
    if (sig_bytes.len != 64) return error.SignatureInvalid;
    var sig_arr: [64]u8 = undefined;
    @memcpy(&sig_arr, sig_bytes);
    const sig = std.crypto.sign.Ed25519.Signature.fromBytes(sig_arr);

    sig.verify(registry_bytes, pk) catch return error.SignatureInvalid;
    return .verified;
}

/// 接受 hex（首选）/ base64（标准或 urlsafe）/ base64url 无填充。
fn decodeKey(text_in: []const u8) ?[]const u8 {
    const text = std.mem.trim(u8, text_in, " \t\r\n");
    // hex
    const is_hex = if (text.len % 2 == 0 and text.len > 0) blk: {
        for (text) |c| {
            if (!std.ascii.isHex(c)) break :blk false;
        }
        break :blk true;
    } else false;
    if (is_hex) {
        const out = std.heap.page_allocator.alloc(u8, text.len / 2) catch return null;
        _ = std.fmt.hexToBytes(out, text) catch return null;
        return out;
    }
    const dec = std.base64.standard.Decoder;
    const size = dec.calcSizeForSlice(text) catch {
        const url = std.base64.url_safe_no_pad.Decoder;
        const s2 = url.calcSizeForSlice(text) catch return null;
        const o2 = std.heap.page_allocator.alloc(u8, s2) catch return null;
        url.decode(o2, text) catch return null;
        return o2;
    };
    const out = std.heap.page_allocator.alloc(u8, size) catch return null;
    dec.decode(out, text) catch return null;
    return out;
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
