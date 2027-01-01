//! `s3` 官方插件桌面入口（Zig + `plugin-kit`；网络经 `zilt/http`，凭据从环境变量读取）。
const std = @import("std");
const kit = @import("plugin_kit");
const core = @import("core.zig");

const Server = kit.server.Server;
const HostChannel = kit.server.HostChannel;
const Tool = kit.server.Tool;

const Ctx = struct {
    io: std.Io,
    env: *std.process.Environ.Map,
};

fn setErr(host: *HostChannel, name: []const u8) void {
    host.error_message = name;
}

fn parseArgs(alloc: std.mem.Allocator, args_json: []const u8) !std.json.ObjectMap {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, args_json, .{}) catch return error.InvalidArgs;
    if (parsed.value != .object) return error.InvalidArgs;
    return parsed.value.object;
}

fn strArg(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    if (v != .string) return null;
    return v.string;
}

fn envCred(ctx: *Ctx, name: []const u8) ?[]const u8 {
    const v = ctx.env.get(name) orelse return null;
    if (v.len == 0) return null;
    return v;
}

fn regionOf(ctx: *Ctx, o: std.json.ObjectMap, host: *HostChannel) ?[]const u8 {
    if (strArg(o, "region")) |r| {
        if (r.len > 0) return r;
    }
    if (envCred(ctx, "ZILT_S3_REGION")) |r| return r;
    setErr(host, "MissingRegion");
    return null;
}

fn amzDateOf(ctx: *Ctx, a: std.mem.Allocator, o: std.json.ObjectMap, host: *HostChannel) ?[]const u8 {
    if (strArg(o, "amzDate")) |d| {
        if (d.len != 16) {
            setErr(host, "InvalidArgs");
            return null;
        }
        return d;
    }
    const secs = std.Io.Timestamp.now(ctx.io, .real).toSeconds();
    return core.formatAmzDate(a, secs) catch {
        setErr(host, "OutOfMemory");
        return null;
    };
}

const Creds = struct {
    access_key: []const u8,
    secret_key: []const u8,
    session_token: ?[]const u8,
};

fn envCreds(ctx: *Ctx, host: *HostChannel) ?Creds {
    const ak = envCred(ctx, "ZILT_S3_ACCESS_KEY") orelse {
        setErr(host, "MissingCredentials");
        return null;
    };
    const sk = envCred(ctx, "ZILT_S3_SECRET_KEY") orelse {
        setErr(host, "MissingCredentials");
        return null;
    };
    return .{ .access_key = ak, .secret_key = sk, .session_token = envCred(ctx, "ZILT_S3_SESSION_TOKEN") };
}

const HttpResp = struct { status: i64, body: []u8 };

fn doHttp(
    a: std.mem.Allocator,
    host: *HostChannel,
    method: []const u8,
    url: []const u8,
    headers: []const core.Header,
    auth: []const u8,
    body: []const u8,
) !HttpResp {
    var list: std.ArrayListUnmanaged(kit.proxy.Header) = .empty;
    for (headers) |h| try list.append(a, .{ .name = h.name, .value = h.value });
    try list.append(a, .{ .name = "Authorization", .value = auth });
    var reply = host.http(.{
        .method = method,
        .url = url,
        .headers = list.items,
        .body = body,
        .timeout_ms = 20000,
    }) catch {
        setErr(host, "HttpFailed");
        return error.HttpFailed;
    };
    defer reply.deinit(host.alloc);
    const result_json = switch (reply) {
        .ok => |rj| rj,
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
    var parsed = std.json.parseFromSlice(std.json.Value, a, result_json, .{}) catch {
        setErr(host, "HttpFailed");
        return error.HttpFailed;
    };
    if (parsed.value != .object) {
        setErr(host, "HttpFailed");
        return error.HttpFailed;
    }
    const sv = parsed.value.object.get("status") orelse {
        setErr(host, "HttpFailed");
        return error.HttpFailed;
    };
    if (sv != .integer or sv.integer < 100 or sv.integer > 599) {
        setErr(host, "HttpFailed");
        return error.HttpFailed;
    }
    var body_bytes: []u8 = &.{};
    if (parsed.value.object.get("body_b64")) |bv| {
        if (bv != .string) {
            setErr(host, "HttpFailed");
            return error.HttpFailed;
        }
        const n = std.base64.standard.Decoder.calcSizeForSlice(bv.string) catch {
            setErr(host, "HttpFailed");
            return error.HttpFailed;
        };
        if (n > 16 * 1024 * 1024) {
            setErr(host, "TooLarge");
            return error.TooLarge;
        }
        body_bytes = a.alloc(u8, n) catch {
            setErr(host, "OutOfMemory");
            return error.OutOfMemory;
        };
        std.base64.standard.Decoder.decode(body_bytes, bv.string) catch {
            setErr(host, "HttpFailed");
            return error.HttpFailed;
        };
    }
    return .{ .status = sv.integer, .body = body_bytes };
}

fn toolStatus(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    _ = args_json;
    return host.alloc.dupe(u8, "{\"version\":1,\"service\":\"s3\",\"sigv4\":\"AWS4-HMAC-SHA256\",\"capabilities\":[\"signRequest\",\"listObjects\",\"putObject\",\"getObject\"]}");
}

fn toolSignRequest(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const url = strArg(o, "url") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const region = strArg(o, "region") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const access_key = strArg(o, "accessKey") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const secret_key = strArg(o, "secretKey") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const method = strArg(o, "method") orelse "GET";
    const service = strArg(o, "service") orelse "s3";
    const amz_date = amzDateOf(ctx, a, o, host) orelse return error.InvalidArgs;
    const payload_hash = strArg(o, "payloadHash") orelse core.empty_sha256;

    var extra: std.ArrayListUnmanaged(core.Header) = .empty;
    if (o.get("headers")) |hv| {
        if (hv != .object) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        var hit = hv.object.iterator();
        while (hit.next()) |kv| {
            if (kv.value_ptr.* != .string or kv.key_ptr.*.len == 0 or kv.key_ptr.*.len > 128) {
                setErr(host, "InvalidArgs");
                return error.InvalidArgs;
            }
            const val = kv.value_ptr.string;
            for (val) |c| if (c == '\r' or c == '\n' or c == 0) {
                setErr(host, "InvalidArgs");
                return error.InvalidArgs;
            };
            try extra.append(a, .{ .name = kv.key_ptr.*, .value = val });
        }
    }

    const res = core.sign(a, .{
        .method = method,
        .url = url,
        .region = region,
        .service = service,
        .access_key = access_key,
        .secret_key = secret_key,
        .session_token = strArg(o, "sessionToken"),
        .amz_date = amz_date,
        .payload_hash = payload_hash,
        .extra_headers = extra.items,
    }) catch |e| {
        setErr(host, switch (e) {
            error.InvalidUrl => "InvalidUrl",
            error.InvalidArgs => "InvalidArgs",
            else => "OutOfMemory",
        });
        return e;
    };

    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    const aq = try std.json.Stringify.valueAlloc(host.alloc, res.authorization, .{});
    defer host.alloc.free(aq);
    const sq = try std.json.Stringify.valueAlloc(host.alloc, res.signature, .{});
    defer host.alloc.free(sq);
    const shq = try std.json.Stringify.valueAlloc(host.alloc, res.signed_headers, .{});
    defer host.alloc.free(shq);
    const crq = try std.json.Stringify.valueAlloc(host.alloc, res.canonical_request, .{});
    defer host.alloc.free(crq);
    const stq = try std.json.Stringify.valueAlloc(host.alloc, res.string_to_sign, .{});
    defer host.alloc.free(stq);
    try buf.print(host.alloc, "{{\"authorization\":{s},\"signature\":{s},\"signedHeaders\":{s},\"canonicalRequest\":{s},\"stringToSign\":{s},\"headers\":{{", .{ aq, sq, shq, crq, stq });
    for (res.headers, 0..) |h, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const nq = try std.json.Stringify.valueAlloc(host.alloc, h.name, .{});
        defer host.alloc.free(nq);
        const vq = try std.json.Stringify.valueAlloc(host.alloc, h.value, .{});
        defer host.alloc.free(vq);
        try buf.print(host.alloc, "{s}:{s}", .{ nq, vq });
    }
    try buf.appendSlice(host.alloc, "}}");
    return buf.toOwnedSlice(host.alloc);
}

fn toolListObjects(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const url = strArg(o, "url") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const region = regionOf(ctx, o, host) orelse return error.MissingRegion;
    const creds = envCreds(ctx, host) orelse return error.MissingCredentials;
    const amz_date = amzDateOf(ctx, a, o, host) orelse return error.InvalidArgs;
    if (std.mem.indexOf(u8, amz_date, "T") == null or amz_date.len != 16) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }

    var query: std.ArrayListUnmanaged(u8) = .empty;
    try query.appendSlice(a, "list-type=2");
    if (o.get("prefix")) |pv| {
        if (pv != .string or pv.string.len > 1024) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        for (pv.string) |c| if (c < 0x20 or c == 0x7f) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        };
        const enc = try core.uriEncode(a, pv.string, true);
        try query.print(a, "&prefix={s}", .{enc});
    }
    var max_keys: i64 = 1000;
    if (o.get("maxKeys")) |mv| {
        if (mv != .integer or mv.integer < 1 or mv.integer > 1000) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        max_keys = mv.integer;
    }
    try query.print(a, "&max-keys={d}", .{max_keys});
    if (o.get("continuationToken")) |tv| {
        if (tv != .string or tv.string.len > 1024) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        for (tv.string) |c| if (c < 0x20 or c == 0x7f) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        };
        const enc = try core.uriEncode(a, tv.string, true);
        try query.print(a, "&continuation-token={s}", .{enc});
    }
    var base = url;
    while (base.len > 0 and base[base.len - 1] == '/') base = base[0 .. base.len - 1];
    const target = try std.fmt.allocPrint(a, "{s}/?{s}", .{ base, query.items });

    const signed = core.sign(a, .{
        .method = "GET",
        .url = target,
        .region = region,
        .access_key = creds.access_key,
        .secret_key = creds.secret_key,
        .session_token = creds.session_token,
        .amz_date = amz_date,
    }) catch |e| {
        setErr(host, switch (e) {
            error.InvalidUrl => "InvalidUrl",
            error.InvalidArgs => "InvalidArgs",
            else => "OutOfMemory",
        });
        return e;
    };
    const resp = try doHttp(a, host, "GET", target, signed.headers, signed.authorization, "");
    if (resp.status < 200 or resp.status >= 300) {
        return std.fmt.allocPrint(host.alloc, "{{\"status\":{d},\"ok\":false,\"keys\":[],\"truncated\":false,\"nextToken\":null,\"bytes\":{d}}}", .{ resp.status, resp.body.len });
    }
    const keys = try core.extractXmlTags(a, resp.body, "Key");
    const trunc_v = core.firstXmlTag(resp.body, "IsTruncated");
    const truncated = trunc_v != null and std.mem.eql(u8, trunc_v.?, "true");
    const next_v = core.firstXmlTag(resp.body, "NextContinuationToken");

    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.print(host.alloc, "{{\"status\":{d},\"ok\":true,\"keys\":[", .{resp.status});
    for (keys, 0..) |k, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const kq = try std.json.Stringify.valueAlloc(host.alloc, k, .{});
        defer host.alloc.free(kq);
        try buf.appendSlice(host.alloc, kq);
    }
    try buf.print(host.alloc, "],\"truncated\":{s},\"nextToken\":", .{if (truncated) "true" else "false"});
    if (next_v) |nt| {
        const nq = try std.json.Stringify.valueAlloc(host.alloc, nt, .{});
        defer host.alloc.free(nq);
        try buf.appendSlice(host.alloc, nq);
    } else {
        try buf.appendSlice(host.alloc, "null");
    }
    try buf.print(host.alloc, ",\"bytes\":{d}}}", .{resp.body.len});
    return buf.toOwnedSlice(host.alloc);
}

fn toolPutObject(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const url = strArg(o, "url") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const region = regionOf(ctx, o, host) orelse return error.MissingRegion;
    const creds = envCreds(ctx, host) orelse return error.MissingCredentials;
    const amz_date = amzDateOf(ctx, a, o, host) orelse return error.InvalidArgs;
    const has_body = o.get("body") != null;
    const has_b64 = o.get("dataB64") != null;
    if (has_body == has_b64) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    var payload: []const u8 = undefined;
    if (o.get("body")) |bv| {
        if (bv != .string) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        payload = bv.string;
    } else {
        const bv = o.get("dataB64").?;
        if (bv != .string) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        const n = std.base64.standard.Decoder.calcSizeForSlice(bv.string) catch {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        };
        const buf = try a.alloc(u8, n);
        std.base64.standard.Decoder.decode(buf, bv.string) catch {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        };
        payload = buf;
    }
    if (payload.len > 4 * 1024 * 1024) {
        setErr(host, "TooLarge");
        return error.TooLarge;
    }
    const payload_hash = try core.sha256HexOf(a, payload);
    var extra: [1]core.Header = undefined;
    var extra_len: usize = 0;
    if (strArg(o, "contentType")) |ct| {
        if (ct.len == 0 or ct.len > 128) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        for (ct) |c| if (c == '\r' or c == '\n') {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        };
        extra[0] = .{ .name = "content-type", .value = ct };
        extra_len = 1;
    }
    const signed = core.sign(a, .{
        .method = "PUT",
        .url = url,
        .region = region,
        .access_key = creds.access_key,
        .secret_key = creds.secret_key,
        .session_token = creds.session_token,
        .amz_date = amz_date,
        .payload_hash = payload_hash,
        .extra_headers = extra[0..extra_len],
    }) catch |e| {
        setErr(host, switch (e) {
            error.InvalidUrl => "InvalidUrl",
            error.InvalidArgs => "InvalidArgs",
            else => "OutOfMemory",
        });
        return e;
    };
    const resp = try doHttp(a, host, "PUT", url, signed.headers, signed.authorization, payload);
    const ok = resp.status >= 200 and resp.status < 300;
    return std.fmt.allocPrint(host.alloc, "{{\"status\":{d},\"ok\":{s},\"bytes\":{d}}}", .{ resp.status, if (ok) "true" else "false", payload.len });
}

fn toolGetObject(raw_ctx: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(raw_ctx.?));
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const url = strArg(o, "url") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const region = regionOf(ctx, o, host) orelse return error.MissingRegion;
    const creds = envCreds(ctx, host) orelse return error.MissingCredentials;
    const amz_date = amzDateOf(ctx, a, o, host) orelse return error.InvalidArgs;
    const signed = core.sign(a, .{
        .method = "GET",
        .url = url,
        .region = region,
        .access_key = creds.access_key,
        .secret_key = creds.secret_key,
        .session_token = creds.session_token,
        .amz_date = amz_date,
    }) catch |e| {
        setErr(host, switch (e) {
            error.InvalidUrl => "InvalidUrl",
            error.InvalidArgs => "InvalidArgs",
            else => "OutOfMemory",
        });
        return e;
    };
    const resp = try doHttp(a, host, "GET", url, signed.headers, signed.authorization, "");
    if (resp.status < 200 or resp.status >= 300) {
        return std.fmt.allocPrint(host.alloc, "{{\"status\":{d},\"ok\":false,\"bytes\":0,\"dataB64\":null}}", .{resp.status});
    }
    const n = std.base64.standard.Encoder.calcSize(resp.body.len);
    const b64buf = try a.alloc(u8, n);
    _ = std.base64.standard.Encoder.encode(b64buf, resp.body);
    const bq = try std.json.Stringify.valueAlloc(host.alloc, b64buf, .{});
    defer host.alloc.free(bq);
    return std.fmt.allocPrint(host.alloc, "{{\"status\":{d},\"ok\":true,\"bytes\":{d},\"dataB64\":{s}}}", .{ resp.status, resp.body.len, bq });
}

pub fn main(init: std.process.Init) !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx = Ctx{ .io = threaded.io(), .env = init.environ_map };
    const obj_schema = "{\"type\":\"object\"}";
    const tools = [_]Tool{
        .{ .name = "signRequest", .description = "计算 AWS Signature V4（纯计算，不发起网络请求）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"method\":{\"type\":\"string\"},\"url\":{\"type\":\"string\"},\"region\":{\"type\":\"string\"},\"service\":{\"type\":\"string\"},\"accessKey\":{\"type\":\"string\"},\"secretKey\":{\"type\":\"string\"},\"sessionToken\":{\"type\":\"string\"},\"amzDate\":{\"type\":\"string\"},\"payloadHash\":{\"type\":\"string\"},\"headers\":{\"type\":\"object\"}},\"required\":[\"url\",\"region\",\"accessKey\",\"secretKey\"]}", .handler = toolSignRequest },
        .{ .name = "listObjects", .description = "经 zilt/http 调用 S3 ListObjectsV2（凭据读 ZILT_S3_* 环境变量）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"url\":{\"type\":\"string\"},\"region\":{\"type\":\"string\"},\"prefix\":{\"type\":\"string\"},\"maxKeys\":{\"type\":\"integer\"},\"continuationToken\":{\"type\":\"string\"},\"amzDate\":{\"type\":\"string\"}},\"required\":[\"url\"]}", .handler = toolListObjects },
        .{ .name = "putObject", .description = "经 zilt/http 上传 S3 对象（SigV4 签名）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"url\":{\"type\":\"string\"},\"region\":{\"type\":\"string\"},\"body\":{\"type\":\"string\"},\"dataB64\":{\"type\":\"string\"},\"contentType\":{\"type\":\"string\"},\"amzDate\":{\"type\":\"string\"}},\"required\":[\"url\"]}", .handler = toolPutObject },
        .{ .name = "getObject", .description = "经 zilt/http 下载 S3 对象（返回 base64）", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"url\":{\"type\":\"string\"},\"region\":{\"type\":\"string\"},\"amzDate\":{\"type\":\"string\"}},\"required\":[\"url\"]}", .handler = toolGetObject },
        .{ .name = "status", .description = "返回 S3 插件能力与签名算法", .input_schema_json = obj_schema, .handler = toolStatus },
    };
    var server = Server.init(.{ .name = "s3", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
