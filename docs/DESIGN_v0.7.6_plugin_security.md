# v0.7.6 设计：插件安全收口 + macOS 宿主

> 制定：2026-11-30。定位：闭合 [DESIGN_v0.7_plugins.md](DESIGN_v0.7_plugins.md) §1.3
> 的宿主代理执行点，并把 v0.7 插件生态补到 macOS（v0.7.0 仅 Windows/Linux/headless）。
> 用户拍板：A（宿主代理）→ B（事件面）→ C（macOS 宿主）一次做完；版本 0.7.6，不自动 tag。

## 0. 代码取证（文档漂移修正）

| 文档说法 | 实际代码 |
|---|---|
| 插件 fs/http 经宿主代理 | `plugin_host` 只解析 `fs_scopes/http_scopes`，无执行点 |
| 双向事件已接线 | `Options.emit_event` 在 Windows 后端为 null；`onHostEvent()` 无调用点 |
| 插件生态三平台 | macOS backend 无 `plugin_fn`，`Config.plugins` 在 macOS 不生效 |

## 1. 宿主代理 RPC（A）

插件在 MCP stdio 上**反向**发请求（JSON-RPC request，单行）：

```json
{"jsonrpc":"2.0","id":100,"method":"zilt/fs","params":{"op":"read","scope":"appData","path":"logs/x.txt"}}
{"jsonrpc":"2.0","id":101,"method":"zilt/http","params":{"method":"GET","url":"https://api.example.com/x","headers":{},"timeout_ms":10000}}
```

宿主响应：

```json
{"jsonrpc":"2.0","id":100,"result":{"data_b64":"...","len":123}}
{"jsonrpc":"2.0","id":100,"error":{"code":-32010,"message":"ScopeDenied"}}
```

### 1.1 `zilt/fs`
- op：`read` / `write` / `list` / `stat`。
- `scope` 走 `fs_api.Scope.fromName`（appData/appConfig/appCache/home/.../temp/exe）。
- 校验（全部在宿主）：
  1. `path` 经 `fs_api.isSafeRelative`（拒绝 `..`/绝对路径/盘符/冒号/NUL）；
  2. 资源串 `scope/path` 必须匹配 manifest `permissions.fs` 任一 glob（`fs_api.globMatch`）；
  3. 读写上限 `Limits.max_read/max_write`；
  4. scope 根由平台回调提供（Windows/Linux 复用各自 `scopeRoot`；macOS 新增同一实现）。
- 返回：read/write → `{data_b64,len}`；list → `{entries:[{name,kind,size}]}`；stat → `{kind,size}`。
- 错误：`UnknownScope` / `PathEscape` / `ScopeDenied` / `ScopeUnavailable` / `TooLarge` / `IoFailed`。

### 1.2 `zilt/http`
- 仅 `http`/`https`；URL 必须匹配 manifest `permissions.http` 任一 glob（授权前先做 scheme/长度校验）。
- 方法 GET/POST/PUT/PATCH/DELETE/HEAD；请求头/体大小与响应大小上限（8 MiB）。
- 传输：平台同步 fetch 回调（Windows WinHTTP / Linux libsoup3 / macOS NSURLConnection
  同步请求——不依赖手写 block；NSURLSession + 信号量留后续）；
  全部失败返回结构化错误，不把宿主异常抛给插件。
- **v0.7.6 限制（文档化）**：同步执行占用插件 reader 线程，http 超时上限 15s；
  异步/流式留后续。HTTP 代理不继承应用的系统代理/自定义证书配置。

### 1.3 传输与线程
- reader 线程解析到 `method` + `id` 的请求后**就地**执行（fs 快；http 有超时上限），
  然后 `writeLine` 回包。同步语义保证插件侧 `await` 简单。
- Host 新增 `exec_fs_fn` / `exec_http_fn` 回调（带 `user`），平台后端注入；
  纯逻辑（scope 解析/路径/URL 校验/base64）放 `plugin_host`，可单测。

## 2. 事件面（B）

- 插件 → 宿主：notification `zilt/plugin-event`，params `{event, payload}`；
  `event` 必须 ∈ manifest `provides.events` → `Options.emit_event` 回调 → 平台 marshal 到 UI 线程
  → JS 事件 `pluginEvent`（payload 原样）。
- 宿主 → 插件：各后端统一事件发射点调用 `host.onHostEvent(name, payload_json)`；
  只转发 manifest `subscribes` 命中项（现状函数已具备，补调用点）。
- `zilt plugin new` 模板补 `eventEcho` 示例；demo 插件加 `hostFs` 与事件回环工具。

## 3. macOS 插件宿主（C）

- macOS backend init：`Config.plugins` 非空 → 创建 `plugin_host.Host`，注入 fs/http/emit 回调、
  `deny_commands`；`shutdown` 挂退出路径。
- `ipc.Context.plugin_fn` 路由（与 Windows/Linux 一致；macOS dispatch 在 `builtin_cmds.dispatch`
  未命中后尝试插件方法）。
- macOS 冒烟新增：插件回环（demo）+ `hostFs` 允许/拒绝 + 事件往返（宿主/插件双向）。
- MAS 沙箱仍不可运行插件（子进程限制），文档维持。

## 4. 切片与验收

| 切片 | 交付 | 验收 |
|---|---|---|
| 0.7.6-a | fs 代理 + scope/路径/大小校验 + `exec_fs_fn` 三平台注入 | 单测（scope/逃逸/上限/未知 op）；Windows/Linux 冒烟允许+拒绝 |
| 0.7.6-b | http 代理 + URL 授权 + 三平台同步 fetch | 单测（scheme/glob/大小）；本地 echo E2E（允许 + 拒绝） |
| 0.7.6-c | 双向事件接线 + 模板/demo 扩展 | 冒烟：插件→宿主事件、宿主→插件订阅事件 |
| 0.7.6-d | macOS Host 接线 + 冒烟 + 文档 | macOS arm64/x86_64 绿；PLUGINS/THREAT_MODEL 回填 |

统一验收：三平台 `zig build test`（0 失败 0 泄漏）+ 冒烟全绿 + 插件 E2E；
版本 0.7.6；README/ROADMAP/PLUGINS/THREAT_MODEL 更新。

## 5. 风险

- **R-0.7.6a 代理是协作式边界**：插件进程仍可直接 syscall 访问文件/网络，宿主代理只服务
  守规插件；恶意插件需 OS 级沙箱（不在本切片）。威胁模型必须写明，不得宣称“已隔离”。
- **R-0.7.6b reader 线程阻塞**：http 同步执行期间后续 MCP 响应延迟；15s 上限 + 文档，
  异步化列 v0.7.7 候选。
- **R-0.7.6c macOS 同步 HTTP**：NSURLConnection 同步请求（deprecated 但无 block 依赖）；
  失败降级结构化错误，不崩宿主；NSURLSession/异步化留后续。
- **R-0.7.6d 事件风暴**：宿主事件全量转发可能放大开销；仅 `subscribes` 命中项 + 现有
  `onHostEvent` 的 fire-and-forget 语义，必要时后续加节流。
