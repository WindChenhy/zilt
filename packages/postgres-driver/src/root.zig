//! Zilt PostgreSQL 驱动包（v0.12.5）：纯 Zig 线协议（Protocol 3.0 Simple Query），无外部 C 库依赖。
//! 支持 Cleartext / MD5 / SCRAM-SHA-256 认证（SCRAM 校验服务端签名 `v=`，防中间人伪造）。
//! 当前边界（诚实报错不静默降级）：
//!   * 明文 TCP 连接（暂未实现 TLS / SSLRequest；服务端要求 SSL 时由 PG 返回明确错误）；
//!   * 不支持的认证机制（GSSAPI/SSPI 等）返回 `UnsupportedAuthMethod`；
//!   * 连接 / 认证 / 查询失败明确返回错误，绝不静默回退 SQLite。
const std = @import("std");

pub const dsn = @import("dsn.zig");
pub const auth = @import("auth.zig");
pub const protocol = @import("protocol.zig");
pub const client = @import("client.zig");

pub const openDriver = client.openDriver;
pub const parseTarget = dsn.parseTarget;

test {
    _ = dsn;
    _ = auth;
    _ = protocol;
    _ = client;
}
