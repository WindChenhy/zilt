//! v0.7.0 demo 插件——MCP stdio 服务器子集（进程外插件的最小可用实现，
//! ADR_v0.7_plugin_loading.md）。行协议：一行一条 JSON-RPC（与宿主 plugin_host 对齐）。
//!
//! 工具面（与 plugins/demo/zilt-plugin.json 的 provides 一致）：
//!   echo  —— arguments 原样回显：result.content[0].text = {"echo":<arguments>}
//!   fail  —— 恒定返回 JSON-RPC error（宿主冒烟断言 CallFailed 传导）
//!   emit  —— 发一条 notification zilt/plugin-event {"plugin":"demo"}（事件面冒烟）
//!
//! stdin EOF → 退出。

const std = @import("std");

// 行协议：响应必须单行（宿主按 \n 分帧——多行 JSON 会被逐行误解析）
const tools_json = "{\"tools\":[{\"name\":\"echo\",\"description\":\"回显 arguments\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"fail\",\"description\":\"恒定失败（冒烟断言错误传导）\",\"inputSchema\":{\"type\":\"object\"}},{\"name\":\"emit\",\"description\":\"发一条 zilt/plugin-event 通知\",\"inputSchema\":{\"type\":\"object\"}}]}";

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
        respond(alloc, &wr, trimmed) catch {
            wr.interface.writeAll("[demo-plugin] respond error\n") catch {};
            wr.interface.flush() catch {};
        };
    }
}

fn respond(alloc: std.mem.Allocator, wr: anytype, line: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, alloc, line, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return;
    const obj = parsed.value.object;
    const method_v = obj.get("method") orelse return; // 通知/未知 → 忽略
    if (method_v != .string) return;
    const method = method_v.string;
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
            wr.interface.writeAll("{\"jsonrpc\":\"2.0\",\"method\":\"zilt/plugin-event\",\"params\":{\"plugin\":\"demo\"}}\n") catch {};
            try wr.interface.flush();
            return writeToolResult(alloc, wr, id_json, "{\"emitted\":true}");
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
