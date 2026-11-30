# Zilt 插件开发指南（v0.7）

> 进程外插件（ADR_v0.7_plugin_loading.md）：独立进程 + MCP stdio 行协议，语言无关。
> 配套：`zilt plugin new`（脚手架）/ `zilt plugin add`（git-based 安装）/ `zilt plugin check`（校验）。
> 参考实现：`plugins/demo`（Zig exe）、`plugins/pilot-store`（Node，自持状态试点）。

## 1. 快速开始

```sh
zilt plugin new my-plugin     # 生成 manifest + Node 入口 + bin shim + README
cd my-plugin                  # 编辑 bin/demo2.mjs 与 zilt-plugin.json
zilt plugin check my-plugin   # manifest + entry 校验（exit 0/1）
```

应用接入：`Config.plugins` 增 `.{ .path = "<插件目录>" }`；前端调用
`zilt.invoke("my-plugin.hello", { name: "zilt" })`（调用名 = `插件名.命令名`）。

第三方插件安装（git-based，零托管）：

```sh
zilt add windchenhy/zilt-plugins   # owner/repo → github（也可本地路径 / 任意 git URL）
# clone → 读 manifest.name → 落位 plugins/<name> → 打印权限注入提示（不自动改应用文件）
```

## 2. manifest（`zilt-plugin.json`）

| 字段 | 说明 |
|---|---|
| `name` | `[a-z][a-z0-9-]*`（≤32）；前端调用名前缀 |
| `version` | semver（恰三段，可带 `-pre`/`+build`） |
| `platforms` | `windows`/`linux`/`macos` 子集；声明的每个平台必须有 entry |
| `entry` | 各平台的可执行入口（相对插件根）；**Node 脚本直接给 `.mjs`/`.js`**（宿主 `{node, script}` 直 spawn）|
| `provides.commands` | 对前端暴露的命令名白名单（`tools/list` 返回的工具名必须 ⊆ 此清单，装载时校验）|
| `provides.events` | 插件可发出的事件白名单 |
| `subscribes` | 订阅的宿主事件（notification 转发）|
| `permissions.fs/http` | 插件声明的资源 scope；**经宿主代理执行**（反向 `zilt/fs` / `zilt/http`，见 §4.1）|

未知字段拒绝（防漂移）；`deny_commands` 与 `provides` 冲突 → 拒绝装载。

## 3. 行协议（MCP stdio 子集）

一行一条 JSON-RPC（`\n` 分帧）。**每个响应必须单行**。

```
→ {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05",...}}
← {"jsonrpc":"2.0","id":1,"result":{...serverInfo...}}
→ {"jsonrpc":"2.0","method":"notifications/initialized"}      （通知，不回包）
→ {"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
← {"jsonrpc":"2.0","id":2,"result":{"tools":[...]}}
→ {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"hello","arguments":{...}}}
← {"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"<结果 JSON 字符串>"}]}}
```

规则：
- `result.content[0].text` = 命令结果 **JSON 字符串**（宿主原样回给 dispatch 解析）
- 工具调用超时 20s；插件 stderr 直通 `zilt.log`（`[plugin:<name>]` 前缀）
- 空闲回收（默认 120s）；应用退出 on_drop（SIGTERM → kill）

## 4. 安全模型（ACL 三层 + 宿主代理）

1. **装载校验**：manifest `provides` 与应用 `deny_commands` 冲突 → 拒绝装载
2. **调用拦截**：`deny_commands` 动态拦截（含 `插件名.*` 通配）
3. **路由白名单**：只允许 `provides.commands` 显式声明的命令；`tools/list` 多出的工具拒装

插件对宿主资源的访问一律经**宿主代理**（§4.1）执行：scope 名 → 路径逃逸 →
manifest glob → 大小/超时上限，全部在宿主侧校验。
**这是协作式边界**：插件进程与宿主同用户权限，恶意插件可直接 syscall 绕过代理；
真正的隔离需要 OS 级沙箱（v0.7.6 未包含，见 THREAT_MODEL R-8）。

### 4.1 宿主代理协议（v0.7.6）

插件在 MCP stdio 上**反向**发 JSON-RPC 请求（一行一条；宿主就地执行并回包）：

```
→ {"jsonrpc":"2.0","id":100,"method":"zilt/fs","params":{"op":"read","scope":"appData","path":"logs/x.txt"}}
← {"jsonrpc":"2.0","id":100,"result":{"data_b64":"...","len":123}}

→ {"jsonrpc":"2.0","id":101,"method":"zilt/http","params":{"method":"GET","url":"https://api.example.com/x","headers":{},"timeout_ms":10000}}
← {"jsonrpc":"2.0","id":101,"result":{"status":200,"body_b64":"...","len":5}}
```

**zilt/fs**

| 项 | 说明 |
|---|---|
| `op` | `read` / `write` / `list` / `stat` |
| `scope` | `appData` `appConfig` `appCache` `home` `desktop` `documents` `downloads` `pictures` `videos` `temp` `exe` |
| 校验 | `isSafeRelative`（拒绝 `..`/绝对路径/盘符/冒号/NUL）→ `scope/path` 必须命中 `permissions.fs` 任一 glob（`*` 不跨段、`**` 跨段）|
| 上限 | 读/写 32 MiB |
| 返回 | `read` → `{data_b64,len}`；`write` → `{written}`；`list` → `{entries:[{name,kind,size}]}`；`stat` → `{kind,size}` |
| 错误 | `UnknownScope` / `PathEscape` / `ScopeDenied` / `ScopeUnavailable` / `TooLarge` / `NotFound` / `IoFailed` |

**zilt/http**

| 项 | 说明 |
|---|---|
| `method` | GET / POST / PUT / PATCH / DELETE / HEAD |
| 目标 | 仅 `http`/`https`；完整 URL 必须命中 `permissions.http` 任一 glob |
| 上限 | 请求/响应体 8 MiB；超时 ≤ 15s；重定向关闭（3xx 原样返回）|
| 返回 | `{status,body_b64,len}` |
| 错误 | `Unsupported` / `BadUrl` / `Blocked` / `TooLarge` / `Timeout` / `IoFailed` / `Unavailable` |

错误帧统一为 `{"jsonrpc":"2.0","id":N,"error":{"code":-32010,"message":"<名称>"}}`。

**v0.7.6 限制**：代理同步执行（http 期间占用插件 reader 线程，后续 MCP 响应顺延）；
HTTP 不继承应用的系统代理/自定义证书配置；Linux/macOS 的响应体在下载完成后才做
大小校验（内存峰值可能超过 8 MiB）。URL glob 是文本匹配：`https://host/*` 只匹配
单段路径，跨路径请用 `https://host/**`。

### 4.2 事件面（v0.7.6）

插件 → 宿主（notification，无 `id`）：

```
{"jsonrpc":"2.0","method":"zilt/plugin-event","params":{"event":"demoEvent","payload":{...}}}
```

`event` 必须 ∈ `provides.events`；宿主转成 JS 事件 `pluginEvent`，payload =
`{event, payload}`（payload 原样）。

宿主 → 插件（notification；仅 `subscribes` 命中项）：

```
{"jsonrpc":"2.0","method":"zilt/host-event","params":{"event":"windowMoved","payload":{...}}}
```

## 5. 生命周期

懒启动（首个命令触达时 spawn）→ initialize 握手（20s——新构建 exe 的
Defender 首扫描可达 2-10s）→ tools/list 校验 → 命令循环 → 空闲回收 / on_drop。

## 6. 已知边界

- **代理是协作式边界**（THREAT_MODEL R-8）：插件与宿主同用户权限，恶意插件可绕过
  `zilt/fs`/`zilt/http` 直接 syscall；OS 级沙箱不在 v0.7.6 范围
- **HTTP 同步执行**：一次 `zilt/http` 期间插件 reader 线程被占用（≤15s），同插件的
  后续 MCP 响应顺延；异步/流式留后续版本
- **macOS**：非 MAS 变量已接入插件宿主（Windows/Linux/macOS 三平台）；MAS App Sandbox
  下子进程策略不允许运行插件（见 MACOS_MAS.md）
- 宿主事件转发目前覆盖主窗口/全局事件（macOS 去重为 window_id=0；Windows/Linux 在
  统一事件发射点 fire-and-forget），高频事件（窗口拖动）可能放大开销
- `permissions.http` 的 glob 是文本匹配（`*` 不跨 `/`），授权范围请优先用 `**` 收窄到路径前缀
