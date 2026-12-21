//! v0.12.2：移动端异步消息对话框共享纯逻辑（iOS / Android 后端共用 + 宿主单测）。
//!
//! 姿态：**不桥接桌面同步 `dialog_fn`**（同步模态阻塞 UI 线程等主 runloop 会死锁，见
//! docs/ZILT.md §6.5）；改为 JS 生成 `requestId` → 原生主线程展示 `UIAlertController` /
//! `AlertDialog` → 结果经 `mobileDialog` 事件回传，JS 侧 Promise 按 id 配对。
//!
//! 本模块只含平台无关逻辑：
//!   - 动作分派（message / confirm / ask）与参数校验（非法 → error.InvalidDialogArgs）；
//!   - ask 输入规范化与校验（trim / required / maxLength，UTF-16 码元计数对齐原生控件）；
//!   - 结果 JSON 载荷（`mobileDialog` 事件）：
//!     `{requestId, ok, action, confirmed, cancelled, value, error}`（error 为字符串或 null）。

const std = @import("std");

pub const Action = enum {
    message,
    confirm,
    ask,

    pub fn name(self: Action) []const u8 {
        return @tagName(self);
    }
};

/// 参数上限（防止异常调用塞入超大文本；超出 → InvalidDialogArgs）。
pub const max_text_len = 1024;
pub const max_title_len = 256;
pub const max_label_len = 128;
pub const max_input_len = 1024;

const whitespace = " \t\r\n\x0b\x0c";

pub const Request = struct {
    action: Action,
    text: []const u8 = "",
    title: []const u8 = "",
    ok_text: []const u8 = "",
    cancel_text: []const u8 = "",
    default_value: []const u8 = "",
    placeholder: []const u8 = "",
    required: bool = false,
    max_length: u32 = 0,
    trim: bool = false,
    destructive: bool = false,
};

pub const AskOptions = struct {
    required: bool = false,
    max_length: u32 = 0,
    trim: bool = false,
};

/// JS `kind` → 动作枚举；未知返回 null（后端映射 error.InvalidDialogArgs）。
pub fn parseAction(kind: []const u8) ?Action {
    if (std.mem.eql(u8, kind, "message")) return .message;
    if (std.mem.eql(u8, kind, "confirm")) return .confirm;
    if (std.mem.eql(u8, kind, "ask")) return .ask;
    return null;
}

/// 参数校验。任何非法组合统一返回 error.InvalidDialogArgs（不挂起 Promise）。
pub fn validate(req: Request) !void {
    if (req.text.len == 0 and req.title.len == 0) return error.InvalidDialogArgs;
    if (req.text.len > max_text_len) return error.InvalidDialogArgs;
    if (req.title.len > max_title_len) return error.InvalidDialogArgs;
    if (req.ok_text.len > max_label_len) return error.InvalidDialogArgs;
    if (req.cancel_text.len > max_label_len) return error.InvalidDialogArgs;
    if (req.placeholder.len > max_label_len) return error.InvalidDialogArgs;
    if (utf16Len(req.default_value) > max_input_len) return error.InvalidDialogArgs;
    if (req.max_length > max_input_len) return error.InvalidDialogArgs;
    if (req.max_length > 0 and utf16Len(req.default_value) > req.max_length) return error.InvalidDialogArgs;
}

/// 按 UTF-16 码元计数（iOS NSString.length / Android LengthFilter 的度量单位），
/// 与原生输入控件的 maxLength 边界一致；非法 UTF-8 字节按 1 个码元兜底。
pub fn utf16Len(s: []const u8) usize {
    var i: usize = 0;
    var n: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch {
            i += 1;
            n += 1;
            continue;
        };
        if (i + len > s.len) {
            i += 1;
            n += 1;
            continue;
        }
        const cp = std.unicode.utf8Decode(s[i .. i + len]) catch {
            i += 1;
            n += 1;
            continue;
        };
        n += if (cp >= 0x10000) 2 else 1;
        i += len;
    }
    return n;
}

/// ask 输入可接受性（用于原生 UI 的实时按钮启用状态）。
pub fn isAskAcceptable(raw: []const u8, opts: AskOptions) bool {
    const v = if (opts.trim) std.mem.trim(u8, raw, whitespace) else raw;
    if (opts.required and std.mem.trim(u8, v, whitespace).len == 0) return false;
    if (opts.max_length > 0 and utf16Len(v) > opts.max_length) return false;
    return true;
}

/// ask 输入规范化：按 opts.trim 去首尾空白，再按 max_length / required 校验。
/// 成功返回 allocator 持有的切片；required 空 → error.InputRequired；
/// 超长 → error.InputTooLong（原生控件已拦截，此处为防御性兜底）。
pub fn normalizeAskValue(alloc: std.mem.Allocator, raw: []const u8, opts: AskOptions) ![]u8 {
    const v = if (opts.trim) std.mem.trim(u8, raw, whitespace) else raw;
    if (opts.max_length > 0 and utf16Len(v) > opts.max_length) return error.InputTooLong;
    if (opts.required and std.mem.trim(u8, v, whitespace).len == 0) return error.InputRequired;
    return alloc.dupe(u8, v);
}

/// `mobileDialog` 事件载荷（与原生回调一致的结果 JSON 形状）。
pub fn resultPayload(
    alloc: std.mem.Allocator,
    request_id: []const u8,
    action: Action,
    ok: bool,
    confirmed: bool,
    cancelled: bool,
    value: []const u8,
    err_name: ?[]const u8,
) ![]u8 {
    const rid_json = try std.json.Stringify.valueAlloc(alloc, request_id, .{});
    defer alloc.free(rid_json);
    const value_json = try std.json.Stringify.valueAlloc(alloc, value, .{});
    defer alloc.free(value_json);
    const err_json = if (err_name) |name|
        try std.json.Stringify.valueAlloc(alloc, name, .{})
    else
        try alloc.dupe(u8, "null");
    defer alloc.free(err_json);
    return std.fmt.allocPrint(
        alloc,
        "{{\"requestId\":{s},\"ok\":{},\"action\":\"{s}\",\"confirmed\":{},\"cancelled\":{},\"value\":{s},\"error\":{s}}}",
        .{ rid_json, ok, action.name(), confirmed, cancelled, value_json, err_json },
    );
}

const testing = std.testing;

test "v0.12.2: action 分派与参数校验" {
    try testing.expectEqual(Action.message, parseAction("message").?);
    try testing.expectEqual(Action.confirm, parseAction("confirm").?);
    try testing.expectEqual(Action.ask, parseAction("ask").?);
    try testing.expect(parseAction("") == null);
    try testing.expect(parseAction("bogus") == null);
    try testing.expect(parseAction("MESSAGE") == null);

    // 合法请求
    try validate(.{ .action = .message, .text = "hello" });
    try validate(.{ .action = .confirm, .text = "sure?", .title = "Confirm", .ok_text = "Yes", .cancel_text = "No" });
    try validate(.{ .action = .ask, .title = "Name", .default_value = "abc", .max_length = 3, .required = true, .trim = true });

    // 非法参数：空文本+空标题 / 超长字段 / max_length 越界 / 默认值超长
    try testing.expectError(error.InvalidDialogArgs, validate(.{ .action = .message }));
    try testing.expectError(error.InvalidDialogArgs, validate(.{ .action = .message, .title = "" }));
    var big: [max_text_len + 1]u8 = @splat('x');
    try testing.expectError(error.InvalidDialogArgs, validate(.{ .action = .message, .text = &big }));
    try testing.expectError(error.InvalidDialogArgs, validate(.{ .action = .confirm, .text = "x", .ok_text = &big }));
    try testing.expectError(error.InvalidDialogArgs, validate(.{ .action = .confirm, .text = "x", .cancel_text = &big }));
    try testing.expectError(error.InvalidDialogArgs, validate(.{ .action = .ask, .text = "x", .max_length = max_input_len + 1 }));
    try testing.expectError(error.InvalidDialogArgs, validate(.{ .action = .ask, .text = "x", .default_value = "abcd", .max_length = 3 }));

    // 标题单独存在允许空正文
    try validate(.{ .action = .message, .title = "Title only" });
}

test "v0.12.2: utf16Len 与 ask 输入校验（trim / required / maxLength）" {
    try testing.expectEqual(@as(usize, 5), utf16Len("hello"));
    try testing.expectEqual(@as(usize, 2), utf16Len("中文"));
    // U+1F600 → 代理对（2 个 UTF-16 码元）
    try testing.expectEqual(@as(usize, 2), utf16Len("\u{1F600}"));

    const a = testing.allocator;
    const opts = AskOptions{ .required = true, .trim = true, .max_length = 5 };

    const v1 = try normalizeAskValue(a, "  hi \t", opts);
    defer a.free(v1);
    try testing.expectEqualStrings("hi", v1);

    const opts_keep = AskOptions{ .required = false, .trim = false, .max_length = 0 };
    const v2 = try normalizeAskValue(a, "  hi ", opts_keep);
    defer a.free(v2);
    try testing.expectEqualStrings("  hi ", v2);

    try testing.expectError(error.InputRequired, normalizeAskValue(a, "   ", opts));
    try testing.expectError(error.InputRequired, normalizeAskValue(a, "", opts));
    try testing.expectError(error.InputTooLong, normalizeAskValue(a, "  123456  ", opts));

    try testing.expect(isAskAcceptable("abc", opts));
    try testing.expect(!isAskAcceptable(" \t ", opts));
    try testing.expect(!isAskAcceptable("123456", opts));
    try testing.expect(isAskAcceptable("12345", opts));
    try testing.expect(isAskAcceptable("", opts_keep));
}

test "v0.12.2: 结果 JSON 形状（成功 / 取消 / 错误 / 转义）" {
    const a = testing.allocator;

    const msg = try resultPayload(a, "dlg-1", .message, true, true, false, "", null);
    defer a.free(msg);
    try testing.expectEqualStrings(
        "{\"requestId\":\"dlg-1\",\"ok\":true,\"action\":\"message\",\"confirmed\":true,\"cancelled\":false,\"value\":\"\",\"error\":null}",
        msg,
    );

    const ask = try resultPayload(a, "dlg-2", .ask, true, true, false, "Zilt \"Ask\"\n", null);
    defer a.free(ask);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, ask, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqualStrings("dlg-2", obj.get("requestId").?.string);
    try testing.expect(obj.get("ok").?.bool);
    try testing.expectEqualStrings("ask", obj.get("action").?.string);
    try testing.expect(obj.get("confirmed").?.bool);
    try testing.expect(!obj.get("cancelled").?.bool);
    try testing.expectEqualStrings("Zilt \"Ask\"\n", obj.get("value").?.string);
    try testing.expect(obj.get("error").? == .null);

    const cancelled = try resultPayload(a, "dlg-3", .confirm, true, false, true, "", null);
    defer a.free(cancelled);
    const pc = try std.json.parseFromSlice(std.json.Value, a, cancelled, .{});
    defer pc.deinit();
    try testing.expect(!pc.value.object.get("confirmed").?.bool);
    try testing.expect(pc.value.object.get("cancelled").?.bool);

    const failed = try resultPayload(a, "dlg-4", .ask, false, false, false, "", "InputRequired");
    defer a.free(failed);
    const pf = try std.json.parseFromSlice(std.json.Value, a, failed, .{});
    defer pf.deinit();
    const fo = pf.value.object;
    try testing.expect(!fo.get("ok").?.bool);
    try testing.expect(!fo.get("confirmed").?.bool);
    try testing.expect(!fo.get("cancelled").?.bool);
    try testing.expectEqualStrings("", fo.get("value").?.string);
    try testing.expectEqualStrings("InputRequired", fo.get("error").?.string);
}
