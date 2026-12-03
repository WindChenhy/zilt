# v0.7.7–v0.8 路线设计：插件分发、运行时与平台 2.0

> 制定：2026-12-01。基线：**v0.7.6**（tag `v0.7.6` → `468c511`，Release Latest）。
> 定位：v0.7 插件线的**分发/运维/运行时收口**（v0.7.7–v0.7.8），以及 v0.8「插件平台 2.0」。
> 对标：**Wails v3.1.0（2026-11-01）+ v3.2.0-nightly（2026-11-23）**、**Tauri 2.13.0（2026-11-28）**。
> 用户拍板（2026-12-01）：v0.8 主轴 = **插件平台 2.0**；移动端不进入 v0.8，留 v0.9/1.x。
> 状态：v0.8.0 / v0.8.1 已实施；v0.8.2–v0.8.4 实施细化已于 2026-12-02 用户确认，待实现；切片实施前允许按实测微调。

---

## 0. 现状与差距

### 0.1 已有能力（v0.7.6）

| 面 | 实现 | 证据 |
|---|---|---|
| manifest | `zilt-plugin.json` 解析/校验（未知字段拒绝、provides 命令/事件面、权限声明） | `src/zilt/plugin_manifest.zig` |
| 宿主 | 进程外 MCP stdio；懒启动、空闲回收、握手超时、SIGTERM→SIGKILL | `src/zilt/plugin_host.zig` |
| ACL | 三层（装载校验 / `deny_commands` 拦截 / 路由白名单） | `plugin_host.zig`、`security.zig` |
| 宿主代理 | `zilt/fs`（scope/逃逸/manifest glob/32 MiB）、`zilt/http`（http(s)/URL glob/8 MiB/15s/重定向关） | `plugin_host.zig` §代理；三平台 backend |
| 事件 | 插件 `zilt/plugin-event` → JS `pluginEvent`；宿主事件按 `subscribes` 转发 | 三平台 backend |
| 工具链 | `zilt plugin new/add/check`；git-based 安装；Node 模板 | `src/tools/plugin_cli.zig` |
| 文档 | PLUGINS.md / THREAT_MODEL B8 / ADR | `docs/PLUGINS.md`、`docs/THREAT_MODEL.md` |

### 0.2 剩余缺口

| 缺口 | 现状 | 影响 |
|---|---|---|
| 生命周期 CLI | 只有 `new/add/check`；无 `list/update/remove` | 插件装完不可运维 |
| 完整性 | 无 lockfile；git clone 后无树哈希/权限快照 | 供应链不可复现、权限变更不可审计 |
| 分发索引 | 无 registry；只能手输 owner/repo | 发现成本高，生态冷启动 |
| 异步代理 | `zilt/http` 在 reader 线程同步执行，后续 MCP 响应顺延（PLUGINS.md §4.1 已知限制） | 慢 HTTP 拖垮同插件所有命令 |
| 流式 | 请求/响应整体缓冲；fs 读写整体 base64 | 大文件/长响应内存峰值高 |
| 监督 | 无崩溃检测/退避重启；插件 stderr 混在 `zilt.log` | 插件挂了只能等下次调用失败 |
| 类型 | 插件命令/事件无 TS 类型；manifest 无输入/输出 schema | 前端调用靠手写字符串 |
| 开发回路 | 无 `plugin dev/test`；改代码需重启应用 | 插件开发体验差 |
| 隔离 | 协作式边界（R-8）；插件可直接 syscall 绕过代理 | 第三方插件不可信时无强制力 |
| 权限 UX | 只有装载期拒绝；无运行时授权/持久化/更新 diff | 用户无法按需授权 |
| 贡献面 | 插件只能暴露命令/事件；不能注册菜单/设置 | 插件无法像 Tauri 插件那样融入宿主 UI |

### 0.3 对标结论（2026-12-01）

| 维度 | Zilt v0.7.6 | Wails v3.1/3.2n | Tauri 2.13 | 判定 |
|---|---|---|---|---|
| 桌面 API | 窗口/WebView/系统集成全，领先项多 | 稳定，补托盘/DPI 细节 | 稳定，补 profile/托盘/媒体 | 持平或领先 |
| 插件架构 | 进程外 MCP + 宿主代理 + 双向事件 | 非主线 | 官方插件集 + permissions | 架构更安全，生态落后 |
| 插件分发/运维 | `new/add/check` | — | `tauri add` + plugins-workspace | 明显落后 |
| 插件隔离 | 协作式边界 | — | 进程内 capability，非 OS 沙箱 | 做沙箱可领先 |
| WebView 深度 | partition/incognito；Linux 媒体依赖宿主 GStreamer | — | `profileIdentifier`、`asset://` 自包含媒体 | 小-中缺口 |
| 移动端 | 无 | iOS 仅 PoC | iOS/Android stable | 最大结构缺口（本轮不做） |
| 成熟度/审计 | 0.7.6，内部自查 | 3.1 stable | 2.13 stable + 外审 | 落后（v0.9 候选） |

**结论**：v0.8 不追移动端；先把 v0.7 的插件投资变成**可分发、可运维、可信任、可贡献**的平台。移动端与 WebView 深度列 v0.9/1.x 候选。

### 0.4 设计原则

1. **一个版本一个主题**：0.7.7 分发/运维，0.7.8 运行时/类型，v0.8 平台 2.0。
2. **向后兼容优先**：现有 demo/pilot 插件与 manifest 不改即可运行；新能力全部 opt-in。
3. **安全默认渐进**：v0.8 沙箱默认 `auto`（资源限制 + 可用则强隔离），`strict` 显式开启；不假装“已隔离”。
4. **零托管**：registry 仍是静态 JSON + git；不做托管市场。
5. **平台差异显式文档化**：Windows AppContainer、Linux bwrap、macOS sandbox-exec 的可用性与降级逐条记录。

---

## 1. v0.7.7 — 插件分发与运维（0.7 线收口 I）

> 目标：让插件“装得上、查得到、升级可控、崩了能看见”。

### 1.1 生命周期 CLI + lockfile

新增 `zilt plugin list/update/remove/verify`：

| 命令 | 行为 |
|---|---|
| `plugin list [--json]` | 扫描 `plugins/*/zilt-plugin.json` + lockfile；输出 name/version/platforms/commands/permissions/dir |
| `plugin update <name\|--all> [--rev <rev>] [--yes]` | 重新解析 git rev → 比对 manifest 权限 → 打印 diff → 落位 → 更新 lock |
| `plugin remove <name>` | 删除插件目录 + lock 条目；默认拒绝删除 `Config.plugins` 仍引用的插件（grep 应用源码），`--force` 跳过 |
| `plugin verify [--json]` | 重算树哈希/清单哈希，比对 lock；权限漂移、文件篡改、缺文件均失败 |

**`plugins.lock.json`（项目根）**：

```json
{
  "version": 1,
  "plugins": {
    "demo": {
      "dir": "plugins/demo",
      "source": "https://github.com/owner/zilt-plugin-demo",
      "rev": "abc1234",
      "manifest_sha256": "…",
      "tree_sha256": "…",
      "permissions": { "fs": ["appData/**"], "http": ["https://api.example.com/**"] },
      "installed_at": "2026-12-01T00:00:00Z"
    }
  }
}
```

**树哈希规范**（防跨平台漂移）：

- 相对路径按字节序排序，统一 `/` 分隔；
- 排除 `.git/`、`node_modules/`（如声明）、lockfile 自身；
- 符号链接拒绝（或记录链接目标字符串，二选一，实施前定）；
- 文件内容 sha256 后拼接 `path\0hash\0` 再 sha256。

### 1.2 静态 registry v1

零托管：registry 是一个 git 仓库里的 `registry.json`（可 GitHub Pages / raw 托管）。

```json
{
  "version": 1,
  "updated_at": "2026-12-01T00:00:00Z",
  "plugins": [
    {
      "name": "github",
      "description": "GitHub REST 工具",
      "repo": "https://github.com/owner/zilt-plugin-github",
      "categories": ["network"],
      "versions": [
        {
          "version": "0.1.0",
          "rev": "v0.1.0",
          "checksum": "sha256:…",
          "permissions": { "fs": [], "http": ["https://api.github.com/**"] }
        }
      ]
    }
  ]
}
```

- `ZILT_PLUGIN_REGISTRY` 覆盖默认 URL；支持本地文件路径（离线/CI）。
- `plugin search <kw>` / `plugin info <name>` / `plugin add <name>[@version]`。
- **可选签名**：`registry.json.sig` = ed25519(registry 字节)；配置了 `ZILT_PLUGIN_REGISTRY_PUBKEY` 时强制验签，否则仅提示未验证。
- 不自动信任 registry 里的权限；安装前打印权限摘要，`--yes` 跳过确认。

### 1.3 宿主监督、日志与状态

| 项 | 设计 |
|---|---|
| 崩溃检测 | reader 线程/子进程退出即判定；区分正常退出、信号、超时 |
| 退避重启 | 1s / 2s / 4s；5 分钟窗口内最多 3 次；超限 `disabled` |
| 事件 | `pluginCrashed {name, code, signal}`、`pluginRestarted {name, attempt}`、`pluginDisabled {name, reason}` |
| 禁用语义 | 后续调用返回 `Unavailable`；应用重启或 `plugins.restart(name)` 恢复 |
| 日志 | `<appData>/plugins/<name>.log`，4 MiB × 3 轮转；stderr 行保留 `[plugin:<name>]` 前缀 |
| CLI | `zilt plugin logs <name> [-f] [--json]`（按项目 `app_id` 解析 appData） |
| 运行时 | `window.zilt.plugins.status()` → `[{name, state, pid, restarts, lastError, sandboxMode, inflight}]` |
| 状态文件 | `<appData>/plugins/state.json`（供 CLI `plugin status --json` 读取；写入原子替换） |

### 1.4 切片与验收

| 切片 | 交付 | 验收 |
|---|---|---|
| 0.7.7-a | `list/update/remove/verify` + lockfile + 树哈希 | 安装→篡改→verify 失败；update 权限变化需 `--yes`；`--json` 可解析；三平台单测 |
| 0.7.7-b | registry v1 + `search/info/add` + 可选 ed25519 验签 | 本地 registry 离线安装；签名错误拒绝；从 registry 安装→lock 校验通过；CI E2E |
| 0.7.7-c | 监督/退避/禁用 + 每插件日志 + `plugins.status()` | kill 插件进程→自动重启；连续 kill→禁用+事件；日志含 stderr；状态 JSON 字段稳定 |
| 0.7.7-d | PLUGINS.md / THREAT_MODEL B8 回填；CI 插件 E2E | 三平台 CI 绿；文档与实现一致；demo/pilot 零改动 |

### 1.5 不做（v0.7.7）

- 不做托管市场/账号体系；registry 仍是静态 JSON。
- 不做静默自动升级；`update` 必须显式执行。
- 不改变现有 manifest 必填字段与 ACL 语义。

---

## 2. v0.7.8 — 插件运行时与类型（0.7 线收口 II）

> 目标：解决 PLUGINS.md §4.1 的“同步阻塞”限制，并让前端拿到插件类型。

### 2.1 反向代理异步化 + 流式

**线程模型**：

- Host reader 线程只负责解析行、分发 MCP 请求/通知；`zilt/fs`/`zilt/http` 的反向请求投入**有界 worker 池**。
- 每插件并发上限 4，全局 16；队列满返回 `Busy`（新错误名）而不是阻塞。
- 所有写插件 stdin 的响应/通知经同一把写锁；保证单行、不交错。
- 旧同步语义对外不变：插件侧仍是 `await` 一次请求；但宿主不再阻塞后续 MCP 响应。

**流式协议（opt-in）**：

```json
{"jsonrpc":"2.0","id":101,"method":"zilt/http",
 "params":{"method":"GET","url":"https://api.example.com/big","stream":true}}

{"jsonrpc":"2.0","method":"zilt/proxy-chunk",
 "params":{"id":101,"kind":"http","seq":0,"data_b64":"…"}}

{"jsonrpc":"2.0","id":101,"result":{"status":200,"len":123456}}
```

- `zilt/fs` 增加 `offset` / `len` / `append` / `stream`；流式读复用 `zilt/proxy-chunk`。
- 取消：`{"method":"zilt/cancel","params":{"id":101}}` → 平台 HTTP 句柄中止 → 原请求返回 `Cancelled`。
- 新错误名：`Cancelled`、`Busy`；统一 `-32010` 帧。

**平台适配**：

| 平台 | 异步/取消 | 流式 |
|---|---|---|
| Windows | WinHTTP 异步回调（或 worker 线程 + `WinHttpCloseHandle` 中止） | `on_chunk` 累积改为逐块回调 |
| Linux | libsoup3 异步或 worker + `GCancellable` | `soup_session_send_async` 流式读 |
| macOS | `NSURLSession` dataTask + `NSURLSessionTask cancel`（替代 deprecated `NSURLConnection` 同步） | delegate 逐块回调 |

> 实现顺序：先 worker 池化（不改平台传输）→ 再加取消 → 最后流式；每一步保持旧请求形状兼容。

### 2.2 插件类型化绑定

manifest 的 `provides.commands/events` 支持**字符串或对象**（向后兼容）：

```json
"provides": {
  "commands": [
    "ping",
    {
      "name": "echo",
      "input": { "type": "object", "properties": { "msg": { "type": "string" } }, "required": ["msg"] },
      "output": { "type": "object", "properties": { "ok": { "type": "boolean" } } }
    }
  ],
  "events": [
    "demoEvent",
    { "name": "progress", "payload": { "type": "object", "properties": { "pct": { "type": "number" } } } }
  ]
}
```

- codegen 生成 `frontend/bindings/plugins/<name>.ts` + `index.ts`：
  - 命令函数：`echo(args: { msg: string }): Promise<{ ok: boolean }>`；
  - 事件名联合 `PluginEventName`；
  - 无 schema 的条目退化为 `unknown` / `string`，不阻塞。
- 支持的 JSON Schema 子集：`object/properties/required`、`string`、`number/integer`、`boolean`、`array/items`、`enum`、`nullable`（映射 `| null`）；未识别关键字忽略并记警告。
- 确定性：插件名、命令名、属性名排序；同一 manifest 生成字节一致（单测锁定）。

### 2.3 插件开发/测试回路

| 命令 | 行为 |
|---|---|
| `zilt plugin dev <dir> [--call name=json] [--json]` | 独立 MCP 宿主：initialize → tools/list → 可选调用；watch manifest/入口文件，变更后重新握手；终端打印结果与 stderr |
| `zilt plugin test <dir>` | 读取 `zilt-plugin.test.json`（calls + expect），跑握手/tools/list/调用；失败 exit 1，CI 可消费 |

`zilt-plugin.test.json` 示例：

```json
{
  "calls": [
    { "name": "hello", "arguments": { "name": "zilt" }, "expect": { "text": "Hello, zilt!" } },
    { "name": "hostFs", "arguments": { "op": "stat", "scope": "appData", "path": "x" }, "expectError": "NotFound" }
  ]
}
```

### 2.4 切片与验收

| 切片 | 交付 | 验收 |
|---|---|---|
| 0.7.8-a | worker 池 + 写锁 + `Busy`；`zilt/cancel`；http/fs 流式 opt-in | 两个并发 http 期间 `tools/call` 不被阻塞；大响应分块内存可控；cancel 生效；旧请求形状兼容 |
| 0.7.8-b | manifest 命令/事件 schema + 插件 TS codegen | `tsc --strict` 0 错；旧 manifest 不破坏；生成确定性；`zig build gen` 集成 |
| 0.7.8-c | `plugin dev` / `plugin test` + 示例测试文件 | 改文件自动重握手；失败 exit 1；CI 可消费 |
| 0.7.8-d | 回归/文档：PLUGINS.md §3/§4、THREAT_MODEL、ROADMAP | 三平台单测/冒烟绿；demo/pilot 零改动 |

### 2.5 不做（v0.7.8）

- 不做 WASM 插件运行时。
- 不做运行中热替换进程（只重启）。
- 不强制所有插件改 schema；无 schema 仍可用。

---

## 3. v0.8 — 插件平台 2.0

> 主轴：**信任（沙箱/权限）+ 贡献面（菜单/设置）+ 生态（registry v2/官方插件）**。
> 非目标：移动端、托管市场、WASM、任意第三方 UI 渲染。

### 3.0 目标 / 非目标

**目标**

1. 把 R-8 从“协作式边界”推进到“可选的 OS 级强制隔离”，并如实标注能力差异。
2. 提供运行时权限授权与持久化，让第三方插件可按需扩权、可撤销、可审计。
3. 让插件能注册菜单项与设置 schema，融入宿主而不引入任意 UI。
4. 让 registry 可签名、可分类、可多版本；官方参考插件只用 `fs/http` 代理。
5. 收口文档、示例与 CI，为 v0.9/1.0 的 API 冻结做准备。

**非目标**

- 不进入移动端（v0.9/1.x 开题）。
- 不做托管插件市场、账号、付费、评分。
- 不做 WASM/容器级插件运行时。
- 不默认 `strict`（避免破坏现有插件）；不做 MAS 插件（App Sandbox 限制维持）。
- 不提供插件任意 HTML/WebView UI；只提供 schema + API，由应用自渲染。

### 3.1 沙箱基础（0.8.0）

**配置与 manifest**

```zig
// Config
plugin_sandbox: enum { off, auto, strict } = .auto,
```

```json
// zilt-plugin.json
"sandbox": "optional"   // optional | required
```

- `off`：legacy 协作模式（仅 ACL）。
- `auto`：平台尽力而为——资源限制 + 可用则 FS/网络隔离；缺依赖时降级并记日志。
- `strict`：必须完整隔离；平台能力不足则拒绝装载（`SandboxUnavailable`）。
- `sandbox: "required"` 的插件在 `auto` 下按 `strict` 处理。

**平台映射**

| 平台 | auto | strict | 说明 |
|---|---|---|---|
| Windows | Job Object：内存上限、活动进程数、随宿主退出 kill | AppContainer：每插件 profile，读/执行插件目录 + Node 目录；无 capability → 无网络、无 loopback；继承 stdio 管道 | AppContainer 在 0.8.0 标 **experimental**；Job Object 为 GA |
| Linux | bwrap（存在时）：`--die-with-parent --new-session --unshare-pid --unshare-net`，ro-bind `/usr` `/lib*` 与插件目录，tmpfs `/tmp`/`$HOME` | 同左；bwrap 缺失则拒载 | 需实测 Node 在 bwrap 内的动态库/临时目录 |
| macOS | sandbox-exec（SBPL）：deny default，allow 插件目录/系统库读、tmp 写、入口执行，deny network | 同左；`sandbox-exec` 缺失/被禁则拒载 | `sandbox-exec` 已 deprecated，文档标注；MAS 不运行插件 |

**语义**

- `strict` 下插件**直接**读写 scope 外文件、直接 socket 一律被 OS 拒绝；资源访问必须走 `zilt/fs` / `zilt/http` 代理（stdio 不受影响）。
- `auto` 下若只能做 Job Object（Windows）或 bwrap 不可用（Linux），`plugins.status().sandboxMode` 如实返回 `job` / `cooperative`。
- 插件进程崩溃/退出由 Job Object / `--die-with-parent` 兜底，不残留孤儿进程。

**验收探针**

1. 插件直接 `fs.readFile($HOME/... )` → 拒绝；`net.connect(127.0.0.1)` → 拒绝。
2. 同插件经 `zilt/fs` 读 `appData/**` → 成功；经 `zilt/http` 访问命中 glob 的 URL → 成功。
3. `strict` 且平台不支持 → 装载失败，事件/日志含 `SandboxUnavailable`。
4. 三平台 demo/pilot 在 `auto` 下零改动通过。

### 3.2 权限 v2 + 运行时授权（0.8.1）

- 配置 `plugin_permissions: enum { allow, prompt, deny } = .allow`（保持 v0.7 行为；文档推荐第三方用 `prompt`）。
- `prompt` 下，代理请求未被持久化授权覆盖时：

```json
// 宿主 → 前端
{"event":"pluginPermissionRequest","payload":{
  "id": 7, "plugin": "github", "kind": "http",
  "resource": "https://api.github.com/**", "detail": {"url": "https://api.github.com/user"}
}}
```

```js
await window.zilt.plugins.permissions.respond(7, true, { remember: true })
```

- 前端响应前，原代理请求挂起（30s 超时 → `ScopeDenied`）。
- 持久化 `<appData>/plugin-acl.json`：`{ "github": { "fs": ["..."], "http": ["..."] } }`。
- `window.zilt.plugins.permissions.list/grant/revoke(plugin, kind, pattern)`。
- `plugin update` 权限 diff：新增/删除 scope 逐条打印；lock 记录快照。
- 更新/安装时权限变化默认需 `--yes`；CI 用 `ZILT_PLUGIN_PERMISSIONS=allow`。

**验收**：prompt 拒绝 → `ScopeDenied`；允许+remember → 重启后仍生效；revoke → 下次请求重新询问/拒绝；headless 无 UI 时按策略降级。

### 3.3 贡献面：菜单与设置（0.8.2）

manifest 新增 `contributes`（均可选）：

```json
"contributes": {
  "menus": [
    { "location": "app", "id": "github.sync", "label": "GitHub: Sync", "command": "sync", "accel": "Ctrl+Shift+G" }
  ],
  "settings": {
    "type": "object",
    "properties": {
      "token": { "type": "string", "description": "GitHub token" },
      "interval": { "type": "integer", "default": 15 }
    },
    "required": ["token"]
  }
}
```

- `menus.location`：`app` / `tray`；宿主装载插件时注册菜单项，点击直接路由到 `插件名.command`。
- `settings`：宿主暴露 `window.zilt.plugins.settings(name)` → `{ schema, values }`；
  `plugins.setSetting(name, key, value)`；插件经反向 `zilt/settings`（`op: get/set/all`）读取。
- 存储：`<appData>/plugins/<name>/settings.json`；宿主按 schema 子集校验。
- 不提供插件任意 UI；应用可用 schema 自渲染设置页（demo 增加示例）。
- **验收**：菜单项点击→插件命令回环；设置写入→插件读取；schema 可枚举；无菜单权限的插件不受影响。

### 3.4 registry v2 + 官方插件（0.8.3）

- registry v2 增：`categories`、多版本、`checksum`、`min_zilt`、`sandbox` 提示；detached 签名。
- `zilt plugin publish <dir>`：校验 manifest/lock、版本递增、检查命令/事件 schema、生成待提交的 registry 条目建议；不接触远端。
- 官方参考插件（**只用 fs/http**，避免引入 process/TCP 代理）：
  - `zilt-plugin-github`（REST）
  - `zilt-plugin-llm`（OpenAI 兼容 HTTP）
  - `zilt-plugin-rss`（RSS/Atom 拉取）
  - `zilt-plugin-backup`（`zilt/fs` 备份）
- 模板 `zilt plugin new` 增加 `--with-settings` / `--with-menu` 示例。

**验收**：`search/install/update` 全链；签名 registry 验签；官方插件在三平台 `auto` 下 E2E；`publish` 校验失败 exit 1。

### 3.5 DX 与文档（0.8.4）

- `docs/PLUGIN_API.md`：manifest v2、反向代理 v2、权限、贡献面、沙箱矩阵。
- 生成式 API 参考：从 manifest schema + Zig pub 声明生成 markdown（静态文件，不建站）。
- 示例：`plugins/official/*` 4 个；`plugins/demo` 升级为 v2 示例。
- CI：插件工具链/协议/沙箱/权限/菜单/设置 E2E 全量；三平台矩阵。
- 为 v0.9 准备：API 冻结/弃用策略草案、外审清单（不执行）。

### 3.6 v0.8 切片与验收

| 切片 | 交付 | 验收 |
|---|---|---|
| 0.8.0 | 沙箱三平台（Job Object、bwrap、sandbox-exec）+ 模式/降级/状态 | 直接 FS/网络拒绝探针；代理仍可用；strict 缺依赖拒载；三平台 E2E |
| 0.8.1 | 权限 v2 + prompt/remember/revoke + 持久化 + update diff | 拒绝/允许/重启持久化；revoke 生效；headless 策略；CI 可消费 |
| 0.8.2 | `contributes.menus` + `contributes.settings` + `zilt/settings` | 菜单回环；设置读写；schema 枚举；demo 示例 |
| 0.8.3 | registry v2 + 官方插件 4 个 + `plugin publish` | 搜索/安装/升级/验签；官方插件 E2E；发布校验 |
| 0.8.4 | 文档/示例/CI 收口 + 1.0 准备清单 | 三平台 CI 绿；文档齐全；零回归 |

### 3.7 v0.8.2–v0.8.4 实施细化（2026-12-02 用户确认）

> 基线：v0.8.1（`357f870`）。本节是 §3.3–§3.6 的实施补充，不改变既有目标；如与上文冲突，以本节为准。
> 发布边界：实现到 v0.8.4，逐阶段升版本；**不打 tag、不 push、不发 Release**。

#### 3.7.1 已核实的前置缺陷

| 缺陷 | 证据 | 修复 |
|---|---|---|
| `keepManifest` 未复制 `sandbox`，导致 `sandbox: "required"` 装载后丢失 | `src/zilt/plugin_host.zig:690-722` | 保留完整 manifest，并补装载回归测试 |
| `wrapArgv` 已生成 bwrap/sandbox-exec 包装，但 `Host.start` 未调用，Linux/macOS 实际未按报告模式隔离 | `src/zilt/plugin_sandbox.zig:132-183`、`src/zilt/plugin_host.zig:904-927` | spawn 前应用 `wrapArgv`，补 argv/启动路径测试；Windows Job Object 逻辑保持 |

#### 3.7.2 总体架构

采用 **Host 中心化扩展**：

1. `plugin_manifest.zig` 统一解析 `contributes.menus/settings`，严格校验菜单 location/id/command/accel 与设置 schema 子集。
2. 新增 `plugin_settings.zig`，统一负责 `<appData>/plugins/<name>/settings.json` 的读取、默认值合并、schema 校验、原子写入与大小限制。
3. `plugin_host.zig` 完整保留 manifest，统一管理菜单注册/注销与设置 RPC；反向 `zilt/settings` 与 fs/http 共用 reader、并发上限和 stdin 写锁。
4. Windows/Linux/macOS 后端只实现原生菜单注册、重建与点击路由；点击统一进入 `Host.invoke("插件名.命令")`，不直接阻塞 UI 线程。headless 提供设置 API，不注册原生菜单。
5. registry 在现有模块上演进，不另起平行实现；四套 `plugins` runtime API 统一复用 Host 能力。

#### 3.7.3 v0.8.2 接口与语义

**菜单**

- `contributes.menus[]` 字段：`location`（`app` / `tray`）、`id`、`label`、`command`、可选 `accel`。
- 装载时注册，禁用/卸载时注销；内部 id 为 `plugin:<name>:<id>`，避免与宿主菜单冲突。
- Windows/Linux 增加动态 app menu 重建；macOS 新建动态 app menu 模型；三平台 tray 均接入原生菜单。
- 菜单点击走与 IPC 相同的插件 dispatch 路径；平台 smoke 探针程序化触发菜单 action，断言插件命令回环。

**设置**

- `window.zilt.plugins.settings(name)` → `{schema, values}`。
- `window.zilt.plugins.setSetting(name,key,value)` → 更新后的值。
- 反向 `zilt/settings`：`get` → `{value}`；`set` → `{value}`；`all` → `{values}`。
- schema 子集：`object/properties/required`、`string`、`integer`、`number`、`boolean`、`array/items`、`enum`、`nullable`、`default`；未知 type、未知设置 key、越界值返回结构化错误。
- 默认值在读取时合并，不强制落盘；写入原子替换，文件大小设上限。
- `settings.json` 不是 secret store；官方 LLM 插件的 API key 从环境变量读取，不写入设置文件。

#### 3.7.4 v0.8.3 registry 与官方插件

- registry 兼容读取 v1/v2，新产出统一为 v2；校验 categories、多版本、checksum、min_zilt、sandbox 与 semver，拒绝重复版本和非法摘要。
- `search/info` 展示分类、最低 Zilt 版本与沙箱提示；`add/update` 重新解析 registry 元数据并校验 checksum。
- `min_zilt` 为硬性兼容门槛；`sandbox` 为安装前提示。相对 `repo` 路径以 registry 文件所在目录解析。
- `zilt plugin publish <dir> [--out <file>] [--registry <path>]`：校验 manifest、入口、schema、权限与树哈希，生成 v2 条目；不自动改 manifest、不接触远端；同一 registry 中版本必须递增，重复版本拒绝。
- 官方插件位于 `plugins/official/{github,llm,rss,backup}`，每个都是无外部依赖的独立 Node MCP 插件，只使用 `zilt/http` 或 `zilt/fs`。
- 递归发现 `plugins/official/*`，接入 TS 生成、CLI 扫描和 CI；默认示例应用仍只装载 demo/pilot。

#### 3.7.5 v0.8.4 文档、示例与 CI

- 新增 `docs/PLUGIN_API.md`，覆盖 manifest v2、反向代理、权限、菜单/设置、沙箱矩阵、registry v2 与 publish。
- API 文档为 checked-in 静态文件，由 Zig 侧生成器从 manifest 类型、协议/API 声明与官方 manifest 示例生成；CI 检查无漂移。
- 同步更新 `docs/PLUGINS.md`、README、ROADMAP、THREAT_MODEL/SECURITY_CHECKLIST，清理“HTTP 同步、尚无沙箱”等旧描述。
- demo 升级为 v2 示例：命令/事件 schema、app/tray 菜单、设置 schema 与插件读取设置回环；`plugin new` 增加 `--with-settings` / `--with-menu`。
- 新增跨平台 `plugin-v2-e2e.mjs`，覆盖 registry v2、publish、官方插件 mock-host 与 settings RPC；三平台均运行。
- 现有 Linux plugin lifecycle E2E 扩展菜单/设置/registry v2；Windows/macOS smoke 增加平台菜单动作探针；macOS workflow 路径过滤纳入 `plugins/**`、`scripts/**`、`frontend/**`。
- 按 0.8.2 → 0.8.3 → 0.8.4 逐阶段升版本，最终 `src/project.zig` 与 `build.zig.zon` 为 `0.8.4`。
- 补充 v0.9 API 冻结/弃用策略草案与外审清单，仅文档，不执行外审。

#### 3.7.6 验收与未决项

- Windows 本地执行：`zig build test`、`zig build`、`zig build gen`、插件 TS 检查、plugin-v2 E2E、文档生成检查。
- Linux/macOS 执行可用的交叉编译/静态检查；原生菜单与三平台 CI 在推送后验证，未本地执行项明确记录。
- 无剩余阻塞决策；tag/push/Release 不在本次范围。

---

## 4. 协议与 manifest 变更

### 4.1 manifest v2（向后兼容）

| 字段 | v0.7.6 | v0.7.7/0.7.8 | v0.8 |
|---|---|---|---|
| `provides.commands` | `string[]` | `(string \| {name,input?,output?})[]` | 同左 |
| `provides.events` | `string[]` | `(string \| {name,payload?})[]` | 同左 |
| `sandbox` | — | — | `optional` / `required` |
| `contributes.menus` | — | — | 数组 |
| `contributes.settings` | — | — | JSON Schema 子集 |

规则：未知字段继续拒绝；旧 manifest 不改即可加载；schema 仅影响类型生成，不影响运行。

### 4.2 反向代理 v2

| 能力 | v0.7.6 | v0.7.8 | v0.8 |
|---|---|---|---|
| 执行 | reader 线程同步 | worker 池异步 | 同左 |
| 并发 | 1 | 每插件 4 / 全局 16 | 可配置 |
| 取消 | — | `zilt/cancel` | 同左 |
| 流式 | — | `stream:true` + `zilt/proxy-chunk` | fs/http 全支持 |
| 错误 | 15 个名称 | +`Cancelled`/`Busy` | +`SandboxUnavailable` |
| 权限 | manifest glob | 同左 | +运行时 prompt/持久化 |

### 4.3 兼容性

- 旧插件无需改：不同步 `stream`/schema 时行为与 v0.7.6 一致（但宿主内部不再阻塞）。
- `strict` 是破坏性模式：依赖直接 FS/网络的插件必须迁移到代理；文档提供迁移清单。
- lockfile/registry 是新增文件，不改变现有 `zilt plugin add` 的落位。

---

## 5. 风险

| 编号 | 风险 | 缓解 |
|---|---|---|
| R-0.7.7a | 树哈希跨平台漂移（换行/符号链接/大小写） | 规范写死：`/` 分隔、字节序、排除 `.git`、拒绝符号链接；三平台单测 |
| R-0.7.7b | registry 信任 | 默认仅提示；配置公钥后强制验签；git 仓库仍是事实源 |
| R-0.7.7c | 重启风暴 | 指数退避 + 窗口内上限 + disabled；事件可观测 |
| R-0.7.8a | 异步写交错 | 单写锁 + 单行原子写；并发压测 |
| R-0.7.8b | 流式协议复杂 | `stream` opt-in；先 HTTP 后 FS；旧形状不变 |
| R-0.7.8c | schema 子集膨胀 | 只支持列出的关键字；未识别忽略；不追求完整 JSON Schema |
| R-0.8a | 沙箱平台差异 | `auto` 降级 + `strict` 拒载；`sandboxMode` 如实上报；三平台 CI |
| R-0.8b | Node 在 AppContainer/bwrap 内缺依赖 | 最小授权（插件目录 + Node + 系统库）；先 `auto`/Job，再 AppContainer experimental |
| R-0.8c | 权限 prompt 无 UI（headless） | 策略 `allow/deny` 兜底；CI 环境变量；超时拒绝 |
| R-0.8d | 贡献面平台差异 | 先 app 菜单；tray 菜单按平台能力注册，缺失降级 |
| R-0.8e | 生态冷启动 | 官方插件限定 fs/http；不追求数量；文档/模板先行 |
| R-0.8f | `strict` 破坏现有插件 | 默认 `auto`；迁移指南；demo/pilot 双模式测试 |

---

## 6. 决策与待确认

| 编号 | 事项 | 建议 |
|---|---|---|
| D-0.7.7-1 | lockfile 位置 | 项目根 `plugins.lock.json`（便于多目录/自定义 dir） |
| D-0.7.7-2 | registry 签名 | 配公钥则强制；否则警告；不阻塞本地开发 |
| D-0.7.8-1 | manifest schema 形态 | 命令/事件数组元素 union（旧字符串兼容），不新增平行字段 |
| D-0.8-1 | 沙箱默认 | `auto`；`strict` opt-in；manifest `required` 可强制 |
| D-0.8-2 | Windows AppContainer | 0.8.0 标 experimental；Job Object 先 GA；稳定后转正 |
| D-0.8-3 | 权限默认 | 保持 `allow`；文档推荐第三方 `prompt`；v0.9 再评估默认值 |
| D-0.8-4 | 官方插件清单 | GitHub / LLM / RSS / Backup 四个，全部只用 fs/http |
| D-0.8-5 | 移动端 | 不进入 v0.8；v0.9 或 1.x 单独立项（iOS-first） |

---

## 7. 全局验收链

1. 三平台 `zig build test` 0 失败 0 泄漏；`zig build` 全绿。
2. GUI 冒烟新增插件检查：安装/校验、崩溃重启、异步流式、沙箱拒绝/代理放行、权限 prompt、菜单/设置。
3. CI：Windows（含 ARM64 原生）、Linux GTK4 + GTK3、macOS arm64 + x86_64；插件 E2E 至少三平台各一份。
4. 文档：PLUGINS.md、THREAT_MODEL B8/R-8、ROADMAP、README、PLUGIN_API.md 与实现同步。
5. 版本：0.7.7 / 0.7.8 / 0.8.x 逐切片升版本；是否打 tag/发 Release 由用户明确指示。
6. 零回归：现有 demo/pilot 在 `auto` 下不改代码通过；`strict` 的差异逐条文档化。

---

## 8. 明确不做（v0.7.7–v0.8）

- 移动端 iOS/Android（v0.9/1.x）。
- 托管插件市场/账号/付费/评分。
- WASM 或容器级插件运行时。
- 插件任意 HTML/WebView UI 渲染。
- 默认 `strict` 沙箱；MAS 下运行插件。
- 重排已稳定的 IPC/ACL/更新核心；无关重构。

---

## 9. 参考

- [ROADMAP.md](ROADMAP.md)（v0.7.x 交付台账）
- [PLUGINS.md](PLUGINS.md)（插件开发指南与 v0.7.6 限制）
- [THREAT_MODEL.md](THREAT_MODEL.md)（B8 / R-8）
- [ADR_v0.7_plugin_loading.md](ADR_v0.7_plugin_loading.md)
- [DESIGN_v0.7_plugins.md](DESIGN_v0.7_plugins.md)
- [DESIGN_v0.7.6_plugin_security.md](DESIGN_v0.7.6_plugin_security.md)
- Wails Changelog：https://wails.io/changelog/
- Tauri 2.13.0 Release：https://github.com/tauri-apps/tauri/releases/tag/tauri-v2.13.0
