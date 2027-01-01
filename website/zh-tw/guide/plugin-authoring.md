# 制作与导入插件

从零生成一个插件、在本地调试与测试、把它接入宿主应用，以及导入 registry / Git / 仓库里的现成插件。

本页是 [插件体系](/zh-tw/guide/plugins) 的实操续篇：插件体系讲运行模型、manifest、宿主挂载与前端管理 API；本页讲「怎么写出来、怎么跑起来、怎么装进项目、怎么发出去」。官方现成插件见 [官方插件目录](/zh-tw/guide/official-plugins)。

## 1. 先选一种插件形态

进程外插件统一走 **MCP stdio 行协议**（一行一条 JSON-RPC 2.0），语言无关；Zilt 提供三种脚手架：

| 命令 | 语言 / SDK | 适合场景 | 说明 |
|---|---|---|---|
| `zilt plugin new <name>` | Node（零依赖，手写行协议） | 快速原型、理解协议 | 可选 `--with-settings` / `--with-menu` 生成设置与菜单贡献示例 |
| `zilt plugin new <name> --ts` | Node + `@zilt/plugin-sdk`（自带类型声明，`checkJs` 类型检查） | **大多数业务插件（推荐）** | 类型化反向 RPC、settings 工具、`zilt-plugin.mock.mjs` mock 测试与 `zilt-plugin-test` 运行器开箱即用 |
| `zilt plugin new <name> --zig` | Zig + `packages/plugin-kit` | 需要单个原生二进制、不依赖 Node 运行时 | `zig build` 生成 `zig-out/bin/<name>`；用 `--plugin-kit-path` 指向本地 `packages/plugin-kit` |

::: warning 平台边界
进程外插件只支持桌面三端（Windows / Linux / macOS），iOS / Android 不能拉起外部子进程。移动端扩展请用内置移动 API 或编译进 App 的原生插件表 `window.zilt.nativePlugins`（同名 `<插件>.<命令>` 在移动端会自动回退到原生插件实现）。
:::

## 2. 五分钟脚手架（以 `--ts` 为例）

```sh
zilt plugin new my-plugin --ts
cd my-plugin
npm install            # 安装 @zilt/plugin-sdk 与 TypeScript
npm run typecheck      # tsc --checkJs 类型检查
npm test               # zilt-plugin-test .（读取 zilt-plugin.test.json + mock 宿主）
```

> 如果当前离线环境 / npm 源没有 `@zilt/plugin-sdk`，可把依赖指向框架仓库内的本地包：`npm install --save file:<zilt 仓库路径>/packages/plugin-sdk-ts`。

生成的项目结构：

```text
my-plugin/
├─ zilt-plugin.json          # manifest v2：命令/事件/权限/设置 schema
├─ bin/my-plugin.mjs         # MCP stdio 插件入口
├─ package.json              # npm test = zilt-plugin-test .
├─ tsconfig.json             # allowJs + checkJs，JSDoc 注释即类型
├─ zilt-plugin.test.json     # 契约用例：calls + expect / expectError
├─ zilt-plugin.mock.mjs      # 内存 mock 宿主（settings / fs / httpRoutes）
└─ README.md
```

`--ts` / `--zig` 模板已经内置设置（settings）工具，因此不再支持 `--with-settings` / `--with-menu`；`--plugin-kit-path` 只对 `--zig` 有效。

## 3. 写工具逻辑

插件对前端暴露的每个命令对应一个 MCP tool，名字必须与 manifest `provides.commands` 对应。下面是一个带设置读取与事件转发的完整例子：

```json
// zilt-plugin.json
{
  "name": "my-plugin",
  "version": "0.1.0",
  "description": "my-plugin — Zilt 插件（@zilt/plugin-sdk）",
  "platforms": ["windows", "linux", "macos"],
  "entry": {
    "windows": "bin/my-plugin.mjs",
    "linux": "bin/my-plugin.mjs",
    "macos": "bin/my-plugin.mjs"
  },
  "provides": {
    "commands": [
      { "name": "greet", "input": { "type": "object" }, "output": { "type": "object" } }
    ],
    "events": ["moved"]
  },
  "subscribes": ["windowMoved"],
  "permissions": {},
  "contributes": {
    "settings": {
      "type": "object",
      "properties": {
        "greeting": { "type": "string", "default": "Hello" }
      },
      "required": ["greeting"]
    }
  }
}
```

```js
// bin/my-plugin.mjs
import { servePlugin } from '@zilt/plugin-sdk';

servePlugin({
  name: 'my-plugin',
  version: '0.1.0',
  tools: [
    {
      name: 'greet',
      description: '读取设置并返回问候语',
      inputSchema: {
        type: 'object',
        properties: { name: { type: 'string' } },
        required: ['name'],
      },
      async handler(args, ctx) {
        if (!args.name) throw new Error('name is required');
        const greeting = await ctx.host.settings.get('greeting');
        return { message: `${greeting}, ${args.name}!` };
      },
    },
  ],
  onEvent(event, payload, ctx) {
    // 收到宿主窗口移动事件后转发为插件事件 moved
    if (event === 'windowMoved') ctx.emit('moved', payload ?? {});
  },
});
```

协议与约定：

- **一行一条 JSON-RPC**：`initialize` → `tools/list` → `tools/call`。宿主装载时会校验 `tools/list` 返回的工具名**全部**在 manifest `provides.commands` 白名单内，否则拒绝装载；
- **每个响应必须单行**（宿主按 `\n` 分帧）。`servePlugin` 已保证；手写 Node 入口时不要 `console.log` 调试输出，日志统一写 stderr（SDK 用 `ctx.log(...)`，宿主日志带 `[plugin:<name>]` 前缀）；
- **返回值**：handler 返回字符串或 JSON 可序列化值，宿主把 `content[0].text` 解析为命令结果交给前端；抛出的 `Error` 变成 JSON-RPC 错误返回；
- **超时与回收**：单次工具调用超时 **20 秒**；插件空闲 **120 秒**回收；崩溃后按 1s / 2s / 4s 退避重启，5 分钟内最多 3 次，超限进入 `disabled`，可用 `window.zilt.plugins.restart('<name>')` 恢复。

## 4. 访问文件与网络：走宿主反向 RPC

插件进程不能绕过权限直接读写资源：读文件、发 HTTP、读写设置都要通过宿主的反向 RPC 代理（`zilt/fs` / `zilt/http` / `zilt/settings`），宿主按 manifest `permissions`、`Config.plugin_permissions` 策略与用户运行时授权逐次判定（**deny 优先**）。

```json
{
  "permissions": {
    "fs": ["appData/**"],
    "http": ["https://api.example.com/**"]
  }
}
```

```js
// @zilt/plugin-sdk 已封装反向 RPC（不再手写 JSON-RPC 行）
const text = await ctx.host.fs.readText({ scope: 'appData', path: 'notes/a.txt' });
await ctx.host.fs.write({ scope: 'appData', path: 'notes/a.txt', data: text });
const entries = await ctx.host.fs.list({ scope: 'appData', path: 'notes' });

const res = await ctx.host.http.get('https://api.example.com/items');
const items = JSON.parse(res.text);

const theme = await ctx.host.settings.get('greeting');
```

要点：

- `permissions.fs` 是 scope glob（如 `appData/**`），`permissions.http` 是 URL glob；`https://host/*` 只匹配单段路径，跨目录路径请写 `https://host/**`；
- `ctx.host` 抛出的 `HostRpcError` 带稳定错误名 `err.reason`（如 `ScopeDenied`、`NotFound`、`Blocked`、`Timeout`、`UnknownSettingKey`），前端可据此做错误处理；
- 反向 RPC 有并发上限（每插件 4、全局 16），超限返回 `Busy`；支持 `zilt/cancel` 协作取消（由 SDK/宿主处理）；
- 其他限制：`zilt/fs` 单次读写上限 32 MiB；`zilt/http` 仅 http(s)、请求/响应体 8 MiB、超时 ≤15s、**不跟随重定向**（3xx 原样返回）；
- 不通过 SDK、用任意语言手写时，反向请求同样是单行 JSON-RPC：`{"jsonrpc":"2.0","id":1,"method":"zilt/http","params":{...}}`，字段细节见 [`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)。

## 5. 设置、菜单与事件

### 设置（`contributes.settings`）

用 JSON Schema 子集声明设置项，支持 `string` / `integer` / `number` / `boolean` / `array`、`default`、`enum`、`nullable`、`description` 与根级 `required`。前端可直接渲染并读写：

```js
const { schema, values } = await window.zilt.plugins.settings('my-plugin');
await window.zilt.plugins.setSetting('my-plugin', 'greeting', '你好');
```

设置持久化在 `<appData>/plugins/<name>/settings.json`（文件 64 KiB、单值 16 KiB、128 键上限）。**设置不是密钥库**：令牌 / API Key 必须从环境变量读取（官方插件也是这么做的，如 `GITHUB_TOKEN`、`ZILT_LLM_API_KEY`），不要写进 settings 或日志。

### 菜单（`contributes.menus`）

```json
{
  "contributes": {
    "menus": [
      { "location": "app", "id": "app-greet", "label": "Greet", "command": "greet", "accel": "Ctrl+Alt+G" },
      { "location": "tray", "id": "tray-greet", "label": "Greet (tray)", "command": "greet" }
    ]
  }
}
```

`location` 为 `app`（窗口菜单栏）或 `tray`（托盘菜单）；`id` 在插件内唯一；`command` 必须在 `provides.commands` 里。点击后宿主以 `<插件名>.<命令名>` 路由到该命令，禁用插件不会出现在菜单中。

### 事件

- 插件 → 前端：`provides.events` 是白名单，`ctx.emit('moved', {...})` 发出后，前端收到同名事件 `pluginEvent`：

```js
const off = window.zilt.on('pluginEvent', ({ event, payload }) => {
  if (event === 'moved') console.log('plugin moved:', payload);
});
```

- 宿主 → 插件：在 manifest `subscribes` 里列出要订阅的宿主事件（如 `windowMoved`），SDK 的 `onEvent(event, payload, ctx)` 回调会收到。

## 6. 本地调试与测试

```sh
zilt plugin check .                                 # 校验 manifest、entry 存在性与命令/事件面
zilt plugin dev . --no-watch --call 'hello={"name":"Zilt"}'   # 独立 MCP 宿主：握手 + tools/list + 调用
zilt plugin dev .                                   # 监听文件变更，自动重新握手
zilt plugin test .                                  # 跑 zilt-plugin.test.json，失败 exit 1
npm test                                            # TS SDK 运行器：加载 zilt-plugin.mock.mjs 的 mock 宿主
```

- `zilt plugin test` 内置运行器执行 `zilt-plugin.test.json` 的 `calls`，支持 `expect.text`（精确比对 `content[0].text`）与 `expectError`（比对错误消息 / 稳定错误名）；
- `zilt-plugin-test`（`npm test`）额外支持 mock 宿主：插件对 `zilt/fs` / `zilt/http` / `zilt/settings` 的反向请求会路由到内存 mock，不需要真实文件权限或网络。

```json
// zilt-plugin.test.json
{
  "calls": [
    { "name": "hello", "arguments": { "name": "Zilt" }, "expect": { "text": "{\"hello\":\"Zilt\"}" } },
    { "name": "settings", "arguments": { "action": "bogus" }, "expectError": "InvalidSettingsAction" }
  ]
}
```

```js
// zilt-plugin.mock.mjs（ts 模板生成）
export default {
  settings: { greeting: 'hello' },
  files: { 'appData:example.txt': 'hello from mock fs' },
  httpRoutes: { 'https://example.com/ok': { status: 200, body: 'ok' } },
};
```

`zilt plugin dev` / `test` 都支持 `--json`（机器可读输出走 stdout），便于接 CI。

## 7. 接入宿主：本地加载与权限

写完插件目录后，把它接入自己的 Zilt 应用分三步：

**1）放到应用能访问的路径**

`zilt plugin add` 默认安装到应用的 `plugins/<name>/`；手工开发时直接把整个插件目录放进项目的 `plugins/my-plugin/`（这是相对应用工作目录的路径，启动应用时必须存在）。

**2）在 `src/main.zig` 的 `zilt.Config` 声明**

```zig
const config: zilt.Config = .{
    // ... 原有字段（commands / events / assets / security / app_id ...）
    .plugins = &.{
        .{ .path = "plugins/my-plugin" },
    },
    .plugin_sandbox = .auto,       // 默认；平台支持时施加沙箱，能力不足时降级
    .plugin_permissions = .prompt, // 第三方插件建议 prompt：敏感资源调用前请求用户授权
};
```

- `plugin_sandbox`：`.auto`（默认，尽力施加 OS 级隔离，缺依赖降级并记日志）/ `.off`（旧版协作模式）/ `.strict`（平台沙箱不可用则拒绝装载）；
- `plugin_permissions`：`.allow`（默认，manifest 声明即放行，兼容旧版）/ `.prompt`（弹窗请求授权，30s 超时按拒绝）/ `.deny`（只允许已授权项）；CI / headless 可用环境变量 `ZILT_PLUGIN_PERMISSIONS=allow|prompt|deny` 覆盖。用户授权持久化在 `<appData>/plugin-acl.json`。

**3）放行命令 ACL 并调用**

模板默认 capability 的 `commands = &.{"*"}`，无需额外配置即可调用；按 [安全模型与权限 ACL](/zh-tw/guide/security-acl) 收紧白名单后，要把暴露给该窗口的插件命令**逐条**写进 capability 的 `commands`：

```zig
.commands = &.{ "my-plugin.greet" }, // capability commands 只支持精确名或 "*"
```

```js
const res = await window.zilt.invoke('my-plugin.greet', { name: 'Zilt' });
console.log(res); // { message: "Hello, Zilt!" }

const list = await window.zilt.plugins.status(); // 监督状态：state/pid/restarts/sandboxMode/inflight
```

> 若要整体封禁某插件的命令，可在 `security.deny_commands` 使用 `插件名.*` 通配（`deny_commands` 支持通配，且命中时在装载阶段就拒绝该插件的冲突面）。

Node 入口运行时解析顺序：环境变量 `ZILT_PLUGIN_NODE` → 宿主可执行文件旁 `runtimes/node/node`（或同级 `node`）→ 系统 PATH 的 `node`。发布应用时建议随包附带 Node 运行时，或改用 `--zig` 编译为原生二进制。

## 8. 导入现成插件

### 8.1 用 `zilt plugin add` 从 registry / Git / 本地仓库安装

```sh
zilt plugin search cron                  # 查 registry
zilt plugin info cron                    # 看版本、权限、说明
zilt plugin add cron --yes               # registry 短名；默认装到 plugins/cron 并写 plugins.lock.json
zilt plugin add owner/repo               # GitHub 仓库（owner/repo）
zilt plugin add https://example.com/x.git --rev v1.2.0
zilt plugin add ./my-plugin --dir plugins   # 本地 git 仓库路径
zilt plugin list                         # 已装插件 + lock 状态
zilt plugin verify                       # 重算树哈希/清单哈希 + 权限快照，比对 lock
zilt plugin update cron --yes            # 升级；--all 升级全部
zilt plugin remove cron                  # 卸载（仍被 Config.plugins 引用时拒绝，--force 跳过检查）
```

要点：

- **来源形式**：`name[@版本约束]`（registry 短名，支持 `^1.2.0` / `~` / `>=` `/||` 等范围）、`owner/repo`、任意 git URL、本地 git 仓库路径（`git clone` 安装）；
- **安装位置**：默认 `plugins/<name>/`，可用 `--dir <目录>` 改根目录；`--rev <rev>` 锁定版本；`--force` 允许覆盖已存在目录（走权限 diff 与可回滚替换）；
- **权限确认**：从 registry 安装且声明了 `fs` / `http` 权限时，必须加 `--yes`（或 `ZILT_PLUGIN_PERMISSIONS=allow`）才会继续；升级时权限有增删也会逐条打印并要求确认，未确认前不改磁盘；
- **`plugins.lock.json`**：记录 `dir` / `source` / `rev` / `manifest_sha256` / `tree_sha256` / `permissions` 等，建议提交进版本库，用 `zilt plugin verify` 在 CI 校验完整性；
- **registry 来源配置**：`ZILT_PLUGIN_REGISTRIES`（多源，`;` 或换行分隔，可写 `loc|pubkey` 钉公钥）优先，未设置时回退 `ZILT_PLUGIN_REGISTRY`；配置了 `ZILT_PLUGIN_REGISTRY_PUBKEY` 会强制校验 `.sig` 签名；
- 安装完仍需在 `src/main.zig` 的 `.plugins` 里加入对应路径（`plugin add` 只落盘和写 lock，不改应用源码），并重新 `zig build`；
- 运维辅助：`zilt plugin logs <name> [-f]` 查看插件日志，`zilt plugin status` 读宿主写出的状态快照。

### 8.2 导入官方精选插件

官方插件随框架仓库位于 `plugins/official/`（共 30 个：10 个零依赖 Node `.mjs` 插件 + 20 个纯 Zig 原生二进制插件），**不会自动装载**。在框架仓库执行 `zig build` 后，完整插件目录安装到 `zig-out/plugins/official/<name>/`：

- 10 个 Node 插件（`archive` / `backup` / `cron` / `crypto` / `diff` / `github` / `llm` / `markdown` / `rss` / `upload`）：直接复制 `plugins/official/<name>/` 到应用 `plugins/<name>/`，或用 `Config.plugins` 指向该目录；
- 20 个纯 Zig 原生插件（`vault` / `s3` / `webhook` / `compress` / `excel` / `notes` / `image-info` / `data-convert` / `json-schema` / `template` / `mime` / `datetime` / `semver` / `dotenv` / `text-utils` / `path-tools` / `calculator` / `color` / `uuid` / `validate`）：使用构建产物目录 `zig-out/plugins/official/<name>/`（内含 `zilt-plugin.json` 与 `bin/<name>[.exe]`，不依赖 Node）；
- 若所用 registry 已收录官方插件，也可以直接 `zilt plugin add <name> --yes` 安装（安装后同样要写进 `Config.plugins`）；
- 各插件的能力、命令参数、权限与调用示例见 **[官方插件目录](/zh-tw/guide/official-plugins)**。

### 8.3 手工挂载（不写 lock）

自己调试时可以直接把任意插件目录放到项目 `plugins/` 下并在 `Config.plugins` 写 `.path`（见上一节），此时不经过 `plugins.lock.json` 与哈希校验；正式分发建议走 registry / `plugin add` + `plugin verify`。

## 9. 发布插件

1. 把插件目录初始化为 git 仓库（发布需要 `git origin` 与 `rev`），确保 `zilt-plugin.json` 的 `entry` 在当前平台存在且可执行；
2. 版本号严格递增（semver，发布要求高于既有最高版本）；
3. 离线生成 / 更新 registry v2 索引：

```sh
zilt plugin publish . --out registry.json
zilt plugin publish . --registry ../my-registry/registry.json \
  --sign-key "$ZILT_SIGN_KEY" --sequence 2
```

`publish` 生成 `name / version / repo / rev / checksum / permissions / min_zilt / sandbox` 等条目，其中 `checksum` 是工作树树哈希（排除 `.git/`、`node_modules/`、`plugins.lock.json`，拒绝符号链接；clone 统一 `core.autocrlf=false` 保证跨平台一致）。`--sign-key`（或环境变量 `ZILT_REGISTRY_SIGN_KEY` / `ZILT_SIGN_KEY`）用 32 字节种子对索引原始字节做 ed25519 签名并写 `<registry>.sig`；`--sequence` 单调递增用于防回滚，已发布版本不可删除或改写。

原生二进制插件（如 `vault`、`s3`、`excel`、`compress`）还可以用 `--target <os-arch>=<本地 zip>`（可重复，配合可选 `--target-url-prefix <前缀>`）把预编译平台包写入版本条目的 `targets`：

```sh
zilt plugin publish . --registry registry.json \
  --target windows-x64=./dist/win.zip --target linux-x64=./dist/linux.zip
```

安装 / 升级时 `zilt plugin add` / `plugin update` 会优先挑选匹配当前平台的预编译包（精确 `<os>-<arch>` 优先，macOS 可回退 `macos-universal`），校验 zip 字节 SHA-256 后用内置安全解包器落盘；未命中时回退源码仓库安装。

发布前可用离线校验：

```sh
zilt plugin registry verify registry.json --pubkey "$ZILT_PLUGIN_REGISTRY_PUBKEY" --require-signature
```

验签与 registry 细节见 [`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md) §8 与 [安全模型与权限 ACL](/zh-tw/guide/security-acl)。

## 10. 最佳实践与检查清单

**✅ 推荐**

- 优先用 `--ts` 模板：类型化 `ctx.host`、mock 测试与契约测试文件一步到位；
- 权限最小化：纯计算插件保持 `permissions` 为空；需要文件/网络时只写精确 scope/URL；
- 所有宿主资源经反向 RPC（不直接 `fetch` / `node:fs` / `node:http(s)` / `child_process`），密钥只读环境变量；
- 用 `zilt-plugin.test.json` 覆盖正常、边界与错误用例，CI 里跑 `zilt plugin check` + `zilt plugin test`；
- 对第三方插件在宿主侧设置 `.plugin_permissions = .prompt`，并提交 `plugins.lock.json` + `zilt plugin verify`。

**❌ 避免**

- 不要在 `tools/list` 返回 manifest 未声明的命令（会装载失败）；
- 不要在 stdout 打印非 JSON-RPC 内容（破坏单行分帧）；
- 不要把令牌/口令写进 `contributes.settings`（设置不是密钥库，会明文落盘）；
- 不要用 `https://host/*` 想匹配多级路径（`*` 只匹配单段）；不要给插件直接放开 `*` fs scope；
- 不要修改已发布的 registry 版本条目或删除旧版本（会被 `publish` / `verify` 拒绝）。

**检查清单**

- [ ] `name` 符合 `[a-z][a-z0-9-]*`（≤32），`version` 为严格 semver
- [ ] `entry` 在声明的每个平台都存在；`tools/list` 工具名 ⊆ `provides.commands`
- [ ] 每个响应单行 JSON-RPC；日志写 stderr
- [ ] `permissions.fs` / `permissions.http` 最小化，`*` 不跨多级路径时改用 `/**`
- [ ] `zilt plugin check .`、`zilt plugin test .`、`npm test` 全部通过
- [ ] 应用侧 `Config.plugins`、capability `commands`、`plugin_sandbox` / `plugin_permissions` 已配置
- [ ] `plugins.lock.json` 已提交，`zilt plugin verify` 通过
- [ ] 发布前版本递增，`registry verify` 验签通过

## 11. 下一步

- 插件运行模型、manifest 字段与前端管理 API：[插件体系](/zh-tw/guide/plugins)
- 现成官方插件清单与调用示例：[官方插件目录](/zh-tw/guide/official-plugins)
- 权限策略与沙箱矩阵：[安全模型与权限 ACL](/zh-tw/guide/security-acl)
- 源码生成的完整协议参考：[`docs/PLUGIN_API.md`](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)
