# llm（Zilt 官方插件）

> 由 `node scripts/gen-official-index.mjs` 生成；分类：外部服务；版本：1.0.0。

OpenAI 兼容 Chat Completions 官方参考插件（密钥仅从 ZILT_LLM_API_KEY 读取）

## 平台支持

| 平台 | 支持等级 | 说明 |
|---|---|---|
| Windows | `full` | - |
| macOS | `full` | - |
| Linux | `full` | - |
| iOS | `none` | 进程外插件仅支持桌面三端 |
| Android | `none` | 进程外插件仅支持桌面三端 |

## 权限清单（最小权限）

- `permissions.fs`：无
- `permissions.http`：`https://api.openai.com/**`
- 所有文件 / 网络访问均经宿主反向 RPC（`zilt/fs` / `zilt/http`）；不直连 `fetch` / `node:fs` / `node:http(s)` / `node:child_process`。

## 命令

- `chat`：调用 OpenAI 兼容 Chat Completions

## 测试

- `zilt plugin check plugins/official/llm`：manifest v2 与入口校验
- `zilt plugin test plugins/official/llm`：读取 `zilt-plugin.test.json` 负向 / 契约用例
- `node scripts/test-official-plugins.mjs`：mock-host 全命令端到端与源码守卫
