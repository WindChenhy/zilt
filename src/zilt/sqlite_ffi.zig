//! 薄转发层：实现位于 `packages/sqlite-ffi`（v0.12.4），保持原有 `@import("sqlite_ffi.zig")` 兼容。
const m = @import("sqlite_ffi");

pub const load_error = m.load_error;
pub const Lib = m.Lib;
pub const load = m.load;
pub const candidateNames = m.candidateNames;
pub const Opened = m.Opened;
pub const open = m.open;
pub const close = m.close;
pub const run = m.run;
pub const migrate = m.migrate;

test {
    _ = m;
}
