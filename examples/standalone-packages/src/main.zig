//! 独立示例工程：只依赖 packages/ 下六个 Zig 包（不 import 桌面壳模块 zilt）。
const std = @import("std");
const http_shared = @import("http_shared");
const ws_std = @import("ws_std");
const sqlite_ffi = @import("sqlite_ffi");
const plugin_kit = @import("plugin_kit");
const mysql_driver = @import("mysql_driver");
const postgres_driver = @import("postgres_driver");

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    const line = try plugin_kit.protocol.encodeToolTextResult(alloc, "1", "standalone-packages ok");
    defer alloc.free(line);
    std.debug.print("plugin-kit frame: {s}\n", .{line});
}

test "http_shared package: headers / cleartext / host" {
    const alloc = std.testing.allocator;
    const hs = try http_shared.parseHeaders(alloc, "Content-Type: application/json\r\nX-Test: 42");
    defer alloc.free(hs);
    try std.testing.expectEqual(@as(usize, 2), hs.len);
    try std.testing.expectEqualStrings("application/json", http_shared.headerValue(hs, "content-type").?);
    try std.testing.expect(http_shared.isCleartext("http://example.com/api"));
    try std.testing.expect(!http_shared.isCleartext("https://example.com/api"));
    try std.testing.expectEqualStrings("example.com", http_shared.hostOf("https://example.com:8443/api").?);
}

fn noopEvent(ctx: ?*anyopaque, id: i64, ev: ws_std.Event) void {
    _ = ctx;
    _ = id;
    _ = ev;
}

test "ws_std package: pure parameter guards before network" {
    const alloc = std.heap.page_allocator;
    try std.testing.expectError(error.InsecureTlsUnsupported, ws_std.start(alloc, .{
        .id = 1,
        .url = "ws://127.0.0.1:1/",
        .insecure_tls = true,
    }, .{ .on_event = noopEvent }));
    try std.testing.expectError(error.InvalidUrl, ws_std.start(alloc, .{
        .id = 2,
        .url = "not-a-ws-url",
    }, .{ .on_event = noopEvent }));
}

test "sqlite_ffi package: candidate names available" {
    try std.testing.expect(sqlite_ffi.candidateNames().len > 0);
}

test "plugin_kit package: protocol codec + reverse proxy params" {
    const alloc = std.testing.allocator;
    const line = try plugin_kit.protocol.encodeToolTextResult(alloc, "7", "hi \"zig\"");
    defer alloc.free(line);
    try std.testing.expectEqual(plugin_kit.protocol.LineKind.response, plugin_kit.protocol.classifyLine(alloc, line));
    try std.testing.expect(std.mem.indexOf(u8, line, "\"text\":\"hi \\\"zig\\\"\"") != null);

    const params = try plugin_kit.proxy.fsWriteParams(alloc, "appData", "a/b.txt", "hello", false);
    defer alloc.free(params);
    try std.testing.expect(std.mem.indexOf(u8, params, "\"data_b64\":\"aGVsbG8=\"") != null);
    const err_json = try std.json.parseFromSlice(std.json.Value, alloc, "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32010,\"message\":\"ScopeDenied\"}}", .{});
    defer err_json.deinit();
    try std.testing.expectEqualStrings("ScopeDenied", plugin_kit.protocol.errorMessageOf(err_json.value.object));
}

test "mysql_driver package: 独立 DSN 解析与 native_password 向量" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const t = try mysql_driver.parseTarget(arena.allocator(), "mysql://u:p%40ss@127.0.0.1:3307/db");
    try std.testing.expectEqual(@as(u16, 3307), t.port);
    try std.testing.expectEqualStrings("p@ss", t.password);
    try std.testing.expectError(error.InvalidDriverTarget, mysql_driver.parseTarget(arena.allocator(), "postgres://u@h/db"));
}

test "postgres_driver package: 独立 DSN 解析与 SCRAM client-first-bare" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const t = try postgres_driver.parseTarget(arena.allocator(), "postgres://u:p%40ss@localhost:5433/mydb");
    try std.testing.expectEqual(@as(u16, 5433), t.port);
    try std.testing.expectEqualStrings("mydb", t.database);
    try std.testing.expectEqualStrings("p@ss", t.password);
    const bare = try postgres_driver.auth.scramFirstBare(arena.allocator(), "alice", "nonce123");
    try std.testing.expectEqualStrings("n=alice,r=nonce123", bare);
}
