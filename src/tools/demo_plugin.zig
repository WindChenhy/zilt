//! v0.7.0 demo 插件——MCP stdio 服务器子集（进程外插件的最小可用实现，
//! ADR_v0.7_plugin_loading.md）。行协议：一行一条 JSON-RPC（与宿主 plugin_host 对齐）。
//!
//! 工具面（与 plugins/demo/zilt-plugin.json 的 provides 一致）：
//!   echo   —— arguments 原样回显：result.content[0].text = {"echo":<arguments>}
//!   fail   —— 恒定返回 JSON-RPC error（宿主冒烟断言 CallFailed 传导）
//!   emit   —— 发一条 notification zilt/plugin-event {"plugin":"demo"}（事件面冒烟）
//!   hostFs —— v0.7.6：反向 zilt/fs 请求经宿主代理执行，结果回 → {"fs":<result>}
//!             （拒绝时为 {"error":"<名称>"}，供冒烟断言 ScopeDenied/PathEscape）
//!   hostHttp —— v0.7.6：反向 zilt/http（结果 → {"http":<result>}；拒绝 → {"error":...}）
//!   menuApp / menuTray —— v0.8.2：原生 app/tray 菜单点击探针（{} 即可调用）
//!   settingsAll / settingsSet —— v0.8.2：反向 zilt/settings（全量读 / 单键写）
//!
//! stdin EOF → 退出。

const std = @import("std");

// 行协议：响应必须单行（宿主按 \n 分帧——多行 JSON 会被逐行误解析）
const tools_json = "{\"tools\":[{\"name\":\"echo\",\"description\":\"回显 arguments\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"fail\",\"description\":\"恒定失败（冒烟断言错误传导）\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"emit\",\"description\":\"发一条 zilt/plugin-event 通知\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"hostFs\",\"description\":\"经宿主代理执行 zilt/fs\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"hostHttp\",\"description\":\"经宿主代理执行 zilt/http\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"menuApp\",\"description\":\"app 菜单点击探针\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"menuTray\",\"description\":\"tray 菜单点击探针\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"settingsAll\",\"description\":\"读取全部设置（反向 zilt/settings）\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"settingsSet\",\"description\":\"写入单键设置（反向 zilt/settings）\",\"inputSchema\":{\"type\":\"object\"}}]}";

/// 插件 → 宿主反向请求 id（与宿主 tools/call id 空间无关）。
var g_host_req_id: u32 = 900000;

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    var threaded: std.Io.Threaded = .init(alloc, .{});
    const io = threaded.io();
    var rbuf: [64 * 1024]u8 = undefined;
    var wbuf: [64 * 1024]u8 = undefined;
    var rd = std.Io.File.stdin().reader(io, &rbuf);
    var wr = std.Io.File.stdout().writer(io, &wbuf);

    var line_no: u32 = 0;
    while (true) {
        const maybe_line = rd.interface.takeDelimiter('\n') catch break;
        const line = maybe_line orelse break;
        line_no += 1;
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;
        respond(alloc, &rd.interface, &wr, trimmed) catch {
            wr.interface.writeAll("[demo-plugin] respond error\n") catch {};
            wr.interface.flush() catch {};
        };
    }
}

fn respond(alloc: std.mem.Allocator, rd: *std.Io.Reader, wr: anytype, line: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, line, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return;
    const obj = parsed.value.object;
    const method_v = obj.get("method") orelse return; // 通知/未知 → 忽略
    if (method_v != .string) return;
    const method = method_v.string;
    // v0.7.6：宿主事件 → 原样回显为插件事件（双向事件冒烟）
    if (std.mem.eql(u8, method, "zilt/host-event")) {
        const params_text = if (obj.get("params")) |pv|
            try std.fmt.allocPrint(alloc, "{f}", .{std.json.fmt(pv, .{})})
        else
            try alloc.dupe(u8, "{}");
        defer alloc.free(params_text);
        const note = try std.fmt.allocPrint(
            alloc,
            "{{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{{\"event\":\"demoEvent\",\"payload\":{s}}}}}\n",
            .{params_text},
        );
        defer alloc.free(note);
        try wr.interface.writeAll(note);
        try wr.interface.flush();
        return;
    }
    const id_v = obj.get("id") orelse return; // 通知行不回包
    const id_json = try std.fmt.allocPrint(alloc, "{f}", .{std.json.fmt(id_v, .{})});
    defer alloc.free(id_json);

    var aw = std.Io.Writer.Allocating.init(alloc);
    defer aw.deinit();
    const w = &aw.writer;

    if (std.mem.eql(u8, method, "initialize")) {
        try w.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{{\"tools\":{{}}}},\"serverInfo\":{{\"name\":\"demo\",\"version\":\"1.0.0\"}}}}}}", .{id_json});
    } else if (std.mem.eql(u8, method, "tools/list")) {
        try w.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}", .{ id_json, tools_json });
    } else if (std.mem.eql(u8, method, "tools/call")) {
        const params = obj.get("params") orelse return;
        const name_v = params.object.get("name") orelse return;
        if (std.mem.eql(u8, name_v.string, "echo")) {
            // 结果 = {"echo": <arguments 原文>}——宿主把 content[0].text 原样回给 dispatch
            const args_text = if (params.object.get("arguments")) |av|
                try std.fmt.allocPrint(alloc, "{f}", .{std.json.fmt(av, .{})})
            else
                try alloc.dupe(u8, "{}");
            defer alloc.free(args_text);
            const text = try std.fmt.allocPrint(alloc, "{{\"echo\":{s}}}", .{args_text});
            defer alloc.free(text);
            return writeToolResult(alloc, wr, id_json, text);
        }
        if (std.mem.eql(u8, name_v.string, "emit")) {
            wr.interface.writeAll("{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{\"event\":\"demoEvent\",\"payload\":{\"plugin\":\"demo\"}}}\n") catch {};
            try wr.interface.flush();
            return writeToolResult(alloc, wr, id_json, "{\"emitted\":true}");
        }
        if (std.mem.eql(u8, name_v.string, "hostFs")) {
            const args_text = try toolArguments(alloc, params);
            defer alloc.free(args_text);
            const text = try hostCall(alloc, rd, wr, "zilt/fs", "fs", args_text);
            defer alloc.free(text);
            return writeToolResult(alloc, wr, id_json, text);
        }
        if (std.mem.eql(u8, name_v.string, "hostHttp")) {
            const args_text = try toolArguments(alloc, params);
            defer alloc.free(args_text);
            const text = try hostCall(alloc, rd, wr, "zilt/http", "http", args_text);
            defer alloc.free(text);
            return writeToolResult(alloc, wr, id_json, text);
        }
        if (std.mem.eql(u8, name_v.string, "menuApp")) {
            return writeToolResult(alloc, wr, id_json, "{\"menu\":\"app\"}");
        }
        if (std.mem.eql(u8, name_v.string, "menuTray")) {
            return writeToolResult(alloc, wr, id_json, "{\"menu\":\"tray\"}");
        }
        if (std.mem.eql(u8, name_v.string, "settingsAll")) {
            const text = try hostCall(alloc, rd, wr, "zilt/settings", "settings", "{\"action\":\"all\"}");
            defer alloc.free(text);
            return writeToolResult(alloc, wr, id_json, text);
        }
        if (std.mem.eql(u8, name_v.string, "settingsSet")) {
            const args = params.object.get("arguments") orelse
                return writeToolResult(alloc, wr, id_json, "{\"error\":\"MissingArguments\"}");
            const key_v = args.object.get("key") orelse
                return writeToolResult(alloc, wr, id_json, "{\"error\":\"MissingKey\"}");
            const value_v = args.object.get("value") orelse
                return writeToolResult(alloc, wr, id_json, "{\"error\":\"MissingValue\"}");
            const key_json = try std.fmt.allocPrint(alloc, "{f}", .{std.json.fmt(key_v, .{})});
            defer alloc.free(key_json);
            const value_json = try std.fmt.allocPrint(alloc, "{f}", .{std.json.fmt(value_v, .{})});
            defer alloc.free(value_json);
            const request = try std.fmt.allocPrint(
                alloc,
                "{{\"action\":\"set\",\"key\":{s},\"value\":{s}}}",
                .{ key_json, value_json },
            );
            defer alloc.free(request);
            const text = try hostCall(alloc, rd, wr, "zilt/settings", "value", request);
            defer alloc.free(text);
            return writeToolResult(alloc, wr, id_json, text);
        }
        if (std.mem.eql(u8, name_v.string, "fail")) {
            try w.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32603,\"message\":\"demo fail (smoke assertion)\"}}}}", .{id_json});
        } else {
            try w.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32601,\"message\":\"unknown tool\"}}}}", .{id_json});
        }
    } else {
        return; // 未知方法不响应（notifications/initialized 等）
    }
    try wr.interface.writeAll(aw.written());
    try wr.interface.writeAll("\n");
    try wr.interface.flush();
}

/// tools/call 的 arguments 原文（缺省 {}），调用方负责释放。
fn toolArguments(alloc: std.mem.Allocator, params: std.json.Value) ![]u8 {
    if (params.object.get("arguments")) |av| {
        return std.fmt.allocPrint(alloc, "{f}", .{std.json.fmt(av, .{})});
    }
    return alloc.dupe(u8, "{}");
}

/// v0.7.6：反向代理请求——写请求后同步等待匹配 id 的回包（跳过其它行）。
/// method = "zilt/fs" | "zilt/http" | "zilt/settings"；params_json 为原始参数 JSON；
/// 结果文本：成功 {"<key>":<result>}；失败 {"error":"<名称>"}。
fn hostCall(
    alloc: std.mem.Allocator,
    rd: *std.Io.Reader,
    wr: anytype,
    method: []const u8,
    result_key: []const u8,
    params_json: []const u8,
) ![]u8 {
    const id = g_host_req_id;
    g_host_req_id += 1;
    const req = try std.fmt.allocPrint(
        alloc,
        "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}",
        .{ id, method, params_json },
    );
    defer alloc.free(req);
    try wr.interface.writeAll(req);
    try wr.interface.writeAll("\n");
    try wr.interface.flush();

    while (true) {
        const maybe = rd.takeDelimiter('\n') catch break;
        const line = maybe orelse break;
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;
        const parsed = std.json.parseFromSlice(std.json.Value, alloc, trimmed, .{}) catch continue;
        defer parsed.deinit();
        if (parsed.value != .object) continue;
        const obj = parsed.value.object;
        const id_v = obj.get("id") orelse continue;
        if (id_v != .integer or id_v.integer != id) continue;
        if (obj.get("error")) |ev| {
            const msg: []const u8 = if (ev == .object)
                (if (ev.object.get("message")) |m| (if (m == .string) m.string else "HostError") else "HostError")
            else
                "HostError";
            return std.fmt.allocPrint(alloc, "{{\"error\":\"{s}\"}}", .{msg});
        }
        const result = obj.get("result") orelse return alloc.dupe(u8, "{\"error\":\"HostError\"}");
        const result_text = try std.fmt.allocPrint(alloc, "{f}", .{std.json.fmt(result, .{})});
        defer alloc.free(result_text);
        return std.fmt.allocPrint(alloc, "{{\"{s}\":{s}}}", .{ result_key, result_text });
    }
    return alloc.dupe(u8, "{\"error\":\"HostUnavailable\"}");
}

fn writeToolResult(alloc: std.mem.Allocator, wr: anytype, id_json: []const u8, text_raw: []const u8) !void {
    // content[0].text 是 JSON **字符串**——原文必须转义（引号/反斜杠/控制字符）
    var esc = std.Io.Writer.Allocating.init(alloc);
    defer esc.deinit();
    const ew = &esc.writer;
    try ew.writeByte('"');
    for (text_raw) |ch| {
        switch (ch) {
            '"' => try ew.writeAll("\\\""),
            '\\' => try ew.writeAll("\\\\"),
            '\n' => try ew.writeAll("\\n"),
            '\r' => try ew.writeAll("\\r"),
            '\t' => try ew.writeAll("\\t"),
            else => try ew.writeByte(ch),
        }
    }
    try ew.writeByte('"');
    var aw = std.Io.Writer.Allocating.init(alloc);
    defer aw.deinit();
    const w = &aw.writer;
    try w.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"content\":[{{\"type\":\"text\",\"text\":{s}}}]}}}}", .{ id_json, esc.written() });
    try wr.interface.writeAll(aw.written());
    try wr.interface.writeAll("\n");
    try wr.interface.flush();
}
