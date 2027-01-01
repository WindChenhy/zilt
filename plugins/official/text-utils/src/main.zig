//! `text-utils` 官方插件桌面入口（纯 Zig 原生、零权限）。
const std = @import("std");
const kit = @import("plugin_kit");
const core = @import("core.zig");

const Server = kit.server.Server;
const HostChannel = kit.server.HostChannel;
const Tool = kit.server.Tool;

const max_text: usize = 1024 * 1024;

fn setErr(host: *HostChannel, name: []const u8) void {
    host.error_message = name;
}

fn parseArgs(alloc: std.mem.Allocator, args_json: []const u8) !std.json.ObjectMap {
    const parsed = std.json.parseFromSlice(std.json.Value, alloc, args_json, .{}) catch return error.InvalidArgs;
    if (parsed.value != .object) return error.InvalidArgs;
    return parsed.value.object;
}

fn textArg(o: std.json.ObjectMap, host: *HostChannel) ?[]const u8 {
    const v = o.get("text") orelse {
        setErr(host, "InvalidArgs");
        return null;
    };
    if (v != .string or v.string.len > max_text) {
        setErr(host, if (v == .string) "TooLarge" else "InvalidArgs");
        return null;
    }
    return v.string;
}

fn toolStats(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const o = parseArgs(arena.allocator(), args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const text = textArg(o, host) orelse return if (host.error_message != null and std.mem.eql(u8, host.error_message.?, "TooLarge")) error.TooLarge else error.InvalidArgs;
    const s = core.stats(text);
    return std.fmt.allocPrint(host.alloc, "{{\"bytes\":{d},\"chars\":{d},\"words\":{d},\"lines\":{d}}}", .{ s.bytes, s.chars, s.words, s.lines });
}

fn toolCase(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const text = textArg(o, host) orelse return if (host.error_message != null and std.mem.eql(u8, host.error_message.?, "TooLarge")) error.TooLarge else error.InvalidArgs;
    const mv = o.get("mode") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (mv != .string) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    var mode: core.CaseMode = undefined;
    if (std.mem.eql(u8, mv.string, "lower")) mode = .lower else if (std.mem.eql(u8, mv.string, "upper")) mode = .upper else if (std.mem.eql(u8, mv.string, "title")) mode = .title else if (std.mem.eql(u8, mv.string, "snake")) mode = .snake else if (std.mem.eql(u8, mv.string, "kebab")) mode = .kebab else if (std.mem.eql(u8, mv.string, "camel")) mode = .camel else if (std.mem.eql(u8, mv.string, "pascal")) mode = .pascal else {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    const out = try core.transformCase(a, text, mode);
    const q = try std.json.Stringify.valueAlloc(host.alloc, out, .{});
    defer host.alloc.free(q);
    return std.fmt.allocPrint(host.alloc, "{{\"mode\":\"{s}\",\"text\":{s}}}", .{ mv.string, q });
}

fn toolSlugify(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const text = textArg(o, host) orelse return if (host.error_message != null and std.mem.eql(u8, host.error_message.?, "TooLarge")) error.TooLarge else error.InvalidArgs;
    var sep: []const u8 = "-";
    if (o.get("separator")) |sv| {
        if (sv != .string or sv.string.len == 0 or sv.string.len > 8) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        sep = sv.string;
    }
    const out = try core.slugify(a, text, sep);
    const q = try std.json.Stringify.valueAlloc(host.alloc, out, .{});
    defer host.alloc.free(q);
    return std.fmt.allocPrint(host.alloc, "{{\"slug\":{s}}}", .{q});
}

fn toolTruncate(_: ?*anyopaque, args_json: []const u8, host: *HostChannel) anyerror![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const o = parseArgs(a, args_json) catch {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    const text = textArg(o, host) orelse return if (host.error_message != null and std.mem.eql(u8, host.error_message.?, "TooLarge")) error.TooLarge else error.InvalidArgs;
    const mv = o.get("max") orelse {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    };
    if (mv != .integer or mv.integer < 1 or mv.integer > 1000000) {
        setErr(host, "InvalidArgs");
        return error.InvalidArgs;
    }
    var suffix: []const u8 = "...";
    if (o.get("suffix")) |sv| {
        if (sv != .string or sv.string.len > 32) {
            setErr(host, "InvalidArgs");
            return error.InvalidArgs;
        }
        suffix = sv.string;
    }
    const res = try core.truncate(a, text, @intCast(mv.integer), suffix);
    const q = try std.json.Stringify.valueAlloc(host.alloc, res.text, .{});
    defer host.alloc.free(q);
    return std.fmt.allocPrint(host.alloc, "{{\"text\":{s},\"truncated\":{s}}}", .{ q, if (res.truncated) "true" else "false" });
}

pub fn main() !void {
    var threaded: std.Io.Threaded = .init(std.heap.page_allocator, .{});
    defer threaded.deinit();
    var ctx: u8 = 0;
    const tools = [_]Tool{
        .{ .name = "stats", .description = "统计字节数/字符数/单词数/行数", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}},\"required\":[\"text\"]}", .handler = toolStats },
        .{ .name = "case", .description = "转换大小写/命名风格", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"mode\":{\"type\":\"string\"}},\"required\":[\"text\",\"mode\"]}", .handler = toolCase },
        .{ .name = "slugify", .description = "生成 URL 友好 slug", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"separator\":{\"type\":\"string\"}},\"required\":[\"text\"]}", .handler = toolSlugify },
        .{ .name = "truncate", .description = "按 Unicode 码点安全截断并追加后缀", .input_schema_json = "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"max\":{\"type\":\"integer\"},\"suffix\":{\"type\":\"string\"}},\"required\":[\"text\",\"max\"]}", .handler = toolTruncate },
    };
    var server = Server.init(.{ .name = "text-utils", .version = "1.0.0", .tools = &tools, .ctx = &ctx });
    try server.serveStdio(std.heap.page_allocator);
}
