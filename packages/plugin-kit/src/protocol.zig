//! JSON-RPC 2.0 单行帧协议（Zilt 插件进程 ↔ 宿主 stdio 桥）。
//! 约束：每条消息一行（`\\n` 分帧，无内嵌换行）；通知无 `id`、不回包。
const std = @import("std");

pub const max_line_bytes: usize = 4 << 20; // 4 MiB

/// 请求行：`{"jsonrpc":"2.0","id":<id>,"method":<m>,"params":<raw>}`（不含末尾换行）。
pub fn encodeRequest(alloc: std.mem.Allocator, id: i64, method: []const u8, params_json: []const u8) ![]u8 {
    const m_q = try std.json.Stringify.valueAlloc(alloc, method, .{});
    defer alloc.free(m_q);
    const params = if (params_json.len == 0) "{}" else params_json;
    return std.fmt.allocPrint(alloc, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":{s},\"params\":{s}}}", .{ id, m_q, params });
}

pub fn encodeResultInt(alloc: std.mem.Allocator, id: i64, result_json: []const u8) ![]u8 {
    return std.fmt.allocPrint(alloc, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{s}}}", .{ id, result_json });
}

pub fn encodeResult(alloc: std.mem.Allocator, id_raw: []const u8, result_json: []const u8) ![]u8 {
    return std.fmt.allocPrint(alloc, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}", .{ id_raw, result_json });
}

pub fn encodeErrorInt(alloc: std.mem.Allocator, id: i64, code: i32, message: []const u8) ![]u8 {
    const msg_q = try std.json.Stringify.valueAlloc(alloc, message, .{});
    defer alloc.free(msg_q);
    return std.fmt.allocPrint(alloc, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"error\":{{\"code\":{d},\"message\":{s}}}}}", .{ id, code, msg_q });
}

pub fn encodeError(alloc: std.mem.Allocator, id_raw: []const u8, code: i32, message: []const u8) ![]u8 {
    const msg_q = try std.json.Stringify.valueAlloc(alloc, message, .{});
    defer alloc.free(msg_q);
    return std.fmt.allocPrint(alloc, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":{d},\"message\":{s}}}}}", .{ id_raw, code, msg_q });
}

pub fn encodeNotification(alloc: std.mem.Allocator, method: []const u8, params_json: []const u8) ![]u8 {
    const m_q = try std.json.Stringify.valueAlloc(alloc, method, .{});
    defer alloc.free(m_q);
    const params = if (params_json.len == 0) "{}" else params_json;
    return std.fmt.allocPrint(alloc, "{{\"jsonrpc\":\"2.0\",\"method\":{s},\"params\":{s}}}", .{ m_q, params });
}

/// 插件主动发宿主事件：`method = zilt/plugin-event`，params = `{event, payload}`。
pub fn encodePluginEvent(alloc: std.mem.Allocator, event: []const u8, payload_json: []const u8) ![]u8 {
    const ev_q = try std.json.Stringify.valueAlloc(alloc, event, .{});
    defer alloc.free(ev_q);
    const params = try std.fmt.allocPrint(alloc, "{{\"event\":{s},\"payload\":{s}}}", .{ ev_q, if (payload_json.len == 0) "{}" else payload_json });
    defer alloc.free(params);
    return encodeNotification(alloc, "zilt/plugin-event", params);
}

/// MCP tools/call 文本结果：`result.content[0].text`（`text` 自动 JSON 转义）。
pub fn encodeToolTextResult(alloc: std.mem.Allocator, id_raw: []const u8, text: []const u8) ![]u8 {
    const text_q = try std.json.Stringify.valueAlloc(alloc, text, .{});
    defer alloc.free(text_q);
    const body = try std.fmt.allocPrint(alloc, "{{\"content\":[{{\"type\":\"text\",\"text\":{s}}}]}}", .{text_q});
    defer alloc.free(body);
    return encodeResult(alloc, id_raw, body);
}

pub const LineKind = enum { request, notification, response, invalid };

/// 解析一行并分类（基于真实 JSON 对象字段，不靠字符串猜测）。
pub fn classifyLine(alloc: std.mem.Allocator, line: []const u8) LineKind {
    if (line.len > max_line_bytes) return .invalid;
    const t = std.mem.trim(u8, line, " \t\r\n");
    if (t.len == 0 or t[0] != '{') return .invalid;
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, t, .{}) catch return .invalid;
    defer parsed.deinit();
    if (parsed.value != .object) return .invalid;
    const has_method = parsed.value.object.get("method") != null;
    const has_id = parsed.value.object.get("id") != null;
    if (has_method and has_id) return .request;
    if (has_method) return .notification;
    if (has_id) return .response;
    return .invalid;
}

/// 从已解析对象里提取 `error.message`（宿主反向 RPC 错误契约：错误名放 message）。
pub fn errorMessageOf(obj: std.json.ObjectMap) []const u8 {
    const ev = obj.get("error") orelse return "";
    if (ev != .object) return "";
    const mv = ev.object.get("message") orelse return "";
    return if (mv == .string) mv.string else "";
}

test "protocol: 请求/结果/错误/通知/事件/工具文本结果均为单行且可解析" {
    const a = std.testing.allocator;
    const req = try encodeRequest(a, 900001, "zilt/http", "{\"method\":\"GET\",\"url\":\"https://x\"}");
    defer a.free(req);
    try std.testing.expect(std.mem.indexOfScalar(u8, req, '\n') == null);
    try std.testing.expectEqual(LineKind.request, classifyLine(a, req));

    const res = try encodeResult(a, "42", "{\"ok\":true}");
    defer a.free(res);
    var parsed = try std.json.parseFromSlice(std.json.Value, a, res, .{});
    defer parsed.deinit();
    try std.testing.expect(parsed.value.object.get("result").?.object.get("ok").?.bool);
    try std.testing.expectEqual(LineKind.response, classifyLine(a, res));

    const err = try encodeError(a, "7", -32603, "bad \"quote\"\nline");
    defer a.free(err);
    var pe = try std.json.parseFromSlice(std.json.Value, a, err, .{});
    defer pe.deinit();
    try std.testing.expectEqualStrings("bad \"quote\"\nline", errorMessageOf(pe.value.object));

    const note = try encodeNotification(a, "zilt/host-event", "{\"a\":1}");
    defer a.free(note);
    try std.testing.expectEqual(LineKind.notification, classifyLine(a, note));

    const ev = try encodePluginEvent(a, "changed", "{\"n\":2}");
    defer a.free(ev);
    var p2 = try std.json.parseFromSlice(std.json.Value, a, ev, .{});
    defer p2.deinit();
    try std.testing.expectEqualStrings("zilt/plugin-event", p2.value.object.get("method").?.string);

    const tr = try encodeToolTextResult(a, "3", "{\"hello\":\"world\"}\n第二行");
    defer a.free(tr);
    var p3 = try std.json.parseFromSlice(std.json.Value, a, tr, .{});
    defer p3.deinit();
    try std.testing.expect(std.mem.indexOfScalar(u8, tr, '\n') == null);
    const content = p3.value.object.get("result").?.object.get("content").?.array.items;
    try std.testing.expectEqualStrings("{\"hello\":\"world\"}\n第二行", content[0].object.get("text").?.string);
}
