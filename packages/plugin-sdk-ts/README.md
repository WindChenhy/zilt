# @zilt/plugin-sdk

Zilt 官方 TypeScript / Node 插件 SDK（v0.12.4 起，零运行时依赖，Node ≥ 18.18）。

## 能力

- **类型化反向 RPC 客户端**：`HostClient`（`createHostClient`）提供
  - `client.fs`：`read` / `readText` / `write` / `list` / `stat`（自动处理 `data_b64` ↔ `Uint8Array`）
  - `client.http`：`request` / `get` / `post`（自动处理 `body_b64` ↔ `body`，返回 `text` 便捷字段）
  - `client.settings<TSchema>`：`get` / `set` / `all`（键名与值类型可泛型约束）
  - 宿主错误以 `HostRpcError` reject：`err.reason`（或 `err.message`）为宿主稳定错误名（如 `ScopeDenied`、`NotFound`、`UnknownSettingKey`），`err.code` 为 JSON-RPC code（宿主侧恒 `-32010`）。
  - 宿主事件：`client.on(event, cb)` 或 `onEvent(event, payload)`；收到的是宿主 `zilt/host-event` 的 `{event, payload}`。
- **manifest 生成 / 校验**：`defineManifest` / `buildManifest` / `validateManifest`，规则与宿主 `plugin_manifest.zig` 对齐（名称 `[a-z][a-z0-9-]*` ≤32，命令/事件名 `[A-Za-z0-9_-]{1,64}`，平台入口必填且相对路径，`sandbox` 仅 `optional`/`required` 等）。
- **MCP stdio 服务器**：`createPluginServer` / `servePlugin`（或 `defineTool`），支持 `initialize` / `ping` / `tools/list` / `tools/call`、`ctx.emit` 发 `zilt/plugin-event`、`onEvent` 收 `zilt/host-event`。所有输出强制单行 JSON；日志请用 `ctx.log`（写 stderr）。
- **`zilt-plugin.test.json` 运行器**：`runPluginTests` / `createMockHost` / CLI `zilt-plugin-test`。
  - 兼容宿主 `zilt plugin test` 的 `expect.text` / `expectError`，并扩展 `expect` 子集断言与 `expectText`。
  - 支持 mock 宿主桥（`mockHost` / `mock` / 插件目录下 `zilt-plugin.mock.mjs`），测试时插件对 `zilt/fs` / `zilt/http` / `zilt/settings` 的真实 stdio 反向请求会被路由到内存 mock，无需真实网络或文件系统权限。

## 快速上手

```bash
zilt plugin new my-plugin --ts
cd my-plugin
npm install
npm test            # zilt-plugin-test . （走 zilt-plugin.test.json + zilt-plugin.mock.mjs）
zilt plugin check .
```

```ts
import { servePlugin } from '@zilt/plugin-sdk';

servePlugin({
  name: 'my-plugin',
  version: '0.1.0',
  tools: [
    {
      name: 'greet',
      inputSchema: { type: 'object', properties: { name: { type: 'string' } } },
      async handler(args, ctx) {
        const theme = await ctx.host.settings.get('theme');
        return { greeting: `hi ${args.name ?? 'world'}`, theme };
      },
    },
  ],
});
```

## CLI

```bash
zilt-plugin-test <dir> [--json] [--mock <mock.mjs>]
```
