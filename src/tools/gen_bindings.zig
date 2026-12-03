//! 绑定生成工具：`zig build gen` → 写出 src/frontend/zilt-bindings.ts。
//! 从 app_config（命令 + 事件命名空间）经 comptime 反射生成强类型 TS 绑定。
//!
//! v0.2.8：文件 IO 从 Win32 换成 std.Io（跨平台；Linux 的 `zig build dev`/`gen`
//! 依赖本工具）。

const std = @import("std");
const Io = std.Io;
const zilt = @import("zilt");
const app = @import("app_config");
const plugin_tsgen = @import("plugin_tsgen.zig");

const OUTPUT_PATH = "frontend/zilt-bindings.ts";
/// 保留模板工程沿用的 gitignored 输出路径，内容与 tracked 绑定同步生成。
const TEMPLATE_OUTPUT_PATH = "frontend/bindings/zilt.ts";
/// v0.7.8：插件绑定输出目录（`frontend/bindings/plugins/`）
const PLUGIN_OUT_DIR = "frontend/bindings/plugins";
const PLUGIN_SRC_DIR = "plugins";

var g_threaded: Io.Threaded = undefined;
var g_threaded_ready = false;
fn toolIo() Io {
    if (!g_threaded_ready) {
        g_threaded = .init(std.heap.page_allocator, .{});
        g_threaded_ready = true;
    }
    return g_threaded.io();
}

pub fn main() !void {
    const ts = comptime zilt.bindings.generateTs(app.commands, app.events);

    // 确保输出目录存在，再写文件。
    if (std.mem.lastIndexOfScalar(u8, OUTPUT_PATH, '/')) |slash| {
        _ = try Io.Dir.cwd().createDirPathStatus(toolIo(), OUTPUT_PATH[0..slash], .default_dir);
    }
    try Io.Dir.cwd().writeFile(toolIo(), .{ .sub_path = OUTPUT_PATH, .data = ts });
    std.debug.print("generated {s} ({d} bytes)\n", .{ OUTPUT_PATH, ts.len });
    if (std.mem.lastIndexOfScalar(u8, TEMPLATE_OUTPUT_PATH, '/')) |slash| {
        _ = try Io.Dir.cwd().createDirPathStatus(toolIo(), TEMPLATE_OUTPUT_PATH[0..slash], .default_dir);
    }
    try Io.Dir.cwd().writeFile(toolIo(), .{ .sub_path = TEMPLATE_OUTPUT_PATH, .data = ts });
    std.debug.print("generated {s} ({d} bytes)\n", .{ TEMPLATE_OUTPUT_PATH, ts.len });

    // v0.7.8-b：插件命令/事件 schema → TS 绑定（plugins/* → frontend/bindings/plugins/*）
    const alloc = std.heap.page_allocator;
    const out = plugin_tsgen.generate(alloc, toolIo(), PLUGIN_SRC_DIR) catch |e| {
        std.debug.print("plugin bindings: skipped ({s})\n", .{@errorName(e)});
        return;
    };
    _ = Io.Dir.cwd().createDirPathStatus(toolIo(), PLUGIN_OUT_DIR, .default_dir) catch {};
    for (out.files) |f| {
        const path = std.fmt.allocPrint(alloc, "{s}/{s}", .{ PLUGIN_OUT_DIR, f.name }) catch continue;
        Io.Dir.cwd().writeFile(toolIo(), .{ .sub_path = path, .data = f.content }) catch |e| {
            std.debug.print("write {s} failed: {s}\n", .{ path, @errorName(e) });
            continue;
        };
    }
    const index_path = std.fmt.allocPrint(alloc, "{s}/index.ts", .{PLUGIN_OUT_DIR}) catch return;
    try Io.Dir.cwd().writeFile(toolIo(), .{ .sub_path = index_path, .data = out.index });
    std.debug.print("generated {s} ({d} plugin module(s))\n", .{ PLUGIN_OUT_DIR, out.files.len });
}
