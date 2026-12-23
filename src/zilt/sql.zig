//! 薄转发层：实现位于 `packages/sqlite-ffi/src/sql.zig`（v0.12.4），保持原有 `@import("sql.zig")` 兼容。
const m = @import("sql");

pub const SqlValue = m.SqlValue;
pub const Engine = m.Engine;
pub const Connection = m.Connection;
pub const DriverVTable = m.DriverVTable;
pub const OpenDriverFn = m.OpenDriverFn;
pub const DriverSession = m.DriverSession;
pub const BindDialect = m.BindDialect;
pub const bindSqlLiterals = m.bindSqlLiterals;
pub const QueryOutput = m.QueryOutput;
pub const SQLITE_ROW = m.SQLITE_ROW;
pub const SQLITE_DONE = m.SQLITE_DONE;
pub const SQLITE_OK = m.SQLITE_OK;
pub const OPEN_FLAGS = m.OPEN_FLAGS;
pub const appendValueJson = m.appendValueJson;
pub const serializeRows = m.serializeRows;
pub const appendJsonEscaped = m.appendJsonEscaped;
pub const serializeParamsJson = m.serializeParamsJson;
pub const serializeStatementsJson = m.serializeStatementsJson;

test {
    _ = m;
}
