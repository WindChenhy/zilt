//! 平台无关的 WebSocket 客户端传输层（v0.10.6，macOS 首个使用者）。
//!
//! 选型（见 docs/ZILT.md §6.9 末尾备注）：**std.http.Client + ws.zig**——
//!   - 连接与 TLS 交给 `std.http.Client.connectTcpOptions(.{ ... .protocol = .tls })`：
//!     它内部完成握手，返回的 `stream_reader`/`stream_writer` 已是解密流，证书链与
//!     CA 解析沿用 HTTP 的同一套路径（macOS 会 rescan 系统钥匙串）；
//!   - 协议层（握手 key/accept 校验、掩码帧编解码）直接复用 `ws.zig`。
//!
//! 并发模型（本模块的核心）：
//!   - **reader 线程**：连接 + 握手 + 阻塞读帧；收到 close/EOF/错误即退出。
//!   - **writer 线程**：从发送队列取帧写 socket；队列空时轮询等待（5ms）。
//!   - 队列用 `std.atomic.Mutex` 自旋锁（与 backend 的 lockSpin 同款，无需 Io 句柄）。
//!   - 关闭：客户端 close → 入队 Close 帧 → 置 `finishing`；reader 收到对端 close/EOF
//!     后退出，writer 在 finishing 且队列空时退出。**不做**「超时强杀」——socket 归
//!     std.http 所有，本模块拿不到 fd 去 shutdown；对端不回应时以进程退出收尾。
//!
//! 已知边界（不做假实现）：
//!   - `insecure_tls` 不支持（与 `.http` 一致，`std.http.Client` 无跳过校验的开关）；
//!   - 不支持分片续帧（FIN=0）与 permessage-deflate（`ws.zig` 同立场）。

const std = @import("std");
const ws = @import("ws");
const net = @import("net");
/// 包内自有的线程安全 Io.Threaded 单例（不依赖桌面壳 fs_shared）。
var g_io: std.Io.Threaded = undefined;
var g_io_ready: bool = false;

fn fs_shared_io() std.Io {
    if (!g_io_ready) {
        g_io = .init(std.heap.page_allocator, .{});
        g_io_ready = true;
    }
    return g_io.io();
}

fn threadStackSize(requested: usize) usize {
    if (@import("builtin").os.tag == .windows) return requested;
    return @max(requested, 1024 * 1024);
}

const log = struct {
    fn print(comptime fmt: []const u8, args: anytype) void {
        std.debug.print(fmt ++ "\n", args);
    }
};

const Allocator = std.mem.Allocator;

/// `error` 是 Zig 关键字，失败态命名为 `failure`（对外映射为 "error" 事件）
pub const Kind = enum { open, message, close, failure };

pub const Event = struct {
    kind: Kind,
    /// message：文本或二进制载荷；close：对端 reason；error：错误名
    data: []const u8 = "",
    binary: bool = false,
    /// close：状态码
    code: u16 = 0,
    err: ?[]const u8 = null,
};

pub const Hooks = struct {
    ctx: ?*anyopaque = null,
    on_event: *const fn (ctx: ?*anyopaque, id: i64, ev: Event) void,
};

/// writer 的取帧结果：有帧 / 暂时空闲 / 关闭流程已终结且队列为空。
const TakeResult = union(enum) { frame: []u8, idle, done };

pub const Conn = struct {
    id: i64,
    alloc: Allocator,
    /// 连接期间持有的 Io（reader 线程创建，writer 线程不复用）
    url_host: []u8 = &.{},
    queue: std.ArrayListUnmanaged([]u8) = .empty,
    q_mutex: std.atomic.Mutex = .unlocked,
    stopping: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    finishing: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    reader: ?std.Thread = null,
    writer: ?std.Thread = null,
    hooks: Hooks,
    /// 掩码/密钥用伪随机（RFC 要求不可预测，PRNG 足够；种子来自 Io.random）
    prng: std.Random.DefaultPrng = undefined,
    /// 连接建立后由 reader 线程填写（受 q_mutex 保护）：`destroy` 要靠它
    /// shutdown 读方向来唤醒阻塞中的 reader，否则 join 会永久等待。
    stream: ?std.Io.net.Stream = null,
    io: ?std.Io = null,

    fn lock(self: *Conn) void {
        while (!self.q_mutex.tryLock()) std.atomic.spinLoopHint();
    }
    fn unlock(self: *Conn) void {
        self.q_mutex.unlock();
    }

    /// 入队一帧（任意线程调用）。失败返回 false（连接已停/OOM）。
    fn enqueue(self: *Conn, frame: []u8) bool {
        self.lock();
        defer self.unlock();
        if (self.stopping.load(.acquire)) {
            self.alloc.free(frame);
            return false;
        }
        self.queue.append(self.alloc, frame) catch {
            self.alloc.free(frame);
            return false;
        };
        return true;
    }

    /// writer 专用：把「取帧」与「退出判定」放进同一把锁。
    ///
    /// `close()` 在同一把锁内追加 Close 帧并置 `finishing`，因此 writer 不会
    /// 在帧入队前看到 `finishing` 而提前退出（macOS arm64 上曾偶发超时）。
    fn takeFrameForWriter(self: *Conn) TakeResult {
        self.lock();
        defer self.unlock();
        if (self.queue.items.len > 0) return .{ .frame = self.queue.orderedRemove(0) };
        if (self.finishing.load(.acquire)) return .done;
        return .idle;
    }

    fn emit(self: *Conn, ev: Event) void {
        self.hooks.on_event(self.hooks.ctx, self.id, ev);
    }
};

/// 连接参数（由调用方从 system_api.WsOp.connect 转换）。
pub const ConnectOptions = struct {
    id: i64,
    url: []const u8,
    headers: []const u8 = "",
    insecure_tls: bool = false,
};

/// 启动连接：立即返回 `*Conn`；连接/握手在 reader 线程里做，结果走 `open` / `error` 事件。
///
/// `alloc` 会被 reader/writer 两个线程并发使用（队列帧、帧解析），**必须线程安全**
/// （`std.heap.page_allocator` / `smp_allocator` 可以；`std.testing.allocator` 之类不行）。
pub fn start(alloc: Allocator, opts: ConnectOptions, hooks: Hooks) !*Conn {
    if (opts.insecure_tls) return error.InsecureTlsUnsupported;

    const parsed = net.parseUrl(opts.url) catch return error.InvalidUrl;
    const c = try alloc.create(Conn);
    c.* = .{ .id = opts.id, .alloc = alloc, .hooks = hooks };
    {
        var seed: [8]u8 = undefined;
        fs_shared_io().random(&seed);
        c.prng = .init(std.mem.readInt(u64, &seed, .little));
    }
    // 失败路径统一逆序清理（spawn 失败时 errdefer 触发；成功返回不触发）
    errdefer {
        alloc.free(c.url_host);
        alloc.destroy(c);
    }
    c.url_host = try alloc.dupe(u8, parsed.host);

    // url/headers 的所有权**移交 reader 线程**（Job.run 里 free）。
    // 这里绝不能用 `defer free`：它在 start 返回时就释放，而线程刚要开始读——
    // 首版正是这样把 URL 读成已释放内存，在握手前就报 InvalidUrl
    // （端到端用例跑到时才暴露）。
    const url_copy = try alloc.dupe(u8, opts.url);
    errdefer alloc.free(url_copy);
    const headers_copy = try alloc.dupe(u8, opts.headers);
    errdefer alloc.free(headers_copy);

    const Job = struct {
        conn: *Conn,
        url: []u8,
        headers: []u8,
        fn run(job: @This()) void {
            defer job.conn.alloc.free(job.url);
            defer job.conn.alloc.free(job.headers);
            runReader(job.conn, job.url, job.headers);
        }
    };
    const job = Job{ .conn = c, .url = url_copy, .headers = headers_copy };
    c.reader = try std.Thread.spawn(.{ .stack_size = threadStackSize(512 * 1024) }, Job.run, .{job});
    return c;
}

/// 发送（任意线程）。
pub fn send(c: *Conn, data: []const u8, binary: bool) bool {
    c.lock();
    var mask: [4]u8 = undefined;
    c.prng.random().bytes(&mask);
    c.unlock();
    const op = if (binary) ws.Opcode.binary else ws.Opcode.text;
    const frame = ws.encodeFrame(c.alloc, op, data, mask) catch return false;
    return c.enqueue(frame);
}

/// 客户端主动关闭（幂等）。
pub fn close(c: *Conn, code: u16, reason: []const u8) void {
    const payload = ws.closePayload(c.alloc, code, reason) catch {
        c.lock();
        c.finishing.store(true, .release);
        c.unlock();
        return;
    };
    c.lock();
    var mask: [4]u8 = undefined;
    c.prng.random().bytes(&mask);
    c.unlock();
    const frame = ws.encodeFrame(c.alloc, .close, payload, mask) catch {
        c.alloc.free(payload);
        c.lock();
        c.finishing.store(true, .release);
        c.unlock();
        return;
    };
    c.alloc.free(payload);

    // 入队与置 finishing 必须在同一把锁内完成：writer 只有在「队列空且
    // finishing」时才退出，否则 Close 帧可能还没入队就被判为可退出。
    c.lock();
    if (c.finishing.load(.acquire) or c.stopping.load(.acquire)) {
        c.unlock();
        c.alloc.free(frame);
        return;
    }
    c.queue.append(c.alloc, frame) catch {
        c.unlock();
        c.alloc.free(frame);
        c.finishing.store(true, .release);
        return;
    };
    c.finishing.store(true, .release);
    c.unlock();
}

/// 等待线程退出并释放（幂等；连接已死时安全）。
pub fn destroy(c: *Conn) void {
    c.stopping.store(true, .release);
    // reader 可能正阻塞在 read 上：只置 stopping 不会唤醒它，必须先 shutdown
    // 读方向（否则下面的 join 永久挂住，UI 线程随之卡死）。
    //
    // 平台差异（实测）：POSIX 上 `shutdown(SHUT_RD)` 会让阻塞 read 立即返回 0，
    // 因此 destroy 是「可强杀」的；Windows 的 overlapped recv 不会因 shutdown 完成，
    // 只能等对端发数据或关闭。ws_std 的生产使用者是 macOS/Linux（Windows 桌面走
    // WinHTTP 的 ws 实现），故按 POSIX 语义提供，Windows 上的限制只影响本机测试。
    c.lock();
    const sk = c.stream;
    const io = c.io;
    c.unlock();
    if (sk) |s| {
        if (io) |i| s.shutdown(i, .recv) catch {};
    }
    if (c.reader) |t| {
        t.join();
        c.reader = null;
    }
    if (c.writer) |t| {
        t.join();
        c.writer = null;
    }
    c.lock();
    for (c.queue.items) |f| c.alloc.free(f);
    c.queue.deinit(c.alloc);
    c.unlock();
    c.alloc.free(c.url_host);
    const a = c.alloc;
    a.destroy(c);
}

// ---------------------------------------------------------------------------
// 读取助手
// ---------------------------------------------------------------------------

/// 读「一次可用数据」并立即返回（不等填满缓冲区）。
///
/// **不要用 `Reader.readSliceShort`**：它的语义是「循环读到 buffer 填满或 EOF」，
/// 用来读握手响应/帧会把对端饿死（首版实测两端互相等对方写满，直接死锁）。
/// 返回 0 表示对端已关闭（EOF）。
fn readAvail(r: *std.Io.Reader, buf: []u8) !usize {
    var data = [1][]u8{buf};
    return r.readVec(&data) catch |err| switch (err) {
        error.EndOfStream => 0,
        else => |e| return e,
    };
}

// ---------------------------------------------------------------------------
// reader 线程：连接 → 握手 → 读帧
// ---------------------------------------------------------------------------

fn runReader(c: *Conn, url: []const u8, extra_headers: []const u8) void {
    const a = std.heap.page_allocator;
    var threaded: std.Io.Threaded = .init(a, .{});
    defer threaded.deinit();
    const io = threaded.io();

    var client: std.http.Client = .{ .allocator = a, .io = io };
    var http_conn: ?*std.http.Client.Connection = null;

    // 收尾顺序（本 defer 后注册 → 先于 threaded.deinit 执行）：
    //   1. 置 stopping 并 join writer —— 它还在写 http_conn，必须最先停；
    //   2. 把连接还给池（release 移除 used，必要时 destroy 关 socket）；
    //   3. client.deinit() —— 它 assert(used.first == null)，所以 release 必须在前
    //      （首版漏了这步，端到端用例直接命中 assert）。
    defer {
        c.stopping.store(true, .release);
        if (c.writer) |t| {
            t.join();
            c.writer = null;
        }
        // 先摘掉 stream 登记：此后 destroy 不再尝试 shutdown（连接即将销毁）
        c.lock();
        c.stream = null;
        c.io = null;
        c.unlock();
        if (http_conn) |hc| client.connection_pool.release(hc, io);
        client.deinit();
    }

    const parsed = net.parseUrl(url) catch {
        c.emit(.{ .kind = .failure, .err = "InvalidUrl" });
        return finish(c, false);
    };

    const protocol: std.http.Client.Protocol = if (parsed.secure) .tls else .plain;
    const host = std.Io.net.HostName.init(parsed.host) catch {
        c.emit(.{ .kind = .failure, .err = "InvalidUrl" });
        return finish(c, false);
    };
    http_conn = client.connectTcpOptions(.{
        .host = host,
        .port = parsed.port,
        .protocol = protocol,
    }) catch |e| {
        log.print("[ws] connect failed: {s}", .{@errorName(e)});
        c.emit(.{ .kind = .failure, .err = @errorName(e) });
        return finish(c, false);
    };
    const conn = http_conn.?;

    c.lock();
    c.stream = conn.stream_reader.stream;
    c.io = io;
    c.unlock();

    // 握手
    var seed: [16]u8 = undefined;
    io.random(&seed);
    const key = ws.encodeKey(a, seed) catch {
        c.emit(.{ .kind = .failure, .err = "OutOfMemory" });
        return finish(c, false);
    };
    defer a.free(key);
    const req = ws.handshakeRequest(a, parsed.host, parsed.port, parsed.path, key) catch {
        c.emit(.{ .kind = .failure, .err = "OutOfMemory" });
        return finish(c, false);
    };
    defer a.free(req);

    // 用户额外头（"Name: value\r\n" 形式，逐行追加，忽略空行）
    conn.stream_writer.interface.writeAll(req[0 .. req.len - 2]) catch {
        c.emit(.{ .kind = .failure, .err = "HandshakeWriteFailed" });
        return finish(c, false);
    };
    var hit = std.mem.splitSequence(u8, extra_headers, "\r\n");
    while (hit.next()) |line| {
        const t = std.mem.trim(u8, line, " \t");
        if (t.len == 0) continue;
        if (std.mem.indexOfScalar(u8, t, ':') == null) continue;
        conn.stream_writer.interface.writeAll(t) catch break;
        conn.stream_writer.interface.writeAll("\r\n") catch break;
    }
    conn.stream_writer.interface.writeAll("\r\n") catch {
        c.emit(.{ .kind = .failure, .err = "HandshakeWriteFailed" });
        return finish(c, false);
    };
    conn.stream_writer.interface.flush() catch {
        c.emit(.{ .kind = .failure, .err = "HandshakeWriteFailed" });
        return finish(c, false);
    };

    // 读响应头（直到 CRLFCRLF，上限 32 KiB）
    var resp: std.ArrayListUnmanaged(u8) = .empty;
    defer resp.deinit(a);
    {
        var buf: [2048]u8 = undefined;
        while (resp.items.len < 32 * 1024) {
            const n = readAvail(&conn.stream_reader.interface, &buf) catch {
                c.emit(.{ .kind = .failure, .err = "HandshakeReadFailed" });
                return finish(c, false);
            };
            if (n == 0) {
                c.emit(.{ .kind = .failure, .err = "HandshakeClosed" });
                return finish(c, false);
            }
            resp.appendSlice(a, buf[0..n]) catch {
                c.emit(.{ .kind = .failure, .err = "OutOfMemory" });
                return finish(c, false);
            };
            if (std.mem.indexOf(u8, resp.items, "\r\n\r\n") != null) break;
        }
    }
    const expected = ws.acceptKey(key);
    ws.verifyHandshake(resp.items, &expected) catch {
        log.print("[ws] handshake rejected", .{});
        c.emit(.{ .kind = .failure, .err = "HandshakeRejected" });
        return finish(c, false);
    };

    // 握手后可能已经读到帧字节（服务端急切发送）→ 保留尾部
    var pending: std.ArrayListUnmanaged(u8) = .empty;
    defer pending.deinit(a);
    if (std.mem.indexOf(u8, resp.items, "\r\n\r\n")) |idx| {
        const rest = resp.items[idx + 4 ..];
        if (rest.len > 0) pending.appendSlice(a, rest) catch {};
    }

    // writer 线程：握手完成后才有意义
    c.writer = std.Thread.spawn(.{ .stack_size = threadStackSize(256 * 1024) }, runWriter, .{ c, conn, io }) catch {
        c.emit(.{ .kind = .failure, .err = "ThreadSpawnFailed" });
        return finish(c, false);
    };

    c.emit(.{ .kind = .open });
    log.print("[ws] open id={d} {s}:{d}", .{ c.id, parsed.host, parsed.port });

    var buf: [8192]u8 = undefined;
    while (!c.stopping.load(.acquire)) {
        // 先消费已缓冲的完整帧
        while (true) {
            const parsed_frame = ws.parseFrame(a, pending.items) catch |e| switch (e) {
                error.NeedMore => break,
                else => {
                    c.emit(.{ .kind = .failure, .err = @errorName(e) });
                    return finish(c, false);
                },
            };
            defer a.free(parsed_frame.payload);
            const consumed = parsed_frame.consumed;
            switch (parsed_frame.opcode) {
                .text => c.emit(.{ .kind = .message, .data = parsed_frame.payload }),
                .binary => c.emit(.{ .kind = .message, .data = parsed_frame.payload, .binary = true }),
                .ping => {
                    // 自动回 pong（RFC 6455 §5.5.3 要求）
                    c.lock();
                    var mask: [4]u8 = undefined;
                    c.prng.random().bytes(&mask);
                    c.unlock();
                    if (ws.encodeFrame(c.alloc, .pong, parsed_frame.payload, mask)) |f| {
                        _ = c.enqueue(f);
                    } else |_| {}
                },
                .close => {
                    const code: u16 = if (parsed_frame.payload.len >= 2)
                        std.mem.readInt(u16, parsed_frame.payload[0..2], .big)
                    else
                        1005;
                    const reason = if (parsed_frame.payload.len > 2) parsed_frame.payload[2..] else "";
                    // close 事件已在上面发出 → finish 不再补发（否则前端收到两次）
                    c.emit(.{ .kind = .close, .code = code, .data = reason });
                    return finish(c, true);
                },
                else => {},
            }
            // 移除已消费字节
            const remain = pending.items.len - consumed;
            if (remain > 0) std.mem.copyForwards(u8, pending.items[0..remain], pending.items[consumed..]);
            pending.shrinkRetainingCapacity(remain);
        }

        const n = readAvail(&conn.stream_reader.interface, &buf) catch {
            c.emit(.{ .kind = .failure, .err = "ReadFailed" });
            return finish(c, false);
        };
        if (n == 0) {
            // 对端直接断（1006）：close 已发，finish 不重复
            c.emit(.{ .kind = .close, .code = 1006, .data = "" });
            return finish(c, true);
        }
        pending.appendSlice(a, buf[0..n]) catch {
            c.emit(.{ .kind = .failure, .err = "OutOfMemory" });
            return finish(c, false);
        };
    }
    finish(c, false);
}

fn runWriter(c: *Conn, conn: *std.http.Client.Connection, io: std.Io) void {
    while (!c.stopping.load(.acquire)) {
        switch (c.takeFrameForWriter()) {
            .frame => |frame| {
                defer c.alloc.free(frame);
                conn.stream_writer.interface.writeAll(frame) catch {
                    c.emit(.{ .kind = .failure, .err = "WriteFailed" });
                    c.stopping.store(true, .release);
                    return;
                };
                conn.stream_writer.interface.flush() catch {
                    c.emit(.{ .kind = .failure, .err = "FlushFailed" });
                    c.stopping.store(true, .release);
                    return;
                };
                continue;
            },
            // 队列空：关闭流程已启动且没有待写帧 → writer 可以退出
            .done => return,
            .idle => {},
        }
        std.Io.sleep(io, .fromMilliseconds(5), .awake) catch return;
    }
}

/// 连接收尾：置 stopping（reader 循环与 writer 都据此退出）。
/// `closed_sent` 为真表示调用点已经发过 close 事件，这里不再补发——
/// 否则前端会收到两次 close（首版就是这样）。
fn finish(c: *Conn, closed_sent: bool) void {
    c.stopping.store(true, .release);
    if (!closed_sent) c.emit(.{ .kind = .close, .code = 1000, .data = "" });
}

// ---------------------------------------------------------------------------
// 测试：URL 解析与帧往返（协议层由 ws.zig 覆盖，这里只锁本模块的接线假设）
// ---------------------------------------------------------------------------

const testing = std.testing;

// ---------------------------------------------------------------------------
// 端到端：本地最小 WS 服务端 → 真跑 runReader / runWriter 全路径
//
// 本模块平台无关，因此 Windows/Linux/macOS 都能跑这条用例（不依赖 TLS：
// 走 ws:// 明文回环）。覆盖：DNS/连接 → 握手写 → 握手读 → verifyHandshake →
// 握手尾帧保留 → open → 收 text → 收 ping（自动回 pong）→ 客户端 close →
// 对端 close echo → 事件序列与资源回收。
// ---------------------------------------------------------------------------

const E2eRec = struct {
    kind: Kind,
    data: [64]u8 = undefined,
    len: usize = 0,
    code: u16 = 0,
    binary: bool = false,
};

/// 单写者（reader 线程）+ 单读者（测试线程）的事件收集器：
/// 写槽位后 release-store 计数，读者 acquire-load 后才读槽位。
const E2eSink = struct {
    n: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    recs: [8]E2eRec = undefined,

    fn onEvent(ctx: ?*anyopaque, _: i64, ev: Event) void {
        const self: *E2eSink = @ptrCast(@alignCast(ctx orelse return));
        const i = self.n.load(.monotonic);
        if (i >= self.recs.len) return;
        var r = E2eRec{ .kind = ev.kind, .code = ev.code, .binary = ev.binary };
        // failure 的载荷在 err 字段（data 只用于 message/close）
        const src: []const u8 = if (ev.kind == .failure) (ev.err orelse "") else ev.data;
        const l = @min(src.len, r.data.len);
        @memcpy(r.data[0..l], src[0..l]);
        r.len = l;
        self.recs[i] = r;
        self.n.store(i + 1, .release);
    }

    fn count(self: *E2eSink) usize {
        return self.n.load(.acquire);
    }
};

/// 最小 WS 服务端：只做握手 + 定序收发，专门用来驱动客户端全路径。
const E2eServer = struct {
    port: u16,
    err: ?anyerror = null,
    /// 服务端实际收到的客户端文本帧（用于断言掩码帧被正确解码）
    got_text: [32]u8 = undefined,
    got_len: usize = 0,
    got_pong: bool = false,
    got_close: bool = false,
    /// 握手后只收不发：用于验证「活跃连接上 destroy 能唤醒阻塞读」
    silent: bool = false,

    fn run(self: *E2eServer) void {
        const a = std.heap.page_allocator;
        var threaded: std.Io.Threaded = .init(a, .{});
        defer threaded.deinit();
        const io = threaded.io();

        const addr = std.Io.net.IpAddress.parse("127.0.0.1", self.port) catch |e| {
            self.err = e;
            return;
        };
        var srv = addr.listen(io, .{ .reuse_address = true }) catch |e| {
            self.err = e;
            return;
        };
        defer srv.deinit(io);

        const stream = srv.accept(io) catch |e| {
            self.err = e;
            return;
        };
        var rbuf: [4096]u8 = undefined;
        var wbuf: [4096]u8 = undefined;
        var rd = stream.reader(io, &rbuf);
        var wr = stream.writer(io, &wbuf);

        // 1. 读握手请求
        var head: std.ArrayListUnmanaged(u8) = .empty;
        defer head.deinit(a);
        {
            var tmp: [1024]u8 = undefined;
            while (head.items.len < 8192) {
                const n = readAvail(&rd.interface, &tmp) catch |e| {
                    self.err = e;
                    return;
                };
                if (n == 0) {
                    self.err = error.HandshakeEof;
                    return;
                }
                head.appendSlice(a, tmp[0..n]) catch {
                    self.err = error.OutOfMemory;
                    return;
                };
                if (std.mem.indexOf(u8, head.items, "\r\n\r\n") != null) break;
            }
        }

        // 2. 必须带 Upgrade 与合法 key（否则说明客户端请求构造错了）
        if (std.mem.indexOf(u8, head.items, "Upgrade: websocket") == null) {
            self.err = error.MissingUpgradeHeader;
            return;
        }
        const key_marker = "Sec-WebSocket-Key: ";
        const kstart = (std.mem.indexOf(u8, head.items, key_marker) orelse {
            self.err = error.MissingKey;
            return;
        }) + key_marker.len;
        const kend = std.mem.indexOfPos(u8, head.items, kstart, "\r\n") orelse {
            self.err = error.MissingKey;
            return;
        };
        const client_key = head.items[kstart..kend];

        // 3. 回 101
        const accept = ws.acceptKey(client_key);
        const resp = std.fmt.allocPrint(
            a,
            "HTTP/1.1 101 Switching Protocols\r\n" ++
                "Upgrade: websocket\r\n" ++
                "Connection: Upgrade\r\n" ++
                "Sec-WebSocket-Accept: {s}\r\n\r\n",
            .{accept},
        ) catch {
            self.err = error.OutOfMemory;
            return;
        };
        defer a.free(resp);
        wr.interface.writeAll(resp) catch |e| {
            self.err = e;
            return;
        };
        wr.interface.flush() catch |e| {
            self.err = e;
            return;
        };

        // 4. 读客户端帧（关掉掩码后按序处理）
        var pending: std.ArrayListUnmanaged(u8) = .empty;
        defer pending.deinit(a);
        var sent_world = false;
        while (true) {
            while (parseOrNull(self, a, pending.items)) |f| {
                defer a.free(f.payload);
                if (f.opcode == .close) {
                    const echo = ws.encodeFrameServer(a, .close, f.payload) catch {
                        self.err = error.OutOfMemory;
                        return;
                    };
                    defer a.free(echo);
                    wr.interface.writeAll(echo) catch |e| {
                        self.err = e;
                        return;
                    };
                    wr.interface.flush() catch |e| {
                        self.err = e;
                        return;
                    };
                    return;
                }
                const consumed = f.consumed;
                switch (f.opcode) {
                    .text => {
                        const l = @min(f.payload.len, self.got_text.len);
                        @memcpy(self.got_text[0..l], f.payload[0..l]);
                        self.got_len = l;
                        if (!sent_world and !self.silent) {
                            sent_world = true;
                            // 回一条 text + 一条 ping（验证客户端自动 pong）
                            const t = ws.encodeFrameServer(a, .text, "world") catch {
                                self.err = error.OutOfMemory;
                                return;
                            };
                            defer a.free(t);
                            const p = ws.encodeFrameServer(a, .ping, "p") catch {
                                self.err = error.OutOfMemory;
                                return;
                            };
                            defer a.free(p);
                            wr.interface.writeAll(t) catch |e| {
                                self.err = e;
                                return;
                            };
                            wr.interface.writeAll(p) catch |e| {
                                self.err = e;
                                return;
                            };
                            wr.interface.flush() catch |e| {
                                self.err = e;
                                return;
                            };
                        }
                    },
                    .pong => self.got_pong = true,
                    else => {},
                }
                const remain = pending.items.len - consumed;
                if (remain > 0) std.mem.copyForwards(u8, pending.items[0..remain], pending.items[consumed..]);
                pending.shrinkRetainingCapacity(remain);
            }
            var tmp: [1024]u8 = undefined;
            const n = readAvail(&rd.interface, &tmp) catch |e| {
                self.err = e;
                return;
            };
            if (n == 0) return; // 客户端直接断（也已覆盖）
            pending.appendSlice(a, tmp[0..n]) catch {
                self.err = error.OutOfMemory;
                return;
            };
        }
    }

    fn parseOrNull(self: *E2eServer, a: Allocator, bytes: []const u8) ?ws.Frame {
        const f = ws.parseFrame(a, bytes) catch |e| switch (e) {
            error.NeedMore => return null,
            else => {
                self.err = e;
                return null;
            },
        };
        return f;
    }
};

test "ws_std: 端到端跑通 runReader/runWriter 全路径" {
    const a = testing.allocator;

    // 选一个可用端口（固定段内轮询，避免依赖内核回填端口）
    var port: u16 = 39271;
    var srv = E2eServer{ .port = port };
    var t: ?std.Thread = null;
    while (port < 39371) : (port += 1) {
        srv = .{ .port = port };
        t = std.Thread.spawn(.{ .stack_size = threadStackSize(256 * 1024) }, E2eServer.run, .{&srv}) catch null;
        if (t != null) break;
    }
    const thread = t orelse return error.SkipZigTest;
    // 给服务端一点时间进入 accept（连不上会走客户端 failure 路径，超时兜底）
    std.Io.sleep(fs_shared_io(), .fromMilliseconds(50), .awake) catch {};

    var sink = E2eSink{ .recs = undefined };
    const url = try std.fmt.allocPrint(a, "ws://127.0.0.1:{d}/echo", .{port});
    defer a.free(url);

    const conn = start(a, .{ .id = 7, .url = url }, .{
        .ctx = @ptrCast(&sink),
        .on_event = E2eSink.onEvent,
    }) catch |e| {
        thread.join();
        return e;
    };

    // 等 open
    const waitFor = struct {
        fn f(s: *E2eSink, want: usize, ms: u64) !usize {
            var elapsed: u64 = 0;
            while (elapsed < ms) : (elapsed += 5) {
                const n = s.count();
                if (n >= want) return n;
                std.Io.sleep(fs_shared_io(), .fromMilliseconds(5), .awake) catch {};
            }
            return error.Timeout;
        }
    }.f;

    _ = try waitFor(&sink, 1, 3000);
    try testing.expectEqual(Kind.open, sink.recs[0].kind);

    // 发文本（走 writer 线程 + 掩码）
    try testing.expect(send(conn, "hello", false));

    // 等服务端回 world（message 事件）
    _ = try waitFor(&sink, 2, 3000);
    try testing.expectEqual(Kind.message, sink.recs[1].kind);
    try testing.expectEqualStrings("world", sink.recs[1].data[0..sink.recs[1].len]);

    // 主动关闭 → 对端 echo close → 客户端应只发一次 close 事件
    close(conn, 1000, "bye");
    _ = try waitFor(&sink, 3, 3000);
    try testing.expectEqual(Kind.close, sink.recs[2].kind);
    try testing.expectEqual(@as(u16, 1000), sink.recs[2].code);

    // 不应出现第 4 个事件（尤其不该重复 close）
    std.Io.sleep(fs_shared_io(), .fromMilliseconds(100), .awake) catch {};
    try testing.expectEqual(@as(usize, 3), sink.count());

    destroy(conn);
    thread.join();

    // 服务端侧断言：掩码帧被正确还原、pong 自动发出、收到 close
    try testing.expectEqual(@as(?anyerror, null), srv.err);
    try testing.expectEqualStrings("hello", srv.got_text[0..srv.got_len]);
    try testing.expect(srv.got_pong);
}

test "ws_std: 连接活跃时 destroy 能唤醒阻塞的 reader（不死锁）" {
    // Windows 的 overlapped recv 不会被 shutdown 唤醒（见 destroy 注释）；
    // 本模块生产路径是 POSIX，Windows 上的强杀语义不成立，故跳过该断言。
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const a = testing.allocator;
    var port: u16 = 39471;
    var srv = E2eServer{ .port = port, .silent = true };
    var t: ?std.Thread = null;
    while (port < 39571) : (port += 1) {
        srv = .{ .port = port, .silent = true };
        t = std.Thread.spawn(.{ .stack_size = threadStackSize(256 * 1024) }, E2eServer.run, .{&srv}) catch null;
        if (t != null) break;
    }
    const thread = t orelse return error.SkipZigTest;
    std.Io.sleep(fs_shared_io(), .fromMilliseconds(50), .awake) catch {};

    var sink = E2eSink{ .recs = undefined };
    const url = try std.fmt.allocPrint(a, "ws://127.0.0.1:{d}/silent", .{port});
    defer a.free(url);
    const conn = try start(a, .{ .id = 11, .url = url }, .{
        .ctx = @ptrCast(&sink),
        .on_event = E2eSink.onEvent,
    });

    // 等 open，此时 reader 已进入阻塞读循环
    var waited: u64 = 0;
    while (sink.count() < 1 and waited < 3000) : (waited += 5) {
        std.Io.sleep(fs_shared_io(), .fromMilliseconds(5), .awake) catch {};
    }
    try testing.expectEqual(Kind.open, sink.recs[0].kind);

    // watchdog：destroy 若不能唤醒 reader，3s 后判死（避免测试整体挂死）
    const Wd = struct {
        fn f(flag: *std.atomic.Value(bool)) void {
            var waited_ms: u64 = 0;
            while (waited_ms < 3000) : (waited_ms += 10) {
                if (flag.load(.acquire)) return;
                std.Io.sleep(fs_shared_io(), .fromMilliseconds(10), .awake) catch {};
            }
            if (flag.load(.acquire)) return;
            std.debug.print("\n[e2e] destroy 未能在 3s 内返回（reader 未被唤醒）\n", .{});
            std.process.abort();
        }
    };
    var done = std.atomic.Value(bool).init(false);
    const wd = try std.Thread.spawn(.{ .stack_size = threadStackSize(64 * 1024) }, Wd.f, .{&done});
    wd.detach();

    // 直接 destroy（reader 正阻塞在读上）：必须靠 shutdown 唤醒
    destroy(conn);
    done.store(true, .release);

    thread.join();
    try testing.expectEqual(@as(?anyerror, null), srv.err);
}

test "ws_std: 连接参数解析（tls/plain + 端口默认）" {
    const a = testing.allocator;
    const w1 = try net.parseUrl("wss://example.com/ws");
    try testing.expect(w1.secure);
    try testing.expectEqual(@as(u16, 443), w1.port);
    try testing.expectEqualStrings("/ws", w1.path);

    const w2 = try net.parseUrl("ws://127.0.0.1:8765/echo");
    try testing.expect(!w2.secure);
    try testing.expectEqual(@as(u16, 8765), w2.port);

    // 帧编码后再解析回来（掩码帧往返）
    const mask = [4]u8{ 1, 2, 3, 4 };
    const f = try ws.encodeFrame(a, .text, "hello", mask);
    defer a.free(f);
    const parsed = try ws.parseFrame(a, f);
    defer a.free(parsed.payload);
    try testing.expectEqualStrings("hello", parsed.payload);
    try testing.expectEqual(ws.Opcode.text, parsed.opcode);
}
