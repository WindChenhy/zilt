# pilot-store（v0.7.2 试点插件）

KV 存储扩展点验证：自持 JSON 状态（`data/pilot-store.json`），**内置 `store` 保持默认**。
manifest 声明 `permissions.fs: ["pluginData/**"]`——scope 校验在宿主执行点（deny 优先）；
宿主 fs 代理执行点待后续切片，本试点自持状态。

接入：应用 `Config.plugins` 增 `.{ .path = "zig-out/plugins/pilot-store" }`；
前端 `zilt.invoke("pilot-store.set", { key, value })` / `pilot-store.get` / `pilot-store.delete`。
