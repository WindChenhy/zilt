# Zilt Plugin API

> 由 `zig build gen-plugin-api` 生成（框架版本 **1.0.1**）——不要手改。
> 漂移检查：`zig build check-plugin-api`。

## 1. 生命周期与 MCP stdio 分帧

插件是独立子进程，宿主通过 stdio 行协议通信：**一行一条 JSON-RPC 2.0**。

1. 宿主在首个命令触达时 spawn entry（`.mjs` / `.js` 解释器解析顺序：`ZILT_PLUGIN_NODE` → 宿主旁 `runtimes/node/node`（或同级 `node`）→ PATH `node`）。
2. 握手：`initialize` → `tools/list`；`tools/list` 返回的工具名必须全部在
   manifest `provides.commands` 白名单内，否则装载失败。
3. 调用：`tools/call`，结果为 `{"content":[{"type":"text","text":"<JSON 文本>"}]}`。
4. 多行响应会破坏分帧；所有响应（含反向代理回包）必须单行。
5. stdin EOF → 插件退出；宿主崩溃/退出时按沙箱策略回收子进程。


## 2. manifest v2 字段

| 字段 | 必填 | 说明 |
|---|---|---|
| `name` | 是 | `[a-z][a-z0-9-]*`，≤32 |
| `version` | 是 | 严格 semver |
| `description` | 否 | 展示用 |
| `platforms` | 是 | 进程外入口平台：`windows` / `linux` / `macos`，每个平台必须有 entry |
| `entry` | 是 | 平台 → 相对入口路径 |
| `provides.commands` | 否 | 字符串或 `{name,input,output,platforms?}`（JSON Schema 子集；可选 `platforms` 为五端平台子集） |
| `provides.events` | 否 | 字符串或 `{name,payload}` |
| `subscribes` | 否 | 订阅的宿主事件名 |
| `permissions.fs` | 否 | scope glob 数组，仅 `zilt/fs` 使用 |
| `permissions.http` | 否 | URL glob 数组，仅 `zilt/http` 使用 |
| `sandbox` | 否 | `optional`（默认）/ `required` |
| `contributes.menus` | 否 | `location`(`app`/`tray`) + `id` + `label` + `command` + 可选 `accel` |
| `contributes.settings` | 否 | 设置 JSON Schema 子集（对象根） |
| `platformSupport` | 否 | 五端支持程度矩阵：`windows`/`macos`/`linux`/`ios`/`android` → `{level: full\|partial\|none, notes?}`（仅元数据与静态查询，不驱动子进程 spawn） |

`platformSupport` 规则（纯追加可选，旧 manifest 不声明时行为不变）：

- `level`：`full` 完整 / `partial` 部分受限（**必须**带非空 `notes` 说明边界）/ `none` 不支持（`notes` 可选）。
- 默认推导：未在 `platformSupport` 显式列出的平台，若属于进程外 `platforms` 则推导为 `full`，否则为 `none`。
- 一致性：进程外 `platforms` 中的平台不可在 `platformSupport` 标 `none`；命令 `platforms` 中列出的平台其插件级有效 `level` 不得为 `none`；命令 `platforms` 非空不重复，`provides.events` 不接受 `platforms` 键。
- 纯函数查询：`Manifest.supportFor(p)`（有效 `level`/`notes`）与 `Manifest.commandSupportsPlatform(cmd, p)`；进程外可执行入口平台枚举 `Platforms` 仍仅 `windows`/`linux`/`macos`。

完整示例：

```json
{
  "name": "demo",
  "version": "1.0.0",
  "description": "manifest v2 示例",
  "platforms": ["windows", "linux", "macos"],
  "entry": {
    "windows": "bin/demo.mjs",
    "linux": "bin/demo.mjs",
    "macos": "bin/demo.mjs"
  },
  "provides": {
    "commands": [
      {"name": "hello", "input": {"type": "object"}, "output": {"type": "object"}}
    ],
    "events": [{"name": "changed", "payload": {"type": "object"}}]
  },
  "platformSupport": {
    "windows": {"level": "full"},
    "macos": {"level": "full"},
    "linux": {"level": "partial", "notes": "部分桌面环境需额外运行时"},
    "ios": {"level": "none", "notes": "进程外插件仅支持桌面三端"},
    "android": {"level": "none", "notes": "进程外插件仅支持桌面三端"}
  },
  "subscribes": ["windowMoved"],
  "permissions": {
    "fs": ["appData/**"],
    "http": ["https://api.example.com/**"]
  },
  "sandbox": "optional",
  "contributes": {
    "menus": [
      {"location": "app", "id": "hello-app", "label": "Hello", "command": "hello", "accel": "Ctrl+Alt+H"},
      {"location": "tray", "id": "hello-tray", "label": "Hello (tray)", "command": "hello"}
    ],
    "settings": {
      "type": "object",
      "properties": {
        "greeting": {"type": "string", "default": "hello"},
        "count": {"type": "integer", "default": 1}
      },
      "required": ["greeting"]
    }
  }
}
```


## 3. 前端运行时 API

- `window.zilt.invoke("<plugin>.<command>", args)` —— 统一调用插件命令：桌面/进程外优先；当后端未命中并返回 `UnknownCommand` 且方法名严格为 `<plugin>.<command>`（首段 `[a-z][a-z0-9-]{0,31}`，不含 `_`）时，若当前平台原生插件表（`__zilt.nativePlugins` list）中存在同名插件且声明了该命令，则透明转交 `nativePlugins.invoke` 并把最终结果 Promise 返回给调用方；否则原样 reject 原始 `UnknownCommand`（错误名与对象不变，`__zilt.*` 等内置调用不进入回退）。平台支持静态预检用 manifest `platformSupport`（索引 `INDEX.json` 已输出推导后的完整五端矩阵）。
- `window.zilt.plugins.status()` —— 状态数组（state/pid/restarts/sandboxMode/inflight）。
- `window.zilt.plugins.restart(name)` —— 恢复 disabled/stopped 插件。
- `window.zilt.plugins.settings(name)` —— `{schema, values}`（读取不写盘）。
- `window.zilt.plugins.setSetting(name, key, value)` —— 返回写入值；`value` 在前端
  运行时内部被 JSON 序列化后交给宿主。
- `window.zilt.plugins.permissions.list()` / `respond(id, allow, remember)` /
  `grant(plugin, kind, pattern)` / `revoke(plugin, kind, pattern)`。


## 4. 反向 RPC

插件向宿主发请求：`{"jsonrpc":"2.0","id":<n>,"method":"zilt/...","params":{...}}`，
宿主按 id 回 `result` 或稳定错误名。并发上限：每插件 4 / 全局 16（超限 `Busy`）。

### `zilt/fs`

参数：`op`（`read`/`write`/`list`/`stat`）、`scope`（`appData`/`appConfig`/`appCache`/
`documents`/`downloads`/`home`/`desktop`/`resource`）、`path`（scope 内相对路径）。
可选：`data_b64`（write）、`offset`/`len`/`append`、`stream`（读侧分块）。

结果：`{data_b64,len}` / `{written}` / `{entries:[{name,kind,size}]}` / `{kind,size}`。
错误：`PathEscape`、`ScopeDenied`、`UnknownScope`、`NotFound`、`TooLarge`、
`ScopeUnavailable`、`IoFailed`、`BadRequest`、`Cancelled`。

### `zilt/http`

参数：`method`、`url`、可选 `headers`、`body_b64`、`timeout_ms`、`stream`。
完整 URL 必须命中 manifest `permissions.http` 的 glob，否则 `Blocked`/`ScopeDenied`。

结果：`{status,body_b64,len}`（`stream:true` 时为 `{status,len,chunks}` + 分块通知）。
错误：`BadUrl`、`Unsupported`、`Blocked`、`TooLarge`、`Timeout`、`IoFailed`、
`Unavailable`、`Cancelled`。

### `zilt/settings`

参数（单行 JSON）：
- `{"action":"get","key":"..."}` → `{"value":...}`
- `{"action":"set","key":"...","value":<json>}` → `{"value":...}`
- `{"action":"all"}` → `{"values":{...}}`（紧凑单行输出）

错误：`UnknownSettingKey`、`MissingRequiredSetting`、`InvalidSettingValue`、
`SettingsTooLarge`、`InvalidSettingsFile`、`SettingsIo`、`BadRequest`。

`zilt/cancel` 可取消同 id 的进行中请求（结果 `Cancelled`）。


## 5. 菜单点击契约

Host 菜单项内部 id 为 `plugin:<name>:<manifest-id>`；点击后解析为
`<name>.<command>`，交给 detached worker 调用 `Host.invoke`，**不在 UI 线程
直接调用**。`location=app` 进入窗口菜单栏，`location=tray` 进入托盘菜单；
Windows / Linux（GTK3+GTK4）/ macOS 均支持。未知 id 忽略；禁用插件不出现。


## 6. 设置 schema 子集

根必须是 `{"type":"object","properties":{...}}`。属性支持类型 `string`、`integer`、
`number`、`boolean`、`array`（需 `items`）；可选 `nullable`、`enum`、`default`、
`description`；根可选 `required`。默认值在读取时合并、不强制写盘；写入采用临时
文件 + 原子替换。限制：单文件 64 KiB、单值 16 KiB、128 键、数组 256 项、深度 8。

持久化位置：`<appData>/plugins/<name>/settings.json`。
**设置不是 secret store**：密钥/令牌必须使用环境变量（例如 `ZILT_LLM_API_KEY`）。


## 7. 权限 v2 与沙箱矩阵

权限只允许 `fs` / `http` 两类 scope；运行时策略 `allow` / `prompt` / `deny`
（`ZILT_PLUGIN_PERMISSIONS` 可覆盖）。沙箱模式：

| 平台 | auto | strict |
|---|---|---|
| Windows | AppContainer（附加 Job Object 资源限制） | AppContainer |
| Linux | bubblewrap（可用时；否则 cooperative） | 无 bwrap 时拒载 |
| macOS | sandbox-exec（best-effort） | 无 sandbox-exec 时拒载 |

`sandboxMode` 在 `plugins.status()` / `state.json` 中如实上报
（`cooperative` / `job` / `bwrap` / `sandbox-exec` / `appcontainer`）。


## 8. registry v2 与 publish

registry 仍兼容 v1 读取；渲染始终输出 v2：插件按名字、版本按 semver 降序。
v2 校验：插件名（`[a-z][a-z0-9-]{0,31}`，防路径分隔符/控制字符）、重复插件/版本、
categories 空项或重复、repo、`sha256:`+64 hex checksum、严格 `min_zilt`、
`sandbox=optional|required`、权限数组类型（v0.13.6 审计加固插件名）。

`min_zilt` 是硬门槛：`supportsZilt(current, minimum)` 不满足时 `plugin add/update`
直接拒绝。相对 `repo` 以 registry 位置为基准解析（本地目录 / URL 路径）。

离线发布（v0.13.0 扩展）：

```text
zilt plugin publish <dir> [--out <file>] [--registry <path>] [--sign-key <seed|file>] [--sequence <n>]
zilt plugin registry verify <loc> [--pubkey <keys>] [--sig <file>] [--prev <old-loc>] [--require-signature] [--json]
zilt plugin registry sign <file> [--key <seed[,seed2]>] [--out <sig-file>]
```

checksum = `lock_mod.treeHashPath`；`repo` 依次取既有 registry 条目、`git origin`；
`rev` 取 `git rev-parse HEAD`；`--registry` 要求版本严格递增（高于既有最高版本），
并保证已发布版本不删除、`checksum`/`rev` 不改写（`verifyTransition`）。clone/checkout 统一
`-c core.autocrlf=false`（v0.13.0 修复二次 checkout 漏带导致非 HEAD 版本 CRLF 哈希漂移）。
`--sign-key`（或 `ZILT_REGISTRY_SIGN_KEY` / `ZILT_SIGN_KEY`）自动写 `<registry>.sig`；未签名但
存在旧 `.sig` 时输出过期警告。可选 `sequence` 单调递增（非零时 publish 自动 +1）。不联网、不推送、
不修改插件目录。审计加固（v0.13.6）：签名在写 registry 之前预计算，种子非法 fail-fast，
不留下「新索引 + 旧签名」的半写状态。

多源与验签（v0.13.0 纯追加，向后兼容 v0.7.7 单源）：
- `ZILT_PLUGIN_REGISTRIES`：`;` 或换行分隔多源（`loc|pubkey` 可钉源公钥），按顺序定优先级；
  同名插件首个声明源胜出、search 按名去重；拉取失败回退下一源，验签/解析失败硬拒绝不回退；
  未设置时回退 `ZILT_PLUGIN_REGISTRY`。
- `ZILT_PLUGIN_REGISTRY_PUBKEY`：支持逗号/分号/空白分隔多把公钥（轮换重叠窗口）；
  `.sig` 兼容裸 hex/base64 签名与多签信封 `{"version":1,"alg":"ed25519","signatures":[...]}`。
- 版本约束：`name@^1.2.0` / `~` / `>=`/`<` 交集 / `||` 并集 / 通配 / 连字符区间（`plugin_semver`），
  并与 `min_zilt` 硬门槛叠加选最高兼容版本；`plugin update` 默认遵循 lock 的 `constraint` 且禁止非显式降级。
- `plugins.lock.json` 可选字段（非空才写）：`version`、`registry`、`registry_sha256`、
  `registry_key`（命中公钥 sha256 前 8 字节 hex 指纹）、`constraint`、`target`、`archive_sha256`；原字段与树哈希语义不变。


### 预编译平台包分发（可选 `targets` 字段，纯追加不改 `checksum` 定义）

版本条目可携带可选 `targets` 数组，每项：`{target, url, sha256, tree_sha256?}`：
- `target`：`<os>-<arch>`（如 `windows-x64`、`macos-arm64`）或 `macos-universal`；同版本内不可重复。
- `url`：绝对 http(s) URL 或相对 registry 文件的路径（与 `repo` 同基准解析）。
- `sha256`：zip 文件字节 SHA-256（`sha256:<64hex>`）；可选 `tree_sha256` 为解压目录 `treeHashPath` 交叉校验。

安装行为（`plugin add` 以及 `plugin update` 走 registry 分支时）：存在匹配当前平台的 `target`（精确 `<os>-<arch>` 优先，
macOS 回退 `macos-universal`）时优先下载/读取预编译 zip → 校验 zip 字节 `sha256` → 安全解包（仅 store/deflate、拒绝加密与符号链接、
严格防 Zip Slip/大小炸弹/CRC 错误、恢复 Unix 执行位）→ 校验 `zilt-plugin.json` 名与索引一致 → 权限 diff/确认（同 `--yes` 规则）→
可回滚替换落盘，以落盘目录实际 `treeHashPath` 写入 lock `tree_sha256`（`plugin verify` 无需修改即可验证）并记录 `target`/`archive_sha256`。
未匹配到当前平台的 target 时，若版本有可用 `repo` 则回退原 git 源码安装并提示；版本未声明 `targets` 时保持原行为与渲染输出不变。

离线发布与防篡改：`plugin publish` 新增可选 `--target <os-arch>=<本地 zip>`（可重复）与 `--target-url-prefix <前缀>`，
离线计算 zip sha256 写入 `targets`（未指定时 `url` 为 zip 文件名相对路径），版本级 `checksum`（源码树哈希）照常生成。
`verifyTransition` 保留原有校验并追加：已发布版本中的已有 `targets` 条目不可删除、不可改 `url`/`sha256`（允许追加新平台 target）。


## 9. 官方插件索引

| 插件 | 版本 | 说明 | 命令 | 权限 |
|---|---|---|---|---|
| `archive` | 1.0.0 | store-only ZIP 打包与检视官方插件（全部文件访问经 zilt/fs，CRC32 校验） | createZip, inspectZip | fs: appData/**; http: - |
| `backup` | 1.0.0 | appData 文件 JSON 归档官方参考插件（全部文件访问经 zilt/fs） | createBackup, listBackups | fs: appData/**; http: - |
| `calculator` | 1.0.0 | 算术表达式求值官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | eval | fs: -; http: - |
| `color` | 1.0.0 | CSS 颜色解析 / 格式转换 / WCAG 对比度计算官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | parse, format, contrast | fs: -; http: - |
| `compress` | 1.0.0 | gzip 压缩 / 解压（内存与 appData 文件）官方插件（纯 Zig 二进制、文件经 zilt/fs、无 Node 运行时依赖） | gzip, gunzip, gzipFile, gunzipFile, status | fs: appData/**; http: - |
| `cron` | 1.0.0 | 5 字段 cron 解析与下次运行时间计算官方插件（零权限、UTC 确定性） | parseExpression, nextRuns | fs: -; http: - |
| `crypto` | 1.0.0 | SHA-256 / HMAC / 编解码官方插件（零权限，仅使用 Node 标准 crypto） | sha256, hmac, randomBytes, encode | fs: -; http: - |
| `data-convert` | 1.0.0 | JSON 对象数组与 CSV/TSV 互转官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | jsonToCsv, csvToJson | fs: -; http: - |
| `datetime` | 1.0.0 | UTC 日期时间解析 / 格式化 / 加减 / 差值官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | parse, format, add, diff | fs: -; http: - |
| `diff` | 1.0.0 | 文本统一 diff 与 JSON 结构差异官方插件（零权限、LCS 有界计算） | diffLines, diffJson | fs: -; http: - |
| `dotenv` | 1.0.0 | .env 解析与确定性序列化官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | parse, serialize | fs: -; http: - |
| `excel` | 1.0.0 | 最小 XLSX 读写官方插件（纯 Zig 二进制、文件经 zilt/fs、无 Node 运行时依赖） | writeXlsx, writeXlsxFile, readXlsx, readXlsxFile, status | fs: appData/**; http: - |
| `github` | 1.0.0 | GitHub REST 官方参考插件（全部网络经 zilt/http） | searchRepositories, getRepository, listIssues | fs: -; http: https://api.github.com/** |
| `image-info` | 1.0.0 | PNG / JPEG / GIF / WebP / BMP 尺寸探测官方插件（纯 Zig 二进制、文件经 zilt/fs、无 Node 运行时依赖） | probe, status | fs: appData/**; http: - |
| `json-schema` | 1.0.0 | JSON Schema 常用子集校验官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | validate | fs: -; http: - |
| `llm` | 1.0.0 | OpenAI 兼容 Chat Completions 官方参考插件（密钥仅从 ZILT_LLM_API_KEY 读取） | chat | fs: -; http: https://api.openai.com/** |
| `markdown` | 1.0.0 | Markdown 渲染 / 去标记 / 静态检查官方插件（零权限、HTML 转义 + 安全链接白名单） | renderMarkdown, stripMarkdown, lintMarkdown | fs: -; http: - |
| `mime` | 1.0.0 | MIME 类型识别与 Content-Type 解析官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | detect, parseContentType | fs: -; http: - |
| `notes` | 1.0.0 | appData Markdown 笔记存取与全文搜索官方插件（纯 Zig 二进制、文件经 zilt/fs、无 Node 运行时依赖） | write, read, list, search, status | fs: appData/**; http: - |
| `path-tools` | 1.0.0 | 跨平台路径规范化 / 拆分 / 文件名清洗 / 安全相对路径校验官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | normalize, split, sanitizeFilename, isSafeRelative | fs: -; http: - |
| `rss` | 1.0.0 | RSS 2.0 / Atom 拉取官方参考插件（依赖零外部库，网络经 zilt/http） | fetchFeed | fs: -; http: https://** |
| `s3` | 1.0.0 | AWS Signature V4 与 S3 对象存取官方插件（纯 Zig 二进制、网络经 zilt/http、凭据仅读环境变量） | signRequest, listObjects, putObject, getObject, status | fs: -; http: https://** |
| `semver` | 1.0.0 | SemVer 2.0 解析 / 比较 / 范围满足 / 版本升级官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | parse, compare, satisfies, bump | fs: -; http: - |
| `template` | 1.0.0 | 轻量占位符模板渲染官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | render, placeholders | fs: -; http: - |
| `text-utils` | 1.0.0 | 文本统计 / 命名风格转换 / slugify / UTF-8 安全截断官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | stats, case, slugify, truncate | fs: -; http: - |
| `upload` | 1.0.0 | 分块 HTTPS 上传编排官方插件（文件经 zilt/fs、网络经 zilt/http） | planUpload, uploadFile, status | fs: appData/**; http: https://** |
| `uuid` | 1.0.0 | UUID v4 / v7 生成、解析与校验官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | generate, validate | fs: -; http: - |
| `validate` | 1.0.0 | 邮箱 / URL / IPv4 / 主机名 / Luhn / JSON 格式校验官方插件（纯 Zig 二进制、零权限、无 Node 运行时依赖） | email, url, ipv4, hostname, luhn, json | fs: -; http: - |
| `vault` | 1.0.0 | 跨平台口令加密 KV 保险库官方插件（纯 Zig 二进制、Argon2id + XChaCha20-Poly1305，全部文件访问经 zilt/fs，无 Node 运行时依赖） | create, open, set, get, delete, keys, lock, status | fs: appData/**; http: - |
| `webhook` | 1.0.0 | HTTPS Webhook JSON POST 官方插件（纯 Zig 二进制、网络经 zilt/http、无 Node 运行时依赖） | postJson, status | fs: -; http: https://** |

### 官方插件平台支持矩阵（level：full / partial / none）

| 插件 | Windows | macOS | Linux | iOS | Android |
|---|---|---|---|---|---|
| `archive` | full | full | full | none | none |
| `backup` | full | full | full | none | none |
| `calculator` | full | full | full | none | none |
| `color` | full | full | full | none | none |
| `compress` | full | full | full | none | none |
| `cron` | full | full | full | none | none |
| `crypto` | full | full | full | none | none |
| `data-convert` | full | full | full | none | none |
| `datetime` | full | full | full | none | none |
| `diff` | full | full | full | none | none |
| `dotenv` | full | full | full | none | none |
| `excel` | full | full | full | none | none |
| `github` | full | full | full | none | none |
| `image-info` | full | full | full | none | none |
| `json-schema` | full | full | full | none | none |
| `llm` | full | full | full | none | none |
| `markdown` | full | full | full | none | none |
| `mime` | full | full | full | none | none |
| `notes` | full | full | full | none | none |
| `path-tools` | full | full | full | none | none |
| `rss` | full | full | full | none | none |
| `s3` | full | full | full | none | none |
| `semver` | full | full | full | none | none |
| `template` | full | full | full | none | none |
| `text-utils` | full | full | full | none | none |
| `upload` | full | full | full | none | none |
| `uuid` | full | full | full | none | none |
| `validate` | full | full | full | none | none |
| `vault` | full | full | full | none | none |
| `webhook` | full | full | full | none | none |


## 10. v1.0 API 冻结（已批准，v0.11.6）

稳定面：1.0 冻结 manifest 字段（10 项：`name`/`version`/`description`/`platforms`/`entry`/
`provides`/`subscribes`/`permissions`/`sandbox`/`contributes`）+ v1.x 纯追加可选字段（`platformSupport`、
命令 spec 可选 `platforms`）、`window.zilt.plugins.*`、
`zilt/fs|http|settings` 的参数/结果/错误名、`plugin:<name>:<id>` 菜单路由、
registry v2 校验语义与 `plugins.lock.json` 树哈希校验语义。

已宣告弃用（最早 1.2.0 移除，≥2 minor 窗口；详见 `docs/DEPRECATIONS.md`）：

- `DEP-001`：manifest 中纯字符串形式的 `provides.commands/events` → 迁移对象 + JSON Schema 子集；
- `DEP-002`：registry v1 写入（publish 已只输出 v2；v1 读取兼容保留）。

迁移提示：新增必填字段一律走 major；错误名只增不改；schema 子集扩展需同步
生成器与 `check-plugin-api` / `check-governance` 漂移检查。

治理来源：`src/zilt/governance.zig`、`docs/API_FREEZE.md`、`docs/GOVERNANCE.md`、
`SECURITY.md`（CVE 流程）与 `docs/security/AUDIT-2026-12.md`（内部自查，外审未执行）。
