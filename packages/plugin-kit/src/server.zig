//! MCP stdio 服务器框架 + 宿主事件回调（`zilt/host-event` → `zilt/plugin-event`）。
//! 纯函数式行处理（`handleLine`）便于单测；`serveStdio` 负责真实 stdio 循环。
const std = @import("std");
const protocol = @import("protocol.zig");
const proxy = @import("proxy.zig");

/// 工具回调：返回文本（必须分配自 `host.alloc`，由框架负责释放并包装为
/// `result.content[0].text`）；返回错误时框架回 JSON-RPC `-32603`
/// （message 取 `host.error_message` 或 `@errorName(err)`）。
pub const Tool = struct {
    name: []const u8,
    description: []const u8 = "",
    input_schema_json: []const u8 = "{\"type\":\"object\"}",
    handler: *const fn (ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8,
};

/// 传给工具回调 / 宿主事件回调的宿主通道：反向 RPC + 主动发插件事件。
pub const HostChannel = struct {
    alloc: std.mem.Allocator,
    rd: ?*std.Io.Reader = null,
    wr: *std.Io.Writer,
    next_req_id: *i64,
    /// 工具内自定义错误消息（设置后工具返回错误时用它替代 `@errorName(e)`）。
    error_message: ?[]const u8 = null,

    pub fn request(self: *HostChannel, method: []const u8, params_json: []const u8) !proxy.Reply {
        const r = self.rd orelse return error.HostUnavailable;
        return proxy.callReverse(self.alloc, r, self.wr, self.next_req_id, method, params_json);
    }

    pub fn fsRead(self: *HostChannel, scope: []const u8, path: []const u8) !proxy.Reply {
        const p = try proxy.fsReadParams(self.alloc, scope, path, 0, null);
        defer self.alloc.free(p);
        return self.request("zilt/fs", p);
    }

    pub fn fsWrite(self: *HostChannel, scope: []const u8, path: []const u8, data: []const u8) !proxy.Reply {
        const p = try proxy.fsWriteParams(self.alloc, scope, path, data, false);
        defer self.alloc.free(p);
        return self.request("zilt/fs", p);
    }

    pub fn http(self: *HostChannel, opts: proxy.HttpOptions) !proxy.Reply {
        const p = try proxy.httpParams(self.alloc, opts);
        defer self.alloc.free(p);
        return self.request("zilt/http", p);
    }

    pub fn settingsGet(self: *HostChannel, key: []const u8) !proxy.Reply {
        const p = try proxy.settingsGetParams(self.alloc, key);
        defer self.alloc.free(p);
        return self.request("zilt/settings", p);
    }

    pub fn settingsSetJson(self: *HostChannel, key: []const u8, value_json: []const u8) !proxy.Reply {
        const p = try proxy.settingsSetParams(self.alloc, key, value_json);
        defer self.alloc.free(p);
        return self.request("zilt/settings", p);
    }

    /// 发 `zilt/plugin-event` 通知（需事件在 manifest `provides.events` 白名单内）。
    pub fn emitEvent(self: *HostChannel, event: []const u8, payload_json: []const u8) !void {
        const note = try protocol.encodePluginEvent(self.alloc, event, payload_json);
        defer self.alloc.free(note);
        try self.wr.writeAll(note);
        try self.wr.writeAll("\n");
        try self.wr.flush();
    }
};

pub const ServerOptions = struct {
    name: []const u8,
    version: []const u8 = "0.1.0",
    protocol_version: []const u8 = "2024-11-05",
    tools: []const Tool,
    /// `zilt/host-event` 通知回调；`params_json` 生命周期仅限本次回调。
    on_host_event: ?*const fn (ctx: ?*anyopaque, params_json: []const u8, host: *HostChannel) void = null,
    ctx: ?*anyopaque = null,
};

pub const Server = struct {
    opts: ServerOptions,
    next_req_id: i64 = 900000,

    pub fn init(opts: ServerOptions) Server {
        return .{ .opts = opts };
    }

    fn findTool(self: *Server, name: []const u8) ?Tool {
        for (self.opts.tools) |t| {
            if (std.mem.eql(u8, t.name, name)) return t;
        }
        return null;
    }

    fn writeLine(self: *Server, alloc: std.mem.Allocator, wr: *std.Io.Writer, text: []const u8) !void {
        _ = self;
        try wr.writeAll(text);
        try wr.writeAll("\n");
        try wr.flush();
        _ = alloc;
    }

    /// 处理一行输入；需要回包时写往 `wr`（单行 + `\n`）。通知/无关行不写响应。
    pub fn handleLine(self: *Server, alloc: std.mem.Allocator, line_raw: []const u8, rd: ?*std.Io.Reader, wr: *std.Io.Writer) !void {
        const line = std.mem.trim(u8, line_raw, " \t\r\n");
        if (line.len == 0 or line.len > protocol.max_line_bytes) return;
        var parsed = std.json.parseFromSlice(std.json.Value, alloc, line, .{}) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) return;
        const obj = parsed.value.object;
        const mv = obj.get("method") orelse return; // 宿主回包（非阻塞等待场景）→ 忽略
        if (mv != .string) return;
        const method = mv.string;

        var host: HostChannel = .{
            .alloc = alloc,
            .rd = rd,
            .wr = wr,
            .next_req_id = &self.next_req_id,
        };

        if (std.mem.eql(u8, method, "zilt/host-event")) {
            if (self.opts.on_host_event) |cb| {
                const params_raw = if (obj.get("params")) |pv|
                    try std.json.Stringify.valueAlloc(alloc, pv, .{})
                else
                    try alloc.dupe(u8, "{}");
                defer alloc.free(params_raw);
                cb(self.opts.ctx, params_raw, &host);
            }
            return;
        }

        const id_v = obj.get("id") orelse return; // 其它通知不回包
        const id_json = try std.json.Stringify.valueAlloc(alloc, id_v, .{});
        defer alloc.free(id_json);

        if (std.mem.eql(u8, method, "initialize")) {
            const n_q = try std.json.Stringify.valueAlloc(alloc, self.opts.name, .{});
            defer alloc.free(n_q);
            const v_q = try std.json.Stringify.valueAlloc(alloc, self.opts.version, .{});
            defer alloc.free(v_q);
            const p_q = try std.json.Stringify.valueAlloc(alloc, self.opts.protocol_version, .{});
            defer alloc.free(p_q);
            const body = try std.fmt.allocPrint(alloc,
                "{{\"protocolVersion\":{s},\"capabilities\":{{\"tools\":{{}}}},\"serverInfo\":{{\"name\":{s},\"version\":{s}}}}}",
                .{ p_q, n_q, v_q });
            defer alloc.free(body);
            const res = try protocol.encodeResult(alloc, id_json, body);
            defer alloc.free(res);
            return self.writeLine(alloc, wr, res);
        }

        if (std.mem.eql(u8, method, "ping")) {
            const res = try protocol.encodeResult(alloc, id_json, "{}");
            defer alloc.free(res);
            return self.writeLine(alloc, wr, res);
        }

        if (std.mem.eql(u8, method, "tools/list")) {
            var buf: std.ArrayListUnmanaged(u8) = .empty;
            defer buf.deinit(alloc);
            try buf.appendSlice(alloc, "{\"tools\":[");
            for (self.opts.tools, 0..) |t, i| {
                if (i != 0) try buf.append(alloc, ',');
                const tn = try std.json.Stringify.valueAlloc(alloc, t.name, .{});
                defer alloc.free(tn);
                const td = try std.json.Stringify.valueAlloc(alloc, t.description, .{});
                defer alloc.free(td);
                try buf.print(alloc, "{{\"name\":{s},\"description\":{s},\"inputSchema\":{s}}}", .{ tn, td, t.input_schema_json });
            }
            try buf.appendSlice(alloc, "]}");
            const res = try protocol.encodeResult(alloc, id_json, buf.items);
            defer alloc.free(res);
            return self.writeLine(alloc, wr, res);
        }

        if (std.mem.eql(u8, method, "tools/call")) {
            const params = obj.get("params") orelse return;
            if (params != .object) {
                const er = try protocol.encodeError(alloc, id_json, -32602, "invalid params");
                defer alloc.free(er);
                return self.writeLine(alloc, wr, er);
            }
            const name_v = params.object.get("name") orelse {
                const er = try protocol.encodeError(alloc, id_json, -32602, "missing tool name");
                defer alloc.free(er);
                return self.writeLine(alloc, wr, er);
            };
            if (name_v != .string) {
                const er = try protocol.encodeError(alloc, id_json, -32602, "invalid tool name");
                defer alloc.free(er);
                return self.writeLine(alloc, wr, er);
            }
            const tool = self.findTool(name_v.string) orelse {
                const msg = try std.fmt.allocPrint(alloc, "unknown tool {s}", .{name_v.string});
                defer alloc.free(msg);
                const er = try protocol.encodeError(alloc, id_json, -32601, msg);
                defer alloc.free(er);
                return self.writeLine(alloc, wr, er);
            };
            const args_json = if (params.object.get("arguments")) |av|
                try std.json.Stringify.valueAlloc(alloc, av, .{})
            else
                try alloc.dupe(u8, "{}");
            defer alloc.free(args_json);

            host.error_message = null;
            const out_text = tool.handler(self.opts.ctx, args_json, &host) catch |e| {
                const er = try protocol.encodeError(alloc, id_json, -32603, host.error_message orelse @errorName(e));
                defer alloc.free(er);
                return self.writeLine(alloc, wr, er);
            };
            defer alloc.free(out_text);
            const res = try protocol.encodeToolTextResult(alloc, id_json, out_text);
            defer alloc.free(res);
            return self.writeLine(alloc, wr, res);
        }

        // 未知请求方法：JSON-RPC method not found；无 id 的通知已在上面返回。
        const er = try protocol.encodeError(alloc, id_json, -32601, "method not found");
        defer alloc.free(er);
        return self.writeLine(alloc, wr, er);
    }

    /// 标准 MCP stdio 服务循环（stdin EOF 时退出）。
    pub fn serveStdio(self: *Server, alloc: std.mem.Allocator) !void {
        var threaded: std.Io.Threaded = .init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var rbuf: [64 * 1024]u8 = undefined;
        var wbuf: [64 * 1024]u8 = undefined;
        var rd = std.Io.File.stdin().reader(io, &rbuf);
        var wr = std.Io.File.stdout().writer(io, &wbuf);
        while (true) {
            const maybe = rd.interface.takeDelimiter('\n') catch break;
            const line = maybe orelse break;
            try self.handleLine(alloc, line, &rd.interface, &wr.interface);
        }
    }
};

const TestState = struct {
    events: usize = 0,
    last_event: [64]u8 = undefined,
    last_len: usize = 0,
};

fn testHello(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    return std.fmt.allocPrint(host.alloc, "{{\"echo\":{s}}}", .{args_json});
}

fn testFail(_: ?*anyopaque, _: []const u8, host: *HostChannel) anyerror![]u8 {
    host.error_message = "custom failure message";
    return error.Rejected;
}

fn testHostEvent(ctx: ?*anyopaque, params_json: []const u8, host: *HostChannel) void {
    const st: *TestState = @ptrCast(@alignCast(ctx.?));
    st.events += 1;
    const n = @min(params_json.len, st.last_event.len);
    @memcpy(st.last_event[0..n], params_json[0..n]);
    st.last_len = n;
    host.emitEvent("echoEvent", params_json) catch {};
}

test "server: initialize / tools/list / tools/call / 错误传导" {
    const a = std.testing.allocator;
    // 用 Allocating Writer 捕获输出帧并逐行校验。
    const aw = try a.create(std.Io.Writer.Allocating);
    aw.* = .init(a);
    defer { aw.deinit(); a.destroy(aw); }

    var server = Server.init(.{
        .name = "demo",
        .version = "0.1.0",
        .tools = &.{
            .{ .name = "hello", .description = "回显", .handler = testHello },
            .{ .name = "fail", .handler = testFail },
        },
    });
    const wr = &aw.writer;

    try server.handleLine(a, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\"}", null, wr);
    try server.handleLine(a, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", null, wr);
    try server.handleLine(a, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}", null, wr);
    try server.handleLine(a, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"hello\",\"arguments\":{\"x\":5}}}", null, wr);
    try server.handleLine(a, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"fail\",\"arguments\":{}}}", null, wr);
    try server.handleLine(a, "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\"}}", null, wr);

    const out = aw.written();
    var it = std.mem.splitScalar(u8, out, '\n');
    var lines: usize = 0;
    var saw_init = false;
    var saw_echo = false;
    var saw_custom_err = false;
    var saw_unknown = false;
    while (it.next()) |l| {
        if (l.len == 0) continue;
        lines += 1;
        var p = try std.json.parseFromSlice(std.json.Value, a, l, .{});
        defer p.deinit();
        const o = p.value.object;
        const idv = o.get("id").?;
        if (idv.integer == 1) {
            try std.testing.expectEqualStrings("demo", o.get("result").?.object.get("serverInfo").?.object.get("name").?.string);
            saw_init = true;
        } else if (idv.integer == 2) {
            try std.testing.expectEqual(@as(usize, 2), o.get("result").?.object.get("tools").?.array.items.len);
        } else if (idv.integer == 3) {
            const txt = o.get("result").?.object.get("content").?.array.items[0].object.get("text").?.string;
            try std.testing.expectEqualStrings("{\"echo\":{\"x\":5}}", txt);
            saw_echo = true;
        } else if (idv.integer == 4) {
            try std.testing.expectEqualStrings("custom failure message", o.get("error").?.object.get("message").?.string);
            saw_custom_err = true;
        } else if (idv.integer == 5) {
            saw_unknown = true;
        }
    }
    // 通知不产出行 → 5 条响应
    try std.testing.expectEqual(@as(usize, 5), lines);
    try std.testing.expect(saw_init and saw_echo and saw_custom_err and saw_unknown);
}

test "server: zilt/host-event 通知触发回调并回发 zilt/plugin-event" {
    const a = std.testing.allocator;
    const aw = try a.create(std.Io.Writer.Allocating);
    aw.* = .init(a);
    defer { aw.deinit(); a.destroy(aw); }

    var st: TestState = .{};
    var server = Server.init(.{
        .name = "demo",
        .tools = &.{},
        .on_host_event = testHostEvent,
        .ctx = &st,
    });
    try server.handleLine(a, "{\"jsonrpc\":\"2.0\",\"method\":\"zilt/host-event\",\"params\":{\"windowMoved\":{\"x\":1}}}", null, &aw.writer);
    try std.testing.expectEqual(@as(usize, 1), st.events);
    const out = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, out, "\"method\":\"zilt/plugin-event\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "\"event\":\"echoEvent\"") != null);
}
