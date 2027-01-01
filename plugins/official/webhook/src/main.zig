//! `webhook` 官方插件桌面入口（Zig + `plugin-kit`；网络经 `zilt/http`，零裸网络访问）。
const std = @import("std");
const kit = @import("plugin_kit");
const core = @import("core.zig");

const Server = kit.server.Server;
const HostChannel = kit.server.HostChannel;
const Tool = kit.server.Tool;

fn setErr(host: *HostChannel, name: []const u8) void {
    host.error_message = name;
}

fn parseArgs(alloc: std.mem.Allocator, args_json: []const u8) !std.json.ObjectMap {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, args_json, .{}) catch return error.InvalidArgs;
    if (parsed.value != .object) return error.InvalidArgs;
    return parsed.value.object;
}

fn toolPostJson(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var parsed = std.json.parseFromSlice(std.json.Value, a, args_json, .{}) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    defer parsed.deinit();
    if (parsed.value != .object) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const o = parsed.value.object;
    const url_v = o.get("url") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const payload_v = o.get("payload") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (url_v != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    core.validateUrl(url_v.string) catch {
        setErr(host, "InvalidUrl");
        return error.InvalidUrl;
    };

    var timeout_ms: ?u32 = 15000;
    if (o.get("timeoutMs")) |tv| {
        if (tv != .integer or tv.integer < 100 or tv.integer > 60000) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        timeout_ms = @intCast(tv.integer);
    }

    // 自定义头
    var hdrs: std.ArrayListUnmanaged(kit.proxy.Header) = .empty;
    if (o.get("headers")) |hv| {
        if (hv != .object) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        var it = hv.object.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.* != .string or hdrs.items.len >= 20) {
                setErr(host, "InvalidHeader");
                return error.InvalidHeader;
            }
            core.validateHeader(kv.key_ptr.*, kv.value_ptr.string) catch {
                setErr(host, "InvalidHeader");
                return error.InvalidHeader;
            };
            try hdrs.append(a, .{ .name = kv.key_ptr.*, .value = kv.value_ptr.string });
        }
    }
    // 默认头（用户头可覆盖 content-type，但已在 validateHeader 中禁止危险头）
    var has_ct = false;
    for (hdrs.items) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, "content-type")) has_ct = true;
    }
    if (!has_ct) try hdrs.append(a, .{ .name = "Content-Type", .value = "application/json" });
    try hdrs.append(a, .{ .name = "User-Agent", .value = "zilt-plugin-webhook/1.0" });

    const body = std.json.Stringify.valueAlloc(a, payload_v, .{}) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (body.len > core.max_payload) {
        setErr(host, "TooLarge");
        return error.TooLarge;
    }

    var reply = host.http(.{
        .method = "POST",
        .url = url_v.string,
        .headers = hdrs.items,
        .body = body,
        .timeout_ms = timeout_ms,
    }) catch {
        setErr(host, "HttpFailed");
        return error.HttpFailed;
    };
    defer reply.deinit(host.alloc);

    const result_json = switch (reply) {
        .ok => |body_json| body_json,
        .err => |msg| {
            if (std.mem.indexOf(u8, msg, "Blocked") != null or std.mem.indexOf(u8, msg, "ScopeDenied") != null) {
                setErr(host, "Blocked");
                return error.Blocked;
            }
            if (std.mem.indexOf(u8, msg, "Timeout") != null) {
                setErr(host, "Timeout");
                return error.Timeout;
            }
            setErr(host, "HttpFailed");
            return error.HttpFailed;
        },
    };

    var rp = std.json.parseFromSlice(std.json.Value, host.alloc, result_json, .{}) catch {
        setErr(host, "HttpFailed");
        return error.HttpFailed;
    };
    defer rp.deinit();
    if (rp.value != .object) {
        setErr(host, "HttpFailed");
        return error.HttpFailed;
    }
    const status_v = rp.value.object.get("status") orelse {
        setErr(host, "HttpFailed");
        return error.HttpFailed;
    };
    if (status_v != .integer or status_v.integer < 100 or status_v.integer > 599) {
        setErr(host, "HttpFailed");
        return error.HttpFailed;
    }
    const status = status_v.integer;
    var body_bytes: []const u8 = "";
    var decoded: ?[]u8 = null;
    defer if (decoded) |d| host.alloc.free(d);
    if (rp.value.object.get("body_b64")) |bv| {
        if (bv != .string) {
            setErr(host, "HttpFailed");
            return error.HttpFailed;
        }
        const n = std.base64.standard.Decoder.calcSizeForSlice(bv.string) catch {
            setErr(host, "HttpFailed");
            return error.HttpFailed;
        };
        if (n > 2 * 1024 * 1024) {
            setErr(host, "TooLarge");
            return error.TooLarge;
        }
        const buf = try host.alloc.alloc(u8, n);
        std.base64.standard.Decoder.decode(buf, bv.string) catch {
            host.alloc.free(buf);
            setErr(host, "HttpFailed");
            return error.HttpFailed;
        };
        decoded = buf;
        body_bytes = buf;
    }

    const ok = status >= 200 and status < 300;
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    if (std.unicode.utf8ValidateSlice(body_bytes)) {
        const bq = try std.json.Stringify.valueAlloc(host.alloc, body_bytes, .{});
        defer host.alloc.free(bq);
        try buf.print(host.alloc, "{{\"status\":{d},\"ok\":{s},\"body\":{s},\"bytes\":{d}}}", .{ status, if (ok) "true" else "false", bq, body_bytes.len });
    } else {
        const n = std.base64.standard.Encoder.calcSize(body_bytes.len);
        const b64buf = try a.alloc(u8, n);
        _ = std.base64.standard.Encoder.encode(b64buf, body_bytes);
        const bq = try std.json.Stringify.valueAlloc(host.alloc, b64buf, .{});
        defer host.alloc.free(bq);
        try buf.print(host.alloc, "{{\"status\":{d},\"ok\":{s},\"body\":null,\"bodyB64\":{s},\"bytes\":{d}}}", .{ status, if (ok) "true" else "false", bq, body_bytes.len });
    }
    return buf.toOwnedSlice(host.alloc);
}

fn toolStatus(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    _ = args_json;
    return host.alloc.dupe(u8, "{\"version\":1,\"transport\":\"zilt/http\",\"capabilities\":[\"https-only\",\"json-post\"],\"maxPayloadBytes\":524288}");
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "postJson", .description = "向 HTTPS URL POST JSON 载荷（经 zilt/http）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"url\":{\"type\":\"string\"},\"payload\":{},\"headers\":{\"type\":\"object\"},\"timeoutMs\":{\"type\":\"integer\"}},\"required\":[\"url\",\"payload\"]}", .handler = toolPostJson },
        .{ .name = "status", .description = "返回传输方式、能力与载荷上限", .input_schema_json = "{\"type\":\"object\"}", .handler = toolStatus },
    };
    var server = Server.init(.{ .name = "webhook", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
