# Zilt 插件开发指南（v0.8.4）

> 精确 API 参考：[PLUGIN_API.md](PLUGIN_API.md)（生成物，含 manifest v2 字段、
> 反向 RPC、权限/沙箱矩阵、registry v2 与官方插件索引）。
>
> 进程外插件（ADR_v0.7_plugin_loading.md）：独立进程 + MCP stdio 行协议，语言无关。
> 配套：`zilt plugin new`（脚手架）/ `add`（安装，写 lock）/ `list`/`update`/`remove`/`verify`
> （运维）/ `search`/`info`（registry）/ `publish`（离线发布）/ `logs`/`status`（运行态）。
> 插件发现是**递归**的（跳过 `.git` / `node_modules`）。
> 参考实现：`plugins/demo`（Zig exe）、`plugins/pilot-store`（Node，自持状态试点）、
> `plugins/official/{github,llm,rss,backup}`（官方 Node 参考插件）。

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
| `sandbox` | v0.8.0：`optional`（默认）/ `required`（`auto` 档按 `strict` 处理）|
| `contributes.menus` | v0.8.2：原生 app/tray 菜单贡献（见 §2.1）|
| `contributes.settings` | v0.8.2：设置 JSON Schema 子集（见 §2.2）|

未知字段拒绝（防漂移）；`deny_commands` 与 `provides` 冲突 → 拒绝装载。

**v0.7.8：命令/事件可带 schema**（数组元素既可以是字符串，也可以是对象）：

```json
"provides": {
  "commands": [
    "ping",
    { "name": "echo",
      "input":  { "type": "object", "properties": { "msg": { "type": "string" } }, "required": ["msg"] },
      "output": { "type": "object", "properties": { "ok": { "type": "boolean" } } } }
  ],
  "events": [
    "demoEvent",
    { "name": "progress", "payload": { "type": "object", "properties": { "pct": { "type": "number" } } } }
  ]
}
```

- schema 只影响**类型生成**，不影响运行（宿主仍只按 `commands` 名单路由）。
- 编辑器/对象里的未知键拒绝（防漂移）。
- 支持的 JSON Schema 子集：`object/properties/required`、`string`、`number/integer`、
  `boolean`、`array/items`、`enum`、`nullable`（→ `| null`）；其它关键字忽略。
- `zig build gen` 生成 `frontend/bindings/plugins/<name>.ts` + `index.ts`；
  无 schema 的命令退化成 `args: void` / `Promise<unknown>`，不阻塞。

生成物示例：

```ts
export function echo(args: { msg: string }): Promise<{ ok?: boolean }> {
  return ziltInvoke("demo.echo", args) as Promise<{ ok?: boolean }>;
}
export type EventName = | "demoEvent" | "progress";
```

### 2.1 菜单贡献（`contributes.menus`，v0.8.2）

```json
"contributes": {
  "menus": [
    {"location": "app",  "id": "app-hello",  "label": "Hello", "command": "hello", "accel": "Ctrl+Alt+H"},
    {"location": "tray", "id": "tray-hello", "label": "Hello (tray)", "command": "hello"}
  ]
}
```

- `location`：`app`（窗口菜单栏）或 `tray`（托盘菜单）；三平台原生渲染。
- `id`：菜单项内部 id（`[A-Za-z0-9_.-]`，≤80，插件内唯一）。
- `command`：必须是 `provides.commands` 里声明过的命令。
- `accel`：展示用快捷键（`Ctrl`/`Cmd`/`Alt`/`Shift` + 键），不改变前端快捷键注册。
- 内部路由 id 为 `plugin:<name>:<id>`；点击后宿主解析为 `<name>.<command>` 并在
  detached worker 执行，不在 UI 线程直接调用。未知 id 忽略，禁用插件不出现。
- 菜单变化（装载完成）会触发平台菜单重建；Windows / Linux GTK3+GTK4 / macOS 均已接入。

### 2.2 设置（`contributes.settings`，v0.8.2）

```json
"contributes": {
  "settings": {
    "type": "object",
    "properties": {
      "greeting": {"type": "string", "default": "hello"},
      "count": {"type": "integer", "default": 1},
      "enabled": {"type": "boolean", "default": true},
      "tags": {"type": "array", "items": {"type": "string"}, "default": ["a"]},
      "mode": {"type": "string", "enum": ["fast", "safe"], "default": "safe"},
      "nickname": {"type": "string", "nullable": true, "default": null}
    },
    "required": ["greeting"]
  }
}
```

- 支持类型：`string` / `integer` / `number` / `boolean` / `array`（需 `items`）；
  可选 `nullable`、`enum`、`default`、`description`；根可选 `required`。
- 默认值在读取时合并、**不强制写盘**；写入是临时文件 + 原子替换。
- 存储位置：`<appData>/plugins/<name>/settings.json`。
- 上限：文件 64 KiB、单值 16 KiB、128 键、数组 256 项、嵌套深度 8。
- **不是 secret store**：令牌/API key 用环境变量（例如 `ZILT_LLM_API_KEY`）。

前端：

```js
const { schema, values } = await window.zilt.plugins.settings('demo');
await window.zilt.plugins.setSetting('demo', 'count', 7);
```

插件内反向 RPC：

```json
→ {"jsonrpc":"2.0","id":900001,"method":"zilt/settings","params":{"action":"all"}}
← {"jsonrpc":"2.0","id":900001,"result":{"values":{"count":7,...}}}
→ {"jsonrpc":"2.0","id":900002,"method":"zilt/settings","params":{"action":"set","key":"count","value":7}}
← {"jsonrpc":"2.0","id":900002,"result":{"value":7}}
```

`get`/`set`/`all` 的结果均为**单行紧凑 JSON**（反向 RPC 按行分帧；多行输出会悬挂）。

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

### 4.1 宿主代理协议（v0.7.8：异步 + 取消 + 流式）

插件在 MCP stdio 上**反向**发 JSON-RPC 请求（一行一条；宿主投递到 worker 池执行并回包）：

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
| `offset` / `len` | v0.7.8：读区间（`offset` 起始字节，`len` 上限）；流式读按块反复调用 |
| `append` | v0.7.8：写追加（true 定位到文件末尾，而不是整文件覆盖）|
| `stream` | v0.7.8：`true` → 读按 `proxy_chunk_bytes`（默认 64 KiB）逐块回调，最终结果只回 `{len,chunks}` |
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
| 返回 | `{status,body_b64,len}`；`stream:true` → 先发 `zilt/proxy-chunk` 再回 `{status,len,chunks}` |
| 错误 | `Unsupported` / `BadUrl` / `Blocked` / `TooLarge` / `Timeout` / `IoFailed` / `Unavailable` |

错误帧统一为 `{"jsonrpc":"2.0","id":N,"error":{"code":-32010,"message":"<名称>"}}`。

**v0.7.8 线程/并发**：reader 线程只解析帧；`zilt/fs`/`zilt/http`/`zilt/settings` 投入
**有界 worker 池**（每插件 4、全局 16）。队列满立即回 `Busy`，不再阻塞同插件的后续
MCP 响应。`zilt/settings` 额外获取全局设置锁，保证「读/校验/持久化/回包」串行。
所有写插件 stdin 的响应/通知经同一把写锁，单行原子。

**流式（opt-in）**：

```json
→ {"jsonrpc":"2.0","id":101,"method":"zilt/http","params":{"method":"GET","url":"https://api.example.com/big","stream":true}}
← {"jsonrpc":"2.0","method":"zilt/proxy-chunk","params":{"id":101,"kind":"http","seq":0,"data_b64":"..."}}
← {"jsonrpc":"2.0","id":101,"result":{"status":200,"len":123456,"chunks":2}}
```

`zilt/fs` 的 `stream:true` 走**范围读循环**（每次 `exec` 读一个 chunk）——大文件内存
峰值 = chunk 大小；`zilt/http` 的 `stream:true` 在宿主侧切块（响应体仍受 8 MiB 上限，
传输层逐块回调在 Windows 走 WinHTTP `on_chunk`，Linux/macOS 仍整体读取）。

**取消**：

```json
→ {"jsonrpc":"2.0","method":"zilt/cancel","params":{"id":101}}
```

被取消的请求回 `Cancelled`。实现是**协作式**：排队中/执行前后检查取消标志；
平台 HTTP 句柄级中止仍按同步语义（一次 `zilt/http` 最长 15s 后才观测到取消）。

**错误名汇总**：`BadRequest` `UnknownOp` `UnknownScope` `PathEscape` `ScopeDenied`
`ScopeUnavailable` `TooLarge` `NotFound` `IoFailed` `Blocked` `BadUrl` `Unsupported`
`Unavailable` `Timeout` `MethodNotFound` `UnknownSettingKey` `InvalidSettingValue`
`SettingsTooLarge` `InvalidSettingsFile` `SettingsIo` + v0.7.8 的 **`Cancelled`** / **`Busy`**。

**残留限制**：HTTP 不继承应用的系统代理/自定义证书配置；Linux/macOS 响应体在下载完成
后才做大小校验（内存峰值可能略超 8 MiB）；URL glob 是文本匹配（`https://host/*` 只匹配
单段路径，跨路径用 `/**`）。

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

## 5. 生命周期与监督（v0.7.7）

懒启动（首个命令触达时 spawn）→ initialize 握手（20s——新构建 exe 的
Defender 首扫描可达 2-10s）→ tools/list 校验 → 命令循环 → 空闲回收 / on_drop。

**崩溃监督**（`plugin_host`）：

| 项 | 行为 |
|---|---|
| 崩溃检测 | 插件 stdout EOF（进程退出）→ 取退出码/信号，区分正常退出与崩溃 |
| 退避重启 | 1s / 2s / 4s；**5 分钟窗口内最多 3 次** |
| 超限 | 状态转 `disabled`，后续调用返回 `PluginDisabled`；重启应用或 `zilt.plugins.restart(name)` 恢复 |
| 事件 | `pluginCrashed {name,code,signal}`、`pluginRestarted {name,attempt}`、`pluginDisabled {name,reason}` |
| 日志 | `<appData>/plugins/<name>.log`，4 MiB × 3 轮转；插件 stderr 逐行进该文件（`[plugin:<name>]` 前缀）|
| 状态快照 | `<appData>/plugins/state.json`（原子替换），字段见下方 |

前端查询：

```js
const status = await window.zilt.plugins.status();
// [{ name, state, pid, restarts, lastError, sandboxMode, inflight }]
// state: stopped | running | restarting | disabled
await window.zilt.plugins.restart('demo');  // 仅 stopped/disabled 可恢复；true/false
```

## 5.0 开发/测试回路（v0.7.8）

```sh
zilt plugin dev my-plugin                       # 独立 MCP 宿主：握手 + tools/list，watch 变更即重握手
zilt plugin dev my-plugin --call 'hello={"name":"zilt"}' --no-watch
zilt plugin test my-plugin                      # 跑 zilt-plugin.test.json；失败 exit 1（CI 可消费）
```

`zilt-plugin.test.json`：

```json
{
  "calls": [
    { "name": "hello", "arguments": { "name": "zilt" }, "expect": { "text": "Hello, zilt!" } },
    { "name": "hostFs", "arguments": { "op": "stat", "scope": "appData", "path": "x" }, "expectError": "NotFound" }
  ]
}
```

- `expect.text` 比对 MCP 工具结果的 `content[0].text`（字符串精确匹配）。
- `expectError` 比对 JSON-RPC `error.message`（即代理错误名，如 `NotFound`）。
- 有请求超时（默认 20s，看门狗杀子进程），互不干扰。

## 5.1 分发与运维 CLI（v0.7.7）

| 命令 | 行为 |
|---|---|
| `zilt plugin list [--json]` | 递归扫描 `plugins/**` + lock：name/version/面/权限/lock 状态 |
| `zilt plugin add <src\|name[@ver]>` | 安装并写 `plugins.lock.json`；registry 短名自动查索引 |
| `zilt plugin update <name\|--all> [--rev r] [--yes]` | 重新解析来源（配置 registry 时优先按 registry 最新兼容版本）→ 权限 diff → 落位 → 更新 lock |
| `zilt plugin remove <name> [--force]` | 删目录 + lock 条目；仍被 `Config.plugins` 引用时拒绝 |
| `zilt plugin verify [--json]` | 重算树哈希/清单哈希 + 权限快照比对 lock |
| `zilt plugin search [kw]` / `info <name>` | 查静态 registry（v1 兼容 / v2 元数据）|
| `zilt plugin publish <dir>` | 离线生成 registry v2 条目（`--out <file>` / `--registry <path>`）|
| `zilt plugin logs <name> [-f]` | 打印/跟随插件日志（按 app_id 解析 appData）|
| `zilt plugin status [--json]` | 读宿主写出的状态快照 |

`--json` 结果走 **stdout**（人读信息走 stderr），CI 可直接管道给 jq。

**`plugins.lock.json`**（项目根，建议提交）：

```json
{
  "version": 1,
  "plugins": {
    "demo": {
      "dir": "plugins/demo",
      "source": "https://github.com/owner/zilt-plugin-demo",
      "rev": "abc1234...",
      "manifest_sha256": "...",
      "tree_sha256": "...",
      "permissions": {"fs": ["appData/**"], "http": []},
      "installed_at": "2026-12-01T00:00:00Z"
    }
  }
}
```

**树哈希规范**（跨平台一致，`plugin_lock.zig`）：相对路径 `/` 分隔按字节序排序；
排除 `.git/`、`node_modules/`、`plugins.lock.json`；**符号链接拒绝**（`SymlinkInTree`）；
每个文件 `path\0sha256hex\0` 依次喂入外层 sha256。clone 用 `core.autocrlf=false`
（避免 Windows 的 CRLF 转换改变树字节）。

**升级语义**：`update` 默认取来源最新；权限新增/删除逐条打印；**有差异且未 `--yes`
（或 `ZILT_PLUGIN_PERMISSIONS=allow`）则中止且不改磁盘**；落位用「旧目录 → `.zilt-old`
→ 新目录」可回滚替换。

## 5.2 静态 registry（v1 兼容 / v2 输出，v0.8.3）

零托管：一个静态 JSON（git 仓库 / Pages / raw URL / 本地文件）。读取继续兼容
`version: 1`；`zilt plugin publish` 与渲染始终输出 `version: 2`。

```json
{
  "version": 2,
  "updated_at": "2026-12-01T00:00:00Z",
  "plugins": [{
    "name": "github",
    "description": "GitHub REST 工具",
    "repo": "https://github.com/owner/zilt-plugin-github",
    "categories": ["network"],
    "versions": [{
      "version": "0.1.0", "rev": "v0.1.0",
      "checksum": "sha256:<64 hex>",
      "permissions": {"fs": [], "http": ["https://api.github.com/**"]},
      "min_zilt": "0.8.3",
      "sandbox": "optional",
      "description": "..."
    }]
  }]
}
```

v2 校验（稳定错误名）：
- 重复插件名 / 插件内重复版本；
- categories 空项或重复；
- `repo` 缺失/非法；
- `checksum` 必须是 `sha256:` + 恰好 64 位 hex；
- `min_zilt` 必须是严格 `major.minor.patch`（可带 prerelease/build 后缀）；
- `sandbox` 只能是空 / `optional` / `required`；
- `permissions.fs/http` 必须是字符串数组。

- `ZILT_PLUGIN_REGISTRY`：registry 位置（URL 或本地路径）；未设置时用内置占位默认值。
- `ZILT_PLUGIN_REGISTRY_PUBKEY`：配置后**强制验签** `registry.json.sig`
  （ed25519 over registry 字节；hex 或 base64）。未配置时只提示「来源未验证」。
- 相对 `repo` 以 registry 位置为基准解析（本地目录 / URL 路径）。
- `min_zilt` 是**硬门槛**：`plugin add/update` 在当前框架版本不足时直接拒绝。
- registry 里的权限**不自动信任**：安装前打印权限摘要，非空权限需 `--yes`。
- `checksum`（`sha256:<tree_hash>`）在落位前校验，不匹配即拒绝安装。
- `zilt plugin publish <dir>` 完全离线：`repo` 取既有 registry 条目或 `git origin`，
  `rev` 取 `git rev-parse HEAD`，checksum 取树哈希；`--registry` 要求版本严格递增。

## 6.1 沙箱（v0.8.0）

`Config.plugin_sandbox` 三档（默认 `auto`，不破坏现有插件）：

| 模式 | 语义 |
|---|---|
| `off` | legacy 协作模式（仅 ACL），等同 v0.7 |
| `auto` | 平台尽力而为：资源限制 + **可用则** FS/网络隔离；缺依赖降级并记日志 |
| `strict` | 必须完整隔离；平台能力不足 → 拒绝装载（`SandboxUnavailable`），插件状态转 `disabled` |

manifest 可声明 `"sandbox": "required"`：在 `auto` 下按 `strict` 处理（作者要求强隔离）。

| 平台 | auto 实际手段 | strict |
|---|---|---|
| Windows | **Job Object**：16 进程 / 512 MiB 进程内存 / 2 GiB Job 内存 / 随宿主退出 kill（`KILL_ON_JOB_CLOSE`） | **拒绝**（AppContainer 未实装；`SandboxUnavailable`）|
| Linux | **bwrap**（**实测可用**时）：`--die-with-parent --new-session --unshare-pid --unshare-net` + `/usr` 等只读 + 插件目录读写 + `/tmp` `$HOME` 私有 tmpfs | 不可用则拒绝 |
| macOS | **sandbox-exec**（SBPL）：`deny default` + 只读系统目录/插件目录 + `deny network*` | 不可用则拒绝 |

`plugins.status()` 的 `sandboxMode` = `cooperative` / `job` / `bwrap` / `sandbox-exec`（装载期即定，
未启动的插件也如实上报）。bwrap / sandbox-exec 的 argv 包装已在 v0.8.2 修复并真正接入
spawn 路径（此前只检测可用性、未应用包装）。

> **v0.8.4：「存在 ≠ 可用」。** 探测改为真跑一次最小命令——macOS 用生产同款
> SBPL 跑 `/usr/bin/true`，Linux 用 `bwrap --ro-bind / / --unshare-net true`。
> 依据：macOS 15.8 runner 的 `/usr/bin/sandbox-exec` 一带 profile 就 `Abort trap 6`；
> GitHub Ubuntu runner 的 bwrap 建 netns 后配 loopback 失败（`RTM_NEWADDR: Operation
> not permitted`）。两者都会让插件一 spawn 就死，降级 `cooperative` 才是诚实结果。

**验收边界（诚实声明）**：
- Windows `auto` 只有**资源限制**——文件/网络仍可直达；要阻断必须等 AppContainer（0.8.x）。
- Linux `auto` 若 bwrap 存在，插件**直接**读写 scope 外文件、直接 socket 均被 OS 拒绝；
  资源访问必须走 `zilt/fs`/`zilt/http`（stdio 不受影响）。
- CI 的 Ubuntu runner 限制非特权 userns，bwrap 常不可用 → `sandboxMode=cooperative`，
  E2E 断言按实际能力取值（不写死 bwrap）。

## 6.2 运行时权限（v0.8.1）

`Config.plugin_permissions`（默认 `allow`，保持 v0.7 行为；**第三方插件建议 `prompt`**）：

| 策略 | 行为 |
|---|---|
| `allow` | manifest scope 命中即放行（v0.7 语义）|
| `prompt` | 未命中持久化/会话授权 → 发 `pluginEvent{event:"pluginPermissionRequest"}`，**30s 超时按拒绝** |
| `deny` | 只允许已持久化/会话授权的资源 |

环境变量 `ZILT_PLUGIN_PERMISSIONS=allow|prompt|deny` 覆盖策略（headless / CI 无 UI 时兜底）。

前端交互：

```js
window.zilt.on('pluginEvent', async (p) => {
  if (p.event !== 'pluginPermissionRequest') return;
  // p.payload = { id, plugin, kind: 'fs'|'http', resource }
  const allow = await askUser(p.payload);          // 你自己的 UI
  await window.zilt.plugins.permissions.respond(p.payload.id, allow, { remember: true });
});

await window.zilt.plugins.permissions.list();                    // {plugin:{fs:[],http:[]}}
await window.zilt.plugins.permissions.grant('github', 'http', 'https://api.github.com/**');
await window.zilt.plugins.permissions.revoke('github', 'http', 'https://api.github.com/**');
```

- 持久化：`<appData>/plugin-acl.json`（原子替换；`remember:true` 时按资源收敛的 glob 落盘）
- `grant/revoke` 幂等；`list` 返回确定性排序的 JSON
- 授权只影响**代理**（`zilt/fs`/`zilt/http`）；沙箱 `strict` 下插件本来就无法绕过代理
- `plugin update` 的权限 diff 仍按 lock 快照逐条打印（§5.1）

## 6. 已知边界

- **代理仍是协作式边界**（THREAT_MODEL R-8）：v0.8.0 起 `auto` 档会尽力加一层 OS 限制
  （见 §6.1），但只有 `strict` + 平台具备完整隔离时才阻断直接 syscall；`sandboxMode`
  如实上报，不假装"已隔离"
- **HTTP 不再是同步阻塞**：反向 `zilt/http` 进入有界 worker 池（每插件 4 / 全局 16），
  reader 线程只解析帧；单次请求仍受 15s 超时与 8 MiB 体上限约束，慢请求不再顺延同插件
  的后续 MCP 响应
- **macOS**：非 MAS 变量已接入插件宿主（Windows/Linux/macOS 三平台）；MAS App Sandbox
  下子进程策略不允许运行插件（见 MACOS_MAS.md）
- 宿主事件转发目前覆盖主窗口/全局事件（macOS 去重为 window_id=0；Windows/Linux 在
  统一事件发射点 fire-and-forget），高频事件（窗口拖动）可能放大开销
- `permissions.http` 的 glob 是文本匹配（`*` 不跨 `/`），授权范围请优先用 `**` 收窄到路径前缀

## 7. 官方插件与密钥（v0.8.3）

官方插件位于 `plugins/official/`（`zig build` 安装到 `zig-out/plugins/official/`，
不会被自动装载——需要显式加入 `Config.plugins`）：

| 插件 | 能力 | 权限 |
|---|---|---|
| `github` | `searchRepositories` / `getRepository` / `listIssues` | `https://api.github.com/**` |
| `llm` | `chat`（OpenAI 兼容 Chat Completions） | `https://api.openai.com/**` |
| `rss` | `fetchFeed`（RSS 2.0 / Atom） | `https://**` |
| `backup` | `createBackup` / `listBackups`（appData JSON 归档） | `appData/**` |

- 全部为无外部依赖的 Node MCP 插件，网络/文件只走 `zilt/http` / `zilt/fs`；
  `scripts/test-official-plugins.mjs` 用 mock host 做命令面与鉴权头断言。
- **密钥只从环境变量读取**：`GITHUB_TOKEN`、`ZILT_LLM_API_KEY`（可选
  `ZILT_LLM_MODEL` / `ZILT_LLM_BASE_URL`）。设置文件不是 secret store；插件也不会把
  密钥写入日志或返回结果。
- 自定义 LLM base URL 需要同步修改 manifest 的 http 权限（代理按完整 URL 做 glob 校验）。
