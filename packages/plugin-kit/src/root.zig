//! Zilt 插件 SDK（Zig）与共享协议包（v0.12.4）：
//!   - `protocol`：JSON-RPC 2.0 单行帧协议（编解码 / 分类 / 工具结果包装）
//!   - `proxy`：宿主代理反向 RPC（`zilt/fs` / `zilt/http` / `zilt/settings` 参数构造与结果解码）
//!   - `server`：MCP stdio 服务器框架 + 宿主事件回调（`zilt/host-event` → `zilt/plugin-event`）
//! 零桌面壳依赖（仅 std），外部 Zig 工程可在 `build.zig.zon` 直接依赖本包。
pub const protocol = @import("protocol.zig");
pub const proxy = @import("proxy.zig");
pub const server = @import("server.zig");

test {
    _ = protocol;
    _ = proxy;
    _ = server;
}
