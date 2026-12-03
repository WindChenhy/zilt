# github（Zilt 官方插件）

GitHub REST 参考插件。所有网络访问都经宿主反向 `zilt/http` 代理执行
（manifest 仅声明 `https://api.github.com/**`），插件自身不使用 `fetch`/`node:http(s)`。

## 命令

- `searchRepositories({ query, perPage? })` → `{ totalCount, items: [{ name, fullName, description, url, stars, forks, language, openIssues }] }`
- `getRepository({ owner, repo })` → 规范化仓库字段
- `listIssues({ owner, repo, state? })` → `{ items: [{ number, title, state, url, user, createdAt, updatedAt, comments }] }`

## 鉴权

可选环境变量 `GITHUB_TOKEN`：存在时以 `Authorization: Bearer ...` 发送。
令牌不会写入设置文件、日志或返回结果。

## 安装

```text
Config.plugins 增 .{ .path = "zig-out/plugins/official/github" }
前端：zilt.invoke("github.getRepository", { owner: "zilt-io", repo: "zilt" })
```
