//! v0.8.0：插件沙箱策略（docs/ZILT.md §4.9）。
//!
//! 三档模式（`Config.plugin_sandbox`）：
//!   - `off`  ：legacy 协作模式（仅 ACL，v0.7 行为）
//!   - `auto` ：平台尽力而为——资源限制 + 可用则 FS/网络隔离；缺依赖降级并记日志
//!   - `strict`：必须完整隔离；平台能力不足则**拒绝装载**（`SandboxUnavailable`）
//!
//! 平台映射（如实上报 `plugins.status().sandboxMode`）：
//!   | 平台 | 可用能力 | auto 结果 | strict 结果 |
//!   |---|---|---|---|
//!   | Windows | AppContainer（v0.11.3；附加 Job Object 资源限制） | `appcontainer` | `appcontainer` |
//!   | Linux | bwrap 实测可用时 | `bwrap`，不可用 → `cooperative` | 不可用则拒绝 |
//!   | macOS | sandbox-exec 实测可用时 | `sandbox-exec`，不可用 → `cooperative` | 不可用则拒绝 |
//!
//! 本模块只做**纯决策 + argv 构造**（可三平台单测），进程创建由 plugin_host 与后端完成。

const std = @import("std");
const Io = std.Io;

pub const Mode = enum {
    off,
    auto,
    strict,

    pub fn name(self: Mode) []const u8 {
        return @tagName(self);
    }

    pub fn fromString(s: []const u8) ?Mode {
        inline for (@typeInfo(Mode).@"enum".field_names) |f| {
            if (std.mem.eql(u8, f, s)) return @enumFromInt(@intFromEnum(@field(Mode, f)));
        }
        return null;
    }
};

/// manifest `sandbox` 字段（可选）。
pub const Requirement = enum {
    optional,
    required,

    pub fn fromString(s: []const u8) ?Requirement {
        inline for (@typeInfo(Requirement).@"enum".field_names) |f| {
            if (std.mem.eql(u8, f, s)) return @enumFromInt(@intFromEnum(@field(Requirement, f)));
        }
        return null;
    }
};

/// 实际生效的隔离手段（`sandboxMode` 的上报值）。
pub const Kind = enum {
    /// 仅 ACL（协作式边界，docs/ZILT.md §3.4 R-8）
    cooperative,
    /// Windows Job Object：内存上限 / 活动进程数 / 随宿主退出 kill
    job,
    /// Linux bubblewrap：unshare pid/net + 只读系统目录 + 私有 tmpfs
    bwrap,
    /// macOS sandbox-exec（SBPL）：deny default + 白名单
    sandbox_exec,
    /// Windows AppContainer（0.8.0 标 experimental，尚未实装）
    appcontainer,

    pub fn name(self: Kind) []const u8 {
        return switch (self) {
            .cooperative => "cooperative",
            .job => "job",
            .bwrap => "bwrap",
            .sandbox_exec => "sandbox-exec",
            .appcontainer => "appcontainer",
        };
    }
};

pub const Refusal = enum {
    /// strict（或 manifest required）但平台没有可用隔离手段
    capability_missing,
    /// Windows strict：AppContainer 未实装，Job Object 不足以称"完整隔离"
    appcontainer_unimplemented,

    pub fn name(self: Refusal) []const u8 {
        return switch (self) {
            .capability_missing => "SandboxUnavailable",
            .appcontainer_unimplemented => "SandboxUnavailable",
        };
    }

    pub fn detail(self: Refusal) []const u8 {
        return switch (self) {
            .capability_missing => "strict sandbox requested but platform has no usable isolation primitive",
            .appcontainer_unimplemented => "Windows strict requires AppContainer (not implemented in 0.8.0); use auto or off",
        };
    }
};

pub const Plan = union(enum) {
    run: Kind,
    refuse: Refusal,
};

/// 决策：模式 × 平台可用能力 × manifest 要求。
pub fn plan(mode: Mode, available: Kind, requirement: Requirement) Plan {
    if (mode == .off) return .{ .run = .cooperative };
    const effective: Mode = if (mode == .auto and requirement == .required) .strict else mode;
    if (effective == .auto) return .{ .run = available };
    // strict
    return switch (available) {
        .cooperative => .{ .refuse = .capability_missing },
        .job => .{ .refuse = .appcontainer_unimplemented },
        .bwrap, .sandbox_exec, .appcontainer => .{ .run = available },
    };
}

/// 探测本机**可用**的隔离手段（平台后端在 init 时调用一次）。
/// 自带 Io 实例：调用点遍布三平台 init（各自持有不同 Io 形态），避免参数耦合。
///
/// 「存在 ≠ 可用」：macOS 15.8 的 GitHub runner 上 `/usr/bin/sandbox-exec` 文件还在，
/// 但带 profile 启动时直接 `Abort trap: 6`（v0.8.4 CI 实证：插件一 spawn 就 SIGABRT，
/// 宿主表现为握手超时）。bwrap 同理——容器里没有 user namespace 时 exit 1。
/// 因此这里真跑一次最小命令，失败即降级 cooperative（如实写进 sandboxMode）。
pub fn detect() Kind {
    var threaded: Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    switch (@import("builtin").os.tag) {
        // v0.11.3：Windows 改为 AppContainer（强制文件/网络隔离，strict 可用）
        .windows => return .appcontainer,
        .macos => return if (sandboxExecUsable(io)) .sandbox_exec else .cooperative,
        else => return if (bwrapUsable(io)) .bwrap else .cooperative,
    }
}

fn exists(io: Io, path: []const u8) bool {
    if (Io.Dir.cwd().access(io, path, .{})) |_| return true else |_| return false;
}

/// 用**真实** wrapArgv 生成启动器，跑一个必然成功的命令：
/// `sandbox-exec -p <生产同款 SBPL> /usr/bin/true`（root 传 "/usr"）。
fn sandboxExecUsable(io: Io) bool {
    if (!exists(io, "/usr/bin/sandbox-exec")) return false;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const argv = wrapArgv(arena.allocator(), .sandbox_exec, "/usr", &.{"/usr/bin/true"}, io) catch return false;
    return runQuietly(io, argv);
}

/// `bwrap --ro-bind / / --unshare-net <true>` 能否跑通。
/// 关键在 `--unshare-net`：GitHub runner 的容器里没有 NET_ADMIN，bwrap 建 netns 后
/// 配 loopback 失败（`loopback: Failed RTM_NEWADDR: Operation not permitted`）→ exit 1，
/// 插件随即被判定启动失败（v0.8.4 CI 实证）。这里只探这一个改动点，命令用绝对路径的
/// 系统 true，避免 merged-usr 符号链接干扰。
fn bwrapUsable(io: Io) bool {
    const path = if (exists(io, "/usr/bin/bwrap")) "/usr/bin/bwrap" else if (exists(io, "/bin/bwrap")) "/bin/bwrap" else return false;
    const true_path = if (exists(io, "/usr/bin/true")) "/usr/bin/true" else if (exists(io, "/bin/true")) "/bin/true" else return false;
    return runQuietly(io, &.{ path, "--ro-bind", "/", "/", "--unshare-net", true_path });
}

fn runQuietly(io: Io, argv: []const []const u8) bool {
    var child = std.process.spawn(io, .{
        .argv = argv,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return false;
    const term = child.wait(io) catch return false;
    return switch (term) {
        .exited => |code| code == 0,
        else => false,
    };
}

/// 把入口 argv 包进沙箱启动器（job 模式不需要包装，由后端在 spawn 后 Apply）。
/// 返回的切片由 alloc 持有。
pub fn wrapArgv(
    alloc: std.mem.Allocator,
    kind: Kind,
    plugin_root_abs: []const u8,
    argv: []const []const u8,
    io: Io,
) ![]const []const u8 {
    return wrapArgvExtra(alloc, kind, plugin_root_abs, argv, io, &.{});
}

/// 同 wrapArgv，额外把 `extra_ro_binds` 以只读方式绑定进沙箱。
/// 用途：Node 解释器可能不在 /usr 下（GitHub runner 的 node 在
/// `/opt/hostedtoolcache/node/...`），不绑进去 bwrap 里 `execvp node` 直接 ENOENT。
pub fn wrapArgvExtra(
    alloc: std.mem.Allocator,
    kind: Kind,
    plugin_root_abs: []const u8,
    argv: []const []const u8,
    io: Io,
    extra_ro_binds: []const []const u8,
) ![]const []const u8 {
    switch (kind) {
        .cooperative, .job, .appcontainer => return argv,
        .bwrap => {
            var list: std.ArrayListUnmanaged([]const u8) = .empty;
            try list.appendSlice(alloc, &.{
                "bwrap",
                "--die-with-parent",
                "--new-session",
                "--unshare-pid",
                "--unshare-net",
                "--proc",   "/proc",
                "--dev",    "/dev",
                "--tmpfs",  "/tmp",
                // 系统目录只读（merged-usr 发行版上 /lib /bin 是符号链接，存在即绑）
                "--ro-bind", "/usr", "/usr",
            });
            // /usr/local 与 /opt 也常放运行时（CI 的 node 在 /opt/hostedtoolcache，
            // Homebrew on Linux 在 /home/linuxbrew 或 /usr/local）——只读绑进来，
            // 免得解释器在沙箱里 ENOENT。
            inline for (.{ "/lib", "/lib64", "/bin", "/sbin", "/etc", "/usr/local", "/opt" }) |sys| {
                if (exists(io, sys)) try list.appendSlice(alloc, &.{ "--ro-bind", sys, sys });
            }
            // $HOME 私有 tmpfs（不可读写宿主家目录）**必须排在插件目录 bind 之前**：
            // bwrap 按参数顺序挂载，插件目录常落在 /home/<user>/... 下（CI 的
            // /home/runner/work/...），先 bind 再 tmpfs /home 会把它整个盖掉——
            // 现象是 `bwrap: Can't chdir to ...: No such file or directory`。
            try list.appendSlice(alloc, &.{ "--tmpfs", "/home" });
            // 额外只读绑定（解释器目录等）同样要排在 tmpfs /home 之后
            for (extra_ro_binds) |dir| {
                if (dir.len == 0) continue;
                try list.appendSlice(alloc, &.{ "--ro-bind", dir, dir });
            }
            // 插件目录可读写（日志/自持状态）
            try list.appendSlice(alloc, &.{ "--bind", plugin_root_abs, plugin_root_abs });
            try list.appendSlice(alloc, &.{ "--chdir", plugin_root_abs });
            try list.appendSlice(alloc, argv);
            return list.items;
        },
        .sandbox_exec => {
            const profile = try std.fmt.allocPrint(alloc,
                \\(version 1)
                \\(deny default)
                \\(allow process-exec)
                \\(allow process-fork)
                \\(allow file-read* (subpath "{s}"))
                \\(allow file-read* (subpath "/usr") (subpath "/System") (subpath "/Library") (subpath "/bin") (subpath "/sbin"))
                \\(allow file-write* (subpath "/tmp") (subpath "/private/tmp") (subpath "{s}"))
                \\(allow file-read-metadata)
                \\(deny network*)
            , .{ plugin_root_abs, plugin_root_abs });
            var list: std.ArrayListUnmanaged([]const u8) = .empty;
            try list.appendSlice(alloc, &.{ "sandbox-exec", "-p", profile });
            try list.appendSlice(alloc, argv);
            return list.items;
        },
    }
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "v0.8.0: plan 三档 × 平台能力" {
    // off → 恒协作
    try testing.expectEqual(Kind.cooperative, plan(.off, .bwrap, .required).run);
    // auto：有什么用什么
    try testing.expectEqual(Kind.job, plan(.auto, .job, .optional).run);
    try testing.expectEqual(Kind.bwrap, plan(.auto, .bwrap, .optional).run);
    try testing.expectEqual(Kind.cooperative, plan(.auto, .cooperative, .optional).run);
    // auto + manifest required → 按 strict 处理
    try testing.expectEqual(Refusal.capability_missing, plan(.auto, .cooperative, .required).refuse);
    try testing.expectEqual(Kind.bwrap, plan(.auto, .bwrap, .required).run);
    // v0.11.3：Windows AppContainer 在 auto/strict 下均为可用强制隔离
    try testing.expectEqual(Kind.appcontainer, plan(.auto, .appcontainer, .optional).run);
    try testing.expectEqual(Kind.appcontainer, plan(.strict, .appcontainer, .optional).run);
    // strict
    try testing.expectEqual(Refusal.capability_missing, plan(.strict, .cooperative, .optional).refuse);
    try testing.expectEqual(Refusal.appcontainer_unimplemented, plan(.strict, .job, .optional).refuse);
    try testing.expectEqual(Kind.sandbox_exec, plan(.strict, .sandbox_exec, .optional).run);
    try testing.expectEqualStrings("SandboxUnavailable", plan(.strict, .cooperative, .optional).refuse.name());
}

test "v0.8.0: wrapArgv 只对 bwrap/sandbox-exec 生效" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv = [_][]const u8{ "node", "plugin.mjs" };
    try testing.expectEqualStrings("job", Kind.job.name());
    // job/cooperative 原样返回
    const same = try wrapArgv(a, .job, "/tmp/p", &argv, testing.io);
    try testing.expectEqual(@as(usize, 2), same.len);
    try testing.expectEqualStrings("node", same[0]);

    // bwrap：前置参数 + 原 argv 在尾部
    const wrapped = try wrapArgv(a, .bwrap, "/tmp/p", &argv, testing.io);
    try testing.expectEqualStrings("bwrap", wrapped[0]);
    const joined = try std.mem.join(a, " ", wrapped);
    try testing.expect(std.mem.indexOf(u8, joined, "--unshare-net") != null);
    try testing.expectEqualStrings("node", wrapped[wrapped.len - 2]);
    try testing.expectEqualStrings("plugin.mjs", wrapped[wrapped.len - 1]);

    // $HOME 私有 tmpfs 必须排在插件目录 bind 之前——插件目录常在 /home/<user>/… 下，
    // 顺序反了会被 tmpfs 盖掉（bwrap: Can't chdir ...，v0.8.4 GTK3 CI 实证）。
    const home_idx = std.mem.indexOfScalar(u8, joined, 0) orelse joined.len;
    _ = home_idx;
    const tmpfs_pos = std.mem.indexOf(u8, joined, "--tmpfs /home") orelse unreachable;
    const bind_pos = std.mem.indexOf(u8, joined, "--bind /tmp/p /tmp/p") orelse unreachable;
    try testing.expect(tmpfs_pos < bind_pos);

    // 额外只读绑定（解释器目录）出现在 bwrap 参数里
    const with_extra = try wrapArgvExtra(a, .bwrap, "/tmp/p", &argv, testing.io, &.{"/opt/node/bin"});
    const joined2 = try std.mem.join(a, " ", with_extra);
    try testing.expect(std.mem.indexOf(u8, joined2, "--ro-bind /opt/node/bin /opt/node/bin") != null);

    // sandbox-exec：SBPL 里 deny network + 允许插件目录
    const se = try wrapArgv(a, .sandbox_exec, "/tmp/p", &argv, testing.io);
    try testing.expectEqualStrings("sandbox-exec", se[0]);
    try testing.expect(std.mem.indexOf(u8, se[2], "(deny network*)") != null);
    try testing.expect(std.mem.indexOf(u8, se[2], "(subpath \"/tmp/p\")") != null);
}

test "v0.8.0: Mode/Requirement 解析" {
    try testing.expectEqual(Mode.strict, Mode.fromString("strict").?);
    try testing.expect(Mode.fromString("nope") == null);
    try testing.expectEqual(Requirement.required, Requirement.fromString("required").?);
    try testing.expect(Mode.fromString("auto").?.name()[0] == 'a');
}
