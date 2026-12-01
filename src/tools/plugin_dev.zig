//! v0.7.8-c：插件开发/测试回路（DESIGN_v0.7.7-v0.8 §2.3）。
//!
//!   `zilt plugin dev <dir> [--call name=json] [--no-watch] [--json]`
//!      独立 MCP 宿主：initialize → tools/list → 可选调用；watch manifest/入口文件，
//!      变更后重新握手；插件 stderr 逐行打印。
//!   `zilt plugin test <dir>`
//!      读 `<dir>/zilt-plugin.test.json`（calls + expect/expectError），
//!      跑握手/tools/list/调用；失败 exit 1（CI 可消费）。
//!
//! 实现：最小 MCP stdio 客户端（一行一条 JSON-RPC）。阻塞读 + 看门狗线程
//!（超时杀子进程）——CLI 不能被卡死的插件挂住。

const std = @import("std");
const Io = std.Io;
const plugin_manifest = @import("zilt").plugin_manifest;

const g_alloc = std.heap.page_allocator;

var g_threaded: Io.Threaded = undefined;
var g_threaded_ready = false;
fn toolIo() Io {
    if (!g_threaded_ready) {
        g_threaded = .init(g_alloc, .{});
        g_threaded_ready = true;
    }
    return g_threaded.io();
}

const print = std.debug.print;

pub const Options = struct {
    /// 单次请求超时（秒；看门狗杀子进程）
    timeout_secs: u32 = 20,
};

pub const Failure = struct {
    name: []const u8,
    detail: []const u8,
};

const Client = struct {
    alloc: std.mem.Allocator,
    child: std.process.Child,
    next_id: u32 = 1,
    read_buf: [64 * 1024]u8 = undefined,
    write_buf: [16 * 1024]u8 = undefined,
    timed_out: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    /// kill 只能发生一次：`Child.kill` 会释放句柄，并发/重复 kill 在 Windows 上
    /// 报 INVALID_HANDLE（实测 watch+close 双杀）。
    killed: std.atomic.Value(bool) = .init(false),
    watchdog: ?std.Thread = null,
    stderr_thread: ?std.Thread = null,
    quiet_stderr: bool = false,

    /// 启动 MCP 子进程（Node 脚本直 spawn；Windows 批处理经 cmd /c）。
    /// **堆分配**：watchdog/stderr 线程持有 `*Client`——返回栈值会让线程指向失效栈帧
    /// （v0.7.8 首跑 CI 因此握手 20s 超时）。
    fn start(alloc: std.mem.Allocator, entry_path: []const u8, opts: Options, quiet_stderr: bool) !*Client {
        var argv_buf: [3][]const u8 = undefined;
        var argv_len: usize = 0;
        if (std.mem.endsWith(u8, entry_path, ".mjs") or std.mem.endsWith(u8, entry_path, ".js")) {
            // ZILT_NODE：显式指定 node 可执行文件（PATH 上有 node 包装器/shim 时用）
            argv_buf[0] = nodeBinary(alloc);
            argv_buf[1] = entry_path;
            argv_len = 2;
        } else if (@import("builtin").os.tag == .windows and
            (std.mem.endsWith(u8, entry_path, ".cmd") or std.mem.endsWith(u8, entry_path, ".bat")))
        {
            // cmd 会把路径里的 `/` 当开关分隔符（`.zilt-probe/dev/x.cmd` 实测报
            // "'.zilt-probe' 不是内部或外部命令"）——批处理入口统一转反斜杠。
            argv_buf[0] = "cmd";
            argv_buf[1] = "/c";
            argv_buf[2] = toBackslashes(alloc, entry_path);
            argv_len = 3;
        } else {
            argv_buf[0] = entry_path;
            argv_len = 1;
        }
        const child = try std.process.spawn(toolIo(), .{
            .argv = argv_buf[0..argv_len],
            .stdin = .pipe,
            .stdout = .pipe,
            .stderr = .pipe,
        });
        const c = alloc.create(Client) catch {
            var ch = child;
            ch.kill(toolIo());
            return error.OutOfMemory;
        };
        c.* = .{
            .alloc = alloc,
            .child = child,
            .quiet_stderr = quiet_stderr,
        };
        // 看门狗：超时即杀（防插件挂死把 CLI 拖住）
        c.watchdog = std.Thread.spawn(.{}, watchdogMain, .{ c, opts.timeout_secs }) catch null;
        if (child.stderr != null) {
            c.stderr_thread = std.Thread.spawn(.{}, stderrMain, .{c}) catch null;
        }
        return c;
    }

    fn watchdogMain(self: *Client, secs: u32) void {
        var waited: u32 = 0;
        while (waited < secs * 10) : (waited += 1) {
            if (self.done.load(.acquire)) return;
            toolIo().sleep(.fromMilliseconds(100), .awake) catch {};
        }
        if (self.done.load(.acquire)) return;
        self.timed_out.store(true, .release);
        self.killOnce();
    }

    fn stderrMain(self: *Client) void {
        const stderr = self.child.stderr orelse return;
        var buf: [8192]u8 = undefined;
        var rd = stderr.reader(toolIo(), &buf);
        while (true) {
            const line = rd.interface.takeDelimiter('\n') catch break;
            const l = line orelse break;
            const trimmed = std.mem.trim(u8, l, " \t\r");
            if (trimmed.len == 0) continue;
            if (!self.quiet_stderr) print("[stderr] {s}\n", .{trimmed});
        }
    }

    fn send(self: *Client, method: []const u8, params_json: ?[]const u8, want_id: bool) !u32 {
        const id = self.next_id;
        self.next_id += 1;
        const line = if (want_id)
            (std.fmt.allocPrint(self.alloc, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}\n", .{
                id, method, params_json orelse "{}",
            }) catch return error.OutOfMemory)
        else
            (std.fmt.allocPrint(self.alloc, "{{\"jsonrpc\":\"2.0\",\"method\":\"{s}\"}}\n", .{method}) catch return error.OutOfMemory);
        defer self.alloc.free(line);
        var wr = self.child.stdin.?.writer(toolIo(), &self.write_buf);
        wr.interface.writeAll(line) catch return error.WriteFailed;
        wr.interface.flush() catch return error.WriteFailed;
        return id;
    }

    /// 发请求并等匹配 id 的响应行（返回 ACL 分配的行；非目标行打印后跳过）。
    fn request(self: *Client, method: []const u8, params_json: ?[]const u8) ![]u8 {
        const id = try self.send(method, params_json, true);
        return self.awaitId(id);
    }

    fn awaitId(self: *Client, id: u32) ![]u8 {
        const stdout = self.child.stdout orelse return error.NoStdout;
        var rd = stdout.reader(toolIo(), &self.read_buf);
        while (true) {
            if (self.timed_out.load(.acquire)) return error.Timeout;
            const line = rd.interface.takeDelimiter('\n') catch return error.ReadFailed;
            const l = line orelse return error.Eof;
            const trimmed = std.mem.trim(u8, l, " \t\r");
            if (trimmed.len == 0) continue;
            if (lineHasId(trimmed, id)) return self.alloc.dupe(u8, trimmed) catch error.OutOfMemory;
            // 通知/其它行：直接打印（开发回路需要看到插件侧日志）
            if (std.mem.indexOf(u8, trimmed, "\"method\"") != null) print("[plugin] {s}\n", .{trimmed});
        }
    }

    fn killOnce(self: *Client) void {
        if (self.killed.swap(true, .acq_rel)) return;
        if (self.child.id != null) std.process.Child.kill(&self.child, toolIo());
    }

    fn destroy(self: *Client) void {
        self.close();
        self.alloc.destroy(self);
    }

    fn close(self: *Client) void {
        self.done.store(true, .release);
        self.killOnce();
        if (self.watchdog) |t| t.join();
        if (self.stderr_thread) |t| t.join();
    }
};

fn lineHasId(line: []const u8, id: u32) bool {
    const needle = "\"id\":";
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, line, i, needle)) |pos| {
        var j = pos + needle.len;
        while (j < line.len and line[j] == ' ') j += 1;
        var v: u32 = 0;
        var n: usize = 0;
        while (j + n < line.len and std.ascii.isDigit(line[j + n])) : (n += 1) {
            v = v * 10 + (line[j + n] - '0');
        }
        if (n > 0 and v == id) return true;
        i = pos + needle.len;
    }
    return false;
}

fn toBackslashes(alloc: std.mem.Allocator, p: []const u8) []const u8 {
    const out = alloc.dupe(u8, p) catch return p;
    for (out) |*c| {
        if (c.* == '/') c.* = '\\';
    }
    return out;
}

/// node 可执行文件：`ZILT_NODE` 覆盖，否则 `node`（交给 PATH）。
fn nodeBinary(alloc: std.mem.Allocator) []const u8 {
    const S = struct {
        fn read(a: std.mem.Allocator) ?[]const u8 {
            if (comptime @import("builtin").os.tag == .windows) {
                const w = @import("zilt").platform_windows.win32;
                return w.getEnvUtf8(a, "ZILT_NODE");
            }
            const name_z = a.allocSentinel(u8, "ZILT_NODE".len, 0) catch return null;
            defer a.free(name_z);
            @memcpy(name_z[0.."ZILT_NODE".len], "ZILT_NODE");
            const v = std.c.getenv(name_z.ptr) orelse return null;
            return a.dupe(u8, std.mem.span(v)) catch null;
        }
    };
    if (S.read(alloc)) |p| {
        if (p.len > 0) return p;
    }
    return "node";
}

fn entryPath(alloc: std.mem.Allocator, dir: []const u8, m: plugin_manifest.Manifest) ![]u8 {
    const cur: plugin_manifest.Platforms = switch (@import("builtin").os.tag) {
        .windows => .windows,
        .macos => .macos,
        else => .linux,
    };
    const rel = m.entry.forPlatform(cur) orelse return error.NoEntryForPlatform;
    return std.fmt.allocPrint(alloc, "{s}/{s}", .{ dir, rel });
}

fn loadManifest(alloc: std.mem.Allocator, dir: []const u8) !plugin_manifest.Manifest {
    const path = try std.fmt.allocPrint(alloc, "{s}/zilt-plugin.json", .{dir});
    const text = Io.Dir.cwd().readFileAlloc(toolIo(), path, alloc, .limited(1 << 20)) catch
        return error.ManifestMissing;
    return plugin_manifest.parse(alloc, text) catch error.ManifestInvalid;
}

/// 握手 + tools/list（返回 tools/list 的原始响应行，调用方可解析）。
fn handshake(alloc: std.mem.Allocator, c: *Client) ![]u8 {
    const init = try c.request("initialize", "{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},\"clientInfo\":{\"name\":\"zilt-plugin-dev\",\"version\":\"1.0.0\"}}");
    alloc.free(init);
    _ = try c.send("notifications/initialized", null, false);
    return c.request("tools/list", "{}");
}

// ---------------------------------------------------------------------------
// plugin test
// ---------------------------------------------------------------------------

const TestCall = struct {
    name: []const u8,
    arguments: []const u8 = "{}",
    expect_text: ?[]const u8 = null,
    expect_error: ?[]const u8 = null,
};

pub fn runTest(alloc: std.mem.Allocator, dir: []const u8, json_out: bool) !u8 {
    const m = loadManifest(alloc, dir) catch |e| {
        print("plugin test: manifest 不可用（{s}）\n", .{@errorName(e)});
        return 1;
    };
    const test_path = try std.fmt.allocPrint(alloc, "{s}/zilt-plugin.test.json", .{dir});
    const test_text = Io.Dir.cwd().readFileAlloc(toolIo(), test_path, alloc, .limited(4 << 20)) catch {
        print("plugin test: 缺 {s}（示例：{{\"calls\":[{{\"name\":\"hello\",\"arguments\":{{}},\"expect\":{{\"text\":\"...\"}}}}]}}）\n", .{test_path});
        return 1;
    };
    const calls = parseTestCalls(alloc, test_text) catch |e| {
        print("plugin test: 测试文件非法（{s}）\n", .{@errorName(e)});
        return 1;
    };
    const ep = entryPath(alloc, dir, m) catch {
        print("plugin test: 当前平台无 entry\n", .{});
        return 1;
    };
    defer alloc.free(ep);

    var failures: usize = 0;
    var passed: usize = 0;
    // quiet：测试模式下插件 stderr 只在失败时打印（避免 CI 噪声）
    const c = Client.start(alloc, ep, .{}, false) catch {
        print("plugin test: 启动入口失败：{s}\n", .{ep});
        return 1;
    };
    defer c.destroy();

    const list = handshake(alloc, c) catch |e| {
        print("plugin test: 握手失败（{s}）\n", .{@errorName(e)});
        return 1;
    };
    defer alloc.free(list);
    // tools/list 错误 → 失败
    if (std.mem.indexOf(u8, list, "\"error\"") != null) {
        print("plugin test: tools/list 返回错误：{s}\n", .{list});
        failures += 1;
    }

    for (calls) |call| {
        const params = std.fmt.allocPrint(alloc, "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ call.name, call.arguments }) catch {
            failures += 1;
            continue;
        };
        defer alloc.free(params);
        const resp = c.request("tools/call", params) catch |e| {
            print("[fail] {s}: 调用失败（{s}）\n", .{ call.name, @errorName(e) });
            failures += 1;
            continue;
        };
        defer alloc.free(resp);

        var ok = true;
        var detail: []const u8 = "";
        if (call.expect_error) |want| {
            const got = extractErrorMessage(alloc, resp);
            if (got.len == 0) {
                ok = false;
                detail = "预期错误但没有 error 字段";
            } else if (!std.mem.eql(u8, got, want)) {
                ok = false;
                detail = got;
            }
        } else if (call.expect_text) |want| {
            const got = extractText(alloc, resp);
            if (!std.mem.eql(u8, got, want)) {
                ok = false;
                detail = got;
            }
        }
        if (ok) {
            passed += 1;
            print("[ok]   {s}\n", .{call.name});
        } else {
            failures += 1;
            print("[fail] {s}: {s}\n", .{ call.name, detail });
        }
    }

    if (json_out) {
        const out = std.fmt.allocPrint(alloc,
            "{{\"plugin\":{f},\"passed\":{d},\"failed\":{d}}}\n", .{
                std.json.fmt(m.name, .{}), passed, failures,
            }) catch return 1;
        defer alloc.free(out);
        writeStdout(out);
    }
    if (failures == 0) {
        print("plugin test: {d} passed\n", .{passed});
        return 0;
    }
    print("plugin test: {d} passed, {d} failed\n", .{ passed, failures });
    return 1;
}

fn parseTestCalls(alloc: std.mem.Allocator, text: []const u8) ![]const TestCall {
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, text, .{});
    const root = parsed.value;
    if (root != .object) return error.InvalidTestFile;
    const arr_v = root.object.get("calls") orelse return error.InvalidTestFile;
    if (arr_v != .array) return error.InvalidTestFile;
    const out = try alloc.alloc(TestCall, arr_v.array.items.len);
    for (arr_v.array.items, 0..) |item, i| {
        if (item != .object) return error.InvalidTestFile;
        const o = item.object;
        const nv = o.get("name") orelse return error.InvalidTestFile;
        if (nv != .string) return error.InvalidTestFile;
        var call = TestCall{ .name = nv.string };
        if (o.get("arguments")) |av| {
            call.arguments = try std.fmt.allocPrint(alloc, "{f}", .{std.json.fmt(av, .{})});
        }
        if (o.get("expect")) |ev| {
            if (ev == .object) {
                if (ev.object.get("text")) |tv| {
                    if (tv == .string) call.expect_text = tv.string;
                }
            }
        }
        if (o.get("expectError")) |ev| {
            if (ev == .string) call.expect_error = ev.string;
        }
        out[i] = call;
    }
    return out;
}

/// `result.content[0].text`（MCP 工具结果的标准形态）。
fn extractText(alloc: std.mem.Allocator, resp: []const u8) []const u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, resp, .{}) catch return "";
    const root = parsed.value;
    if (root != .object) return "";
    const result = root.object.get("result") orelse return "";
    if (result != .object) return "";
    const content = result.object.get("content") orelse return "";
    if (content != .array or content.array.items.len == 0) return "";
    const first = content.array.items[0];
    if (first != .object) return "";
    const text = first.object.get("text") orelse return "";
    if (text != .string) return "";
    return text.string;
}

fn extractErrorMessage(alloc: std.mem.Allocator, resp: []const u8) []const u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, resp, .{}) catch return "";
    const root = parsed.value;
    if (root != .object) return "";
    const errv = root.object.get("error") orelse return "";
    if (errv != .object) return "";
    const msg = errv.object.get("message") orelse return "";
    if (msg != .string) return "";
    return msg.string;
}

// ---------------------------------------------------------------------------
// plugin dev
// ---------------------------------------------------------------------------

pub fn runDev(alloc: std.mem.Allocator, dir: []const u8, call: ?[]const u8, watch: bool, json_out: bool) !u8 {
    const m0 = loadManifest(alloc, dir) catch |e| {
        print("plugin dev: manifest 不可用（{s}）\n", .{@errorName(e)});
        return 1;
    };
    print("plugin dev: {s} v{s}（dir={s}）\n", .{ m0.name, m0.version, dir });

    var stamp = dirStamp(dir);
    var c = startAndProbe(alloc, dir, call, json_out) catch |e| {
        print("plugin dev: 启动失败（{s}）\n", .{@errorName(e)});
        return 1;
    };
    c.destroy();

    if (!watch) return 0;

    print("观察变更中（Ctrl+C 退出；--no-watch 关闭）…\n", .{});
    while (true) {
        toolIo().sleep(.fromMilliseconds(500), .awake) catch {};
        const next = dirStamp(dir);
        if (next != stamp) {
            stamp = next;
            print("\n变更检出 → 重新握手\n", .{});
            var c2 = startAndProbe(alloc, dir, call, json_out) catch |e| {
                print("plugin dev: 重启失败（{s}），继续观察\n", .{@errorName(e)});
                continue;
            };
            c2.destroy();
        }
    }
}

fn startAndProbe(alloc: std.mem.Allocator, dir: []const u8, call: ?[]const u8, json_out: bool) !*Client {
    const m = try loadManifest(alloc, dir);
    const ep = try entryPath(alloc, dir, m);
    defer alloc.free(ep);
    const c = try Client.start(alloc, ep, .{}, false);
    errdefer c.destroy();
    const list = handshake(alloc, c) catch |e| {
        print("握手失败：{s}\n", .{@errorName(e)});
        return e;
    };
    defer alloc.free(list);
    if (json_out) {
        writeStdout(list);
        writeStdout("\n");
    } else {
        print("tools/list: {s}\n", .{list});
    }
    if (call) |spec| {
        // name=json（json 可省略 → {}）
        const eq = std.mem.indexOfScalar(u8, spec, '=') orelse spec.len;
        const name = spec[0..eq];
        const args = if (eq < spec.len) spec[eq + 1 ..] else "{}";
        if (eq >= spec.len) {
            print("plugin dev: --call 需要 name=<json>\n", .{});
            return error.BadCall;
        }
        const params = try std.fmt.allocPrint(alloc, "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ name, args });
        defer alloc.free(params);
        const resp = try c.request("tools/call", params);
        defer alloc.free(resp);
        if (json_out) {
            writeStdout(resp);
            writeStdout("\n");
        } else {
            print("call {s} → {s}\n", .{ name, resp });
        }
    }
    return c;
}

/// 目录指纹（manifest + entry + bin 下文件 mtime/size）——watch 用。
fn dirStamp(dir: []const u8) u64 {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var arena = std.heap.ArenaAllocator.init(g_alloc);
    defer arena.deinit();
    const a = arena.allocator();
    var d = Io.Dir.cwd().openDir(toolIo(), dir, .{ .iterate = true }) catch return 0;
    defer d.close(toolIo());
    var walker = d.walk(a) catch return 0;
    defer walker.deinit();
    while (walker.next(toolIo()) catch null) |e| {
        if (e.kind != .file) continue;
        if (std.mem.indexOf(u8, e.path, ".git") != null) continue;
        const st = d.statFile(toolIo(), e.path, .{}) catch continue;
        hasher.update(e.path);
        var buf: [32]u8 = undefined;
        _ = std.fmt.bufPrint(&buf, "{d}:{d};", .{ st.mtime.nanoseconds, st.size }) catch {};
        hasher.update(&buf);
    }
    const out = hasher.finalResult();
    return std.mem.readInt(u64, out[0..8], .little);
}

fn writeStdout(text: []const u8) void {
    var buf: [8192]u8 = undefined;
    var w = Io.File.stdout().writer(toolIo(), &buf);
    w.interface.writeAll(text) catch {};
    w.interface.flush() catch {};
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "v0.7.8-c: lineHasId 只认数字 id 字段" {
    try testing.expect(lineHasId("{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}", 7));
    try testing.expect(!lineHasId("{\"jsonrpc\":\"2.0\",\"result\":{}}", 7));
    try testing.expect(!lineHasId("{\"id\":\"7\",\"result\":{}}", 7));
}

test "v0.7.8-c: parseTestCalls 解析 calls/expect/expectError" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const calls = try parseTestCalls(a,
        \\{"calls":[
        \\ {"name":"hello","arguments":{"name":"zilt"},"expect":{"text":"Hello, zilt!"}},
        \\ {"name":"hostFs","arguments":{"op":"stat","scope":"appData","path":"x"},"expectError":"NotFound"}
        \\]}
    );
    try testing.expectEqual(@as(usize, 2), calls.len);
    try testing.expectEqualStrings("hello", calls[0].name);
    try testing.expectEqualStrings("{\"name\":\"zilt\"}", calls[0].arguments);
    try testing.expectEqualStrings("Hello, zilt!", calls[0].expect_text.?);
    try testing.expectEqualStrings("NotFound", calls[1].expect_error.?);

    try testing.expectError(error.InvalidTestFile, parseTestCalls(a, "{\"calls\":[{}]}"));
}

test "v0.7.8-c: extractText / extractErrorMessage" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("hi", extractText(a,
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"hi\"}]}}"));
    try testing.expectEqualStrings("", extractText(a, "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":1,\"message\":\"x\"}}"));
    try testing.expectEqualStrings("NotFound", extractErrorMessage(a,
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32010,\"message\":\"NotFound\"}}"));
}
