//! `notes` 官方插件桌面入口（Zig + `plugin-kit`；全部文件经 `zilt/fs`，零裸文件/网络访问）。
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

fn strArg(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    if (v != .string) return null;
    return v.string;
}

fn fsReadAll(host: *HostChannel, path: []const u8, not_found_name: []const u8) ![]u8 {
    var reply = host.fsRead("appData", path) catch {
        setErr(host, "FsFailed");
        return error.FsFailed;
    };
    defer reply.deinit(host.alloc);
    switch (reply) {
        .ok => |body| return kit.proxy.decodeReadData(host.alloc, body) catch {
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
        .err => |msg| {
            if (std.mem.indexOf(u8, msg, "NotFound") != null) {
                setErr(host, not_found_name);
                return error.NotFound;
            }
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
    }
}

fn fsWriteAll(host: *HostChannel, path: []const u8, data: []const u8) !void {
    var reply = host.fsWrite("appData", path, data) catch {
        setErr(host, "FsFailed");
        return error.FsFailed;
    };
    defer reply.deinit(host.alloc);
    switch (reply) {
        .ok => {},
        .err => {
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
    }
}

const NoteFile = struct { name: []const u8, bytes: u64 };

fn loadNoteList(alloc: std.mem.Allocator, host: *HostChannel) ![]NoteFile {
    const params = try kit.proxy.fsSimpleParams(host.alloc, .list, "appData", "notes");
    defer host.alloc.free(params);
    var reply = host.request("zilt/fs", params) catch {
        setErr(host, "FsFailed");
        return error.FsFailed;
    };
    defer reply.deinit(host.alloc);
    switch (reply) {
        .ok => |body| {
            var parsed = std.json.parseFromSlice(std.json.Value, host.alloc, body, .{}) catch {
                setErr(host, "FsFailed");
                return error.FsFailed;
            };
            defer parsed.deinit();
            if (parsed.value != .object) {
                setErr(host, "FsFailed");
                return error.FsFailed;
            }
            const ev = parsed.value.object.get("entries") orelse {
                setErr(host, "FsFailed");
                return error.FsFailed;
            };
            if (ev != .array) {
                setErr(host, "FsFailed");
                return error.FsFailed;
            }
            var list: std.ArrayListUnmanaged(NoteFile) = .empty;
            for (ev.array.items) |item| {
                if (item != .object) continue;
                const nv = item.object.get("name") orelse continue;
                if (nv != .string) continue;
                const kv = item.object.get("kind");
                if (kv == null or kv.? != .string or !std.mem.eql(u8, kv.?.string, "file")) continue;
                if (!std.mem.endsWith(u8, nv.string, ".md") or nv.string.len <= 3) continue;
                var size: u64 = 0;
                if (item.object.get("size")) |sv| {
                    if (sv == .integer and sv.integer >= 0) size = @intCast(sv.integer);
                }
                const name = try alloc.dupe(u8, nv.string[0 .. nv.string.len - 3]);
                try list.append(alloc, .{ .name = name, .bytes = size });
            }
            const items = try list.toOwnedSlice(alloc);
            std.mem.sort(NoteFile, items, {}, struct {
                fn lt(_: void, a: NoteFile, b: NoteFile) bool {
                    return std.mem.order(u8, a.name, b.name) == .lt;
                }
            }.lt);
            return items;
        },
        .err => |msg| {
            if (std.mem.indexOf(u8, msg, "NotFound") != null) return alloc.alloc(NoteFile, 0) catch error.OutOfMemory;
            setErr(host, "FsFailed");
            return error.FsFailed;
        },
    }
}

fn toolWrite(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const name = strArg(o, "name") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const content = strArg(o, "content") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (content.len > core.max_content_bytes) {
        setErr(host, "TooLarge");
        return error.TooLarge;
    }
    var overwrite = true;
    if (o.get("overwrite")) |v| {
        if (v != .bool) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        overwrite = v.bool;
    }
    const rel = core.normalizePath(a, name) catch {
        setErr(host, "InvalidName");
        return error.InvalidName;
    };
    if (!overwrite) {
        var probe = host.fsRead("appData", rel) catch {
            setErr(host, "FsFailed");
            return error.FsFailed;
        };
        defer probe.deinit(host.alloc);
        switch (probe) {
            .ok => {
                setErr(host, "AlreadyExists");
                return error.AlreadyExists;
            },
            .err => |m| {
                if (std.mem.indexOf(u8, m, "NotFound") == null) {
                    setErr(host, "FsFailed");
                    return error.FsFailed;
                }
            },
        }
    }
    try fsWriteAll(host, rel, content);
    const pq = try std.json.Stringify.valueAlloc(host.alloc, rel, .{});
    defer host.alloc.free(pq);
    return std.fmt.allocPrint(host.alloc, "{{\"ok\":true,\"path\":{s},\"bytes\":{d}}}", .{ pq, content.len });
}

fn toolRead(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const name = strArg(o, "name") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const rel = core.normalizePath(a, name) catch {
        setErr(host, "InvalidName");
        return error.InvalidName;
    };
    const data = fsReadAll(host, rel, "NoteNotFound") catch |e| {
        if (e == error.NotFound) {
            setErr(host, "NoteNotFound");
            return error.NoteNotFound;
        }
        return e;
    };
    defer host.alloc.free(data);
    const pq = try std.json.Stringify.valueAlloc(host.alloc, rel, .{});
    defer host.alloc.free(pq);
    const cq = try std.json.Stringify.valueAlloc(host.alloc, data, .{});
    defer host.alloc.free(cq);
    return std.fmt.allocPrint(host.alloc, "{{\"path\":{s},\"content\":{s},\"bytes\":{d}}}", .{ pq, cq, data.len });
}

fn toolList(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    _ = args_json;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const notes = try loadNoteList(arena.allocator(), host);
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.appendSlice(host.alloc, "{\"notes\":[");
    for (notes, 0..) |n, i| {
        if (i != 0) try buf.append(host.alloc, ',');
        const nq = try std.json.Stringify.valueAlloc(host.alloc, n.name, .{});
        defer host.alloc.free(nq);
        try buf.print(host.alloc, "{{\"name\":{s},\"bytes\":{d}}}", .{ nq, n.bytes });
    }
    try buf.print(host.alloc, "],\"count\":{d}}}", .{notes.len});
    return buf.toOwnedSlice(host.alloc);
}

fn toolSearch(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const query = strArg(o, "query") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (query.len == 0 or query.len > 128) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    var limit: usize = 20;
    if (o.get("limit")) |lv| {
        if (lv != .integer or lv.integer < 1 or lv.integer > 100) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        limit = @intCast(lv.integer);
    }
    const notes = try loadNoteList(a, host);
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(host.alloc);
    try buf.appendSlice(host.alloc, "{\"matches\":[");
    var count: usize = 0;
    for (notes, 0..) |n, ni| {
        if (notes.len > 100 or ni >= 100) break;
        const rel = try std.fmt.allocPrint(a, "notes/{s}.md", .{n.name});
        var reply = host.fsRead("appData", rel) catch {
            setErr(host, "FsFailed");
            return error.FsFailed;
        };
        defer reply.deinit(host.alloc);
        const content = switch (reply) {
            .ok => |body| kit.proxy.decodeReadData(a, body) catch {
                setErr(host, "FsFailed");
                return error.FsFailed;
            },
            .err => continue,
        };
        const matches = core.searchContent(a, content, query, limit - count) catch continue;
        for (matches) |m| {
            if (count != 0) try buf.append(host.alloc, ',');
            const nq = try std.json.Stringify.valueAlloc(host.alloc, n.name, .{});
            defer host.alloc.free(nq);
            const tq = try std.json.Stringify.valueAlloc(host.alloc, m.text, .{});
            defer host.alloc.free(tq);
            try buf.print(host.alloc, "{{\"name\":{s},\"line\":{d},\"text\":{s}}}", .{ nq, m.line, tq });
            count += 1;
        }
        if (count >= limit) break;
    }
    try buf.print(host.alloc, "],\"count\":{d}}}", .{count});
    return buf.toOwnedSlice(host.alloc);
}

fn toolStatus(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    _ = args_json;
    return host.alloc.dupe(u8, "{\"version\":1,\"root\":\"notes/\",\"extension\":\".md\",\"maxContentBytes\":262144}");
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "write", .description = "写入 appData/notes/<name>.md 笔记", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"content\":{\"type\":\"string\"},\"overwrite\":{\"type\":\"boolean\"}},\"required\":[\"name\",\"content\"]}", .handler = toolWrite },
        .{ .name = "read", .description = "读取指定笔记", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"}},\"required\":[\"name\"]}", .handler = toolRead },
        .{ .name = "list", .description = "列出全部笔记（按名排序）", .input_schema_json = "{\"type\":\"object\"}", .handler = toolList },
        .{ .name = "search", .description = "按行大小写不敏感搜索笔记内容", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"query\":{\"type\":\"string\"},\"limit\":{\"type\":\"integer\"}},\"required\":[\"query\"]}", .handler = toolSearch },
        .{ .name = "status", .description = "返回笔记目录与大小上限", .input_schema_json = "{\"type\":\"object\"}", .handler = toolStatus },
    };
    var server = Server.init(.{ .name = "notes", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
