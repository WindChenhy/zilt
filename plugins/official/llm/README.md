# llm（Zilt 官方插件）

OpenAI 兼容 Chat Completions 参考插件。网络访问仅经反向 `zilt/http`
（manifest 仅声明 `https://api.openai.com/**`）。

## 命令

- `chat({ messages, model?, temperature?, maxTokens? })` → `{ model, text, usage? }`

`messages` 为 `{ role: system|user|assistant, content: string }[]`。

## 环境变量

- `ZILT_LLM_API_KEY`（必填）：只从环境读取，**绝不**写入设置文件、日志或返回结果。
- `ZILT_LLM_MODEL`（可选，默认 `gpt-4o-mini`）。
- `ZILT_LLM_BASE_URL`（可选，默认 `https://api.openai.com/v1`）。自定义地址需同步修改
  manifest 的 http 权限。

设置文件不是 secret store；密钥类数据一律走环境变量。
