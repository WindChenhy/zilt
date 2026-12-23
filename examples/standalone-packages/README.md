# standalone-packages（独立包消费示例）

不依赖 Zilt 桌面壳（`@import("zilt")`），仅在 `build.zig.zon` 里通过 `.path` 依赖六个独立 Zig 包（v0.12.5 新增 MySQL / PostgreSQL 驱动包）：

| 包 | 模块 | 示例用途 |
|---|---|---|
| `zilt_http_shared` | `http_shared` / `net` | HTTP 头解析、`multipart`/JSON body 构造、明文 URL 判定 |
| `zilt_ws_std` | `ws_std` / `ws` | WebSocket 连接参数校验（拒绝 `insecure_tls` 与非法 URL） |
| `zilt_sqlite_ffi` | `sqlite_ffi` / `sql` | SQLite 动态库候选名、`sqlite_ffi.run` SQL 构造/执行绑定 |
| `zilt_plugin_kit` | `plugin_kit`（`protocol`/`proxy`/`server`） | MCP stdio 行协议编码、反向 RPC 参数构造 |
| `zilt_mysql_driver` | `mysql_driver` | MySQL DSN / 认证 token / 线协议编解码 |
| `zilt_postgres_driver` | `postgres_driver` | PostgreSQL DSN / SCRAM-SHA-256 / 行集解码 |

在本目录下执行：

```sh
zig build        # 构建独立可执行 demo（无任何 Zilt 应用壳依赖）
zig build run    # 运行 demo
zig build test   # 运行单测
```

CI 由 `scripts/test-plugin-sdks.mjs` 自动构建并执行 `zig build test`。
