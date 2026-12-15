//! v0.11.3：Windows AppContainer 插件沙箱（强制隔离）。
//!
//! 插件进程在无网络能力、仅对自身目录有读写 ACL 的 AppContainer 里启动：
//!   - 创建/派生 AppContainer profile → SID；
//!   - icacls 仅给插件目录 Modify（解释器目录只读 RX）；
//!   - CreateProcessW + PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES 启动；
//!   - stdio 用匿名管道，返回 std.process.Child（kill/wait 语义与普通子进程一致）。
//!
//! 越权直接 syscall（读宿主文件 / 写其他目录 / 联网）由内核拒绝。
//! 仅 Windows 目标编译；由 windows/backend.zig 注入 plugin_host.Options。

const std = @import("std");
const builtin = @import("builtin");
const windows = std.os.windows;

const HANDLE = *anyopaque;
const DWORD = u32;
const BOOL = c_int;
const HRESULT = i32;
const PSID = *anyopaque;
const LPCWSTR = [*:0]const u16;
const LPWSTR = [*:0]u16;

const SECURITY_ATTRIBUTES = extern struct {
    nLength: DWORD,
    lpSecurityDescriptor: ?*anyopaque,
    bInheritHandle: BOOL,
};

const SECURITY_CAPABILITIES = extern struct {
    AppContainerSid: ?PSID = null,
    Capabilities: ?*anyopaque = null,
    CapabilityCount: DWORD = 0,
    Reserved: DWORD = 0,
};

const STARTUPINFOEXW = extern struct {
    StartupInfo: windows.STARTUPINFOW,
    lpAttributeList: ?*anyopaque,
};

const PROCESS_INFORMATION = extern struct {
    hProcess: HANDLE,
    hThread: HANDLE,
    dwProcessId: DWORD,
    dwThreadId: DWORD,
};

extern "userenv" fn CreateAppContainerProfile(
    pszAppContainerName: LPCWSTR,
    pszDisplayName: LPCWSTR,
    pszDescription: ?LPCWSTR,
    pCapabilities: ?*anyopaque,
    dwCapabilityCount: DWORD,
    ppSidAppContainerSid: *?PSID,
) callconv(.winapi) HRESULT;
extern "userenv" fn DeriveAppContainerSidFromAppContainerName(
    pszAppContainerName: LPCWSTR,
    ppsidAppContainerSid: *?PSID,
) callconv(.winapi) HRESULT;
extern "advapi32" fn ConvertSidToStringSidW(Sid: PSID, StringSid: *?[*:0]u16) callconv(.winapi) BOOL;
extern "advapi32" fn FreeSid(pSid: PSID) callconv(.winapi) ?PSID;
extern "kernel32" fn LocalFree(hMem: ?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn CreatePipe(hReadPipe: *HANDLE, hWritePipe: *HANDLE, lpPipeAttributes: ?*SECURITY_ATTRIBUTES, nSize: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn SetHandleInformation(hObject: HANDLE, dwMask: DWORD, dwFlags: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn CloseHandle(hObject: HANDLE) callconv(.winapi) BOOL;
extern "kernel32" fn InitializeProcThreadAttributeList(lpAttributeList: ?*anyopaque, dwAttributeCount: DWORD, dwFlags: DWORD, lpSize: *usize) callconv(.winapi) BOOL;
extern "kernel32" fn UpdateProcThreadAttribute(lpAttributeList: *anyopaque, dwFlags: DWORD, Attribute: usize, lpValue: ?*anyopaque, cbSize: usize, lpPreviousValue: ?*anyopaque, lpReturnSize: ?*usize) callconv(.winapi) BOOL;
extern "kernel32" fn DeleteProcThreadAttributeList(lpAttributeList: *anyopaque) callconv(.winapi) void;
extern "kernel32" fn CreateProcessW(
    lpApplicationName: ?LPCWSTR,
    lpCommandLine: [*:0]u16,
    lpProcessAttributes: ?*anyopaque,
    lpThreadAttributes: ?*anyopaque,
    bInheritHandles: BOOL,
    dwCreationFlags: DWORD,
    lpEnvironment: ?*const anyopaque,
    lpCurrentDirectory: ?LPCWSTR,
    lpStartupInfo: *anyopaque,
    lpProcessInformation: *PROCESS_INFORMATION,
) callconv(.winapi) BOOL;
extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
extern "kernel32" fn SearchPathW(
    lpPath: ?LPCWSTR,
    lpFileName: LPCWSTR,
    lpExtension: ?LPCWSTR,
    nBufferLength: DWORD,
    lpBuffer: [*]u16,
    lpFilePart: ?*?[*]u16,
) callconv(.winapi) DWORD;

const PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES: usize = 0x00020009;
const EXTENDED_STARTUPINFO_PRESENT: DWORD = 0x00080000;
const CREATE_UNICODE_ENVIRONMENT: DWORD = 0x00000400;
const CREATE_NO_WINDOW: DWORD = 0x08000000;
const HANDLE_FLAG_INHERIT: DWORD = 0x00000001;
const HRESULT_ALREADY_EXISTS: u32 = 0x800700B7; // HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS)

/// plugin_host 的 AppContainer 启动钩子（Options.spawn_appcontainer_fn）。
pub fn spawn(
    _: ?*anyopaque,
    alloc: std.mem.Allocator,
    argv: []const []const u8,
    plugin_root: []const u8,
    _: []const u8,
) anyerror!std.process.Child {
    if (builtin.os.tag != .windows) return error.SandboxUnavailable;
    if (argv.len == 0) return error.SpawnFailed;

    // 1) 以插件目录哈希派生的稳定 profile 名（同一目录跨进程复用 SID）
    var name_buf: [64]u8 = undefined;
    const hash = std.hash.Wyhash.hash(0, plugin_root);
    const name = std.fmt.bufPrint(&name_buf, "ziltplugin{x}", .{hash}) catch return error.OutOfMemory;
    const name_w = try std.unicode.utf8ToUtf16LeAllocZ(alloc, name);
    defer alloc.free(name_w);

    var sid: ?PSID = null;
    var hr = CreateAppContainerProfile(name_w.ptr, name_w.ptr, name_w.ptr, null, 0, &sid);
    if (hr < 0) {
        const code: u32 = @bitCast(hr);
        if (code == HRESULT_ALREADY_EXISTS) {
            hr = DeriveAppContainerSidFromAppContainerName(name_w.ptr, &sid);
        }
    }
    if (hr < 0 or sid == null) {
        std.debug.print("[appcontainer] profile create failed hr=0x{x} sid={}\n", .{ @as(u32, @bitCast(hr)), sid != null });
        return error.SandboxUnavailable;
    }
    defer _ = FreeSid(sid.?);

    var sid_w: ?[*:0]u16 = null;
    if (ConvertSidToStringSidW(sid.?, &sid_w) == 0 or sid_w == null) return error.SandboxUnavailable;
    defer _ = LocalFree(@ptrCast(sid_w));
    const sid_str = try std.unicode.utf16LeToUtf8Alloc(alloc, std.mem.span(sid_w.?));
    defer alloc.free(sid_str);

    // 2) ACL：插件目录可读写；解释器目录只读执行（AppContainer 默认读不到用户目录）
    var threaded: std.Io.Threaded = .init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    if (!grantAcl(io, alloc, plugin_root, sid_str, "(OI)(CI)(M)")) return error.SandboxUnavailable;
    const exe_path: ?[]u8 = resolveExePath(alloc, argv[0]) catch null;
    defer if (exe_path) |p| alloc.free(p);
    if (exe_path) |exe| {
        if (std.fs.path.dirname(exe)) |dir| {
            _ = grantAcl(io, alloc, dir, sid_str, "(OI)(CI)(RX)");
        }
    }

    // 3) 匿名管道（父进程端不可继承，子进程端继承）
    var sa = SECURITY_ATTRIBUTES{
        .nLength = @sizeOf(SECURITY_ATTRIBUTES),
        .lpSecurityDescriptor = null,
        .bInheritHandle = 1,
    };
    var in_r: HANDLE = undefined;
    var in_w: HANDLE = undefined;
    if (CreatePipe(&in_r, &in_w, &sa, 0) == 0) return error.SpawnFailed;
    var out_r: HANDLE = undefined;
    var out_w: HANDLE = undefined;
    if (CreatePipe(&out_r, &out_w, &sa, 0) == 0) {
        _ = CloseHandle(in_r);
        _ = CloseHandle(in_w);
        return error.SpawnFailed;
    }
    var err_r: HANDLE = undefined;
    var err_w: HANDLE = undefined;
    if (CreatePipe(&err_r, &err_w, &sa, 0) == 0) {
        _ = CloseHandle(in_r);
        _ = CloseHandle(in_w);
        _ = CloseHandle(out_r);
        _ = CloseHandle(out_w);
        return error.SpawnFailed;
    }
    _ = SetHandleInformation(in_w, HANDLE_FLAG_INHERIT, 0);
    _ = SetHandleInformation(out_r, HANDLE_FLAG_INHERIT, 0);
    _ = SetHandleInformation(err_r, HANDLE_FLAG_INHERIT, 0);
    errdefer {
        _ = CloseHandle(in_r);
        _ = CloseHandle(in_w);
        _ = CloseHandle(out_r);
        _ = CloseHandle(out_w);
        _ = CloseHandle(err_r);
        _ = CloseHandle(err_w);
    }

    // 4) STARTUPINFOEXW + SECURITY_CAPABILITIES 属性
    var attr_size: usize = 0;
    _ = InitializeProcThreadAttributeList(null, 1, 0, &attr_size);
    if (attr_size == 0) return error.SpawnFailed;
    const words = (attr_size + @sizeOf(usize) - 1) / @sizeOf(usize);
    const attr_buf = try alloc.alloc(usize, words);
    defer alloc.free(attr_buf);
    const attr_ptr: *anyopaque = @ptrCast(attr_buf.ptr);
    if (InitializeProcThreadAttributeList(attr_ptr, 1, 0, &attr_size) == 0) return error.SpawnFailed;
    defer DeleteProcThreadAttributeList(attr_ptr);

    var sec_caps = SECURITY_CAPABILITIES{ .AppContainerSid = sid.? };
    if (UpdateProcThreadAttribute(
        attr_ptr,
        0,
        PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES,
        &sec_caps,
        @sizeOf(SECURITY_CAPABILITIES),
        null,
        null,
    ) == 0) return error.SpawnFailed;

    var siex = STARTUPINFOEXW{
        .StartupInfo = std.mem.zeroes(windows.STARTUPINFOW),
        .lpAttributeList = attr_ptr,
    };
    siex.StartupInfo.cb = @sizeOf(STARTUPINFOEXW);
    siex.StartupInfo.dwFlags = windows.STARTF_USESTDHANDLES;
    siex.StartupInfo.hStdInput = in_r;
    siex.StartupInfo.hStdOutput = out_w;
    siex.StartupInfo.hStdError = err_w;

    const cmd = try buildCmdLineW(alloc, argv, exe_path);
    defer alloc.free(cmd);
    const cwd_w = try std.unicode.utf8ToUtf16LeAllocZ(alloc, plugin_root);
    defer alloc.free(cwd_w);
    // 受控环境块：不继承宿主的 OPENSSL_CONF 等变量（AppContainer 读不到会直接 exit）；
    // TEMP/TMP 指向插件目录（已授予 Modify ACL）。
    const env_block = try buildEnvBlockW(alloc, plugin_root);
    defer env_block.deinit(alloc);

    var pi: PROCESS_INFORMATION = undefined;
    const ok = CreateProcessW(
        null,
        cmd.ptr,
        null,
        null,
        1,
        EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW,
        @ptrCast(env_block.slice.ptr),
        cwd_w.ptr,
        @ptrCast(&siex),
        &pi,
    );
    if (ok == 0) {
        std.debug.print("[appcontainer] CreateProcessW failed err={d}\n", .{GetLastError()});
        return error.SpawnFailed;
    }

    // 子进程端交出去后父进程关闭；父进程端封装进 std.process.Child（kill/wait 复用 std）
    _ = CloseHandle(in_r);
    _ = CloseHandle(out_w);
    _ = CloseHandle(err_w);

    return .{
        .id = pi.hProcess,
        .thread_handle = pi.hThread,
        .stdin = .{ .handle = in_w, .flags = .{ .nonblocking = false } },
        // CreatePipe 创建的是同步管道（非 FILE_FLAG_OVERLAPPED）：Threaded 的
        // 非阻塞读取路径要求异步句柄，若标记 nonblocking=true 会在首行后读不到后续数据。
        // 调用方（plugin_host）各自用独立线程阻塞读，这里如实标记为同步。
        .stdout = .{ .handle = out_r, .flags = .{ .nonblocking = false } },
        .stderr = .{ .handle = err_r, .flags = .{ .nonblocking = false } },
        .request_resource_usage_statistics = false,
    };
}

fn grantAcl(io: std.Io, alloc: std.mem.Allocator, path: []const u8, sid: []const u8, perms: []const u8) bool {
    const grant = std.fmt.allocPrint(alloc, "*{s}:{s}", .{ sid, perms }) catch return false;
    defer alloc.free(grant);
    const res = std.process.run(alloc, io, .{
        .argv = &.{ "icacls", path, "/grant", grant, "/Q" },
        .stdout_limit = .limited(1024),
        .stderr_limit = .limited(1024),
    }) catch return false;
    defer {
        alloc.free(res.stdout);
        alloc.free(res.stderr);
    }
    return res.term.success();
}

fn resolveExePath(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    if (std.mem.indexOfAny(u8, name, "\\/") != null) {
        if (std.fs.path.isAbsolute(name)) return alloc.dupe(u8, name);
        var threaded: std.Io.Threaded = .init(alloc, .{});
        defer threaded.deinit();
        const cwd = try std.process.currentPathAlloc(threaded.io(), alloc);
        defer alloc.free(cwd);
        return std.fs.path.resolve(alloc, &.{ cwd, name });
    }
    const name_w = try std.unicode.utf8ToUtf16LeAllocZ(alloc, name);
    defer alloc.free(name_w);
    var buf: [1024]u16 = undefined;
    const n = SearchPathW(null, name_w.ptr, null, buf.len, &buf, null);
    if (n == 0 or n > buf.len) return error.FileNotFound;
    const raw = buf[0..n];
    const len = if (raw.len > 0 and raw[raw.len - 1] == 0) raw.len - 1 else raw.len;
    return std.unicode.utf16LeToUtf8Alloc(alloc, raw[0..len]);
}

fn buildEnvBlockW(alloc: std.mem.Allocator, plugin_root: []const u8) !std.process.Environ.WindowsBlock {
    var map = std.process.Environ.Map.init(alloc);
    defer map.deinit();
    try map.put("APPDATA", plugin_root);
    try map.put("ComSpec", "C:\\Windows\\System32\\cmd.exe");
    try map.put("LOCALAPPDATA", plugin_root);
    try map.put("OS", "Windows_NT");
    try map.put("PATH", "C:\\Windows\\System32;C:\\Windows");
    try map.put("ProgramFiles", "C:\\Program Files");
    try map.put("ProgramData", "C:\\ProgramData");
    try map.put("SystemDrive", "C:");
    try map.put("SystemRoot", "C:\\Windows");
    try map.put("TEMP", plugin_root);
    try map.put("TMP", plugin_root);
    try map.put("USERPROFILE", plugin_root);
    try map.put("WINDIR", "C:\\Windows");
    return try map.createWindowsBlock(alloc, .{});
}

fn buildCmdLineW(alloc: std.mem.Allocator, argv: []const []const u8, exe_override: ?[]const u8) ![:0]u16 {
    var list: std.ArrayListUnmanaged(u16) = .empty;
    defer list.deinit(alloc);
    for (argv, 0..) |arg, i| {
        if (i > 0) try list.append(alloc, ' ');
        const use_arg = if (i == 0) (exe_override orelse arg) else arg;
        const w = try std.unicode.utf8ToUtf16LeAlloc(alloc, use_arg);
        defer alloc.free(w);
        try appendQuotedW(alloc, &list, w);
    }
    const out = try alloc.allocSentinel(u16, list.items.len, 0);
    @memcpy(out, list.items);
    return out;
}

fn appendQuotedW(alloc: std.mem.Allocator, list: *std.ArrayListUnmanaged(u16), w: []const u16) !void {
    var need_quotes = w.len == 0;
    for (w) |c| {
        if (c == ' ' or c == '\t' or c == '"') {
            need_quotes = true;
            break;
        }
    }
    if (need_quotes) try list.append(alloc, '"');
    var backslashes: usize = 0;
    for (w) |c| {
        if (c == '\\') {
            backslashes += 1;
        } else if (c == '"') {
            try list.appendNTimes(alloc, '\\', backslashes * 2 + 1);
            try list.append(alloc, '"');
            backslashes = 0;
        } else {
            try list.appendNTimes(alloc, '\\', backslashes);
            backslashes = 0;
            try list.append(alloc, c);
        }
    }
    if (need_quotes) {
        try list.appendNTimes(alloc, '\\', backslashes * 2);
        try list.append(alloc, '"');
    } else {
        try list.appendNTimes(alloc, '\\', backslashes);
    }
}

// ---------------------------------------------------------------------------
// 负向测试（仅 Windows 目标编译）：AppContainer 必须在插件目录内可写、目录外拒绝
// ---------------------------------------------------------------------------

test "v0.11.3: AppContainer 允许插件目录写入但拒绝读取宿主文件" {
    if (builtin.os.tag != .windows) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    var threaded: std.Io.Threaded = .init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const cwd = std.Io.Dir.cwd();

    const base = ".zilt-ac-test";
    cwd.deleteTree(io, base) catch {};
    defer cwd.deleteTree(io, base) catch {};
    const plugin_dir = base ++ "\\plugin";
    try cwd.createDirPath(io, plugin_dir);
    try cwd.writeFile(io, .{ .sub_path = base ++ "\\secret.txt", .data = "TOPSECRET" });
    // plugin_root 需要绝对路径（ACL / cwd）
    const cur = try std.process.currentPathAlloc(io, alloc);
    defer alloc.free(cur);
    const abs_base = try std.fs.path.resolve(alloc, &.{ cur, base });
    defer alloc.free(abs_base);
    const abs_plugin = try std.fs.path.join(alloc, &.{ abs_base, "plugin" });
    defer alloc.free(abs_plugin);

    // 1) 目录内写入成功
    {
        var child = try spawn(null, alloc, &.{ "cmd", "/c", "echo", "OK", ">", "inside.txt" }, abs_plugin, "t");
        const term = child.wait(io) catch |e| return e;
        try std.testing.expect(term.success());
    }
    const inside = cwd.readFileAlloc(io, plugin_dir ++ "\\inside.txt", alloc, .limited(64)) catch null;
    defer if (inside) |s| alloc.free(s);
    try std.testing.expect(inside != null);

    // 2) 读取父目录（未授权）必须被拒绝：输出不含 TOPSECRET
    {
        var child = try spawn(null, alloc, &.{ "cmd", "/c", "type", "../secret.txt" }, abs_plugin, "t");
        const term = child.wait(io) catch |e| return e;
        _ = term;
    }
    // 通过输出文件断言（stdout 读取在 wait 后已关；用重定向结果判断）
    {
        var child = try spawn(null, alloc, &.{ "cmd", "/c", "type", "../secret.txt", ">", "leak.txt", "2>&1" }, abs_plugin, "t");
        _ = child.wait(io) catch {};
    }
    const leak = cwd.readFileAlloc(io, plugin_dir ++ "\\leak.txt", alloc, .limited(4096)) catch null;
    defer if (leak) |s| alloc.free(s);
    if (leak) |s| {
        try std.testing.expect(std.mem.indexOf(u8, s, "TOPSECRET") == null);
    }

    // 3) Node 插件解释器在 AppContainer 内可启动（解释器目录已授予 RX）。
    // 未安装 Node 的 runner（如 Windows ARM64 原生 job）跳过该项，fs 隔离断言仍执行。
    if (resolveExePath(alloc, "node")) |node_probe| {
        alloc.free(node_probe);
        var child = try spawn(null, alloc, &.{
            "node", "-e", "require('fs').writeFileSync('node_ok.txt','NODE_OK')",
        }, abs_plugin, "t");
        var rd_buf: [4096]u8 = undefined;
        var out_buf: [4096]u8 = undefined;
        var err_reader = child.stderr.?.reader(io, &rd_buf);
        const err_text = err_reader.interface.allocRemaining(alloc, .limited(4096)) catch null;
        defer if (err_text) |s| alloc.free(s);
        var out_reader = child.stdout.?.reader(io, &out_buf);
        const out_text = out_reader.interface.allocRemaining(alloc, .limited(4096)) catch null;
        defer if (out_text) |s| alloc.free(s);
        const term = try child.wait(io);
        if (!term.success()) {
            std.debug.print("node under appcontainer term={any}\nstdout={s}\nstderr={s}\n", .{ term, out_text orelse "", err_text orelse "" });
            return error.TestUnexpectedResult;
        }
        const node_ok = try cwd.readFileAlloc(io, plugin_dir ++ "\\node_ok.txt", alloc, .limited(64));
        defer alloc.free(node_ok);
        try std.testing.expectEqualStrings("NODE_OK", node_ok);
    } else |_| {}
}
