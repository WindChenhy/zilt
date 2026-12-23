//! 薄转发层：实现位于 `packages/http-shared`（v0.12.4），保持原有 `@import("http_shared.zig")` 兼容。
const m = @import("http_shared");

pub const Header = m.Header;
pub const parseHeaders = m.parseHeaders;
pub const headerValue = m.headerValue;
pub const MultiPart = m.MultiPart;
pub const HttpRequest = m.HttpRequest;
pub const Body = m.Body;
pub const buildBody = m.buildBody;
pub const responsePayload = m.responsePayload;
pub const chunkPayload = m.chunkPayload;
pub const progressPayload = m.progressPayload;
pub const isCleartext = m.isCleartext;
pub const hostOf = m.hostOf;

test {
    _ = m;
}
