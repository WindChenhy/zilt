//! 薄转发层：实现位于 `packages/ws-std/src/ws.zig`（v0.12.4），保持原有 `@import("ws.zig")` 兼容。
const m = @import("ws");

pub const GUID = m.GUID;
pub const Opcode = m.Opcode;
pub const CloseCode = m.CloseCode;
pub const acceptKey = m.acceptKey;
pub const encodeKey = m.encodeKey;
pub const handshakeRequest = m.handshakeRequest;
pub const verifyHandshake = m.verifyHandshake;
pub const encodeFrameServer = m.encodeFrameServer;
pub const encodeFrame = m.encodeFrame;
pub const Frame = m.Frame;
pub const parseFrame = m.parseFrame;
pub const closePayload = m.closePayload;
pub const Url = m.Url;
pub const parseUrl = m.parseUrl;

test {
    _ = m;
}
