//! Zilt MySQL 驱动包（v0.12.5）：纯 Zig 线协议（MySQL 4.1+ Protocol::Text），无外部 C 库依赖。
//! 支持 `mysql_native_password` 与 `caching_sha2_password` 快速认证；认证失败 / 连接失败 /
//! 不支持的认证方式一律明确报错（绝不静默回退 SQLite）。
//! 注意：`caching_sha2_password` 全量认证（AuthMoreData 0x04）在非 TLS 连接下拒绝明文发送密码，
//! 返回 `UnsupportedAuthMethod`（诚实边界，不静默降级安全策略）。
const std = @import("std");

pub const dsn = @import("dsn.zig");
pub const auth = @import("auth.zig");
pub const protocol = @import("protocol.zig");
pub const client = @import("client.zig");

pub const Engine = enum { mysql };
pub const openDriver = client.openDriver;
pub const parseTarget = dsn.parseTarget;

test {
    _ = dsn;
    _ = auth;
    _ = protocol;
    _ = client;
}
