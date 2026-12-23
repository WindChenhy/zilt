//! 薄转发层：实现位于 `packages/http-shared/src/net.zig`（v0.12.4），保持原有 `@import("net.zig")` 兼容。
const m = @import("net");

pub const Url = m.Url;
pub const UrlError = m.UrlError;
pub const parseUrl = m.parseUrl;
pub const normalizeHeaders = m.normalizeHeaders;
pub const Part = m.Part;
pub const Multipart = m.Multipart;
pub const buildMultipart = m.buildMultipart;
pub const randomBoundary = m.randomBoundary;
pub const base64Alloc = m.base64Alloc;
pub const base64DecodeAlloc = m.base64DecodeAlloc;

test {
    _ = m;
}
