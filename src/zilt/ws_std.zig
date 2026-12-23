//! 薄转发层：实现位于 `packages/ws-std`（v0.12.4），保持原有 `@import("ws_std.zig")` 兼容。
const m = @import("ws_std");

pub const Kind = m.Kind;
pub const Event = m.Event;
pub const Hooks = m.Hooks;
pub const Conn = m.Conn;
pub const ConnectOptions = m.ConnectOptions;
pub const start = m.start;
pub const send = m.send;
pub const close = m.close;
pub const destroy = m.destroy;

test {
    _ = m;
}
